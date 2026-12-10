//! A render target on the Vulkan backend (Backend.Target): an RGBA8 image in GPU Keep memory (VulkanMemory), counted on
//! its owner as "Render target", made again at each new size. Nothing draws into it or shows it yet (step 5).
//! The image is made by the first Init or Resize with a usable size, never by making the struct (`empty`), so a script,
//! which carries its own copy of the engine code it calls and none of the GPU, can make the component holding one
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const VulkanBackend = @import("VulkanBackend.zig");
const VulkanMemory = @import("VulkanMemory.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanTarget = @This();

pub const empty: VulkanTarget = .{};

/// What SDL_GPU's targets are, read and written as storage by the kernels
const FORMAT = c.VK_FORMAT_R8G8B8A8_UNORM;

mImage: c.VkImage = null,
mView: c.VkImageView = null,
mBlock: VulkanMemory.KeepBlk = .empty,
mWidth: usize = 0,
mHeight: usize = 0,
/// who its GPU memory is for (GPUCounts.Owner), given by Init and Resize
mOwner: GPUCounts.Owner = GPUCounts.ENGINE,

pub fn Init(self: *VulkanTarget, engine_context: *EngineContext, owner: GPUCounts.Owner, width: usize, height: usize) !void {
    self.mWidth = width;
    self.mHeight = height;
    self.mOwner = owner;
    if (width > 0 and height > 0) try self.Create(engine_context);
}

pub fn Deinit(self: *VulkanTarget, engine_context: *EngineContext) void {
    self.Destroy(engine_context);
    self.* = .{};
}

/// `owner` is who the image is for (GPUCounts.Owner): the world of the player it draws
pub fn Resize(self: *VulkanTarget, engine_context: *EngineContext, owner: GPUCounts.Owner, width: usize, height: usize) !void {
    if (width < 1 or height < 1 or width > 8192 or height > 8192 or (width == self.mWidth and height == self.mHeight)) return;
    self.mWidth = width;
    self.mHeight = height;
    self.mOwner = owner;
    try self.Invalidate(engine_context);
}

/// Makes the image again at its size: the old one goes once the GPU is done with it
pub fn Invalidate(self: *VulkanTarget, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("VulkanTarget::Invalidate", @src());
    defer zone.Deinit();

    self.Destroy(engine_context);
    try self.Create(engine_context);
}

/// False until the first Init or Resize with a usable size makes its image
pub fn IsCreated(self: VulkanTarget) bool {
    return self.mImage != null;
}

pub fn GetWidth(self: VulkanTarget) usize {
    return self.mWidth;
}

pub fn GetHeight(self: VulkanTarget) usize {
    return self.mHeight;
}

/// Who its GPU memory is for (GPUCounts.Owner): the world of the player it draws
pub fn GetOwner(self: VulkanTarget) GPUCounts.Owner {
    return self.mOwner;
}

fn Create(self: *VulkanTarget, engine_context: *EngineContext) !void {
    const backend = VulkanBackend.Of(engine_context);
    const device = &backend.mDevice;
    const image_info = c.VkImageCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = c.VK_IMAGE_TYPE_2D,
        .format = FORMAT,
        .extent = .{ .width = @intCast(self.mWidth), .height = @intCast(self.mHeight), .depth = 1 },
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = c.VK_SAMPLE_COUNT_1_BIT,
        .tiling = c.VK_IMAGE_TILING_OPTIMAL,
        //drawn by the kernels, sampled when a quad shows it, copied to the window, cleared
        .usage = c.VK_IMAGE_USAGE_STORAGE_BIT | c.VK_IMAGE_USAGE_SAMPLED_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | c.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
        .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
    };
    var image: c.VkImage = null;
    try Vk.Check(device.mFns.vkCreateImage(device.mDevice, &image_info, null, &image), "making a render target");
    errdefer device.mFns.vkDestroyImage(device.mDevice, image, null);
    device.SetName(c.VK_OBJECT_TYPE_IMAGE, image, "Render target");

    var block = try backend.mMemory.AllocImage(image, self.mOwner, "Render target");
    errdefer block.Free();

    const view_info = c.VkImageViewCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
        .format = FORMAT,
        .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .baseMipLevel = 0, .levelCount = 1, .baseArrayLayer = 0, .layerCount = 1 },
    };
    var view: c.VkImageView = null;
    try Vk.Check(device.mFns.vkCreateImageView(device.mDevice, &view_info, null, &view), "making a render target's view");
    device.SetName(c.VK_OBJECT_TYPE_IMAGE_VIEW, view, "Render target");

    self.mImage = image;
    self.mView = view;
    self.mBlock = block;
}

/// The image, its view and its memory go once the GPU is done with them
fn Destroy(self: *VulkanTarget, engine_context: *EngineContext) void {
    if (self.mImage == null) return;
    const memory = &VulkanBackend.Of(engine_context).mMemory;
    memory.Later(.{ .View = self.mView });
    memory.Later(.{ .Image = self.mImage });
    self.mBlock.Free();
    self.mImage = null;
    self.mView = null;
}
