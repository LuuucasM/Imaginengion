const std = @import("std");
const sdl = @import("../../Core/CImports.zig").sdl;
const StorageBufferBinding = @import("../RenderPlatform.zig").StorageBufferBinding;
const PipelineConfig = @import("../RenderPipeline.zig").PipelineConfig;
const EngineContext = @import("../../Core/EngineContext.zig");
const TextureFormat = @import("../../ECSComponents/AComponents.zig").Texture2D.TextureFormat;
const PushConstants = @import("../RenderPipeline.zig").SDFPushConstants;
const PassPlan = @import("../PassPlan.zig");
const RayQueue = @import("../SDFRayMarcher.zig").RayQueue;
const LightsUniform = @import("../Renderer.zig").LightsUniform;

const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;
const Vec3 = MathTypes.Vec3;
const Vec2 = MathTypes.Vec2;

pub const PipelineType = enum {
    Overlay,
    Game,
};

/// The kernels a layer's pass is split into (RayQueue, SDFKernels.zig)
pub const Kernel = enum {
    /// a ray per pixel, its first segment traced, and queued if it goes on
    First,
    /// the next surface of each queued ray
    FindNext,
    /// each hit FindNext found colored, and its ray queued again if it goes on
    ColorNext,
    /// the pixels First had no room to queue, each traced in one go
    Overflow,

    /// The name build_shaders.zig gives this kernel's compiles after the variant's
    fn Suffix(self: Kernel) []const u8 {
        return switch (self) {
            .First => "",
            .FindNext => "FindNext",
            .ColorNext => "ColorNext",
            .Overflow => "Overflow",
        };
    }
};

/// What SDL is told a compute shader binds and how big its thread groups are
const StageInfo = struct {
    mNumSamplers: u32,
    mNumROStorageTextures: u32,
    mNumROStorageBuffers: u32,
    mNumRWStorageTextures: u32,
    mNumRWStorageBuffers: u32,
    mNumUniformBuffers: u32,
    mThreadCountX: u32,
    mThreadCountY: u32,
    mThreadCountZ: u32,
};

fn ShaderInfo(comptime kernel: Kernel) StageInfo {
    return .{
        .mNumSamplers = 1,
        .mNumROStorageTextures = 0,
        //surface shading, medium shading, shapes, shape surfaces, masks, the BVH's nodes, and the mask programs' instructions
        //and parts: SDL's most
        .mNumROStorageBuffers = 8,
        .mNumRWStorageTextures = 1,
        //the queue's entries, its two lists, their counters and the overflow list (SDFRayQueue)
        .mNumRWStorageBuffers = 5,
        //the camera, the queue's lists the dispatch uses (RayQueue.Lists), and the pass's lights (LightsUniform)
        .mNumUniformBuffers = 3,
        //First runs a thread per pixel, the others one per queued ray or hit
        .mThreadCountX = if (kernel == .First) 8 else RayQueue.GROUP_SIZE,
        .mThreadCountY = if (kernel == .First) 8 else 1,
        .mThreadCountZ = 1,
    };
}

const Config: PipelineConfig = .{
    .color_format = .RGBA8,
    .enable_blend = true,
};

pub fn SDFPipeline(pipeline_type: PipelineType) type {
    return struct {
        //the shaders as this build compiled them (build_shaders.zig's anonymous imports), so they always match the CPU
        //side's structs. `zig build shaders` still writes copies to EngineAssets/shaders/ for inspecting
        const ShaderName = switch (pipeline_type) {
            .Overlay => "SDFComputeOverlay",
            .Game => "SDFComputeGame",
        };

        /// The compile of `kernel` for `variant` (PassPlan.ShaderVariant), the way build_shaders.zig names them: the
        /// layer's name, the variant's, then the kernel's. Null for one that isn't compiled: the heatmap's pass isn't
        /// split, so it has only a First
        fn ShaderOf(comptime kernel: Kernel, comptime variant: PassPlan.ShaderVariant) ?[]const u8 {
            if (variant == .Heatmap and kernel != .First) return null;
            const variant_name = switch (variant) {
                .Full => "",
                .Lean => "Lean",
                .Heatmap => "Heatmap",
            };
            return @embedFile(ShaderName ++ variant_name ++ comptime kernel.Suffix());
        }

        const Self = @This();
        const Pipelines = std.EnumArray(PassPlan.ShaderVariant, ?*sdl.struct_SDL_GPUComputePipeline);

        pub const empty: Self = .{
            .mPipelines = .initFill(.initFill(null)),
        };

        /// one per compile of each kernel, so a pass binds whichever it needs
        mPipelines: std.EnumArray(Kernel, Pipelines),

        pub fn Init(self: *Self, engine_context: *EngineContext) !void {
            const device: *sdl.SDL_GPUDevice = @ptrCast(engine_context.mRenderer.mPlatform.GetDevice());
            inline for (comptime std.enums.values(Kernel)) |kernel| {
                inline for (comptime std.enums.values(PassPlan.ShaderVariant)) |variant| {
                    if (comptime ShaderOf(kernel, variant)) |shader| {
                        self.mPipelines.getPtr(kernel).set(variant, try CreatePipeline(device, kernel, shader));
                    }
                }
            }
        }

        fn CreatePipeline(device: *sdl.SDL_GPUDevice, comptime kernel: Kernel, comptime shader: []const u8) !*sdl.struct_SDL_GPUComputePipeline {
            std.debug.assert(shader.len % 4 == 0);
            const info = comptime ShaderInfo(kernel);

            const create_info = sdl.SDL_GPUComputePipelineCreateInfo{
                .code_size = shader.len,
                .code = shader.ptr,
                .entrypoint = "main",
                .format = sdl.SDL_GPU_SHADERFORMAT_SPIRV,
                .num_samplers = info.mNumSamplers,
                .num_readonly_storage_textures = info.mNumROStorageTextures,
                .num_readonly_storage_buffers = info.mNumROStorageBuffers,
                .num_readwrite_storage_textures = info.mNumRWStorageTextures,
                .num_readwrite_storage_buffers = info.mNumRWStorageBuffers,
                .num_uniform_buffers = info.mNumUniformBuffers,
                .threadcount_x = info.mThreadCountX,
                .threadcount_y = info.mThreadCountY,
                .threadcount_z = info.mThreadCountZ,
                .props = 0,
            };

            return sdl.SDL_CreateGPUComputePipeline(device, &create_info) orelse {
                std.log.err("SDFPipeline({s}, {s}): failed to create — {s}", .{ @tagName(pipeline_type), @tagName(kernel), sdl.SDL_GetError() });
                return error.PipelineInitFailed;
            };
        }

        pub fn Deinit(self: *Self, engine_context: *EngineContext) void {
            const device: *sdl.SDL_GPUDevice = @ptrCast(engine_context.mRenderer.mPlatform.GetDevice());
            _ = sdl.SDL_WaitForGPUIdle(device);
            for (&self.mPipelines.values) |*pipelines| {
                for (&pipelines.values) |*pipeline| {
                    if (pipeline.*) |p| sdl.SDL_ReleaseGPUComputePipeline(device, p);
                    pipeline.* = null;
                }
            }
        }

        /// Binds the compile of `kernel` the shader `variant` says: the lean one for a pass without merges or marched
        /// shapes, the heatmap one while the editor shows the shader heatmap (only ever a First)
        pub fn Bind(self: Self, pass: *anyopaque, kernel: Kernel, variant: PassPlan.ShaderVariant) void {
            const sdl_pass: *sdl.SDL_GPUComputePass = @ptrCast(pass);
            const pipeline = self.mPipelines.get(kernel).get(variant);
            std.debug.assert(pipeline != null);
            sdl.SDL_BindGPUComputePipeline(sdl_pass, pipeline);
        }

        pub fn PushUniforms(_: Self, cmd: *anyopaque, push: PushConstants) void {
            const sdl_cmd: *sdl.SDL_GPUCommandBuffer = @ptrCast(cmd);

            sdl.SDL_PushGPUComputeUniformData(
                sdl_cmd,
                0,
                &push,
                @sizeOf(PushConstants),
            );
        }

        /// The pass's lights, which every one of its dispatches reads
        pub fn PushLights(_: Self, cmd: *anyopaque, lights: *const LightsUniform) void {
            const sdl_cmd: *sdl.SDL_GPUCommandBuffer = @ptrCast(cmd);
            sdl.SDL_PushGPUComputeUniformData(sdl_cmd, 2, lights, @sizeOf(LightsUniform));
        }

        /// The queue's lists the next dispatch uses
        pub fn PushLists(_: Self, cmd: *anyopaque, lists: RayQueue.Lists) void {
            const sdl_cmd: *sdl.SDL_GPUCommandBuffer = @ptrCast(cmd);
            sdl.SDL_PushGPUComputeUniformData(sdl_cmd, 1, &lists, @sizeOf(RayQueue.Lists));
        }

        // group counts, not pixel counts — divide screen dims by threadcount, round up.
        pub fn Dispatch(_: Self, pass: *anyopaque, screen_w: u32, screen_h: u32) void {
            const sdl_pass: *sdl.SDL_GPUComputePass = @ptrCast(pass);
            const info = comptime ShaderInfo(.First);
            const groups_x = (screen_w + info.mThreadCountX - 1) / info.mThreadCountX;
            const groups_y = (screen_h + info.mThreadCountY - 1) / info.mThreadCountY;
            sdl.SDL_DispatchGPUCompute(sdl_pass, groups_x, groups_y, 1);
        }

        /// A FindNext, ColorNext or Overflow dispatch, its group counts read on the GPU from `counter` in `counters` (RayQueue.Counter),
        /// which the kernel before it counted up: one thread per queued ray, hit or pixel, and none at all for an empty list
        pub fn DispatchQueued(_: Self, pass: *anyopaque, counters: *anyopaque, counter: u32) void {
            const sdl_pass: *sdl.SDL_GPUComputePass = @ptrCast(pass);
            sdl.SDL_DispatchGPUComputeIndirect(sdl_pass, @ptrCast(counters), counter * @sizeOf(RayQueue.Counter));
        }
    };
}
