//! The kernels' queue (RayQueue) on the Vulkan backend: the queued rays' entries, the list of those queued for the next
//! FindNext, the list of those it found a hit for, every list's counter (also read as indirect dispatches' group
//! counts), and the pixels First had no room to queue. Shared by both layers' passes and every render, which run one
//! after another. Buffers in GPU Keep, counted on the engine, grown to fit the biggest render yet and never shrunk, since
//! a frame's renders are often of different sizes: the old ones go once the GPU is done with them
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const RayQueue = @import("../../SDFRayMarcher.zig").RayQueue;
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const VulkanPipelines = @import("VulkanPipelines.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanRayQueue = @This();

/// What every render's counters start as
const EMPTY_COUNTERS: [RayQueue.COUNTER_COUNT]RayQueue.Counter = @splat(RayQueue.Counter.empty);
const COUNTERS_SIZE: u64 = @sizeOf(@TypeOf(EMPTY_COUNTERS));

/// The buffers in the order the shaders bind them (set 1, after the target)
const Which = enum { Entries, Queued, Hits, Counters, Overflow };

const Buffer = struct {
    Buffer: c.VkBuffer = null,
    Block: VulkanMemory.KeepBlk = .empty,
    Size: u64 = 0,
};

mBuffers: std.EnumArray(Which, Buffer) = .initFill(.{}),
/// How many rays the entries and lists have room for: RayQueue.Capacity of the most pixels a render has drawn yet
mCapacity: u32 = 0,
/// The most pixels a render has drawn yet, which the overflow list has room for
mPixels: u32 = 0,

/// The counters, which every render needs whatever its size
pub fn Init(self: *VulkanRayQueue, memory: *VulkanMemory) !void {
    self.* = .{};
    errdefer self.Deinit(memory);
    //read as an indirect dispatch's group counts too, and emptied by a copy at the start of every render
    try Make(self.mBuffers.getPtr(.Counters), memory, COUNTERS_SIZE, c.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT | c.VK_BUFFER_USAGE_TRANSFER_DST_BIT, "Ray queue counters");
}

pub fn Deinit(self: *VulkanRayQueue, memory: *VulkanMemory) void {
    for (&self.mBuffers.values) |*buffer| Let(buffer, memory);
    self.* = .{};
}

/// Grows the entries and lists to queue a render of `pixels` pixels (RayQueue.Capacity)
pub fn Fit(self: *VulkanRayQueue, memory: *VulkanMemory, pixels: u32) !void {
    if (pixels <= self.mPixels) return;
    const zone = Tracy.ZoneInit("VulkanRayQueue::Fit", @src());
    defer zone.Deinit();
    const capacity = RayQueue.Capacity(pixels);
    inline for (.{ Which.Entries, Which.Queued, Which.Hits, Which.Overflow }) |which| Let(self.mBuffers.getPtr(which), memory);
    self.mCapacity = 0;
    self.mPixels = 0;
    try Make(self.mBuffers.getPtr(.Entries), memory, @as(u64, capacity) * @sizeOf(RayQueue.Entry), 0, "Ray queue entries");
    try Make(self.mBuffers.getPtr(.Queued), memory, @as(u64, capacity) * @sizeOf(u32), 0, "Ray queue lists");
    try Make(self.mBuffers.getPtr(.Hits), memory, @as(u64, capacity) * @sizeOf(u32), 0, "Ray queue lists");
    try Make(self.mBuffers.getPtr(.Overflow), memory, @as(u64, pixels) * @sizeOf(u32), 0, "Ray queue overflow");
    self.mCapacity = capacity;
    self.mPixels = pixels;
}

/// Empties every list for a new render, in `cmd`. A copy: what reads the counters after it waits for it
pub fn Reset(self: *const VulkanRayQueue, device: *const VulkanDevice, cmd: c.VkCommandBuffer) void {
    device.mFns.vkCmdUpdateBuffer(cmd, self.mBuffers.get(.Counters).Buffer, 0, COUNTERS_SIZE, &EMPTY_COUNTERS);
}

/// The buffers and their sizes in the order the shaders bind them (set 1, bindings 1 to 5). Only once Fit has made them
pub fn Buffers(self: *const VulkanRayQueue) [VulkanPipelines.QUEUE_BUFFERS]Buffer {
    var buffers: [VulkanPipelines.QUEUE_BUFFERS]Buffer = undefined;
    for (&buffers, std.enums.values(Which)) |*buffer, which| {
        buffer.* = self.mBuffers.get(which);
        std.debug.assert(buffer.Buffer != null);
    }
    return buffers;
}

/// What FindNext, ColorNext and Overflow read their group counts from
pub fn Counters(self: *const VulkanRayQueue) c.VkBuffer {
    return self.mBuffers.get(.Counters).Buffer;
}

/// A storage buffer of `size` bytes in GPU Keep, used as `usage` too, counted on the engine as `name`
fn Make(buffer: *Buffer, memory: *VulkanMemory, size: u64, usage: c.VkBufferUsageFlags, name: [:0]const u8) !void {
    const device = memory.mDevice;
    const info = c.VkBufferCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size,
        .usage = @as(c.VkBufferUsageFlags, c.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT) | usage,
        .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
    };
    var made: c.VkBuffer = null;
    try Vk.Check(device.mFns.vkCreateBuffer(device.mDevice, &info, null, &made), "making a ray queue buffer");
    errdefer device.mFns.vkDestroyBuffer(device.mDevice, made, null);
    device.SetName(c.VK_OBJECT_TYPE_BUFFER, made, name);
    const block = try memory.AllocBuffer(made, GPUCounts.ENGINE, name);
    buffer.* = .{ .Buffer = made, .Block = block, .Size = size };
}

/// Lets go of `buffer` once the GPU is done with it
fn Let(buffer: *Buffer, memory: *VulkanMemory) void {
    if (buffer.Buffer == null) return;
    memory.Later(.{ .Buffer = buffer.Buffer });
    buffer.Block.Free();
    buffer.* = .{};
}
