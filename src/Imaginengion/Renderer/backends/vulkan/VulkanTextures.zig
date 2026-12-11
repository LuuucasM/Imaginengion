//! The Vulkan backend's textures, bindless: one table of every image the shaders read (a descriptor set of its own, set
//! 3, one runtime array of combined image samplers, all with one sampler), and a texture's id is its place in the table
//! (TextureSlots). Textures and the render targets quads show are both in it.
//!
//! - A texture (Register) is an image of its own in GPU Keep, counted on its owner as "Textures", its pixels copied in
//!   from the upload room (VulkanMemory.Upload) and read by the shaders in SHADER_READ_ONLY_OPTIMAL.
//! - A render target (VulkanTarget) has its picture's place from when its image is made, read in GENERAL, the layout
//!   it is drawn into in. A render that shows its own target reads a copy of it instead (ShownCopy), made at the start of
//!   the render (RecordShownCopies): sampling the image while the same render draws into it would read half drawn pixels.
//!
//! What new images need done on the GPU (the upload's copy, a first clear, a layout) waits in a list (Pending) until the
//! frame's next commands, before anything that may read them (Flush). A table place, and the image in it, is let go of
//! only once the GPU is done with every frame that might read it (VulkanMemory.Later, TextureSlots), as Vulkan forbids
//! rewriting a place a frame on the GPU may read. The table is written while earlier frames run, which the device's
//! descriptor indexing features allow (UPDATE_AFTER_BIND, PARTIALLY_BOUND, UPDATE_UNUSED_WHILE_PENDING).
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const TextureSlots = @import("TextureSlots.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanTextures = @This();

/// The most places the table has; fewer if the GPU can't take that many
pub const MAX_SLOTS: u32 = 16384;
/// The descriptor set the table is, the one after the three SDL_GPU's layout has (read-only, read-write, uniforms)
pub const SET: u32 = 3;
/// Descriptors of other kinds a kernel may use besides the table, left out of the GPU's limit on all of them
const OTHER_DESCRIPTORS: u32 = 64;

/// What textures and render targets are, read and written by the kernels as RGBA8
pub const FORMAT = c.VK_FORMAT_R8G8B8A8_UNORM;
/// The layout a texture is read in. Render targets are read in GENERAL, where they are drawn
const TEXTURE_LAYOUT = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;

/// An image in the table: its memory in GPU Keep, its view, and its place, which the shaders read it by
pub const TableImage = struct {
    Image: c.VkImage = null,
    View: c.VkImageView = null,
    Block: VulkanMemory.KeepBlk = .empty,
    Slot: u32 = 0,
    Width: u32 = 0,
    Height: u32 = 0,

    pub const none: TableImage = .{};

    pub fn IsMade(self: TableImage) bool {
        return self.Image != null;
    }
};

/// What an image is for: how it is used, read and first set up
pub const ImageKind = enum {
    /// pixels copied in once, read by the shaders
    Texture,
    /// drawn into by the kernels and read in GENERAL, copied to the window and into its copy (ShownCopy), cleared
    Target,
};

/// What a new image needs done on the GPU before anything reads it, recorded by Flush
const Pending = union(enum) {
    /// a texture's pixels, copied in from where they were staged
    Upload: struct { Image: c.VkImage, Buffer: c.VkBuffer, Offset: u64, Width: u32, Height: u32 },
    /// a texture made with no pixels: cleared to nothing
    ClearTexture: c.VkImage,
    /// a render target's new image: put in GENERAL, where it stays, and cleared to nothing until it is drawn
    NewTarget: c.VkImage,

    fn Image(self: Pending) c.VkImage {
        return switch (self) {
            .Upload => |upload| upload.Image,
            .ClearTexture, .NewTarget => |image| image,
        };
    }
};

/// A render that shows its own target: the target's picture copied into its copy at the start of the render
const ShownCopy = struct {
    Source: c.VkImage,
    Copy: c.VkImage,
    Width: u32,
    Height: u32,
};

mDevice: *const VulkanDevice = undefined,
mCPU: std.mem.Allocator = undefined,
mLayout: c.VkDescriptorSetLayout = null,
mPool: c.VkDescriptorPool = null,
/// The table, bound by every kernel at SET (VulkanBackend.DrawLayer)
mSet: c.VkDescriptorSet = null,
/// The one sampler of every place: linear, clamped to the edge, the top level only (pixel art's sharp filter is the
/// shaders' own math)
mSampler: c.VkSampler = null,
mSlots: TextureSlots = undefined,
/// The textures, by their place (a render target's place has none here: its target holds its image)
mTextures: std.ArrayList(TableImage) = .empty,
mPending: std.ArrayList(Pending) = .empty,
/// Room for Flush's barriers, one per pending image, so it never has to allocate
mBarriers: std.ArrayList(c.VkImageMemoryBarrier2) = .empty,
/// The render being filled's shown copies, recorded at the start of its Draw or Clear
mShownCopies: std.ArrayList(ShownCopy) = .empty,
/// The biggest side an image can have on the GPU
mMaxSide: u32 = 0,
mReady: bool = false,

pub fn Init(self: *VulkanTextures, device: *const VulkanDevice, cpu: std.mem.Allocator) !void {
    self.* = .{ .mDevice = device, .mCPU = cpu, .mMaxSide = device.mProperties.limits.maxImageDimension2D };
    self.mReady = true;
    errdefer self.Deinit();
    const count = SlotCount(device);
    self.mSlots = TextureSlots.Init(cpu, count);
    std.log.info("Vulkan: the texture table has {d} places, the biggest texture side is {d}", .{ count, self.mMaxSide });

    const sampler_info = c.VkSamplerCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        .magFilter = c.VK_FILTER_LINEAR,
        .minFilter = c.VK_FILTER_LINEAR,
        .mipmapMode = c.VK_SAMPLER_MIPMAP_MODE_NEAREST,
        .addressModeU = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .addressModeV = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .addressModeW = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .minLod = 0,
        .maxLod = 0,
    };
    try Vk.Check(device.mFns.vkCreateSampler(device.mDevice, &sampler_info, null, &self.mSampler), "making the texture sampler");
    device.SetName(c.VK_OBJECT_TYPE_SAMPLER, self.mSampler, "Texture sampler");

    const binding_flags: c.VkDescriptorBindingFlags = c.VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT |
        c.VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT |
        c.VK_DESCRIPTOR_BINDING_UPDATE_UNUSED_WHILE_PENDING_BIT;
    const flags_info = c.VkDescriptorSetLayoutBindingFlagsCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO,
        .bindingCount = 1,
        .pBindingFlags = &binding_flags,
    };
    const binding = c.VkDescriptorSetLayoutBinding{
        .binding = 0,
        .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
        .descriptorCount = count,
        .stageFlags = c.VK_SHADER_STAGE_COMPUTE_BIT,
    };
    const layout_info = c.VkDescriptorSetLayoutCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .pNext = &flags_info,
        .flags = c.VK_DESCRIPTOR_SET_LAYOUT_CREATE_UPDATE_AFTER_BIND_POOL_BIT,
        .bindingCount = 1,
        .pBindings = &binding,
    };
    try Vk.Check(device.mFns.vkCreateDescriptorSetLayout(device.mDevice, &layout_info, null, &self.mLayout), "making the texture table's layout");

    const pool_size = c.VkDescriptorPoolSize{ .type = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, .descriptorCount = count };
    const pool_info = c.VkDescriptorPoolCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .flags = c.VK_DESCRIPTOR_POOL_CREATE_UPDATE_AFTER_BIND_BIT,
        .maxSets = 1,
        .poolSizeCount = 1,
        .pPoolSizes = &pool_size,
    };
    try Vk.Check(device.mFns.vkCreateDescriptorPool(device.mDevice, &pool_info, null, &self.mPool), "making the texture table's pool");
    const set_info = c.VkDescriptorSetAllocateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = self.mPool,
        .descriptorSetCount = 1,
        .pSetLayouts = &self.mLayout,
    };
    try Vk.Check(device.mFns.vkAllocateDescriptorSets(device.mDevice, &set_info, &self.mSet), "making the texture table");
    device.SetName(c.VK_OBJECT_TYPE_DESCRIPTOR_SET, self.mSet, "Texture table");
}

/// After the GPU is done with everything, and after every texture and render target has let go of its image. A texture
/// never let go of is logged, and let go of here
pub fn Deinit(self: *VulkanTextures) void {
    if (!self.mReady) return;
    const device = self.mDevice;
    var left: usize = 0;
    for (self.mTextures.items) |*texture| {
        if (!texture.IsMade()) continue;
        left += 1;
        device.mFns.vkDestroyImageView(device.mDevice, texture.View, null);
        device.mFns.vkDestroyImage(device.mDevice, texture.Image, null);
        texture.Block.Free();
    }
    if (left > 0) std.log.err("Vulkan: {d} texture(s) were never unregistered", .{left});
    //its set goes with it
    if (self.mPool != null) device.mFns.vkDestroyDescriptorPool(device.mDevice, self.mPool, null);
    if (self.mLayout != null) device.mFns.vkDestroyDescriptorSetLayout(device.mDevice, self.mLayout, null);
    if (self.mSampler != null) device.mFns.vkDestroySampler(device.mDevice, self.mSampler, null);
    self.mSlots.Deinit();
    self.mTextures.deinit(self.mCPU);
    self.mPending.deinit(self.mCPU);
    self.mBarriers.deinit(self.mCPU);
    self.mShownCopies.deinit(self.mCPU);
    self.* = .{};
}

/// How many places the table gets: MAX_SLOTS, or what the GPU can take of combined image samplers written after binding
fn SlotCount(device: *const VulkanDevice) u32 {
    const limits = &device.mProperties12;
    return @min(
        MAX_SLOTS,
        limits.maxDescriptorSetUpdateAfterBindSampledImages,
        limits.maxPerStageDescriptorUpdateAfterBindSampledImages,
        limits.maxDescriptorSetUpdateAfterBindSamplers,
        limits.maxPerStageDescriptorUpdateAfterBindSamplers,
        limits.maxPerStageUpdateAfterBindResources -| OTHER_DESCRIPTORS,
    );
}

//==================================textures==================================

/// A texture `width` by `height` (at least 1 by 1), its RGBA8 `pixels` copied in, bottom row first, as row 0 of the
/// image, which is where the shaders read V 0; cleared to nothing without them. Counted on `owner` as "Textures". Its id
/// is its place in the table. error.TextureTooLarge for a side the GPU can't have, error.OutOfTextureSlots for a full
/// table
pub fn Register(self: *VulkanTextures, memory: *VulkanMemory, pixels: ?*const anyopaque, width: usize, height: usize, owner: GPUCounts.Owner) !u32 {
    const zone = Tracy.ZoneInit("VulkanTextures::Register", @src());
    defer zone.Deinit();
    if (width > self.mMaxSide or height > self.mMaxSide) {
        std.log.err("Vulkan: a texture {d}x{d} is bigger than this GPU's biggest side, {d}", .{ width, height, self.mMaxSide });
        return error.TextureTooLarge;
    }
    const w: u32 = @intCast(@max(width, 1));
    const h: u32 = @intCast(@max(height, 1));
    //room for everything that can't fail later
    try self.mTextures.ensureTotalCapacity(self.mCPU, self.mSlots.mNext + 1);
    try self.ReservePending();

    var texture = try self.MakeImage(memory, w, h, .Texture, owner, "Textures");
    errdefer self.FreeImage(memory, &texture);
    if (pixels != null and width > 0 and height > 0) {
        const given = pixels.?;
        const staging = try memory.Upload(@as(u64, w) * h * 4);
        @memcpy(staging.Bytes(), @as([*]const u8, @ptrCast(given))[0..staging.Size]);
        self.mPending.appendAssumeCapacity(.{ .Upload = .{ .Image = texture.Image, .Buffer = staging.Buffer, .Offset = staging.Offset, .Width = w, .Height = h } });
    } else {
        self.mPending.appendAssumeCapacity(.{ .ClearTexture = texture.Image });
    }

    while (self.mTextures.items.len <= texture.Slot) self.mTextures.appendAssumeCapacity(.none);
    self.mTextures.items[texture.Slot] = texture;
    return texture.Slot;
}

/// Lets go of texture `id`: its image, memory and place go once the GPU is done with every frame that might read them.
/// An id that isn't a texture's is logged
pub fn Unregister(self: *VulkanTextures, memory: *VulkanMemory, id: u32) void {
    if (id >= self.mTextures.items.len or !self.mTextures.items[id].IsMade()) {
        std.log.err("Vulkan: texture {d} was unregistered, but there is no texture with that id", .{id});
        return;
    }
    self.FreeImage(memory, &self.mTextures.items[id]);
}

/// How many bytes of video memory texture `id` takes, 0 for an id that isn't a texture's
pub fn TextureBytes(self: *const VulkanTextures, id: u32) u64 {
    if (id >= self.mTextures.items.len) return 0;
    return self.mTextures.items[id].Block.Size;
}

//==================================images in the table==================================

/// An image `width` by `height` of `kind`, its memory from GPU Keep counted on `owner` as `name`, with a place in the
/// table. Its first setting up on the GPU waits for the frame's next commands (Flush); a texture's upload is the
/// caller's to add
pub fn MakeImage(self: *VulkanTextures, memory: *VulkanMemory, width: u32, height: u32, kind: ImageKind, owner: GPUCounts.Owner, name: [:0]const u8) !TableImage {
    const device = self.mDevice;
    const slot = self.mSlots.Take() orelse {
        std.log.err("Vulkan: the texture table's {d} places are all taken", .{self.mSlots.mCount});
        return error.OutOfTextureSlots;
    };
    //never written, so nothing can be reading it, but it goes back the one way places do
    errdefer self.mSlots.Free(slot, memory.mNextSubmit) catch {};
    if (kind == .Target) try self.ReservePending();

    const image_info = c.VkImageCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = c.VK_IMAGE_TYPE_2D,
        .format = FORMAT,
        .extent = .{ .width = width, .height = height, .depth = 1 },
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = c.VK_SAMPLE_COUNT_1_BIT,
        .tiling = c.VK_IMAGE_TILING_OPTIMAL,
        .usage = switch (kind) {
            .Texture => c.VK_IMAGE_USAGE_SAMPLED_BIT | c.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            .Target => c.VK_IMAGE_USAGE_STORAGE_BIT | c.VK_IMAGE_USAGE_SAMPLED_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | c.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
        },
        .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
    };
    var image: c.VkImage = null;
    try Vk.Check(device.mFns.vkCreateImage(device.mDevice, &image_info, null, &image), "making an image");
    errdefer device.mFns.vkDestroyImage(device.mDevice, image, null);
    device.SetName(c.VK_OBJECT_TYPE_IMAGE, image, name);

    var block = try memory.AllocImage(image, owner, name);
    errdefer block.Free();

    const view_info = c.VkImageViewCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
        .format = FORMAT,
        .subresourceRange = WholeImage(),
    };
    var view: c.VkImageView = null;
    try Vk.Check(device.mFns.vkCreateImageView(device.mDevice, &view_info, null, &view), "making an image's view");
    device.SetName(c.VK_OBJECT_TYPE_IMAGE_VIEW, view, name);

    const image_write = c.VkDescriptorImageInfo{
        .sampler = self.mSampler,
        .imageView = view,
        .imageLayout = switch (kind) {
            .Texture => TEXTURE_LAYOUT,
            .Target => c.VK_IMAGE_LAYOUT_GENERAL,
        },
    };
    const write = c.VkWriteDescriptorSet{
        .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
        .dstSet = self.mSet,
        .dstBinding = 0,
        .dstArrayElement = slot,
        .descriptorCount = 1,
        .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
        .pImageInfo = &image_write,
    };
    device.mFns.vkUpdateDescriptorSets(device.mDevice, 1, &write, 0, null);

    if (kind == .Target) self.mPending.appendAssumeCapacity(.{ .NewTarget = image });
    return .{ .Image = image, .View = view, .Block = block, .Slot = slot, .Width = width, .Height = height };
}

/// Lets go of `table_image` once the GPU is done with every frame that might read it, and empties it. Its setting up
/// not yet recorded still is, in the same submit the image waits for: a render filled before it was freed may read it
pub fn FreeImage(self: *VulkanTextures, memory: *VulkanMemory, table_image: *TableImage) void {
    if (!table_image.IsMade()) return;
    memory.Later(.{ .View = table_image.View });
    memory.Later(.{ .Image = table_image.Image });
    table_image.Block.Free();
    self.mSlots.Free(table_image.Slot, memory.mNextSubmit) catch {
        //out of memory for the waiting list: the place is never handed out again, rather than rewritten too soon
        std.log.err("Vulkan: no memory to put texture table place {d} on its waiting list, so it is left unused", .{table_image.Slot});
    };
    table_image.* = .none;
}

/// The places whose frames the GPU has finished (the timeline reads `done`) can be handed out again
pub fn Collect(self: *VulkanTextures, done: u64) void {
    self.mSlots.Collect(done);
}

/// Room for one more pending image and its barrier, so adding it can't fail
fn ReservePending(self: *VulkanTextures) !void {
    try self.mPending.ensureUnusedCapacity(self.mCPU, 1);
    try self.mBarriers.ensureTotalCapacity(self.mCPU, self.mPending.items.len + 1);
}

//==================================recording==================================

/// Whether new images wait for Flush
pub fn HasPending(self: *const VulkanTextures) bool {
    return self.mPending.items.len != 0;
}

/// Records what new images need done before anything reads them: uploads copied in, first clears, layouts. Called
/// before anything else a frame records, from the frame's command buffer `cmd`
pub fn Flush(self: *VulkanTextures, cmd: c.VkCommandBuffer) void {
    if (self.mPending.items.len == 0) return;
    const zone = Tracy.ZoneInit("VulkanTextures::Flush", @src());
    defer zone.Deinit();
    const device = self.mDevice;
    const barriers = self.mBarriers.allocatedSlice()[0..self.mPending.items.len];

    //into a layout to be written: what they held before doesn't matter
    for (self.mPending.items, barriers) |pending, *barrier| {
        barrier.* = ImageBarrier(pending.Image(), .{
            .srcStageMask = c.VK_PIPELINE_STAGE_2_NONE,
            .srcAccessMask = 0,
            .dstStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
            .dstAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .oldLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = if (pending == .NewTarget) c.VK_IMAGE_LAYOUT_GENERAL else c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        });
    }
    PipelineBarrier(device, cmd, barriers);

    const nothing = c.VkClearColorValue{ .float32 = .{ 0, 0, 0, 0 } };
    const range = WholeImage();
    for (self.mPending.items) |pending| switch (pending) {
        .Upload => |upload| {
            const region = c.VkBufferImageCopy{
                .bufferOffset = upload.Offset,
                .imageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .mipLevel = 0, .baseArrayLayer = 0, .layerCount = 1 },
                .imageExtent = .{ .width = upload.Width, .height = upload.Height, .depth = 1 },
            };
            device.mFns.vkCmdCopyBufferToImage(cmd, upload.Buffer, upload.Image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
        },
        .ClearTexture => |image| device.mFns.vkCmdClearColorImage(cmd, image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &nothing, 1, &range),
        .NewTarget => |image| device.mFns.vkCmdClearColorImage(cmd, image, c.VK_IMAGE_LAYOUT_GENERAL, &nothing, 1, &range),
    };

    //textures into the layout they are read in; targets stay in GENERAL, drawn into, read, copied and cleared there
    for (self.mPending.items, barriers) |pending, *barrier| {
        barrier.* = if (pending == .NewTarget) ImageBarrier(pending.Image(), .{
            .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
            .srcAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .dstStageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT | c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
            .dstAccessMask = c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT | c.VK_ACCESS_2_SHADER_STORAGE_READ_BIT | c.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT | c.VK_ACCESS_2_TRANSFER_READ_BIT | c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .oldLayout = c.VK_IMAGE_LAYOUT_GENERAL,
            .newLayout = c.VK_IMAGE_LAYOUT_GENERAL,
        }) else ImageBarrier(pending.Image(), .{
            .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
            .srcAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .dstStageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT,
            .dstAccessMask = c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT,
            .oldLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .newLayout = TEXTURE_LAYOUT,
        });
    }
    PipelineBarrier(device, cmd, barriers);
    self.mPending.clearRetainingCapacity();
}

/// A render showing its own target reads `copy` instead, copied from `source` at the start of the render
/// (RecordShownCopies)
pub fn AddShownCopy(self: *VulkanTextures, source: TableImage, copy: TableImage) !void {
    try self.mShownCopies.append(self.mCPU, .{ .Source = source.Image, .Copy = copy.Image, .Width = source.Width, .Height = source.Height });
}

/// Records the render being filled's shown copies, before it draws anything: each target's picture as it was last drawn,
/// into the copy the render reads. Every target stays in GENERAL, so plain memory barriers order them: the copy after
/// whatever wrote the target, the render's reads and its drawing into the target after the copy
pub fn RecordShownCopies(self: *VulkanTextures, cmd: c.VkCommandBuffer) void {
    if (self.mShownCopies.items.len == 0) return;
    const device = self.mDevice;
    MemoryBarrier(device, cmd, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
        .srcStageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT | c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .srcAccessMask = c.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT | c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .dstStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .dstAccessMask = c.VK_ACCESS_2_TRANSFER_READ_BIT | c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
    });
    for (self.mShownCopies.items) |shown| {
        const layers = c.VkImageSubresourceLayers{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .mipLevel = 0, .baseArrayLayer = 0, .layerCount = 1 };
        const region = c.VkImageCopy{
            .srcSubresource = layers,
            .dstSubresource = layers,
            .extent = .{ .width = shown.Width, .height = shown.Height, .depth = 1 },
        };
        device.mFns.vkCmdCopyImage(cmd, shown.Source, c.VK_IMAGE_LAYOUT_GENERAL, shown.Copy, c.VK_IMAGE_LAYOUT_GENERAL, 1, &region);
    }
    MemoryBarrier(device, cmd, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
        .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .srcAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .dstStageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT | c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .dstAccessMask = c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT | c.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT | c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
    });
    self.mShownCopies.clearRetainingCapacity();
}

/// Forgets shown copies no render recorded (one that stopped before its Draw or Clear), so none is ever recorded in a
/// later frame, when the images it names may be gone
pub fn DropShownCopies(self: *VulkanTextures) void {
    self.mShownCopies.clearRetainingCapacity();
}

/// The stages, accesses and layouts of one image barrier
pub const BarrierInfo = struct {
    srcStageMask: c.VkPipelineStageFlags2,
    srcAccessMask: c.VkAccessFlags2,
    dstStageMask: c.VkPipelineStageFlags2,
    dstAccessMask: c.VkAccessFlags2,
    oldLayout: c.VkImageLayout,
    newLayout: c.VkImageLayout,
};

/// A barrier over all of `image` (one colour level and layer), moving it between layouts
pub fn ImageBarrier(image: c.VkImage, info: BarrierInfo) c.VkImageMemoryBarrier2 {
    return .{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
        .srcStageMask = info.srcStageMask,
        .srcAccessMask = info.srcAccessMask,
        .dstStageMask = info.dstStageMask,
        .dstAccessMask = info.dstAccessMask,
        .oldLayout = info.oldLayout,
        .newLayout = info.newLayout,
        .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresourceRange = WholeImage(),
    };
}

/// Records `barriers`, all at once
pub fn PipelineBarrier(device: *const VulkanDevice, cmd: c.VkCommandBuffer, barriers: []const c.VkImageMemoryBarrier2) void {
    const dependency = c.VkDependencyInfo{
        .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .imageMemoryBarrierCount = @intCast(barriers.len),
        .pImageMemoryBarriers = barriers.ptr,
    };
    device.mFns.vkCmdPipelineBarrier2(cmd, &dependency);
}

/// Records one memory barrier: over every buffer and image, for ones that stay in their layout
pub fn MemoryBarrier(device: *const VulkanDevice, cmd: c.VkCommandBuffer, barrier: c.VkMemoryBarrier2) void {
    const dependency = c.VkDependencyInfo{
        .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .memoryBarrierCount = 1,
        .pMemoryBarriers = &barrier,
    };
    device.mFns.vkCmdPipelineBarrier2(cmd, &dependency);
}

pub fn WholeImage() c.VkImageSubresourceRange {
    return .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .baseMipLevel = 0, .levelCount = 1, .baseArrayLayer = 0, .layerCount = 1 };
}
