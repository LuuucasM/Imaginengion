//! A render target on SDL's GPU API (Backend.Target): the RGBA8 image a render draws into, read-write in the kernels'
//! compute passes and blitted to the window (SDLPlatform.Present). A quad showing it samples a copy of it in an atlas
//! slot of its own (ShownSlot), which each render that shows it copies it into first (SDLGPUBackend.ShownId).
//! The GPU image is made by the first Init or Resize with a usable size, never by making the struct (`empty`), so a
//! script, which carries its own copy of the engine code it calls and none of SDL, can make the component holding one
const std = @import("std");
const sdl = @import("../../../Core/CImports.zig").sdl;
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const GPUAllocator = @import("../../../Core/GPUAllocator.zig");
const SDLGPUBackend = @import("SDLGPUBackend.zig");
const SGTextureManager = @import("SGTextureManager.zig");

const SDLTarget = @This();

pub const empty: SDLTarget = .{};

mTexture: ?*sdl.SDL_GPUTexture = null,
mWidth: usize = 0,
mHeight: usize = 0,
/// who the GPU texture is made for (GPUAllocator.Owner), given by Init and Resize
mOwner: GPUAllocator.Owner = GPUAllocator.ENGINE,
/// The atlas slot a quad showing this target samples (ShownSlot), and the size it was made for: null until something
/// shows the target, and made again once the target changes size
mShownSlot: ?u32 = null,
mShownWidth: usize = 0,
mShownHeight: usize = 0,

pub fn Init(self: *SDLTarget, engine_context: *EngineContext, owner: GPUAllocator.Owner, width: usize, height: usize) !void {
    self.mWidth = width;
    self.mHeight = height;
    self.mOwner = owner;
    try self.Create(engine_context);
}

pub fn Deinit(self: *SDLTarget, engine_context: *EngineContext) void {
    self.ReleaseShownSlot(engine_context, &SDLGPUBackend.Of(engine_context).mAtlas);
    self.Destroy(engine_context);
}

/// `owner` is who the texture is for (GPUAllocator.Owner): the world of the player it draws
pub fn Resize(self: *SDLTarget, engine_context: *EngineContext, owner: GPUAllocator.Owner, width: usize, height: usize) !void {
    if (width < 1 or height < 1 or width > 8192 or height > 8192 or (width == self.mWidth and height == self.mHeight)) return;
    self.mWidth = width;
    self.mHeight = height;
    self.mOwner = owner;
    try self.Invalidate(engine_context);
}

pub fn Invalidate(self: *SDLTarget, engine_context: *EngineContext) !void {
    //recreates the GPU texture, so this is what a viewport resize costs
    const zone = Tracy.ZoneInit("SDLTarget::Invalidate", @src());
    defer zone.Deinit();

    self.Destroy(engine_context);
    try self.Create(engine_context);
}

/// Begins a compute pass in `cmd` with this texture bound read-write at slot 0.
/// cycle: true for a pass that writes every pixel fresh, false for a game pass under an overlay (it must see the
/// overlay's writes, or a later kernel of a split pass).
/// `buffers` (SDL_GPUBuffers) are bound read-write after it, in order, never cycled: each is read by a later pass
pub fn BeginComputePass(self: *SDLTarget, cmd: *sdl.SDL_GPUCommandBuffer, cycle: bool, buffers: []const *anyopaque) *sdl.SDL_GPUComputePass {
    const storage_tex_binding = sdl.SDL_GPUStorageTextureReadWriteBinding{
        .texture = self.mTexture.?,
        .mip_level = 0,
        .layer = 0,
        .cycle = cycle,
    };

    //SDL takes at most 8
    var buffer_bindings: [8]sdl.SDL_GPUStorageBufferReadWriteBinding = undefined;
    std.debug.assert(buffers.len <= buffer_bindings.len);
    for (buffers, buffer_bindings[0..buffers.len]) |buffer, *binding| {
        binding.* = std.mem.zeroes(sdl.SDL_GPUStorageBufferReadWriteBinding);
        binding.buffer = @ptrCast(@alignCast(buffer));
    }

    //the output texture is the shaders' set 1 binding 0, the buffers after it
    const pass = sdl.SDL_BeginGPUComputePass(cmd, &storage_tex_binding, 1, &buffer_bindings, @intCast(buffers.len));
    std.debug.assert(pass != null);
    return pass.?;
}

pub fn EndComputePass(pass: *sdl.SDL_GPUComputePass) void {
    sdl.SDL_EndGPUComputePass(pass);
}

/// Fills the whole texture with `color` in `cmd`, for a render with nothing to draw: a render pass that only clears,
/// far cheaper than a compute pass over every pixel. A fresh texture is cycled in, since nothing earlier shows
pub fn Clear(self: *SDLTarget, cmd: *sdl.SDL_GPUCommandBuffer, color: [4]f32) void {
    const target = sdl.SDL_GPUColorTargetInfo{
        .texture = self.mTexture.?,
        .clear_color = .{ .r = color[0], .g = color[1], .b = color[2], .a = color[3] },
        .load_op = sdl.SDL_GPU_LOADOP_CLEAR,
        .store_op = sdl.SDL_GPU_STOREOP_STORE,
        .cycle = true,
    };
    const pass = sdl.SDL_BeginGPURenderPass(cmd, &target, 1, null);
    std.debug.assert(pass != null);
    sdl.SDL_EndGPURenderPass(pass);
}

/// The atlas slot a quad samples to show this target, the target's size: made the first time and again whenever the
/// target's size changes. Null while the target has no texture, or is too big for a slot
pub fn ShownSlot(self: *SDLTarget, engine_context: *EngineContext, atlas: *SGTextureManager) !?u32 {
    if (!self.IsCreated()) return null;
    if (self.mShownSlot == null or self.mShownWidth != self.mWidth or self.mShownHeight != self.mHeight) {
        self.ReleaseShownSlot(engine_context, atlas);
        //its slot is its owner's, as the target itself is
        self.mShownSlot = atlas.Register(engine_context, null, self.mWidth, self.mHeight, self.mOwner) catch |err| switch (err) {
            error.TextureTooLarge => return null,
            else => return err,
        };
        self.mShownWidth = self.mWidth;
        self.mShownHeight = self.mHeight;
    }
    return self.mShownSlot;
}

fn ReleaseShownSlot(self: *SDLTarget, engine_context: *EngineContext, atlas: *SGTextureManager) void {
    if (self.mShownSlot) |slot| atlas.Unregister(engine_context, slot);
    self.mShownSlot = null;
}

/// False until the first Init or Resize with a usable size creates the GPU texture.
pub fn IsCreated(self: SDLTarget) bool {
    return self.mTexture != null;
}

pub fn GetTexture(self: SDLTarget) *sdl.SDL_GPUTexture {
    return self.mTexture.?;
}

pub fn GetWidth(self: SDLTarget) usize {
    return self.mWidth;
}

pub fn GetHeight(self: SDLTarget) usize {
    return self.mHeight;
}

/// Who its GPU memory is for (GPUAllocator.Owner): the world of the player it draws
pub fn GetOwner(self: SDLTarget) GPUAllocator.Owner {
    return self.mOwner;
}

fn Create(self: *SDLTarget, engine_context: *EngineContext) !void {
    const info = sdl.SDL_GPUTextureCreateInfo{
        .type = sdl.SDL_GPU_TEXTURETYPE_2D,
        .format = sdl.SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM,
        .usage = sdl.SDL_GPU_TEXTUREUSAGE_COMPUTE_STORAGE_READ |
            sdl.SDL_GPU_TEXTUREUSAGE_COMPUTE_STORAGE_WRITE |
            sdl.SDL_GPU_TEXTUREUSAGE_SAMPLER |
            //only for Clear
            sdl.SDL_GPU_TEXTUREUSAGE_COLOR_TARGET,
        .width = @intCast(self.mWidth),
        .height = @intCast(self.mHeight),
        .layer_count_or_depth = 1,
        .num_levels = 1,
        .sample_count = sdl.SDL_GPU_SAMPLECOUNT_1, // storage images: no MSAA
        .props = 0,
    };
    self.mTexture = engine_context.mGPUAllocator.CreateTexture(engine_context, &info, self.mOwner, "Render target") orelse return error.CreateComputeTexture;
}

fn Destroy(self: *SDLTarget, engine_context: *EngineContext) void {
    if (self.mTexture) |t| {
        engine_context.mGPUAllocator.ReleaseTexture(engine_context, t);
        self.mTexture = null;
    }
}
