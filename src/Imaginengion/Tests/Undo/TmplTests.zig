//! Undo of Make Template (Undo/TmplFile.zig, step 6): undo brings the object back and parks the template file in the
//! undo folder, redo puts the file back and deletes the object again; a file Make Template wrote over comes back on
//! undo; a template changed since it was made is left where it is; a step leaving the history deletes what it parked.
//! The calls are the ones EditorProgram.MakeTmpl makes, with the files in a test folder.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Histories = @import("../../Undo/Histories.zig");
const TmplFile = Histories.TmplFile;

const TestTmplUndo = struct {
    mEngineContext: *EngineContext,
    mHistories: Histories = .{},
    mTmpDir: std.testing.TmpDir,
    mScene: Scene = .uninit,

    fn Init() !*TestTmplUndo {
        const self = try std.heap.page_allocator.create(TestTmplUndo);
        self.* = .{
            .mEngineContext = try std.heap.page_allocator.create(EngineContext),
            .mTmpDir = std.testing.tmpDir(.{}),
        };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs and file reads/writes go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        try self.mHistories.Init(engine_context, engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestTmplUndo) void {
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
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A path in the test folder, relative to the working directory
    fn Path(self: *TestTmplUndo, name: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.mEngineContext.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ self.mTmpDir.sub_path, name });
    }

    /// EditorProgram.MakeTmpl's calls, the template written to `name` in the test folder
    fn MakeTmpl(self: *TestTmplUndo, object: anytype, name: []const u8) !void {
        const engine_context = self.mEngineContext;
        const target = Histories.TargetFor(engine_context, object).?;
        const keep_allocator = target.mBuffer.mKeep;
        const abs_path = try self.Path(name);
        var file: ?TmplFile = try TmplFile.Prepare(engine_context, keep_allocator, abs_path, try self.Path(TmplFile.UNDO_FOLDER));
        defer if (file) |*left| left.Abandon(engine_context, keep_allocator);
        try Histories.RecordTmpl(engine_context, target, "Make Template", &file, @TypeOf(object).MakeTmpl, .{ object, engine_context, abs_path, .Abs });
    }

    fn Undo(self: *TestTmplUndo) !bool {
        return Histories.Undo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    fn Redo(self: *TestTmplUndo) !bool {
        return Histories.Redo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    fn Exists(self: *TestTmplUndo, name: []const u8) bool {
        self.mTmpDir.dir.access(self.mEngineContext.Io(), name, .{}) catch return false;
        return true;
    }

    fn Read(self: *TestTmplUndo, name: []const u8) ![]const u8 {
        return self.mTmpDir.dir.readFileAlloc(self.mEngineContext.Io(), name, self.mEngineContext.Scratch(), .unlimited);
    }

    /// How many files are parked in the undo folder
    fn Parked(self: *TestTmplUndo) !usize {
        const io = self.mEngineContext.Io();
        var dir = self.mTmpDir.dir.openDir(io, TmplFile.UNDO_FOLDER, .{ .iterate = true }) catch return 0;
        defer dir.close(io);
        var count: usize = 0;
        var iter = dir.iterate();
        while (try iter.next(io)) |_| count += 1;
        return count;
    }
};

test "undoing Make Template brings the object back and parks the file, redo puts the file back" {
    const fixture = try TestTmplUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const goblin = try fixture.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try goblin.SetName(engine_context, "Goblin");
    const uuid = goblin.GetUUID();

    try fixture.MakeTmpl(goblin, "Goblin.imen");
    try std.testing.expect(fixture.Exists("Goblin.imen"));
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Entity, uuid) == null);

    try std.testing.expect(try fixture.Undo());
    const back = engine_context.mGameWorld.GetObjectByUUID(Entity, uuid).?;
    try std.testing.expectEqualStrings("Goblin", back.GetName());
    try std.testing.expect(!fixture.Exists("Goblin.imen"));
    try std.testing.expectEqual(@as(usize, 1), try fixture.Parked());

    try std.testing.expect(try fixture.Redo());
    try std.testing.expect(fixture.Exists("Goblin.imen"));
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Entity, uuid) == null);
    try std.testing.expectEqual(@as(usize, 0), try fixture.Parked());
}

test "undoing Make Template over a file puts that file back, redo the template" {
    const fixture = try TestTmplUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    try fixture.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = "Goblin.imen", .data = "the old goblin" });
    const goblin = try fixture.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try goblin.SetName(engine_context, "Goblin");

    try fixture.MakeTmpl(goblin, "Goblin.imen");
    const written = try engine_context.Keep().dupe(u8, try fixture.Read("Goblin.imen"));
    defer engine_context.Keep().free(written);
    try std.testing.expect(!std.mem.eql(u8, written, "the old goblin"));

    _ = try fixture.Undo();
    try std.testing.expectEqualStrings("the old goblin", try fixture.Read("Goblin.imen"));
    _ = try fixture.Redo();
    try std.testing.expectEqualStrings(written, try fixture.Read("Goblin.imen"));
    try std.testing.expectEqual(@as(usize, 1), try fixture.Parked());
}

test "a template changed after Make Template is left where it is by undo, and the object still comes back" {
    const fixture = try TestTmplUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const goblin = try fixture.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try goblin.SetName(engine_context, "Goblin");
    const uuid = goblin.GetUUID();

    try fixture.MakeTmpl(goblin, "Goblin.imen");
    try fixture.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = "Goblin.imen", .data = "edited in its own window" });

    _ = try fixture.Undo();
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Entity, uuid) != null);
    try std.testing.expectEqualStrings("edited in its own window", try fixture.Read("Goblin.imen"));
    _ = try fixture.Redo();
    try std.testing.expectEqualStrings("edited in its own window", try fixture.Read("Goblin.imen"));
}

test "a Make Template step leaving the history deletes the file it parked" {
    const fixture = try TestTmplUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const goblin = try fixture.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try goblin.SetName(engine_context, "Goblin");

    try fixture.MakeTmpl(goblin, "Goblin.imen");
    _ = try fixture.Undo();
    try std.testing.expectEqual(@as(usize, 1), try fixture.Parked());
    fixture.mHistories.ClearMain(engine_context);
    try std.testing.expectEqual(@as(usize, 0), try fixture.Parked());
    try std.testing.expect(!fixture.Exists("Goblin.imen"));
}

test "undoing a scene's Make Template brings the scene back with its entities" {
    const fixture = try TestTmplUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const level = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    try level.SetName(engine_context, "Level");
    const goblin = try level.CreateEntity(engine_context, Entity.DefaultConfig);
    try goblin.SetName(engine_context, "Goblin");
    const scene_uuid = level.GetUUID();
    const goblin_uuid = goblin.GetUUID();

    try fixture.MakeTmpl(level, "Level.imsc");
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Scene, scene_uuid) == null);

    _ = try fixture.Undo();
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Scene, scene_uuid) != null);
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Entity, goblin_uuid) != null);
    try std.testing.expect(!fixture.Exists("Level.imsc"));
}
