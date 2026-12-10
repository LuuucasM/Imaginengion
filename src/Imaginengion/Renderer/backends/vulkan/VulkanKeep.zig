//! GPU Keep: GPU memory that lasts until freed by hand, for images and long-lived buffers. One of these per kind of GPU
//! memory and per Kind (buffers and images never share a chunk, so Vulkan's bufferImageGranularity never matters), made
//! by VulkanMemory the first time it is needed, numbered by where it sits in VulkanMemory.mKeeps: the number a KeepBlk
//! carries, so freeing or resizing a block needs no allocator handed in.
//!
//! Memory comes from the driver in chunks of CHUNK_SIZE (each a VkDeviceMemory, the slabs of Karadzic's "Blocks with
//! ownership"), and TLSF hands out ranges of them. A request over half a chunk gets memory of its own instead, still a
//! KeepBlk, given back as soon as it is freed. An emptied chunk goes back to the driver, except one spare, so remaking a
//! render target over and over while a window is dragged doesn't give a chunk back and take it again each time.
//!
//! Each block is counted on its owner in GPUCounts, at the size it takes in its chunk; the chunks are counted apart
//! (GPUCounts.Chunks), and the video limit is checked as one is taken.
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const TLSF = @import("TLSF.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanKeep = @This();

pub const CHUNK_SIZE: u64 = 64 * 1024 * 1024;

pub const Kind = enum { Buffers, Images };

/// A range of GPU Keep memory: which allocator gave it (its place in VulkanMemory.mKeeps), its id there (a slot and a
/// generation, so an old copy is caught), and where it is, for binding an image or buffer to it. Free and Resize are
/// called on the block itself. Copying one is fine; freeing two copies is the mistake the id catches
pub const KeepBlk = struct {
    Allocator: u8 = NO_ALLOCATOR,
    Id: TLSF.Id = TLSF.NONE,
    Memory: c.VkDeviceMemory = null,
    Offset: u64 = 0,
    Size: u64 = 0,

    pub const empty: KeepBlk = .{};
    pub const NO_ALLOCATOR: u8 = std.math.maxInt(u8);

    pub fn IsEmpty(self: KeepBlk) bool {
        return self.Allocator == NO_ALLOCATOR;
    }

    /// Hands the block back, and empties it. Safe whatever the GPU is doing: the range waits until the GPU is done with
    /// every frame sent so far (VulkanMemory.Later). An old copy, or one freed already, is logged and nothing is freed
    pub fn Free(self: *KeepBlk) void {
        if (self.IsEmpty()) return;
        const memory = VulkanMemory.Current();
        memory.mKeeps.items[self.Allocator].FreeBlock(memory, self.*);
        self.* = .empty;
    }

    /// Makes the block `size` bytes where it is. Growing takes from the free range after it, and is false when that
    /// isn't free or big enough: then nothing changed, and the caller makes a new block, copies on the GPU what it
    /// needs, and frees this one. Shrinking always works; the end cut off waits for the GPU like a freed block. The
    /// memory grows in place, but a VkBuffer over it can't: the caller makes a new one over the same memory. An old
    /// copy is logged and false. Only fails for want of CPU memory
    pub fn Resize(self: *KeepBlk, size: u64) !bool {
        if (self.IsEmpty()) return false;
        const memory = VulkanMemory.Current();
        return memory.mKeeps.items[self.Allocator].ResizeBlock(memory, self, size);
    }
};

/// The memory behind each TLSF chunk, at its chunk number
const ChunkMemory = struct {
    Memory: c.VkDeviceMemory = null,
    /// memory of a request's own (over half a chunk), given back as soon as it's emptied
    Own: bool = false,
};

mTLSF: TLSF,
mChunks: std.ArrayList(ChunkMemory) = .empty,
/// The Vulkan memory type its chunks are of
mType: u32,
mKind: Kind,
/// Its place in VulkanMemory.mKeeps, which its blocks carry
mId: u8,

pub fn Init(cpu: std.mem.Allocator, memory_type: u32, kind: Kind, id: u8) VulkanKeep {
    return .{ .mTLSF = TLSF.Init(cpu), .mType = memory_type, .mKind = kind, .mId = id };
}

/// Gives every chunk back, after the GPU is done and every waiting range was released. A block never freed is logged
pub fn Deinit(self: *VulkanKeep, memory: *VulkanMemory) void {
    const leaked = self.mTLSF.UsedCount();
    if (leaked > 0) std.log.err("Vulkan: {d} GPU Keep block(s) of memory type {d} ({s}) were never freed", .{ leaked, self.mType, @tagName(self.mKind) });
    for (self.mChunks.items, 0..) |chunk, i| {
        if (chunk.Memory != null) self.GiveChunk(memory, @intCast(i), false);
    }
    self.mChunks.deinit(self.mTLSF.mAllocator);
    self.mTLSF.Deinit();
}

/// `size` bytes at a multiple of `alignment` (what vkGet*MemoryRequirements asked for), counted on `owner` in the group
/// named `name`
pub fn Alloc(self: *VulkanKeep, memory: *VulkanMemory, size: u64, alignment: u64, owner: GPUCounts.Owner, name: []const u8) !KeepBlk {
    const placement = if (size > CHUNK_SIZE / 2) blk: {
        const chunk = try self.TakeChunk(memory, std.mem.alignForward(u64, size, TLSF.GRAIN), true, name);
        break :blk self.mTLSF.AllocWhole(chunk) catch |err| {
            self.GiveChunk(memory, chunk, true);
            return err;
        };
    } else try self.mTLSF.Alloc(size, alignment) orelse blk: {
        _ = try self.TakeChunk(memory, CHUNK_SIZE, false, name);
        break :blk (try self.mTLSF.Alloc(size, alignment)).?;
    };

    const counts = memory.mCounts;
    const group = counts.GroupOf(memory.mCPU, owner, name, switch (self.mKind) {
        .Buffers => .Buffer,
        .Images => .Texture,
    }) catch |err| {
        _ = self.mTLSF.Free(placement.Id) catch unreachable;
        self.Release(memory, placement.Id);
        return err;
    };
    self.mTLSF.SetTag(placement.Id, group);
    counts.Took(group, placement.Size);
    counts.mChunks.?.HandedOut += placement.Size;
    return .{
        .Allocator = self.mId,
        .Id = placement.Id,
        .Memory = self.mChunks.items[placement.Chunk].Memory,
        .Offset = placement.Offset,
        .Size = placement.Size,
    };
}

/// A range the GPU is done with, back in its bins. Its chunk, emptied, goes back to the driver if it was a request's own
/// or another empty one is kept already
pub fn Release(self: *VulkanKeep, memory: *VulkanMemory, id: TLSF.Id) void {
    const chunk = self.mTLSF.Lookup(id).?.Chunk;
    self.mTLSF.Release(id);
    if (self.mTLSF.ChunkOf(chunk).Used > 0) return;
    if (!self.mChunks.items[chunk].Own and !self.OtherEmptyChunk(chunk)) return;
    self.GiveChunk(memory, chunk, true);
}

fn FreeBlock(self: *VulkanKeep, memory: *VulkanMemory, blk: KeepBlk) void {
    const node = self.mTLSF.Free(blk.Id) catch {
        std.log.err("Vulkan: a GPU Keep block was freed that isn't handed out: an old copy, or freed already (memory type {d}, offset {d})", .{ self.mType, blk.Offset });
        return;
    };
    memory.mCounts.Gave(node.Tag, node.Size);
    memory.mCounts.mChunks.?.HandedOut -= node.Size;
    memory.Later(.{ .Range = .{ .Keep = self.mId, .Id = blk.Id } });
}

fn ResizeBlock(self: *VulkanKeep, memory: *VulkanMemory, blk: *KeepBlk, size: u64) !bool {
    const node = self.mTLSF.Lookup(blk.Id) orelse return Stale(blk.*);
    if (node.State != .Used) return Stale(blk.*);
    const counts = memory.mCounts;
    if (size > node.Size) {
        const added = (self.mTLSF.Grow(blk.Id, size) catch unreachable) orelse return false;
        counts.Grew(node.Tag, added);
        counts.mChunks.?.HandedOut += added;
    } else if (try self.mTLSF.Shrink(blk.Id, size)) |tail| {
        const cut = node.Size - self.mTLSF.Lookup(blk.Id).?.Size;
        counts.Shrank(node.Tag, cut);
        counts.mChunks.?.HandedOut -= cut;
        memory.Later(.{ .Range = .{ .Keep = self.mId, .Id = tail } });
    }
    blk.Size = self.mTLSF.Lookup(blk.Id).?.Size;
    return true;
}

fn Stale(blk: KeepBlk) bool {
    std.log.err("Vulkan: a GPU Keep block was resized that isn't handed out: an old copy, or freed already (offset {d})", .{blk.Offset});
    return false;
}

/// A new chunk of `size` bytes from the driver, added to the TLSF. Returns its chunk number
fn TakeChunk(self: *VulkanKeep, memory: *VulkanMemory, size: u64, own: bool, name: []const u8) !u32 {
    //room for its entry first, so nothing can fail once the TLSF has it
    try self.mChunks.ensureTotalCapacity(self.mTLSF.mAllocator, self.mTLSF.ChunkCount() + 1);
    const device_memory = try memory.TakeFromDriver(self.mType, size, name);
    errdefer memory.GiveToDriver(device_memory);
    const chunk = try self.mTLSF.AddChunk(size);
    while (self.mChunks.items.len <= chunk) self.mChunks.appendAssumeCapacity(.{});
    self.mChunks.items[chunk] = .{ .Memory = device_memory, .Own = own };
    memory.mCounts.mChunks.?.Held += self.mTLSF.ChunkOf(chunk).Size;
    std.log.info("Vulkan: took {d} MB of GPU memory from the driver for {s}, {s} (memory type {d}, {s})", .{
        std.math.divCeil(u64, size, 1024 * 1024) catch unreachable,
        name,
        if (own) "its own" else "a chunk to share",
        self.mType,
        @tagName(self.mKind),
    });
    return chunk;
}

/// Gives `chunk`'s memory back to the driver. `remove`: take it out of the TLSF too, which needs it empty (not when the
/// TLSF is going anyway, in Deinit)
fn GiveChunk(self: *VulkanKeep, memory: *VulkanMemory, chunk: u32, remove: bool) void {
    memory.mCounts.mChunks.?.Held -= self.mTLSF.ChunkOf(chunk).Size;
    if (remove) self.mTLSF.RemoveChunk(chunk);
    memory.GiveToDriver(self.mChunks.items[chunk].Memory);
    self.mChunks.items[chunk] = .{};
}

/// Whether a chunk other than `chunk`, not a request's own, holds nothing: the spare already kept
fn OtherEmptyChunk(self: *const VulkanKeep, chunk: u32) bool {
    for (self.mChunks.items, 0..) |other, i| {
        if (i == chunk or other.Memory == null or other.Own) continue;
        if (self.mTLSF.ChunkOf(@intCast(i)).Used == 0) return true;
    }
    return false;
}
