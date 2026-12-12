//! A timer, like std.time.Timer but on one of a world's clocks (WorldClocks) instead of the real one: it remembers a
//! point on its clock and works out how much time has gone by from there, so nothing has to move it on each pass and
//! nothing is written to it when it ends. It knows nothing of the engine or of scripts: anything can hold one (a script
//! variable, a component, engine code), and whoever holds it hands it its clock's now:
//!     if (cooldown.Done(world.mClocks.Now(cooldown.mClock))) ...
//!
//! It starts when it is made (Restart). It can be paused, or run at another speed, even backwards: each of those
//! remembers a new point, where it is now, and goes on from there.
//!
//! All times are nanoseconds (Seconds turns seconds into them). Elapsed and Left are in the timer's own time: with a
//! speed of 2, a 1 s timer is done after half a second on its clock.
const std = @import("std");
const WorldClocks = @import("WorldClocks.zig");

const Timer = @This();

pub const Clock = WorldClocks.Clock;

/// How long it runs for
mLength: i64 = std.time.ns_per_s,
/// Starts over each time it ends (never Done), or ends once
mRepeat: bool = false,
/// The clock it goes by: Game for gameplay, Unscaled for what keeps going while the game is paused
mClock: Clock = .Game,
/// How fast it goes compared with its clock: 1 as made, 0.5 half as fast, 0 held still, -1 backwards
mSpeed: f32 = 1,
/// Holds still while true, whatever its speed (Pause, Resume)
mPaused: bool = false,

/// Where on its clock it last remembered where it was: when it was made, restarted, paused, resumed or changed speed
mAnchorTime: i64 = 0,
/// How much time had gone by at mAnchorTime
mAnchorElapsed: i64 = 0,

/// A timer `length` long that starts at `now`
pub fn Init(now: i64, length: i64, repeat: bool, clock: Clock) Timer {
    var timer: Timer = .{ .mLength = length, .mRepeat = repeat, .mClock = clock };
    timer.Restart(now);
    return timer;
}

/// `seconds` in nanoseconds, for lengths: `.mLength = Timer.Seconds(1.5)`
pub fn Seconds(seconds: f64) i64 {
    return @intFromFloat(@round(seconds * std.time.ns_per_s));
}

/// How much of the timer's own time has gone by at `now`. Goes past mLength once it ends, and keeps counting up on a
/// repeating timer (or down, run backwards)
pub fn Elapsed(self: *const Timer, now: i64) i64 {
    if (self.mPaused) return self.mAnchorElapsed;
    const since = now - self.mAnchorTime;
    if (self.mSpeed == 1) return self.mAnchorElapsed + since;
    return self.mAnchorElapsed + @as(i64, @intFromFloat(@round(@as(f64, @floatFromInt(since)) * self.mSpeed)));
}

/// Whether a timer that ends once has ended: reached its length, or 0 when run backwards. A repeating one never has
pub fn Done(self: *const Timer, now: i64) bool {
    if (self.mRepeat) return false;
    const elapsed = self.Elapsed(now);
    return if (self.mSpeed < 0) elapsed <= 0 else elapsed >= self.mLength;
}

/// How much of the timer's own time is left until it next ends: 0 once one that ends once has
pub fn Left(self: *const Timer, now: i64) i64 {
    if (self.mLength <= 0) return 0;
    const elapsed = self.Elapsed(now);
    const backwards = self.mSpeed < 0;
    if (!self.mRepeat) {
        return std.math.clamp(if (backwards) elapsed else self.mLength - elapsed, 0, self.mLength);
    }
    const into = @mod(elapsed, self.mLength);
    if (backwards) return if (into == 0) self.mLength else into;
    return self.mLength - into;
}

/// Whether it ended between `prev` and `now`: what was a pass ago and what is now on its clock. One that ends once
/// ended if it reached its length (0 backwards) in between. A repeating one ended if it went past a multiple of its
/// length, once however many it went past, so a long pass doesn't run what it starts several times. Time before its
/// last anchor doesn't count: a timer made, restarted or changed this pass looks back no further than that
pub fn EndedBetween(self: *const Timer, prev: i64, now: i64) bool {
    if (self.mLength <= 0) return false;
    const before = self.Elapsed(@max(prev, self.mAnchorTime));
    const after = self.Elapsed(now);
    if (self.mRepeat) return @divFloor(before, self.mLength) != @divFloor(after, self.mLength);
    if (self.mSpeed < 0) return before > 0 and after <= 0;
    return before < self.mLength and after >= self.mLength;
}

/// Starts it over from `now`: from 0, or from its length when run backwards. Unpauses it
pub fn Restart(self: *Timer, now: i64) void {
    self.mPaused = false;
    self.mAnchorTime = now;
    self.mAnchorElapsed = if (self.mSpeed < 0) self.mLength else 0;
}

/// Holds it still at where it is at `now`
pub fn Pause(self: *Timer, now: i64) void {
    if (self.mPaused) return;
    self.Anchor(now);
    self.mPaused = true;
}

/// Goes on from where it was paused, from `now`
pub fn Resume(self: *Timer, now: i64) void {
    if (!self.mPaused) return;
    self.mAnchorTime = now;
    self.mPaused = false;
}

/// Goes on at `speed` from where it is at `now`
pub fn SetSpeed(self: *Timer, now: i64, speed: f32) void {
    self.Anchor(now);
    self.mSpeed = speed;
}

/// Goes on from `elapsed` of its own time at `now`, at the speed it has: a jump to a point in it, or the same point
/// carried over to another clock (mClock changed, `now` on the new one). Left paused if it was
pub fn SetElapsed(self: *Timer, now: i64, elapsed: i64) void {
    self.mAnchorTime = now;
    self.mAnchorElapsed = elapsed;
}

/// Remembers where it is at `now`, so it can go on from there differently
fn Anchor(self: *Timer, now: i64) void {
    self.mAnchorElapsed = self.Elapsed(now);
    self.mAnchorTime = now;
}
