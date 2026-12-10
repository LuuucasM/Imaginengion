//! The target platforms' memory budgets as ProjectSettings/Platforms.json keeps them, and the platform a game is held to:
//! CPU memory, video memory, and the part of the video memory that is GPU scratch (the per-frame data and the upload
//! room, taken whole when the game starts; the rest of the video budget is for everything kept).
//! Only std: the editor reads the file through it (Core/TargetPlatforms.zig), and so does a project's build
//! (build_script.zig), which builds the chosen platform's budgets into the game as its hard limits (Core/MemoryLimits.zig).
const std = @import("std");

const PlatformBudgets = @This();

/// Where in a project the platforms are kept
pub const FILE = "ProjectSettings/Platforms.json";

/// What a new project has, and a project with no Platforms.json
pub const DEFAULT_NAME = "PC";
pub const DEFAULT_CPU_MB: u32 = 8192;
pub const DEFAULT_VIDEO_MB: u32 = 4096;
/// Two frames' parts of 8 MB and the 16 MB upload room (Renderer/backends/vulkan/VulkanScratch.zig)
pub const DEFAULT_SCRATCH_MB: u32 = 32;
/// The least GPU scratch can be: the upload room and a part of 1 MB a frame
pub const MIN_SCRATCH_MB: u32 = 18;

pub const Platform = struct {
    Name: []const u8 = "",
    CPUMemoryMB: u32 = DEFAULT_CPU_MB,
    VideoMemoryMB: u32 = DEFAULT_VIDEO_MB,
    ScratchMB: u32 = DEFAULT_SCRATCH_MB,
};

/// A GPU scratch budget as it can be: at least MIN_SCRATCH_MB, and no more than the video budget it is part of
pub fn ClampScratchMB(scratch_mb: u32, video_mb: u32) u32 {
    return @max(MIN_SCRATCH_MB, @min(scratch_mb, video_mb));
}

pub const File = struct {
    Platforms: []const Platform = &.{},
    /// the target's name
    Target: []const u8 = "",
};

/// The platform called `wanted`, or the file's target without one: from the file's `contents`, or a new project's one
/// platform when there is no file. Errors for a `wanted` the file has no platform called
pub fn Pick(allocator: std.mem.Allocator, contents: ?[]const u8, wanted: ?[]const u8) !Platform {
    const default = Platform{ .Name = DEFAULT_NAME };
    const file = if (contents) |text| try std.json.parseFromSliceLeaky(File, allocator, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) else File{};
    const platforms = if (file.Platforms.len > 0) file.Platforms else &[_]Platform{default};
    const name = wanted orelse file.Target;
    for (platforms) |platform| {
        if (std.mem.eql(u8, platform.Name, name)) return platform;
    }
    if (wanted != null) return error.UnknownPlatform;
    //the file names no target it has: its first
    return platforms[0];
}
