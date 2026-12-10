//! The Vulkan backend (Backend.zig), being built in steps (.claude/notes/vulkan-backend-plan.md). What it does so far:
//! the device (VulkanDevice), the window's images (VulkanSwapchain), frames, GPU memory (VulkanMemory: GPU Keep, the
//! frame ring and the upload room), and the bindless texture table (VulkanTextures), which textures and render targets
//! have their images in. It draws nothing yet: Present fills the window with one colour, and Draw and Clear only record
//! what a render needs before it draws (the copies of targets it shows of itself).
//!
//! Frames: FRAMES_IN_FLIGHT of them, each with its own command pool and buffer and "acquired" semaphore, taken in turn.
//! One timeline semaphore counts every submit, and each frame remembers the count its last submit signals, so whether
//! the GPU is done with a frame is a counter read. BeginFrame never waits on the GPU, as the loop wants
//! (Renderer.AcquireFrame): the frame up next still running, or no window image free, and it says no, having submitted
//! nothing
const std = @import("std");
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const Window = @import("../../../Windows/Window.zig");
const AtlasSlots = @import("../../../TextureManager/AtlasSlots.zig");
const Backend = @import("../../Backend.zig");
const TransformHandles = @import("../../TransformHandles.zig");
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanSwapchain = @import("VulkanSwapchain.zig");
pub const VulkanMemory = @import("VulkanMemory.zig");
const VulkanTextures = @import("VulkanTextures.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;
pub const Target = @import("VulkanTarget.zig");

const VulkanBackend = @This();

/// How many frames the CPU can record while the GPU still runs earlier ones: SDL_GPU's number, so the delay from input
/// to screen stays what it was
const FRAMES_IN_FLIGHT = 2;

/// What Present fills the window with until the backend draws (step 5)
const STAND_IN_COLOR = [4]f32{ 0.12, 0.14, 0.19, 1.0 };

const Frame = struct {
    mPool: c.VkCommandPool = null,
    mCmd: c.VkCommandBuffer = null,
    /// signaled when the frame's window image is free to draw into, which its submit waits on
    mAcquired: c.VkSemaphore = null,
    /// what the timeline reads once the GPU is done with the frame's last submit
    mDoneAt: u64 = 0,
};

/// The frame between BeginFrame and EndFrame
const Current = struct {
    /// the window image it draws into
    Image: u32,
    /// it was cleared, so the image is ready to copy into (TRANSFER_DST_OPTIMAL)
    Cleared: bool = false,
};

mDevice: VulkanDevice = .{},
mSwapchain: VulkanSwapchain = .{},
mMemory: VulkanMemory = .{},
mTextures: VulkanTextures = .{},
mFrames: [FRAMES_IN_FLIGHT]Frame = @splat(.{}),
/// Counts every submit: the GPU sets it to a submit's number once it's done with it
mTimeline: c.VkSemaphore = null,
/// How many submits there have been, the number the next one signals minus one
mSubmitted: u64 = 0,
/// The frame BeginFrame takes next
mFrameIndex: u32 = 0,
mCurrent: ?Current = null,

/// The engine's Vulkan backend, for the backend's own files that are only handed the engine context
pub fn Of(engine_context: *EngineContext) *VulkanBackend {
    return &engine_context.mRenderer.mBackend._Impl;
}

pub fn Init(self: *VulkanBackend, engine_context: *EngineContext) !void {
    errdefer self.Deinit(engine_context);
    const window: *c.SDL_Window = @ptrCast(engine_context.mAppWindow.GetNativeWindow());
    try self.mDevice.Init(engine_context.Scratch(), window);
    try self.mSwapchain.Init(&self.mDevice, PixelSize(window));
    try self.mMemory.Init(&self.mDevice, &engine_context.mGPUCounts, engine_context.Keep(), FRAMES_IN_FLIGHT);
    try self.mTextures.Init(&self.mDevice, engine_context.Keep());

    const device = &self.mDevice;
    const timeline_type = c.VkSemaphoreTypeCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
        .semaphoreType = c.VK_SEMAPHORE_TYPE_TIMELINE,
        .initialValue = 0,
    };
    const timeline_info = c.VkSemaphoreCreateInfo{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &timeline_type };
    try Vk.Check(device.mFns.vkCreateSemaphore(device.mDevice, &timeline_info, null, &self.mTimeline), "making the frame timeline");
    device.SetName(c.VK_OBJECT_TYPE_SEMAPHORE, self.mTimeline, "Frame timeline");

    for (&self.mFrames) |*frame| {
        const pool_info = c.VkCommandPoolCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            //emptied whole at the start of each of its frames (BeginFrame)
            .flags = c.VK_COMMAND_POOL_CREATE_TRANSIENT_BIT,
            .queueFamilyIndex = device.mQueueFamily,
        };
        try Vk.Check(device.mFns.vkCreateCommandPool(device.mDevice, &pool_info, null, &frame.mPool), "making a frame's command pool");
        const cmd_info = c.VkCommandBufferAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .commandPool = frame.mPool,
            .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        };
        try Vk.Check(device.mFns.vkAllocateCommandBuffers(device.mDevice, &cmd_info, &frame.mCmd), "making a frame's command buffer");
        const semaphore_info = c.VkSemaphoreCreateInfo{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        try Vk.Check(device.mFns.vkCreateSemaphore(device.mDevice, &semaphore_info, null, &frame.mAcquired), "making a frame's semaphore");
        device.SetName(c.VK_OBJECT_TYPE_COMMAND_POOL, frame.mPool, "Frame command pool");
        device.SetName(c.VK_OBJECT_TYPE_COMMAND_BUFFER, frame.mCmd, "Frame command buffer");
        device.SetName(c.VK_OBJECT_TYPE_SEMAPHORE, frame.mAcquired, "Frame window image acquired");
    }
}

/// After everything holding a texture id or a Target has let go of it. Lets go of whatever Init got to
pub fn Deinit(self: *VulkanBackend, engine_context: *EngineContext) void {
    const device = &self.mDevice;
    if (device.mDevice != null) {
        //a frame still open has its window image, and a semaphore about to be signaled: sent and presented, so both are
        //done with before they go
        if (self.mCurrent != null) self.EndFrame(engine_context) catch {};
        device.WaitIdle();
        //before the memory: what textures were left frees its Keep blocks
        self.mTextures.Deinit();
        self.mMemory.Deinit();
        for (&self.mFrames) |*frame| {
            if (frame.mAcquired != null) device.mFns.vkDestroySemaphore(device.mDevice, frame.mAcquired, null);
            //its command buffer goes with it
            if (frame.mPool != null) device.mFns.vkDestroyCommandPool(device.mDevice, frame.mPool, null);
        }
        if (self.mTimeline != null) device.mFns.vkDestroySemaphore(device.mDevice, self.mTimeline, null);
        self.mSwapchain.Deinit(device);
    }
    device.Deinit();
    self.* = .{};
}

//==================================frames==================================

pub fn SetPresentMode(self: *VulkanBackend, window: *Window, present_mode: Backend.PresentMode) bool {
    std.debug.assert(self.mCurrent == null);
    const size = PixelSize(@ptrCast(window.GetNativeWindow()));
    return self.mSwapchain.SetMode(&self.mDevice, present_mode, size) catch false;
}

pub fn BeginFrame(self: *VulkanBackend, window: *Window) bool {
    std.debug.assert(self.mCurrent == null);
    const device = &self.mDevice;
    const frame = &self.mFrames[self.mFrameIndex];

    //the GPU still on this frame's last submit: nothing to draw with yet
    var done: u64 = 0;
    Vk.Check(device.mFns.vkGetSemaphoreCounterValue(device.mDevice, self.mTimeline, &done), "reading the frame timeline") catch return false;
    //what was freed and waited for the GPU goes, whether or not a frame starts
    self.mMemory.Collect(done);
    self.mTextures.Collect(done);
    if (done < frame.mDoneAt) return false;

    const size = PixelSize(@ptrCast(window.GetNativeWindow()));
    if (size.Width == 0 or size.Height == 0) return false;
    if (self.mSwapchain.NeedsRemake(size)) {
        self.mSwapchain.Remake(device, size) catch return false;
        if (self.mSwapchain.mStale) return false;
    }

    var image: u32 = 0;
    const acquired = device.mFns.vkAcquireNextImageKHR(device.mDevice, self.mSwapchain.mSwapchain, 0, frame.mAcquired, null, &image);
    switch (acquired) {
        c.VK_SUCCESS => {},
        //the image is ours and has to be presented: the swapchain is made again after
        c.VK_SUBOPTIMAL_KHR => self.mSwapchain.mStale = true,
        c.VK_NOT_READY, c.VK_TIMEOUT => return false,
        c.VK_ERROR_OUT_OF_DATE_KHR => {
            self.mSwapchain.mStale = true;
            return false;
        },
        else => {
            Vk.Check(acquired, "taking a window image") catch {};
            return false;
        },
    }

    //from here the frame has to be sent, or its semaphore is left signaled with nothing waiting on it. These two only
    //fail out of memory, and then nothing is drawn but the window image still goes back
    Vk.Check(device.mFns.vkResetCommandPool(device.mDevice, frame.mPool, 0), "emptying a frame's command pool") catch {};
    const begin_info = c.VkCommandBufferBeginInfo{
        .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    Vk.Check(device.mFns.vkBeginCommandBuffer(frame.mCmd, &begin_info), "starting a frame's command buffer") catch {};
    //the GPU is done with this frame's part of the ring too
    self.mMemory.StartFrame(self.mFrameIndex);
    self.mCurrent = .{ .Image = image };
    return true;
}

pub fn EndFrame(self: *VulkanBackend, _: *EngineContext) !void {
    const device = &self.mDevice;
    const frame = &self.mFrames[self.mFrameIndex];
    const current = self.mCurrent.?;
    defer self.mCurrent = null;

    //a frame that put nothing in the window shows black, as an image that was never drawn into can hold anything
    if (!current.Cleared) self.ClearWindow(.{ 0, 0, 0, 1 });
    //uploads and new images made since anything was last recorded go in this submit, as their memory expects
    self.mTextures.Flush(frame.mCmd);
    self.mTextures.DropShownCopies();
    const image = self.mSwapchain.mImages[current.Image];
    Barrier(device, frame.mCmd, image, .{
        .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .srcAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        //the present waits on the frame's semaphore, signaled once everything is done, so nothing waits here
        .dstStageMask = c.VK_PIPELINE_STAGE_2_NONE,
        .dstAccessMask = 0,
        .oldLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .newLayout = c.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
    });
    try Vk.Check(device.mFns.vkEndCommandBuffer(frame.mCmd), "finishing a frame's command buffer");

    const rendered = self.mSwapchain.mRendered[current.Image];
    const wait = c.VkSemaphoreSubmitInfo{
        .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
        .semaphore = frame.mAcquired,
        //the first thing a frame does to its image is a copy (ClearWindow's barrier waits at the same stage)
        .stageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
    };
    const signals = [_]c.VkSemaphoreSubmitInfo{
        .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .semaphore = rendered, .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT },
        .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .semaphore = self.mTimeline, .value = self.mSubmitted + 1, .stageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT },
    };
    const cmd_info = c.VkCommandBufferSubmitInfo{ .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = frame.mCmd };
    const submit = c.VkSubmitInfo2{
        .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
        .waitSemaphoreInfoCount = 1,
        .pWaitSemaphoreInfos = &wait,
        .commandBufferInfoCount = 1,
        .pCommandBufferInfos = &cmd_info,
        .signalSemaphoreInfoCount = signals.len,
        .pSignalSemaphoreInfos = &signals,
    };
    try Vk.Check(device.mFns.vkQueueSubmit2(device.mQueue, 1, &submit, null), "sending a frame to the GPU");
    self.mSubmitted += 1;
    frame.mDoneAt = self.mSubmitted;
    self.mMemory.mNextSubmit = self.mSubmitted + 1;
    self.mFrameIndex = (self.mFrameIndex + 1) % FRAMES_IN_FLIGHT;

    const present_info = c.VkPresentInfoKHR{
        .sType = c.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
        .waitSemaphoreCount = 1,
        .pWaitSemaphores = &rendered,
        .swapchainCount = 1,
        .pSwapchains = &self.mSwapchain.mSwapchain,
        .pImageIndices = &current.Image,
    };
    const presented = device.mFns.vkQueuePresentKHR(device.mQueue, &present_info);
    switch (presented) {
        c.VK_SUCCESS => {},
        c.VK_SUBOPTIMAL_KHR, c.VK_ERROR_OUT_OF_DATE_KHR => self.mSwapchain.mStale = true,
        else => try Vk.Check(presented, "presenting a frame"),
    }
}

/// Puts `target`'s picture in the window. For now (until step 5 draws) it fills the window with one colour
pub fn Present(self: *VulkanBackend, target: *Target) void {
    _ = target;
    self.ClearWindow(STAND_IN_COLOR);
}

/// Fills the frame's window image with `color`, leaving it ready to copy into
fn ClearWindow(self: *VulkanBackend, color: [4]f32) void {
    const device = &self.mDevice;
    const cmd = self.FrameCmd();
    const current = &self.mCurrent.?;
    const image = self.mSwapchain.mImages[current.Image];
    if (!current.Cleared) {
        //what it held before doesn't matter, and the frame's semaphore wait (EndFrame) is at this stage
        Barrier(device, cmd, image, .{
            .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
            .srcAccessMask = 0,
            .dstStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
            .dstAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            .oldLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        });
    }
    const clear_value = c.VkClearColorValue{ .float32 = color };
    const range = WholeImage();
    device.mFns.vkCmdClearColorImage(cmd, image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &clear_value, 1, &range);
    current.Cleared = true;
}

/// The frame's command buffer, with what new images need done recorded first (VulkanTextures.Flush), so anything
/// recorded after can read them. Only between BeginFrame and EndFrame
fn FrameCmd(self: *VulkanBackend) c.VkCommandBuffer {
    const cmd = self.mFrames[self.mFrameIndex].mCmd;
    self.mTextures.Flush(cmd);
    return cmd;
}

/// A barrier over all of `image` (one colour level and layer), moving it between layouts
fn Barrier(device: *VulkanDevice, cmd: c.VkCommandBuffer, image: c.VkImage, info: VulkanTextures.BarrierInfo) void {
    VulkanTextures.PipelineBarrier(device, cmd, &.{VulkanTextures.ImageBarrier(image, info)});
}

fn WholeImage() c.VkImageSubresourceRange {
    return VulkanTextures.WholeImage();
}

/// The window's size in pixels, which its images are made at
fn PixelSize(window: *c.SDL_Window) VulkanSwapchain.Size {
    var width: c_int = 0;
    var height: c_int = 0;
    _ = c.SDL_GetWindowSizeInPixels(window, &width, &height);
    return .{ .Width = @intCast(@max(width, 0)), .Height = @intCast(@max(height, 0)) };
}

//==================================textures==================================

/// An image of its own in the texture table, its pixels copied in with the frame's next commands. Its id is its place
pub fn RegisterTexture(self: *VulkanBackend, _: *EngineContext, pixels: ?*const anyopaque, width: usize, height: usize, owner: GPUCounts.Owner) !Backend.TextureId {
    return self.mTextures.Register(&self.mMemory, pixels, width, height, owner);
}

pub fn UnregisterTexture(self: *VulkanBackend, _: *EngineContext, id: Backend.TextureId) void {
    self.mTextures.Unregister(&self.mMemory, id);
}

/// The bytes its image takes in GPU memory, padding included
pub fn TextureBytes(self: *const VulkanBackend, id: Backend.TextureId) u64 {
    return self.mTextures.TextureBytes(id);
}

/// No atlas: textures are their own images here
pub fn AtlasUsage(_: *const VulkanBackend) ?AtlasSlots.AtlasUsage {
    return null;
}

/// The target's own place in the table, read where it is: what it was last drawn with, as the GPU runs the frame's
/// renders in order. A render showing the target it draws into (`drawing_into`) reads its copy instead, copied at the
/// render's start, so it shows the previous picture rather than half of the one being drawn
pub fn ShownId(self: *VulkanBackend, engine_context: *EngineContext, target: *Target, drawing_into: ?*const Target) !?Backend.TextureId {
    if (!target.IsCreated()) return null;
    if (drawing_into != target) return target.mPicture.Slot;
    const copy = try target.ShownCopy(engine_context);
    try self.mTextures.AddShownCopy(target.mPicture, copy);
    return copy.Slot;
}

//==================================drawing (step 5)==================================

/// Only what a render records before it draws so far: the copies of targets it shows of itself
pub fn Clear(self: *VulkanBackend, _: *Target, _: [4]f32) void {
    self.mTextures.RecordShownCopies(self.FrameCmd());
}

/// Only what a render records before it draws so far: the copies of targets it shows of itself
pub fn Draw(self: *VulkanBackend, _: *EngineContext, _: *Target, _: Backend.DrawData) !void {
    self.mTextures.RecordShownCopies(self.FrameCmd());
}

pub fn InitHandles(_: *VulkanBackend, _: *EngineContext) !void {}

pub fn DrawHandles(_: *VulkanBackend, _: *Target, _: *const TransformHandles.Uniform) void {}
