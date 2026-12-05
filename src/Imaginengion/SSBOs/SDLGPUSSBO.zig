const std = @import("std");
const sdl = @import("../Core/CImports.zig").sdl;
const Stage = @import("../ECSComponents/Asset/ShaderAsset.zig").Stage;
const GPUAllocator = @import("../Core/GPUAllocator.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const SDLSSBO = @This();

/// What it is for, shown with its GPU memory (GPUAllocator.Group)
mName: []const u8,
mSize: usize,
mSlot: usize,
mStage: Stage,
mBuffer: ?*sdl.SDL_GPUBuffer,
mTransferBuff: ?*sdl.SDL_GPUTransferBuffer,
mTransferSize: usize,

pub const empty: SDLSSBO = .{
    .mName = "",
    .mBuffer = null,
    .mStage = undefined,
    .mSize = undefined,
    .mSlot = undefined,
    .mTransferBuff = null,
    .mTransferSize = 0,
};

pub fn Init(self: *SDLSSBO, engine_context: *EngineContext, name: []const u8, size: usize, slot: usize, stage: Stage) void {
    self.mName = name;
    self.mSize = size;
    self.mSlot = slot;
    self.mStage = stage;

    if (size == 0) return;

    self.mBuffer = CreateBuffer(engine_context, name, size, stage);
    self.mTransferBuff = CreateTransferBuffer(engine_context, name, size);
}

pub fn Deinit(self: *SDLSSBO, engine_context: *EngineContext) void {
    const gpu = &engine_context.mGPUAllocator;
    if (self.mBuffer) |buf| {
        gpu.ReleaseBuffer(engine_context, buf);
        self.mBuffer = null;
    }
    if (self.mTransferBuff) |tb| {
        gpu.ReleaseTransferBuffer(engine_context, tb);
        self.mTransferBuff = null;
    }
}

pub fn Bind(self: SDLSSBO, pass: *anyopaque) void {
    if (self.mBuffer == null) return;
    switch (self.mStage) {
        .Vertex => sdl.SDL_BindGPUVertexStorageBuffers(@ptrCast(@alignCast(pass)), @intCast(self.mSlot), &self.mBuffer, 1),
        .Fragment => sdl.SDL_BindGPUFragmentStorageBuffers(@ptrCast(@alignCast(pass)), @intCast(self.mSlot), &self.mBuffer, 1),
        .Compute => sdl.SDL_BindGPUComputeStorageBuffers(@ptrCast(@alignCast(pass)), @intCast(self.mSlot), &self.mBuffer, 1),
    }
}

/// Uploads `size` bytes of `data` at `offset`, in `copy_pass` (RenderPlatform.BeginCopyPass), so a render's uploads can
/// all share one
pub fn SetData(self: *SDLSSBO, engine_context: *EngineContext, copy_pass: *anyopaque, data: *const anyopaque, size: usize, offset: u32) bool {
    if (size == 0) return false;

    var resize: bool = false;
    const device: *sdl.SDL_GPUDevice = @ptrCast(@alignCast(engine_context.mRenderer.mPlatform.GetDevice()));

    //mSize and mTransferSize are capacities: growing at least doubles them, so data that grows a little every render
    //makes new buffers O(log n) times rather than every render
    if (size + offset > self.mSize) {
        if (self.mBuffer) |buf| engine_context.mGPUAllocator.ReleaseBuffer(engine_context, buf);
        self.mSize = @max(size + offset, self.mSize * 2);
        self.mBuffer = CreateBuffer(engine_context, self.mName, self.mSize, self.mStage);
        resize = true;
    }

    if (size > self.mTransferSize) {
        if (self.mTransferBuff) |tb| engine_context.mGPUAllocator.ReleaseTransferBuffer(engine_context, tb);
        self.mTransferSize = @max(size, self.mTransferSize * 2);
        self.mTransferBuff = CreateTransferBuffer(engine_context, self.mName, self.mTransferSize);
    }

    const mapped = sdl.SDL_MapGPUTransferBuffer(device, self.mTransferBuff, true);
    std.debug.assert(mapped != null);
    @memcpy(
        @as([*]u8, @ptrCast(mapped))[0..size],
        @as([*]const u8, @ptrCast(data))[0..size],
    );
    sdl.SDL_UnmapGPUTransferBuffer(device, self.mTransferBuff);

    const src = sdl.SDL_GPUTransferBufferLocation{
        .transfer_buffer = self.mTransferBuff,
        .offset = 0,
    };
    const dst = sdl.SDL_GPUBufferRegion{
        .buffer = self.mBuffer,
        .offset = offset,
        .size = @intCast(size),
    };
    //cycling: if the GPU is still reading the buffer from an earlier render, this one gets a fresh one rather than
    //waiting for it. A fresh one's contents are gone though, so only for an upload that starts at the beginning, which
    //is all of what the buffer holds
    sdl.SDL_UploadToGPUBuffer(@ptrCast(@alignCast(copy_pass)), &src, &dst, offset == 0);

    return resize;
}

pub fn GetBuffer(self: SDLSSBO) *sdl.SDL_GPUBuffer {
    std.debug.assert(self.mBuffer != null);
    return self.mBuffer.?;
}

pub fn GetBinding(self: SDLSSBO) usize {
    return self.mSlot;
}

/// A storage buffer the shaders of `stage` read. The usage is what SDL puts the buffer back to between passes, so it
/// matches the stage it is bound to
/// The renderer's, so the engine's (GPUAllocator)
fn CreateBuffer(engine_context: *EngineContext, name: []const u8, size: usize, stage: Stage) ?*sdl.SDL_GPUBuffer {
    const buffer_info = sdl.SDL_GPUBufferCreateInfo{
        .usage = switch (stage) {
            .Vertex, .Fragment => sdl.SDL_GPU_BUFFERUSAGE_GRAPHICS_STORAGE_READ,
            .Compute => sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ,
        },
        .size = @intCast(size),
        .props = 0,
    };
    const buffer = engine_context.mGPUAllocator.CreateBuffer(engine_context, &buffer_info, GPUAllocator.ENGINE, name);
    std.debug.assert(buffer != null);
    return buffer;
}

fn CreateTransferBuffer(engine_context: *EngineContext, name: []const u8, size: usize) ?*sdl.SDL_GPUTransferBuffer {
    const info = sdl.SDL_GPUTransferBufferCreateInfo{
        .usage = sdl.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD,
        .size = @intCast(size),
        .props = 0,
    };
    const buffer = engine_context.mGPUAllocator.CreateTransferBuffer(engine_context, &info, GPUAllocator.ENGINE, name);
    std.debug.assert(buffer != null);
    return buffer;
}
