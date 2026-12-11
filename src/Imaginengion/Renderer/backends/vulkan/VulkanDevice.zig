//! The Vulkan backend's instance and device: SDL loads the Vulkan library and makes the window's surface, the rest is
//! plain Vulkan. One GPU is picked (Pick), and one queue of it does everything: compute, the copies and clears, and the
//! present. A debug run turns on the validation layer when the Vulkan SDK has one, and its messages go to the log
const std = @import("std");
const builtin = @import("builtin");
const Tracy = @import("../../../Core/Tracy.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanDevice = @This();

const VALIDATION_LAYER = "VK_LAYER_KHRONOS_validation";

/// What a GPU must be able to do, by the struct vulkan.h has it in. Today's shaders need the first ones (8/16 bit
/// integers, variable pointers), bindless textures the descriptor indexing ones (VulkanTextures: a table written while
/// earlier frames still run), the frames timeline semaphores and synchronization2. All are asked for at once, so a GPU that lacks one is turned away here, not later
const NEEDED_10 = [_][]const u8{"shaderInt16"};
const NEEDED_11 = [_][]const u8{ "variablePointersStorageBuffer", "variablePointers" };
const NEEDED_12 = [_][]const u8{
    "shaderInt8",
    "timelineSemaphore",
    "runtimeDescriptorArray",
    "shaderSampledImageArrayNonUniformIndexing",
    "descriptorBindingPartiallyBound",
    "descriptorBindingVariableDescriptorCount",
    "descriptorBindingSampledImageUpdateAfterBind",
    "descriptorBindingUpdateUnusedWhilePending",
};
const NEEDED_13 = [_][]const u8{"synchronization2"};

/// A GPU's features, chained the way vkGetPhysicalDeviceFeatures2 and vkCreateDevice read them. Points into itself once
/// Link is called, so it isn't moved after that
const Features = struct {
    V10: c.VkPhysicalDeviceFeatures2 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 },
    V11: c.VkPhysicalDeviceVulkan11Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES },
    V12: c.VkPhysicalDeviceVulkan12Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES },
    V13: c.VkPhysicalDeviceVulkan13Features = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES },

    fn Link(self: *Features) *c.VkPhysicalDeviceFeatures2 {
        self.V10.pNext = &self.V11;
        self.V11.pNext = &self.V12;
        self.V12.pNext = &self.V13;
        self.V13.pNext = null;
        return &self.V10;
    }

    /// Every needed feature turned on, and nothing else
    fn Needed() Features {
        var features: Features = .{};
        inline for (NEEDED_10) |name| @field(features.V10.features, name) = c.VK_TRUE;
        inline for (NEEDED_11) |name| @field(features.V11, name) = c.VK_TRUE;
        inline for (NEEDED_12) |name| @field(features.V12, name) = c.VK_TRUE;
        inline for (NEEDED_13) |name| @field(features.V13, name) = c.VK_TRUE;
        return features;
    }

    /// The first needed feature these don't have, null when they have them all
    fn Missing(self: *const Features) ?[]const u8 {
        inline for (NEEDED_10) |name| if (@field(self.V10.features, name) == 0) return name;
        inline for (NEEDED_11) |name| if (@field(self.V11, name) == 0) return name;
        inline for (NEEDED_12) |name| if (@field(self.V12, name) == 0) return name;
        inline for (NEEDED_13) |name| if (@field(self.V13, name) == 0) return name;
        return null;
    }
};

/// A GPU as the pick sees it: what kind it is, and why it can't be used (null when it can)
pub const Candidate = struct {
    Type: c.VkPhysicalDeviceType,
    Missing: ?[]const u8,
};

mLoaderFns: Vk.LoaderFns = undefined,
mInstance: c.VkInstance = null,
mInstanceFns: Vk.InstanceFns = undefined,
/// Only in a debug run whose Vulkan has VK_EXT_debug_utils
mDebugFns: ?Vk.DebugFns = null,
mMessenger: c.VkDebugUtilsMessengerEXT = null,
mSurface: c.VkSurfaceKHR = null,
mPhysical: c.VkPhysicalDevice = null,
/// The picked GPU's properties (its limits: the alignments GPU memory keeps to) and kinds of memory
mProperties: c.VkPhysicalDeviceProperties = std.mem.zeroes(c.VkPhysicalDeviceProperties),
/// Its Vulkan 1.2 limits: how big the bindless texture table can be (VulkanTextures)
mProperties12: c.VkPhysicalDeviceVulkan12Properties = std.mem.zeroes(c.VkPhysicalDeviceVulkan12Properties),
mMemoryProps: c.VkPhysicalDeviceMemoryProperties = std.mem.zeroes(c.VkPhysicalDeviceMemoryProperties),
mDevice: c.VkDevice = null,
/// The device's functions, which everything else in the backend calls
mFns: Vk.DeviceFns = undefined,
/// The one queue, and the family it is from
mQueue: c.VkQueue = null,
mQueueFamily: u32 = 0,
/// How many bits of the queue's GPU clock count (its timestamps wrap past them), 0 when it has none (VulkanTimings)
mTimestampBits: u32 = 0,
/// The GPU has VK_EXT_memory_budget, turned on: the driver says how much video memory the application holds
/// (VulkanMemory.DriverUsage)
mMemoryBudget: bool = false,
/// SDL has the Vulkan library loaded for us, which Deinit hands back
mLibraryLoaded: bool = false,

/// `scratch` holds the lists Vulkan hands back while picking, only until Init returns
pub fn Init(self: *VulkanDevice, scratch: std.mem.Allocator, window: *c.SDL_Window) !void {
    const zone = Tracy.ZoneInit("VulkanDevice::Init", @src());
    defer zone.Deinit();
    errdefer self.Deinit();

    if (!c.SDL_Vulkan_LoadLibrary(null)) {
        std.log.err("Vulkan: SDL couldn't load the Vulkan library: {s}", .{c.SDL_GetError()});
        return error.VulkanUnavailable;
    }
    self.mLibraryLoaded = true;
    const get_instance_proc: @typeInfo(c.PFN_vkGetInstanceProcAddr).optional.child = @ptrCast(c.SDL_Vulkan_GetVkGetInstanceProcAddr() orelse return error.VulkanUnavailable);
    self.mLoaderFns = try Vk.Load(Vk.LoaderFns, &Vk.LOADER_FNS, get_instance_proc, @as(c.VkInstance, null));

    var loader_version: u32 = 0;
    try Vk.Check(self.mLoaderFns.vkEnumerateInstanceVersion(&loader_version), "asking the Vulkan version");
    if (loader_version < c.VK_API_VERSION_1_3) {
        std.log.err("Vulkan: this computer has Vulkan {d}.{d}, the engine needs 1.3", .{ c.VK_API_VERSION_MAJOR(loader_version), c.VK_API_VERSION_MINOR(loader_version) });
        return error.VulkanTooOld;
    }

    try self.MakeInstance(scratch, get_instance_proc);
    if (!c.SDL_Vulkan_CreateSurface(window, self.mInstance, null, &self.mSurface)) {
        std.log.err("Vulkan: SDL couldn't make the window's surface: {s}", .{c.SDL_GetError()});
        return error.VulkanSurfaceFailed;
    }
    try self.PickGPU(scratch);
    try self.MakeDevice();
}

/// Lets go of everything Init made, whatever it got to. Nothing made from the device may still be there
pub fn Deinit(self: *VulkanDevice) void {
    if (self.mDevice != null) self.mFns.vkDestroyDevice(self.mDevice, null);
    if (self.mInstance != null) {
        if (self.mSurface != null) self.mInstanceFns.vkDestroySurfaceKHR(self.mInstance, self.mSurface, null);
        if (self.mMessenger != null) self.mDebugFns.?.vkDestroyDebugUtilsMessengerEXT(self.mInstance, self.mMessenger, null);
        self.mInstanceFns.vkDestroyInstance(self.mInstance, null);
    }
    if (self.mLibraryLoaded) c.SDL_Vulkan_UnloadLibrary();
    self.* = .{};
}

/// Gives `handle` (any Vulkan handle, of `object_type`) a name the validation layer and GPU debuggers show. Nothing
/// without VK_EXT_debug_utils, so in every release build
pub fn SetName(self: *const VulkanDevice, object_type: c.VkObjectType, handle: anytype, name: [:0]const u8) void {
    const debug_fns = self.mDebugFns orelse return;
    const info = c.VkDebugUtilsObjectNameInfoEXT{
        .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_OBJECT_NAME_INFO_EXT,
        .objectType = object_type,
        .objectHandle = @intFromPtr(handle),
        .pObjectName = name.ptr,
    };
    _ = debug_fns.vkSetDebugUtilsObjectNameEXT(self.mDevice, &info);
}

/// Starts a named stretch of `cmd`'s commands, which validation messages and GPU captures name the commands in by. Does
/// nothing without VK_EXT_debug_utils, so in every release build. Ended by EndLabel
pub fn BeginLabel(self: *const VulkanDevice, cmd: c.VkCommandBuffer, name: [:0]const u8) void {
    const debug_fns = self.mDebugFns orelse return;
    const label = c.VkDebugUtilsLabelEXT{ .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT, .pLabelName = name.ptr };
    debug_fns.vkCmdBeginDebugUtilsLabelEXT(cmd, &label);
}

pub fn EndLabel(self: *const VulkanDevice, cmd: c.VkCommandBuffer) void {
    const debug_fns = self.mDebugFns orelse return;
    debug_fns.vkCmdEndDebugUtilsLabelEXT(cmd);
}

/// The best GPU that can be used, by its index in `candidates`: a discrete one over an integrated one, over a virtual
/// one, over a software one. The first of equals. Null when none can be used
pub fn Pick(candidates: []const Candidate) ?usize {
    var best: ?usize = null;
    for (candidates, 0..) |candidate, i| {
        if (candidate.Missing != null) continue;
        if (best == null or TypeRank(candidate.Type) > TypeRank(candidates[best.?].Type)) best = i;
    }
    return best;
}

fn TypeRank(device_type: c.VkPhysicalDeviceType) u8 {
    return switch (device_type) {
        c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => 4,
        c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => 3,
        c.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => 2,
        c.VK_PHYSICAL_DEVICE_TYPE_CPU => 0,
        else => 1,
    };
}

fn TypeName(device_type: c.VkPhysicalDeviceType) []const u8 {
    return switch (device_type) {
        c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => "discrete GPU",
        c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => "integrated GPU",
        c.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => "virtual GPU",
        c.VK_PHYSICAL_DEVICE_TYPE_CPU => "software renderer",
        else => "other device",
    };
}

/// The instance, with the extensions SDL needs for the window. A debug run adds the validation layer and
/// VK_EXT_debug_utils when it can have them, and sends validation messages to the log
fn MakeInstance(self: *VulkanDevice, scratch: std.mem.Allocator, get_instance_proc: anytype) !void {
    var extensions: [16][*c]const u8 = undefined;
    var extension_count: u32 = 0;
    const sdl_extensions = c.SDL_Vulkan_GetInstanceExtensions(&extension_count);
    if (sdl_extensions == null) {
        std.log.err("Vulkan: SDL can't say which instance extensions the window needs: {s}", .{c.SDL_GetError()});
        return error.VulkanUnavailable;
    }
    if (extension_count + 1 > extensions.len) return error.VulkanTooManyExtensions;
    for (0..extension_count) |i| extensions[i] = sdl_extensions[i];

    var layers: [1][*c]const u8 = undefined;
    var layer_count: u32 = 0;
    var debug_utils = false;
    if (builtin.mode == .debug) {
        if (try self.HasLayer(scratch, VALIDATION_LAYER)) {
            layers[0] = VALIDATION_LAYER;
            layer_count = 1;
        } else {
            std.log.warn("Vulkan: no validation layer (install the Vulkan SDK to get one), so this debug run isn't checked", .{});
        }
        debug_utils = try self.HasInstanceExtension(scratch, null, c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME) or
            (layer_count > 0 and try self.HasInstanceExtension(scratch, VALIDATION_LAYER, c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME));
        if (debug_utils) {
            extensions[extension_count] = c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME;
            extension_count += 1;
        }
    }

    const app_info = c.VkApplicationInfo{
        .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "Imaginengion",
        .pEngineName = "Imaginengion",
        .apiVersion = c.VK_API_VERSION_1_3,
    };
    const create_info = c.VkInstanceCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app_info,
        .enabledLayerCount = layer_count,
        .ppEnabledLayerNames = &layers,
        .enabledExtensionCount = extension_count,
        .ppEnabledExtensionNames = &extensions,
    };
    var instance: c.VkInstance = null;
    try Vk.Check(self.mLoaderFns.vkCreateInstance(&create_info, null, &instance), "making the Vulkan instance");
    //kept only once its functions are there, so Deinit never calls one that isn't (an instance whose functions can't
    //all be had is left behind: the engine stops then anyway)
    self.mInstanceFns = try Vk.Load(Vk.InstanceFns, &Vk.INSTANCE_FNS, get_instance_proc, instance);
    self.mInstance = instance;

    if (debug_utils) {
        self.mDebugFns = try Vk.Load(Vk.DebugFns, &Vk.DEBUG_FNS, get_instance_proc, self.mInstance);
        const messenger_info = c.VkDebugUtilsMessengerCreateInfoEXT{
            .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
            .messageSeverity = c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
            .messageType = c.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | c.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT | c.VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
            .pfnUserCallback = OnMessage,
        };
        try Vk.Check(self.mDebugFns.?.vkCreateDebugUtilsMessengerEXT(self.mInstance, &messenger_info, null, &self.mMessenger), "making the validation messenger");
    }
}

/// A validation (or other debug) message, into the log: errors as errors, the rest as warnings
fn OnMessage(severity: c.VkDebugUtilsMessageSeverityFlagBitsEXT, _: c.VkDebugUtilsMessageTypeFlagsEXT, data: [*c]const c.VkDebugUtilsMessengerCallbackDataEXT, _: ?*anyopaque) callconv(.c) c.VkBool32 {
    const message: []const u8 = if (data != null and data.*.pMessage != null) std.mem.span(data.*.pMessage) else "(no message)";
    if (severity & c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT != 0) {
        std.log.err("Vulkan validation: {s}", .{message});
    } else {
        std.log.warn("Vulkan validation: {s}", .{message});
    }
    return c.VK_FALSE;
}

fn HasLayer(self: *VulkanDevice, scratch: std.mem.Allocator, name: []const u8) !bool {
    var count: u32 = 0;
    try Vk.Check(self.mLoaderFns.vkEnumerateInstanceLayerProperties(&count, null), "listing Vulkan layers");
    const layers = try scratch.alloc(c.VkLayerProperties, count);
    try Vk.Check(self.mLoaderFns.vkEnumerateInstanceLayerProperties(&count, layers.ptr), "listing Vulkan layers");
    for (layers[0..count]) |*layer| if (std.mem.eql(u8, Vk.Name(&layer.layerName), name)) return true;
    return false;
}

/// Whether the instance can have extension `name`: from Vulkan itself when `layer` is null, otherwise from that layer
fn HasInstanceExtension(self: *VulkanDevice, scratch: std.mem.Allocator, layer: ?[*:0]const u8, name: []const u8) !bool {
    var count: u32 = 0;
    try Vk.Check(self.mLoaderFns.vkEnumerateInstanceExtensionProperties(layer, &count, null), "listing instance extensions");
    const extensions = try scratch.alloc(c.VkExtensionProperties, count);
    try Vk.Check(self.mLoaderFns.vkEnumerateInstanceExtensionProperties(layer, &count, extensions.ptr), "listing instance extensions");
    return HasExtension(extensions[0..count], name);
}

fn HasExtension(extensions: []const c.VkExtensionProperties, name: []const u8) bool {
    for (extensions) |*extension| if (std.mem.eql(u8, Vk.Name(&extension.extensionName), name)) return true;
    return false;
}

/// Picks the GPU (Pick) and its queue family, logging each GPU passed over and why
fn PickGPU(self: *VulkanDevice, scratch: std.mem.Allocator) !void {
    var devices: [16]c.VkPhysicalDevice = undefined;
    var device_count: u32 = devices.len;
    //VK_INCOMPLETE (more than 16 GPUs) just leaves the rest out
    try Vk.Check(self.mInstanceFns.vkEnumeratePhysicalDevices(self.mInstance, &device_count, &devices), "listing GPUs");

    var candidates: [devices.len]Candidate = undefined;
    var families: [devices.len]u32 = undefined;
    var properties: [devices.len]c.VkPhysicalDeviceProperties = undefined;
    for (devices[0..device_count], 0..) |device, i| {
        self.mInstanceFns.vkGetPhysicalDeviceProperties(device, &properties[i]);
        candidates[i] = .{ .Type = properties[i].deviceType, .Missing = null };
        candidates[i].Missing = try self.WhyUnusable(scratch, device, properties[i], &families[i]);
    }

    const picked = Pick(candidates[0..device_count]) orelse {
        std.log.err("Vulkan: no GPU here can run the engine", .{});
        for (candidates[0..device_count], properties[0..device_count]) |candidate, *props| {
            std.log.err("\t{s}: {s}", .{ Vk.Name(&props.deviceName), candidate.Missing.? });
        }
        return error.VulkanNoUsableGPU;
    };
    self.mPhysical = devices[picked];
    self.mQueueFamily = families[picked];
    self.mProperties = properties[picked];
    self.mTimestampBits = self.TimestampBits(self.mPhysical, self.mQueueFamily);
    self.mMemoryBudget = try self.HasDeviceExtension(scratch, self.mPhysical, c.VK_EXT_MEMORY_BUDGET_EXTENSION_NAME);
    self.mInstanceFns.vkGetPhysicalDeviceMemoryProperties(self.mPhysical, &self.mMemoryProps);
    self.mProperties12 = .{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES };
    var properties2 = c.VkPhysicalDeviceProperties2{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &self.mProperties12 };
    self.mInstanceFns.vkGetPhysicalDeviceProperties2(self.mPhysical, &properties2);
    self.mProperties12.pNext = null;

    const props = &properties[picked];
    std.log.info("Vulkan: {s} ({s}), Vulkan {d}.{d}.{d}", .{
        Vk.Name(&props.deviceName),
        TypeName(props.deviceType),
        c.VK_API_VERSION_MAJOR(props.apiVersion),
        c.VK_API_VERSION_MINOR(props.apiVersion),
        c.VK_API_VERSION_PATCH(props.apiVersion),
    });
    for (candidates[0..device_count], properties[0..device_count], 0..) |candidate, *other, i| {
        if (i == picked) continue;
        std.log.info("\tpassed over {s} ({s}): {s}", .{ Vk.Name(&other.deviceName), TypeName(other.deviceType), candidate.Missing orelse "a better one was there" });
    }
}

/// Why `device` can't run the engine, null when it can, and then `family` is the queue family to use
fn WhyUnusable(self: *VulkanDevice, scratch: std.mem.Allocator, device: c.VkPhysicalDevice, props: c.VkPhysicalDeviceProperties, family: *u32) !?[]const u8 {
    if (props.apiVersion < c.VK_API_VERSION_1_3) return "older than Vulkan 1.3";
    if (!try self.HasDeviceExtension(scratch, device, c.VK_KHR_SWAPCHAIN_EXTENSION_NAME)) return "no VK_KHR_swapchain";

    var features: Features = .{};
    self.mInstanceFns.vkGetPhysicalDeviceFeatures2(device, features.Link());
    if (features.Missing()) |missing| return missing;

    family.* = self.QueueFamily(device) orelse return "no queue family that does graphics, compute and present";

    var formats: [64]c.VkSurfaceFormatKHR = undefined;
    var format_count: u32 = formats.len;
    try Vk.Check(self.mInstanceFns.vkGetPhysicalDeviceSurfaceFormatsKHR(device, self.mSurface, &format_count, &formats), "listing window formats");
    if (@import("VulkanSwapchain.zig").ChooseFormat(formats[0..format_count]) == null) return "no B8G8R8A8 or R8G8B8A8 window format";

    var caps: c.VkSurfaceCapabilitiesKHR = undefined;
    try Vk.Check(self.mInstanceFns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(device, self.mSurface, &caps), "asking what the window can do");
    if (caps.supportedUsageFlags & c.VK_IMAGE_USAGE_TRANSFER_DST_BIT == 0) return "window images can't be copied into";
    return null;
}

fn HasDeviceExtension(self: *VulkanDevice, scratch: std.mem.Allocator, device: c.VkPhysicalDevice, name: []const u8) !bool {
    var count: u32 = 0;
    try Vk.Check(self.mInstanceFns.vkEnumerateDeviceExtensionProperties(device, null, &count, null), "listing device extensions");
    const extensions = try scratch.alloc(c.VkExtensionProperties, count);
    try Vk.Check(self.mInstanceFns.vkEnumerateDeviceExtensionProperties(device, null, &count, extensions.ptr), "listing device extensions");
    return HasExtension(extensions[0..count], name);
}

/// The first queue family that does graphics (blits need it), compute and present to the window
fn QueueFamily(self: *VulkanDevice, device: c.VkPhysicalDevice) ?u32 {
    var families: [16]c.VkQueueFamilyProperties = undefined;
    var count: u32 = families.len;
    self.mInstanceFns.vkGetPhysicalDeviceQueueFamilyProperties(device, &count, &families);
    const wanted = c.VK_QUEUE_GRAPHICS_BIT | c.VK_QUEUE_COMPUTE_BIT;
    for (families[0..count], 0..) |family, i| {
        if (family.queueFlags & wanted != wanted) continue;
        var presents: c.VkBool32 = c.VK_FALSE;
        if (self.mInstanceFns.vkGetPhysicalDeviceSurfaceSupportKHR(device, @intCast(i), self.mSurface, &presents) != c.VK_SUCCESS) continue;
        if (presents == c.VK_TRUE) return @intCast(i);
    }
    return null;
}

/// How many bits of queue family `family`'s GPU clock count, 0 for none
fn TimestampBits(self: *VulkanDevice, device: c.VkPhysicalDevice, family: u32) u32 {
    var families: [16]c.VkQueueFamilyProperties = undefined;
    var count: u32 = families.len;
    self.mInstanceFns.vkGetPhysicalDeviceQueueFamilyProperties(device, &count, &families);
    return if (family < count) families[family].timestampValidBits else 0;
}

fn MakeDevice(self: *VulkanDevice) !void {
    const priority: f32 = 1.0;
    const queue_info = c.VkDeviceQueueCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = self.mQueueFamily,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    //the budget one last, so it can be left off
    const extensions = [_][*c]const u8{ c.VK_KHR_SWAPCHAIN_EXTENSION_NAME, c.VK_EXT_MEMORY_BUDGET_EXTENSION_NAME };
    var features = Features.Needed();
    const create_info = c.VkDeviceCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = features.Link(),
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queue_info,
        .enabledExtensionCount = if (self.mMemoryBudget) extensions.len else extensions.len - 1,
        .ppEnabledExtensionNames = &extensions,
    };
    var device: c.VkDevice = null;
    try Vk.Check(self.mInstanceFns.vkCreateDevice(self.mPhysical, &create_info, null, &device), "making the Vulkan device");
    //kept once its functions are there, like the instance
    self.mFns = try Vk.Load(Vk.DeviceFns, &Vk.DEVICE_FNS, self.mInstanceFns.vkGetDeviceProcAddr, device);
    self.mDevice = device;
    self.mFns.vkGetDeviceQueue(self.mDevice, self.mQueueFamily, 0, &self.mQueue);
    self.SetName(c.VK_OBJECT_TYPE_QUEUE, self.mQueue, "The queue");
}

/// Waits until the GPU has finished everything sent to it. Only for rare moments: a swapchain remake, shutting down
pub fn WaitIdle(self: *const VulkanDevice) void {
    Vk.Check(self.mFns.vkDeviceWaitIdle(self.mDevice), "waiting for the GPU") catch {};
}
