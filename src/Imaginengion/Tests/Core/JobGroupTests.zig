//! The engine's Io for jobs (EngineContext.Io, Core/JobGroup.zig): a group's tasks go on the engine's job queue as async
//! adds them, and await has the waiting thread run the ones not started yet. Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const Allocators = @import("../../Core/Allocators.zig");
const JobQueue = @import("../../Core/JobQueue.zig");

/// A context with a job pool of `workers` threads (none for 0), and the pool to tear down
const TestJobs = struct {
    mEngineContext: *EngineContext,
    mThreads: ?*std.Io.Threaded = null,

    fn Init(workers: usize) !TestJobs {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        var self: TestJobs = .{ .mEngineContext = engine_context };
        if (workers > 0) {
            const threads = try std.heap.page_allocator.create(std.Io.Threaded);
            threads.* = std.Io.Threaded.init(std.heap.page_allocator, .{ .async_limit = .nothing, .concurrent_limit = .limited(workers) });
            self.mThreads = threads;
            engine_context.mJobPool = .{ .mIo = threads.io(), .mWorkers = workers };
            engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
        }
        return self;
    }

    fn Deinit(self: TestJobs) !void {
        if (self.mThreads) |threads| {
            self.mEngineContext._Internal.JobQueue.Deinit(self.mEngineContext);
            threads.deinit();
            std.heap.page_allocator.destroy(threads);
        }
        self.mEngineContext._Internal.ThreadScratchArenas.Deinit();
        const leak_check = self.mEngineContext._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(self.mEngineContext);
        try std.testing.expect(leak_check == .ok);
    }
};

fn Doubles(results: []u64, index: usize) void {
    results[index] = index * 2;
}

test "a job group's tasks have all run once await returns, with threads or without" {
    for ([_]usize{ 0, 4 }) |workers| {
        const jobs = try TestJobs.Init(workers);
        defer jobs.Deinit() catch unreachable;
        const io = jobs.mEngineContext.Io();
        var results: [100]u64 = @splat(std.math.maxInt(u64));

        var group: std.Io.Group = .init;
        for (0..results.len) |index| group.async(io, Doubles, .{ &results, index });
        try group.await(io);
        for (results, 0..) |result, index| try std.testing.expectEqual(index * 2, result);
    }
}

/// How many Meets tasks have started, and the thread each ran on
var gArrived: std.atomic.Value(u32) = .init(0);

fn Meets(thread: *std.Thread.Id, met: *bool) void {
    thread.* = std.Thread.getCurrentId();
    _ = gArrived.fetchAdd(1, .acq_rel);
    var spins: u64 = 0;
    while (gArrived.load(.acquire) < 2 and spins < 4_000_000_000) : (spins += 1) std.atomic.spinLoopHint();
    met.* = gArrived.load(.acquire) >= 2;
}

test "the thread waiting on a job group works through it too, side by side with the pool" {
    const jobs = try TestJobs.Init(1);
    defer jobs.Deinit() catch unreachable;
    const io = jobs.mEngineContext.Io();
    gArrived = .init(0);
    var threads: [2]std.Thread.Id = undefined;
    var met = [_]bool{ false, false };

    var group: std.Io.Group = .init;
    for (0..2) |index| group.async(io, Meets, .{ &threads[index], &met[index] });
    try group.await(io);

    //one worker and this thread, each running one at the same time
    try std.testing.expect(met[0] and met[1]);
    try std.testing.expect(threads[0] != threads[1]);
    const this_thread = std.Thread.getCurrentId();
    try std.testing.expect(threads[0] == this_thread or threads[1] == this_thread);
}

/// Meets, then takes some scratch memory and writes down which arena it came from
fn MeetsAndAllocates(engine_context: *EngineContext, thread: *std.Thread.Id, met: *bool, arena: **std.heap.ArenaAllocator) void {
    Meets(thread, met);
    _ = engine_context.Scratch().alloc(u8, 4096) catch unreachable;
    arena.* = Allocators.ScratchArenaOf(engine_context);
}

test "a task on a worker thread takes scratch memory from that thread's own arena, the waiting thread from the engine's" {
    const jobs = try TestJobs.Init(1);
    defer jobs.Deinit() catch unreachable;
    const engine_context = jobs.mEngineContext;
    const io = engine_context.Io();
    gArrived = .init(0);
    var threads: [2]std.Thread.Id = undefined;
    var met = [_]bool{ false, false };
    var arenas: [2]*std.heap.ArenaAllocator = undefined;

    var group: std.Io.Group = .init;
    for (0..2) |index| group.async(io, MeetsAndAllocates, .{ engine_context, &threads[index], &met[index], &arenas[index] });
    try group.await(io);

    try std.testing.expect(met[0] and met[1]);
    const this_thread = std.Thread.getCurrentId();
    for (threads, arenas) |thread, arena| {
        if (thread == this_thread) {
            try std.testing.expect(arena == &engine_context._Internal.ScratchArena);
        } else {
            try std.testing.expect(arena != &engine_context._Internal.ScratchArena);
            try std.testing.expect(arena.queryCapacity() >= 4096);
        }
    }
    //emptied with the engine's at the end of the frame, keeping the memory
    engine_context._Internal.ThreadScratchArenas.Reset();
}

/// Counts how often each task ran, how many ran at once, and which threads ran any
const Counting = struct {
    mRan: [300]std.atomic.Value(u32) = @splat(.init(0)),
    mRunning: std.atomic.Value(u32) = .init(0),
    mMostRunning: std.atomic.Value(u32) = .init(0),
    mByWaitingThread: std.atomic.Value(u32) = .init(0),
    mWaitingThread: std.Thread.Id,

    fn Run(self: *Counting, index: usize) void {
        _ = self.mMostRunning.fetchMax(self.mRunning.fetchAdd(1, .acq_rel) + 1, .acq_rel);
        if (std.Thread.getCurrentId() == self.mWaitingThread) _ = self.mByWaitingThread.fetchAdd(1, .acq_rel);
        //long enough for the others to come and take some
        std.testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
        _ = self.mRan[index].fetchAdd(1, .acq_rel);
        _ = self.mRunning.fetchSub(1, .acq_rel);
    }

    fn RunGroup(io: std.Io) !Counting {
        var self: Counting = .{ .mWaitingThread = std.Thread.getCurrentId() };
        var group: std.Io.Group = .init;
        for (0..self.mRan.len) |index| group.async(io, Run, .{ &self, index });
        try group.await(io);
        for (&self.mRan) |*ran| try std.testing.expectEqual(@as(u32, 1), ran.load(.acquire));
        return self;
    }
};

test "far more tasks than threads: each runs once, shared by the pool and the waiting thread, never more at once than there are threads" {
    const jobs = try TestJobs.Init(4);
    defer jobs.Deinit() catch unreachable;
    //one group straight after another: a thread still leaving the last one doesn't matter
    for (0..5) |_| {
        const counts = try Counting.RunGroup(jobs.mEngineContext.Io());
        const most = counts.mMostRunning.load(.acquire);
        const here = counts.mByWaitingThread.load(.acquire);
        try std.testing.expect(most > 1 and most <= 5);
        try std.testing.expect(here > 0 and here < counts.mRan.len);
    }
}

test "the threads start on a group's tasks before it is awaited" {
    const jobs = try TestJobs.Init(1);
    defer jobs.Deinit() catch unreachable;
    const io = jobs.mEngineContext.Io();
    var ran: std.atomic.Value(bool) = .init(false);
    var group: std.Io.Group = .init;
    group.async(io, struct {
        fn Run(flag: *std.atomic.Value(bool)) void {
            flag.store(true, .release);
        }
    }.Run, .{&ran});
    var waits: usize = 0;
    while (!ran.load(.acquire)) : (waits += 1) {
        try std.testing.expect(waits < 20_000);
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    try group.await(io);
}

test "a frame's tasks behind a queue of long jobs are run by the thread waiting for them, which leaves the long ones alone" {
    const jobs = try TestJobs.Init(1);
    defer jobs.Deinit() catch unreachable;
    const engine_context = jobs.mEngineContext;
    const queue = &engine_context._Internal.JobQueue;
    const Long = struct {
        mJob: JobQueue.Job = .{ .mRun = &Run },
        var gGo: std.atomic.Value(bool) = .init(false);
        fn Run(_: *JobQueue.Job) void {
            while (!gGo.load(.acquire)) std.testing.io.sleep(.fromMilliseconds(1), .awake) catch return;
        }
    };
    Long.gGo.store(false, .release);
    var long: [3]Long = @splat(.{});
    for (&long) |*job| queue.Add(engine_context, &job.mJob);

    const counts = try Counting.RunGroup(engine_context.Io());
    try std.testing.expectEqual(@as(u32, counts.mRan.len), counts.mByWaitingThread.load(.acquire));
    //one on the thread there is, the others still waiting for it
    try std.testing.expectEqual(JobQueue.State.Queued, long[2].mJob.GetState());
    Long.gGo.store(true, .release);
    for (&long) |*job| queue.WaitFor(engine_context, &job.mJob);
}
