//! Check and quit (Core/QuitAfter.zig): the option read from the command line, and when it says to quit. Run with
//! `zig build test`.
const std = @import("std");
const QuitAfter = @import("../../Core/QuitAfter.zig");

test "without the option it never quits, and the exit code is 0" {
    var quit_after = try QuitAfter.Parse(&.{ "ImaginGame.exe", "Pong/Pong.imprj" });
    quit_after.Start(0);
    try std.testing.expect(!quit_after.EndPass(true, 0, 10 * QuitAfter.STUCK_NS));
    try std.testing.expectEqual(@as(u8, 0), quit_after.ExitCode());
}

test "the frame count is what follows the option, wherever it is" {
    const quit_after = try QuitAfter.Parse(&.{ "ImaginGame.exe", "Pong/Pong.imprj", "--quit-after", "120" });
    try std.testing.expectEqual(@as(?u32, 120), quit_after.mFrames);
    try std.testing.expectError(error.NoFrameCount, QuitAfter.Parse(&.{ "ImaginEditor.exe", "--quit-after" }));
    try std.testing.expectError(error.InvalidCharacter, QuitAfter.Parse(&.{ "ImaginEditor.exe", "--quit-after", "soon" }));
}

test "only frames drawn with nothing loading count" {
    var quit_after = QuitAfter{ .mFrames = 2 };
    quit_after.Start(0);
    try std.testing.expect(!quit_after.EndPass(true, 3, 1));
    try std.testing.expect(!quit_after.EndPass(false, 0, 2));
    try std.testing.expect(!quit_after.EndPass(true, 0, 3));
    try std.testing.expect(!quit_after.IsDone());
    try std.testing.expect(quit_after.EndPass(true, 0, 4));
    try std.testing.expect(quit_after.IsDone());
}

test "a load that never ends gives up, and that is a failure" {
    var quit_after = QuitAfter{ .mFrames = 2 };
    quit_after.Start(100);
    try std.testing.expect(!quit_after.EndPass(true, 0, 200));
    try std.testing.expect(!quit_after.EndPass(true, 1, 199 + QuitAfter.STUCK_NS));
    try std.testing.expect(quit_after.EndPass(true, 1, 200 + QuitAfter.STUCK_NS));
    try std.testing.expect(!quit_after.IsDone());
    try std.testing.expectEqual(@as(u8, 1), quit_after.ExitCode());
}
