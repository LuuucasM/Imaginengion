//! Decides, once at the start of a pass of the loop, which of the loop's timed work runs this pass: how far each world's
//! clocks move (WorldClocks), how many ticks and physics steps each world takes, whether a frame is due, whether the
//! audio needs mixing, whether the stats are refreshed.
//! The loop still runs everything itself, in its own order. Each part asks where it runs: CanRun for work that runs or
//! not, HowMany for work that runs some number of times.
//!
//! What a task is decided from stays with its owner (the physics' leftover time in PhysicsManager, the frame limit and
//! window image in the Renderer, minimized in the Window, the audio buffer in AudioManager): BeginLoop asks each one, and holds only this pass's answers.
//! Everything is decided from the time the pass started, and the length of the last one (EngineContext.mDT), which
//! are what every part of the pass sees anyway.
const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const Tracy = @import("Tracy.zig");
const AudioManager = @import("../AudioManager/AudioManager.zig");

const Scheduler = @This();
const WorldType = EngineContext.WorldType;

/// The timed work of the loop
pub const Task = enum {
    /// a running world's game ticks, each world its own (HowMany). Counted, but nothing runs by them yet
    /// (.claude/notes/timeline-plan.md, build step 1). How many game steps a tick has is asked as it starts
    /// (WorldClocks.BeginTick)
    Tick,
    /// the physics' fixed steps, each world its own (HowMany)
    Physics,
    /// a frame drawn, when the frame limit says one is due, the window isn't minimized and a window image is free
    /// (CanRun). The image is taken at the start of the pass (Renderer.AcquireFrame), so a pass told yes has to render
    Render,
    /// the audio topped back up, when the output buffer is below its target (CanRun)
    AudioMix,
    /// the Profiler window's numbers and the game's memory budget check (CanRun)
    StatsRefresh,
};

/// How often the stats are refreshed: often enough to read as live, rarely enough that their text isn't laid out and
/// drawn again every pass, which would cost more than most of what it shows
pub const STATS_REFRESH_SECONDS: f32 = 0.25;

/// When this pass started, in nanoseconds
mLoopStart: i96 = 0,
/// This pass's answers for the tasks that run or not
mCanRun: std.EnumArray(Task, bool) = .initFill(false),
/// This pass's ticks, by world. 0 for a world not run this pass
mTicks: std.EnumArray(WorldType, u32) = .initFill(0),
/// This pass's physics steps, by world. 0 for a world not stepped this pass
mPhysicsSteps: std.EnumArray(WorldType, u32) = .initFill(0),
/// Since the stats were last refreshed. Starts due, so they show on the first pass
mSinceStats: f32 = STATS_REFRESH_SECONDS,

/// Decides this pass, at its start (`now`, in nanoseconds). `running_worlds` are the worlds whose game the program runs
/// this pass: their clocks move on by the last pass's length, and they have the ticks and physics steps that makes due.
/// The rest stand still, take no steps, and build up no time to catch up on
pub fn BeginLoop(self: *Scheduler, engine_context: *EngineContext, now: i96, running_worlds: []const WorldType) void {
    const zone = Tracy.ZoneInit("Scheduler::BeginLoop", @src());
    defer zone.Deinit();

    const dt = engine_context.mDT;
    self.mLoopStart = now;

    const dt_ns: i64 = @intFromFloat(@as(f64, dt) * std.time.ns_per_s);
    self.mTicks = .initFill(0);
    self.mPhysicsSteps = .initFill(0);
    for (std.enums.values(WorldType)) |world_type| {
        const world = engine_context.World(world_type);
        if (std.mem.indexOfScalar(WorldType, running_worlds, world_type) == null) {
            world.mClocks.Hold();
            continue;
        }
        world.mClocks.Start(engine_context.mTickRates.mRates);
        world.mClocks.Advance(dt_ns);
        self.mTicks.set(world_type, world.mClocks.TakeDueTicks(dt_ns));
        //physics goes by the game's time, so pausing or slowing the game does the same to it
        self.mPhysicsSteps.set(world_type, world.mPhysicsManager.TakeDueSteps(world.mClocks.StepSeconds(.Game), world.mClocks.Rates().StepSeconds()));
    }

    //takes the frame's window image now, if one is free: there is no other way to know a frame can be drawn
    self.mCanRun.set(.Render, engine_context.mRenderer.AcquireFrame(engine_context, now));
    self.mCanRun.set(.AudioMix, engine_context.mAudioManager.NeedsMix());

    self.mSinceStats += dt;
    const stats_due = self.mSinceStats >= STATS_REFRESH_SECONDS;
    if (stats_due) self.mSinceStats = 0;
    self.mCanRun.set(.StatsRefresh, stats_due);
}

/// Whether `task` runs this pass
pub fn CanRun(self: *const Scheduler, comptime task: Task) bool {
    if (comptime task == .Tick or task == .Physics) @compileError(@tagName(task) ++ " runs a number of times per world: ask HowMany");
    return self.mCanRun.get(task);
}

/// How many times `task` runs on `world` this pass
pub fn HowMany(self: *const Scheduler, comptime task: Task, world: WorldType) u32 {
    return switch (task) {
        .Tick => self.mTicks.get(world),
        .Physics => self.mPhysicsSteps.get(world),
        else => @compileError(@tagName(task) ++ " runs or not: ask CanRun"),
    };
}

/// When this pass started, in nanoseconds: the time its decisions were made at
pub fn LoopStart(self: *const Scheduler) i96 {
    return self.mLoopStart;
}
