//! Check and quit: `--quit-after <frames>` on the editor's or a game's command line (a game's after its project file).
//! Once nothing is loading it draws that many frames, then quits the way closing the window does, and the exe's exit code
//! says whether it went well: 1 if any error was logged on the way, shutting down included, or if it didn't get that far.
//! Without the option nothing here does anything but count the errors.
const std = @import("std");

const QuitAfter = @This();

pub const OPTION = "--quit-after";
/// How long it can go without a frame that counts before it gives up: something never finishes loading, or the window
/// can't be drawn to
pub const STUCK_NS = 60 * std.time.ns_per_s;

/// Errors logged by the exe, on any thread. A script DLL has its own copy of the engine's code, so what a script logs
/// itself isn't in it
var gErrors: std.atomic.Value(u32) = .init(0);

/// How many frames to draw, null to run until closed as always
mFrames: ?u32 = null,
mDrawn: u32 = 0,
/// When the last frame that counts was drawn, or the loop started
mLastDrawn: i96 = 0,

/// The exe's std_options.logFn: the usual log, with the errors counted
pub fn Log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (level == .err) _ = gErrors.fetchAdd(1, .monotonic);
    std.log.defaultLog(level, scope, format, args);
}

/// Reads the option from the exe's arguments, if it is there
pub fn Parse(args: []const [:0]const u8) !QuitAfter {
    for (args, 0..) |arg, i| {
        if (!std.mem.eql(u8, arg, OPTION)) continue;
        if (i + 1 == args.len) return error.NoFrameCount;
        return .{ .mFrames = try std.fmt.parseInt(u32, args[i + 1], 10) };
    }
    return .{};
}

/// The loop is about to start
pub fn Start(self: *QuitAfter, now: i96) void {
    self.mLastDrawn = now;
}

/// A pass of the loop is over. Whether to quit: every frame has been drawn, or it is stuck
pub fn EndPass(self: *QuitAfter, drew: bool, num_loading: usize, now: i96) bool {
    const frames = self.mFrames orelse return false;
    if (drew and num_loading == 0) {
        self.mDrawn += 1;
        self.mLastDrawn = now;
    }
    return self.mDrawn >= frames or now - self.mLastDrawn >= STUCK_NS;
}

/// Whether it drew all it was asked to
pub fn IsDone(self: *const QuitAfter) bool {
    return self.mDrawn >= self.mFrames orelse return true;
}

/// The exe's exit code, once everything has shut down. Says how it went
pub fn ExitCode(self: *const QuitAfter) u8 {
    const frames = self.mFrames orelse return 0;
    const errors = gErrors.load(.monotonic);
    std.log.info("Quit after {d} of {d} frames, {d} errors logged", .{ self.mDrawn, frames, errors });
    return if (self.IsDone() and errors == 0) 0 else 1;
}
