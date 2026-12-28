//! For a test of what happens while a script or data file is still compiling: gives a test's engine one thread, and holds it
//! up, so every compile asked for stays waiting until the test says how it went. Nothing is really compiled. Not a test
//! file itself
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const AManager = @import("../../ECSManagers/AManager.zig");
const ScriptInfo = @import("../../Scripts/ScriptABI.zig").ScriptInfo;

const Compiling = @This();

mEngineContext: *EngineContext,
mThreads: *std.Io.Threaded,
mHeldUp: std.Io.Future(void) = undefined,

var gHold: std.atomic.Value(bool) = .init(false);

pub fn Begin(engine_context: *EngineContext) !Compiling {
    const threads = try std.heap.page_allocator.create(std.Io.Threaded);
    threads.* = std.Io.Threaded.init(std.heap.page_allocator, .{ .async_limit = .nothing, .concurrent_limit = .limited(1) });
    engine_context.mJobPool = .{ .mIo = threads.io(), .mWorkers = 1 };
    engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
    gHold.store(true, .release);
    return .{ .mEngineContext = engine_context, .mThreads = threads, .mHeldUp = engine_context.Io().async(HoldUp, .{}) };
}

fn HoldUp() void {
    while (gHold.load(.acquire)) std.testing.io.sleep(.fromMilliseconds(1), .awake) catch return;
}

/// Before the engine is let go of. What is still waiting never is compiled
pub fn End(self: *Compiling) void {
    const engine_context = self.mEngineContext;
    engine_context.mAssetManager.StopWaitingLoads(engine_context) catch @panic("out of memory");
    gHold.store(false, .release);
    self.mHeldUp.await(engine_context.Io());
    const ids = engine_context.mAssetManager.mECSManager.GetGroup(engine_context.Scratch(), .{ .Component = Assets.LoadingComponent }) catch @panic("out of memory");
    for (ids.items) |id| engine_context.mAssetManager.mECSManager.RemoveComponentSync(engine_context, id, AManager.ECSManagerT.ComponentInd(Assets.LoadingComponent)) catch @panic("out of memory");
    engine_context._Internal.JobQueue.Deinit(engine_context);
    engine_context.mJobPool = .{};
    self.mThreads.deinit();
    std.heap.page_allocator.destroy(self.mThreads);
    engine_context._Internal.ThreadScratchArenas.Deinit();
}

/// The file has compiled as an `asset_type` (ScriptAsset or DataAsset), into `info`. The next SyncScripts sees it
pub fn Compiled(self: *Compiling, comptime asset_type: type, handle: AssetHandle, info: *const ScriptInfo) !void {
    try self.StopLoading(handle);
    const asset: asset_type = if (asset_type == Assets.DataAsset) .{ .mBuild = .{ ._Info = info, ._Kind = .Data } } else .{ ._Info = info };
    _ = try self.mEngineContext.mAssetManager.mECSManager.AddComponentSync(self.mEngineContext, handle.mID, asset);
    try self.Ended(handle);
}

/// The file doesn't compile as an `asset_type`
pub fn DidNotCompile(self: *Compiling, comptime asset_type: type, handle: AssetHandle) !void {
    try self.StopLoading(handle);
    try self.mEngineContext.mAssetManager.MarkLoadFailed(self.mEngineContext, asset_type, handle.mID);
    try self.Ended(handle);
}

fn StopLoading(self: *Compiling, handle: AssetHandle) !void {
    //it was asked for, and is waiting for the thread
    try std.testing.expect(self.mEngineContext.mAssetManager.NumLoading() != 0);
    try self.mEngineContext.mAssetManager.mECSManager.RemoveComponentSync(self.mEngineContext, handle.mID, AManager.ECSManagerT.ComponentInd(Assets.LoadingComponent));
}

fn Ended(self: *Compiling, handle: AssetHandle) !void {
    _ = try self.mEngineContext.mAssetManager.mECSManager.AddComponentSync(self.mEngineContext, handle.mID, Assets.LoadEndedComponent{});
}
