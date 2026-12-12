//! A world's timers started from code (IM.CodeTimer), the way a sound is played as a one-shot: each is an object of a
//! small ECS of its own, which the world keeps, rather than a component on one of the game's objects, so there can be any
//! number of them and nothing has to be set up in the editor. Code keeps a handle to one (ECSObjects/CodeTimer.zig) to
//! cancel it or read it; a handle to one that has gone does nothing, since ids carry a generation.
//!
//! Its ECS is registered with the systems and transactions layers like the world's own four, so one started inside a
//! hook that fails was never started, and one cancelled during a run goes when the run ends. They go with the world's
//! game: cleared with the whole world, and a copy of the world starts with none, as its clocks start over
const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const WorldManager = @import("WorldManager.zig");
const Timer = @import("Timer.zig");
const ECSManager = @import("../ECS/ECSManager.zig").ECSManager;
const CTComponents = @import("../ECSComponents/CTComponents.zig");
const CodeTimerComponent = CTComponents.CodeTimerComponent;
const CodeTimer = @import("../ECSObjects/CodeTimer.zig");

const CodeTimers = @This();

pub const ECSManagerT = ECSManager(CodeTimer.Type, &CTComponents.ComponentsList, "CodeTimerECS");

mECSManager: ECSManagerT = .empty,

pub fn Init(self: *CodeTimers, keep_allocator: std.mem.Allocator) !void {
    try self.mECSManager.Init(keep_allocator);
}

pub fn Deinit(self: *CodeTimers, engine_context: *EngineContext) void {
    self.mECSManager.Deinit(engine_context);
}

/// Deletes every one, for a world cleared out
pub fn clearAndFree(self: *CodeTimers, engine_context: *EngineContext) void {
    self.mECSManager.clearAndFree(engine_context);
}

/// A new code timer in `world` with `settings`' length, repeat, clock and speed, starting now on that clock, running
/// `call` each time it ends (null: nothing, it is only read). Left paused if `settings` is. Scripts start one through
/// their owner (owner.After, owner.Every), which fills in `call`
pub fn Start(world: *WorldManager, engine_context: *EngineContext, settings: Timer, call: ?CodeTimerComponent.Call) !CodeTimer {
    const self = &world.mCodeTimers;
    var timer = settings;
    timer.Restart(world.mClocks.Now(timer.mClock));
    timer.mPaused = settings.mPaused;

    const id = try self.mECSManager.CreateEntity();
    errdefer self.mECSManager.DestroyEntity(engine_context, id) catch {};
    _ = try self.mECSManager.AddComponent(engine_context, id, CodeTimerComponent{ .mTimer = timer, .mCall = call });
    return .{ .mID = id, .mWorld = world };
}

/// How many there are
pub fn Count(self: *const CodeTimers) usize {
    return self.mECSManager.NumWithComponent(CodeTimerComponent);
}
