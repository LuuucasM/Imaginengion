const std = @import("std");
const IM = @import("IM");

/// Counts the errors logged, for --quit-after (Core/QuitAfter.zig)
pub const std_options: std.Options = .{ .logFn = IM.Application.Log };

/// What the engine runs, see Programs/Program.zig
pub const Program = IM.EditorProgram;

pub fn main(init: std.process.Init.Minimal) !u8 {
    var application = IM.Application{};
    std.log.info("Initializing Application", .{});
    try application.Init(init);
    std.log.info("Running Application", .{});
    try application.Run();
    std.log.info("Deinitializing Application", .{});
    application.Deinit();
    std.log.info("Exiting main", .{});
    return application.ExitCode();
}
