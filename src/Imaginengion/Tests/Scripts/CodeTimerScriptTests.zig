//! Timers a script starts from code (owner.After, owner.Every; Scripts/CodeTimerFns.zig): a script's table of the
//! functions they can run, found by their name's hash, what a started one remembers to run, and the pass that runs them
//! (ScriptsProcessor.RunCodeTimers), across a new build of the script too. No DLL is built: the
//! script here is exported in-process (ScriptExport.Exports) and put straight onto an asset, as in TimerLinkTests.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const CodeTimer = @import("../../ECSObjects/CodeTimer.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const ScriptComponent = @import("../../ECSComponents/EComponents.zig").ScriptComponent;
const CodeTimerComponent = @import("../../ECSComponents/CTComponents.zig").CodeTimerComponent;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const CodeTimerFns = @import("../../Scripts/CodeTimerFns.zig");
const Timer = @import("../../Core/Timer.zig");
const WorldClocks = @import("../../Core/WorldClocks.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");

/// A script with a hook, two functions a code timer can run, and some it can't
const Bomb = struct {
    mFuse: CodeTimer = .{},
    mBooms: u32 = 0,
    mTicks: u32 = 0,

    pub fn OnUpdate(_: *Bomb, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        return .Continue;
    }

    pub fn Explode(self: *Bomb, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        self.mBooms += 1;
        return .Continue;
    }

    pub fn Tick(self: *Bomb, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        self.mTicks += 1;
        return .Continue;
    }

    /// not a hook's shape: no owner
    pub fn Helper(self: *Bomb, _: *EngineContext) void {
        self.mBooms = 0;
    }

    /// not a hook's shape: hands back nothing
    pub fn Reset(self: *Bomb, _: *EngineContext, _: Entity) void {
        self.mTicks = 0;
    }
};
const BombExports = ScriptExport.Exports(Bomb, "Bomb", &.{});

/// Bomb built again: Explode does something else now, and Tick is gone
const NewBomb = struct {
    mFuse: CodeTimer = .{},
    mBooms: u32 = 0,
    mTicks: u32 = 0,

    pub fn OnUpdate(_: *NewBomb, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        return .Continue;
    }

    pub fn Explode(self: *NewBomb, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        self.mBooms += 10;
        return .Continue;
    }
};
const NewBombExports = ScriptExport.Exports(NewBomb, "Bomb", &.{});

/// A script whose code timer function starts another timer, and one that fails
const Chain = struct {
    mLinks: u32 = 0,
    mFailed: u32 = 0,

    pub fn OnUpdate(_: *Chain, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        return .Continue;
    }

    pub fn Next(self: *Chain, engine_context: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        self.mLinks += 1;
        if (self.mLinks < 3) _ = try owner.After(engine_context, self, Timer.Seconds(0.5), .Next, .{});
        return .Continue;
    }

    pub fn Fail(self: *Chain, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        self.mFailed += 1;
        return .Failed;
    }
};
const ChainExports = ScriptExport.Exports(Chain, "Chain", &.{});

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
        _ = try file_meta_data.mRelPath.print(engine_context.Keep(), "scripts/Bomb.zig", .{});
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

fn BombOf(script: Entity) *Bomb {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

fn CallOf(timer: CodeTimer) CodeTimerComponent.Call {
    return timer.mWorld.mCodeTimers.mECSManager.GetComponent(CodeTimerComponent, timer.mID).?.mCall.?;
}

test "a script's table lists every function of a hook's shape, by its name's hash, and each runs its own" {
    const info = &BombExports.info;
    const table = info.CodeTimerFns();
    //OnUpdate has the shape too: a code timer may run it like any other
    try std.testing.expectEqual(@as(usize, 3), table.len);
    try std.testing.expect(info.CodeTimerFnFor(CodeTimerFns.NameHash("OnUpdate")) != null);
    try std.testing.expect(info.CodeTimerFnFor(CodeTimerFns.NameHash("Helper")) == null);
    try std.testing.expect(info.CodeTimerFnFor(CodeTimerFns.NameHash("Reset")) == null);

    var bomb: Bomb = .{};
    const owner: Entity = .uninit;
    const Run = ScriptABI.TimerFn(Entity);
    const explode = info.CodeTimerFnFor(CodeTimerFns.NameHash("Explode")).?;
    try std.testing.expectEqual(ScriptABI.ScriptResult.Continue, @as(Run, @ptrCast(explode.mFn))(undefined, &owner, &bomb));
    _ = @as(Run, @ptrCast(info.CodeTimerFnFor(CodeTimerFns.NameHash("Tick")).?.mFn))(undefined, &owner, &bomb);
    try std.testing.expectEqual(@as(u32, 1), bomb.mBooms);
    try std.testing.expectEqual(@as(u32, 1), bomb.mTicks);
}

test "After and Every start a timer that remembers its script and its function" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const world_manager = &engine_context.mGameWorld;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    const bomb = BombOf(script);

    bomb.mFuse = try entity.After(engine_context, bomb, Timer.Seconds(2), .Explode, .{});
    const fuse = world_manager.mCodeTimers.mECSManager.GetComponent(CodeTimerComponent, bomb.mFuse.mID).?;
    try std.testing.expectEqual(Timer.Seconds(2), fuse.mTimer.mLength);
    try std.testing.expect(!fuse.mTimer.mRepeat);
    try std.testing.expectEqual(Timer.Clock.Game, fuse.mTimer.mClock);
    const call = CallOf(bomb.mFuse);
    try std.testing.expectEqual(ScriptABI.OwnerKind.Entity, call.mKind);
    try std.testing.expectEqual(script.mID, call.mScript);
    try std.testing.expectEqual(CodeTimerFns.NameHash("Explode"), call.mFnHash);

    const ticker = try entity.Every(engine_context, bomb, Timer.Seconds(0.5), .Tick, .{ .Clock = .Unscaled });
    const tick = world_manager.mCodeTimers.mECSManager.GetComponent(CodeTimerComponent, ticker.mID).?;
    try std.testing.expect(tick.mTimer.mRepeat);
    try std.testing.expectEqual(Timer.Clock.Unscaled, tick.mTimer.mClock);
    try std.testing.expectEqual(CodeTimerFns.NameHash("Tick"), CallOf(ticker).mFnHash);
}

test "starting the same one twice makes two timers" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    const bomb = BombOf(script);

    const first = try entity.After(engine_context, bomb, Timer.Seconds(1), .Explode, .{});
    const second = try entity.After(engine_context, bomb, Timer.Seconds(1), .Explode, .{});
    try std.testing.expect(first.mID != second.mID);
    try std.testing.expect(first.IsActive() and second.IsActive());
    try std.testing.expectEqual(@as(usize, 2), engine_context.mGameWorld.mCodeTimers.Count());
}

test "a script can't start a timer through an object it isn't on" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    _, const script = try world.EntityWithScript(handle);
    const other = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);

    try std.testing.expectError(error.NotThisObjectsScript, other.After(engine_context, BombOf(script), Timer.Seconds(1), .Explode, .{}));
    try std.testing.expectEqual(@as(usize, 0), engine_context.mGameWorld.mCodeTimers.Count());
}

/// Runs `world`'s game for `seconds` in passes no longer than its clocks take at once, running its code timers each pass
fn RunFor(engine_context: *EngineContext, seconds: f64) !void {
    const world = &engine_context.mGameWorld;
    const passes: usize = @intFromFloat(@round(seconds * std.time.ns_per_s / @as(f64, @floatFromInt(WorldClocks.MAX_STEP_NS))));
    for (0..passes) |_| {
        world.mClocks.Advance(WorldClocks.MAX_STEP_NS);
        try ScriptsProcessor.RunCodeTimers(engine_context, world);
    }
}

/// What ScriptAsset.Reload does once the new build is loaded: each instance made again in it, its variables carried over
/// by name, and the old build's instances and table freed
fn SwapBuild(engine_context: *EngineContext, handle: AssetHandle, new_info: *const ScriptABI.ScriptInfo) void {
    const asset = handle.mManager.GetLoadedAsset(ScriptAsset, handle.mID).?;
    const old_info = asset._Info.?;
    var live = asset._Live.iterator(.{});
    while (live.next()) |index| {
        const id: u32 = @intCast(index);
        std.debug.assert(new_info.mNewInstance(engine_context, &asset._Keeps.items[id], id, null));
        ScriptValues.CarryOver(old_info, old_info.mGetInstance(id).?, new_info, new_info.mGetInstance(id).?);
    }
    live = asset._Live.iterator(.{});
    while (live.next()) |index| old_info.mFreeInstance(engine_context, &asset._Keeps.items[index], @intCast(index));
    old_info.mDeinit(engine_context);
    asset._Info = new_info;
    asset.mGeneration += 1;
}

test "a timer started with After runs its function once when it ends, and then goes" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    const bomb = BombOf(script);
    bomb.mFuse = try entity.After(engine_context, bomb, Timer.Seconds(1), .Explode, .{});

    try RunFor(engine_context, 0.75);
    try std.testing.expectEqual(@as(u32, 0), bomb.mBooms);
    try RunFor(engine_context, 0.25);
    try std.testing.expectEqual(@as(u32, 1), bomb.mBooms);
    try std.testing.expect(!bomb.mFuse.IsActive());
    try std.testing.expectEqual(@as(usize, 0), engine_context.mGameWorld.mCodeTimers.Count());
    try RunFor(engine_context, 2);
    try std.testing.expectEqual(@as(u32, 1), bomb.mBooms);
}

test "a timer started with Every runs its function each time it ends until it is cancelled, once a pass at most" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    const bomb = BombOf(script);
    const ticker = try entity.Every(engine_context, bomb, Timer.Seconds(0.5), .Tick, .{});

    try RunFor(engine_context, 2.5);
    try std.testing.expectEqual(@as(u32, 5), bomb.mTicks);
    try std.testing.expect(ticker.IsActive());
    try ticker.Cancel(engine_context);
    try RunFor(engine_context, 1);
    try std.testing.expectEqual(@as(u32, 5), bomb.mTicks);

    //ten times shorter than a pass: still once a pass
    _ = try entity.Every(engine_context, bomb, Timer.Seconds(0.025), .Tick, .{});
    try RunFor(engine_context, 1);
    try std.testing.expectEqual(@as(u32, 9), bomb.mTicks);
}

test "a timer whose script is gone goes without running" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    const fuse = try entity.After(engine_context, BombOf(script), Timer.Seconds(1), .Explode, .{});
    try entity.Delete(engine_context);
    try RunFor(engine_context, 0.25);
    try std.testing.expect(!fuse.IsActive());
    try std.testing.expectEqual(@as(usize, 0), engine_context.mGameWorld.mCodeTimers.Count());
}

test "after the script is built again, a timer runs the new build's function of its name, or goes if there is none" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&BombExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    BombOf(script).mBooms = 2;
    _ = try entity.After(engine_context, BombOf(script), Timer.Seconds(1), .Explode, .{});
    const ticker = try entity.Every(engine_context, BombOf(script), Timer.Seconds(0.5), .Tick, .{});

    SwapBuild(engine_context, handle, &NewBombExports.info);
    const new_bomb: *NewBomb = @ptrCast(@alignCast(ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?.mData));
    //the ticker ends first, finds no Tick and goes; the fuse runs the new Explode on the carried-over variables
    try RunFor(engine_context, 1);
    try std.testing.expect(!ticker.IsActive());
    try std.testing.expectEqual(@as(u32, 12), new_bomb.mBooms);
    try std.testing.expectEqual(@as(usize, 0), engine_context.mGameWorld.mCodeTimers.Count());
}

test "a timer's function can start another, which starts from that pass, and a failed one still ends its timer" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var handle = try world.ScriptAssetFor(&ChainExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(handle);
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    const chain: *Chain = @ptrCast(@alignCast(instance.mData));

    _ = try entity.After(engine_context, chain, Timer.Seconds(0.5), .Next, .{});
    //at 0.5 s, then 1 s, then 1.5 s, and no more
    try RunFor(engine_context, 0.5);
    try std.testing.expectEqual(@as(u32, 1), chain.mLinks);
    try RunFor(engine_context, 0.25);
    try std.testing.expectEqual(@as(u32, 1), chain.mLinks);
    try RunFor(engine_context, 1.25);
    try std.testing.expectEqual(@as(u32, 3), chain.mLinks);
    try std.testing.expectEqual(@as(usize, 0), engine_context.mGameWorld.mCodeTimers.Count());

    //a failed function's changes are put back, but its timer has still ended
    _ = try entity.After(engine_context, chain, Timer.Seconds(0.25), .Fail, .{});
    try RunFor(engine_context, 0.25);
    try std.testing.expectEqual(@as(u32, 0), chain.mFailed);
    try std.testing.expectEqual(@as(usize, 0), engine_context.mGameWorld.mCodeTimers.Count());
}
