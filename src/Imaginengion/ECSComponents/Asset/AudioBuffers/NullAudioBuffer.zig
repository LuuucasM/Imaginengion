const std = @import("std");
const NullAudioBuffer = @This();

pub fn Decode(_: *NullAudioBuffer, _: []const u8, _: []const u8) !void {
    Unsupported();
}

pub fn Deinit(_: *NullAudioBuffer) void {
    Unsupported();
}

fn Unsupported() noreturn {
    @compileError("Unsupported audio buffer!\n");
}
