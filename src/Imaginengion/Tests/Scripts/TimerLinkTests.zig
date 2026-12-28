//! Timer links (Scripts/TimerLink.zig): a script variable naming one of the script's functions, listed in the script's
//! table with a callable wrapper, kept and saved like an object variable, and run when its timer ends. No DLL is built: the script here is
//! exported in-process (ScriptExport.Exports) and put straight onto an asset, as in ScriptValuesTests.
//! Run with `zig build test-engine`.
const std = @import("std");
const TestClocks = @import("../Core/TestClocks.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const ScriptComponent = @import("../../ECSComponents/EComponents.zig").ScriptComponent;
const TimerComponent = @import("../../ECSComponents/Shared/TimerComponent.zig");
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const TimerLink = @import("../../Scripts/TimerLink.zig").TimerLink;
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");
const TimerSystem = @import("../../Core/TimerSystem.zig");
const Timer = @import("../../Core/Timer.zig");
const TimerLinkScript = @import("../../ECSComponents/EComponents.zig").TimerLinkScript;

/// A script with nothing but timer links: what it goes on comes from their functions. One is named like a hook
const Spawner = struct {
    mSpawn: TimerLink(Entity, .SpawnPipe) = .{},
    mSpeed: f32 = 1,
    mSpeedUp: TimerLink(Entity, .OnSpeedUp) = .{},
    mSpawned: u32 = 0,

    pub fn SpawnPipe(self: *Spawner, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        self.mSpawned += 1;
        return .Continue;
    }

    pub fn OnSpeedUp(self: *Spawner, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        self.mSpeed *= 2;
        return .Continue;
    }
};
const SpawnerExports = ScriptExport.Exports(Spawner, "Spawner", &.{});

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = .uninit,

    fn Init() !*TestWorld {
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
        _ = try file_meta_data.mRelPath.print(engine_context.Keep(), "scripts/Spawner.zig", .{});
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
};

fn SpawnerOf(script: Entity) *Spawner {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

test "a script's timer links are listed with their functions, and are kept like object variables" {
    const info = &SpawnerExports.info;
    try std.testing.expect(comptime ScriptExport.IsScript(Spawner));
    try std.testing.expectEqual(ScriptABI.OwnerKind.Entity, info.mOwner);
    for (std.enums.values(ScriptABI.Hook)) |hook| try std.testing.expect(!info.HasHook(hook));

    const links = info.TimerLinks();
    try std.testing.expectEqual(@as(usize, 2), links.len);
    const spawn_field = info.Fields()[links[0].mField];
    try std.testing.expectEqualStrings("mSpawn", spawn_field.Name());
    try std.testing.expectEqual(ScriptABI.FieldKind.EntityTimerLink, spawn_field.mKind);
    //the table points at the link's object handle, so it is read like an object variable
    try std.testing.expectEqual(@offsetOf(Spawner, "mSpawn") + @offsetOf(@TypeOf(@as(Spawner, .{}).mSpawn), "mObject"), spawn_field.mOffset);
    try std.testing.expectEqual(@as(u32, @sizeOf(Entity)), spawn_field.mSize);
    try std.testing.expectEqualStrings("mSpeedUp", info.Fields()[links[1].mField].Name());

    //each wrapper runs its own function on the instance it is handed
    var spawner: Spawner = .{};
    const owner: Entity = .uninit;
    const Run = ScriptABI.TimerFn(Entity);
    try std.testing.expectEqual(ScriptABI.ScriptResult.Continue, @as(Run, @ptrCast(links[0].mFn))(undefined, &owner, &spawner));
    _ = @as(Run, @ptrCast(links[1].mFn))(undefined, &owner, &spawner);
    try std.testing.expectEqual(@as(u32, 1), spawner.mSpawned);
    try std.testing.expectEqual(@as(f32, 2), spawner.mSpeed);
}

test "a timer link is saved as its object's UUID, read back, and gets its timer" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const keep_allocator = engine_context.Keep();

    var handle = try world.ScriptAssetFor(&SpawnerExports.info);
    defer handle.ReleaseAsset();
    const spawn_timer = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try spawn_timer.AddComponent(engine_context, TimerComponent{});
    _, const script = try world.EntityWithScript(handle);
    try ScriptValues.Set(script, "mSpawn", TimerLink(Entity, .SpawnPipe){ .mObject = spawn_timer });
    try std.testing.expect(SpawnerOf(script).mSpawn.Get() != null);
    //pointing at nothing, it has no timer
    try std.testing.expect(SpawnerOf(script).mSpeedUp.Get() == null);

    var out: std.Io.Writer.Allocating = .init(keep_allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    const component = script.GetComponent(ScriptComponent).?;
    try ScriptValues.Write(component, ScriptValues.InstanceOf(component).?, &write_stream);
    const parsed = try std.json.parseFromSlice(std.json.Value, keep_allocator, out.written(), .{});
    defer parsed.deinit();
    //an empty link is left out, like an empty object variable
    try std.testing.expect(parsed.value.object.get("mSpeedUp") == null);

    _, const loaded = try world.EntityWithScript(handle);
    try ScriptValues.Read(engine_context, loaded, parsed.value);
    try std.testing.expect(SpawnerOf(loaded).mSpawn.Get() == null);
    try ScriptValues.Relink(engine_context, &engine_context.mGameWorld);
    try std.testing.expectEqual(spawn_timer.mID, SpawnerOf(loaded).mSpawn.mObject.mID);
    try std.testing.expect(SpawnerOf(loaded).mSpawn.Get() != null);
}

test "a linked function runs on each pass its timer ends, and only for the timer its link points at" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const world_manager = &engine_context.mGameWorld;

    var handle = try world.ScriptAssetFor(&SpawnerExports.info);
    defer handle.ReleaseAsset();
    const spawn_timer = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try spawn_timer.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = Timer.Seconds(1), .mRepeat = true } });
    const slow_timer = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try slow_timer.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = Timer.Seconds(10) } });
    _, const script = try world.EntityWithScript(handle);
    try std.testing.expect(script.HasComponent(TimerLinkScript));
    try ScriptValues.Set(script, "mSpawn", TimerLink(Entity, .SpawnPipe){ .mObject = spawn_timer });
    try ScriptValues.Set(script, "mSpeedUp", TimerLink(Entity, .OnSpeedUp){ .mObject = slow_timer });

    //two and a half seconds in quarter-second passes: the spawn timer ends twice, the slow one not at all
    for (0..10) |_| {
        TestClocks.Advance(&world_manager.mClocks, TestClocks.QUARTER);
        const ended = try engine_context.mSystems.RunSystem(TimerSystem, engine_context, .{world_manager});
        try ScriptsProcessor.RunTimerLinks(engine_context, world_manager, ended);
    }
    try std.testing.expectEqual(@as(u32, 2), SpawnerOf(script).mSpawned);
    try std.testing.expectEqual(@as(f32, 1), SpawnerOf(script).mSpeed);
}
