//! The queue of jobs that go on while the loop does (Core/JobQueue.zig): always queued, run in order by the engine's one
//! set of threads, and by the main thread for one it waits for that hasn't started. Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const JobQueue = @import("../../Core/JobQueue.zig");

const Context = struct {
    mEngineContext: *EngineContext,

    fn Init(workers: usize) !Context {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{ .async_limit = .nothing, .concurrent_limit = .limited(workers) });
        engine_context.mJobPool = .{ .mIo = engine_context._Internal.ThreadPool.io(), .mWorkers = workers };
        Work.gIo = engine_context.mJobPool.mIo.?;
        return .{ .mEngineContext = engine_context };
    }

    fn Deinit(self: Context) void {
        self.mEngineContext._Internal.JobQueue.Deinit(self.mEngineContext);
        self.mEngineContext._Internal.ThreadPool.deinit();
        std.testing.expect(self.mEngineContext._Internal.KeepHeap.deinit() == .ok) catch @panic("the queue left memory behind");
        std.heap.page_allocator.destroy(self.mEngineContext);
    }
};

/// A job that writes down when it ran, and on which thread
const Work = struct {
    mJob: JobQueue.Job = .{ .mRun = &Run },
    /// Held up until this is false, or it is canceled
    mHold: ?*std.atomic.Value(bool) = null,
    mStarted: std.atomic.Value(bool) = .init(false),
    mTurn: u32 = 0,
    mThread: std.Thread.Id = 0,
    mCanceled: bool = false,

    var gTurns: std.atomic.Value(u32) = .init(0);
    /// How many are running right now, and the most there have been
    var gRunning: std.atomic.Value(u32) = .init(0);
    var gMostRunning: std.atomic.Value(u32) = .init(0);

    /// The threads' own, which a cancel reaches it by
    var gIo: std.Io = undefined;

    fn Run(job: *JobQueue.Job) void {
        const self: *Work = @fieldParentPtr("mJob", job);
        self.mTurn = gTurns.fetchAdd(1, .acq_rel);
        self.mThread = std.Thread.getCurrentId();
        _ = gMostRunning.fetchMax(gRunning.fetchAdd(1, .acq_rel) + 1, .acq_rel);
        defer _ = gRunning.fetchSub(1, .acq_rel);
        self.mStarted.store(true, .release);
        const hold = self.mHold orelse return;
        while (hold.load(.acquire)) gIo.sleep(.fromMilliseconds(1), .awake) catch {
            self.mCanceled = true;
            return;
        };
    }

    fn WaitUntilStarted(self: *const Work) !void {
        for (0..20_000) |_| {
            if (self.mStarted.load(.acquire)) return;
            try std.testing.io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.NeverStarted;
    }
};

test "jobs past the number of threads all queue, and run in order without anyone adding them again" {
    const context = try Context.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const queue = &engine_context._Internal.JobQueue;
    var hold: std.atomic.Value(bool) = .init(true);
    var works: [20]Work = @splat(.{});
    Work.gTurns.store(0, .release);
    works[0].mHold = &hold;

    for (&works) |*work| queue.Add(engine_context, &work.mJob);
    try works[0].WaitUntilStarted();
    for (works[1..]) |*work| try std.testing.expectEqual(JobQueue.State.Queued, work.mJob.GetState());

    //no more than letting the first go: the thread goes on to the rest by itself
    hold.store(false, .release);
    try works[19].WaitUntilStarted();
    queue.WaitFor(engine_context, &works[19].mJob);
    for (&works, 0..) |*work, i| {
        try std.testing.expectEqual(JobQueue.State.Done, work.mJob.GetState());
        try std.testing.expectEqual(@as(u32, @intCast(i)), work.mTurn);
        try std.testing.expect(work.mThread != std.Thread.getCurrentId());
    }
}

test "no more jobs run at once than there are threads" {
    const context = try Context.Init(3);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    var hold: std.atomic.Value(bool) = .init(true);
    var works: [12]Work = @splat(.{ .mHold = &hold });
    Work.gMostRunning.store(0, .release);

    for (&works) |*work| engine_context._Internal.JobQueue.Add(engine_context, &work.mJob);
    for (works[0..3]) |*work| try work.WaitUntilStarted();
    try std.testing.io.sleep(.fromMilliseconds(20), .awake);
    for (works[3..]) |*work| try std.testing.expect(!work.mStarted.load(.acquire));
    hold.store(false, .release);
    for (&works) |*work| while (work.mJob.GetState() != .Done) try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    try std.testing.expectEqual(@as(u32, 3), Work.gMostRunning.load(.acquire));
}

test "waiting for a job no thread has runs it here, and leaves the ones before it queued" {
    const context = try Context.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const queue = &engine_context._Internal.JobQueue;
    var hold: std.atomic.Value(bool) = .init(true);
    var works: [3]Work = @splat(.{});
    works[0].mHold = &hold;
    for (&works) |*work| queue.Add(engine_context, &work.mJob);
    try works[0].WaitUntilStarted();

    queue.WaitFor(engine_context, &works[2].mJob);
    try std.testing.expectEqual(std.Thread.getCurrentId(), works[2].mThread);
    try std.testing.expectEqual(JobQueue.State.Queued, works[1].mJob.GetState());

    //one taken out never runs
    try std.testing.expect(queue.Remove(engine_context, &works[1].mJob));
    try std.testing.expect(!queue.Remove(engine_context, &works[0].mJob));
    hold.store(false, .release);
    queue.WaitFor(engine_context, &works[0].mJob);
    try std.testing.expect(!works[1].mStarted.load(.acquire));
}

test "canceling a running job stops that one only, and the queue goes on" {
    const context = try Context.Init(1);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const queue = &engine_context._Internal.JobQueue;
    var hold: std.atomic.Value(bool) = .init(true);
    var stuck: Work = .{ .mHold = &hold };
    var next: Work = .{};
    queue.Add(engine_context, &stuck.mJob);
    try stuck.WaitUntilStarted();
    queue.Add(engine_context, &next.mJob);

    queue.CancelRunning(engine_context, &stuck.mJob);
    try std.testing.expect(stuck.mCanceled);
    try std.testing.expectEqual(JobQueue.State.Done, stuck.mJob.GetState());
    queue.WaitFor(engine_context, &next.mJob);
    try std.testing.expect(next.mStarted.load(.acquire) and !next.mCanceled);
}

test "a great many short jobs, added while others run, are each run once" {
    const context = try Context.Init(4);
    defer context.Deinit();
    const engine_context = context.mEngineContext;
    const queue = &engine_context._Internal.JobQueue;
    const works = try std.testing.allocator.alloc(Work, 5000);
    defer std.testing.allocator.free(works);
    @memset(works, .{});
    Work.gTurns.store(0, .release);
    for (works) |*work| queue.Add(engine_context, &work.mJob);
    //waiting for them takes part too, from the other end
    var i = works.len;
    while (i > 0) : (i -= 1) queue.WaitFor(engine_context, &works[i - 1].mJob);
    try std.testing.expectEqual(@as(u32, 5000), Work.gTurns.load(.acquire));
}

fn Double(hold: ?*std.atomic.Value(bool), value: u64) struct { Value: u64, Thread: std.Thread.Id } {
    if (hold) |held| while (held.load(.acquire)) Work.gIo.sleep(.fromMilliseconds(1), .awake) catch break;
    return .{ .Value = value * 2, .Thread = std.Thread.getCurrentId() };
}

test "the engine's Io queues any number of jobs of their own, and hands back what each returns" {
    for ([_]usize{ 0, 1, 3 }) |workers| {
        const context = try Context.Init(@max(1, workers));
        defer context.Deinit();
        if (workers == 0) context.mEngineContext.mJobPool = .{};
        const io = context.mEngineContext.Io();
        const Result = @typeInfo(@TypeOf(Double)).@"fn".return_type.?;
        var futures: [200]std.Io.Future(Result) = undefined;
        for (&futures, 0..) |*future, i| future.* = io.async(Double, .{ null, i });
        for (&futures, 0..) |*future, i| try std.testing.expectEqual(i * 2, future.await(io).Value);
        //asked again, it is the same
        try std.testing.expectEqual(@as(u64, 398), futures[199].await(io).Value);
    }
}

test "canceling a job on the engine's Io ends one that is running, and still has the result of one that never started" {
    const context = try Context.Init(1);
    defer context.Deinit();
    const io = context.mEngineContext.Io();
    var hold: std.atomic.Value(bool) = .init(true);
    var stuck = io.async(Double, .{ &hold, 4 });
    var waiting = io.async(Double, .{ null, 5 });
    try std.testing.io.sleep(.fromMilliseconds(20), .awake);
    const never_started = waiting.cancel(io);
    try std.testing.expectEqual(@as(u64, 10), never_started.Value);
    try std.testing.expectEqual(std.Thread.getCurrentId(), never_started.Thread);
    //it would never end by itself
    try std.testing.expectEqual(@as(u64, 8), stuck.cancel(io).Value);
}
