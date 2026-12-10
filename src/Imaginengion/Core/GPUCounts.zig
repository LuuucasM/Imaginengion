//! What the engine holds on the GPU, counted per owner the way the Keep and Scratch allocators count CPU memory
//! (Allocators.Counts): each owner (a world, or the engine for what every world shares) and each Group, the resources of
//! one owner made for one thing ("Game layer shapes", a world's render targets). Nothing is made here: a backend makes
//! its textures, buffers and memory and tells this what they took (Took, Gave), so it works the same for any backend.
//! SDL_GPU's go through sdlgpu/SDLResources.zig; the Vulkan backend's GPU Keep counts each block it hands out
//! (vulkan/VulkanKeep.zig), and its frame ring (vulkan/VulkanScratch.zig).
//!
//! The sizes are what the backend knows: SDL doesn't say, so SDLResources works them out from what was asked for (a bit
//! under what the driver really uses); Vulkan does, so its are exact. What the driver itself says the application
//! holds, those and everything else (the swapchain, pipelines, its own), is mDriver's (PlatformUtils.VideoMemory), and
//! DriverLine puts the two side by side.
//!
//! The texture atlas is one texture array, the engine's, carved into slots (SGTextureManager). Each slot is counted here
//! too, on its owner: not on the owner's Counts, since the array the slots are in is already counted, but on
//! mAtlasBytes, so a world's slots can be added up (AtlasBytesOf). Which texture is in which slot is the Asset Handles
//! panel's to show.
//!
//! Main thread only, like the renderer. Engine code only: a script DLL never reaches GPU memory.
const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const Profiler = @import("Profiler.zig");
const MemoryLimits = @import("MemoryLimits.zig");
const VideoMemory = @import("../PlatformUtils/PlatformUtils.zig").VideoMemory;
const Bytes = @import("Allocators.zig").Bytes;

const GPUCounts = @This();

/// Who a GPU resource is for: a world, numbered as EngineContext.WorldTag numbers them, or ENGINE
pub const Owner = Profiler.World;
pub const ENGINE: Owner = Profiler.NO_WORLD;
pub const OWNER_COUNT = EngineContext.WORLD_NAMES.len + 1;

/// What one owner holds on the GPU now
pub const Counts = struct {
    Bytes: u64 = 0,
    /// the most it held at once
    Peak: u64 = 0,
    Textures: u32 = 0,
    Buffers: u32 = 0,
    /// transfer buffers, which carry uploads and are usually let go of straight after, and the frame ring
    TransferBuffers: u32 = 0,
    Samplers: u32 = 0,
};

pub const Kind = enum {
    Texture,
    Buffer,
    TransferBuffer,
    Sampler,

    pub fn Title(self: Kind) []const u8 {
        return switch (self) {
            .Texture => "texture",
            .Buffer => "buffer",
            .TransferBuffer => "upload buffer",
            .Sampler => "sampler",
        };
    }
};

/// The resources of one owner made for one thing, of one kind: every render target of the Game world, the texture atlas.
/// Made the first time one is, and kept when they are all let go of, so its peak stays
pub const Group = struct {
    Owner: Owner,
    /// what they are for, copied in when the group is made
    Name: []const u8,
    Kind: Kind,
    Bytes: u64 = 0,
    /// the most they held at once
    Peak: u64 = 0,
    /// how many there are now
    Count: u32 = 0,
};

/// The big chunks of memory a backend takes from the driver and hands pieces of out itself (the Vulkan backend's GPU
/// Keep): what the driver sees held, against what is handed out of it. The gap is free space in the chunks and the spare
/// chunk kept for the next one
pub const Chunks = struct {
    Held: u64 = 0,
    HandedOut: u64 = 0,
};

/// Whose an atlas slot is and how big, so giving it back needs neither
const AtlasRecord = struct {
    mOwner: Owner,
    mBytes: u64,
};

/// Each owner's counts, at its Owner number
mCounts: [OWNER_COUNT]Counts = @splat(.{}),
/// Every group met so far, in the order met. Never shrinks
mGroups: std.ArrayList(Group) = .empty,
/// Every atlas slot counted here and not yet given back, by its handle (AtlasTook)
mAtlasRecords: std.AutoHashMapUnmanaged(u32, AtlasRecord) = .empty,
/// Each owner's atlas slots' bytes, at its Owner number
mAtlasBytes: [OWNER_COUNT]u64 = @splat(0),
/// Null for a backend that takes no chunks (SDL_GPU)
mChunks: ?Chunks = null,
/// The driver's own count of the application's video memory
mDriver: VideoMemory = .{},

/// Lets go of the records. A group still holding something then was never let go of, and is logged
pub fn Deinit(self: *GPUCounts, keep_allocator: std.mem.Allocator) void {
    for (self.mGroups.items) |group| {
        if (group.Count > 0) std.log.err("{d} GPU {s}(s) for \"{s}\" were never released", .{ group.Count, group.Kind.Title(), group.Name });
    }
    if (self.mAtlasRecords.count() > 0) std.log.err("{d} texture atlas slot(s) were never given back", .{self.mAtlasRecords.count()});
    self.mAtlasRecords.deinit(keep_allocator);
    for (self.mGroups.items) |group| keep_allocator.free(group.Name);
    self.mGroups.deinit(keep_allocator);
    self.mDriver.Deinit();
    self.* = .{};
}

pub fn CountsOf(self: *const GPUCounts, owner: Owner) Counts {
    return self.mCounts[owner];
}

/// What `owner`'s slots of the texture atlas take
pub fn AtlasBytesOf(self: *const GPUCounts, owner: Owner) u64 {
    return self.mAtlasBytes[owner];
}

/// A slot of the texture atlas just given out (SGTextureManager.Register): `bytes` of the atlas, for `owner`. Only fails
/// for want of memory for the record
pub fn AtlasTook(self: *GPUCounts, engine_context: *EngineContext, handle: u32, bytes: u64, owner: Owner) !void {
    std.debug.assert(owner < OWNER_COUNT);
    try self.mAtlasRecords.put(engine_context.Keep(), handle, .{ .mOwner = owner, .mBytes = bytes });
    self.mAtlasBytes[owner] += bytes;
}

/// A slot of the texture atlas given back. One not counted here is let go of all the same, uncounted
pub fn AtlasGave(self: *GPUCounts, handle: u32) void {
    const record = (self.mAtlasRecords.fetchRemove(handle) orelse return).value;
    self.mAtlasBytes[record.mOwner] -= record.mBytes;
}

/// What every owner holds, added up
pub fn TotalBytes(self: *const GPUCounts) u64 {
    var total: u64 = 0;
    for (self.mCounts) |counts| total += counts.Bytes;
    return total;
}

/// A line saying what the driver counts the application's video memory as, beside what the engine made. What the engine
/// made can sit in either the GPU's memory or shared memory, so it is set against both together
pub fn DriverLine(self: *GPUCounts, allocator: std.mem.Allocator) ![]const u8 {
    const usage = self.mDriver.Read() orelse return "Video memory, as the driver counts it: can't be read here";
    const ours = self.TotalBytes();
    const all = usage.Used + usage.Shared;
    return std.fmt.allocPrint(allocator, "Video memory, as the driver counts it: {f} on the GPU (of a {f} budget) + {f} shared = {f}. Of it the engine's textures and buffers {f}, the rest {f} (swapchain, pipelines, the driver's own)", .{
        Bytes{ .mBytes = @intCast(usage.Used) },
        Bytes{ .mBytes = @intCast(usage.Budget) },
        Bytes{ .mBytes = @intCast(usage.Shared) },
        Bytes{ .mBytes = @intCast(all) },
        Bytes{ .mBytes = @intCast(ours) },
        Bytes{ .mBytes = @as(i64, @intCast(all)) - @as(i64, @intCast(ours)) },
    });
}

/// The group of `owner`'s resources of `kind` named `name`, made if it is the first, with its own copy of the name. Only
/// fails for want of memory for that copy
pub fn GroupOf(self: *GPUCounts, keep_allocator: std.mem.Allocator, owner: Owner, name: []const u8, kind: Kind) !u32 {
    std.debug.assert(owner < OWNER_COUNT);
    for (self.mGroups.items, 0..) |group, group_ind| {
        if (group.Owner == owner and group.Kind == kind and std.mem.eql(u8, group.Name, name)) return @intCast(group_ind);
    }
    const owned_name = try keep_allocator.dupe(u8, name);
    errdefer keep_allocator.free(owned_name);
    try self.mGroups.append(keep_allocator, .{ .Owner = owner, .Name = owned_name, .Kind = kind });
    return @intCast(self.mGroups.items.len - 1);
}

/// One more resource of `group_ind` (GroupOf), `bytes` big, counted on the group and its owner
pub fn Took(self: *GPUCounts, group_ind: u32, bytes: u64) void {
    const group = &self.mGroups.items[group_ind];
    group.Count += 1;
    const counts = &self.mCounts[group.Owner];
    switch (group.Kind) {
        .Texture => counts.Textures += 1,
        .Buffer => counts.Buffers += 1,
        .TransferBuffer => counts.TransferBuffers += 1,
        .Sampler => counts.Samplers += 1,
    }
    self.Grew(group_ind, bytes);
}

/// A resource of `group_ind`, `bytes` big, let go of: off the group and its owner
pub fn Gave(self: *GPUCounts, group_ind: u32, bytes: u64) void {
    const group = &self.mGroups.items[group_ind];
    group.Count -= 1;
    const counts = &self.mCounts[group.Owner];
    switch (group.Kind) {
        .Texture => counts.Textures -= 1,
        .Buffer => counts.Buffers -= 1,
        .TransferBuffer => counts.TransferBuffers -= 1,
        .Sampler => counts.Samplers -= 1,
    }
    self.Shrank(group_ind, bytes);
}

/// A resource of `group_ind` grown by `bytes` where it is (a Vulkan block resized in place)
pub fn Grew(self: *GPUCounts, group_ind: u32, bytes: u64) void {
    const group = &self.mGroups.items[group_ind];
    group.Bytes += bytes;
    group.Peak = @max(group.Peak, group.Bytes);
    const counts = &self.mCounts[group.Owner];
    counts.Bytes += bytes;
    counts.Peak = @max(counts.Peak, counts.Bytes);
}

/// A resource of `group_ind` shrunk by `bytes` where it is
pub fn Shrank(self: *GPUCounts, group_ind: u32, bytes: u64) void {
    const group = &self.mGroups.items[group_ind];
    group.Bytes -= bytes;
    self.mCounts[group.Owner].Bytes -= bytes;
}

/// A game's hard limit: `bytes` more for `name` against the video memory budget, with what the driver counts the game
/// holding now, or what the engine made where it can't be asked. Nothing without a limit (the editor). Called just
/// before memory is taken from the driver
pub fn CheckVideo(self: *GPUCounts, bytes: u64, name: []const u8) void {
    if (MemoryLimits.VIDEO_LIMIT == 0) return;
    const in_use = if (self.mDriver.Read()) |driver| driver.Used + driver.Shared else self.TotalBytes();
    MemoryLimits.CheckVideo(in_use, bytes, name);
}
