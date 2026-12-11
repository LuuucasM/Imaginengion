//! The renderer's GPU side, behind one interface written for this SDF ray renderer rather than for GPUs in general. The
//! renderer fills each render on the CPU (shapes, their BVH, masks and programs, shadings, lights, the camera) and hands
//! it over in one DrawData; everything about getting it drawn is the backend's: buffers and uploads, pipelines, the
//! kernels and ray queue rounds, barriers, and how a shader finds a texture. Textures are only ids to everything else.
//! The backend is Vulkan's (backends/vulkan/, Impl). A second one (a D3D11-class one for older laptops,
//! .claude/notes/vulkan-backend-plan.md) would make Impl a choice again, made at build time or at startup.
//! The rest of the engine reaches it as engine_context.mRenderer.mBackend, for textures, render targets and the present
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const GPUCounts = @import("../Core/GPUCounts.zig");
const BVH = @import("../Core/BVH.zig");
const Window = @import("../Windows/Window.zig");
const AtlasSlots = @import("../TextureManager/AtlasSlots.zig");
const Renderer = @import("Renderer.zig");
const Renderer2D = @import("Renderer2D.zig");
const SDFProgram = @import("SDFProgram.zig");
const PassPlan = @import("PassPlan.zig");
const PushConstants = @import("RenderPipeline.zig").SDFPushConstants;
const TransformHandles = @import("TransformHandles.zig");

const Backend = @This();

const Impl = @import("backends/vulkan/VulkanBackend.zig");

/// A texture as the shaders find it, handed out by RegisterTexture and ShownId. What it means is the backend's (an atlas
/// handle, a bindless slot), so nothing else reads inside it
pub const TextureId = u32;

/// What a render draws into, at the size it is drawn at (Init, Resize), and what Present puts in the window. `empty`
/// holds no GPU image: the first Init or Resize with a usable size makes it, and IsCreated says whether it has
pub const Target = Impl.Target;

/// How finished frames reach the window
pub const PresentMode = enum {
    /// each frame waits for its screen refresh, so the frame rate is held to the refresh rate and nothing tears
    VSync,
    /// each frame goes to the screen as soon as it's done, even partway through a refresh, so it can tear. Without a
    /// frame limit every pass of the loop renders
    Off,
};

/// What a render is, named by the code that asks for it, so the Profiler's GPU tree can tell renders apart: renders with
/// the same name in a frame share its row
pub const RenderName = enum {
    /// the editor's own UI, filling the window
    EditorUI,
    /// the editor camera's view of the world being edited
    SceneView,
    /// the game's cameras in the editor's viewport, while playing
    Viewport,
    /// the game's cameras in the play preview
    Play,
    /// a template window's preview
    TemplatePreview,
    /// a game's cameras, in a game
    Game,

    pub fn Title(self: RenderName) [:0]const u8 {
        return switch (self) {
            .EditorUI => "Editor UI",
            .SceneView => "Scene view",
            .Viewport => "Viewport",
            .Play => "Play",
            .TemplatePreview => "Template preview",
            .Game => "Game",
        };
    }
};

/// One layer's pass, all of it on the CPU, good until the Draw it is handed to returns
pub const LayerData = struct {
    /// the shapes the pass looks for, in its BVH's order, and what only a hit one needs (by each shape's SurfaceIndex)
    Shapes: []const Renderer2D.ShapeData,
    Surfaces: []const Renderer2D.ShapeSurface,
    /// the masks shapes are cut by (by MaskIndex), and the programs of masks and merges
    Masks: []const SDFProgram.MaskData,
    Instrs: []const SDFProgram.Instr,
    Parts: []const SDFProgram.Part,
    /// the BVH over the direct shapes, depth first
    BVHNodes: []const BVH.Node,
    /// at most Renderer.MAX_LIGHTS
    Lights: []const Renderer.LightData,
    /// the camera, the shape and light counts, the pass's flags and the heatmap's metric
    PushConstants: PushConstants,
    /// which compile of the shader it runs
    Variant: PassPlan.ShaderVariant,
    /// how many see-through surfaces it has: how many times a ray can go on through one (RayQueue.RoundsFor)
    SeeThroughSurfaces: u32,
};

/// One render, handed over whole to Draw. A null layer has nothing to draw and its pass is skipped. When both are there
/// the game layer is drawn under the overlay's, after it
pub const DrawData = struct {
    Overlay: ?LayerData,
    Game: ?LayerData,
    /// the shadings both layers' surfaces point into (SurfShadingData by ShadingHandle, MedShadingData)
    SurfShadings: []const Renderer.SurfShadingData,
    MedShadings: []const Renderer.MedShadingData,
};

_Impl: Impl = .{},

pub fn Init(self: *Backend, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Backend::Init", @src());
    defer zone.Deinit();
    try self._Impl.Init(engine_context);
}

/// After everything holding a texture id or a Target has let go of it
pub fn Deinit(self: *Backend, engine_context: *EngineContext) void {
    const zone = Tracy.ZoneInit("Backend::Deinit", @src());
    defer zone.Deinit();
    self._Impl.Deinit(engine_context);
}

//==================================frames==================================

/// Switches how frames reach the window, between frames only. False when it couldn't, and the window keeps its mode: not
/// every driver can turn vsync off
pub fn SetPresentMode(self: *Backend, window: *Window, present_mode: PresentMode) bool {
    return self._Impl.SetPresentMode(window, present_mode);
}

/// Takes the window's next image for a frame: false when none is free (too many frames still on the GPU), and nothing
/// is drawn this pass. One that began has to EndFrame. Every Clear, Draw, DrawHandles and Present goes in between
pub fn BeginFrame(self: *Backend, window: *Window) bool {
    const zone = Tracy.ZoneInit("Backend::BeginFrame", @src());
    defer zone.Deinit();
    return self._Impl.BeginFrame(window);
}

/// Sends the frame to the GPU, and lets go of whatever it no longer needs
pub fn EndFrame(self: *Backend, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Backend::EndFrame", @src());
    defer zone.Deinit();
    try self._Impl.EndFrame(engine_context);
}

/// Puts `target`'s picture in the window, centered and as big as fits at its own shape: the whole window when it is the
/// window's shape, otherwise with black around it (ScreenFit)
pub fn Present(self: *Backend, target: *Target) void {
    const zone = Tracy.ZoneInit("Backend::Present", @src());
    defer zone.Deinit();
    self._Impl.Present(target);
}

//==================================textures==================================

/// A texture `width` by `height`, its RGBA8 pixels copied in (bottom row first) if given, counted on the GPU allocator for
/// `owner`. error.TextureTooLarge for one bigger than the backend takes
pub fn RegisterTexture(self: *Backend, engine_context: *EngineContext, pixels: ?*const anyopaque, width: usize, height: usize, owner: GPUCounts.Owner) !TextureId {
    return self._Impl.RegisterTexture(engine_context, pixels, width, height, owner);
}

pub fn UnregisterTexture(self: *Backend, engine_context: *EngineContext, id: TextureId) void {
    self._Impl.UnregisterTexture(engine_context, id);
}

/// How many bytes of video memory the texture `id` takes
pub fn TextureBytes(self: *const Backend, id: TextureId) u64 {
    return self._Impl.TextureBytes(id);
}

/// How much of the backend's texture atlas is in use, null for a backend without one (Vulkan's: its textures are images
/// of their own in a bindless table). What a backend with an atlas holds and reports is in TextureManager/AtlasSlots.zig
pub fn AtlasUsage(self: *const Backend) ?AtlasSlots.AtlasUsage {
    return self._Impl.AtlasUsage();
}

/// The id a quad samples to show `target` in the render being filled, showing what the target was last drawn with. The
/// render draws into `drawing_into`, which may be `target` itself (a camera that sees a screen showing it): then it shows
/// the picture from before this render. Null while the target has no image, or when the backend can't show it
pub fn ShownId(self: *Backend, engine_context: *EngineContext, target: *Target, drawing_into: ?*const Target) !?TextureId {
    return self._Impl.ShownId(engine_context, target, drawing_into);
}

//==================================drawing==================================

/// Fills all of `target` with `color`, for a render named `name` with nothing to draw
pub fn Clear(self: *Backend, target: *Target, name: RenderName, color: [4]f32) void {
    self._Impl.Clear(target, name, color);
}

/// Draws a render named `name` into `target`: its overlay layer then its game layer under it, every pixel written
pub fn Draw(self: *Backend, engine_context: *EngineContext, target: *Target, name: RenderName, data: DrawData) !void {
    try self._Impl.Draw(engine_context, target, name, data);
}

/// Makes what DrawHandles needs, which only the editor draws
pub fn InitHandles(self: *Backend, engine_context: *EngineContext) !void {
    try self._Impl.InitHandles(engine_context);
}

/// Paints the editor's move handles (TransformHandles) over what a render already drew into `target`
pub fn DrawHandles(self: *Backend, target: *Target, uniform: *const TransformHandles.Uniform) void {
    self._Impl.DrawHandles(target, uniform);
}

//==================================video memory==================================

/// What the driver says the application holds in video memory now: the engine's textures and buffers, and what the
/// engine doesn't make itself (the swapchain, pipelines, the driver's own). Null when the driver can't be asked. Asks it
/// each call, so it is called when the number is wanted, not kept
pub fn DriverVideo(self: *const Backend) ?GPUCounts.DriverUsage {
    return self._Impl.DriverVideo();
}

//==================================GPU times==================================

/// How the backend's timing of the GPU went
pub const GPUTiming = struct {
    /// pieces of the last frame timed that weren't, the frame out of timestamps
    Missed: u32,
};

/// Null when the backend can't time the GPU's work (a GPU with no clock); otherwise it does while
/// Profiler.gGPU runs, filling it
pub fn GPUTimes(self: *const Backend) ?GPUTiming {
    return self._Impl.GPUTimes();
}

//==================================GPU Scratch==================================

/// The most GPU Scratch one frame's renders into `owner`'s targets have taken, or a whole frame's for null. Every
/// backend puts a frame's data in a GPU Scratch of its own and measures it
pub fn ScratchPeak(self: *const Backend, owner: ?GPUCounts.Owner) u64 {
    return self._Impl.ScratchPeak(owner);
}

/// The GPU Scratch one frame of a game gets with a platform's Scratch MB of `scratch_mb` (its frame's part of the
/// buffer)
pub fn ScratchFrameRoom(self: *const Backend, scratch_mb: u32) u64 {
    return self._Impl.ScratchFrameRoom(scratch_mb);
}
