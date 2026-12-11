//! A game's hard memory limits: its target platform's budgets, built into it by its project's build (build_script.zig,
//! from ProjectSettings/Platforms.json, see GameBuild/PlatformBudgets.zig). Going over one stops the game with a panic
//! saying which budget, on which platform, how much was in use and what asked for more. The editor, its tests and script
//! DLLs have no limits (they are 0), only the editor's warning (TargetPlatforms.Check).
//!   - CPU: what is held now, every Keep allocation of every node of the memory tree, the C libraries' too (gHeldBytes,
//!     kept as they are taken and freed), and what the last pass of the loop took of Scratch (gLastPassScratch, measured
//!     once a pass at its end). Checked as Keep memory is taken, and at the end of each pass
//!   - GPU scratch: the size of the GPU's per-frame memory (the Vulkan backend's scratch buffer: the frames' parts and
//!     the upload room), taken at that size when the game starts and never grown. A frame needing more stops the game
//!   - Video: what the driver counts the game holding (Backend.DriverVideo: the engine's textures and buffers, the
//!     swapchain, pipelines, the driver's own), or what the engine made where the driver can't be asked (GPUCounts.InUse).
//!     Checked before memory is taken from the driver (VulkanMemory.TakeFromDriver: each Vulkan memory chunk, and a
//!     backend with a texture atlas growing it a layer would too)
const std = @import("std");
const options = @import("game_build_options");

const MemoryLimits = @This();

const BYTES_PER_MB: u64 = 1024 * 1024;

/// The platform whose budgets these are, "" without limits
pub const PLATFORM: []const u8 = options.budget_platform;
/// The budgets, in bytes, 0 for none
pub const CPU_LIMIT: u64 = @as(u64, options.budget_cpu_mb) * BYTES_PER_MB;
pub const VIDEO_LIMIT: u64 = @as(u64, options.budget_video_mb) * BYTES_PER_MB;
/// The GPU scratch buffer's size in bytes, part of the video budget, 0 for none: then it starts small and grows
pub const SCRATCH_LIMIT: u64 = @as(u64, options.budget_scratch_mb) * BYTES_PER_MB;

/// Every Keep byte held now, every node's added up (Allocators.Counts)
pub var gHeldBytes: std.atomic.Value(i64) = .init(0);
/// What the last pass of the loop took of Scratch, all of it (EngineContext.EndScratchPass)
pub var gLastPassScratch: i64 = 0;

/// Keep memory was just taken: `held` is now held in all, `asked` of it just now
pub fn CheckCPU(held: i64, asked: u64) void {
    if (CPU_LIMIT == 0) return;
    const in_use: u64 = @intCast(@max(0, held + gLastPassScratch));
    if (!Over(in_use, CPU_LIMIT)) return;
    std.debug.panic("CPU memory over {s}'s {d} MB budget: {d} MB in use ({d} MB held, {d} MB Scratch the last pass), {d} bytes asked for", .{
        PLATFORM,
        CPU_LIMIT / BYTES_PER_MB,
        in_use / BYTES_PER_MB,
        @as(u64, @intCast(@max(0, held))) / BYTES_PER_MB,
        @as(u64, @intCast(@max(0, gLastPassScratch))) / BYTES_PER_MB,
        asked,
    });
}

/// A GPU resource of `bytes`, for `what`, is about to be made, `in_use` being what is on the GPU now
pub fn CheckVideo(in_use: u64, bytes: u64, what: []const u8) void {
    if (VIDEO_LIMIT == 0) return;
    if (!Over(in_use + bytes, VIDEO_LIMIT)) return;
    std.debug.panic("Video memory over {s}'s {d} MB budget: {d} MB in use, {d} MB more asked for by {s}", .{
        PLATFORM,
        VIDEO_LIMIT / BYTES_PER_MB,
        in_use / BYTES_PER_MB,
        bytes / BYTES_PER_MB,
        what,
    });
}

/// A frame needs more of the GPU scratch buffer than its parts hold: `asked` more bytes, `used` already taken this frame
pub fn ScratchOver(used: u64, asked: u64, part_size: u64) noreturn {
    std.debug.panic("GPU scratch memory over {s}'s {d} MB budget: a frame needed {d} KB more after taking {d} KB of its {d} KB", .{
        PLATFORM,
        SCRATCH_LIMIT / BYTES_PER_MB,
        asked / 1024,
        used / 1024,
        part_size / 1024,
    });
}

/// Whether `in_use` is over `limit`
pub fn Over(in_use: u64, limit: u64) bool {
    return in_use > limit;
}
