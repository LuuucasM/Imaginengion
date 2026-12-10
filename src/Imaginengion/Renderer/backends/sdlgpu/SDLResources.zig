//! Where the SDL backend makes and lets go of its textures, buffers, transfer buffers and samplers, each labelled with its
//! owner and counted on the engine's GPUCounts. SDL doesn't say how much memory what it makes takes, so the size is
//! worked out from what was asked for: a texture's texels (SDL_CalculateGPUTextureFormatSize) for every level and
//! sample, a buffer's size. The driver can round these up and adds its own bookkeeping, so the real use is a bit more.
//! Samplers take no memory to speak of, and are only counted.
//!
//! What each resource was counted as is kept by its address (mRecords, the backend's), so letting go of one needs neither
//! its owner nor its size. Main thread only, like the renderer.
const std = @import("std");
const sdl = @import("../../../Core/CImports.zig").sdl;
const EngineContext = @import("../../../Core/EngineContext.zig");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const SDLGPUBackend = @import("SDLGPUBackend.zig");

const SDLResources = @This();

/// What a resource made here was counted as: its group and how big it was worked out to be
const Record = struct {
    mGroup: u32,
    mBytes: u64,
};

/// Every resource made here and not yet let go of, by its address
mRecords: std.AutoHashMapUnmanaged(usize, Record) = .empty,

/// After the backend has let go of everything. Anything still here then was never released, and is logged
pub fn Deinit(self: *SDLResources, keep_allocator: std.mem.Allocator) void {
    if (self.mRecords.count() > 0) std.log.err("{d} SDL GPU resource(s) were never released", .{self.mRecords.count()});
    self.mRecords.deinit(keep_allocator);
    self.* = .{};
}

pub fn CreateTexture(engine_context: *EngineContext, info: *const sdl.SDL_GPUTextureCreateInfo, owner: GPUCounts.Owner, name: []const u8) ?*sdl.SDL_GPUTexture {
    engine_context.mGPUCounts.CheckVideo(TextureBytes(info), name);
    const texture = sdl.SDL_CreateGPUTexture(Device(engine_context), info) orelse return null;
    Made(engine_context, texture, .Texture, TextureBytes(info), owner, name) catch {
        sdl.SDL_ReleaseGPUTexture(Device(engine_context), texture);
        return null;
    };
    return texture;
}

pub fn ReleaseTexture(engine_context: *EngineContext, texture: *sdl.SDL_GPUTexture) void {
    Gone(engine_context, texture);
    sdl.SDL_ReleaseGPUTexture(Device(engine_context), texture);
}

pub fn CreateBuffer(engine_context: *EngineContext, info: *const sdl.SDL_GPUBufferCreateInfo, owner: GPUCounts.Owner, name: []const u8) ?*sdl.SDL_GPUBuffer {
    engine_context.mGPUCounts.CheckVideo(info.size, name);
    const buffer = sdl.SDL_CreateGPUBuffer(Device(engine_context), info) orelse return null;
    Made(engine_context, buffer, .Buffer, info.size, owner, name) catch {
        sdl.SDL_ReleaseGPUBuffer(Device(engine_context), buffer);
        return null;
    };
    return buffer;
}

pub fn ReleaseBuffer(engine_context: *EngineContext, buffer: *sdl.SDL_GPUBuffer) void {
    Gone(engine_context, buffer);
    sdl.SDL_ReleaseGPUBuffer(Device(engine_context), buffer);
}

pub fn CreateTransferBuffer(engine_context: *EngineContext, info: *const sdl.SDL_GPUTransferBufferCreateInfo, owner: GPUCounts.Owner, name: []const u8) ?*sdl.SDL_GPUTransferBuffer {
    engine_context.mGPUCounts.CheckVideo(info.size, name);
    const buffer = sdl.SDL_CreateGPUTransferBuffer(Device(engine_context), info) orelse return null;
    Made(engine_context, buffer, .TransferBuffer, info.size, owner, name) catch {
        sdl.SDL_ReleaseGPUTransferBuffer(Device(engine_context), buffer);
        return null;
    };
    return buffer;
}

pub fn ReleaseTransferBuffer(engine_context: *EngineContext, buffer: *sdl.SDL_GPUTransferBuffer) void {
    Gone(engine_context, buffer);
    sdl.SDL_ReleaseGPUTransferBuffer(Device(engine_context), buffer);
}

pub fn CreateSampler(engine_context: *EngineContext, info: *const sdl.SDL_GPUSamplerCreateInfo, owner: GPUCounts.Owner, name: []const u8) ?*sdl.SDL_GPUSampler {
    const sampler = sdl.SDL_CreateGPUSampler(Device(engine_context), info) orelse return null;
    Made(engine_context, sampler, .Sampler, 0, owner, name) catch {
        sdl.SDL_ReleaseGPUSampler(Device(engine_context), sampler);
        return null;
    };
    return sampler;
}

pub fn ReleaseSampler(engine_context: *EngineContext, sampler: *sdl.SDL_GPUSampler) void {
    Gone(engine_context, sampler);
    sdl.SDL_ReleaseGPUSampler(Device(engine_context), sampler);
}

/// How many bytes a texture made from `info` takes: each level's texels, half as wide and high as the one before, for
/// every layer (or depth slice) and every sample
pub fn TextureBytes(info: *const sdl.SDL_GPUTextureCreateInfo) u64 {
    const samples: u64 = @as(u64, 1) << @intCast(info.sample_count);
    const layers = if (info.type == sdl.SDL_GPU_TEXTURETYPE_CUBE) info.layer_count_or_depth * 6 else info.layer_count_or_depth;
    var total: u64 = 0;
    for (0..@max(1, info.num_levels)) |level| {
        const width = @max(1, info.width >> @intCast(level));
        const height = @max(1, info.height >> @intCast(level));
        total += sdl.SDL_CalculateGPUTextureFormatSize(info.format, width, height, layers);
    }
    return total * samples;
}

/// Records a resource just made, and counts it on its owner. Only fails for want of memory for the record
fn Made(engine_context: *EngineContext, resource: *anyopaque, kind: GPUCounts.Kind, bytes: u64, owner: GPUCounts.Owner, name: []const u8) !void {
    const counts = &engine_context.mGPUCounts;
    const group = try counts.GroupOf(engine_context.Keep(), owner, name, kind);
    try SDLGPUBackend.Of(engine_context).mResources.mRecords.put(engine_context.Keep(), @intFromPtr(resource), .{ .mGroup = group, .mBytes = bytes });
    counts.Took(group, bytes);
}

/// A resource is being let go of: off its owner's counts. One not made here is let go of all the same, uncounted
fn Gone(engine_context: *EngineContext, resource: *anyopaque) void {
    const records = &SDLGPUBackend.Of(engine_context).mResources.mRecords;
    const record = (records.fetchRemove(@intFromPtr(resource)) orelse return).value;
    engine_context.mGPUCounts.Gave(record.mGroup, record.mBytes);
}

fn Device(engine_context: *EngineContext) *sdl.SDL_GPUDevice {
    return SDLGPUBackend.Device(engine_context);
}
