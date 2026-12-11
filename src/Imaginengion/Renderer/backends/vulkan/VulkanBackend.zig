//! The Vulkan backend (Backend.zig), being built in steps (.claude/notes/vulkan-backend-plan.md): the device
//! (VulkanDevice), the window's images (VulkanSwapchain), frames, GPU memory (VulkanMemory: GPU Keep, the frame ring and
//! the upload room), the bindless texture table (VulkanTextures), which textures and render targets have their images
//! in, and drawing: each layer's pass as its kernels (VulkanPipelines, PassPlan.StepOf) over the ray queue
//! (VulkanRayQueue, laid out in the pass memory each render: VulkanPassMemory), reading the render's data where it was
//! written in the frame's GPU Scratch, through sets made for the frame (VulkanFrameSets). While the Profiler's GPU tree runs, the GPU times its own work (VulkanTimings).
//!
//! Every command of a frame goes in its one command buffer, in the order the engine asks: renders, then the window's
//! picture. A render starts after everything recorded before it (one barrier), and each of its kernels after the one
//! before (another), as each reads what the one before wrote. Render targets stay in GENERAL throughout.
//!
//! Frames: FRAMES_IN_FLIGHT of them, each with its own command pool and buffer and "acquired" semaphore, taken in turn.
//! One timeline semaphore counts every submit, and each frame remembers the count its last submit signals, so whether
//! the GPU is done with a frame is a counter read. BeginFrame never waits on the GPU, as the loop wants
//! (Renderer.AcquireFrame): the frame up next still running, or no window image free, and it says no, having submitted
//! nothing
const std = @import("std");
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const Profiler = @import("../../../Core/Profiler.zig");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const Window = @import("../../../Windows/Window.zig");
const AtlasSlots = @import("../../../TextureManager/AtlasSlots.zig");
const Backend = @import("../../Backend.zig");
const Renderer = @import("../../Renderer.zig");
const PassPlan = @import("../../PassPlan.zig");
const ScreenFit = @import("../../ScreenFit.zig");
const RayQueue = @import("../../SDFRayMarcher.zig").RayQueue;
const TransformHandles = @import("../../TransformHandles.zig");
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanSwapchain = @import("VulkanSwapchain.zig");
pub const VulkanMemory = @import("VulkanMemory.zig");
const VulkanTextures = @import("VulkanTextures.zig");
const VulkanScratch = @import("VulkanScratch.zig");
const VulkanPipelines = @import("VulkanPipelines.zig");
const VulkanRayQueue = @import("VulkanRayQueue.zig");
const VulkanPassMemory = @import("VulkanPassMemory.zig");
const VulkanFrameSets = @import("VulkanFrameSets.zig");
const VulkanTimings = @import("VulkanTimings.zig");
const Region = VulkanFrameSets.Region;
const Vk = @import("Vk.zig");
const c = Vk.c;
pub const Target = @import("VulkanTarget.zig");

const VulkanBackend = @This();

/// How many frames the CPU can record while the GPU still runs earlier ones: the old SDL_GPU backend's number, so the
/// delay from input to screen stayed what it was
const FRAMES_IN_FLIGHT = 2;

/// The least a block of a render's data takes in GPU Scratch: a descriptor can't point at nothing, so an empty list
/// still takes this much
const MIN_PUT: u64 = 16;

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
    /// the image is ready to copy into (TRANSFER_DST_OPTIMAL)
    Ready: bool = false,
    /// something was put in it: a picture, or a clear
    Written: bool = false,
};

mDevice: VulkanDevice = .{},
mSwapchain: VulkanSwapchain = .{},
mMemory: VulkanMemory = .{},
mTextures: VulkanTextures = .{},
mPipelines: VulkanPipelines = .{},
/// What only one step of a frame needs (VulkanPassMemory): today a render's ray queue
mPassMemory: VulkanPassMemory = .{},
mRayQueue: VulkanRayQueue = .{},
mFrameSets: VulkanFrameSets = .{},
mTimings: VulkanTimings = .{},
/// How much GPU Scratch renders took a frame, by the owner of their target, for the editor to set against a game's
/// Scratch MB (ScratchPeak)
mScratchUse: VulkanScratch.ScratchUse = .{},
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
    const pipelines_start = std.Io.Timestamp.now(engine_context.Io(), .awake);
    try self.mPipelines.Init(&self.mDevice, self.mTextures.mLayout, engine_context.Keep(), engine_context.mJobPool);
    //a long time means the driver had them to compile, not cached from an earlier run
    std.log.info("Vulkan: the kernels' pipelines took {d} ms to make", .{pipelines_start.untilNow(engine_context.Io(), .awake).toMilliseconds()});
    self.mFrameSets.Init(&self.mDevice, engine_context.Keep(), FRAMES_IN_FLIGHT);
    try self.mTimings.Init(&self.mDevice, FRAMES_IN_FLIGHT);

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
        self.mTimings.Deinit();
        self.mFrameSets.Deinit();
        self.mPipelines.Deinit();
        //before the memory: the pass memory and what textures were left free their Keep blocks
        self.mPassMemory.Deinit(&self.mMemory);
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
    //the frame's work last time round, its times all written now, before anything else can go wrong
    self.mTimings.Read(self.mFrameIndex, &Profiler.gGPU);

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
    //the GPU is done with this frame's part of the ring too, and its sets
    self.mMemory.StartFrame(self.mFrameIndex);
    self.mFrameSets.StartFrame(self.mFrameIndex);
    self.mTimings.StartFrame(frame.mCmd, self.mFrameIndex, &Profiler.gGPU);
    self.mCurrent = .{ .Image = image };
    return true;
}

pub fn EndFrame(self: *VulkanBackend, _: *EngineContext) !void {
    const device = &self.mDevice;
    const frame = &self.mFrames[self.mFrameIndex];
    const current = self.mCurrent.?;
    defer self.mCurrent = null;

    //a frame that put nothing in the window shows black, as an image that was never drawn into can hold anything
    if (!current.Written) self.ClearWindow(.{ 0, 0, 0, 1 });
    self.mScratchUse.EndFrame();
    //uploads and new images made since anything was last recorded go in this submit, as their memory expects
    self.FlushUploads(frame.mCmd);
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
    self.mTimings.EndFrame(frame.mCmd);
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

/// Puts `target`'s picture in the window, centered and as big as fits at its own shape: the whole window when it is the
/// window's shape, otherwise with black around it (a game's black bars, ScreenFit.InWindow). A copy, nearest pixel
pub fn Present(self: *VulkanBackend, target: *Target) void {
    //nothing to show: the frame ends black
    if (!target.IsCreated()) return;
    const device = &self.mDevice;
    const cmd = self.FrameCmd();
    device.BeginLabel(cmd, "Present");
    defer device.EndLabel(cmd);
    self.mTimings.Begin(cmd, .Present);
    defer self.mTimings.End(cmd);
    const extent = self.mSwapchain.mExtent;
    const rect = ScreenFit.InWindow(target.mPicture.Width, target.mPicture.Height, extent.width, extent.height);
    if (rect.Width == 0 or rect.Height == 0) return;
    //the clear is what the bars are
    if (rect.Covers) self.ReadyWindow(cmd) else self.ClearWindow(.{ 0, 0, 0, 1 });
    //the picture finished, and the window's clear, before the copy
    AfterEverything(device, cmd, c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, c.VK_ACCESS_2_TRANSFER_READ_BIT | c.VK_ACCESS_2_TRANSFER_WRITE_BIT);
    const layers = c.VkImageSubresourceLayers{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .mipLevel = 0, .baseArrayLayer = 0, .layerCount = 1 };
    const blit = c.VkImageBlit{
        .srcSubresource = layers,
        .srcOffsets = .{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = @intCast(target.mPicture.Width), .y = @intCast(target.mPicture.Height), .z = 1 } },
        .dstSubresource = layers,
        .dstOffsets = .{
            .{ .x = @intCast(rect.X), .y = @intCast(rect.Y), .z = 0 },
            .{ .x = @intCast(rect.X + rect.Width), .y = @intCast(rect.Y + rect.Height), .z = 1 },
        },
    };
    const image = self.mSwapchain.mImages[self.mCurrent.?.Image];
    device.mFns.vkCmdBlitImage(cmd, target.mPicture.Image, c.VK_IMAGE_LAYOUT_GENERAL, image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &blit, c.VK_FILTER_NEAREST);
    self.mCurrent.?.Written = true;
}

/// Fills the frame's window image with `color`, leaving it ready to copy into
fn ClearWindow(self: *VulkanBackend, color: [4]f32) void {
    const device = &self.mDevice;
    const cmd = self.FrameCmd();
    self.ReadyWindow(cmd);
    const image = self.mSwapchain.mImages[self.mCurrent.?.Image];
    const clear_value = c.VkClearColorValue{ .float32 = color };
    const range = WholeImage();
    device.mFns.vkCmdClearColorImage(cmd, image, c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &clear_value, 1, &range);
    self.mCurrent.?.Written = true;
}

/// The frame's window image into TRANSFER_DST_OPTIMAL, the first time anything goes in it this frame
fn ReadyWindow(self: *VulkanBackend, cmd: c.VkCommandBuffer) void {
    const current = &self.mCurrent.?;
    if (current.Ready) return;
    //what it held before doesn't matter, and the frame's semaphore wait (EndFrame) is at this stage
    Barrier(&self.mDevice, cmd, self.mSwapchain.mImages[current.Image], .{
        .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .srcAccessMask = 0,
        .dstStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .dstAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .oldLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
    });
    current.Ready = true;
}

/// The frame's command buffer, with what new images need done recorded first (VulkanTextures.Flush), so anything
/// recorded after can read them. Only between BeginFrame and EndFrame
fn FrameCmd(self: *VulkanBackend) c.VkCommandBuffer {
    const cmd = self.mFrames[self.mFrameIndex].mCmd;
    self.FlushUploads(cmd);
    return cmd;
}

/// What new images need done before anything reads them (VulkanTextures.Flush), timed as uploads when there is any
fn FlushUploads(self: *VulkanBackend, cmd: c.VkCommandBuffer) void {
    if (!self.mTextures.HasPending()) return;
    self.mTimings.Begin(cmd, .Uploads);
    defer self.mTimings.End(cmd);
    self.mTextures.Flush(cmd);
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

/// No atlas: textures are their own images here (a backend with one: TextureManager/AtlasSlots.zig)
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

//==================================drawing==================================

/// Fills the whole target with `color`, for a render named `name` with nothing to draw
pub fn Clear(self: *VulkanBackend, target: *Target, name: Backend.RenderName, color: [4]f32) void {
    //nothing is drawn, so nothing reads what it shows
    self.mTextures.DropShownCopies();
    if (!target.IsCreated()) return;
    const device = &self.mDevice;
    const cmd = self.FrameCmd();
    device.BeginLabel(cmd, "Clear");
    defer device.EndLabel(cmd);
    self.mTimings.BeginRender(cmd, name, target.mOwner);
    defer self.mTimings.EndRender(cmd);
    AfterEverything(device, cmd, c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, c.VK_ACCESS_2_TRANSFER_WRITE_BIT);
    const clear_value = c.VkClearColorValue{ .float32 = color };
    const range = WholeImage();
    device.mFns.vkCmdClearColorImage(cmd, target.mPicture.Image, c.VK_IMAGE_LAYOUT_GENERAL, &clear_value, 1, &range);
}

/// One render, named `name`: after everything before it in the frame, the targets it shows of itself copied, the queue
/// emptied, then the overlay layer's pass, and the game layer's under it
pub fn Draw(self: *VulkanBackend, _: *EngineContext, target: *Target, name: Backend.RenderName, data: Backend.DrawData) !void {
    const zone = Tracy.ZoneInit("VulkanBackend::Draw", @src());
    defer zone.Deinit();
    std.debug.assert(target.IsCreated());
    const device = &self.mDevice;
    const cmd = self.FrameCmd();
    device.BeginLabel(cmd, "Draw");
    defer device.EndLabel(cmd);
    self.mTimings.BeginRender(cmd, name, target.mOwner);
    defer self.mTimings.EndRender(cmd);
    const taken = self.mMemory.mScratch.mFrameTaken;
    defer self.mScratchUse.Add(target.mOwner, self.mMemory.mScratch.mFrameTaken - taken);

    //other renders earlier in the frame, which this one may read (a target it shows) or draw over (its own target, the
    //queue), and the uploads and new images it may read
    AfterEverything(device, cmd, c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, c.VK_ACCESS_2_MEMORY_READ_BIT | c.VK_ACCESS_2_MEMORY_WRITE_BIT);
    self.mTextures.RecordShownCopies(cmd);
    try self.mRayQueue.Fit(&self.mPassMemory, &self.mMemory, target.mPicture.Width * target.mPicture.Height);
    self.mRayQueue.Reset(device, cmd);
    VulkanTextures.MemoryBarrier(device, cmd, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
        .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .srcAccessMask = c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .dstStageMask = KERNEL_STAGES,
        .dstAccessMask = KERNEL_ACCESSES,
    });

    //what both layers' passes read: the shadings, and the target and queue
    const shadings = [2]Region{ try self.Put(data.SurfShadings), try self.Put(data.MedShadings) };
    const target_set = try self.mFrameSets.Make(self.mPipelines.mTargetLayout);
    self.mFrameSets.WriteStorageImage(target_set, 0, target.mPicture.View);
    self.mFrameSets.WriteBuffers(target_set, 1, c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, &self.mRayQueue.Regions());

    if (data.Overlay) |layer| try self.DrawLayer(cmd, target, target_set, .Overlay, layer, shadings, "Draw - Overlay");
    //under an overlay it reads what that pass wrote, which the barrier after each kernel waits for
    if (data.Game) |layer| try self.DrawLayer(cmd, target, target_set, .Game, layer, shadings, "Draw - Game");
}

/// One layer's pass: its data written where the shaders read it, then its kernels in order (PassPlan.StepOf), each
/// after the one before. First runs a thread per pixel, the rest as many as the counters the one before counted up say
fn DrawLayer(self: *VulkanBackend, cmd: c.VkCommandBuffer, target: *const Target, target_set: c.VkDescriptorSet, layer_kind: RayQueue.Layer, layer: Backend.LayerData, shadings: [2]Region, comptime label: [:0]const u8) !void {
    const zone = Tracy.ZoneInit("VulkanBackend::DrawLayer", @src());
    defer zone.Deinit();
    const device = &self.mDevice;
    const frame_sets = &self.mFrameSets;
    device.BeginLabel(cmd, label);
    defer device.EndLabel(cmd);
    self.mTimings.Begin(cmd, if (layer_kind == .Overlay) .OverlayPass else .GamePass);
    defer self.mTimings.End(cmd);

    const data_set = try frame_sets.Make(self.mPipelines.mDataLayout);
    const regions = [VulkanPipelines.DATA_BUFFERS]Region{
        shadings[0],
        shadings[1],
        try self.Put(layer.Shapes),
        try self.Put(layer.Surfaces),
        try self.Put(layer.Masks),
        try self.Put(layer.BVHNodes),
        try self.Put(layer.Instrs),
        try self.Put(layer.Parts),
    };
    frame_sets.WriteBuffers(data_set, 1, c.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, &regions);

    //every kernel's lists one after another, as far apart as a uniform's offsets have to be, each kernel bound at its own
    const count = PassPlan.KernelCount(layer.Variant, layer.SeeThroughSurfaces);
    const stride = std.mem.alignForward(u64, @sizeOf(RayQueue.Lists), device.mProperties.limits.minUniformBufferOffsetAlignment);
    const lists = try self.mMemory.Scratch(stride * count);
    for (0..count) |step| {
        const step_lists = PassPlan.StepOf(step, layer.Variant, layer.SeeThroughSurfaces, layer_kind, self.mRayQueue.mLayout.Capacity).Lists;
        @memcpy(lists.Bytes()[step * stride ..][0..@sizeOf(RayQueue.Lists)], std.mem.asBytes(&step_lists));
    }
    const uniform_set = try frame_sets.Make(self.mPipelines.mUniformLayout);
    frame_sets.WriteBuffers(uniform_set, 0, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, &.{try self.PutOne(layer.PushConstants)});
    frame_sets.WriteBuffers(uniform_set, 1, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC, &.{.{ .Buffer = lists.Buffer, .Offset = lists.Offset, .Range = @sizeOf(RayQueue.Lists) }});
    frame_sets.WriteBuffers(uniform_set, 2, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, &.{try self.PutOne(Renderer.LightsUniform.Of(layer.Lights))});

    //every kernel shares the layout, so these stay bound from one to the next
    const layout = self.mPipelines.mLayout;
    const sets = [_]c.VkDescriptorSet{ data_set, target_set };
    device.mFns.vkCmdBindDescriptorSets(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, sets.len, &sets, 0, null);
    device.mFns.vkCmdBindDescriptorSets(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, layout, VulkanTextures.SET, 1, &self.mTextures.mSet, 0, null);
    for (0..count) |step| {
        const kernel = PassPlan.StepOf(step, layer.Variant, layer.SeeThroughSurfaces, layer_kind, self.mRayQueue.mLayout.Capacity);
        self.mTimings.BeginKernel(cmd, kernel.Kernel);
        device.mFns.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, self.mPipelines.Get(layer_kind, kernel.Kernel, layer.Variant));
        const offset: u32 = @intCast(step * stride);
        device.mFns.vkCmdBindDescriptorSets(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, layout, 2, 1, &uniform_set, 1, &offset);
        if (kernel.Kernel == .First) {
            device.mFns.vkCmdDispatch(cmd, DivCeil(target.mPicture.Width, PassPlan.FIRST_GROUP_SIZE), DivCeil(target.mPicture.Height, PassPlan.FIRST_GROUP_SIZE), 1);
        } else {
            const counter = self.mRayQueue.CounterAt(kernel.Lists.In);
            device.mFns.vkCmdDispatchIndirect(cmd, counter.Buffer, counter.Offset);
        }
        self.mTimings.End(cmd);
        //the next kernel reads what this one wrote, and its group counts from the counters it counted up
        VulkanTextures.MemoryBarrier(device, cmd, .{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
            .srcStageMask = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT,
            .srcAccessMask = c.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT,
            .dstStageMask = KERNEL_STAGES,
            .dstAccessMask = KERNEL_ACCESSES,
        });
    }
}

pub fn InitHandles(self: *VulkanBackend, engine_context: *EngineContext) !void {
    try self.mPipelines.InitHandles(engine_context.Keep());
}

/// Paints `uniform`'s handles over `target`, after whatever drew it: a thread per pixel of the uniform's rectangle.
/// Nothing happens before InitHandles, or for an empty rectangle
pub fn DrawHandles(self: *VulkanBackend, target: *Target, uniform: *const TransformHandles.Uniform) void {
    if (self.mPipelines.mHandles == null or !target.IsCreated() or uniform.RectWidth == 0 or uniform.RectHeight == 0) return;
    self.RecordHandles(target, uniform) catch |err| std.log.err("Vulkan: the move handles couldn't be drawn: {s}", .{@errorName(err)});
}

fn RecordHandles(self: *VulkanBackend, target: *Target, uniform: *const TransformHandles.Uniform) !void {
    const device = &self.mDevice;
    const cmd = self.FrameCmd();
    device.BeginLabel(cmd, "Draw - Transform Handles");
    defer device.EndLabel(cmd);
    self.mTimings.Begin(cmd, .Handles);
    defer self.mTimings.End(cmd);
    const taken = self.mMemory.mScratch.mFrameTaken;
    defer self.mScratchUse.Add(target.mOwner, self.mMemory.mScratch.mFrameTaken - taken);

    //it paints over what the render before it drew
    AfterEverything(device, cmd, c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT, c.VK_ACCESS_2_SHADER_STORAGE_READ_BIT | c.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT);
    const target_set = try self.mFrameSets.Make(self.mPipelines.mTargetLayout);
    self.mFrameSets.WriteStorageImage(target_set, 0, target.mPicture.View);
    const uniform_set = try self.mFrameSets.Make(self.mPipelines.mHandlesUniformLayout);
    self.mFrameSets.WriteBuffers(uniform_set, 0, c.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, &.{try self.PutOne(uniform.*)});
    device.mFns.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, self.mPipelines.mHandles);
    const sets = [_]c.VkDescriptorSet{ target_set, uniform_set };
    device.mFns.vkCmdBindDescriptorSets(cmd, c.VK_PIPELINE_BIND_POINT_COMPUTE, self.mPipelines.mHandlesLayout, 1, sets.len, &sets, 0, null);
    device.mFns.vkCmdDispatch(cmd, DivCeil(uniform.RectWidth, TransformHandles.GROUP_SIZE), DivCeil(uniform.RectHeight, TransformHandles.GROUP_SIZE), 1);
}

//==================================video memory==================================

/// From VK_EXT_memory_budget (VulkanMemory.DriverUsage), null on a GPU without it. Its use is the application's on
/// some drivers (NVIDIA's: what Windows counts, whatever made it) and only Vulkan's memory on others (AMD's)
pub fn DriverVideo(self: *const VulkanBackend) ?GPUCounts.DriverUsage {
    return self.mMemory.DriverUsage();
}

//==================================GPU times==================================

pub fn GPUTimes(self: *const VulkanBackend) ?Backend.GPUTiming {
    if (!self.mTimings.CanTime()) return null;
    return .{ .Missed = self.mTimings.mLastMissed };
}

//==================================GPU Scratch use==================================

/// The most GPU Scratch one frame's renders into `owner`'s targets took (a whole frame's for null)
pub fn ScratchPeak(self: *const VulkanBackend, owner: ?GPUCounts.Owner) u64 {
    return self.mScratchUse.PeakOf(owner);
}

/// The GPU Scratch one frame of a game gets with a Scratch MB of `scratch_mb`: its part of the buffer
pub fn ScratchFrameRoom(self: *const VulkanBackend, scratch_mb: u32) u64 {
    return VulkanScratch.SetPartSize(@as(u64, scratch_mb) * 1024 * 1024, FRAMES_IN_FLIGHT, self.mMemory.mScratch.mAlignment);
}

//==================================helpers==================================

/// What a kernel waits for of the one before: its writes to the target and queue, and the counters it dispatches from
const KERNEL_STAGES = c.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT | c.VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT;
const KERNEL_ACCESSES = c.VK_ACCESS_2_SHADER_STORAGE_READ_BIT | c.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT | c.VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT;

/// A barrier after everything recorded before it in the frame, before `stages`' `accesses`
fn AfterEverything(device: *const VulkanDevice, cmd: c.VkCommandBuffer, stages: c.VkPipelineStageFlags2, accesses: c.VkAccessFlags2) void {
    VulkanTextures.MemoryBarrier(device, cmd, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
        .srcStageMask = c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .srcAccessMask = c.VK_ACCESS_2_MEMORY_WRITE_BIT,
        .dstStageMask = stages,
        .dstAccessMask = accesses,
    });
}

/// `items` as they are into the frame's GPU Scratch, where the shaders read them. At least MIN_PUT bytes
fn Put(self: *VulkanBackend, items: anytype) !Region {
    return self.PutBytes(std.mem.sliceAsBytes(items));
}

/// One `value` into the frame's GPU Scratch (Put)
fn PutOne(self: *VulkanBackend, value: anytype) !Region {
    return self.PutBytes(std.mem.asBytes(&value));
}

fn PutBytes(self: *VulkanBackend, bytes: []const u8) !Region {
    const block = try self.mMemory.Scratch(@max(bytes.len, MIN_PUT));
    @memcpy(block.Bytes()[0..bytes.len], bytes);
    return .{ .Buffer = block.Buffer, .Offset = block.Offset, .Range = block.Size };
}

fn DivCeil(value: u32, divisor: u32) u32 {
    return (value + divisor - 1) / divisor;
}
