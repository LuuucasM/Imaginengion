//! A world's clocks: how much time its game has lived through, in nanoseconds from 0, kept apart from the real clock.
//! They only move on a pass the world's game runs (the scheduler moves them, Scheduler.BeginLoop), so a world being
//! edited stands still and a played one starts at 0 (Reset, when Play copies a world into it).
//!
//! Gameplay reads the Game clock: timers, and through its step the physics, the animations and scripts' OnUpdate
//! (owner.GameStep()). Pausing the game holds it still and slow motion moves it slower (SetPaused, SetScale), and
//! everything reading it follows. The Unscaled clock moves the whole step whenever the world runs, whatever the pause or
//! speed, for what has to keep going while the game is paused: a pause menu's own timers, and input. Neither setting is
//! saved: a world whose game starts over (Reset) starts unpaused at speed 1.
//!
//! Each clock keeps where it was last pass too, so "did this happen this pass" is a compare between the two, with
//! nothing written to what is being checked.
//!
//! A world also counts its game's ticks, at the rate its project says (TickRates), and how many game steps each has: one
//! at normal speed, one every second tick at half speed, two a tick at double, none while paused, every step the same
//! length of game time. Nothing runs by them yet (.claude/notes/timeline-plan.md, build step 1): the loop still runs the
//! game once a pass, by the clocks above.
const std = @import("std");
const TickRates = @import("TickRates.zig");

const WorldClocks = @This();

pub const Clock = enum {
    /// What gameplay runs on
    Game,
    /// Moves whenever the world runs, whatever the game's pause or speed
    Unscaled,
};

/// The most one pass moves the clocks: a pass longer than this (a hitch, a breakpoint) counts as this long, so a world
/// coming back doesn't run every timer and physics step it missed at once
pub const MAX_STEP_NS: i64 = 250 * std.time.ns_per_ms;

/// The most ticks one pass runs. Time past it is dropped: a hitch, or a machine that can't keep up, slows the game down
/// rather than having the next pass run a burst that makes it slow too
pub const MAX_TICKS_PER_PASS: u32 = 5;

/// mStepLeftover of a whole game step. Whole numbers, so the steps come on the same ticks every run
const WHOLE_STEP: u64 = 1 << 16;

const Times = struct {
    /// nanoseconds since the clock started, at this pass
    mNow: i64 = 0,
    /// mNow at the pass before
    mLast: i64 = 0,
};

mClocks: std.EnumArray(Clock, Times) = .initFill(.{}),
/// The game is paused: the Game clock holds still while the world runs
mPaused: bool = false,
/// How fast the Game clock goes compared with the Unscaled one: 1 as made, 0.5 slow motion, 2 twice as fast
mScale: f32 = 1,
/// The rates this world's game goes by, from the pass it started (Start) until it starts over. Null before
mRates: ?TickRates.Rates = null,
/// How many ticks the game has run: the number of the one running now, the first being 1
mTick: u64 = 0,
/// Real time that hasn't made up a tick yet, in nanoseconds times the ticks a second, so a whole tick is exactly a
/// second's nanoseconds whatever the rate
mTickLeftover: i64 = 0,
/// Game time that hasn't made up a step yet, out of WHOLE_STEP
mStepLeftover: u64 = 0,

/// The world's game goes by `rates` from here, unless it has started already: they never change during a game
pub fn Start(self: *WorldClocks, rates: TickRates.Rates) void {
    if (self.mRates == null) self.mRates = rates;
}

/// The rates its game goes by, a new project's while it hasn't started
pub fn Rates(self: *const WorldClocks) TickRates.Rates {
    return self.mRates orelse .{};
}

/// How many ticks are due once `dt_ns` more of real time has passed, at most MAX_TICKS_PER_PASS, taken off the leftover
/// time. Whatever the game's speed, and while it is paused. Asked by the scheduler at the start of a pass
pub fn TakeDueTicks(self: *WorldClocks, dt_ns: i64) u32 {
    const passed = self.mTickLeftover +| (@max(dt_ns, 0) *| self.Rates().mTicksPerSecond);
    self.mTickLeftover = @mod(passed, std.time.ns_per_s);
    return @intCast(@min(@divFloor(passed, std.time.ns_per_s), MAX_TICKS_PER_PASS));
}

/// The start of a tick: counts it, and hands back how many game steps it has, by the game's speed now. Asked tick by
/// tick rather than once a pass, since what a tick does can pause the game or change its speed
pub fn BeginTick(self: *WorldClocks) u32 {
    self.mTick += 1;
    if (self.mPaused) return 0;
    const passed = self.mStepLeftover +| std.math.lossyCast(u64, @round(@as(f64, self.mScale) * WHOLE_STEP));
    self.mStepLeftover = passed % WHOLE_STEP;
    return std.math.lossyCast(u32, passed / WHOLE_STEP);
}

/// A pass the world's game runs, `dt_ns` after the last one
pub fn Advance(self: *WorldClocks, dt_ns: i64) void {
    const step = std.math.clamp(dt_ns, 0, MAX_STEP_NS);
    for (std.enums.values(Clock)) |clock| {
        const times = self.mClocks.getPtr(clock);
        times.mLast = times.mNow;
        times.mNow += switch (clock) {
            .Game => self.GameStepOf(step),
            .Unscaled => step,
        };
    }
}

/// How far the Game clock moves in a pass `step` long
fn GameStepOf(self: *const WorldClocks, step: i64) i64 {
    if (self.mPaused) return 0;
    if (self.mScale == 1) return step;
    return @intFromFloat(@round(@as(f64, @floatFromInt(step)) * self.mScale));
}

/// Pauses the game (true) or goes on with it (false), from the next pass
pub fn SetPaused(self: *WorldClocks, paused: bool) void {
    self.mPaused = paused;
}

pub fn IsPaused(self: *const WorldClocks) bool {
    return self.mPaused;
}

/// How fast the game goes from the next pass: 1 as made, 0.5 slow motion. Never backwards: below 0 counts as 0
pub fn SetScale(self: *WorldClocks, scale: f32) void {
    self.mScale = @max(scale, 0);
}

pub fn Scale(self: *const WorldClocks) f32 {
    return self.mScale;
}

/// A pass the world's game doesn't run: the clocks stand still, and nothing reads as having happened this pass
pub fn Hold(self: *WorldClocks) void {
    for (std.enums.values(Clock)) |clock| {
        const times = self.mClocks.getPtr(clock);
        times.mLast = times.mNow;
    }
}

/// Back to 0, for a world whose game starts over
pub fn Reset(self: *WorldClocks) void {
    self.* = .{};
}

/// Nanoseconds since `clock` started, at this pass
pub fn Now(self: *const WorldClocks, clock: Clock) i64 {
    return self.mClocks.get(clock).mNow;
}

/// Now at the pass before
pub fn LastNow(self: *const WorldClocks, clock: Clock) i64 {
    return self.mClocks.get(clock).mLast;
}

/// How far `clock` moved this pass, in nanoseconds
pub fn Step(self: *const WorldClocks, clock: Clock) i64 {
    const times = self.mClocks.get(clock);
    return times.mNow - times.mLast;
}

/// How far `clock` moved this pass, in seconds: the dt for what steps on it
pub fn StepSeconds(self: *const WorldClocks, clock: Clock) f32 {
    return @floatCast(@as(f64, @floatFromInt(self.Step(clock))) / std.time.ns_per_s);
}
