//! A render target on the Vulkan backend (Backend.Target): an RGBA8 image in GPU Keep memory (VulkanMemory), counted on
//! its owner as "Render target", made again at each new size. Its picture has a place in the texture table from when it
//! is made (VulkanTextures), which a quad showing it reads, in GENERAL, the layout it is drawn into in. A render that
//! shows its own target reads its copy instead (ShownCopy), a second image made the first time that happens. The kernels
//! draw into it as a storage image (VulkanBackend.Draw), and Present copies it into the window.
//! The image is made by the first Init or Resize with a usable size, never by making the struct (`empty`), so a script,
//! which carries its own copy of the engine code it calls and none of the GPU, can make the component holding one
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const VulkanBackend = @import("VulkanBackend.zig");
const VulkanTextures = @import("VulkanTextures.zig");

const VulkanTarget = @This();

pub const empty: VulkanTarget = .{};

/// What its image is drawn into and read as
mPicture: VulkanTextures.TableImage = .none,
/// What a render that shows this target reads, copied from the picture at its start (ShownCopy). Made the first time
/// one does, and made again at the target's new size
mCopy: VulkanTextures.TableImage = .none,
mWidth: usize = 0,
mHeight: usize = 0,
/// who its GPU memory is for (GPUCounts.Owner), given by Init and Resize
mOwner: GPUCounts.Owner = GPUCounts.ENGINE,

pub fn Init(self: *VulkanTarget, engine_context: *EngineContext, owner: GPUCounts.Owner, width: usize, height: usize) !void {
    self.mWidth = width;
    self.mHeight = height;
    self.mOwner = owner;
    if (width > 0 and height > 0) try self.Create(engine_context);
}

pub fn Deinit(self: *VulkanTarget, engine_context: *EngineContext) void {
    self.Destroy(engine_context);
    self.* = .{};
}

/// `owner` is who the image is for (GPUCounts.Owner): the world of the player it draws
pub fn Resize(self: *VulkanTarget, engine_context: *EngineContext, owner: GPUCounts.Owner, width: usize, height: usize) !void {
    if (width < 1 or height < 1 or width > 8192 or height > 8192 or (width == self.mWidth and height == self.mHeight)) return;
    self.mWidth = width;
    self.mHeight = height;
    self.mOwner = owner;
    try self.Invalidate(engine_context);
}

/// Makes the image again at its size, with a new place in the table: the old ones go once the GPU is done with them
pub fn Invalidate(self: *VulkanTarget, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("VulkanTarget::Invalidate", @src());
    defer zone.Deinit();

    self.Destroy(engine_context);
    try self.Create(engine_context);
}

/// False until the first Init or Resize with a usable size makes its image
pub fn IsCreated(self: VulkanTarget) bool {
    return self.mPicture.IsMade();
}

pub fn GetWidth(self: VulkanTarget) usize {
    return self.mWidth;
}

pub fn GetHeight(self: VulkanTarget) usize {
    return self.mHeight;
}

/// Who its GPU memory is for (GPUCounts.Owner): the world of the player it draws
pub fn GetOwner(self: VulkanTarget) GPUCounts.Owner {
    return self.mOwner;
}

/// The copy a render showing this target reads, made at the picture's size if there is none at that size yet
pub fn ShownCopy(self: *VulkanTarget, engine_context: *EngineContext) !VulkanTextures.TableImage {
    std.debug.assert(self.IsCreated());
    if (self.mCopy.IsMade() and self.mCopy.Width == self.mPicture.Width and self.mCopy.Height == self.mPicture.Height) return self.mCopy;
    const backend = VulkanBackend.Of(engine_context);
    backend.mTextures.FreeImage(&backend.mMemory, &self.mCopy);
    self.mCopy = try backend.mTextures.MakeImage(&backend.mMemory, self.mPicture.Width, self.mPicture.Height, .Target, self.mOwner, "Render target");
    return self.mCopy;
}

fn Create(self: *VulkanTarget, engine_context: *EngineContext) !void {
    const backend = VulkanBackend.Of(engine_context);
    self.mPicture = try backend.mTextures.MakeImage(&backend.mMemory, @intCast(self.mWidth), @intCast(self.mHeight), .Target, self.mOwner, "Render target");
}

/// The images, their views, memory and places go once the GPU is done with them
fn Destroy(self: *VulkanTarget, engine_context: *EngineContext) void {
    if (!self.IsCreated()) return;
    const backend = VulkanBackend.Of(engine_context);
    backend.mTextures.FreeImage(&backend.mMemory, &self.mPicture);
    backend.mTextures.FreeImage(&backend.mMemory, &self.mCopy);
}
