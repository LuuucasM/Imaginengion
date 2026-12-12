//! A handle to one of a world's timers started from code (Core/CodeTimers.zig), to cancel it or read it. Kept in a script
//! variable (`mFuse: IM.CodeTimer = .{}`) like an object variable, but never saved, and emptied when its world is copied
//! (a played world starts with no code timers) or its object is. Everything on it does nothing, or reads as nothing
//! left, once its timer has gone: cancelled, ended, or never started (the default)
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Timer = @import("../Core/Timer.zig");
const CodeTimerComponent = @import("../ECSComponents/CTComponents.zig").CodeTimerComponent;

const CodeTimer = @This();

pub const Type = u32;
pub const NullObject: Type = std.math.maxInt(Type);

/// How a timer started from code (owner.After, owner.Every) runs
pub const Options = struct {
    /// Game for gameplay, Unscaled for what keeps going while the game is paused (a pause menu's)
    Clock: Timer.Clock = .Game,
};

mID: Type = NullObject,
mWorld: *WorldManager = undefined,

/// Whether its timer is still there: started, and not cancelled or ended
pub fn IsActive(self: CodeTimer) bool {
    if (self.mID == NullObject) return false;
    return self.mWorld.mCodeTimers.mECSManager.IsActiveEntity(self.mID);
}

/// Deletes its timer, so it never ends. Gone at once outside a run, at the run's end inside one
pub fn Cancel(self: CodeTimer, engine_context: *EngineContext) !void {
    if (!self.IsActive()) return;
    try self.mWorld.mCodeTimers.mECSManager.DestroyEntity(engine_context, self.mID);
}

/// How much of its own time is left until it next ends, in nanoseconds (Timer.Left); 0 once it has gone
pub fn Left(self: CodeTimer) i64 {
    const timer = self.Get() orelse return 0;
    return timer.Left(self.Now(timer));
}

/// Left in seconds
pub fn LeftSeconds(self: CodeTimer) f32 {
    return @floatCast(@as(f64, @floatFromInt(self.Left())) / std.time.ns_per_s);
}

/// Whether it is paused
pub fn IsPaused(self: CodeTimer) bool {
    const timer = self.Get() orelse return false;
    return timer.mPaused;
}

/// Holds it still where it is
pub fn Pause(self: CodeTimer) void {
    const timer = self.GetMut() orelse return;
    timer.Pause(self.Now(timer));
}

/// Goes on from where it was paused
pub fn Resume(self: CodeTimer) void {
    const timer = self.GetMut() orelse return;
    timer.Resume(self.Now(timer));
}

/// Goes on at `speed` from where it is: 0.5 half as fast, -1 backwards
pub fn SetSpeed(self: CodeTimer, speed: f32) void {
    const timer = self.GetMut() orelse return;
    timer.SetSpeed(self.Now(timer), speed);
}

/// Empties the handle, leaving its timer running
pub fn Invalidate(self: *CodeTimer) void {
    self.mID = NullObject;
}

/// Its timer, null once it has gone
pub fn Get(self: CodeTimer) ?*const Timer {
    if (!self.IsActive()) return null;
    const component = self.mWorld.mCodeTimers.mECSManager.GetComponent(CodeTimerComponent, self.mID) orelse return null;
    return &component.mTimer;
}

fn GetMut(self: CodeTimer) ?*Timer {
    if (!self.IsActive()) return null;
    const component = self.mWorld.mCodeTimers.mECSManager.GetComponentMut(CodeTimerComponent, self.mID) orelse return null;
    return &component.mTimer;
}

/// Now on the clock `timer` goes by
fn Now(self: CodeTimer, timer: *const Timer) i64 {
    return self.mWorld.mClocks.Now(timer.mClock);
}
