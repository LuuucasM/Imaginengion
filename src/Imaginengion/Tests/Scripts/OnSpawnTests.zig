//! An entity script's OnSpawn (ScriptsProcessor.RunSpawnHooks): run once for each script child, when its entity comes
//! into the running game, before its first OnGameTick, never again (a new build of the script included), and for what
//! another OnSpawn spawns in the same pass. No DLL is built: the scripts here are exported in-process
//! (ScriptExport.Exports) and put straight onto an asset, as in CodeTimerScriptTests. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const OnSpawnScript = EntityComponents.OnSpawnScript;
const SpawnedScript = EntityComponents.SpawnedScript;
const OnGameTickScript = EntityComponents.OnGameTickScript;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");

//kept outside the scripts' variables, which a failed hook's transaction could put back
var spawns: u32 = 0;
var updates_before_spawn: u32 = 0;
var updates: u32 = 0;
var failed_spawns: u32 = 0;
//what Spawner spawns, and where: set by the test that uses it
var hatchling_handle: AssetHandle = undefined;
var spawn_scene: Scene = .uninit;

/// Counts its OnSpawn, and any OnGameTick that came before it
const Hatchling = struct {
    mSpawned: bool = false,

    pub fn OnSpawn(self: *Hatchling, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        self.mSpawned = true;
        spawns += 1;
        return .Continue;
    }

    pub fn OnGameTick(self: *Hatchling, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        if (!self.mSpawned) updates_before_spawn += 1;
        updates += 1;
        return .Continue;
    }
};
const HatchlingExports = ScriptExport.Exports(Hatchling, "Hatchling", &.{});

/// Its OnSpawn spawns an entity with a Hatchling on it
const Spawner = struct {
    pub fn OnSpawn(_: *Spawner, engine_context: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        const child = try spawn_scene.CreateEntity(engine_context, Entity.DefaultConfig);
        hatchling_handle.RetainAsset();
        _ = try ECSObject.Core(Entity).AddScript(child, engine_context, hatchling_handle);
        return .Continue;
    }
};
const SpawnerExports = ScriptExport.Exports(Spawner, "Spawner", &.{});

/// Its OnSpawn fails
const Failer = struct {
    pub fn OnSpawn(_: *Failer, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        failed_spawns += 1;
        return .Failed;
    }
};
const FailerExports = ScriptExport.Exports(Failer, "Failer", &.{});

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = .uninit,

    fn Init() !*TestWorld {
        spawns = 0;
        updates_before_spawn = 0;
        updates = 0;
        failed_spawns = 0;
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        //the scripts give their variables back to the asset first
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

    /// A loaded script asset running `info`, as if its DLL had handed it over. The handle is the caller's reference
    fn ScriptAssetFor(self: *TestWorld, info: *const ScriptABI.ScriptInfo) !AssetHandle {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        const asset_id = try asset_manager.mECSManager.CreateEntity();
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
        var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
        _ = try file_meta_data.mRelPath.print(engine_context.Keep(), "scripts/Test.zig", .{});
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, ScriptAsset{ ._Info = info });
        return .{ .mID = asset_id, .mManager = asset_manager };
    }

    /// An entity with a script running `handle` (which keeps a reference of its own), and the script child
    fn EntityWithScript(self: *TestWorld, handle: AssetHandle) !struct { Entity, Entity } {
        const engine_context = self.mEngineContext;
        const entity = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        handle.RetainAsset();
        const script = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle);
        return .{ entity, script };
    }

    /// One pass's entity scripts, as the game's loop runs them: OnSpawn, then OnGameTick
    fn Pass(self: *TestWorld) !void {
        const engine_context = self.mEngineContext;
        try ScriptsProcessor.RunSpawnHooks(engine_context, &engine_context.mGameWorld, .All);
        _ = try ScriptsProcessor.RunScript(Entity, OnGameTickScript, .Game, engine_context, .{});
    }
};

test "OnSpawn runs once, before the entity's first OnGameTick, and marks the script child" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    var handle = try world.ScriptAssetFor(&HatchlingExports.info);
    defer handle.ReleaseAsset();
    _, const script = try world.EntityWithScript(handle);
    try std.testing.expect(script.HasComponent(OnSpawnScript));
    try std.testing.expect(!script.HasComponent(SpawnedScript));

    try world.Pass();
    try std.testing.expectEqual(@as(u32, 1), spawns);
    try std.testing.expectEqual(@as(u32, 0), updates_before_spawn);
    //and its OnGameTick still runs, every pass
    try std.testing.expectEqual(@as(u32, 1), updates);
    try std.testing.expect(script.HasComponent(SpawnedScript));

    try world.Pass();
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 1), spawns);
    try std.testing.expectEqual(@as(u32, 3), updates);

    //one spawned later runs its own the next pass, the first one doesn't again
    _ = try world.EntityWithScript(handle);
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 2), spawns);
    try std.testing.expectEqual(@as(u32, 0), updates_before_spawn);
}

test "a script built again, which gets its hook tags anew, doesn't run OnSpawn again" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var handle = try world.ScriptAssetFor(&HatchlingExports.info);
    defer handle.ReleaseAsset();
    _, const script = try world.EntityWithScript(handle);
    try world.Pass();

    try ScriptsProcessor.SetUpScript(Entity, script, engine_context);
    try std.testing.expect(script.HasComponent(OnSpawnScript));
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 1), spawns);
}

test "what an OnSpawn spawns runs its own OnSpawn in the same pass, before its first OnGameTick" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    spawn_scene = world.mScene;
    hatchling_handle = try world.ScriptAssetFor(&HatchlingExports.info);
    defer hatchling_handle.ReleaseAsset();
    var spawner_handle = try world.ScriptAssetFor(&SpawnerExports.info);
    defer spawner_handle.ReleaseAsset();
    _ = try world.EntityWithScript(spawner_handle);

    try world.Pass();
    try std.testing.expectEqual(@as(u32, 1), spawns);
    try std.testing.expectEqual(@as(u32, 0), updates_before_spawn);
    //and the spawner doesn't spawn again
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 1), spawns);
}

test "an OnSpawn that fails isn't run again" {
    //the failed hook's log line is expected; kept off the build runner's output
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    const world = try TestWorld.Init();
    defer world.Deinit();
    var handle = try world.ScriptAssetFor(&FailerExports.info);
    defer handle.ReleaseAsset();
    _, const script = try world.EntityWithScript(handle);

    try world.Pass();
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 1), failed_spawns);
    try std.testing.expect(script.HasComponent(SpawnedScript));
}
