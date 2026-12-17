//! What has changes not saved yet (Undo/HistoryBuffer.zig, step 7): a file's version is the newest done step that changed
//! it, saving remembers it, and undo back past the save makes it modified again. Then the same through the editor's
//! histories: an entity's file is its scene's, a player's or game context's the one at the top of its hierarchy.
//! Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const HistoryECS = @import("../../Undo/HistoryECS.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");
const Histories = @import("../../Undo/Histories.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const NameComponent = @import("../../ECSComponents/EComponents.zig").NameComponent;

const SCENE_A: u64 = 100;
const SCENE_B: u64 = 200;

/// A history and one buffer on it, as HistoryTests has
const TestBuffer = struct {
    mEngineContext: *EngineContext,
    mHistory: HistoryECS = .empty,
    mBuffer: HistoryBuffer = undefined,

    fn Init() !*TestBuffer {
        const self = try std.heap.page_allocator.create(TestBuffer);
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        self.* = .{ .mEngineContext = engine_context };
        try self.mHistory.Init(engine_context, engine_context.Keep());
        self.mBuffer = .Init(&self.mHistory, engine_context.Keep());
        return self;
    }

    fn Deinit(self: *TestBuffer) !void {
        const engine_context = self.mEngineContext;
        self.mBuffer.Deinit(engine_context);
        self.mHistory.Deinit(engine_context);
        const leak_check = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
        try std.testing.expect(leak_check == .ok);
    }

    fn NamedCopy(self: *TestBuffer, text: []const u8) !HistoryECS.CopyID {
        const engine_context = self.mEngineContext;
        var name: NameComponent = .empty;
        defer name.Deinit(engine_context, engine_context.Keep());
        try name.mName.appendSlice(engine_context.Keep(), text);
        const copy = try self.mHistory.Create(.Entity);
        try self.mHistory.Put(engine_context, .Entity, copy, &name);
        return copy;
    }

    /// A step renaming entity `uuid` in scene `scene`, made in `press`
    fn Rename(self: *TestBuffer, scene: u64, uuid: u64, press: ?u32) !void {
        const row: HistoryBuffer.Row = .{
            .mKind = .Entity,
            .mUUID = uuid,
            .mBefore = try self.NamedCopy("before"),
            .mAfter = try self.NamedCopy("after"),
            .mScene = scene,
        };
        try self.mBuffer.Push(self.mEngineContext, "Rename", &.{row}, press);
    }
};

test "a file is modified after a step, saved after MarkSaved, and modified again once undone past the save" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    try std.testing.expect(!buffer.IsModified(SCENE_A));

    try fixture.Rename(SCENE_A, 1, null);
    try std.testing.expect(buffer.IsModified(SCENE_A));
    try std.testing.expect(!buffer.IsModified(SCENE_B));

    try buffer.MarkSaved(SCENE_A);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    _ = buffer.Undo();
    try std.testing.expect(buffer.IsModified(SCENE_A));
    _ = buffer.Redo();
    try std.testing.expect(!buffer.IsModified(SCENE_A));
}

test "a file saved, then a step on another file, then undoing it, stays saved" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    try fixture.Rename(SCENE_A, 1, null);
    try buffer.MarkSaved(SCENE_A);
    try fixture.Rename(SCENE_B, 2, null);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    try std.testing.expect(buffer.IsModified(SCENE_B));
    _ = buffer.Undo();
    try std.testing.expect(!buffer.IsModified(SCENE_A));
    try std.testing.expect(!buffer.IsModified(SCENE_B));
}

test "a saved file stays saved when the step it was saved at is dropped off the old end" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    buffer.mLimit = 2;
    try fixture.Rename(SCENE_A, 1, null);
    try buffer.MarkSaved(SCENE_A);
    try fixture.Rename(SCENE_B, 2, null);
    try fixture.Rename(SCENE_B, 3, null);
    try std.testing.expectEqual(@as(usize, 2), buffer.mSteps.items.len);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
}

test "a drag merged into the step a file was saved at makes it modified" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    try fixture.Rename(SCENE_A, 1, 5);
    try buffer.MarkSaved(SCENE_A);
    try fixture.Rename(SCENE_A, 1, 5);
    try std.testing.expectEqual(@as(usize, 1), buffer.mSteps.items.len);
    try std.testing.expect(buffer.IsModified(SCENE_A));
}

test "a saved file whose step was undone, then replaced by a new step, stays modified" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    try fixture.Rename(SCENE_A, 1, null);
    try buffer.MarkSaved(SCENE_A);
    _ = buffer.Undo();
    try fixture.Rename(SCENE_A, 2, null);
    try std.testing.expect(buffer.IsModified(SCENE_A));
    _ = buffer.Undo();
    try std.testing.expect(buffer.IsModified(SCENE_A));
}

test "Clear forgets what was modified and saved" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    try fixture.Rename(SCENE_A, 1, null);
    buffer.Clear(fixture.mEngineContext);
    try std.testing.expect(!buffer.IsModified(SCENE_A));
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
        try self.mHistories.Init(engine_context, engine_context.Keep());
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
