//! A job on its own on the engine's Io (EngineContext.Io), as std.Io.async hands back a std.Io.Future for: it goes on the
//! engine's job queue (JobQueue) whether or not a thread is free, and can go on for longer than a pass of the loop, like an
//! asset loading (LoadJob). E.g.
//!     var future = engine_context.Io().async(Work, .{argument});
//!     ...
//!     const result = future.await(engine_context.Io());
//! await runs it on the calling thread if no other has got to it. cancel has the next thing it asks of its Io fail with
//! error.Canceled if it is running, and runs it here if it isn't, as a future's result is always the function's.
//! Unlike a group's tasks (JobGroup), one can be started inside an open transaction, so it mustn't touch the ECSs.
//! io.concurrent isn't had: it promises to run beside its caller straight away, which a queue can't.
//! These are the vtable's calls (Core/Ios.zig)
const JobFuture = @This();

const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const JobQueue = @import("JobQueue.zig");

const Start = *const fn (context: *const anyopaque, result: *anyopaque) void;

mJob: JobQueue.Job = .{ .mRun = &Run },
/// Where the copied argument and the result are
mArena: std.heap.ArenaAllocator,
mStart: Start,
mContext: [*]u8 = undefined,
mResult: [*]u8 = undefined,

/// Null if it ran here and now, its result in `result`: there are no threads, or no memory to queue it in
pub fn Async(userdata: ?*anyopaque, result: []u8, result_alignment: std.mem.Alignment, context: []const u8, context_alignment: std.mem.Alignment, start: Start) ?*std.Io.AnyFuture {
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    if (JobQueue.HasThreads(engine_context)) {
        if (Make(engine_context.Keep(), result.len, result_alignment, context, context_alignment, start)) |self| {
            engine_context._Internal.JobQueue.Add(engine_context, &self.mJob);
            return @ptrCast(self);
        } else |_| {}
    }
    start(context.ptr, result.ptr);
    return null;
}

pub fn Await(userdata: ?*anyopaque, any_future: *std.Io.AnyFuture, result: []u8, _: std.mem.Alignment) void {
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    const self: *JobFuture = @ptrCast(@alignCast(any_future));
    engine_context._Internal.JobQueue.WaitFor(engine_context, &self.mJob);
    self.Collect(engine_context, result);
}

pub fn Cancel(userdata: ?*anyopaque, any_future: *std.Io.AnyFuture, result: []u8, _: std.mem.Alignment) void {
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    const self: *JobFuture = @ptrCast(@alignCast(any_future));
    const queue = &engine_context._Internal.JobQueue;
    queue.RunIfWaiting(engine_context, &self.mJob);
    queue.CancelRunning(engine_context, &self.mJob);
    self.Collect(engine_context, result);
}

fn Make(keep_allocator: std.mem.Allocator, result_len: usize, result_alignment: std.mem.Alignment, context: []const u8, context_alignment: std.mem.Alignment, start: Start) !*JobFuture {
    const self = try keep_allocator.create(JobFuture);
    errdefer keep_allocator.destroy(self);
    self.* = .{ .mArena = std.heap.ArenaAllocator.init(keep_allocator), .mStart = start };
    errdefer self.mArena.deinit();
    const arena = self.mArena.allocator();
    //at least a byte, for a function with no result or no arguments
    self.mContext = arena.rawAlloc(@max(1, context.len), context_alignment, @returnAddress()) orelse return error.OutOfMemory;
    self.mResult = arena.rawAlloc(@max(1, result_len), result_alignment, @returnAddress()) orelse return error.OutOfMemory;
    @memcpy(self.mContext[0..context.len], context);
    return self;
}

fn Run(job: *JobQueue.Job) void {
    const self: *JobFuture = @fieldParentPtr("mJob", job);
    self.mStart(self.mContext, self.mResult);
}

/// Hands over the result of one that has ended, and lets go of it
fn Collect(self: *JobFuture, engine_context: *EngineContext, result: []u8) void {
    std.debug.assert(self.mJob.GetState() == .Done);
    @memcpy(result, self.mResult[0..result.len]);
    self.mArena.deinit();
    engine_context.Keep().destroy(self);
}
