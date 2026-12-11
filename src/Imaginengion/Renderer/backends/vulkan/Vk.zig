//! Vulkan for the Vulkan backend: the C names, and the functions the backend calls, in tables the driver fills in. No
//! vulkan-1.lib is linked (sdl3.h includes vulkan.h with VK_NO_PROTOTYPES): SDL loads the Vulkan library and hands out
//! vkGetInstanceProcAddr, and every other function comes from it or from vkGetDeviceProcAddr, by name. A table is a
//! struct with one field per name, typed as the header's PFN_ pointer for it, so a call reads like the C one:
//! `device.mFns.vkDeviceWaitIdle(device.mDevice)`
const std = @import("std");

pub const c = @import("../../../Core/CImports.zig").sdl;

/// The functions there before an instance: making one, and asking what it can have
pub const LOADER_FNS = [_][]const u8{
    "vkEnumerateInstanceVersion",
    "vkEnumerateInstanceExtensionProperties",
    "vkEnumerateInstanceLayerProperties",
    "vkCreateInstance",
};

/// An instance's functions: its GPUs, their window surface support, and making a device
pub const INSTANCE_FNS = [_][]const u8{
    "vkDestroyInstance",
    "vkEnumeratePhysicalDevices",
    "vkGetPhysicalDeviceProperties",
    "vkGetPhysicalDeviceProperties2",
    "vkGetPhysicalDeviceMemoryProperties",
    "vkGetPhysicalDeviceMemoryProperties2",
    "vkGetPhysicalDeviceFeatures2",
    "vkGetPhysicalDeviceQueueFamilyProperties",
    "vkEnumerateDeviceExtensionProperties",
    "vkGetPhysicalDeviceSurfaceSupportKHR",
    "vkGetPhysicalDeviceSurfaceCapabilitiesKHR",
    "vkGetPhysicalDeviceSurfaceFormatsKHR",
    "vkGetPhysicalDeviceSurfacePresentModesKHR",
    "vkDestroySurfaceKHR",
    "vkCreateDevice",
    "vkGetDeviceProcAddr",
};

/// VK_EXT_debug_utils, an instance's in a debug run that has it: validation messages and debug names
pub const DEBUG_FNS = [_][]const u8{
    "vkCreateDebugUtilsMessengerEXT",
    "vkDestroyDebugUtilsMessengerEXT",
    "vkSetDebugUtilsObjectNameEXT",
    "vkCmdBeginDebugUtilsLabelEXT",
    "vkCmdEndDebugUtilsLabelEXT",
};

/// A device's functions
pub const DEVICE_FNS = [_][]const u8{
    "vkDestroyDevice",
    "vkGetDeviceQueue",
    "vkDeviceWaitIdle",
    "vkCreateSwapchainKHR",
    "vkDestroySwapchainKHR",
    "vkGetSwapchainImagesKHR",
    "vkAcquireNextImageKHR",
    "vkQueuePresentKHR",
    "vkCreateSemaphore",
    "vkDestroySemaphore",
    "vkGetSemaphoreCounterValue",
    "vkCreateCommandPool",
    "vkDestroyCommandPool",
    "vkResetCommandPool",
    "vkAllocateCommandBuffers",
    "vkBeginCommandBuffer",
    "vkEndCommandBuffer",
    "vkQueueSubmit2",
    "vkCmdPipelineBarrier2",
    "vkCmdClearColorImage",
    //GPU memory (VulkanMemory)
    "vkAllocateMemory",
    "vkFreeMemory",
    "vkMapMemory",
    "vkCreateBuffer",
    "vkDestroyBuffer",
    "vkGetBufferMemoryRequirements",
    "vkBindBufferMemory",
    "vkCreateImage",
    "vkDestroyImage",
    "vkGetImageMemoryRequirements",
    "vkBindImageMemory",
    "vkCreateImageView",
    "vkDestroyImageView",
    //the bindless texture table and uploads (VulkanTextures)
    "vkCreateSampler",
    "vkDestroySampler",
    "vkCreateDescriptorSetLayout",
    "vkDestroyDescriptorSetLayout",
    "vkCreateDescriptorPool",
    "vkDestroyDescriptorPool",
    "vkAllocateDescriptorSets",
    "vkUpdateDescriptorSets",
    "vkCmdCopyBufferToImage",
    "vkCmdCopyImage",
    //drawing: the kernels' pipelines, their per-frame sets, dispatches, and the window's picture
    "vkCreateShaderModule",
    "vkDestroyShaderModule",
    "vkCreatePipelineLayout",
    "vkDestroyPipelineLayout",
    "vkCreateComputePipelines",
    "vkDestroyPipeline",
    "vkResetDescriptorPool",
    "vkCmdBindPipeline",
    "vkCmdBindDescriptorSets",
    "vkCmdDispatch",
    "vkCmdDispatchIndirect",
    "vkCmdUpdateBuffer",
    "vkCmdBlitImage",
    "vkCreateQueryPool",
    "vkDestroyQueryPool",
    "vkCmdResetQueryPool",
    "vkCmdWriteTimestamp2",
    "vkGetQueryPoolResults",
};

pub const LoaderFns = Table(&LOADER_FNS);
pub const InstanceFns = Table(&INSTANCE_FNS);
pub const DebugFns = Table(&DEBUG_FNS);
pub const DeviceFns = Table(&DEVICE_FNS);

/// A struct with a field for each of `names`, of the function pointer type vulkan.h gives it (PFN_<name>)
fn Table(comptime names: []const []const u8) type {
    var types: [names.len]type = undefined;
    for (names, &types) |name, *T| T.* = @typeInfo(@field(c, "PFN_" ++ name)).optional.child;
    return @Struct(.auto, null, names, &types, &@splat(.{}));
}

/// Fills a table: `names` are its fields, each asked of `getter` (vkGetInstanceProcAddr or vkGetDeviceProcAddr) for
/// `handle`. error.VulkanFunctionMissing, logged with its name, for one the driver doesn't have
pub fn Load(comptime T: type, comptime names: []const []const u8, getter: anytype, handle: anytype) !T {
    var table: T = undefined;
    inline for (names) |name| {
        const found = getter(handle, (name ++ "\x00").ptr) orelse {
            std.log.err("Vulkan: the driver has no {s}", .{name});
            return error.VulkanFunctionMissing;
        };
        @field(table, name) = @ptrCast(found);
    }
    return table;
}

/// A VkResult that isn't success as an error, logged with `what` was being done. A positive result (VK_SUBOPTIMAL_KHR,
/// VK_NOT_READY...) isn't an error: callers that care about one read the result themselves
pub fn Check(result: c.VkResult, comptime what: []const u8) !void {
    if (result >= 0) return;
    std.log.err("Vulkan: {s} failed: {s} ({d})", .{ what, ResultName(result), result });
    return switch (result) {
        c.VK_ERROR_OUT_OF_HOST_MEMORY => error.OutOfMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => error.OutOfVideoMemory,
        c.VK_ERROR_DEVICE_LOST => error.VulkanDeviceLost,
        c.VK_ERROR_SURFACE_LOST_KHR => error.VulkanSurfaceLost,
        else => error.VulkanFailed,
    };
}

/// The names of the results worth telling apart in a log
pub fn ResultName(result: c.VkResult) []const u8 {
    return switch (result) {
        c.VK_SUCCESS => "VK_SUCCESS",
        c.VK_NOT_READY => "VK_NOT_READY",
        c.VK_TIMEOUT => "VK_TIMEOUT",
        c.VK_SUBOPTIMAL_KHR => "VK_SUBOPTIMAL_KHR",
        c.VK_ERROR_OUT_OF_HOST_MEMORY => "VK_ERROR_OUT_OF_HOST_MEMORY",
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => "VK_ERROR_OUT_OF_DEVICE_MEMORY",
        c.VK_ERROR_INITIALIZATION_FAILED => "VK_ERROR_INITIALIZATION_FAILED",
        c.VK_ERROR_DEVICE_LOST => "VK_ERROR_DEVICE_LOST",
        c.VK_ERROR_LAYER_NOT_PRESENT => "VK_ERROR_LAYER_NOT_PRESENT",
        c.VK_ERROR_EXTENSION_NOT_PRESENT => "VK_ERROR_EXTENSION_NOT_PRESENT",
        c.VK_ERROR_FEATURE_NOT_PRESENT => "VK_ERROR_FEATURE_NOT_PRESENT",
        c.VK_ERROR_INCOMPATIBLE_DRIVER => "VK_ERROR_INCOMPATIBLE_DRIVER",
        c.VK_ERROR_SURFACE_LOST_KHR => "VK_ERROR_SURFACE_LOST_KHR",
        c.VK_ERROR_NATIVE_WINDOW_IN_USE_KHR => "VK_ERROR_NATIVE_WINDOW_IN_USE_KHR",
        c.VK_ERROR_OUT_OF_DATE_KHR => "VK_ERROR_OUT_OF_DATE_KHR",
        else => "another result",
    };
}

/// A C string held in a fixed array (deviceName, extensionName, layerName), given by pointer, as a slice of it
pub fn Name(array: anytype) []const u8 {
    return std.mem.sliceTo(array, 0);
}
