//! What has changes not saved yet (Undo/HistoryBuffer.zig, StepFiles.zig): a file's version is the newest done step that changed
//! it, saving remembers it, and undo back past the save makes it modified again. Then the same through the editor's
//! histories: an entity's file is its scene's, a player's or game context's the one at the top of its hierarchy.
//! Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const TestBuffer = @import("HistoryTests.zig").TestBuffer;
const Histories = @import("../../Undo/Histories.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const StackPosComponent = @import("../../ECSComponents/SComponents.zig").StackPosComponent;
const UIManager = @import("../../UI/UIManager.zig");
const WorldManager = @import("../../Core/WorldManager.zig");

const SCENE_A: u64 = 100;
const SCENE_B: u64 = 200;

test "a file is modified after a step, saved after MarkSaved, and modified again once undone past the save" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    try std.testing.expect(!buffer.IsModified(SCENE_A));

    _ = try fixture.Push("Rename", SCENE_A, null);
    try std.testing.expect(buffer.IsModified(SCENE_A));
    try std.testing.expect(!buffer.IsModified(SCENE_B));

    try buffer.MarkSaved(SCENE_A);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    fixture.Undo();
    try std.testing.expect(buffer.IsModified(SCENE_A));
    fixture.Redo();
    try std.testing.expect(!buffer.IsModified(SCENE_A));
}

test "a file saved, then a step on another file, then undoing it, stays saved" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Rename", SCENE_A, null);
    try buffer.MarkSaved(SCENE_A);
    _ = try fixture.Push("Rename", SCENE_B, null);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    try std.testing.expect(buffer.IsModified(SCENE_B));
    fixture.Undo();
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    try std.testing.expect(!buffer.IsModified(SCENE_B));
}

test "a saved file stays saved when the step it was saved at is dropped off the old end" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    buffer.mLimit = 2;
    _ = try fixture.Push("Rename", SCENE_A, null);
    try buffer.MarkSaved(SCENE_A);
    _ = try fixture.Push("Rename", SCENE_B, null);
    _ = try fixture.Push("Rename", SCENE_B, null);
    try std.testing.expectEqual(@as(usize, 2), buffer.mSteps.items.len);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
}

test "a drag merged into the step a file was saved at makes it modified" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Rename", SCENE_A, 5);
    try buffer.MarkSaved(SCENE_A);
    _ = try fixture.Push("Rename", SCENE_A, 5);
    try std.testing.expectEqual(@as(usize, 1), buffer.mSteps.items.len);
    try std.testing.expect(buffer.IsModified(SCENE_A));
}

test "a saved file whose step was undone, then replaced by a new step, stays modified" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Rename", SCENE_A, null);
    try buffer.MarkSaved(SCENE_A);
    fixture.Undo();
    _ = try fixture.Push("Rename", SCENE_A, null);
    try std.testing.expect(buffer.IsModified(SCENE_A));
    fixture.Undo();
    try std.testing.expect(buffer.IsModified(SCENE_A));
}

test "Clear forgets what was modified and saved" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Rename", SCENE_A, null);
    buffer.Clear(fixture.mEngineContext);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
}

test "steps dropped because they can't be gone over any more leave their files as saved or not as they were" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Rename", SCENE_A, null);
    try buffer.MarkSaved(SCENE_A);
    _ = try fixture.Push("Rename", SCENE_B, null);
    _ = try fixture.Push("Rename", SCENE_A, null);
    fixture.Undo();
    buffer.DropSteps(fixture.mEngineContext);
    try std.testing.expectEqual(@as(usize, 0), buffer.mEntries);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    try std.testing.expect(buffer.IsModified(SCENE_B));
}

/// The game world with the editor's histories on it
const TestWorld = struct {
    mEngineContext: *EngineContext,
    mHistories: Histories = .{},

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs are drawn from the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        self.mHistories.Init(engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mSerializer.Deinit(keep_allocator);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }
};

fn Rename(engine_context: *EngineContext, object: anytype, name: []const u8) anyerror!void {
    try object.SetName(engine_context, name);
}

test "an edit to an entity marks its scene, and only its scene, as modified" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const level = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const menu = try engine_context.mGameWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const goblin = try level.CreateEntity(engine_context, Entity.DefaultConfig);

    try Histories.Record(engine_context, goblin, "Rename", Rename, .{ engine_context, goblin, "Goblin" });
    try std.testing.expect(Histories.IsModified(engine_context, level));
    try std.testing.expect(!Histories.IsModified(engine_context, menu));
    try std.testing.expectEqual(@as(usize, 1), (try Histories.Modified(Scene, engine_context, engine_context.Scratch())).len);

    Histories.MarkSaved(engine_context, level);
    try std.testing.expect(!Histories.IsModified(engine_context, level));
    try std.testing.expectEqual(@as(usize, 0), (try Histories.Modified(Scene, engine_context, engine_context.Scratch())).len);
}

test "an edit to a child player or game context marks the one at the top of its hierarchy as modified" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const team = try engine_context.mGameWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    const member = try team.CreateChild(engine_context, .Entity, Player.DefaultConfig);
    const rules = try engine_context.mGameWorld.CreateGameContext(engine_context, GameContext.DefaultConfig);
    const round = try rules.CreateChild(engine_context, .Entity, GameContext.DefaultConfig);

    try Histories.Record(engine_context, member, "Rename", Rename, .{ engine_context, member, "Member" });
    try Histories.Record(engine_context, round, "Rename", Rename, .{ engine_context, round, "Round" });
    try std.testing.expect(Histories.IsModified(engine_context, team));
    try std.testing.expect(Histories.IsModified(engine_context, member));
    try std.testing.expect(Histories.IsModified(engine_context, rules));
    try std.testing.expectEqual(@as(usize, 1), (try Histories.Modified(Player, engine_context, engine_context.Scratch())).len);
    try std.testing.expectEqual(@as(usize, 1), (try Histories.Modified(GameContext, engine_context, engine_context.Scratch())).len);
}

test "moving a player from one hierarchy to another marks both as modified" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const red = try engine_context.mGameWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    const blue = try engine_context.mGameWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    const member = try red.CreateChild(engine_context, .Entity, Player.DefaultConfig);
    Histories.MarkSaved(engine_context, red);
    Histories.MarkSaved(engine_context, blue);

    try Histories.Record(engine_context, member, "Move", Player.SetParent, .{ member, engine_context, blue });
    try std.testing.expect(Histories.IsModified(engine_context, red));
    try std.testing.expect(Histories.IsModified(engine_context, blue));
}

test "deleting an entity, or something under it, marks its scene, and deleting a scene none of the others" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const world = &engine_context.mGameWorld;
    const level = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const other = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const goblin = try level.CreateEntity(engine_context, Entity.DefaultConfig);
    const sword = try goblin.CreateChild(engine_context, .Entity, Entity.DefaultConfig);

    for ([_]Entity{ sword, goblin }) |entity| {
        try Histories.Record(engine_context, entity, "Delete", Entity.Delete, .{ entity, engine_context });
        try std.testing.expect(Histories.IsModified(engine_context, level));
        Histories.MarkSaved(engine_context, level);
    }
    //its place in the stack changes the others' too, which isn't in their files
    try Histories.Record(engine_context, level, "Delete", Scene.Delete, .{ level, engine_context });
    try std.testing.expect(!Histories.IsModified(engine_context, other));

    //one just made isn't in any file yet
    const made = try Histories.Record(engine_context, world, "New Scene", WorldManager.NewScene, .{ world, engine_context, .GameLayer, Scene.DefaultConfig });
    try std.testing.expect(Histories.IsModified(engine_context, made) and !Histories.IsModified(engine_context, other));
}

test "moving a scene in the stack marks those whose priority changed, and undo puts the order back" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const world = &engine_context.mGameWorld;
    var scenes: [3]Scene = undefined;
    for (&scenes) |*scene| {
        scene.* = try world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        Histories.MarkSaved(engine_context, scene.*);
    }
    const top = scenes[2].GetComponent(StackPosComponent).?.mPosition;
    const before = try engine_context.Scratch().dupe(Scene.Type, (try world.GetSceneStackIDs(engine_context.Scratch())).items);

    //the others' places change, their priorities don't
    try Histories.Record(engine_context, scenes[0], "Move Scene", WorldManager.MoveScene, .{ world, engine_context.Scratch(), scenes[0], top });
    try std.testing.expect(Histories.IsModified(engine_context, scenes[0]));
    try std.testing.expect(!Histories.IsModified(engine_context, scenes[1]) and !Histories.IsModified(engine_context, scenes[2]));

    //no priority is free between the two: the one above goes up too
    try Histories.Record(engine_context, scenes[1], "Move Scene", WorldManager.MoveScene, .{ world, engine_context.Scratch(), scenes[1], top - 1 });
    try std.testing.expect(Histories.IsModified(engine_context, scenes[1]) and !Histories.IsModified(engine_context, scenes[2]));
    try std.testing.expectEqual(2, scenes[0].GetComponent(StackPosComponent).?.mPriority);

    for (0..2) |_| _ = try Histories.Undo(engine_context, fixture.mHistories.Main(engine_context));
    try std.testing.expectEqualSlices(Scene.Type, before, (try world.GetSceneStackIDs(engine_context.Scratch())).items);
    for (scenes) |scene| try std.testing.expectEqual(0, scene.GetComponent(StackPosComponent).?.mPriority);
}

fn SetWheelStep(element: @import("../../ECSObjects/UIElement.zig"), step: f32) void {
    element.GetComponentMut(UIComponents.ScrollComponent).?.mWheelStep = step;
}

test "an edit to an entity's UI element, or a script put on it, marks its scene" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const level = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const list = try level.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try list.AddComponent(engine_context, EntityComponents.UIElementComponent{});
    const element = UIManager.ElementOf(list).?;
    _ = try element.AddComponent(engine_context, UIComponents.ScrollComponent{});

    Histories.Record(engine_context, element, "Edit Scroll", SetWheelStep, .{ element, 3 });
    try std.testing.expect(Histories.IsModified(engine_context, level));
    try std.testing.expect(try Histories.Undo(engine_context, fixture.mHistories.Main(engine_context)));
    try std.testing.expect(!Histories.IsModified(engine_context, level));
    try std.testing.expect(element.GetComponent(UIComponents.ScrollComponent).?.mWheelStep != 3);

    _ = try Histories.Record(engine_context, list, "Add Script", Entity.AddScript, .{ list, engine_context, @import("../../ECSObjects/AssetHandle.zig").uninit });
    try std.testing.expect(Histories.IsModified(engine_context, level));
}
