//! The descriptor sets a frame's renders bind (VulkanPipelines' sets 0 to 2), made as each render is recorded, and
//! written once: what they point at is that frame's (its GPU Scratch, the target and queue it draws with). Every frame
//! in flight has pools of its own, all emptied at once when the frame comes round again (StartFrame), which is only once
//! the GPU is done with it. A pool that runs out gets another after it, kept for later frames, so the pools grow to the
//! busiest frame and then stay
const std = @import("std");
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanPipelines = @import("VulkanPipelines.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanFrameSets = @This();

/// How many sets one pool has room for, of any of the layouts: a render takes five at most
const POOL_SETS: u32 = 64;
/// The most frames in flight it has pools for
const MAX_FRAMES = 4;

/// Where a buffer descriptor points
pub const Region = struct {
    Buffer: c.VkBuffer,
    Offset: u64,
    Range: u64,
};

const FramePools = struct {
    Pools: std.ArrayList(c.VkDescriptorPool) = .empty,
    /// the pool sets are being made from
    Current: usize = 0,
};

mDevice: *const VulkanDevice = undefined,
mCPU: std.mem.Allocator = undefined,
mFrames: [MAX_FRAMES]FramePools = @splat(.{}),
mFrameCount: u32 = 0,
/// The frame being recorded
mFrame: u32 = 0,

pub fn Init(self: *VulkanFrameSets, device: *const VulkanDevice, cpu: std.mem.Allocator, frame_count: u32) void {
    std.debug.assert(frame_count <= MAX_FRAMES);
    self.* = .{ .mDevice = device, .mCPU = cpu, .mFrameCount = frame_count };
}

/// After the GPU is done with every frame
pub fn Deinit(self: *VulkanFrameSets) void {
    for (self.mFrames[0..self.mFrameCount]) |*frame| {
        for (frame.Pools.items) |pool| self.mDevice.mFns.vkDestroyDescriptorPool(self.mDevice.mDevice, pool, null);
        frame.Pools.deinit(self.mCPU);
    }
    self.* = .{};
}

/// Frame `frame` starts again, the GPU done with it: every set it made last time goes
pub fn StartFrame(self: *VulkanFrameSets, frame: u32) void {
    self.mFrame = frame;
    const pools = &self.mFrames[frame];
    for (pools.Pools.items) |pool| {
        Vk.Check(self.mDevice.mFns.vkResetDescriptorPool(self.mDevice.mDevice, pool, 0), "emptying a frame's descriptor pool") catch {};
    }
    pools.Current = 0;
}

/// A set of `layout` for the frame being recorded, empty until written
pub fn Make(self: *VulkanFrameSets, layout: c.VkDescriptorSetLayout) !c.VkDescriptorSet {
    const device = self.mDevice;
    const pools = &self.mFrames[self.mFrame];
    while (true) {
        if (pools.Current == pools.Pools.items.len) try pools.Pools.append(self.mCPU, try self.MakePool());
        const info = c.VkDescriptorSetAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = pools.Pools.items[pools.Current],
            .descriptorSetCount = 1,
            .pSetLayouts = &layout,
        };
        var set: c.VkDescriptorSet = null;
        const result = device.mFns.vkAllocateDescriptorSets(device.mDevice, &info, &set);
        switch (result) {
            c.VK_SUCCESS => return set,
            //full: on to the next pool
            c.VK_ERROR_OUT_OF_POOL_MEMORY, c.VK_ERROR_FRAGMENTED_POOL => pools.Current += 1,
            else => {
                try Vk.Check(result, "making a descriptor set");
                return error.VulkanFailed;
            },
        }
    }
}

/// Points bindings `first` on of `set` at `regions`, one each, as `descriptor_type`
pub fn WriteBuffers(self: *const VulkanFrameSets, set: c.VkDescriptorSet, first: u32, descriptor_type: c.VkDescriptorType, regions: []const Region) void {
    var infos: [VulkanPipelines.DATA_BUFFERS]c.VkDescriptorBufferInfo = undefined;
    var writes: [VulkanPipelines.DATA_BUFFERS]c.VkWriteDescriptorSet = undefined;
    std.debug.assert(regions.len <= infos.len);
    for (regions, infos[0..regions.len], writes[0..regions.len], 0..) |region, *info, *write, i| {
        std.debug.assert(region.Range > 0);
        info.* = .{ .buffer = region.Buffer, .offset = region.Offset, .range = region.Range };
        write.* = .{
            .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .dstBinding = first + @as(u32, @intCast(i)),
            .descriptorCount = 1,
            .descriptorType = descriptor_type,
            .pBufferInfo = info,
        };
    }
    self.mDevice.mFns.vkUpdateDescriptorSets(self.mDevice.mDevice, @intCast(regions.len), &writes, 0, null);
}

/// Points binding `binding` of `set` at `view`, a storage image in GENERAL (a render target)
pub fn WriteStorageImage(self: *const VulkanFrameSets, set: c.VkDescriptorSet, binding: u32, view: c.VkImageView) void {
    const info = c.VkDescriptorImageInfo{ .imageView = view, .imageLayout = c.VK_IMAGE_LAYOUT_GENERAL };
    const write = c.VkWriteDescriptorSet{
        .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
        .dstSet = set,
        .dstBinding = binding,
        .descriptorCount = 1,
        .descriptorType = c.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE,
        .pImageInfo = &info,
    };
    self.mDevice.mFns.vkUpdateDescriptorSets(self.mDevice.mDevice, 1, &write, 0, null);
}

/// A pool with room for POOL_SETS sets of any of the kernels' layouts
fn MakePool(self: *const VulkanFrameSets) !c.VkDescriptorPool {
    const sizes = [_]c.VkDescriptorPoolSize{
        .{ .type = c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = POOL_SETS * VulkanPipelines.DATA_BUFFERS },
        .{ .type = c.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = POOL_SETS },
        .{ .type = c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, .descriptorCount = POOL_SETS * 2 },
        .{ .type = c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC, .descriptorCount = POOL_SETS },
    };
    const info = c.VkDescriptorPoolCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = POOL_SETS,
        .poolSizeCount = sizes.len,
        .pPoolSizes = &sizes,
    };
    var pool: c.VkDescriptorPool = null;
    try Vk.Check(self.mDevice.mFns.vkCreateDescriptorPool(self.mDevice.mDevice, &info, null, &pool), "making a frame's descriptor pool");
    self.mDevice.SetName(c.VK_OBJECT_TYPE_DESCRIPTOR_POOL, pool, "Frame descriptor pool");
    return pool;
}
