//! The kernels' queue (RayQueue) on the Vulkan backend: the queued rays' entries, the list of those queued for the next
//! FindNext, the list of those it found a hit for, every list's counter (also read as indirect dispatches' group
//! counts), and the pixels First had no room to queue. Only needed while a render runs, so its parts are laid out in
//! the pass memory (VulkanPassMemory), from its start: nothing of a render's queue is kept for the next. Sized for the
//! biggest render yet and never shrunk, since a frame's renders are often of different sizes
const std = @import("std");
const Tracy = @import("../../../Core/Tracy.zig");
const RayQueue = @import("../../SDFRayMarcher.zig").RayQueue;
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const VulkanPassMemory = @import("VulkanPassMemory.zig");
const VulkanPipelines = @import("VulkanPipelines.zig");
const Region = @import("VulkanFrameSets.zig").Region;
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanRayQueue = @This();

/// What every render's counters start as
const EMPTY_COUNTERS: [RayQueue.COUNTER_COUNT]RayQueue.Counter = @splat(RayQueue.Counter.empty);
const COUNTERS_SIZE: u64 = @sizeOf(@TypeOf(EMPTY_COUNTERS));

/// The parts in the order the shaders bind them (set 1, after the target), and the order they are laid out in
pub const Which = enum { Entries, Queued, Hits, Counters, Overflow };

/// Where each part sits in the pass memory, and how big it is
pub const Layout = struct {
    Offsets: std.EnumArray(Which, u64) = .initFill(0),
    Sizes: std.EnumArray(Which, u64) = .initFill(0),
    /// where the last part ends: the pass memory the queue needs
    Total: u64 = 0,
    /// how many rays the entries and lists have room for (RayQueue.Capacity)
    Capacity: u32 = 0,
};

/// The layout for renders of up to `pixels` pixels: the parts one after another, each at a multiple of `alignment`
/// (VulkanPassMemory.Alignment, a power of two)
pub fn LayoutFor(pixels: u32, alignment: u64) Layout {
    const capacity = RayQueue.Capacity(pixels);
    var layout: Layout = .{ .Capacity = capacity };
    layout.Sizes = .init(.{
        .Entries = @as(u64, capacity) * @sizeOf(RayQueue.Entry),
        .Queued = @as(u64, capacity) * @sizeOf(u32),
        .Hits = @as(u64, capacity) * @sizeOf(u32),
        .Counters = COUNTERS_SIZE,
        .Overflow = @as(u64, pixels) * @sizeOf(u32),
    });
    var at: u64 = 0;
    for (std.enums.values(Which)) |which| {
        at = std.mem.alignForward(u64, at, alignment);
        layout.Offsets.set(which, at);
        at += layout.Sizes.get(which);
    }
    layout.Total = at;
    return layout;
}

/// For the biggest render yet
mLayout: Layout = .{},
/// The most pixels a render has drawn yet
mPixels: u32 = 0,
/// The pass memory's buffer as this render's Fit left it, which the rest of the render's commands point into
mBuffer: c.VkBuffer = null,

/// Lays the queue out for a render of `pixels` pixels, at the start of its commands, growing the pass memory to hold it
pub fn Fit(self: *VulkanRayQueue, pass: *VulkanPassMemory, memory: *VulkanMemory, pixels: u32) !void {
    const zone = Tracy.ZoneInit("VulkanRayQueue::Fit", @src());
    defer zone.Deinit();
    if (pixels > self.mPixels) {
        self.mLayout = LayoutFor(pixels, VulkanPassMemory.Alignment(memory.mDevice));
        self.mPixels = pixels;
    }
    try pass.Fit(memory, self.mLayout.Total);
    self.mBuffer = pass.mBuffer;
}

/// Empties every list for a new render, in `cmd`. A copy: what reads the counters after it waits for it
pub fn Reset(self: *const VulkanRayQueue, device: *const VulkanDevice, cmd: c.VkCommandBuffer) void {
    device.mFns.vkCmdUpdateBuffer(cmd, self.mBuffer, self.mLayout.Offsets.get(.Counters), COUNTERS_SIZE, &EMPTY_COUNTERS);
}

/// The parts in the order the shaders bind them (set 1, bindings 1 to 5). Only after this render's Fit
pub fn Regions(self: *const VulkanRayQueue) [VulkanPipelines.QUEUE_BUFFERS]Region {
    std.debug.assert(self.mBuffer != null);
    var regions: [VulkanPipelines.QUEUE_BUFFERS]Region = undefined;
    for (&regions, std.enums.values(Which)) |*region, which| {
        region.* = .{ .Buffer = self.mBuffer, .Offset = self.mLayout.Offsets.get(which), .Range = self.mLayout.Sizes.get(which) };
    }
    return regions;
}

/// Where list `list`'s counter is, which FindNext, ColorNext and Overflow read their group counts from
pub fn CounterAt(self: *const VulkanRayQueue, list: u32) struct { Buffer: c.VkBuffer, Offset: u64 } {
    return .{ .Buffer = self.mBuffer, .Offset = self.mLayout.Offsets.get(.Counters) + @as(u64, list) * @sizeOf(RayQueue.Counter) };
}
