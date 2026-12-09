//! The GPU buffers of the kernels' queue (RayQueue), shared by both layers' passes and every render, which run one after
//! another: the queued rays' entries, the list of those queued for the next FindNext, the list of those it found a hit
//! for, every list's counter, and the pixels First had no room to queue. Bound read-write to every pass of a split pass, never cycled, since each kernel reads
//! what the one before it wrote
const std = @import("std");
const sdl = @import("../../../Core/CImports.zig").sdl;
const SDLGPUBackend = @import("SDLGPUBackend.zig");
const EngineContext = @import("../../../Core/EngineContext.zig");
const GPUAllocator = @import("../../../Core/GPUAllocator.zig");
const RayQueue = @import("../../SDFRayMarcher.zig").RayQueue;
const Tracy = @import("../../../Core/Tracy.zig");

const SDFRayQueue = @This();

mEntries: ?*sdl.SDL_GPUBuffer = null,
mQueued: ?*sdl.SDL_GPUBuffer = null,
mHits: ?*sdl.SDL_GPUBuffer = null,
/// every list's counter (RayQueue.Counter), at the places RayQueue.QueueCounter and HitCounter give
mCounters: ?*sdl.SDL_GPUBuffer = null,
/// the pixels First had no room to queue, with room for every pixel
mOverflow: ?*sdl.SDL_GPUBuffer = null,
/// RayQueue.COUNTER_COUNT empty counters, copied over mCounters at the start of every render
mEmptyCounters: ?*sdl.SDL_GPUTransferBuffer = null,
/// How many rays the entries and lists have room for: RayQueue.Capacity of the most pixels a render has drawn yet
mCapacity: u32 = 0,
/// the most pixels a render has drawn yet, which the overflow list has room for
mPixels: u32 = 0,

pub fn Init(self: *SDFRayQueue, engine_context: *EngineContext) !void {
    const counters_size = RayQueue.COUNTER_COUNT * @sizeOf(RayQueue.Counter);
    //read as an indirect dispatch's group counts too, and what SDL puts it back to between passes
    self.mCounters = CreateBuffer(engine_context, "Ray queue counters", counters_size, sdl.SDL_GPU_BUFFERUSAGE_INDIRECT) orelse return error.OutOfVideoMemory;

    const info = sdl.SDL_GPUTransferBufferCreateInfo{
        .usage = sdl.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD,
        .size = counters_size,
        .props = 0,
    };
    self.mEmptyCounters = engine_context.mGPUAllocator.CreateTransferBuffer(engine_context, &info, GPUAllocator.ENGINE, "Ray queue counters") orelse return error.OutOfVideoMemory;
    const device: *sdl.SDL_GPUDevice = SDLGPUBackend.Device(engine_context);
    const mapped: [*]RayQueue.Counter = @ptrCast(@alignCast(sdl.SDL_MapGPUTransferBuffer(device, self.mEmptyCounters, false) orelse return error.OutOfVideoMemory));
    @memset(mapped[0..RayQueue.COUNTER_COUNT], RayQueue.Counter.empty);
    sdl.SDL_UnmapGPUTransferBuffer(device, self.mEmptyCounters);
}

pub fn Deinit(self: *SDFRayQueue, engine_context: *EngineContext) void {
    const gpu = &engine_context.mGPUAllocator;
    inline for (.{ &self.mEntries, &self.mQueued, &self.mHits, &self.mCounters, &self.mOverflow }) |buffer| {
        if (buffer.*) |b| gpu.ReleaseBuffer(engine_context, b);
        buffer.* = null;
    }
    if (self.mEmptyCounters) |tb| gpu.ReleaseTransferBuffer(engine_context, tb);
    self.mEmptyCounters = null;
    self.mCapacity = 0;
    self.mPixels = 0;
}

/// Grows the entries and lists to queue a render of `pixels` pixels (RayQueue.Capacity). Never shrinks, since the
/// renders of one frame are often of different sizes. One still in use by a render in flight is released once that's done
pub fn Fit(self: *SDFRayQueue, engine_context: *EngineContext, pixels: u32) !void {
    if (pixels <= self.mPixels) return;
    const capacity = RayQueue.Capacity(pixels);
    const zone = Tracy.ZoneInit("SDFRayQueue::Fit", @src());
    defer zone.Deinit();

    const gpu = &engine_context.mGPUAllocator;
    inline for (.{ &self.mEntries, &self.mQueued, &self.mHits, &self.mOverflow }) |buffer| {
        if (buffer.*) |b| gpu.ReleaseBuffer(engine_context, b);
        buffer.* = null;
    }
    self.mCapacity = 0;
    self.mPixels = 0;
    self.mEntries = CreateBuffer(engine_context, "Ray queue entries", capacity * @sizeOf(RayQueue.Entry), sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ) orelse return error.OutOfVideoMemory;
    self.mQueued = CreateBuffer(engine_context, "Ray queue lists", capacity * @sizeOf(u32), sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ) orelse return error.OutOfVideoMemory;
    self.mHits = CreateBuffer(engine_context, "Ray queue lists", capacity * @sizeOf(u32), sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ) orelse return error.OutOfVideoMemory;
    self.mOverflow = CreateBuffer(engine_context, "Ray queue overflow", pixels * @sizeOf(u32), sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ) orelse return error.OutOfVideoMemory;
    self.mCapacity = capacity;
    self.mPixels = pixels;
}

/// Empties every list for a new render, in its copy pass (SDLPlatform.BeginCopyPass)
pub fn Reset(self: SDFRayQueue, copy_pass: *anyopaque) void {
    const src = sdl.SDL_GPUTransferBufferLocation{ .transfer_buffer = self.mEmptyCounters, .offset = 0 };
    const dst = sdl.SDL_GPUBufferRegion{ .buffer = self.mCounters, .offset = 0, .size = RayQueue.COUNTER_COUNT * @sizeOf(RayQueue.Counter) };
    sdl.SDL_UploadToGPUBuffer(@ptrCast(@alignCast(copy_pass)), &src, &dst, false);
}

/// The buffers in the order the shaders bind them (SDFSharedData.zig's set 1, after the texture), for
/// SDLTarget.BeginComputePass
pub fn Buffers(self: SDFRayQueue) [5]*anyopaque {
    return .{ self.mEntries.?, self.mQueued.?, self.mHits.?, self.mCounters.?, self.mOverflow.? };
}

/// What DispatchQueued reads its group counts from
pub fn CountersBuffer(self: SDFRayQueue) *anyopaque {
    return self.mCounters.?;
}

/// A buffer the kernels write as well as read. `usage` is what SDL puts it back to between passes
fn CreateBuffer(engine_context: *EngineContext, name: []const u8, size: u32, usage: sdl.SDL_GPUBufferUsageFlags) ?*sdl.SDL_GPUBuffer {
    const info = sdl.SDL_GPUBufferCreateInfo{
        .usage = usage | sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_READ | sdl.SDL_GPU_BUFFERUSAGE_COMPUTE_STORAGE_WRITE,
        .size = size,
        .props = 0,
    };
    return engine_context.mGPUAllocator.CreateBuffer(engine_context, &info, GPUAllocator.ENGINE, name);
}
