const std = @import("std");
const AssetsList = @import("../AComponents.zig").AssetsList;
const AudioBuffer = @import("AudioBuffers/AudioBuffer.zig");
const miniaudio = @import("../../Core/CImports.zig").miniaudio;
const EngineContext = @import("../../Core/EngineContext.zig");
const Tracy = @import("../../Core/Tracy.zig");
const LoadJob = @import("../../ECSManagers/LoadJob.zig");
const AudioAsset = @This();

pub const Name: []const u8 = "AudioAsset";

/// Only the decoded sound. Playback position and state belong to whoever is playing it (a voice in the
/// AudioManager), so one asset can be played by any number of voices at once
mAudioBuffer: AudioBuffer = .{},

pub const StaysInUse = true;

pub fn Prepare(self: *AudioAsset, load: *const LoadJob.Context) !void {
    const zone = Tracy.ZoneInit("AudioAsset::Prepare", @src());
    defer zone.Deinit();
    try self.mAudioBuffer.Decode(try load.ReadFile(), load.RelPath);
}

/// Nothing: once it is decoded it can be played
pub fn Finish(_: *AudioAsset, _: *EngineContext, _: *const LoadJob.Context) !void {}

pub fn Deinit(self: *AudioAsset, _: *EngineContext, _: std.mem.Allocator) void {
    self.mAudioBuffer.Deinit();
}

pub fn GetFrameCount(self: AudioAsset) u64 {
    return self.mAudioBuffer.GetFrameCount();
}

/// Every decoded sample, interleaved AUDIO_CHANNELS per frame. The asset can be reloaded between frames, so callers
/// hold a handle and fetch the asset (and these samples) each time instead of keeping them
pub fn GetSamples(self: AudioAsset) []const f32 {
    return self.mAudioBuffer.GetSamples();
}
