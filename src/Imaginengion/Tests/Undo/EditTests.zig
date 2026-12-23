//! The editor's histories (Undo/Histories.zig): an action recorded into the history of the world its objects are in
//! (the main one, a template window's, or none), a drag's frames merged into one step, and the editor's actions undone
//! and redone whole, for every object type. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const Histories = @import("../../Undo/Histories.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const Vec2 = @import("../../Math/MathTypes.zig").Vec2;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const GameLayerTag = @import("../../ECSComponents/SComponents.zig").GameLayerTag;

/// The game world and the template editing world, with the editor's histories pointed at by the context
const TestEdits = struct {
    mEngineContext: *EngineContext,
    mHistories: Histories = .{},
    mScene: Scene = undefined,

    fn Init() !*TestEdits {
        const self = try std.heap.page_allocator.create(TestEdits);
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        //UUIDs are drawn from the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        self.* = .{ .mEngineContext = engine_context };
        try engine_context.mGameWorld.Init(engine_context);
        try engine_context.mTmplEditWorld.Init(engine_context);
        try self.mHistories.Init(engine_context, engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestEdits) void {
        const engine_context = self.mEngineContext;
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        engine_context.mTmplEditWorld.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn World(self: *TestEdits) *WorldManager {
        return &self.mEngineContext.mGameWorld;
    }

    fn NewEntity(self: *TestEdits, scene: Scene, name: []const u8) !Entity {
        const entity = try scene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        try entity.SetName(self.mEngineContext, name);
        return entity;
    }

    fn MainSteps(self: *TestEdits) usize {
        return self.mHistories.mMain.mSteps.items.len;
    }

    fn Undo(self: *TestEdits) !bool {
        return Histories.Undo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    fn Redo(self: *TestEdits) !bool {
        return Histories.Redo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    fn Find(self: *TestEdits, comptime T: type, uuid: u64) ?T {
        return self.World().GetObjectByUUID(T, uuid);
    }
};

fn Rename(engine_context: *EngineContext, entity: Entity, name: []const u8) !void {
    try entity.SetName(engine_context, name);
}

test "an edit of a game world object goes in the main history, and one with no history just happens" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity(fixture.mScene, "Player");

    try Histories.Record(engine_context, player, "Rename Player", Rename, .{ engine_context, player, "Hero" });
    try std.testing.expectEqual(@as(usize, 1), fixture.MainSteps());
    try std.testing.expectEqualStrings("Rename Player", fixture.mHistories.mMain.ToUndo().?.mName);

    // a template scene whose window has no history
    const tmpl_scene = try engine_context.mTmplEditWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const tmpl_entity = try fixture.NewEntity(tmpl_scene, "Coin");
    try Histories.Record(engine_context, tmpl_entity, "Rename Coin", Rename, .{ engine_context, tmpl_entity, "Gem" });
    try std.testing.expectEqualStrings("Gem", tmpl_entity.GetName());
    try std.testing.expectEqual(@as(usize, 1), fixture.MainSteps());

    // and outside the editor
    engine_context.mHistories = null;
    try Histories.Record(engine_context, player, "Rename Player", Rename, .{ engine_context, player, "Villain" });
    engine_context.mHistories = &fixture.mHistories;
    try std.testing.expectEqualStrings("Villain", player.GetName());
    try std.testing.expectEqual(@as(usize, 1), fixture.MainSteps());
}

test "a template window's edits go in its own history, undone in the template editing world" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const tmpl_scene = try engine_context.mTmplEditWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const coin = try fixture.NewEntity(tmpl_scene, "Coin");
    const root = Histories.TmplRoot{ .mKind = .Scene, .mID = tmpl_scene.mID };
    try fixture.mHistories.AddTmpl(root);

    try Histories.Record(engine_context, coin, "Rename Coin", Rename, .{ engine_context, coin, "Gem" });
    try std.testing.expectEqual(@as(usize, 0), fixture.MainSteps());
    const target = fixture.mHistories.Tmpl(engine_context, root).?;
    try std.testing.expectEqual(@as(usize, 1), target.mBuffer.mSteps.items.len);

    try std.testing.expect(try Histories.Undo(engine_context, target));
    try std.testing.expectEqualStrings("Coin", coin.GetName());

    fixture.mHistories.DropTmpl(engine_context, root);
    try std.testing.expect(fixture.mHistories.Tmpl(engine_context, root) == null);
}

fn MoveTo(engine_context: *EngineContext, entity: Entity, x: f32) !void {
    try entity.SetTranslation(engine_context, .{ .x = x, .y = 0, .z = 0 });
}

test "a drag's frames in one press are one step, from where it started to where it ended" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity(fixture.mScene, "Player");

    fixture.mHistories.NewPress();
    for ([_]f32{ 1, 2, 3 }) |x| try Histories.RecordDrag(engine_context, player, "Move Player", MoveTo, .{ engine_context, player, x });
    try std.testing.expectEqual(@as(usize, 1), fixture.MainSteps());

    fixture.mHistories.NewPress();
    try Histories.RecordDrag(engine_context, player, "Move Player", MoveTo, .{ engine_context, player, 10 });
    try std.testing.expectEqual(@as(usize, 2), fixture.MainSteps());

    _ = try fixture.Undo();
    try std.testing.expectEqual(@as(f32, 3), player.GetComponent(TransformComponent).?.GetTranslation().x);
    _ = try fixture.Undo();
    try std.testing.expectEqual(@as(f32, 0), player.GetComponent(TransformComponent).?.GetTranslation().x);
    _ = try fixture.Redo();
    try std.testing.expectEqual(@as(f32, 3), player.GetComponent(TransformComponent).?.GetTranslation().x);
}

test "dragging something layout pins is one step, and undo and redo put its offset back and have it laid out again" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const panel = try fixture.NewEntity(fixture.mScene, "Panel");
    _ = try panel.AddComponent(engine_context, EntityComponents.LayoutComponent{ .mArrange = .Column });
    const badge = try panel.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try badge.AddComponent(engine_context, EntityComponents.LayoutComponent{ .mPlacement = .{ .Anchored = .{} } });

    fixture.mHistories.NewPress();
    for ([_]f32{ 5, 10, 15 }) |x| try Histories.RecordDrag(engine_context, badge, "Move Badge", LayoutSystem.MovePinned, .{ badge, engine_context, Vec2(f32){ .x = x, .y = -x }, @as(f32, 0) });
    try std.testing.expectEqual(@as(usize, 1), fixture.MainSteps());

    try badge.ClearLayoutDirty(engine_context);
    _ = try fixture.Undo();
    try std.testing.expectEqual(@as(f32, 0), LayoutSystem.PinOffset(badge).?.x);
    try std.testing.expect(badge.HasComponent(EntityComponents.LayoutDirtyTag));

    try badge.ClearLayoutDirty(engine_context);
    _ = try fixture.Redo();
    try std.testing.expectEqual(@as(f32, 15), LayoutSystem.PinOffset(badge).?.x);
    try std.testing.expectEqual(@as(f32, -15), LayoutSystem.PinOffset(badge).?.y);
    try std.testing.expect(badge.HasComponent(EntityComponents.LayoutDirtyTag));
}

test "a new player and game context are taken away by undo and come back by redo" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const world = fixture.World();

    const player = try Histories.Record(engine_context, world, "New Player", WorldManager.CreatePlayer, .{ world, engine_context, Player.DefaultConfig });
    const game_context = try Histories.Record(engine_context, world, "New Game Context", WorldManager.CreateGameContext, .{ world, engine_context, GameContext.DefaultConfig });
    const player_uuid = player.GetUUID();
    const game_context_uuid = game_context.GetUUID();

    _ = try fixture.Undo();
    _ = try fixture.Undo();
    try std.testing.expect(fixture.Find(Player, player_uuid) == null);
    try std.testing.expect(fixture.Find(GameContext, game_context_uuid) == null);

    _ = try fixture.Redo();
    _ = try fixture.Redo();
    try std.testing.expectEqualStrings("New Player", fixture.Find(Player, player_uuid).?.GetName());
    try std.testing.expectEqualStrings("New Game Context", fixture.Find(GameContext, game_context_uuid).?.GetName());
}

test "a deleted scene comes back with its entities in it, and in the scene stack" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const level = try fixture.World().NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const coin = try fixture.NewEntity(level, "Coin");
    const level_uuid = level.GetUUID();
    const coin_uuid = coin.GetUUID();

    try Histories.Record(engine_context, level, "Delete Level", Scene.Delete, .{ level, engine_context });
    try std.testing.expect(fixture.Find(Scene, level_uuid) == null);
    try std.testing.expect(fixture.Find(Entity, coin_uuid) == null);

    _ = try fixture.Undo();
    const back = fixture.Find(Scene, level_uuid).?;
    try std.testing.expect(back.HasComponent(GameLayerTag));
    const stack = try fixture.World().mSManager.GetSceneStackIDs(engine_context.Scratch());
    try std.testing.expect(std.mem.indexOfScalar(Scene.Type, stack.items, back.mID) != null);
    const coin_back = fixture.Find(Entity, coin_uuid).?;
    try std.testing.expectEqualStrings("Coin", coin_back.GetName());
    try std.testing.expect(coin_back.GetComponent(EntitySceneComponent).?.mScene.Eq(back));

    _ = try fixture.Redo();
    try std.testing.expect(fixture.Find(Scene, level_uuid) == null);
}

test "a duplicate and a new child are taken away by undo and come back by redo" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity(fixture.mScene, "Player");

    const copy = try Histories.Record(engine_context, player, "Duplicate Player", Entity.Duplicate, .{ player, engine_context });
    const child = try Histories.Record(engine_context, player, "New Child of Player", Entity.CreateChild, .{ player, engine_context, .Entity, Entity.DefaultConfig });
    const copy_uuid = copy.GetUUID();
    const child_uuid = child.GetUUID();
    try std.testing.expectEqual(@as(usize, 2), fixture.MainSteps());

    _ = try fixture.Undo();
    _ = try fixture.Undo();
    try std.testing.expect(fixture.Find(Entity, copy_uuid) == null);
    try std.testing.expect(fixture.Find(Entity, child_uuid) == null);
    try std.testing.expect(player.IsActive());

    _ = try fixture.Redo();
    _ = try fixture.Redo();
    try std.testing.expectEqualStrings("Player", fixture.Find(Entity, copy_uuid).?.GetName());
    try std.testing.expect(fixture.Find(Entity, child_uuid) != null);
}

fn Fail(engine_context: *EngineContext, entity: Entity) !void {
    try entity.SetName(engine_context, "Half done");
    return error.Broke;
}

test "an action that fails leaves nothing done and no step" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity(fixture.mScene, "Player");

    try std.testing.expectError(error.Broke, Histories.Record(engine_context, player, "Break", Fail, .{ engine_context, player }));
    try std.testing.expectEqualStrings("Player", player.GetName());
    try std.testing.expectEqual(@as(usize, 0), fixture.MainSteps());
}

test "a new scene is taken out of the scene stack by undo and put back by redo" {
    const fixture = try TestEdits.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const world = fixture.World();

    const level = try Histories.Record(engine_context, world, "New Scene", WorldManager.NewScene, .{ world, engine_context, .GameLayer, Scene.DefaultConfig });
    const level_uuid = level.GetUUID();
    try std.testing.expectEqual(@as(usize, 2), (try world.mSManager.GetSceneStackIDs(engine_context.Scratch())).items.len);

    _ = try fixture.Undo();
    try std.testing.expect(fixture.Find(Scene, level_uuid) == null);
    try std.testing.expectEqual(@as(usize, 1), (try world.mSManager.GetSceneStackIDs(engine_context.Scratch())).items.len);

    _ = try fixture.Redo();
    const back = fixture.Find(Scene, level_uuid).?;
    const stack = try world.mSManager.GetSceneStackIDs(engine_context.Scratch());
    try std.testing.expectEqual(@as(usize, 2), stack.items.len);
    try std.testing.expect(std.mem.indexOfScalar(Scene.Type, stack.items, back.mID) != null);
}
