//! GPU Scratch: one frame's GPU memory, written by the CPU and read by the shaders where it is, so a frame's data needs no
//! transfer buffer or copy pass. One buffer in memory both can reach (DEVICE_LOCAL + HOST_VISIBLE, at the GPU's own speed;
//! plain HOST_VISIBLE, read over the bus, on a card that doesn't offer that), mapped for good and coherent, so the CPU's
//! writes reach the GPU with no flush.
//!
//! It is a ring in FRAMES_IN_FLIGHT parts, like the audio thread's SPSC ring but a whole frame at a time: the CPU fills
//! one frame's part while the GPU may still read the part of the frame before, and a part is used again only once the
//! GPU is done with its frame (VulkanBackend.BeginFrame knows). A frame's blocks are taken one after another through its
//! part (Parts). Nothing is freed: a part is simply written over the next time round, so nothing carries between frames.
//!
//! A frame that runs out of room makes a ring twice the size there and then and carries on in it. Blocks it took already
//! stay good, and the old ring goes once the GPU is done with it (VulkanMemory.Later). It never shrinks: the worst frame
//! sets its size. Big texture uploads don't come through here (step 4), so one doesn't blow it up for good
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanScratch = @This();

/// Each part's size to start with
pub const START_PART_SIZE: u64 = 8 * 1024 * 1024;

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

/// The part size a ring of parts `part_size` big grows to for a block `needed` bytes big: double, until it fits
pub fn GrownPartSize(part_size: u64, needed: u64) u64 {
    var size = part_size * 2;
    while (size < needed) size *= 2;
    return size;
}

mBuffer: c.VkBuffer = null,
mMemory: c.VkDeviceMemory = null,
mMapped: ?[*]u8 = null,
mParts: Parts = .{ .PartSize = 0, .Count = 0 },
/// What every block's offset is a multiple of: what the GPU asks of buffers bound for shaders
mAlignment: u64 = 16,
/// Its GPUCounts group, the engine's "Per-frame data"
mGroup: u32 = 0,

/// A ring of `part_count` parts of START_PART_SIZE, for `memory`'s device
pub fn Init(self: *VulkanScratch, memory: *VulkanMemory, part_count: u32) !void {
    const limits = memory.mDevice.mProperties.limits;
    self.mAlignment = @max(16, limits.minStorageBufferOffsetAlignment, limits.minUniformBufferOffsetAlignment);
    self.mGroup = try memory.mCounts.GroupOf(memory.mCPU, GPUCounts.ENGINE, "Per-frame data", .TransferBuffer);
    self.mParts = .{ .PartSize = START_PART_SIZE, .Count = part_count };
    try self.Make(memory, START_PART_SIZE);
}

/// After the GPU is done with it
pub fn Deinit(self: *VulkanScratch, memory: *VulkanMemory) void {
    if (self.mBuffer != null) {
        memory.mDevice.mFns.vkDestroyBuffer(memory.mDevice.mDevice, self.mBuffer, null);
        memory.mCounts.Gave(self.mGroup, self.Total());
    }
    if (self.mMemory != null) memory.GiveToDriver(self.mMemory);
    self.* = .{};
}

/// The frame whose part is `part` starts filling it. Only once the GPU is done with that part's last frame
pub fn StartFrame(self: *VulkanScratch, part: u32) void {
    self.mParts.Start(part);
}

/// `size` bytes of the frame being filled
pub fn Alloc(self: *VulkanScratch, memory: *VulkanMemory, size: u64) !ScratchBlk {
    std.debug.assert(size > 0);
    const offset = self.mParts.Take(size, self.mAlignment) orelse blk: {
        try self.Grow(memory, size);
        break :blk self.mParts.Take(size, self.mAlignment).?;
    };
    return .{ .Buffer = self.mBuffer, .Offset = offset, .Size = size, .Mapped = self.mMapped.? + offset };
}

fn Total(self: *const VulkanScratch) u64 {
    return self.mParts.PartSize * self.mParts.Count;
}

/// A ring twice the size, the frame carrying on in the same part of it; the old one goes once the GPU is done
fn Grow(self: *VulkanScratch, memory: *VulkanMemory, needed: u64) !void {
    const old_buffer = self.mBuffer;
    const old_memory = self.mMemory;
    const old_total = self.Total();
    const part_size = GrownPartSize(self.mParts.PartSize, needed);
    std.log.info("Vulkan: a frame's GPU scratch ran out, its ring grows to parts of {d} MB", .{part_size / (1024 * 1024)});
    try self.Make(memory, part_size);
    memory.mCounts.Gave(self.mGroup, old_total);
    memory.Later(.{ .Buffer = old_buffer });
    memory.Later(.{ .Memory = old_memory });
    self.mParts.PartSize = part_size;
    self.mParts.Used = 0;
}

/// The buffer and its memory, `part_size` a part, in the fastest memory both the CPU and GPU reach. Leaves the old ones
/// to the caller
fn Make(self: *VulkanScratch, memory: *VulkanMemory, part_size: u64) !void {
    const device = memory.mDevice;
    const total = part_size * self.mParts.Count;
    const buffer_info = c.VkBufferCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = total,
        //read by shaders, and the start of copies into images and Keep buffers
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
    memory.mCounts.Took(self.mGroup, total);
}
