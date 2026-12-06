//! A timer on an object (Core/Timer.zig), on any of the four kinds. It is only data: anything can read it, like a
//! cooldown a script checks or a clock the HUD shows, and it runs no code itself. It starts when it comes into a world,
//! on that world's clock (Manager.OnComponentAdded): a timer saved in a scene starts when the scene is loaded, and one in
//! a world being played starts at 0 with it.
//!     const timer = owner.GetComponent(IM.EntityComponents.TimerComponent) orelse return .Continue;
//!     if (timer.mTimer.Done(world.mClocks.Now(timer.mTimer.mClock))) ...
//! Only its settings are saved: its length, whether it repeats and its clock.
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const Timer = @import("../../Core/Timer.zig");

const TimerComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "TimerComponent";

mTimer: Timer = .{},

pub fn Deinit(_: *TimerComponent, _: *EngineContext, _: std.mem.Allocator) void {}

/// Starts it from `now` on its clock, from where Restart starts it. Left paused if it was
pub fn Start(self: *TimerComponent, now: i64) void {
    const paused = self.mTimer.mPaused;
    self.mTimer.Restart(now);
    self.mTimer.mPaused = paused;
}

pub fn UIRender(self: *TimerComponent, ui: *Inspector.Builder) !void {
    try ui.Duration(&self.mTimer.mLength, "Length", .{ .Speed = 0.05, .Min = 0 });
    try ui.Bool(&self.mTimer.mRepeat, "Repeat", .{});
    try ui.Enum(Timer.Clock, &self.mTimer.mClock, "Clock", .{});
}

/// What is saved: the settings, the length in seconds
const Saved = struct {
    Length: f64 = 1,
    Repeat: bool = false,
    Clock: Timer.Clock = .Game,
};

pub fn jsonStringify(self: *const TimerComponent, jw: anytype) !void {
    try jw.write(Saved{
        .Length = @as(f64, @floatFromInt(self.mTimer.mLength)) / std.time.ns_per_s,
        .Repeat = self.mTimer.mRepeat,
        .Clock = self.mTimer.mClock,
    });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(source.*))!TimerComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, source, options);
    return .{ .mTimer = .{ .mLength = Timer.Seconds(saved.Length), .mRepeat = saved.Repeat, .mClock = saved.Clock } };
}
