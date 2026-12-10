//! GPU Scratch: GPU memory written by the CPU and read by the GPU where it is, for things the GPU needs only for a
//! moment, so they need no Keep block and no freeing. One buffer in memory both can reach (DEVICE_LOCAL + HOST_VISIBLE,
//! at the GPU's own speed; plain HOST_VISIBLE, read over the bus, on a card that doesn't offer that), mapped for good and
//! coherent, so the CPU's writes reach the GPU with no flush. Two kinds of piece in it:
//!
//! The frames' parts, FRAMES_IN_FLIGHT of them, one frame's data each, read by the shaders where it is, so a frame's
//! data needs no copy pass. A ring a whole frame at a time, like the audio thread's SPSC ring: the CPU fills one frame's
//! part while the GPU may still read the part of the frame before, and a part is used again only once the GPU is done
//! with its frame (VulkanBackend.BeginFrame knows). A frame's blocks are taken one after another through its part
//! (Parts). Nothing is freed: a part is written over the next time round, so nothing carries between frames.
//!
//! The upload room (UploadRing), after the parts: a texture's pixels on their way into its image (VulkanTextures). A
//! ring of its own, not tied to the frames: a load writes into it whenever it comes, between frames too, the copy goes
//! in the next submit, and the room it took comes back once the GPU is done with that submit. It never grows: an upload
//! that doesn't fit gets a buffer of its own (VulkanTextures), so one big load holds nothing for good.
//!
//! Its size: a game held to its platform's budgets takes it at that size when it starts (MemoryLimits.SCRATCH_LIMIT)
//! and never grows it, so a frame needing more than its part stops the game. Otherwise (the editor) its parts start at
//! START_PART_SIZE, and a frame that runs out makes a ring twice the size there and then and carries on in it. Blocks it
//! took already stay good, and the old buffer goes once the GPU is done with it (VulkanMemory.Later), with any upload in
//! its room not yet copied. It never shrinks: the worst frame sets its size
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const MemoryLimits = @import("../../../Core/MemoryLimits.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanScratch = @This();

/// Each part's size to start with, without a set size
pub const START_PART_SIZE: u64 = 8 * 1024 * 1024;
/// The upload room's size, part of a set size (MemoryLimits.SCRATCH_LIMIT) too
pub const ROOM_SIZE: u64 = 16 * 1024 * 1024;
/// The least a set size leaves each part
pub const MIN_PART_SIZE: u64 = 1024 * 1024;

/// A piece of one frame's GPU Scratch: bytes for the CPU to write (Bytes), at a place in a buffer the shaders read
/// (Buffer, Offset). Good until the end of the frame it was taken in: no Free, its part is written over the next time
/// round
pub const ScratchBlk = struct {
    Allocator: u8 = VulkanMemory.SCRATCH_ID,
    Buffer: c.VkBuffer = null,
    Offset: u64 = 0,
    Size: u64 = 0,
    Mapped: ?[*]u8 = null,

    pub const empty: ScratchBlk = .{};

    pub fn Bytes(self: ScratchBlk) []u8 {
        return self.Mapped.?[0..self.Size];
    }
};

/// Where a frame's blocks go in the ring: one part per frame, taken one after another from the start of the part
pub const Parts = struct {
    PartSize: u64,
    Count: u32,
    /// the part the frame being filled uses
    Part: u32 = 0,
    /// how much of it is taken
    Used: u64 = 0,

    /// A frame starts using `part`, from its beginning
    pub fn Start(self: *Parts, part: u32) void {
        std.debug.assert(part < self.Count);
        self.Part = part;
        self.Used = 0;
    }

    /// The offset in the ring of `size` more bytes at a multiple of `alignment`, or null when the part has no room
    pub fn Take(self: *Parts, size: u64, alignment: u64) ?u64 {
        const offset = std.mem.alignForward(u64, self.Used, alignment);
        if (offset + size > self.PartSize) return null;
        self.Used = offset + size;
        return @as(u64, self.Part) * self.PartSize + offset;
    }
};

/// How much GPU Scratch renders took in a frame, by the owner of what they drew into (GPUCounts.Owner), and the most one
/// frame has taken: an owner's (a game world's, set against the Scratch MB a game of it would have) or all of a frame's
pub const ScratchUse = struct {
    /// The most owners it keeps apart: past that, only the whole frame's is counted
    pub const MAX_OWNERS = 16;

    const Entry = struct {
        Owner: GPUCounts.Owner,
        Frame: u64 = 0,
        Peak: u64 = 0,
    };

    Entries: [MAX_OWNERS]Entry = undefined,
    Count: usize = 0,
    /// the whole frame's so far, and the most a whole frame has taken
    Frame: u64 = 0,
    Peak: u64 = 0,

    /// A render into `owner`'s target took `bytes`
    pub fn Add(self: *ScratchUse, owner: GPUCounts.Owner, bytes: u64) void {
        self.Frame += bytes;
        for (self.Entries[0..self.Count]) |*entry| {
            if (entry.Owner == owner) {
                entry.Frame += bytes;
                return;
            }
        }
        if (self.Count == MAX_OWNERS) return;
        self.Entries[self.Count] = .{ .Owner = owner, .Frame = bytes };
        self.Count += 1;
    }

    /// The frame is done: what it took counts towards the peaks, and the next starts at nothing
    pub fn EndFrame(self: *ScratchUse) void {
        for (self.Entries[0..self.Count]) |*entry| {
            entry.Peak = @max(entry.Peak, entry.Frame);
            entry.Frame = 0;
        }
        self.Peak = @max(self.Peak, self.Frame);
        self.Frame = 0;
    }

    /// The most a finished frame's renders into `owner`'s targets took, or a whole frame for null
    pub fn PeakOf(self: *const ScratchUse, owner: ?GPUCounts.Owner) u64 {
        const wanted = owner orelse return self.Peak;
        for (self.Entries[0..self.Count]) |entry| {
            if (entry.Owner == wanted) return entry.Peak;
        }
        return 0;
    }
};

/// The part size a ring of parts `part_size` big grows to for a block `needed` bytes big: double, until it fits
pub fn GrownPartSize(part_size: u64, needed: u64) u64 {
    var size = part_size * 2;
    while (size < needed) size *= 2;
    return size;
}

/// Each of `part_count` parts' size in a buffer set to `total` bytes: what the upload room leaves, shared out, a
/// multiple of `alignment`, at least MIN_PART_SIZE
pub fn SetPartSize(total: u64, part_count: u32, alignment: u64) u64 {
    const share = (total -| ROOM_SIZE) / part_count;
    return @max(MIN_PART_SIZE, std.mem.alignBackward(u64, share, alignment));
}

/// The upload room's ring: where each upload's bytes go in the room, and when that place comes back. Places are counted
/// on from the room's start for good, never wrapping (the place in the room is the count mod Size), so a full room and
/// an empty one aren't the same. A block never runs off the room's end: one that would starts at the room's start
/// again, the end left unused until the GPU passes it
pub const UploadRing = struct {
    Size: u64,
    /// where the next block goes
    Head: u64 = 0,
    /// where the oldest block still waiting for the GPU starts
    Tail: u64 = 0,
    /// where each block ends, with the submit that copies out of it, oldest first
    Waiting: VulkanMemory.WaitingList(u64) = .{},

    pub fn Deinit(self: *UploadRing, allocator: std.mem.Allocator) void {
        self.Waiting.Deinit(allocator);
    }

    /// The offset in the room of `size` more bytes at a multiple of `alignment` (which the room's size is a multiple
    /// of), free again once the GPU is done with submit `submit`. Null when the room has no space that big free now
    pub fn Take(self: *UploadRing, allocator: std.mem.Allocator, size: u64, alignment: u64, submit: u64) !?u64 {
        if (size > self.Size) return null;
        var start = std.mem.alignForward(u64, self.Head, alignment);
        const place = start % self.Size;
        if (place + size > self.Size) start += self.Size - place;
        if (start + size - self.Tail > self.Size) return null;
        try self.Waiting.Add(allocator, start + size, submit);
        self.Head = start + size;
        return start % self.Size;
    }

    /// The blocks whose submit the GPU has finished (the timeline reads `done`) give their place back
    pub fn Collect(self: *UploadRing, done: u64) void {
        const ready = self.Waiting.Ready(done);
        if (ready.len == 0) return;
        self.Tail = ready[ready.len - 1].Thing;
        self.Waiting.Drop(ready.len);
        //nothing waiting: the next block can start back at the room's start
        if (self.Waiting.Count() == 0) self.Tail = self.Head;
    }

    /// Empty: what it held went with an old buffer, which waits for the GPU on its own
    pub fn Clear(self: *UploadRing) void {
        self.Waiting.mEntries.clearRetainingCapacity();
        self.Head = 0;
        self.Tail = 0;
    }

    /// How many bytes are taken: blocks the GPU may not have copied out of yet, and ends skipped before them
    pub fn Used(self: *const UploadRing) u64 {
        return self.Head - self.Tail;
    }
};

mBuffer: c.VkBuffer = null,
mMemory: c.VkDeviceMemory = null,
mMapped: ?[*]u8 = null,
mParts: Parts = .{ .PartSize = 0, .Count = 0 },
mRoom: UploadRing = .{ .Size = ROOM_SIZE },
/// What every block's offset is a multiple of: what the GPU asks of buffers bound for shaders, and of copies into
/// images
mAlignment: u64 = 16,
/// Its GPUCounts groups, the engine's "Per-frame data" (the parts) and "Uploads" (the room)
mGroup: u32 = 0,
mUploadGroup: u32 = 0,
/// Taken at a set size (MemoryLimits.SCRATCH_LIMIT), never grown
mFixed: bool = false,
/// How much of its part the frame being filled has taken so far, alignment included, carried on through a Grow
mFrameTaken: u64 = 0,

/// A buffer of `part_count` parts and the upload room, for `memory`'s device: at a game's set size, or with parts of
/// START_PART_SIZE
pub fn Init(self: *VulkanScratch, memory: *VulkanMemory, part_count: u32) !void {
    const limits = memory.mDevice.mProperties.limits;
    self.mAlignment = @max(16, limits.minStorageBufferOffsetAlignment, limits.minUniformBufferOffsetAlignment, limits.optimalBufferCopyOffsetAlignment);
    self.mGroup = try memory.mCounts.GroupOf(memory.mCPU, GPUCounts.ENGINE, "Per-frame data", .TransferBuffer);
    self.mUploadGroup = try memory.mCounts.GroupOf(memory.mCPU, GPUCounts.ENGINE, "Uploads", .TransferBuffer);
    self.mFixed = MemoryLimits.SCRATCH_LIMIT > 0;
    const part_size = if (self.mFixed) SetPartSize(MemoryLimits.SCRATCH_LIMIT, part_count, self.mAlignment) else START_PART_SIZE;
    self.mParts = .{ .PartSize = part_size, .Count = part_count };
    try self.Make(memory, part_size);
}

/// After the GPU is done with it
pub fn Deinit(self: *VulkanScratch, memory: *VulkanMemory) void {
    if (self.mBuffer != null) {
        memory.mDevice.mFns.vkDestroyBuffer(memory.mDevice.mDevice, self.mBuffer, null);
        memory.mCounts.Gave(self.mGroup, self.PartsTotal());
        memory.mCounts.Gave(self.mUploadGroup, ROOM_SIZE);
    }
    if (self.mMemory != null) memory.GiveToDriver(self.mMemory);
    self.mRoom.Deinit(memory.mCPU);
    self.* = .{};
}

/// The frame whose part is `part` starts filling it. Only once the GPU is done with that part's last frame
pub fn StartFrame(self: *VulkanScratch, part: u32) void {
    self.mParts.Start(part);
    self.mFrameTaken = 0;
}

/// `size` bytes of the frame being filled
pub fn Alloc(self: *VulkanScratch, memory: *VulkanMemory, size: u64) !ScratchBlk {
    std.debug.assert(size > 0);
    const used = self.mParts.Used;
    if (self.mParts.Take(size, self.mAlignment)) |offset| {
        self.mFrameTaken += self.mParts.Used - used;
        return self.Block(offset, size);
    }
    if (self.mFixed) MemoryLimits.ScratchOver(self.mParts.Used, size, self.mParts.PartSize);
    try self.Grow(memory, size);
    //the frame carries on from the start of the new part
    const offset = self.mParts.Take(size, self.mAlignment).?;
    self.mFrameTaken += self.mParts.Used;
    return self.Block(offset, size);
}

/// `size` bytes of the upload room, to copy out of in the submit `submit`, which is never one sent already: the room
/// comes back once the GPU is done with it. Null when the room has no space that big free
pub fn Upload(self: *VulkanScratch, memory: *VulkanMemory, size: u64, submit: u64) !?ScratchBlk {
    std.debug.assert(size > 0);
    const offset = try self.mRoom.Take(memory.mCPU, size, self.mAlignment, submit) orelse return null;
    return self.Block(self.PartsTotal() + offset, size);
}

/// The upload room's blocks whose submit the GPU has finished (the timeline reads `done`) give their place back
pub fn Collect(self: *VulkanScratch, done: u64) void {
    self.mRoom.Collect(done);
}

fn Block(self: *const VulkanScratch, offset: u64, size: u64) ScratchBlk {
    return .{ .Buffer = self.mBuffer, .Offset = offset, .Size = size, .Mapped = self.mMapped.? + offset };
}

fn PartsTotal(self: *const VulkanScratch) u64 {
    return self.mParts.PartSize * self.mParts.Count;
}

/// A buffer with parts twice the size, the frame carrying on in the same part of it, the upload room empty; the old one
/// goes once the GPU is done, with the uploads in its room
fn Grow(self: *VulkanScratch, memory: *VulkanMemory, needed: u64) !void {
    const old_buffer = self.mBuffer;
    const old_memory = self.mMemory;
    const old_total = self.PartsTotal();
    const part_size = GrownPartSize(self.mParts.PartSize, needed);
    std.log.info("Vulkan: a frame's GPU scratch ran out, its ring grows to parts of {d} MB", .{part_size / (1024 * 1024)});
    try self.Make(memory, part_size);
    memory.mCounts.Gave(self.mGroup, old_total);
    memory.mCounts.Gave(self.mUploadGroup, ROOM_SIZE);
    memory.Later(.{ .Buffer = old_buffer });
    memory.Later(.{ .Memory = old_memory });
    self.mParts.PartSize = part_size;
    self.mParts.Used = 0;
    self.mRoom.Clear();
}

/// The buffer and its memory, `part_size` a part and the upload room after them, in the fastest memory both the CPU and
/// GPU reach. Leaves the old ones to the caller
fn Make(self: *VulkanScratch, memory: *VulkanMemory, part_size: u64) !void {
    const device = memory.mDevice;
    const total = part_size * self.mParts.Count + ROOM_SIZE;
    const buffer_info = c.VkBufferCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = total,
        //read by shaders, and the start of copies into images (uploads) and Keep buffers
        .usage = c.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | c.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
        .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
    };
    var buffer: c.VkBuffer = null;
    try Vk.Check(device.mFns.vkCreateBuffer(device.mDevice, &buffer_info, null, &buffer), "making the frame ring");
    errdefer device.mFns.vkDestroyBuffer(device.mDevice, buffer, null);
    device.SetName(c.VK_OBJECT_TYPE_BUFFER, buffer, "Per-frame data");

    var needs: c.VkMemoryRequirements = undefined;
    device.mFns.vkGetBufferMemoryRequirements(device.mDevice, buffer, &needs);
    const coherent = c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    //the GPU's own memory the CPU can write, then any the CPU can write. The first can be small (256 MB on a card
    //without resizable BAR), so a ring that outgrows it falls back
    const fast = memory.FindType(needs.memoryTypeBits, coherent | c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, 0);
    const slow = memory.FindType(needs.memoryTypeBits, coherent, 0) orelse return error.VulkanNoMemoryType;
    const device_memory = blk: {
        if (fast) |fast_type| {
            if (memory.TakeFromDriver(fast_type, needs.size, "Per-frame data")) |taken| break :blk taken else |err| switch (err) {
                error.OutOfVideoMemory => {},
                else => return err,
            }
        }
        break :blk try memory.TakeFromDriver(slow, needs.size, "Per-frame data");
    };
    errdefer memory.GiveToDriver(device_memory);
    try Vk.Check(device.mFns.vkBindBufferMemory(device.mDevice, buffer, device_memory, 0), "binding the frame ring");
    var mapped: ?*anyopaque = null;
    try Vk.Check(device.mFns.vkMapMemory(device.mDevice, device_memory, 0, c.VK_WHOLE_SIZE, 0, &mapped), "mapping the frame ring");

    self.mBuffer = buffer;
    self.mMemory = device_memory;
    self.mMapped = @ptrCast(mapped.?);
    memory.mCounts.Took(self.mGroup, part_size * self.mParts.Count);
    memory.mCounts.Took(self.mUploadGroup, ROOM_SIZE);
}
