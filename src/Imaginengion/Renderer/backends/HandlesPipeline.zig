//! The compute pipeline of the editor's move handles pass (Renderer/TransformHandles.zig): one compile, reading one
//! uniform buffer and writing the image it paints over. Made only by the editor (Init), so a game never compiles it
const std = @import("std");
const sdl = @import("../../Core/CImports.zig").sdl;
const EngineContext = @import("../../Core/EngineContext.zig");
const ComputeOutput = @import("../Renderer.zig").ComputeOutput;
const TransformHandles = @import("../TransformHandles.zig");

const HandlesPipeline = @This();

mPipeline: ?*sdl.SDL_GPUComputePipeline = null,

pub fn Init(self: *HandlesPipeline, engine_context: *EngineContext) !void {
    if (self.mPipeline != null) return;
    //the compile build_shaders.zig made in this build, so it always matches TransformHandles.Uniform
    const shader = @embedFile("TransformHandles");
    std.debug.assert(shader.len % 4 == 0);
    const device: *sdl.SDL_GPUDevice = @ptrCast(engine_context.mRenderer.mPlatform.GetDevice());
    const create_info = sdl.SDL_GPUComputePipelineCreateInfo{
        .code_size = shader.len,
        .code = shader.ptr,
        .entrypoint = "main",
        .format = sdl.SDL_GPU_SHADERFORMAT_SPIRV,
        .num_samplers = 0,
        .num_readonly_storage_textures = 0,
        .num_readonly_storage_buffers = 0,
        //the image it paints over
        .num_readwrite_storage_textures = 1,
        .num_readwrite_storage_buffers = 0,
        //TransformHandles.Uniform
        .num_uniform_buffers = 1,
        .threadcount_x = TransformHandles.GROUP_SIZE,
        .threadcount_y = TransformHandles.GROUP_SIZE,
        .threadcount_z = 1,
        .props = 0,
    };
    self.mPipeline = sdl.SDL_CreateGPUComputePipeline(device, &create_info) orelse {
        std.log.err("HandlesPipeline: failed to create — {s}", .{sdl.SDL_GetError()});
        return error.PipelineInitFailed;
    };
}

pub fn Deinit(self: *HandlesPipeline, engine_context: *EngineContext) void {
    const pipeline = self.mPipeline orelse return;
    const device: *sdl.SDL_GPUDevice = @ptrCast(engine_context.mRenderer.mPlatform.GetDevice());
    _ = sdl.SDL_WaitForGPUIdle(device);
    sdl.SDL_ReleaseGPUComputePipeline(device, pipeline);
    self.mPipeline = null;
}

/// Paints `uniform`'s handles over `compute_texture`, in the frame's command buffer after whatever drew it: a thread per
/// pixel of the uniform's rectangle. Nothing happens before Init, or for an empty rectangle
pub fn Draw(self: HandlesPipeline, engine_context: *EngineContext, compute_texture: *ComputeOutput, uniform: *const TransformHandles.Uniform) void {
    const pipeline = self.mPipeline orelse return;
    if (uniform.RectWidth == 0 or uniform.RectHeight == 0) return;
    const cmd: *sdl.SDL_GPUCommandBuffer = @ptrCast(@alignCast(engine_context.mRenderer.mPlatform.GetFrameCmdBuff()));
    //not cycled: it paints over what is already there
    const pass: *sdl.SDL_GPUComputePass = @ptrCast(@alignCast(compute_texture.BeginComputePass(engine_context, false, &.{})));
    sdl.SDL_BindGPUComputePipeline(pass, pipeline);
    sdl.SDL_PushGPUComputeUniformData(cmd, 0, uniform, @sizeOf(TransformHandles.Uniform));
    const groups_x = (uniform.RectWidth + TransformHandles.GROUP_SIZE - 1) / TransformHandles.GROUP_SIZE;
    const groups_y = (uniform.RectHeight + TransformHandles.GROUP_SIZE - 1) / TransformHandles.GROUP_SIZE;
    sdl.SDL_DispatchGPUCompute(pass, groups_x, groups_y, 1);
    compute_texture.EndComputePass(pass);
}
