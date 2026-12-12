//! One timer started from code (Core/CodeTimers.zig), on an object of the world's code timer list rather than on a game
//! object, and the script function it runs when it ends, if any. Never saved: it only lives while the world's game runs
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const Timer = @import("../../Core/Timer.zig");
const OwnerKind = @import("../../Scripts/ScriptABI.zig").OwnerKind;

const CodeTimerComponent = @This();

pub const Name: []const u8 = "CodeTimerComponent";

/// Which script runs what, when the timer ends: the script child that started it, and the name of its function
/// (CodeTimerFns), by hash, so a new build of the script runs its own function of that name
pub const Call = struct {
    /// the kind of object the script is on, so which of the world's ECSs mScript is in
    mKind: OwnerKind,
    /// the script child (an object of mKind's type)
    mScript: u32,
    /// CodeTimerFns.NameHash of the function
    mFnHash: u64,
};

mTimer: Timer = .{},
/// null for a timer that runs nothing, only read
mCall: ?Call = null,

pub fn Deinit(_: *CodeTimerComponent, _: *EngineContext, _: std.mem.Allocator) void {}
