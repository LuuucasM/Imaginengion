//! The engine's one job queue, inside its Io (EngineContext.Io): everything run on another thread goes through it, a
//! frame's own jobs (io.Group.async, JobGroup) and the ones that go on while the loop does, like an asset loading (io.async,
//! JobFuture). Whoever uses the Io needn't know of it. Any number of jobs can be in it, whether or not a thread is free, and
//! they are run in the order they were added.
//! The engine's one set of threads (EngineContext.mJobPool) runs them: each takes the next job, over and over, and sleeps
//! while there is none (TakeJobs). std's own pool is only where the threads come from: past its limit it would refuse a job,
//! run it on the thread adding it, or make another thread.
//! The main thread is of use while it waits for jobs: the ones of them no thread has taken yet it takes out and runs itself.
//! Only those, so it never ends up on something long that nothing is waiting for.
//! Only the main thread adds, waits for and cancels jobs. What the threads share is behind mMutex.
//! Nothing is ranked. Should what is needed soonest ever have to go first, this is where (async loading plan, Later)
const JobQueue = @This();

const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const Tracy = @import("Tracy.zig");

/// More of the pool's threads than this are never used
const MAX_THREADS = 64;

pub const State = enum(u8) {
    /// not in the queue: not added yet, or taken out again (Remove)
    Idle,
    /// waiting for a thread
    Queued,
    /// being run
    Running,
    /// run: what it wrote can be read, and it can go
    Done,
};

/// A job, inside whatever it is a job for, which has to stay where it is until the job is Done or taken out
pub const Job = struct {
    mNode: std.DoublyLinkedList.Node = .{},
    mRun: *const fn (job: *Job) void,
    /// The jobs it is waited for with, null for one on its own
    mBatch: ?*Batch = null,
    mState: std.atomic.Value(State) = .init(.Idle),

    pub fn GetState(self: *const Job) State {
        return self.mState.load(.acquire);
    }
};

/// Jobs waited for together (WaitForBatch)
pub const Batch = struct {
    /// How many of them are queued, or running on another thread than the one waiting. Under mMutex
    mLeft: usize = 0,
};

/// One of the pool's threads
const Taker = struct {
    /// The job it is running. Under mMutex
    mJob: ?*Job = null,
    /// Told to stop once the job it is running ends. Under mMutex
    mStop: bool = false,
    /// What the pool keeps for it, null for a thread not started. The main thread's
    mFuture: ?std.Io.Future(void) = null,
};

mMutex: std.Io.Mutex = .init,
/// Told of every job added, for a thread with nothing to do
mAdded: std.Io.Condition = .init,
/// Told when a job ends, or the last of a batch, for the main thread waiting for it
mEnded: std.Io.Condition = .init,
/// The jobs waiting, the next one to run first. Under mMutex
mJobs: std.DoublyLinkedList = .{},
/// Every thread is to stop once it is done with its job. Under mMutex
mClosing: bool = false,
mTakers: [MAX_THREADS]Taker = @splat(.{}),
/// How many threads have been started. The main thread's
mNumStarted: usize = 0,

/// Stops the threads: once nothing has a job in here any more, and before the thread pool goes, which waits for them
pub fn Deinit(self: *JobQueue, engine_context: *EngineContext) void {
    std.debug.assert(self.mJobs.first == null);
    const io = engine_context.mJobPool.mIo orelse return;
    self.mMutex.lockUncancelable(io);
    self.mClosing = true;
    self.mMutex.unlock(io);
    self.mAdded.broadcast(io);
    for (&self.mTakers) |*taker| {
        if (taker.mFuture) |*future| future.await(io);
        taker.mFuture = null;
    }
    self.mNumStarted = 0;
    self.mClosing = false;
}

/// Whether there are threads to run jobs on
pub fn HasThreads(engine_context: *const EngineContext) bool {
    return engine_context.mJobPool.mIo != null and engine_context.mJobPool.mWorkers != 0;
}

/// Queues `job`, for the first thread that gets to it. With no threads to have (a test that asked for none), it runs here
/// and now
pub fn Add(self: *JobQueue, engine_context: *EngineContext, job: *Job) void {
    std.debug.assert(job.GetState() == .Idle);
    if (!HasThreads(engine_context)) return RunHere(job);

    const io = engine_context.mJobPool.mIo.?;
    self.mMutex.lockUncancelable(io);
    job.mState.store(.Queued, .monotonic);
    if (job.mBatch) |batch| batch.mLeft += 1;
    self.mJobs.append(&job.mNode);
    self.mMutex.unlock(io);
    self.mAdded.signal(io);
    //the first jobs there are start the threads
    if (self.mNumStarted < @min(MAX_THREADS, engine_context.mJobPool.mWorkers)) self.StartThread(io);
}

/// Starts one more thread. If the pool won't have it, the next job added tries again
fn StartThread(self: *JobQueue, io: std.Io) void {
    const taker = for (&self.mTakers) |*taker| {
        if (taker.mFuture == null) break taker;
    } else return;
    taker.* = .{};
    taker.mFuture = io.concurrent(TakeJobs, .{ self, taker, io }) catch return;
    self.mNumStarted += 1;
}

/// What each thread does: runs the next job, and the next, and sleeps while there is none
fn TakeJobs(self: *JobQueue, taker: *Taker, io: std.Io) void {
    self.mMutex.lockUncancelable(io);
    defer self.mMutex.unlock(io);
    while (!taker.mStop and !self.mClosing) {
        const node = self.mJobs.popFirst() orelse {
            self.mAdded.waitUncancelable(io, &self.mMutex);
            continue;
        };
        const job: *Job = @fieldParentPtr("mNode", node);
        job.mState.store(.Running, .monotonic);
        taker.mJob = job;
        self.mMutex.unlock(io);

        job.mRun(job);

        self.mMutex.lockUncancelable(io);
        taker.mJob = null;
        const batch = job.mBatch;
        //the last this thread has to do with it. It can be gone as soon as the lock is let go of, and its batch too
        job.mState.store(.Done, .release);
        if (batch) |of| {
            of.mLeft -= 1;
            if (of.mLeft == 0) self.mEnded.broadcast(io);
        } else {
            self.mEnded.broadcast(io);
        }
    }
}

fn RunHere(job: *Job) void {
    job.mState.store(.Running, .monotonic);
    job.mRun(job);
    job.mState.store(.Done, .release);
}

/// Takes `job` out before any thread has it, which leaves it Idle and its batch no longer waiting for it. False if one
/// already does, or did
pub fn Remove(self: *JobQueue, engine_context: *EngineContext, job: *Job) bool {
    if (job.GetState() != .Queued) return false;
    const io = engine_context.mJobPool.mIo.?;
    self.mMutex.lockUncancelable(io);
    defer self.mMutex.unlock(io);
    if (job.GetState() != .Queued) return false;
    self.mJobs.remove(&job.mNode);
    if (job.mBatch) |batch| batch.mLeft -= 1;
    job.mState.store(.Idle, .monotonic);
    return true;
}

/// Runs `job` on the calling thread if no other has it yet: what a thread about to wait for several jobs does with each of
/// them first, rather than wait for one with the next not started
pub fn RunIfWaiting(self: *JobQueue, engine_context: *EngineContext, job: *Job) void {
    if (self.Remove(engine_context, job)) RunHere(job);
}

/// Returns once `job` is Done, running it here if no thread has it yet
pub fn WaitFor(self: *JobQueue, engine_context: *EngineContext, job: *Job) void {
    self.RunIfWaiting(engine_context, job);
    if (job.GetState() == .Done) return;
    const zone = Tracy.ZoneInit("JobQueue::WaitFor", @src());
    defer zone.Deinit();
    const io = engine_context.mJobPool.mIo.?;
    self.mMutex.lockUncancelable(io);
    defer self.mMutex.unlock(io);
    while (job.GetState() != .Done) self.mEnded.waitUncancelable(io, &self.mMutex);
}

/// Returns once no other thread is running a job of `batch`. The ones still queued have to be run or taken out first
/// (RunIfWaiting, Remove)
pub fn WaitForBatch(self: *JobQueue, engine_context: *EngineContext, batch: *Batch) void {
    const io = engine_context.mJobPool.mIo orelse return;
    const zone = Tracy.ZoneInit("JobQueue::WaitForBatch", @src());
    defer zone.Deinit();
    self.mMutex.lockUncancelable(io);
    defer self.mMutex.unlock(io);
    while (batch.mLeft != 0) self.mEnded.waitUncancelable(io, &self.mMutex);
}

/// Has `job`, not in the queue any more, end soon if a thread is running it: the next thing it asks of the threads' Io fails
/// with error.Canceled. Returns once it is Done
pub fn CancelRunning(self: *JobQueue, engine_context: *EngineContext, job: *Job) void {
    if (job.GetState() != .Running) return;
    const io = engine_context.mJobPool.mIo.?;
    self.mMutex.lockUncancelable(io);
    const its_taker = for (&self.mTakers) |*taker| {
        if (taker.mJob == job) break taker;
    } else null;
    //told under the lock, while it still has this job, so it can't be the next job that is canceled
    if (its_taker) |taker| taker.mStop = true;
    self.mMutex.unlock(io);

    //none: it ended just now
    const taker = its_taker orelse return;
    //std cancels a whole thread's work, so the thread stops with the job, and another is started in its place
    taker.mFuture.?.cancel(io);
    taker.* = .{};
    self.mNumStarted -= 1;
    self.StartThread(io);
}
