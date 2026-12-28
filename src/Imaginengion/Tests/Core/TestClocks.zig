//! Moving a world's clocks (Core/WorldClocks.zig) in a test the way its game does, by whole ticks and the game steps in
//! them, with nothing run in between
const std = @import("std");
const WorldClocks = @import("../../Core/WorldClocks.zig");

/// A quarter second: 15 ticks at a new project's rate
pub const QUARTER: i64 = 250 * std.time.ns_per_ms;

/// One tick and its game steps, by the game's speed and whether it is paused
pub fn Tick(clocks: *WorldClocks) void {
    clocks.BeginTick();
    clocks.AddGameTime();
    while (clocks.NextStep()) {}
}

/// The ticks in `ns` of real time, which has to be a whole number of them
pub fn Advance(clocks: *WorldClocks, ns: i64) void {
    for (0..@intCast(@divExact(ns * clocks.Rates().mTicksPerSecond, std.time.ns_per_s))) |_| Tick(clocks);
}
