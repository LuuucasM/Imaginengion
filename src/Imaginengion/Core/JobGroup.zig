//! The tasks of one std.Io.Group on one of the engine's Ios:
//!   - EngineContext.Io: Group.async queues each task on the engine's job queue (JobQueue) right away, so the threads start
//!     on them while the rest are still being queued. Group.await runs the ones no thread has got to on the waiting thread,
//!     then waits for the others to end
//!   - EngineContext.AriaIo, for transactions: Group.async only adds the task here, since a batch needs all of its tasks to
//!     begin (Transactions.RunTasks, which Group.await calls). Each round's tasks then go on the job queue, as a group of
//!     the first kind (ParallelFor)
//! The group's token holds this between async and await.
const JobGroup = @This();

const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const JobQueue = @import("JobQueue.zig");
const Tracy = @import("Tracy.zig");

/// Where the tasks and their copied arguments live
mArena: std.heap.ArenaAllocator,
/// AriaIo's tasks, in the order they were added
mTasks: std.ArrayList(Task) = .empty,
/// Io's tasks on the job queue, the last one added first (QueuedTask.mPrevious)
mLast: ?*QueuedTask = null,
mBatch: JobQueue.Batch = .{},

/// One task: Group.async's function and a copy of its arguments
pub const Task = struct {
    mContext: *const anyopaque,
    mStart: *const fn (context: *const anyopaque) void,

    pub fn Run(self: Task) void {
        self.mStart(self.mContext);
    }
};

const QueuedTask = struct {
    mJob: JobQueue.Job = .{ .mRun = &Run },
    mTask: Task,
    mPrevious: ?*QueuedTask,

    fn Run(job: *JobQueue.Job) void {
        const self: *QueuedTask = @fieldParentPtr("mJob", job);
        self.mTask.Run();
    }
};

/// The engine's threads, which the job queue runs its jobs on, and how many there are besides the main one. No Io runs
/// everything on the calling thread (tests that don't ask for any)
pub const Pool = struct {
    mIo: ?std.Io = null,
    mWorkers: usize = 0,
};

/// The JobGroup `group` holds, null for one nothing was added to
pub fn Of(group: *std.Io.Group) ?*JobGroup {
    const token = group.token.load(.acquire) orelse return null;
    return @ptrCast(@alignCast(token));
}

/// `group`'s JobGroup, made the first time
fn OfOrMake(keep_allocator: std.mem.Allocator, group: *std.Io.Group) !*JobGroup {
    if (Of(group)) |self| return self;
    const made = try keep_allocator.create(JobGroup);
    made.* = .{ .mArena = std.heap.ArenaAllocator.init(keep_allocator) };
    group.token.store(made, .release);
    return made;
}

/// Lets go of the tasks, and leaves `group` empty, as Group.await and Group.cancel have to
pub fn Free(self: *JobGroup, keep_allocator: std.mem.Allocator, group: *std.Io.Group) void {
    self.mArena.deinit();
    keep_allocator.destroy(self);
    group.token.store(null, .release);
}

/// A task with its arguments copied
fn MakeTask(self: *JobGroup, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (context: *const anyopaque) void) !Task {
    const copy = self.mArena.allocator().rawAlloc(context.len, context_alignment, @returnAddress()) orelse return error.OutOfMemory;
    @memcpy(copy[0..context.len], context);
    return .{ .mContext = copy, .mStart = start };
}

/// Calls run(context, i) once for every i below `count`, each a job of its own on the engine's job queue, and returns once
/// all of them have ended, the calling thread running the ones no other has got to
pub fn ParallelFor(engine_context: *EngineContext, count: usize, context: anytype, comptime run: fn (@TypeOf(context), usize) void) void {
    const io = engine_context.Io();
    var group: std.Io.Group = .init;
    for (0..count) |index| group.async(io, run, .{ context, index });
    group.await(io) catch |err| std.debug.panic("Waiting for jobs was {s}", .{@errorName(err)});
}

//----------------the vtable's group calls (Core/Ios.zig)----------------

/// Io's: the task is queued for the engine's threads. With no memory to queue it in, it runs right away instead, and so
/// does one inside an open transaction (a refit from a serial hook's cast): it reads through the transaction, which writes
/// down what is read, and that isn't safe from several threads
pub fn GroupAsync(userdata: ?*anyopaque, group: *std.Io.Group, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (context: *const anyopaque) void) void {
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    if (engine_context.mTransactions.Current() != null) return start(context.ptr);
    Queue(engine_context, group, context, context_alignment, start) catch start(context.ptr);
}

fn Queue(engine_context: *EngineContext, group: *std.Io.Group, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (context: *const anyopaque) void) !void {
    const self = try OfOrMake(engine_context.Keep(), group);
    const task = try self.MakeTask(context, context_alignment, start);
    const queued = try self.mArena.allocator().create(QueuedTask);
    queued.* = .{ .mTask = task, .mPrevious = self.mLast };
    queued.mJob.mBatch = &self.mBatch;
    self.mLast = queued;
    engine_context._Internal.JobQueue.Add(engine_context, &queued.mJob);
}

/// Io's: this thread takes the group's tasks no other has got to, from the last one, as the threads take them from the
/// first. Then it waits for the ones they are running
pub fn GroupAwait(userdata: ?*anyopaque, group: *std.Io.Group, token: *anyopaque) std.Io.Cancelable!void {
    const zone = Tracy.ZoneInit("JobGroup::Await", @src());
    defer zone.Deinit();
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    const self: *JobGroup = @ptrCast(@alignCast(token));
    var next = self.mLast;
    while (next) |queued| : (next = queued.mPrevious) engine_context._Internal.JobQueue.RunIfWaiting(engine_context, &queued.mJob);
    engine_context._Internal.JobQueue.WaitForBatch(engine_context, &self.mBatch);
    self.Free(engine_context.Keep(), group);
}

/// Either's: tasks not started never are, and the ones that are are waited for
pub fn GroupCancel(userdata: ?*anyopaque, group: *std.Io.Group, token: *anyopaque) void {
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    const self: *JobGroup = @ptrCast(@alignCast(token));
    var next = self.mLast;
    while (next) |queued| : (next = queued.mPrevious) _ = engine_context._Internal.JobQueue.Remove(engine_context, &queued.mJob);
    engine_context._Internal.JobQueue.WaitForBatch(engine_context, &self.mBatch);
    self.Free(engine_context.Keep(), group);
}

/// AriaIo's: only adds the task. With no memory to, it runs right away instead
pub fn AriaGroupAsync(userdata: ?*anyopaque, group: *std.Io.Group, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (context: *const anyopaque) void) void {
    const engine_context: *EngineContext = @ptrCast(@alignCast(userdata.?));
    AddTask(engine_context.Keep(), group, context, context_alignment, start) catch start(context.ptr);
}

fn AddTask(keep_allocator: std.mem.Allocator, group: *std.Io.Group, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (context: *const anyopaque) void) !void {
    const self = try OfOrMake(keep_allocator, group);
    const task = try self.MakeTask(context, context_alignment, start);
    try self.mTasks.append(self.mArena.allocator(), task);
}
