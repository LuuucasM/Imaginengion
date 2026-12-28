//! Loading in the background (LoadJob, AManager.FinishLoads): the slow half of a load on one of the engine's threads, the
//! quick half on the main thread between frames, and what can happen to the asset meanwhile. The assets are pretend ones
//! (PretendAsset), whose loads the tests hold up. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const AManager = @import("../../ECSManagers/AManager.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const Pretend = @import("PretendAsset.zig");
const One = Pretend.One;
const Two = Pretend.Two;
const Swapped = Pretend.Swapped;

/// An engine with an asset manager and `workers` threads, and a folder of files to load
const TestContext = struct {
    mEngineContext: *EngineContext,
    mFolder: std.testing.TmpDir,

    fn Init(workers: usize) !TestContext {
        One.Reset();
        Two.Reset();
        Swapped.Reset();
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        const limit: std.Io.Limit = if (workers == 0) .nothing else .limited(workers);
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(std.heap.page_allocator, .{ .async_limit = limit, .concurrent_limit = limit });
        engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
        if (workers != 0) engine_context.mJobPool = .{ .mIo = engine_context._Internal.ThreadPool.io(), .mWorkers = workers };
        try engine_context.mAssetManager.Init(engine_context);
        return .{ .mEngineContext = engine_context, .mFolder = std.testing.tmpDir(.{}) };
    }

    /// Lets the asset manager go the way the engine does, then checks nothing was left behind
    fn Deinit(self: *TestContext) void {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        //not AManager.Deinit, which closes the working folder's handle, the process's
        asset_manager.StopWaitingLoads(engine_context) catch @panic("out of memory");
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(engine_context.Keep());
        asset_manager.mEventManager.Deinit(engine_context.Keep());
        asset_manager.mCWDPath.deinit(engine_context.Keep());
        engine_context._Internal.JobQueue.Deinit(engine_context);
        engine_context._Internal.ThreadPool.deinit();
        engine_context._Internal.ThreadScratchArenas.Deinit();
        std.testing.expect(engine_context._Internal.KeepHeap.deinit() == .ok) catch @panic("a load left memory behind");
        engine_context._Internal.ScratchArena.deinit();
        std.heap.page_allocator.destroy(engine_context);
        self.mFolder.cleanup();
    }

    fn Write(self: *TestContext, name: []const u8, text: []const u8) !void {
        try self.mFolder.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = text });
    }

    /// A handle to the file called `name`, which is made with `text` in it
    fn File(self: *TestContext, name: []const u8, text: []const u8) !AssetHandle {
        try self.Write(name, text);
        const engine_context = self.mEngineContext;
        const path = try self.mFolder.dir.realPathFileAlloc(std.testing.io, name, engine_context.Scratch());
        return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = path, .path_type = .Abs } });
    }

    /// A pass of the loop, as far as loading goes
    fn Pass(self: *TestContext) !void {
        try self.mEngineContext.mAssetManager.FinishLoads(self.mEngineContext);
    }

    /// Passes until nothing is loading
    fn PassUntilLoaded(self: *TestContext) !void {
        var passes: usize = 0;
        while (self.mEngineContext.mAssetManager.NumLoading() != 0) : (passes += 1) {
            if (passes > 20_000) return error.NeverLoaded;
            try self.Pass();
            try std.testing.io.sleep(.fromMilliseconds(1), .awake);
        }
    }

    fn Changed(self: *TestContext, handle: AssetHandle) !void {
        const engine_context = self.mEngineContext;
        try engine_context.mAssetManager.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .FileUpdate = .{ .mAssetID = handle.mID } });
        try engine_context.mAssetManager.ProcessDestroyedAssets(engine_context);
    }
};

fn WaitFor(count: *std.atomic.Value(u32), wanted: u32) !void {
    var waits: usize = 0;
    while (count.load(.acquire) < wanted) : (waits += 1) {
        if (waits > 20_000) return error.NeverHappened;
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "asking for an asset starts its load on another thread, and it is there once a pass finishes it" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "hello");
    defer handle.ReleaseAsset();

    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    //asking again doesn't load it again
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try std.testing.expect(asset_manager.IsLoading(One, handle.mID));
    try std.testing.expectEqual(@as(usize, 1), asset_manager.NumLoading());
    try WaitFor(&One.gPrepares, 1);
    try std.testing.expect(One.gThread.load(.acquire) != std.Thread.getCurrentId());

    //a pass goes by without waiting for it
    try context.Pass();
    try std.testing.expect(!asset_manager.IsLoaded(One, handle.mID));
    try std.testing.expect(!asset_manager.LoadEnded(handle.mID));

    One.gHold.store(false, .release);
    try context.PassUntilLoaded();
    const asset = try handle.GetAsset(engine_context, One, .WhenReady);
    try std.testing.expectEqualStrings("read: hello", asset.mText.items);
    try std.testing.expect(asset.mFinished);
    try std.testing.expectEqual(@as(u32, 1), One.gPrepares.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), One.gFinishes.load(.acquire));

    //what waited for it has that pass to see it ended
    try std.testing.expect(asset_manager.LoadEnded(handle.mID));
    try context.Pass();
    try std.testing.expect(!asset_manager.LoadEnded(handle.mID));
}

test "a load that fails, in either half, is remembered until the file changes" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "hello");
    defer handle.ReleaseAsset();

    for ([_]*std.atomic.Value(bool){ &One.gFailPrepare, &One.gFailFinish }) |fails| {
        One.Reset();
        fails.store(true, .release);
        try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
        try context.PassUntilLoaded();
        try std.testing.expect(asset_manager.HasLoadFailed(One, handle.mID));
        try std.testing.expect(asset_manager.LoadEnded(handle.mID));
        //not tried again
        try std.testing.expectError(error.NoDefaultAsset, handle.GetAsset(engine_context, One, .WhenReady));
        try std.testing.expectEqual(@as(u32, 1), One.gPrepares.load(.acquire));

        fails.store(false, .release);
        try context.Changed(handle);
        try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
        try context.PassUntilLoaded();
        try std.testing.expect(asset_manager.IsLoaded(One, handle.mID));
        //gone again, for the other half's turn
        try asset_manager.mECSManager.RemoveComponentSync(engine_context, handle.mID, AManager.ECSManagerT.ComponentInd(One));
    }
}

test "a file that changes while it is loading is loaded again" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    var handle = try context.File("a.txt", "old");
    defer handle.ReleaseAsset();

    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try WaitFor(&One.gPrepares, 1);
    try context.Write("a.txt", "new");
    try context.Changed(handle);
    One.gHold.store(false, .release);
    try context.PassUntilLoaded();

    try std.testing.expectEqualStrings("read: new", (try handle.GetAsset(engine_context, One, .WhenReady)).mText.items);
    try std.testing.expectEqual(@as(u32, 2), One.gPrepares.load(.acquire));
    //what the first one read was never finished
    try std.testing.expectEqual(@as(u32, 1), One.gFinishes.load(.acquire));
}

test "an asset nothing holds any more isn't destroyed while it loads, and what it loaded is thrown away" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "hello");
    const asset_id = handle.mID;

    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try WaitFor(&One.gPrepares, 1);
    handle.ReleaseAsset();
    try asset_manager.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .ToDestroyAsset = .{ .mAssetID = asset_id } });
    try asset_manager.ProcessDestroyedAssets(engine_context);
    try std.testing.expect(asset_manager.mECSManager.IsActiveEntity(asset_id));

    One.gHold.store(false, .release);
    try context.PassUntilLoaded();
    try std.testing.expect(!asset_manager.IsLoaded(One, asset_id));
    try std.testing.expectEqual(@as(u32, 0), One.gFinishes.load(.acquire));
    //and now it goes
    try asset_manager.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .ToDestroyAsset = .{ .mAssetID = asset_id } });
    try asset_manager.ProcessDestroyedAssets(engine_context);
    try std.testing.expect(!asset_manager.mECSManager.IsActiveEntity(asset_id));
}

test "with every thread busy a load waits its turn, and a frame's own jobs still run" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handles: [5]AssetHandle = undefined;
    for (&handles, 0..) |*handle, i| {
        var name: [8]u8 = undefined;
        handle.* = try context.File(try std.fmt.bufPrint(&name, "{d}.txt", .{i}), "hello");
    }
    defer for (&handles) |*handle| handle.ReleaseAsset();

    One.gHold.store(true, .release);
    for (handles) |handle| try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try WaitFor(&One.gPrepares, 2);
    try context.Pass();
    //two threads, two loads. The others still count as loading
    try std.testing.expectEqual(@as(u32, 2), One.gPrepares.load(.acquire));
    try std.testing.expectEqual(@as(usize, 5), asset_manager.NumLoading());

    //a group's tasks, none of which can have a thread of its own
    const io = engine_context.Io();
    var results: [50]usize = @splat(0);
    var group: std.Io.Group = .init;
    for (0..results.len) |i| group.async(io, struct {
        fn Run(out: *usize, value: usize) void {
            out.* = value + 1;
        }
    }.Run, .{ &results[i], i });
    try group.await(io);
    for (results, 0..) |result, i| try std.testing.expectEqual(i + 1, result);

    One.gHold.store(false, .release);
    try context.PassUntilLoaded();
    for (handles) |handle| try std.testing.expect(asset_manager.IsLoaded(One, handle.mID));
    try std.testing.expectEqual(@as(u32, 5), One.gPrepares.load(.acquire));
}

test "one file is loaded as two kinds at once, each on its own" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "hello");
    defer handle.ReleaseAsset();

    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, Two, .WhenReady));
    //one asset, being loaded twice
    try std.testing.expectEqual(@as(usize, 1), asset_manager.NumLoading());
    _ = try asset_manager.GetAsset(engine_context, Two, handle.mID, .Now);
    try std.testing.expect(!asset_manager.IsLoading(Two, handle.mID));
    try std.testing.expect(asset_manager.IsLoading(One, handle.mID));

    One.gHold.store(false, .release);
    try context.PassUntilLoaded();
    try std.testing.expect(asset_manager.IsLoaded(One, handle.mID) and asset_manager.IsLoaded(Two, handle.mID));
}

test "asking for an asset now waits for it: started here, already on a thread, or still waiting for one" {
    var context = try TestContext.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var first = try context.File("1.txt", "one");
    defer first.ReleaseAsset();
    var second = try context.File("2.txt", "two");
    defer second.ReleaseAsset();

    try std.testing.expectEqualStrings("read: one", (try first.GetAsset(engine_context, One, .Now)).mText.items);
    //it ended before the pass that tells everyone, so it is still said to have ended during it
    try std.testing.expect(asset_manager.LoadEnded(first.mID));
    try context.Pass();
    try std.testing.expect(asset_manager.LoadEnded(first.mID));
    try context.Pass();
    try std.testing.expect(!asset_manager.LoadEnded(first.mID));

    //the one thread held up with another kind: the second's load has none to run on, so it runs here
    Two.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, first.GetAsset(engine_context, Two, .WhenReady));
    try WaitFor(&Two.gPrepares, 1);
    try std.testing.expectError(error.StillLoading, second.GetAsset(engine_context, One, .WhenReady));
    try std.testing.expectEqualStrings("read: two", (try second.GetAsset(engine_context, One, .Now)).mText.items);
    try std.testing.expectEqual(std.Thread.getCurrentId(), One.gThread.load(.acquire));

    Two.gHold.store(false, .release);
    try std.testing.expectEqualStrings("read: one", (try first.GetAsset(engine_context, Two, .Now)).mText.items);
    try std.testing.expectEqual(@as(usize, 0), asset_manager.NumLoading());
}

test "an asset needed this frame is waited for by the pass, and one needed whenever isn't" {
    var context = try TestContext.Init(3);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var first = try context.File("1.txt", "one");
    defer first.ReleaseAsset();
    var second = try context.File("2.txt", "two");
    defer second.ReleaseAsset();

    One.gMilliseconds.store(50, .release);
    Two.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, first.GetAsset(engine_context, Two, .WhenReady));
    //asking doesn't wait: both load side by side while the rest of the frame goes on
    try std.testing.expectError(error.StillLoading, first.GetAsset(engine_context, One, .ThisFrame));
    try std.testing.expectError(error.StillLoading, second.GetAsset(engine_context, One, .ThisFrame));
    try WaitFor(&One.gPrepares, 2);

    try context.Pass();
    try std.testing.expect(asset_manager.IsLoaded(One, first.mID) and asset_manager.IsLoaded(One, second.mID));
    try std.testing.expect(asset_manager.LoadEnded(second.mID));
    try std.testing.expect(asset_manager.IsLoading(Two, first.mID));
    Two.gHold.store(false, .release);
}

test "an asset is loaded as soon as the soonest of everyone who asked needs it" {
    var context = try TestContext.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var busy = try context.File("busy.txt", "busy");
    defer busy.ReleaseAsset();
    var handle = try context.File("a.txt", "hello");
    defer handle.ReleaseAsset();
    var patient = try context.File("b.txt", "hello");
    defer patient.ReleaseAsset();

    //the one thread is taken, so the others wait for it
    Two.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, busy.GetAsset(engine_context, Two, .WhenReady));
    try WaitFor(&Two.gPrepares, 1);
    try std.testing.expectError(error.StillLoading, patient.GetAsset(engine_context, One, .WhenReady));
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try context.Pass();
    try std.testing.expect(!asset_manager.IsLoaded(One, handle.mID));

    //needed this frame by someone else now, and asking for it less soon after that changes nothing
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .ThisFrame));
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try std.testing.expectEqual(@as(u32, 0), One.gPrepares.load(.acquire));
    //with no thread to be had, the pass loads it itself
    try context.Pass();
    try std.testing.expect(asset_manager.IsLoaded(One, handle.mID));
    try std.testing.expectEqual(std.Thread.getCurrentId(), One.gThread.load(.acquire));
    try std.testing.expect(!asset_manager.IsLoaded(One, patient.mID));
    Two.gHold.store(false, .release);
}

test "a file that changes while it is needed this frame is loaded again in the same pass" {
    var context = try TestContext.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    var handle = try context.File("a.txt", "old");
    defer handle.ReleaseAsset();

    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .ThisFrame));
    try WaitFor(&One.gPrepares, 1);
    try context.Write("a.txt", "new");
    try context.Changed(handle);
    One.gHold.store(false, .release);
    try context.Pass();
    try std.testing.expectEqualStrings("read: new", (try handle.GetAsset(engine_context, One, .WhenReady)).mText.items);
}

test "waiting for what this frame needs, the pass loads what no thread has started rather than wait in line" {
    var context = try TestContext.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var first = try context.File("1.txt", "one");
    defer first.ReleaseAsset();
    var second = try context.File("2.txt", "two");
    defer second.ReleaseAsset();

    //the one thread has the first, and is only done with it once the second has been loaded: by this thread, or never
    One.gHold.store(true, .release);
    One.gReleasedByTwo.store(true, .release);
    try std.testing.expectError(error.StillLoading, first.GetAsset(engine_context, One, .ThisFrame));
    try WaitFor(&One.gPrepares, 1);
    try std.testing.expectError(error.StillLoading, second.GetAsset(engine_context, Two, .ThisFrame));
    try context.Pass();
    try std.testing.expect(asset_manager.IsLoaded(One, first.mID) and asset_manager.IsLoaded(Two, second.mID));
    try std.testing.expectEqual(std.Thread.getCurrentId(), Two.gThread.load(.acquire));
}

test "an asset loaded again stays in use until the new one takes its place, or if it can't be loaded" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "old");
    defer handle.ReleaseAsset();
    _ = try handle.GetAsset(engine_context, Swapped, .Now);
    try context.Pass();
    try context.Pass();

    Swapped.gHold.store(true, .release);
    try context.Write("a.txt", "slow new");
    try asset_manager.Reload(engine_context, Swapped, handle.mID, false);
    try WaitFor(&Swapped.gPrepares, 2);
    try context.Pass();
    try std.testing.expectEqualStrings("old", (try handle.GetAsset(engine_context, Swapped, .Now)).mText.items);
    try std.testing.expect(asset_manager.IsLoading(Swapped, handle.mID) and !asset_manager.LoadEnded(handle.mID));

    Swapped.gHold.store(false, .release);
    try context.PassUntilLoaded();
    try std.testing.expectEqualStrings("slow new", (try handle.GetAsset(engine_context, Swapped, .Now)).mText.items);
    try std.testing.expect(asset_manager.LoadEnded(handle.mID));

    try context.Write("a.txt", "broken");
    try asset_manager.Reload(engine_context, Swapped, handle.mID, false);
    try context.PassUntilLoaded();
    const asset = try handle.GetAsset(engine_context, Swapped, .Now);
    try std.testing.expectEqualStrings("slow new", asset.mText.items);
    try std.testing.expectEqual(@as(u32, 1), asset.mFailed);
    try std.testing.expect(!asset_manager.HasLoadFailed(Swapped, handle.mID));
}

test "everything being loaded again takes its place at once, with the first loads of its kind, and nothing else waits" {
    var context = try TestContext.Init(4);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handles: [4]AssetHandle = undefined;
    for (&handles, [_][]const u8{ "quick.txt", "slow.txt", "broken.txt", "first.txt" }) |*handle, name| handle.* = try context.File(name, "old");
    defer for (&handles) |*handle| handle.ReleaseAsset();
    for (handles[0..3]) |handle| _ = try handle.GetAsset(engine_context, Swapped, .Now);

    Swapped.gHold.store(true, .release);
    try context.Write("quick.txt", "new");
    try context.Write("slow.txt", "slow new");
    try context.Write("broken.txt", "broken");
    for (handles[0..3]) |handle| try asset_manager.Reload(engine_context, Swapped, handle.mID, false);
    try std.testing.expectError(error.StillLoading, handles[3].GetAsset(engine_context, Swapped, .WhenReady));
    try std.testing.expectError(error.StillLoading, handles[3].GetAsset(engine_context, One, .WhenReady));

    //all but the slow one are done long since
    try WaitFor(&Swapped.gPrepares, 7);
    for (0..30) |_| {
        try context.Pass();
        try std.testing.io.sleep(.fromMilliseconds(2), .awake);
        for (handles[0..3]) |handle| try std.testing.expectEqualStrings("old", asset_manager.GetLoadedAsset(Swapped, handle.mID).?.mText.items);
        try std.testing.expect(!asset_manager.IsLoaded(Swapped, handles[3].mID));
    }
    try std.testing.expect(asset_manager.IsLoaded(One, handles[3].mID));

    Swapped.gHold.store(false, .release);
    var passes: usize = 0;
    while (asset_manager.GetLoadedAsset(Swapped, handles[1].mID).?.mReplaced == 0) : (passes += 1) {
        try std.testing.expect(passes < 20_000);
        try std.testing.expectEqual(@as(u32, 0), asset_manager.GetLoadedAsset(Swapped, handles[0].mID).?.mReplaced);
        try std.testing.expect(!asset_manager.IsLoaded(Swapped, handles[3].mID));
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
        try context.Pass();
    }
    //the very pass the last one was done in
    try std.testing.expectEqualStrings("new", asset_manager.GetLoadedAsset(Swapped, handles[0].mID).?.mText.items);
    try std.testing.expectEqual(@as(u32, 1), asset_manager.GetLoadedAsset(Swapped, handles[2].mID).?.mFailed);
    try std.testing.expect(asset_manager.IsLoaded(Swapped, handles[3].mID));
    try std.testing.expectEqual(@as(usize, 0), asset_manager.NumLoading());
}

test "a loaded asset whose file changes stays as it was until the new version is there, by itself, and if that can't be loaded" {
    var context = try TestContext.Init(3);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "old");
    defer handle.ReleaseAsset();
    var slow = try context.File("slow.txt", "slow");
    defer slow.ReleaseAsset();
    _ = try handle.GetAsset(engine_context, One, .Now);
    _ = try slow.GetAsset(engine_context, Swapped, .Now);

    One.gHold.store(true, .release);
    try context.Write("a.txt", "new");
    try context.Changed(handle);
    try WaitFor(&One.gPrepares, 2);
    try context.Pass();
    try std.testing.expectEqualStrings("read: old", asset_manager.GetLoadedAsset(One, handle.mID).?.mText.items);
    try std.testing.expect(!asset_manager.IsArriving(One, handle.mID));

    //it doesn't wait for what has to be replaced together
    Swapped.gHold.store(true, .release);
    try asset_manager.Reload(engine_context, Swapped, slow.mID, false);
    One.gHold.store(false, .release);
    var passes: usize = 0;
    while (asset_manager.IsLoading(One, handle.mID)) : (passes += 1) {
        try std.testing.expect(passes < 20_000);
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
        try context.Pass();
    }
    try std.testing.expectEqualStrings("read: new", asset_manager.GetLoadedAsset(One, handle.mID).?.mText.items);
    try std.testing.expect(asset_manager.IsLoading(Swapped, slow.mID));
    Swapped.gHold.store(false, .release);
}

test "an asset on its way for the first time is arriving, one of none or already there isn't" {
    var context = try TestContext.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "hello");
    defer handle.ReleaseAsset();
    try std.testing.expect(!asset_manager.IsArriving(One, AssetHandle.NullObject));
    try std.testing.expect(!asset_manager.IsArriving(One, handle.mID));
    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, handle.GetAsset(engine_context, One, .WhenReady));
    try std.testing.expect(asset_manager.IsArriving(One, handle.mID) and !asset_manager.IsArriving(Two, handle.mID));
    try std.testing.expect(!asset_manager.IsArriving(One, AssetHandle.NullObject));
    One.gHold.store(false, .release);
    try context.PassUntilLoaded();
    try std.testing.expect(!asset_manager.IsArriving(One, handle.mID));
}

test "a file it depends on changing while an asset is loaded again has that start over" {
    var context = try TestContext.Init(2);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var handle = try context.File("a.txt", "slow");
    defer handle.ReleaseAsset();
    _ = try handle.GetAsset(engine_context, Swapped, .Now);

    Swapped.gHold.store(true, .release);
    try asset_manager.Reload(engine_context, Swapped, handle.mID, true);
    try WaitFor(&Swapped.gPrepares, 2);
    try asset_manager.Reload(engine_context, Swapped, handle.mID, true);
    Swapped.gHold.store(false, .release);
    try context.PassUntilLoaded();
    try std.testing.expectEqual(@as(u32, 3), Swapped.gPrepares.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), (try handle.GetAsset(engine_context, Swapped, .Now)).mReplaced);
}

test "with no threads to load on, an asset is loaded when it is asked for" {
    var context = try TestContext.Init(0);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    var handle = try context.File("a.txt", "hello");
    defer handle.ReleaseAsset();
    try std.testing.expectEqualStrings("read: hello", (try handle.GetAsset(engine_context, One, .WhenReady)).mText.items);
    try std.testing.expectEqual(std.Thread.getCurrentId(), One.gThread.load(.acquire));
}

test "closing down tells what is still loading to stop, and leaves nothing behind" {
    var context = try TestContext.Init(1);
    const engine_context = context.mEngineContext;
    const running = try context.File("1.txt", "one");
    const waiting = try context.File("2.txt", "two");

    One.gHold.store(true, .release);
    try std.testing.expectError(error.StillLoading, running.GetAsset(engine_context, One, .WhenReady));
    try WaitFor(&One.gPrepares, 1);
    try std.testing.expectError(error.StillLoading, waiting.GetAsset(engine_context, One, .WhenReady));
    //held up for good, so this only returns if the load is really stopped. It checks for memory left behind too
    context.Deinit();
    try std.testing.expectEqual(@as(u32, 1), One.gCanceled.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), One.gPrepares.load(.acquire));
}
