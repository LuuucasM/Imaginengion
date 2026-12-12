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
const std = @import("std");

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
