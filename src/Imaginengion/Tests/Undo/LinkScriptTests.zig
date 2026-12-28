//! Undo of what changes outside a transaction's copies (Undo/Recorder.zig, step 5): where an object sits among its
//! parent's children, and its scripts with their variables, by name. No DLL is built: the script is exported
//! in-process (ScriptExport.Exports) and put straight onto an asset, as ScriptValuesTests does.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Histories = @import("../../Undo/Histories.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const ScriptComponent = @import("../../ECSComponents/EComponents.zig").ScriptComponent;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");

const Chaser = struct {
    mTarget: Entity = .uninit,
    mSpeed: f32 = 7.0,

    pub fn OnGameTick(_: *Chaser, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const ChaserExports = ScriptExport.Exports(Chaser, "Chaser", &.{});
const CHASER_PATH = "C:/UndoTests/Chaser.zig";

const TestUndoWorld = struct {
    mEngineContext: *EngineContext,
    mHistories: Histories = .{},
    mScene: Scene = .uninit,
    mChaser: AssetHandle = .uninit,

    fn Init() !*TestUndoWorld {
        const self = try std.heap.page_allocator.create(TestUndoWorld);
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
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mChaser = try self.MakeChaserAsset();
        return self;
    }

    fn Deinit(self: *TestUndoWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        self.mChaser.ReleaseAsset();
        //the scripts give their variables back to the assets first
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

    /// A loaded script asset running Chaser, found by its path as a file's would be. The handle is the caller's
    fn MakeChaserAsset(self: *TestUndoWorld) !AssetHandle {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        const keep_allocator = engine_context.Keep();
        const asset_id = try asset_manager.mECSManager.CreateEntity();
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
        var file_meta_data = Assets.FileMetaData{ .mPathType = .Abs };
        _ = try file_meta_data.mRelPath.print(keep_allocator, CHASER_PATH, .{});
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, ScriptAsset{ ._Info = &ChaserExports.info });
        try asset_manager.AddUUID(asset_manager.mECSManager.Keep(), std.hash.Fnv1a_64.hash(CHASER_PATH), asset_id);
        return .{ .mID = asset_id, .mManager = asset_manager };
    }

    fn NewEntity(self: *TestUndoWorld, name: []const u8) !Entity {
        const entity = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        try entity.SetName(self.mEngineContext, name);
        return entity;
    }

    fn NewChild(self: *TestUndoWorld, parent: Entity, name: []const u8) !Entity {
        const child = try parent.CreateChild(self.mEngineContext, .Entity, Entity.DefaultConfig);
        try child.SetName(self.mEngineContext, name);
        return child;
    }

    fn AddChaser(self: *TestUndoWorld, entity: Entity) !Entity {
        self.mChaser.RetainAsset();
        return try ECSObject.Core(Entity).AddScript(entity, self.mEngineContext, self.mChaser);
    }

    fn Undo(self: *TestUndoWorld) !bool {
        return Histories.Undo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    fn Redo(self: *TestUndoWorld) !bool {
        return Histories.Redo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    fn Find(self: *TestUndoWorld, uuid: u64) ?Entity {
        return self.mEngineContext.mGameWorld.GetObjectByUUID(Entity, uuid);
    }
};

/// The names of `parent`'s children, in order, as one string ("A B C")
fn ChildNames(engine_context: *EngineContext, parent: Entity) ![]const u8 {
    var names: std.ArrayList(u8) = .empty;
    var iter = parent.GetIterator(.Child);
    while (iter.next()) |child| {
        if (names.items.len > 0) try names.append(engine_context.Scratch(), ' ');
        try names.appendSlice(engine_context.Scratch(), child.GetName());
    }
    return names.items;
}

fn ScriptsOf(engine_context: *EngineContext, object: Entity) ![]Entity {
    var scripts: std.ArrayList(Entity) = .empty;
    var iter = object.GetIterator(.Script);
    while (iter.next()) |script| try scripts.append(engine_context.Scratch(), script);
    return scripts.items;
}

fn ChaserOf(script: Entity) *Chaser {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

test "an undone move puts a child back under its old parent, in its old place, and redo moves it again" {
    const fixture = try TestUndoWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const parent = try fixture.NewEntity("P");
    _ = try fixture.NewChild(parent, "A");
    const b = try fixture.NewChild(parent, "B");
    _ = try fixture.NewChild(parent, "C");

    try Histories.Record(engine_context, b, "Move B", Entity.SetParent, .{ b, engine_context, null });
    try std.testing.expectEqualStrings("A C", try ChildNames(engine_context, parent));

    _ = try fixture.Undo();
    try std.testing.expectEqualStrings("A B C", try ChildNames(engine_context, parent));
    _ = try fixture.Redo();
    try std.testing.expectEqualStrings("A C", try ChildNames(engine_context, parent));
    try std.testing.expect(b.GetParent() == null);
}

fn MoveFirst(engine_context: *EngineContext, child: Entity, first: Entity) !void {
    try child.MoveBefore(engine_context, first);
}

test "an undone reorder among siblings puts the old order back" {
    const fixture = try TestUndoWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const parent = try fixture.NewEntity("P");
    const a = try fixture.NewChild(parent, "A");
    _ = try fixture.NewChild(parent, "B");
    const c = try fixture.NewChild(parent, "C");

    try Histories.Record(engine_context, c, "Move C", MoveFirst, .{ engine_context, c, a });
    try std.testing.expectEqualStrings("C A B", try ChildNames(engine_context, parent));
    _ = try fixture.Undo();
    try std.testing.expectEqualStrings("A B C", try ChildNames(engine_context, parent));
}

test "a deleted child comes back under its parent in its place, with its own children" {
    const fixture = try TestUndoWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const parent = try fixture.NewEntity("P");
    _ = try fixture.NewChild(parent, "A");
    const b = try fixture.NewChild(parent, "B");
    _ = try fixture.NewChild(b, "B1");
    _ = try fixture.NewChild(b, "B2");
    _ = try fixture.NewChild(parent, "C");
    const b_uuid = b.GetUUID();

    try Histories.Record(engine_context, b, "Delete B", Entity.Delete, .{ b, engine_context });
    try std.testing.expectEqualStrings("A C", try ChildNames(engine_context, parent));

    _ = try fixture.Undo();
    try std.testing.expectEqualStrings("A B C", try ChildNames(engine_context, parent));
    try std.testing.expectEqualStrings("B1 B2", try ChildNames(engine_context, fixture.Find(b_uuid).?));
}

test "a deleted object's scripts come back with their variables, and point at what they pointed at" {
    const fixture = try TestUndoWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const target = try fixture.NewEntity("Target");
    const chaser = try fixture.NewEntity("Chaser");
    const script = try fixture.AddChaser(chaser);
    ChaserOf(script).mSpeed = 3;
    ChaserOf(script).mTarget = target;
    const chaser_uuid = chaser.GetUUID();

    try Histories.Record(engine_context, chaser, "Delete Chaser", Entity.Delete, .{ chaser, engine_context });
    _ = try fixture.Undo();

    const back = fixture.Find(chaser_uuid).?;
    const scripts = try ScriptsOf(engine_context, back);
    try std.testing.expectEqual(@as(usize, 1), scripts.len);
    try std.testing.expectEqual(@as(f32, 3), ChaserOf(scripts[0]).mSpeed);
    try std.testing.expect(ChaserOf(scripts[0]).mTarget.Eq(target));
}

fn EditSpeed(script: Entity, speed: f32) void {
    const instance = ScriptValues.ForEdit(script).?;
    @as(*Chaser, @ptrCast(@alignCast(instance.mData))).mSpeed = speed;
}

test "undoing a script variable's edit puts the old value back, and redo the new one" {
    const fixture = try TestUndoWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const chaser = try fixture.NewEntity("Chaser");
    const script = try fixture.AddChaser(chaser);

    Histories.Record(engine_context, script, "Edit Speed", EditSpeed, .{ script, 12 });
    try std.testing.expectEqual(@as(usize, 1), fixture.mHistories.mMain.mSteps.items.len);

    _ = try fixture.Undo();
    try std.testing.expectEqual(@as(f32, 7), ChaserOf((try ScriptsOf(engine_context, chaser))[0]).mSpeed);
    _ = try fixture.Redo();
    try std.testing.expectEqual(@as(f32, 12), ChaserOf((try ScriptsOf(engine_context, chaser))[0]).mSpeed);
}

fn AddChaserTo(fixture: *TestUndoWorld, entity: Entity) !void {
    _ = try fixture.AddChaser(entity);
}

test "undoing an added script takes it off, undoing a deleted one puts it back with its variables" {
    const fixture = try TestUndoWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const chaser = try fixture.NewEntity("Chaser");

    try Histories.Record(engine_context, chaser, "Add Script", AddChaserTo, .{ fixture, chaser });
    try std.testing.expectEqual(@as(usize, 1), (try ScriptsOf(engine_context, chaser)).len);
    _ = try fixture.Undo();
    try std.testing.expectEqual(@as(usize, 0), (try ScriptsOf(engine_context, chaser)).len);
    _ = try fixture.Redo();
    const script = (try ScriptsOf(engine_context, chaser))[0];
    ChaserOf(script).mSpeed = 5;

    try Histories.Record(engine_context, script, "Delete Script", Entity.Delete, .{ script, engine_context });
    try std.testing.expectEqual(@as(usize, 0), (try ScriptsOf(engine_context, chaser)).len);
    _ = try fixture.Undo();
    const back = try ScriptsOf(engine_context, chaser);
    try std.testing.expectEqual(@as(usize, 1), back.len);
    try std.testing.expectEqual(@as(f32, 5), ChaserOf(back[0]).mSpeed);
}
