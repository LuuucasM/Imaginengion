//! What a played world does each pass (Programs/GameTick.zig), the same for a built game's world and the editor's Play:
//! the order a tick and a game step run things in. No window or renderer needed, and no DLL is built: the script here is
//! exported in-process (ScriptExport.Exports) and put straight onto an asset. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Timer = @import("../../Core/Timer.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScriptComponent = EntityComponents.ScriptComponent;
const ActionComponent = EntityComponents.ActionComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const PhysicsEvent = @import("../../Events/PhysicsEventData.zig").EventT;
const EventResult = @import("../../Events/EventManager.zig").EventResult;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");

const Ran = enum { Input, Timer, Update, Physics, LateUpdate };

/// What ran, in order. One script and one program write to it, never at once
var gRan: [32]Ran = undefined;
var gRanCount: usize = 0;

fn Note(ran: Ran) void {
    gRan[gRanCount] = ran;
    gRanCount += 1;
}

/// Notes each of its hooks as it runs
const Recorder = struct {
    pub fn OnUpdate(_: *Recorder, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        Note(.Update);
        return .Continue;
    }

    pub fn OnPhysicsUpdate(_: *Recorder, _: *EngineContext, _: Entity, _: f32) !ScriptABI.ScriptResult {
        Note(.Physics);
        return .Continue;
    }

    pub fn OnLateUpdate(_: *Recorder, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        Note(.LateUpdate);
        return .Continue;
    }

    pub fn Fuse(_: *Recorder, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        Note(.Timer);
        return .Continue;
    }
};
const RecorderExports = ScriptExport.Exports(Recorder, "Recorder", &.{});

/// What stands in for a program: hands out no input, and notes how the world was when asked to
const TestProgram = struct {
    mWorld: *WorldManager,
    mPort: Entity = .uninit,
    mPortStarted: bool = false,
    mPortOn: bool = false,
    mTreeItems: usize = 0,

    pub fn HandOutInput(self: *TestProgram, _: *EngineContext, _: *const TickInput) !void {
        Note(.Input);
        const port = self.mPort.GetComponent(ActionComponent).?;
        self.mPortStarted = port.mStarted;
        self.mPortOn = port.mOn;
        self.mTreeItems = self.mWorld.mBVH.Tree(.GameLayer).mItems.items.len;
    }

    /// As both programs have it: a physics step starting runs the OnPhysicsUpdate scripts
    pub fn OnEvent(_: *TestProgram, engine_context: *EngineContext, event: anytype) anyerror!EventResult {
        if (@TypeOf(event.*) == PhysicsEvent) {
            switch (event.*) {
                .StepBegin => |e| try ScriptsProcessor.RunPhysicsUpdateScripts(engine_context, e),
                else => {},
            }
        }
        return .Continue;
    }
};

fn ExpectOrder(comptime world_type: EngineContext.WorldType) !void {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    defer _ = engine_context._Internal.KeepHeap.deinit();
    const keep_allocator = engine_context.Keep();
    engine_context._Internal.ThreadPool = std.Io.Threaded.init(keep_allocator, .{ .concurrent_limit = .nothing, .async_limit = .nothing });
    const asset_manager = &engine_context.mAssetManager;
    try asset_manager.Init(engine_context);
    defer {
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
    }
    const world = engine_context.World(world_type);
    try world.Init(engine_context);
    defer engine_context.mSerializer.Deinit(keep_allocator);
    defer world.Deinit(engine_context);

    var program = TestProgram{ .mWorld = world };
    var input: TickInput = .empty;
    defer input.Deinit(keep_allocator);
    world.SetSyncCallback(&program, TestProgram.OnEvent);

    //a loaded script asset, as if its DLL had handed it over
    const asset_id = try asset_manager.mECSManager.CreateEntity();
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
    var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
    _ = try file_meta_data.mRelPath.print(keep_allocator, "scripts/Recorder.zig", .{});
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.ScriptAsset{ ._Info = &RecorderExports.info });
    var handle = AssetHandle{ .mID = asset_id, .mManager = asset_manager };
    defer handle.ReleaseAsset();

    const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, ColliderComponent{});
    _ = try entity.AddComponent(engine_context, ActionComponent{});
    program.mPort = entity;
    handle.RetainAsset();
    const script = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle);
    const recorder: *Recorder = @ptrCast(@alignCast(ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?.mData));
    _ = try entity.After(engine_context, recorder, Timer.Seconds(0.001), .Fuse, .{});
    //pushed down since the last tick
    try entity.PushAction(engine_context, true);
    try std.testing.expect(entity.GetComponent(ActionComponent).?.mStarted);

    //two and a half physics steps
    gRanCount = 0;
    engine_context.mDT = 2.5 / 60.0;
    engine_context.mScheduler.BeginLoop(engine_context, 0, &.{world_type});
    try GameTick.BuildTree(world_type, engine_context);
    try GameTick.Tick(world_type, engine_context, &program, &input);
    try GameTick.GameStep(world_type, engine_context);
    try world.ProcessDeletes(engine_context);
    try std.testing.expectEqualSlices(Ran, &.{ .Input, .Timer, .Update, .Physics, .Physics, .LateUpdate }, gRan[0..gRanCount]);
    //by the time the input is handed out the ports have forgotten the last tick, what is held still held, and the tree
    //has what is in the world
    try std.testing.expect(!program.mPortStarted);
    try std.testing.expect(program.mPortOn);
    try std.testing.expectEqual(@as(usize, 1), program.mTreeItems);

    //paused: the scripts still run each pass, for now, but no timer and no physics
    gRanCount = 0;
    world.mClocks.SetPaused(true);
    engine_context.mScheduler.BeginLoop(engine_context, 0, &.{world_type});
    try GameTick.Tick(world_type, engine_context, &program, &input);
    try GameTick.GameStep(world_type, engine_context);
    try std.testing.expectEqualSlices(Ran, &.{ .Input, .Update, .LateUpdate }, gRan[0..gRanCount]);
}

test "a built game's world: its input, then timers, OnUpdate, physics and late update" {
    try ExpectOrder(.Game);
}

test "the editor's played world runs in the same order" {
    try ExpectOrder(.Simulate);
}
