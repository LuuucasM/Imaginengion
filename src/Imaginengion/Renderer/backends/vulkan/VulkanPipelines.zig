//! The Vulkan backend's compute pipelines: one per compile of each layer's kernels (PassPlan.ShaderName), made at Init,
//! and the editor's move handles (InitHandles, so a game never makes it). They run the SPIR-V this build compiled
//! (build_shaders.zig's anonymous imports). Their descriptors are where the old SDL_GPU backend's layout put them (read-
//! only, read-write, uniforms), with the texture table after:
//! - set 0, one per layer of a render: the eight read-only storage buffers at bindings 1-8 (surface and medium
//!   shadings, shapes, shape surfaces, masks, BVH nodes, mask instructions and parts). Binding 0 is the texture atlas's
//!   array (SDFSharedData.TexturesArray), for a backend with an atlas: unused here
//! - set 1, one per render: the target as a storage image at 0, the ray queue's five buffers at 1-5 (VulkanRayQueue)
//! - set 2, one per layer of a render: the camera (0), the dispatch's lists (1) and the lights (2), uniform buffers. The
//!   lists are dynamic, so each kernel of the pass binds the same set at its own offset
//! - set 3: the texture table (VulkanTextures)
//! Every kernel shares one pipeline layout, so the sets bound for one stay bound for the next. The handles have a
//! layout of their own: set 1 the same (only the target used), set 2 only their uniform at 0
//!
//! The driver compiles a pipeline's shader when it is made, unless it has it cached from an earlier run (NVIDIA's own
//! disk cache: 11 ms for every kernel). With nothing cached the big kernels take 2-4 s each, and the driver makes the
//! pipelines of one call one after another, so each is made on a thread of the job pool (MakeKernels)
const std = @import("std");
const JobGroup = @import("../../../Core/JobGroup.zig");
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const PassPlan = @import("../../PassPlan.zig");
const RayQueue = @import("../../SDFRayMarcher.zig").RayQueue;
const VulkanDevice = @import("VulkanDevice.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanPipelines = @This();

/// Set 0's storage buffers, from binding 1
pub const DATA_BUFFERS: u32 = 8;
/// Set 1's storage buffers, after the target at binding 0
pub const QUEUE_BUFFERS: u32 = 5;

const Pipelines = std.EnumArray(RayQueue.Layer, std.EnumArray(PassPlan.Kernel, std.EnumArray(PassPlan.ShaderVariant, c.VkPipeline)));

mDevice: *const VulkanDevice = undefined,
/// Sets 0, 1 and 2's layouts, made here; set 3's is the texture table's
mDataLayout: c.VkDescriptorSetLayout = null,
mTargetLayout: c.VkDescriptorSetLayout = null,
mUniformLayout: c.VkDescriptorSetLayout = null,
/// The handles' set 2
mHandlesUniformLayout: c.VkDescriptorSetLayout = null,
mLayout: c.VkPipelineLayout = null,
mHandlesLayout: c.VkPipelineLayout = null,
mPipelines: Pipelines = .initFill(.initFill(.initFill(null))),
/// Null until InitHandles
mHandles: c.VkPipeline = null,

/// The layouts, then every kernel's pipeline, made side by side on `pool`'s threads. `table_layout` is the texture
/// table's (set 3). `scratch` is only for the shaders' code on its way to the driver
pub fn Init(self: *VulkanPipelines, device: *const VulkanDevice, table_layout: c.VkDescriptorSetLayout, scratch: std.mem.Allocator, engine_context: *EngineContext) !void {
    self.* = .{ .mDevice = device };
    errdefer self.Deinit();

    var data_bindings: [DATA_BUFFERS]c.VkDescriptorSetLayoutBinding = undefined;
    for (&data_bindings, 1..) |*binding, number| binding.* = Binding(@intCast(number), c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER);
    self.mDataLayout = try MakeSetLayout(device, &data_bindings, "Layer data set");

    var target_bindings: [1 + QUEUE_BUFFERS]c.VkDescriptorSetLayoutBinding = undefined;
    target_bindings[0] = Binding(0, c.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE);
    for (target_bindings[1..], 1..) |*binding, number| binding.* = Binding(@intCast(number), c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER);
    self.mTargetLayout = try MakeSetLayout(device, &target_bindings, "Target set");

    self.mUniformLayout = try MakeSetLayout(device, &.{
        Binding(0, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER),
        Binding(1, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC),
        Binding(2, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER),
    }, "Layer uniforms set");
    self.mHandlesUniformLayout = try MakeSetLayout(device, &.{Binding(0, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER)}, "Handles uniform set");

    self.mLayout = try MakeLayout(device, &.{ self.mDataLayout, self.mTargetLayout, self.mUniformLayout, table_layout }, "Kernels layout");
    //set 0 is never bound for the handles, but has to be in its layout for sets 1 and 2 to be where the shader has them
    self.mHandlesLayout = try MakeLayout(device, &.{ self.mDataLayout, self.mTargetLayout, self.mHandlesUniformLayout }, "Handles layout");

    try self.MakeKernels(scratch, engine_context);
}

/// After the GPU is done with every frame that used them
pub fn Deinit(self: *VulkanPipelines) void {
    const device = self.mDevice;
    if (self.mDataLayout == null) return;
    for (&self.mPipelines.values) |*kernels| {
        for (&kernels.values) |*variants| {
            for (&variants.values) |pipeline| {
                if (pipeline != null) device.mFns.vkDestroyPipeline(device.mDevice, pipeline, null);
            }
        }
    }
    if (self.mHandles != null) device.mFns.vkDestroyPipeline(device.mDevice, self.mHandles, null);
    for ([_]c.VkPipelineLayout{ self.mLayout, self.mHandlesLayout }) |layout| {
        if (layout != null) device.mFns.vkDestroyPipelineLayout(device.mDevice, layout, null);
    }
    for ([_]c.VkDescriptorSetLayout{ self.mDataLayout, self.mTargetLayout, self.mUniformLayout, self.mHandlesUniformLayout }) |layout| {
        if (layout != null) device.mFns.vkDestroyDescriptorSetLayout(device.mDevice, layout, null);
    }
    self.* = .{};
}

/// The handles' pipeline, made the first time (only the editor calls this)
pub fn InitHandles(self: *VulkanPipelines, scratch: std.mem.Allocator) !void {
    if (self.mHandles != null) return;
    const module = try MakeModule(self.mDevice, scratch, @embedFile("TransformHandles"));
    defer self.mDevice.mFns.vkDestroyShaderModule(self.mDevice.mDevice, module, null);
    const info = PipelineInfo(module, self.mHandlesLayout);
    try Vk.Check(self.mDevice.mFns.vkCreateComputePipelines(self.mDevice.mDevice, null, 1, &info, null, &self.mHandles), "making the handles' pipeline");
    self.mDevice.SetName(c.VK_OBJECT_TYPE_PIPELINE, self.mHandles, "TransformHandles");
}

/// The pipeline of `kernel`'s compile for `variant` of `layer`'s pass. Only ones that are compiled (PassPlan.ShaderName)
pub fn Get(self: *const VulkanPipelines, layer: RayQueue.Layer, kernel: PassPlan.Kernel, variant: PassPlan.ShaderVariant) c.VkPipeline {
    const pipeline = self.mPipelines.get(layer).get(kernel).get(variant);
    std.debug.assert(pipeline != null);
    return pipeline;
}

/// Every compile of every kernel, each pipeline a task of its own on `pool` (the main thread takes some too). Making a
/// pipeline is safe from any thread, the modules are made here first. With nothing cached: 41 s in one call, 9.9 s
/// side by side on 12 threads, 8.5 s with the biggest shaders started first (RTX 4060, 2026-12-11)
fn MakeKernels(self: *VulkanPipelines, scratch: std.mem.Allocator, engine_context: *EngineContext) !void {
    const device = self.mDevice;
    const Compile = struct { Layer: RayQueue.Layer, Kernel: PassPlan.Kernel, Variant: PassPlan.ShaderVariant, Name: [:0]const u8, Code: []const u8 };
    const compiles = comptime blk: {
        var list: []const Compile = &.{};
        for (std.enums.values(RayQueue.Layer)) |layer| {
            for (std.enums.values(PassPlan.Kernel)) |kernel| {
                for (std.enums.values(PassPlan.ShaderVariant)) |variant| {
                    const name = PassPlan.ShaderName(layer, kernel, variant) orelse continue;
                    list = list ++ [_]Compile{.{ .Layer = layer, .Kernel = kernel, .Variant = variant, .Name = std.fmt.comptimePrint("{s}", .{name}), .Code = @embedFile(name) }};
                }
            }
        }
        //biggest first: the longest compiles start first, and the small ones fill in the threads they leave
        var sorted = list[0..list.len].*;
        for (1..sorted.len) |i| {
            var j = i;
            while (j > 0 and sorted[j - 1].Code.len < sorted[j].Code.len) : (j -= 1) std.mem.swap(Compile, &sorted[j - 1], &sorted[j]);
        }
        break :blk sorted;
    };

    var modules: [compiles.len]c.VkShaderModule = @splat(null);
    defer for (modules) |module| {
        if (module != null) device.mFns.vkDestroyShaderModule(device.mDevice, module, null);
    };
    var infos: [compiles.len]c.VkComputePipelineCreateInfo = undefined;
    inline for (compiles, &modules, &infos) |compile, *module, *info| {
        module.* = try MakeModule(device, scratch, compile.Code);
        info.* = PipelineInfo(module.*, self.mLayout);
    }
    var made: [compiles.len]c.VkPipeline = @splat(null);
    var results: [compiles.len]c.VkResult = @splat(c.VK_SUCCESS);
    const Job = struct {
        Device: *const VulkanDevice,
        Infos: []const c.VkComputePipelineCreateInfo,
        Made: []c.VkPipeline,
        Results: []c.VkResult,

        fn Make(job: @This(), index: usize) void {
            const zone = Tracy.ZoneInit("VulkanPipelines::Make", @src());
            defer zone.Deinit();
            job.Results[index] = job.Device.mFns.vkCreateComputePipelines(job.Device.mDevice, null, 1, &job.Infos[index], null, &job.Made[index]);
        }
    };
    JobGroup.ParallelFor(engine_context, compiles.len, Job{ .Device = device, .Infos = &infos, .Made = &made, .Results = &results }, Job.Make);
    //each one made is kept before any failure is told, so Deinit lets go of it
    inline for (compiles, made) |compile, pipeline| {
        self.mPipelines.getPtr(compile.Layer).getPtr(compile.Kernel).set(compile.Variant, pipeline);
        if (pipeline != null) device.SetName(c.VK_OBJECT_TYPE_PIPELINE, pipeline, compile.Name);
    }
    for (results) |result| try Vk.Check(result, "making the kernels' pipelines");
}

/// A shader module of `code` (SPIR-V), copied first to where Vulkan can read it as 32 bit words
fn MakeModule(device: *const VulkanDevice, scratch: std.mem.Allocator, code: []const u8) !c.VkShaderModule {
    std.debug.assert(code.len % 4 == 0);
    const words = try scratch.alloc(u32, code.len / 4);
    defer scratch.free(words);
    @memcpy(std.mem.sliceAsBytes(words), code);
    const info = c.VkShaderModuleCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = code.len,
        .pCode = words.ptr,
    };
    var module: c.VkShaderModule = null;
    try Vk.Check(device.mFns.vkCreateShaderModule(device.mDevice, &info, null, &module), "making a shader module");
    return module;
}

fn PipelineInfo(module: c.VkShaderModule, layout: c.VkPipelineLayout) c.VkComputePipelineCreateInfo {
    return .{
        .sType = c.VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = c.VK_SHADER_STAGE_COMPUTE_BIT,
            .module = module,
            .pName = "main",
        },
        .layout = layout,
    };
}

fn Binding(number: u32, descriptor_type: c.VkDescriptorType) c.VkDescriptorSetLayoutBinding {
    return .{ .binding = number, .descriptorType = descriptor_type, .descriptorCount = 1, .stageFlags = c.VK_SHADER_STAGE_COMPUTE_BIT };
}

fn MakeSetLayout(device: *const VulkanDevice, bindings: []const c.VkDescriptorSetLayoutBinding, name: [:0]const u8) !c.VkDescriptorSetLayout {
    const info = c.VkDescriptorSetLayoutCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = @intCast(bindings.len),
        .pBindings = bindings.ptr,
    };
    var layout: c.VkDescriptorSetLayout = null;
    try Vk.Check(device.mFns.vkCreateDescriptorSetLayout(device.mDevice, &info, null, &layout), "making a descriptor set layout");
    device.SetName(c.VK_OBJECT_TYPE_DESCRIPTOR_SET_LAYOUT, layout, name);
    return layout;
}

fn MakeLayout(device: *const VulkanDevice, set_layouts: []const c.VkDescriptorSetLayout, name: [:0]const u8) !c.VkPipelineLayout {
    const info = c.VkPipelineLayoutCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = @intCast(set_layouts.len),
        .pSetLayouts = set_layouts.ptr,
    };
    var layout: c.VkPipelineLayout = null;
    try Vk.Check(device.mFns.vkCreatePipelineLayout(device.mDevice, &info, null, &layout), "making a pipeline layout");
    device.SetName(c.VK_OBJECT_TYPE_PIPELINE_LAYOUT, layout, name);
    return layout;
}
