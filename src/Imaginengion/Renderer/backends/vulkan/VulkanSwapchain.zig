//! The window's images (the swapchain): made at the window's pixel size, and made again (Remake) when that changes, when
//! the window says they no longer fit (Stale), or when vsync is switched. A remake waits for the GPU to finish first, so
//! nothing it lets go of is still in use: rare enough (a resize, a vsync switch) that waiting is fine.
//! Each image has its own "rendered" semaphore, which the frame drawing into it signals and its present waits on. Per
//! image, not per frame: a present signals nothing when it's done, so a frame's semaphore could still be waited on by
//! an earlier present when the frame comes round again, but an image's can't once that image is acquired again
const std = @import("std");
const Tracy = @import("../../../Core/Tracy.zig");
const PresentMode = @import("../../Backend.zig").PresentMode;
const VulkanDevice = @import("VulkanDevice.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanSwapchain = @This();

/// The most images a swapchain can have here. Drivers give 2 to 4
pub const MAX_IMAGES = 8;

/// A window size in pixels
pub const Size = struct {
    Width: u32,
    Height: u32,

    pub fn eql(a: Size, b: Size) bool {
        return a.Width == b.Width and a.Height == b.Height;
    }
};

mSwapchain: c.VkSwapchainKHR = null,
mFormat: c.VkSurfaceFormatKHR = .{},
/// The images' size, and the window size they were made for (they differ only if the surface says so)
mExtent: c.VkExtent2D = .{},
mMadeFor: Size = .{ .Width = 0, .Height = 0 },
mImages: [MAX_IMAGES]c.VkImage = @splat(null),
mRendered: [MAX_IMAGES]c.VkSemaphore = @splat(null),
mImageCount: u32 = 0,
mMode: PresentMode = .VSync,
/// An acquire or present said the images no longer fit the window: they are made again before the next acquire
mStale: bool = false,

/// Makes the first swapchain, with vsync, for a window `size` pixels big
pub fn Init(self: *VulkanSwapchain, device: *VulkanDevice, size: Size) !void {
    var formats: [64]c.VkSurfaceFormatKHR = undefined;
    var format_count: u32 = formats.len;
    try Vk.Check(device.mInstanceFns.vkGetPhysicalDeviceSurfaceFormatsKHR(device.mPhysical, device.mSurface, &format_count, &formats), "listing window formats");
    //the GPU pick checked there is one
    self.mFormat = ChooseFormat(formats[0..format_count]).?;
    try self.Make(device, size);
}

pub fn Deinit(self: *VulkanSwapchain, device: *VulkanDevice) void {
    for (&self.mRendered) |*semaphore| {
        if (semaphore.* != null) device.mFns.vkDestroySemaphore(device.mDevice, semaphore.*, null);
    }
    if (self.mSwapchain != null) device.mFns.vkDestroySwapchainKHR(device.mDevice, self.mSwapchain, null);
    self.* = .{};
}

/// Whether the images have to be made again before one is acquired for a window `size` pixels big
pub fn NeedsRemake(self: VulkanSwapchain, size: Size) bool {
    return self.mStale or self.mSwapchain == null or !self.mMadeFor.eql(size);
}

/// Waits for the GPU, then makes the images again for a window `size` pixels big
pub fn Remake(self: *VulkanSwapchain, device: *VulkanDevice, size: Size) !void {
    const zone = Tracy.ZoneInit("VulkanSwapchain::Remake", @src());
    defer zone.Deinit();
    device.WaitIdle();
    try self.Make(device, size);
}

/// Switches vsync on or off, making the images again. False, and nothing changes, when the window can't have `mode`
pub fn SetMode(self: *VulkanSwapchain, device: *VulkanDevice, mode: PresentMode, size: Size) !bool {
    if (mode == self.mMode) return true;
    var modes: [16]c.VkPresentModeKHR = undefined;
    var mode_count: u32 = modes.len;
    try Vk.Check(device.mInstanceFns.vkGetPhysicalDeviceSurfacePresentModesKHR(device.mPhysical, device.mSurface, &mode_count, &modes), "listing present modes");
    if (std.mem.indexOfScalar(c.VkPresentModeKHR, modes[0..mode_count], VkMode(mode)) == null) return false;
    self.mMode = mode;
    try self.Remake(device, size);
    return true;
}

/// Makes the images for a window `size` pixels big, replacing the ones there are. Only once the GPU is done with them
fn Make(self: *VulkanSwapchain, device: *VulkanDevice, size: Size) !void {
    var caps: c.VkSurfaceCapabilitiesKHR = undefined;
    try Vk.Check(device.mInstanceFns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(device.mPhysical, device.mSurface, &caps), "asking what the window can do");
    const extent = ChooseExtent(caps, size);
    //a window with no area (minimized part way) has no images to make: the next frame tries again
    if (extent.width == 0 or extent.height == 0) {
        self.mStale = true;
        return;
    }

    const old = self.mSwapchain;
    const create_info = c.VkSwapchainCreateInfoKHR{
        .sType = c.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
        .surface = device.mSurface,
        .minImageCount = ChooseImageCount(caps),
        .imageFormat = self.mFormat.format,
        .imageColorSpace = self.mFormat.colorSpace,
        .imageExtent = extent,
        .imageArrayLayers = 1,
        //cleared into, and the render target blitted into it (VulkanBackend.Present)
        .imageUsage = c.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
        .imageSharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
        .preTransform = caps.currentTransform,
        .compositeAlpha = ChooseAlpha(caps.supportedCompositeAlpha),
        .presentMode = VkMode(self.mMode),
        .clipped = c.VK_TRUE,
        .oldSwapchain = old,
    };
    //the old one is retired by this even when it fails, so it's let go of either way, and the next frame tries again
    var swapchain: c.VkSwapchainKHR = null;
    const result = device.mFns.vkCreateSwapchainKHR(device.mDevice, &create_info, null, &swapchain);
    if (old != null) device.mFns.vkDestroySwapchainKHR(device.mDevice, old, null);
    self.mSwapchain = null;
    self.mStale = true;
    try Vk.Check(result, "making the window's images");
    self.mSwapchain = swapchain;
    device.SetName(c.VK_OBJECT_TYPE_SWAPCHAIN_KHR, swapchain, "Window swapchain");

    var image_count: u32 = MAX_IMAGES;
    const images_result = device.mFns.vkGetSwapchainImagesKHR(device.mDevice, swapchain, &image_count, &self.mImages);
    if (images_result == c.VK_INCOMPLETE) return error.VulkanTooManyWindowImages;
    try Vk.Check(images_result, "getting the window's images");

    //one more image than before needs one more semaphore, made here; fewer leaves the spare ones for a later remake
    for (self.mRendered[0..image_count]) |*semaphore| {
        if (semaphore.* != null) continue;
        const semaphore_info = c.VkSemaphoreCreateInfo{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        try Vk.Check(device.mFns.vkCreateSemaphore(device.mDevice, &semaphore_info, null, semaphore), "making a window image's semaphore");
        device.SetName(c.VK_OBJECT_TYPE_SEMAPHORE, semaphore.*, "Window image rendered");
    }

    self.mImageCount = image_count;
    self.mExtent = extent;
    self.mMadeFor = size;
    self.mStale = false;
    std.log.info("Vulkan: window images {d}x{d}, {d} of them, {s}", .{ extent.width, extent.height, image_count, @tagName(self.mMode) });
}

/// B8G8R8A8_UNORM in sRGB colour space (what the old SDL_GPU backend's SDR windows were), or else R8G8B8A8_UNORM. Null
/// for neither
pub fn ChooseFormat(formats: []const c.VkSurfaceFormatKHR) ?c.VkSurfaceFormatKHR {
    for ([_]c.VkFormat{ c.VK_FORMAT_B8G8R8A8_UNORM, c.VK_FORMAT_R8G8B8A8_UNORM }) |wanted| {
        for (formats) |format| {
            if (format.format == wanted and format.colorSpace == c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) return format;
        }
    }
    return null;
}

/// One more image than the window needs least, so a frame can wait on the screen without holding the loop up; within
/// what the window allows, and MAX_IMAGES
pub fn ChooseImageCount(caps: c.VkSurfaceCapabilitiesKHR) u32 {
    var count = caps.minImageCount + 1;
    if (caps.maxImageCount != 0) count = @min(count, caps.maxImageCount);
    count = @min(count, MAX_IMAGES);
    return @max(count, caps.minImageCount);
}

/// The window's own size when the surface says it (always on Windows); when it leaves it open (0xFFFFFFFF), the window
/// size in pixels, kept within what the surface allows
pub fn ChooseExtent(caps: c.VkSurfaceCapabilitiesKHR, size: Size) c.VkExtent2D {
    if (caps.currentExtent.width != std.math.maxInt(u32)) return caps.currentExtent;
    return .{
        .width = std.math.clamp(size.Width, caps.minImageExtent.width, caps.maxImageExtent.width),
        .height = std.math.clamp(size.Height, caps.minImageExtent.height, caps.maxImageExtent.height),
    };
}

/// Opaque when the window allows it, otherwise the first way it does
fn ChooseAlpha(supported: c.VkCompositeAlphaFlagsKHR) c.VkCompositeAlphaFlagBitsKHR {
    if (supported & c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR != 0) return c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
    var bit: u5 = 0;
    while (bit < 31) : (bit += 1) {
        if (supported & (@as(u32, 1) << bit) != 0) return @intCast(@as(u32, 1) << bit);
    }
    return c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
}

/// VSync waits for the screen (FIFO, which every window has), Off doesn't (IMMEDIATE), as the old SDL_GPU backend's did
pub fn VkMode(mode: PresentMode) c.VkPresentModeKHR {
    return switch (mode) {
        .VSync => c.VK_PRESENT_MODE_FIFO_KHR,
        .Off => c.VK_PRESENT_MODE_IMMEDIATE_KHR,
    };
}
