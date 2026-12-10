//! The SDL_GPU backend (Backend.zig): everything on SDL's GPU API, which runs on Vulkan here. Textures live in one atlas
//! (SGTextureManager) and a texture's id is its atlas handle; a render target a quad shows is copied into an atlas slot
//! of its own by each render that shows it. A render's layers and shadings go up in one copy pass at the start of its
//! Draw, then each layer's pass runs as kernels (RayQueue): First, Overflow, then rounds of FindNext and ColorNext, each a
//! compute pass of its own, since each reads what the one before wrote.
//! The backend's own files reach it from the engine context through Of and Device
const std = @import("std");
const sdl = @import("../../../Core/CImports.zig").sdl;
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const BVH = @import("../../../Core/BVH.zig");
const Window = @import("../../../Windows/Window.zig");
const AtlasSlots = @import("../../../TextureManager/AtlasSlots.zig");
const Backend = @import("../../Backend.zig");
const Renderer = @import("../../Renderer.zig");
const Renderer2D = @import("../../Renderer2D.zig");
const SDFProgram = @import("../../SDFProgram.zig");
const RayQueue = @import("../../SDFRayMarcher.zig").RayQueue;
const TransformHandles = @import("../../TransformHandles.zig");

const SDLPlatform = @import("SDLPlatform.zig");
const SGTextureManager = @import("SGTextureManager.zig");
const SDFPipelines = @import("SDFPipeline.zig");
const SDFPipeline = SDFPipelines.SDFPipeline;
const Kernel = SDFPipelines.Kernel;
const HandlesPipeline = @import("HandlesPipeline.zig");
const SDFRayQueue = @import("SDFRayQueue.zig");
const SSBO = @import("SDLGPUSSBO.zig");
const SDLResources = @import("SDLResources.zig");
pub const Target = @import("SDLTarget.zig");

const SDLGPUBackend = @This();

/// One layer's storage buffers (SDFSharedData.zig's set 0, after the two shadings), which its data goes up into at the
/// start of each render that draws it
const LayerBuffers = struct {
    mShapes: SSBO = .empty,
    mSurfaces: SSBO = .empty,
    mMasks: SSBO = .empty,
    mNodes: SSBO = .empty,
    mInstrs: SSBO = .empty,
    mParts: SSBO = .empty,

    /// `layer` names the layer they are for, at the front of their names ("Game layer shapes")
    fn Init(self: *LayerBuffers, engine_context: *EngineContext, comptime layer: []const u8) void {
        self.mShapes.Init(engine_context, layer ++ " shapes", @sizeOf(Renderer2D.ShapeData) * 100, 2);
        self.mSurfaces.Init(engine_context, layer ++ " surfaces", @sizeOf(Renderer2D.ShapeSurface) * 100, 3);
        self.mMasks.Init(engine_context, layer ++ " masks", @sizeOf(SDFProgram.MaskData) * 16, 4);
        //a tree over 100 shapes in leaves of up to 4 is around 50 to 70 nodes
        self.mNodes.Init(engine_context, layer ++ " BVH nodes", @sizeOf(BVH.Node) * 64, 5);
        //a one shape mask is one instruction and one part
        self.mInstrs.Init(engine_context, layer ++ " mask instructions", @sizeOf(SDFProgram.Instr) * 16, 6);
        self.mParts.Init(engine_context, layer ++ " mask parts", @sizeOf(SDFProgram.Part) * 16, 7);
    }

    fn Deinit(self: *LayerBuffers, engine_context: *EngineContext) void {
        inline for (.{ &self.mShapes, &self.mSurfaces, &self.mMasks, &self.mNodes, &self.mInstrs, &self.mParts }) |buffer| buffer.Deinit(engine_context);
    }

    fn Upload(self: *LayerBuffers, engine_context: *EngineContext, copy_pass: *sdl.SDL_GPUCopyPass, layer: Backend.LayerData) void {
        Put(&self.mShapes, engine_context, copy_pass, layer.Shapes);
        Put(&self.mSurfaces, engine_context, copy_pass, layer.Surfaces);
        Put(&self.mMasks, engine_context, copy_pass, layer.Masks);
        Put(&self.mNodes, engine_context, copy_pass, layer.BVHNodes);
        Put(&self.mInstrs, engine_context, copy_pass, layer.Instrs);
        Put(&self.mParts, engine_context, copy_pass, layer.Parts);
    }

    fn Bind(self: LayerBuffers, pass: *sdl.SDL_GPUComputePass) void {
        inline for (.{ self.mShapes, self.mSurfaces, self.mMasks, self.mNodes, self.mInstrs, self.mParts }) |buffer| buffer.Bind(pass);
    }
};

/// A render target a quad shows (ShownId), copied into its atlas slot at the start of the render's Draw
const ShownCopy = struct {
    Source: *sdl.SDL_GPUTexture,
    Slot: u32,
    Width: usize,
    Height: usize,
};

mPlatform: SDLPlatform = .{},
/// What each texture and buffer it made was counted as on GPUCounts (SDLResources), by address
mResources: SDLResources = .{},
mAtlas: SGTextureManager = .{},
mOverlayPipeline: SDFPipeline(.Overlay) = .empty,
mGamePipeline: SDFPipeline(.Game) = .empty,
/// the editor's move handles pass (DrawHandles), made only when the editor asks (InitHandles)
mHandlesPipeline: HandlesPipeline = .{},
/// what the passes' kernels hand rays on through, shared by both layers and every render (RayQueue)
mRayQueue: SDFRayQueue = .{},
mGameBuffers: LayerBuffers = .{},
mOverlayBuffers: LayerBuffers = .{},
/// the shadings both layers' passes read, uploaded once a render
mSurfShadings: SSBO = .empty,
mMedShadings: SSBO = .empty,
/// The render targets the render being filled shows (ShownId), copied into their slots at the start of its Draw, before
/// anything samples them. Emptied by every Draw and Clear
mShownCopies: std.ArrayList(ShownCopy) = .empty,

/// The engine's SDL backend, for the backend's own files that are only handed the engine context
pub fn Of(engine_context: *EngineContext) *SDLGPUBackend {
    return &engine_context.mRenderer.mBackend._Impl;
}

/// The device every SDL_GPU call takes, for the backend's own files (and SDLResources)
pub fn Device(engine_context: *EngineContext) *sdl.SDL_GPUDevice {
    return Of(engine_context).mPlatform.mDevice;
}

pub fn Init(self: *SDLGPUBackend, engine_context: *EngineContext) !void {
    self.mPlatform.Init(engine_context);
    //starts at one layer and grows as it fills, held to a game's video memory limit like everything else on the GPU
    try self.mAtlas.Init(engine_context);
    try self.mGamePipeline.Init(engine_context);
    try self.mOverlayPipeline.Init(engine_context);
    try self.mRayQueue.Init(engine_context);
    self.mGameBuffers.Init(engine_context, "Game layer");
    self.mOverlayBuffers.Init(engine_context, "Overlay layer");
    self.mSurfShadings.Init(engine_context, "Surface shading", @sizeOf(Renderer.SurfShadingData) * 100, 0);
    self.mMedShadings.Init(engine_context, "Medium shading", @sizeOf(Renderer.MedShadingData) * 100, 1);
}

pub fn Deinit(self: *SDLGPUBackend, engine_context: *EngineContext) void {
    self.mShownCopies.deinit(engine_context.Keep());
    self.mSurfShadings.Deinit(engine_context);
    self.mMedShadings.Deinit(engine_context);
    //waits for the GPU to finish with everything first
    self.mAtlas.Deinit(engine_context);
    self.mGamePipeline.Deinit(engine_context);
    self.mOverlayPipeline.Deinit(engine_context);
    self.mHandlesPipeline.Deinit(engine_context);
    self.mRayQueue.Deinit(engine_context);
    self.mGameBuffers.Deinit(engine_context);
    self.mOverlayBuffers.Deinit(engine_context);
    self.mPlatform.Deinit(&engine_context.mAppWindow);
    //last: everything it made is let go of by now, so anything left was never released
    self.mResources.Deinit(engine_context.Keep());
}

//==================================frames==================================

pub fn SetPresentMode(self: *SDLGPUBackend, window: *Window, present_mode: Backend.PresentMode) bool {
    return self.mPlatform.SetPresentMode(window, present_mode);
}

pub fn BeginFrame(self: *SDLGPUBackend, window: *Window) bool {
    return self.mPlatform.BeginFrame(window);
}

pub fn EndFrame(self: *SDLGPUBackend, engine_context: *EngineContext) !void {
    self.mPlatform.EndFrame();
    //the frame is submitted, so what it used can go
    try self.mAtlas.OnFrameEnd(engine_context);
}

pub fn Present(self: *SDLGPUBackend, target: *Target) void {
    self.mPlatform.Present(target);
}

//==================================textures==================================

pub fn RegisterTexture(self: *SDLGPUBackend, engine_context: *EngineContext, pixels: ?*const anyopaque, width: usize, height: usize, owner: GPUCounts.Owner) !Backend.TextureId {
    return self.mAtlas.Register(engine_context, pixels, width, height, owner);
}

pub fn UnregisterTexture(self: *SDLGPUBackend, engine_context: *EngineContext, id: Backend.TextureId) void {
    self.mAtlas.Unregister(engine_context, id);
}

/// The bytes of the atlas slot the texture takes, padding included
pub fn TextureBytes(_: *const SDLGPUBackend, id: Backend.TextureId) u64 {
    return SGTextureManager.SlotBytes(id);
}

pub fn AtlasUsage(self: *const SDLGPUBackend) ?AtlasSlots.AtlasUsage {
    return self.mAtlas.GetUsage();
}

/// The target's own atlas slot (SDLTarget.ShownSlot), copied into by the render being filled before it samples it, so
/// even a render drawing into the target it shows reads the previous picture (`drawing_into` doesn't matter)
pub fn ShownId(self: *SDLGPUBackend, engine_context: *EngineContext, target: *Target, _: ?*const Target) !?Backend.TextureId {
    const slot = try target.ShownSlot(engine_context, &self.mAtlas) orelse return null;
    try self.mShownCopies.append(engine_context.Keep(), .{ .Source = target.GetTexture(), .Slot = slot, .Width = target.GetWidth(), .Height = target.GetHeight() });
    return slot;
}

//==================================drawing==================================

pub fn Clear(self: *SDLGPUBackend, target: *Target, color: [4]f32) void {
    self.mShownCopies.clearRetainingCapacity();
    self.mPlatform.PushDebugGroup("Clear");
    defer self.mPlatform.PopDebugGroup();
    target.Clear(self.mPlatform.GetFrameCmdBuff(), color);
}

pub fn Draw(self: *SDLGPUBackend, engine_context: *EngineContext, target: *Target, data: Backend.DrawData) !void {
    const zone = Tracy.ZoneInit("SDLGPUBackend::Draw", @src());
    defer zone.Deinit();
    self.mPlatform.PushDebugGroup("Draw");
    defer self.mPlatform.PopDebugGroup();
    defer self.mShownCopies.clearRetainingCapacity();

    //everything this render reads, copied up front in one copy pass, before either compute pass reads any of it: the
    //render targets its quads show, as they were last drawn, into the slots they sample, then its layers and shadings.
    //The shadings are shared by both passes, so they go up once. Uploading between the passes instead would make the
    //second upload wait for the first pass to finish reading
    {
        self.mPlatform.PushDebugGroup("Upload Buffers");
        defer self.mPlatform.PopDebugGroup();
        const copy_pass = self.mPlatform.BeginCopyPass();
        defer self.mPlatform.EndCopyPass(copy_pass);

        for (self.mShownCopies.items) |shown| self.mAtlas.CopyFromTexture(copy_pass, shown.Source, shown.Slot, shown.Width, shown.Height);
        if (data.Overlay) |layer| self.mOverlayBuffers.Upload(engine_context, copy_pass, layer);
        if (data.Game) |layer| self.mGameBuffers.Upload(engine_context, copy_pass, layer);
        Put(&self.mSurfShadings, engine_context, copy_pass, data.SurfShadings);
        Put(&self.mMedShadings, engine_context, copy_pass, data.MedShadings);
        try self.mRayQueue.Fit(engine_context, @intCast(target.GetWidth() * target.GetHeight()));
        self.mRayQueue.Reset(copy_pass);
    }

    if (data.Overlay) |layer| {
        self.mPlatform.PushDebugGroup("Draw - Overlay");
        defer self.mPlatform.PopDebugGroup();
        self.DrawLayer(target, &self.mOverlayPipeline, &self.mOverlayBuffers, .Overlay, layer, true);
    }
    //under an overlay the game pass reads what that pass wrote, so the texture can't be swapped for a fresh one
    if (data.Game) |layer| {
        self.mPlatform.PushDebugGroup("Draw - Game");
        defer self.mPlatform.PopDebugGroup();
        self.DrawLayer(target, &self.mGamePipeline, &self.mGameBuffers, .Game, layer, data.Overlay == null);
    }
}

pub fn InitHandles(self: *SDLGPUBackend, engine_context: *EngineContext) !void {
    try self.mHandlesPipeline.Init(engine_context);
}

pub fn DrawHandles(self: *SDLGPUBackend, target: *Target, uniform: *const TransformHandles.Uniform) void {
    if (!target.IsCreated()) return;
    self.mPlatform.PushDebugGroup("Draw - Transform Handles");
    defer self.mPlatform.PopDebugGroup();
    self.mHandlesPipeline.Draw(self.mPlatform.GetFrameCmdBuff(), target, uniform);
}

/// One layer's pass: First over every pixel, then, unless it's the heatmap's, which isn't split, Overflow for the pixels
/// First had no room to queue and as many rounds of FindNext and ColorNext as its see-through surfaces need
/// (RayQueue.RoundsFor). Without any see-through surface no ray goes on, so First is the whole pass. Each kernel is a
/// compute pass of its own, since each reads what the one before wrote. `cycle` is whether the first may swap in a
/// fresh texture
fn DrawLayer(self: *SDLGPUBackend, target: *Target, pipeline: anytype, buffers: *const LayerBuffers, layer_kind: RayQueue.Layer, layer: Backend.LayerData, cycle: bool) void {
    const zone = Tracy.ZoneInit("SDLGPUBackend::DrawLayer", @src());
    defer zone.Deinit();
    //recorded into the frame's command buffer along with every other render this frame, and the present after them
    const cmd = self.mPlatform.GetFrameCmdBuff();
    //the same for every kernel of the pass
    const lights = Renderer.LightsUniform.Of(layer.Lights);
    const rounds = if (layer.Variant == .Heatmap) 0 else RayQueue.RoundsFor(layer.SeeThroughSurfaces);

    //First, Overflow, then each round's FindNext and ColorNext
    const steps: usize = if (rounds == 0) 1 else 2 + 2 * rounds;
    for (0..steps) |step| {
        const round: u32 = @intCast(step / 2);
        const kernel: Kernel = if (step == 0) .First else if (step == 1) .Overflow else if (step % 2 == 0) .FindNext else .ColorNext;
        var lists: RayQueue.Lists = switch (kernel) {
            .First => .{ .Out = RayQueue.QueueCounter(layer_kind, 1), .Last = @intFromBool(rounds == 0), .Overflow = RayQueue.OverflowCounter(layer_kind) },
            .Overflow => .{ .In = RayQueue.OverflowCounter(layer_kind) },
            .FindNext => .{ .In = RayQueue.QueueCounter(layer_kind, round), .Out = RayQueue.HitCounter(layer_kind, round) },
            .ColorNext => .{ .In = RayQueue.HitCounter(layer_kind, round), .Out = RayQueue.QueueCounter(layer_kind, round + 1), .Last = @intFromBool(round == rounds) },
        };
        lists.Capacity = self.mRayQueue.mCapacity;

        const pass = target.BeginComputePass(cmd, cycle and step == 0, &self.mRayQueue.Buffers());
        pipeline.Bind(pass, kernel, layer.Variant);
        buffers.Bind(pass);
        self.mSurfShadings.Bind(pass);
        self.mMedShadings.Bind(pass);
        self.mAtlas.BindCompute(pass);
        pipeline.PushUniforms(cmd, layer.PushConstants);
        pipeline.PushLists(cmd, lists);
        pipeline.PushLights(cmd, &lights);
        if (kernel == .First) {
            pipeline.Dispatch(pass, @intCast(target.GetWidth()), @intCast(target.GetHeight()));
        } else {
            pipeline.DispatchQueued(pass, self.mRayQueue.CountersBuffer(), lists.In);
        }
        Target.EndComputePass(pass);
    }
}

/// `items` uploaded as they are into `buffer`, in `copy_pass`
fn Put(buffer: *SSBO, engine_context: *EngineContext, copy_pass: *sdl.SDL_GPUCopyPass, items: anytype) void {
    const Item = std.meta.Elem(@TypeOf(items));
    _ = buffer.SetData(engine_context, copy_pass, items.ptr, items.len * @sizeOf(Item), 0);
}
