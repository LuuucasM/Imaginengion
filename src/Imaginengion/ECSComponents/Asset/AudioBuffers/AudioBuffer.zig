const std = @import("std");
const builtin = @import("builtin");
const AudioBuffer = @This();

const Impl = switch (builtin.os.tag) {
    .windows => @import("MiniAudioBuffer.zig"),
    else => @import("NullAudioBuffer.zig"),
};

mImpl: Impl = .{},

/// Decodes all of a sound file's `contents`, on any thread
pub fn Decode(self: *AudioBuffer, contents: []const u8, rel_path: []const u8) !void {
    try self.mImpl.Decode(contents, rel_path);
}

pub fn Deinit(self: *AudioBuffer) void {
    self.mImpl.Deinit();
}

pub fn GetFrameCount(self: AudioBuffer) u64 {
    return self.mImpl.GetFrameCount();
}

/// Every decoded sample, interleaved AUDIO_CHANNELS per frame
pub fn GetSamples(self: AudioBuffer) []const f32 {
    return self.mImpl.GetSamples();
}
