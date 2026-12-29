//! A world's clocks: how much time its game has lived through, in nanoseconds from 0, kept apart from the real clock. They
//! go by the ticks and game steps its game runs (Programs/GameTick.zig), never by how long a pass of the loop took, so two
//! runs of the same game read the same times. A world being edited runs none, so it stands still, and a played one starts
//! at 0 (Reset, when Play copies a world into it).
//!
//!   - A tick is a fixed length of real time, at the rate the project says (TickRates), whatever the game does. The
//!     Unscaled clock moves on by one at the start of each (BeginTick), for what has to keep going while the game is
//!     paused: a pause menu's own timers, and input
//!   - A game step is always the same length of game time, a tick's. The Game clock moves on by one at the start of each
//!     (NextStep), which gameplay goes by: timers, physics, animations and scripts' OnGameTick (owner.GameStep()). A tick
//!     has one at normal speed. Slow motion and pausing (SetScale, SetPaused) only make them come less often or not at
//!     all, so the game plays out exactly the same, later. Neither setting is saved: a world whose game starts over
//!     (Reset) starts unpaused at speed 1
//!
//! Each clock keeps where it was before it last moved too, so "did this happen now" is a compare between the two, with
//! nothing written to what is being checked. While one moves the other stands still: at the start of a tick only what goes
//! by the Unscaled clock happens, and in a game step only what goes by the Game clock.
const std = @import("std");
const TickRates = @import("TickRates.zig");

const WorldClocks = @This();

pub const Clock = enum {
    /// What gameplay runs on
    Game,
    /// Moves every tick, whatever the game's pause or speed
    Unscaled,
};

/// The most ticks one pass of the loop runs. Time past it is dropped: a hitch, or a machine that can't keep up, slows the
/// game down rather than having the next pass run a burst that makes it slow too
pub const MAX_TICKS_PER_PASS: u32 = 5;

/// mStepLeftover of a whole game step. Whole numbers, so the steps come on the same ticks every run
const WHOLE_STEP: u64 = 1 << 16;

const Times = struct {
    /// nanoseconds since the clock started
    mNow: i64 = 0,
    /// mNow before the tick or game step going on now
    mLast: i64 = 0,
    /// what StepSeconds says
    mStepSeconds: f32 = 0,
};

mClocks: std.EnumArray(Clock, Times) = .initFill(.{}),
/// The game is paused: there are no game steps
mPaused: bool = false,
/// How often game steps come: 1 as made, 0.5 slow motion, 2 twice as fast
mScale: f32 = 1,
/// The rates this world's game goes by, from the pass it started (Start) until it starts over. Null before
mRates: ?TickRates.Rates = null,
/// How many ticks the game has run: the number of the one running now, the first being 1
mTick: u64 = 0,
/// How many game steps it has run, the same way
mGameStep: u64 = 0,
/// Real time that hasn't made up a tick yet, in nanoseconds times the ticks a second, so a whole tick is exactly a
/// second's nanoseconds whatever the rate
mTickLeftover: i64 = 0,
/// Game time that hasn't made up a step yet, out of WHOLE_STEP
mStepLeftover: u64 = 0,
/// The tick the newest game step was in, and how many ticks after it the next one comes at the speed it had then: only for
/// drawing (DrawFraction)
mSteppedTick: u64 = 0,
mTicksToNext: u64 = 1,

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

/// The start of a tick: the Unscaled clock moves on, the Game clock stands still
pub fn BeginTick(self: *WorldClocks) void {
    self.mTick += 1;
    const step = self.Rates().StepSeconds();
    self.Move(.Unscaled, self.mTick);
    self.mClocks.getPtr(.Unscaled).mStepSeconds = step;
    self.Hold(.Game);
    //what a script run by the tick itself (an action port held down) moves gameplay by
    self.mClocks.getPtr(.Game).mStepSeconds = if (self.mPaused) 0 else step * self.mScale;
}

/// This tick's game time, by the game's speed now, for NextStep to run in steps. After the tick's input, so a press that
/// pauses the game has already done so
pub fn AddGameTime(self: *WorldClocks) void {
    if (self.mPaused) return;
    self.mStepLeftover +|= self.StepShare();
}

/// Whether the tick has a game step to run, and starts it: the Game clock moves on, the Unscaled clock stands still. Asked
/// again after each, since a step can pause the game
pub fn NextStep(self: *WorldClocks) bool {
    if (self.mPaused or self.mStepLeftover < WHOLE_STEP) return false;
    self.mStepLeftover -= WHOLE_STEP;
    self.mGameStep += 1;
    self.Move(.Game, self.mGameStep);
    self.mSteppedTick = self.mTick;
    self.mTicksToNext = @max(std.math.divCeil(u64, WHOLE_STEP -| self.mStepLeftover, @max(self.StepShare(), 1)) catch unreachable, 1);
    self.mClocks.getPtr(.Game).mStepSeconds = self.Rates().StepSeconds();
    self.Hold(.Unscaled);
    return true;
}

/// How far a frame drawn now is from where things were before the last tick with game steps to where those left them, 0 to
/// 1 (DrawBlend): the time since that tick, out of the time to the next one with steps. Goes by the real time since the
/// last tick too, so it is only for drawing, never for the game. Paused it goes on, so what was moving gets to where it is
pub fn DrawFraction(self: *const WorldClocks) f32 {
    return self.DrawFractionAt(self.DrawTime());
}

/// DrawFraction for a frame drawn at `time` (DrawTime)
pub fn DrawFractionAt(self: *const WorldClocks, time: f64) f32 {
    if (self.mGameStep == 0) return 1;
    const since_steps = time - @as(f64, @floatFromInt(self.mSteppedTick));
    return @floatCast(std.math.clamp(since_steps / @as(f64, @floatFromInt(self.mTicksToNext)), 0, 1));
}

/// When a frame drawn now is, in ticks since the game started: the newest tick's number, and how much of the next has passed.
/// Goes by real time, so it is only for drawing
pub fn DrawTime(self: *const WorldClocks) f64 {
    return @as(f64, @floatFromInt(self.mTick)) + @as(f64, @floatFromInt(self.mTickLeftover)) / std.time.ns_per_s;
}

/// When what the newest game steps moved is drawn where they left it, or later the end of tick `at_least` (DrawTime)
pub fn DrawnThereBy(self: *const WorldClocks, at_least: u64) f64 {
    const next_steps = if (self.mGameStep == 0) 0 else self.mSteppedTick + self.mTicksToNext;
    return @floatFromInt(@max(next_steps, at_least + 1));
}

/// How much of mStepLeftover a tick adds, by the game's speed
fn StepShare(self: *const WorldClocks) u64 {
    return std.math.lossyCast(u64, @round(@as(f64, self.mScale) * WHOLE_STEP));
}

/// Moves a clock on to its `count`th tick or step, worked out from the count so nothing adds up over a long game
fn Move(self: *WorldClocks, clock: Clock, count: u64) void {
    const times = self.mClocks.getPtr(clock);
    times.mLast = times.mNow;
    times.mNow = @intCast(@as(u128, count) * std.time.ns_per_s / self.Rates().mTicksPerSecond);
}

/// A clock stands still: nothing reads as having happened on it now
fn Hold(self: *WorldClocks, clock: Clock) void {
    const times = self.mClocks.getPtr(clock);
    times.mLast = times.mNow;
}

/// Pauses the game (true) or goes on with it (false), from the next game step
pub fn SetPaused(self: *WorldClocks, paused: bool) void {
    self.mPaused = paused;
}

pub fn IsPaused(self: *const WorldClocks) bool {
    return self.mPaused;
}

/// How fast the game goes from the next tick: 1 as made, 0.5 slow motion. Never backwards: below 0 counts as 0
pub fn SetScale(self: *WorldClocks, scale: f32) void {
    self.mScale = @max(scale, 0);
}

pub fn Scale(self: *const WorldClocks) f32 {
    return self.mScale;
}

/// Back to 0, for a world whose game starts over
pub fn Reset(self: *WorldClocks) void {
    self.* = .{};
}

/// Nanoseconds since `clock` started
pub fn Now(self: *const WorldClocks, clock: Clock) i64 {
    return self.mClocks.get(clock).mNow;
}

/// Now before the tick or game step going on now. The same as Now for a clock that is standing still
pub fn LastNow(self: *const WorldClocks, clock: Clock) i64 {
    return self.mClocks.get(clock).mLast;
}

/// What to move something by now, in seconds. Unscaled: a tick's length. Game: a game step's length, always the same, or
/// in what a tick runs outside its game steps (a held port's link) the game time the tick covers, 0 while paused
pub fn StepSeconds(self: *const WorldClocks, clock: Clock) f32 {
    return self.mClocks.get(clock).mStepSeconds;
}
