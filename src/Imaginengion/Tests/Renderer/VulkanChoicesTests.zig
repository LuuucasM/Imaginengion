//! The Vulkan backend's choices that need no GPU to check: which GPU it picks (VulkanDevice.Pick), and how it makes the
//! window's images (VulkanSwapchain: format, how many, what size, vsync). Run with `zig build test-engine`.
const std = @import("std");

const VulkanDevice = @import("../../Renderer/backends/vulkan/VulkanDevice.zig");
const VulkanSwapchain = @import("../../Renderer/backends/vulkan/VulkanSwapchain.zig");
const c = @import("../../Renderer/backends/vulkan/Vk.zig").c;

const DISCRETE = c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU;
const INTEGRATED = c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU;
const CPU = c.VK_PHYSICAL_DEVICE_TYPE_CPU;

test "the pick takes a discrete GPU over an integrated one, wherever it is in the list" {
    const candidates = [_]VulkanDevice.Candidate{
        .{ .Type = INTEGRATED, .Missing = null },
        .{ .Type = CPU, .Missing = null },
        .{ .Type = DISCRETE, .Missing = null },
    };
    try std.testing.expectEqual(@as(?usize, 2), VulkanDevice.Pick(&candidates));
}

test "the pick passes over a GPU that can't run the engine, however good its kind" {
    const candidates = [_]VulkanDevice.Candidate{
        .{ .Type = DISCRETE, .Missing = "older than Vulkan 1.3" },
        .{ .Type = INTEGRATED, .Missing = null },
    };
    try std.testing.expectEqual(@as(?usize, 1), VulkanDevice.Pick(&candidates));
}

test "the pick takes the first of two equal GPUs, a software one when it's all there is, and none from nothing usable" {
    const two_same = [_]VulkanDevice.Candidate{
        .{ .Type = DISCRETE, .Missing = null },
        .{ .Type = DISCRETE, .Missing = null },
    };
    try std.testing.expectEqual(@as(?usize, 0), VulkanDevice.Pick(&two_same));

    const only_software = [_]VulkanDevice.Candidate{.{ .Type = CPU, .Missing = null }};
    try std.testing.expectEqual(@as(?usize, 0), VulkanDevice.Pick(&only_software));

    const none_usable = [_]VulkanDevice.Candidate{.{ .Type = DISCRETE, .Missing = "no VK_KHR_swapchain" }};
    try std.testing.expectEqual(@as(?usize, null), VulkanDevice.Pick(&none_usable));
    try std.testing.expectEqual(@as(?usize, null), VulkanDevice.Pick(&.{}));
}

fn Format(format: c.VkFormat, color_space: c.VkColorSpaceKHR) c.VkSurfaceFormatKHR {
    return .{ .format = format, .colorSpace = color_space };
}

test "window images are B8G8R8A8 in sRGB colour space when there is one, R8G8B8A8 when not, nothing else" {
    const SRGB = c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR;
    const both = [_]c.VkSurfaceFormatKHR{
        Format(c.VK_FORMAT_A2B10G10R10_UNORM_PACK32, SRGB),
        Format(c.VK_FORMAT_R8G8B8A8_UNORM, SRGB),
        Format(c.VK_FORMAT_B8G8R8A8_UNORM, SRGB),
    };
    try std.testing.expectEqual(@as(c.VkFormat, c.VK_FORMAT_B8G8R8A8_UNORM), VulkanSwapchain.ChooseFormat(&both).?.format);

    const rgba_only = [_]c.VkSurfaceFormatKHR{Format(c.VK_FORMAT_R8G8B8A8_UNORM, SRGB)};
    try std.testing.expectEqual(@as(c.VkFormat, c.VK_FORMAT_R8G8B8A8_UNORM), VulkanSwapchain.ChooseFormat(&rgba_only).?.format);

    //the right format in an HDR colour space doesn't count
    const hdr_only = [_]c.VkSurfaceFormatKHR{Format(c.VK_FORMAT_B8G8R8A8_UNORM, c.VK_COLOR_SPACE_HDR10_ST2084_EXT)};
    try std.testing.expectEqual(@as(?c.VkSurfaceFormatKHR, null), VulkanSwapchain.ChooseFormat(&hdr_only));
}

fn Caps(min_images: u32, max_images: u32) c.VkSurfaceCapabilitiesKHR {
    return .{ .minImageCount = min_images, .maxImageCount = max_images };
}

test "a swapchain has one image more than the window's least, within its most and MAX_IMAGES" {
    try std.testing.expectEqual(3, VulkanSwapchain.ChooseImageCount(Caps(2, 8)));
    //0 is no most
    try std.testing.expectEqual(4, VulkanSwapchain.ChooseImageCount(Caps(3, 0)));
    try std.testing.expectEqual(3, VulkanSwapchain.ChooseImageCount(Caps(3, 3)));
    try std.testing.expectEqual(VulkanSwapchain.MAX_IMAGES, VulkanSwapchain.ChooseImageCount(Caps(VulkanSwapchain.MAX_IMAGES, 0)));
}

test "the images are the window surface's size, or the window's own clamped when the surface leaves it open" {
    var caps = c.VkSurfaceCapabilitiesKHR{
        .currentExtent = .{ .width = 1280, .height = 720 },
        .minImageExtent = .{ .width = 1, .height = 1 },
        .maxImageExtent = .{ .width = 4096, .height = 4096 },
    };
    const extent = VulkanSwapchain.ChooseExtent(caps, .{ .Width = 1600, .Height = 900 });
    try std.testing.expectEqual(1280, extent.width);
    try std.testing.expectEqual(720, extent.height);

    caps.currentExtent = .{ .width = std.math.maxInt(u32), .height = std.math.maxInt(u32) };
    const open = VulkanSwapchain.ChooseExtent(caps, .{ .Width = 1600, .Height = 9000 });
    try std.testing.expectEqual(1600, open.width);
    try std.testing.expectEqual(4096, open.height);
}

test "vsync waits for the screen and every window has it; off doesn't wait" {
    try std.testing.expectEqual(@as(c.VkPresentModeKHR, c.VK_PRESENT_MODE_FIFO_KHR), VulkanSwapchain.VkMode(.VSync));
    try std.testing.expectEqual(@as(c.VkPresentModeKHR, c.VK_PRESENT_MODE_IMMEDIATE_KHR), VulkanSwapchain.VkMode(.Off));
}
