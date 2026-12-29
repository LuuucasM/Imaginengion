//! Scripts and data files that are still compiling in the background (async loading plan, step 2): what is on an object
//! meanwhile, that the values saved for it survive a save, a copy, an undo and a script that never compiles, and that it
//! all comes right once it has compiled. Compiles are pretend ones (Compiling), but for the last test's.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const DataAsset = Assets.DataAsset;
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScriptComponent = EntityComponents.ScriptComponent;
const DataComponent = EntityComponents.DataComponent;
const OnGameTickScript = EntityComponents.OnGameTickScript;
const UntypedScriptTag = EntityComponents.UntypedScriptTag;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const Histories = @import("../../Undo/Histories.zig");
const Tmpl = @import("../../Scripts/Tmpl.zig").Tmpl;
const Compiling = @import("Compiling.zig");

const Chaser = struct {
    mTarget: Entity = .uninit,
    mSpeed: f32 = 7.0,

    pub fn OnGameTick(_: *Chaser, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const ChaserExports = ScriptExport.Exports(Chaser, "Chaser", &.{});

const Looks = struct {
    Holder: Entity = .uninit,
    Damage: f32 = 5,
};
const LooksExports = ScriptExport.DataExports(Looks, "Looks", &.{});

pub const TestWorld = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,
    mHistories: Histories = .{},
    mLevel: Scene = undefined,
    /// where what is saved to a file goes, so a load never finds the original
    mSource: Scene = undefined,
    mChaser: AssetHandle = .uninit,
    mLooks: AssetHandle = .uninit,
    mCompiling: ?Compiling = null,

    pub fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mTmpDir = std.testing.tmpDir(.{}) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{ .concurrent_limit = .nothing, .async_limit = .nothing });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mAssetWorld.Init(engine_context);
        engine_context.mAssetEntityScene = try engine_context.mAssetWorld.NewScene(engine_context, .GameLayer, Scene.BlankConfig);
        try engine_context.mGameWorld.Init(engine_context);
        try engine_context.mSimulateWorld.Init(engine_context);
        engine_context.mSimulateWorld.mPlayed = true;
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mTmplEditWorld.Init(engine_context);
        self.mHistories.Init(engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        self.mLevel = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mSource = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mChaser = try self.CodeFile("Chaser.zig");
        self.mLooks = try self.CodeFile("Looks.zig");
        return self;
    }

    pub fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        if (self.mCompiling) |*compiling| compiling.End();
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        self.mChaser.ReleaseAsset();
        self.mLooks.ReleaseAsset();
        engine_context.mTmplEditWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mAssetWorld.clearAndFree(engine_context, .All);
        engine_context.mSerializer.Deinit(keep_allocator);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        engine_context.mAssetWorld.Deinit(engine_context);
        std.testing.expect(engine_context._Internal.KeepHeap.deinit() == .ok) catch @panic("something was left behind");
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn TmpPath(self: *TestWorld, file_name: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.mEngineContext.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ self.mTmpDir.sub_path, file_name });
    }

    fn CodeFile(self: *TestWorld, file_name: []const u8) !AssetHandle {
        const engine_context = self.mEngineContext;
        try self.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = file_name, .data = "//only named, never compiled" });
        return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = try self.TmpPath(file_name), .path_type = .Eng } });
    }

    fn Sync(self: *TestWorld) !void {
        const engine_context = self.mEngineContext;
        try ScriptsProcessor.SyncScripts(engine_context, &.{ &engine_context.mGameWorld, &engine_context.mEditorWorld, &engine_context.mTmplEditWorld, &engine_context.mAssetWorld });
    }

    /// Writes an entity file with a child (UUID 22) and Chaser pointing at it with a speed of 3.5, and with a Looks the
    /// same way, `Damage` 9
    fn WriteFile(self: *TestWorld, file_name: []const u8) ![]const u8 {
        const text = try std.fmt.allocPrint(self.mEngineContext.Scratch(),
            \\{{
            \\  "UUIDComponent": {{ "UUID": 11 }},
            \\  "NameComponent": {{ "Name": "Goblin" }},
            \\  "DataComponent": {{ "File": {{ "Path": "{s}", "PathType": "Eng" }}, "Values": {{ "Holder": 22, "Damage": 9 }} }},
            \\  "Scripts": [ {{ "Script": {{ "Path": "{s}", "PathType": "Eng" }}, "Values": {{ "mTarget": 22, "mSpeed": 3.5 }} }} ],
            \\  "Children": [ {{ "UUIDComponent": {{ "UUID": 22 }}, "NameComponent": {{ "Name": "Sword" }} }} ]
            \\}}
        , .{ try self.TmpPath("Looks.zig"), try self.TmpPath("Chaser.zig") });
        try self.mTmpDir.dir.writeFile(self.mEngineContext.Io(), .{ .sub_path = file_name, .data = text });
        return try self.TmpPath(file_name);
    }

    fn Load(self: *TestWorld, path: []const u8) !Entity {
        const entity = try self.mLevel.CreateEntity(self.mEngineContext, Entity.BlankConfig);
        try TextSerializer.DeserializeECSObj(self.mEngineContext, entity, path);
        return entity;
    }

    fn Saved(self: *TestWorld, entity: Entity) ![]const u8 {
        const scratch = self.mEngineContext.Scratch();
        var out: std.Io.Writer.Allocating = .init(scratch);
        var jw: std.json.Stringify = .{ .writer = &out.writer };
        try TextSerializer.WriteObject(&jw, scratch, entity);
        return out.written();
    }

    fn BothCompiled(self: *TestWorld) !void {
        try self.mCompiling.?.Compiled(ScriptAsset, self.mChaser, &ChaserExports.info);
        try self.mCompiling.?.Compiled(DataAsset, self.mLooks, &LooksExports.info);
        try self.Sync();
    }
};

fn ScriptOf(entity: Entity) Entity {
    var iter = entity.GetIterator(.Script);
    return iter.next().?;
}

fn ChildOf(entity: Entity) Entity {
    var iter = entity.GetIterator(.Child);
    return iter.next().?;
}

fn ChaserOf(entity: Entity) ?*Chaser {
    const instance = ScriptValues.InstanceOf(ScriptOf(entity).GetComponent(ScriptComponent).?) orelse return null;
    return @ptrCast(@alignCast(instance.mData));
}

fn LooksOf(entity: Entity) ?*Looks {
    const instance = entity.GetComponent(DataComponent).?.Values() orelse return null;
    return @ptrCast(@alignCast(instance.mData));
}

/// That both have their saved values, and point at `child`
fn ExpectReady(entity: Entity, child: Entity) !void {
    const chaser = ChaserOf(entity).?;
    try std.testing.expectEqual(@as(f32, 3.5), chaser.mSpeed);
    try std.testing.expectEqual(child.mID, chaser.mTarget.mID);
    try std.testing.expect(ScriptOf(entity).HasComponent(OnGameTickScript));
    try std.testing.expect(!ScriptOf(entity).HasComponent(UntypedScriptTag));
    const looks = LooksOf(entity).?;
    try std.testing.expectEqual(@as(f32, 9), looks.Damage);
    try std.testing.expectEqual(child.mID, looks.Holder.mID);
}

fn ExpectSaved(text: []const u8) !void {
    for ([_][]const u8{ "\"mTarget\":22", "\"mSpeed\":3.5", "\"Holder\":22", "\"Damage\":9" }) |value| {
        try std.testing.expect(std.mem.indexOf(u8, text, value) != null);
    }
}

test "an object loaded while its script and data file compile is there without them, and gets its saved values once they have" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);

    const goblin = try world.Load(try world.WriteFile("Goblin.imen"));
    try std.testing.expectEqual(@as(usize, 2), world.mEngineContext.mAssetManager.NumLoading());
    try std.testing.expect(ChaserOf(goblin) == null and LooksOf(goblin) == null);
    try std.testing.expect(ScriptOf(goblin).HasComponent(UntypedScriptTag));

    //saved meanwhile, what was saved for them is still in the file
    try ExpectSaved(try world.Saved(goblin));

    try world.BothCompiled();
    try ExpectReady(goblin, ChildOf(goblin));
    try ExpectSaved(try world.Saved(goblin));
    try std.testing.expect(!ScriptOf(goblin).GetComponent(ScriptComponent).?.mWaiting.IsSet());
}

test "a script that doesn't compile keeps its saved values through a save, for when it does" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);
    const goblin = try world.Load(try world.WriteFile("Goblin.imen"));
    try world.mCompiling.?.DidNotCompile(ScriptAsset, world.mChaser);
    try world.mCompiling.?.DidNotCompile(DataAsset, world.mLooks);
    try world.Sync();
    try std.testing.expect(ChaserOf(goblin) == null and LooksOf(goblin) == null);
    try ExpectSaved(try world.Saved(goblin));

    //both files changed: they are asked for again, and compile this time
    const engine_context = world.mEngineContext;
    for ([_]AssetHandle{ world.mChaser, world.mLooks }) |handle| {
        try engine_context.mAssetManager.mECSManager.RemoveComponentSync(engine_context, handle.mID, @import("../../ECSManagers/AManager.zig").ECSManagerT.ComponentInd(Assets.LoadEndedComponent));
        try engine_context.mAssetManager.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .FileUpdate = .{ .mAssetID = handle.mID } });
    }
    try engine_context.mAssetManager.ProcessDestroyedAssets(engine_context);
    try world.Sync();
    try std.testing.expectEqual(@as(usize, 2), engine_context.mAssetManager.NumLoading());
    //what the start of AManager.OnUpdate does
    try engine_context.mAssetManager.ClearFileChanged(engine_context);
    try world.BothCompiled();
    try ExpectReady(goblin, ChildOf(goblin));
}

test "copies made while a script compiles each point at what was copied with them, and an original at its own" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);
    const engine_context = world.mEngineContext;
    const path = try world.WriteFile("Goblin.imen");
    const goblin = try world.Load(path);

    const duplicate = try goblin.Duplicate(engine_context);
    const again = try duplicate.Duplicate(engine_context);
    //a template's copies have no UUIDs to find anything by
    var file = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = path, .path_type = .Eng } });
    defer file.ReleaseAsset();
    const tmpl: Tmpl(Entity) = .{ .mFile = file };
    const spawned = try tmpl.Spawn(engine_context, world.mLevel);
    try std.testing.expect(ChaserOf(duplicate) == null and ChaserOf(spawned) == null);

    try world.BothCompiled();
    for ([_]Entity{ goblin, duplicate, again, spawned }) |entity| try ExpectReady(entity, ChildOf(entity));
    //a duplicate is saved pointing at its own too
    const own = try std.fmt.allocPrint(engine_context.Scratch(), "\"mTarget\":{d}", .{ChildOf(duplicate).GetUUID()});
    try std.testing.expect(std.mem.indexOf(u8, try world.Saved(duplicate), own) != null);
    //and one made now, of the template loaded before the script was
    const late = try tmpl.Spawn(engine_context, world.mLevel);
    try ExpectReady(late, ChildOf(late));
}

test "a copy made in the moment a template's script has compiled points at its own parts, not the template's" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);
    const engine_context = world.mEngineContext;
    var file = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = try world.WriteFile("Goblin.imen"), .path_type = .Eng } });
    defer file.ReleaseAsset();
    _ = try file.GetAsset(engine_context, Assets.EntityAsset, .Now);
    try world.mCompiling.?.Compiled(ScriptAsset, world.mChaser, &ChaserExports.info);
    try world.mCompiling.?.Compiled(DataAsset, world.mLooks, &LooksExports.info);

    //before anything has set the template up with them (SyncScripts)
    const spawned = try (Tmpl(Entity){ .mFile = file }).Spawn(engine_context, world.mLevel);
    try ExpectReady(spawned, ChildOf(spawned));
}

test "deleting an object while its script compiles, and undoing it, brings its saved values back with it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);
    const engine_context = world.mEngineContext;
    const goblin = try world.Load(try world.WriteFile("Goblin.imen"));

    try Histories.Record(engine_context, goblin, "Delete Goblin", Entity.Delete, .{ goblin, engine_context });
    var callbacks: std.DoublyLinkedList = .{};
    try engine_context.mGameWorld.ProcessEvents(@import("../../Events/EManagerData.zig"), .EndOfFrame, engine_context, &callbacks);
    try engine_context.mGameWorld.ProcessEvents(@import("../../Events/ECSEventData.zig"), .EndOfFrame, engine_context, &callbacks);
    try std.testing.expect(engine_context.mGameWorld.GetObjectByUUID(Entity, 11) == null);

    try std.testing.expect(try Histories.Undo(engine_context, world.mHistories.Main(engine_context)));
    const back = engine_context.mGameWorld.GetObjectByUUID(Entity, 11).?;
    try ExpectSaved(try world.Saved(back));
    try world.BothCompiled();
    try ExpectReady(back, ChildOf(back));
}

/// Both files change, as AManager.OnUpdate notices it, and the scripts are caught up with that
fn ChangeBoth(world: *TestWorld) !void {
    const engine_context = world.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    const load_ended = @import("../../ECSManagers/AManager.zig").ECSManagerT.ComponentInd(Assets.LoadEndedComponent);
    for ([_]AssetHandle{ world.mChaser, world.mLooks }) |handle| {
        try asset_manager.mECSManager.RemoveComponentSync(engine_context, handle.mID, load_ended);
        try asset_manager.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .FileUpdate = .{ .mAssetID = handle.mID } });
    }
    try asset_manager.ProcessDestroyedAssets(engine_context);
    try world.Sync();
    try asset_manager.ClearFileChanged(engine_context);
}

test "a script and data file only a deleted object has are built again when they change, for undo to bring it back with" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);
    const engine_context = world.mEngineContext;
    const goblin = try world.Load(try world.WriteFile("Goblin.imen"));
    try world.BothCompiled();
    try Histories.Record(engine_context, goblin, "Delete Goblin", Entity.Delete, .{ goblin, engine_context });

    try ChangeBoth(world);
    try std.testing.expect(engine_context.mAssetManager.IsLoading(ScriptAsset, world.mChaser.mID));
    try std.testing.expect(engine_context.mAssetManager.IsLoading(DataAsset, world.mLooks.mID));
    try std.testing.expect(try Histories.Undo(engine_context, world.mHistories.Main(engine_context)));
    try ExpectReady(goblin, ChildOf(goblin));
}

test "a script and data file that didn't compile, and changed while the object with them was deleted, are asked for again by undo" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    world.mCompiling = try .Begin(world.mEngineContext);
    const engine_context = world.mEngineContext;
    const goblin = try world.Load(try world.WriteFile("Goblin.imen"));
    try world.mCompiling.?.DidNotCompile(ScriptAsset, world.mChaser);
    try world.mCompiling.?.DidNotCompile(DataAsset, world.mLooks);
    try world.Sync();
    try Histories.Record(engine_context, goblin, "Delete Goblin", Entity.Delete, .{ goblin, engine_context });
    try ChangeBoth(world);
    try std.testing.expectEqual(@as(usize, 0), engine_context.mAssetManager.NumLoading());

    try std.testing.expect(try Histories.Undo(engine_context, world.mHistories.Main(engine_context)));
    try std.testing.expectEqual(@as(usize, 2), engine_context.mAssetManager.NumLoading());
    try world.BothCompiled();
    try ExpectReady(goblin, ChildOf(goblin));
}

/// A script whose OnGameTick is all there is to it, and the value it starts with
fn RealScript(comptime speed: []const u8) []const u8 {
    return "const IM = @import(\"IM\");\nconst Self = @This();\nmSpeed: f32 = " ++ speed ++
        ",\npub fn OnGameTick(_: *Self, _: *IM.EngineContext, _: IM.Entity) IM.ScriptResult {\n    return .Continue;\n}\n";
}

test "two scripts of the same name in different folders are compiled for real, side by side, and one is waited for in a game being played" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const io = std.testing.io;
    engine_context._Internal.ThreadPool.deinit();
    engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{ .async_limit = .nothing, .concurrent_limit = .limited(2) });
    engine_context.mJobPool = .{ .mIo = engine_context._Internal.ThreadPool.io(), .mWorkers = 2 };
    engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
    engine_context.mEnviron = std.testing.environ;
    defer {
        engine_context._Internal.JobQueue.Deinit(engine_context);
        engine_context.mJobPool = .{};
        engine_context._Internal.ThreadScratchArenas.Deinit();
    }

    //always in the same place, so only the first run ever has to compile them
    const folder = ".zig-cache/tmp/compiling-tests";
    var handles: [3]AssetHandle = undefined;
    inline for (.{ "A", "B", "C" }, .{ "1.5", "2.5", "3.5" }, &handles) |sub, speed, *handle| {
        try std.Io.Dir.cwd().createDirPath(io, folder ++ "/" ++ sub);
        const path = folder ++ "/" ++ sub ++ "/Button.zig";
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = RealScript(speed) });
        handle.* = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = path, .path_type = .Eng } });
    }
    defer for (&handles) |*handle| handle.ReleaseAsset();

    var scripts: [2]Entity = undefined;
    for (&scripts, handles[0..2]) |*script, handle| {
        const entity = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
        handle.RetainAsset();
        script.* = try @import("../../ECSObjects/ECSObject.zig").Core(Entity).AddScript(entity, engine_context, handle);
        try std.testing.expect(ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?) == null);
    }
    var passes: usize = 0;
    while (engine_context.mAssetManager.NumLoading() != 0) : (passes += 1) {
        if (passes > 120_000) return error.NeverCompiled;
        try io.sleep(.fromMilliseconds(1), .awake);
        try engine_context.mAssetManager.FinishLoads(engine_context);
        try world.Sync();
    }
    for (scripts, [_]f32{ 1.5, 2.5 }) |script, speed| {
        const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
        try std.testing.expectEqual(speed, @as(*const f32, @ptrCast(@alignCast(instance.mData))).*);
        try std.testing.expect(script.HasComponent(OnGameTickScript));
    }

    const played = try engine_context.mSimulateWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const entity = try played.CreateEntity(engine_context, Entity.DefaultConfig);
    handles[2].RetainAsset();
    const script = try @import("../../ECSObjects/ECSObject.zig").Core(Entity).AddScript(entity, engine_context, handles[2]);
    try std.testing.expect(script.HasComponent(OnGameTickScript));
}

/// A project of two scripts that both import the event Ping, compiled for real. Always in the same place, so only the first
/// run ever has to compile most of it
const PingProject = struct {
    mWorld: *TestWorld,
    mHandles: [2]AssetHandle = undefined,
    mEntities: [2]Entity = undefined,

    const FOLDER = ".zig-cache/tmp/recompile-tests";
    const PING = "pub const Phase: @import(\"IM\").GamePhase = .AfterUpdate;\nmValue: u32 = 0,\n";
    const LISTENER = "const IM = @import(\"IM\");\nconst Ping = @import(\"Ping\");\nconst Self = @This();\nmHeard: u32 = 1,\n" ++
        "pub fn OnPing(self: *Self, _: *IM.EngineContext, _: IM.Entity, ping: *const Ping) IM.ScriptResult {\n    self.mHeard += ping.mValue;\n    return .Continue;\n}\n";
    const NAMES = [2][]const u8{ "Ears.zig", "Mouth.zig" };

    fn Init(world: *TestWorld) !PingProject {
        const engine_context = world.mEngineContext;
        engine_context._Internal.ThreadPool.deinit();
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{ .async_limit = .nothing, .concurrent_limit = .limited(3) });
        engine_context.mJobPool = .{ .mIo = engine_context._Internal.ThreadPool.io(), .mWorkers = 3 };
        engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
        engine_context.mEnviron = std.testing.environ;
        try engine_context.mAudioManager.InitMixer(engine_context);

        var self: PingProject = .{ .mWorld = world };
        try std.Io.Dir.cwd().createDirPath(std.testing.io, FOLDER);
        try Write("Ping.zig", PING);
        for (NAMES) |name| try Write(name, LISTENER);
        try engine_context.mProject.New(engine_context, try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, FOLDER, engine_context.Scratch()));
        for (NAMES, &self.mHandles, &self.mEntities) |name, *handle, *entity| {
            handle.* = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = name, .path_type = .Prj } });
            entity.* = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
            handle.RetainAsset();
            _ = try @import("../../ECSObjects/ECSObject.zig").Core(Entity).AddScript(entity.*, engine_context, handle.*);
        }
        try self.Settle();
        return self;
    }

    fn Deinit(self: *PingProject) void {
        const engine_context = self.mWorld.mEngineContext;
        for (&self.mHandles) |*handle| handle.ReleaseAsset();
        engine_context.mProject.Deinit(engine_context);
        engine_context.mAudioManager.DeinitMixer(engine_context);
        engine_context._Internal.JobQueue.Deinit(engine_context);
        engine_context.mJobPool = .{};
        engine_context._Internal.ThreadScratchArenas.Deinit();
    }

    fn Write(name: []const u8, text: []const u8) !void {
        //a file's date only moves on so often, and a change within one tick of it goes unseen
        try std.testing.io.sleep(.fromMilliseconds(20), .awake);
        var path: [128]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = try std.fmt.bufPrint(&path, FOLDER ++ "/{s}", .{name}), .data = text });
    }

    fn Asset(self: *PingProject, index: usize) *ScriptAsset {
        return self.mWorld.mEngineContext.mAssetManager.GetLoadedAsset(ScriptAsset, self.mHandles[index].mID).?;
    }

    fn Heard(self: *PingProject, index: usize) *u32 {
        const instance = ScriptValues.InstanceOf(ScriptOf(self.mEntities[index]).GetComponent(ScriptComponent).?).?;
        return @ptrCast(@alignCast(instance.mData));
    }

    /// The id of the Ping script `index` is built with
    fn PingId(self: *PingProject, index: usize) u64 {
        return self.Asset(index).GetInfo().mHandlers[0].mId;
    }

    /// The editor's frames, as far as assets go, until nothing has changed or is compiling for a while. In every one the two
    /// scripts are built with the same Ping
    fn Settle(self: *PingProject) !void {
        const engine_context = self.mWorld.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        var quiet: usize = 0;
        var frames: usize = 0;
        while (quiet < 5) : (frames += 1) {
            if (frames > 60_000) return error.NeverSettled;
            try asset_manager.FinishLoads(engine_context);
            try self.mWorld.Sync();
            const changed = asset_manager.AnyFileChanged();
            try asset_manager.OnUpdate(engine_context);
            try asset_manager.ProcessDestroyedAssets(engine_context);
            engine_context.EndScratchPass();
            if (asset_manager.IsLoaded(ScriptAsset, self.mHandles[0].mID) and asset_manager.IsLoaded(ScriptAsset, self.mHandles[1].mID)) {
                try std.testing.expectEqual(self.PingId(0), self.PingId(1));
            }
            quiet = if (changed or asset_manager.AnyFileChanged() or asset_manager.NumLoading() != 0) 0 else quiet + 1;
            try std.testing.io.sleep(.fromMilliseconds(2), .awake);
        }
    }
};

test "changing an event recompiles every script that imports it, swapped in at once with their values kept" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    var project = try PingProject.Init(world);
    defer project.Deinit();
    const first_id = project.PingId(0);
    project.Heard(0).* = 5;
    project.Heard(1).* = 6;

    //Settle checks in every frame that both have the same Ping
    try PingProject.Write("Ping.zig", PingProject.PING ++ "mLoud: bool = false,\n");
    try project.Settle();
    try std.testing.expect(project.PingId(0) != first_id);
    for (0..2) |i| try std.testing.expectEqual(@as(u32, 1), project.Asset(i).mGeneration);
    try std.testing.expectEqual(@as(u32, 5), project.Heard(0).*);
    try std.testing.expectEqual(@as(u32, 6), project.Heard(1).*);
}
