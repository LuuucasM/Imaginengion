const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");

/// On an asset whose load in the background just ended, well or not, so what was waiting for it can catch up
/// (AManager.LoadEnded): from when it ended until the AManager.FinishLoads after everything has had a pass of the loop to
/// see it
const LoadEndedComponent = @This();

pub const Name: []const u8 = "LoadEndedComponent";

/// It ended between two FinishLoads (something waited for it, AManager.LoadOption.Now), so the next one leaves it on for the
/// pass it starts
mEarly: bool = false,

pub fn Deinit(_: *LoadEndedComponent, _: *EngineContext, _: std.mem.Allocator) void {}
