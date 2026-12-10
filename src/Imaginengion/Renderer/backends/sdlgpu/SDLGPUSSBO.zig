const std = @import("std");
const sdl = @import("../../../Core/CImports.zig").sdl;
const SDLGPUBackend = @import("SDLGPUBackend.zig");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const SDLResources = @import("SDLResources.zig");
const EngineContext = @import("../../../Core/EngineContext.zig");
const SDLSSBO = @This();

/// What it is for, shown with its GPU memory (GPUCounts.Group)
mName: []const u8,
mSize: usize,
mSlot: usize,
mBuffer: ?*sdl.SDL_GPUBuffer,
mTransferBuff: ?*sdl.SDL_GPUTransferBuffer,
mTransferSize: usize,

pub const empty: SDLSSBO = .{
    .mName = "",
    .mBuffer = null,
    .mSize = undefined,
    .mSlot = undefined,
    .mTransferBuff = null,
    .mTransferSize = 0,
};

/// A storage buffer the compute kernels read at `slot` (SDFSharedData.zig's set 0), made `size` bytes to start
pub fn Init(self: *SDLSSBO, engine_context: *EngineContext, name: []const u8, size: usize, slot: usize) void {
    self.mName = name;
    self.mSize = size;
    self.mSlot = slot;

    if (size == 0) return;

    self.mBuffer = CreateBuffer(engine_context, name, size);
    self.mTransferBuff = CreateTransferBuffer(engine_context, name, size);
}

pub fn Deinit(self: *SDLSSBO, engine_context: *EngineContext) void {
    if (self.mBuffer) |buf| {
        SDLResources.ReleaseBuffer(engine_context, buf);
        self.mBuffer = null;
    }
    if (self.mTransferBuff) |tb| {
        SDLResources.ReleaseTransferBuffer(engine_context, tb);
        self.mTransferBuff = null;
    }
}

pub fn Bind(self: SDLSSBO, pass: *anyopaque) void {
    if (self.mBuffer == null) return;
    sdl.SDL_BindGPUComputeStorageBuffers(@ptrCast(@alignCast(pass)), @intCast(self.mSlot), &self.mBuffer, 1);
}

/// Uploads `size` bytes of `data` at `offset`, in `copy_pass` (SDLPlatform.BeginCopyPass), so a render's uploads can
/// all share one
pub fn SetData(self: *SDLSSBO, engine_context: *EngineContext, copy_pass: *anyopaque, data: *const anyopaque, size: usize, offset: u32) bool {
    if (size == 0) return false;

    var resize: bool = false;
    const device: *sdl.SDL_GPUDevice = SDLGPUBackend.Device(engine_context);

    //mSize and mTransferSize are capacities: growing at least doubles them, so data that grows a little every render
    //makes new buffers O(log n) times rather than every render
    if (size + offset > self.mSize) {
        if (self.mBuffer) |buf| SDLResources.ReleaseBuffer(engine_context, buf);
        self.mSize = @max(size + offset, self.mSize * 2);
        self.mBuffer = CreateBuffer(engine_context, self.mName, self.mSize);
        resize = true;
    }

    if (size > self.mTransferSize) {
        if (self.mTransferBuff) |tb| SDLResources.ReleaseTransferBuffer(engine_context, tb);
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

/// A storage buffer the compute kernels read. The usage is what SDL puts the buffer back to between passes.
/// The renderer's, so the engine's (GPUCounts)
fn CreateBuffer(engine_context: *EngineContext, name: []const u8, size: usize) ?*sdl.SDL_GPUBuffer {
    const buffer_info = sdl.SDL_GPUBufferCreateInfo{
        .usage = sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ,
        .size = @intCast(size),
        .props = 0,
    };
    const buffer = SDLResources.CreateBuffer(engine_context, &buffer_info, GPUCounts.ENGINE, name);
    std.debug.assert(buffer != null);
    return buffer;
}

fn CreateTransferBuffer(engine_context: *EngineContext, name: []const u8, size: usize) ?*sdl.SDL_GPUTransferBuffer {
    const info = sdl.SDL_GPUTransferBufferCreateInfo{
        .usage = sdl.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD,
        .size = @intCast(size),
        .props = 0,
    };
    const buffer = SDLResources.CreateTransferBuffer(engine_context, &info, GPUCounts.ENGINE, name);
    std.debug.assert(buffer != null);
    return buffer;
}
