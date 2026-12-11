//! The Vulkan backend's pass memory: GPU memory for what is only needed during one step of a frame (a render's ray
//! queue, VulkanRayQueue), shared by every such step, since none needs it while another runs. One buffer in GPU Keep,
//! grown to what the biggest step has needed and never shrunk; the one it replaces goes once the GPU is done with it.
//! What it saves is each later step's own memory: with only the ray queue in it, nothing yet.
//!
//! A step using it:
//! - lays its parts out from its start (offset 0), each at an offset storage buffers may begin at (Alignment)
//! - finds garbage there when it begins, and keeps nothing there for a later step
//! - waits for everything before it in the frame first, which used it too (the ray queue: the barrier at the start of
//!   each render, VulkanBackend.Draw)
//!
//! Buffers only. A step's own images would need a block of image memory of their own (GPU Keep keeps buffers and images
//! apart), each image bound into it and made from scratch (an undefined layout) at the step's start.
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanPassMemory = @This();

const NAME = "Pass memory";
/// Read by shaders, read as indirect dispatches' group counts, and written by copies (a step emptying its counters)
const USAGE = c.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | c.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT | c.VK_BUFFER_USAGE_TRANSFER_DST_BIT;

/// Null until a step first asks for some (Fit)
mBuffer: c.VkBuffer = null,
mBlock: VulkanMemory.KeepBlk = .empty,
mSize: u64 = 0,

pub fn Deinit(self: *VulkanPassMemory, memory: *VulkanMemory) void {
    self.Let(memory);
}

/// Makes it at least `size` bytes, for the step about to record its commands. A new buffer when it grows: whatever
/// pointed into the old one is pointed into this one by the step's own commands from here on
pub fn Fit(self: *VulkanPassMemory, memory: *VulkanMemory, size: u64) !void {
    if (size <= self.mSize) return;
    const zone = Tracy.ZoneInit("VulkanPassMemory::Fit", @src());
    defer zone.Deinit();
    self.Let(memory);
    const device = memory.mDevice;
    const info = c.VkBufferCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size,
        .usage = USAGE,
        .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
    };
    var made: c.VkBuffer = null;
    try Vk.Check(device.mFns.vkCreateBuffer(device.mDevice, &info, null, &made), "making the pass memory");
    errdefer device.mFns.vkDestroyBuffer(device.mDevice, made, null);
    device.SetName(c.VK_OBJECT_TYPE_BUFFER, made, NAME);
    self.mBlock = try memory.AllocBuffer(made, GPUCounts.ENGINE, NAME);
    self.mBuffer = made;
    self.mSize = size;
}

/// Where a step's part of the pass memory may begin: storage buffers bound at an offset need it at a multiple of this
pub fn Alignment(device: *const VulkanDevice) u64 {
    return @max(4, device.mProperties.limits.minStorageBufferOffsetAlignment);
}

/// Lets go of the buffer once the GPU is done with it
fn Let(self: *VulkanPassMemory, memory: *VulkanMemory) void {
    if (self.mBuffer == null) return;
    memory.Later(.{ .Buffer = self.mBuffer });
    self.mBlock.Free();
    self.* = .{};
}
