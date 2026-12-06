const std = @import("std");
const builtin = @import("builtin");
const UniformBuffer = @import("../UniformBuffers/UniformBuffer.zig");
const Window = @import("../Windows/Window.zig");
const SSBO = @import("../SSBOs/SSBO.zig");
const GPUAsserts = @import("../Core/GPUAsserts.zig");

const Renderer2D = @import("Renderer2D.zig");
const Renderer3D = @import("Renderer3D.zig");

const Assets = @import("../ECSComponents/AComponents.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ShaderAsset = Assets.ShaderAsset;
const Texture2D = Assets.Texture2D;

const WorldManager = @import("../Core/WorldManager.zig");

const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;

const Entity = @import("../ECSObjects/Entity.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const ViewpointComponent = EntityComponents.ViewpointComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const AreaVisComponent = EntityComponents.AreaVisComponent;
const LayoutHiddenTag = EntityComponents.LayoutHiddenTag;
const MaskComponent = EntityComponents.MaskComponent;
const LightComponent = EntityComponents.LightComponent;
const GameLayerTag = EntityComponents.GameLayerTag;
const OverlayLayerTag = EntityComponents.OverlayLayerTag;
const WorldBVH = @import("../Core/WorldBVH.zig");
const SDFProgram = @import("SDFProgram.zig");
const EntityChildComponent = @import("../ECS/Components.zig").ChildComponent(Entity.Type);
const EntityParentComponent = @import("../ECS/Components.zig").ParentComponent(Entity.Type);
const EngineContext = @import("../Core/EngineContext.zig");
const RenderStats = @import("../Core/EngineStats.zig").RenderStats;
const Scene = @import("../ECSObjects/Scene.zig");
const FrameBuffer = @import("../FrameBuffers/FrameBuffer.zig").FrameBuffer;
const TextureFormat = @import("../ECSComponents/AComponents.zig").Texture2D.TextureFormat;
const RenderPlatform = @import("RenderPlatform.zig");
const FrameLimiter = @import("FrameLimiter.zig");
const PassPlan = @import("PassPlan.zig");
const BVHDump = @import("BVHDump.zig");
const BVH = @import("../Core/BVH.zig");
pub const HeatMetric = @import("SDFRayMarcher.zig").HeatMetric;
const TextureManager = @import("../TextureManager/TextureManager.zig");
const Viewports = @import("Viewports.zig");
const RenderTargetComponent = @import("../ECSComponents/Shared/RenderTargetComponent.zig");
const ViewportComponent = @import("../ECSComponents/Entity/ViewportComponent.zig");
const RenderPipeline = @import("RenderPipeline.zig");
const ComputeTexture = @import("../ComputeTexture/ComputeTexture.zig").ComputeStorageTexture;
const PushConstants = RenderPipeline.SDFPushConstants;

const MediumMaterial = @import("../Physics/MediumMaterial.zig");

const CameraRay = @import("../Math/CameraRay.zig");
const OverlayCanvas = @import("../Math/OverlayCanvas.zig");
const ShapeGeometry = @import("ShapeGeometry.zig");
const TextLayout = @import("TextLayout.zig");
const LayoutSystem = @import("../UI/LayoutSystem.zig");

const SDFPipeline = @import("backends/SDFPipeline.zig").SDFPipeline;
const SDFPipelineKernel = @import("backends/SDFPipeline.zig").Kernel;
const HandlesPipeline = @import("backends/HandlesPipeline.zig");
pub const TransformHandles = @import("TransformHandles.zig");
const SDFRayQueue = @import("backends/SDFRayQueue.zig");
const RayQueue = @import("SDFRayMarcher.zig").RayQueue;

const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;

const Tracy = @import("../Core/Tracy.zig");

const Renderer = @This();

pub const ComputeOutput = ComputeTexture(.RGBA8);

//pub const OutputFrameBuffer = FrameBuffer(&[_]TextureFormat{.RGBA8}, .None, 1);

pub const RenderingMode = enum {
    Overlay,
    Game,
    OverlayGame,
};

const ResetOptions = enum {
    ClearAndFree,
    ClearRetainingCapacity,
};

const is_spirv = builtin.target.cpu.arch.isSpirV();

//TODO: a project and run setting the developer and the player can pick (the editor's menu switches vsync for now)
/// Frames a second at most, 0 for no limit. Works with either present mode
const FRAME_LIMIT: u32 = 0;

pub const SurfShadingData = extern struct {
    Color: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    TextureUV0: if (is_spirv) Vec2(f32).VectorT else Vec2(f32).ArrayT,
    TextureUV1: if (is_spirv) Vec2(f32).VectorT else Vec2(f32).ArrayT,
    TilingFactor: f32,
    Texturehandle: u32,
    TextureWidth: u32,
    TextureHeight: u32,
    //how much the lights change the color, and the channels it listens to as bits (SurfaceLighting). 0 for unlit
    LitAmount: f32 = 0,
    LightChannels: u32 = 0,
    //how the texture is read between texels (Texture2D.Filter): Smooth for anything but a surface the developer set
    Filter: Texture2D.Filter = .Smooth,
    _Pad: u32 = 0,
};

/// How a surface is lit (SurfaceComponent mLitAmount, mLightChannels), as its shadings carry it to the marcher
pub const SurfaceLighting = struct {
    LitAmount: f32 = 0,
    Channels: u32 = 0,

    /// lights change nothing: UI, the editor's debug drawing, an atlas entry
    pub const unlit: SurfaceLighting = .{};

    pub fn Of(surface: *const SurfaceComponent) SurfaceLighting {
        return .{ .LitAmount = std.math.clamp(surface.mLitAmount, 0, 1), .Channels = surface.mLightChannels.mask };
    }

    pub fn IsLit(self: SurfaceLighting) bool {
        return self.LitAmount > 0;
    }
};

/// One light (LightComponent) as a pass's marcher reads it, in that pass's units: world space for the game pass, the
/// world's screen space (canvas units) for the overlay's, like the pass's shapes
pub const LightData = extern struct {
    /// A game point light copied into the overlay pass (OverlayCopy): it lights an overlay surface by distance alone,
    /// whichever way the surface faces, since the HUD faces the camera and nearly every game light is behind it
    pub const FLAG_IGNORES_FACING: u32 = 1 << 0;

    //rgb the light's color times its intensity, alpha unused
    Color: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    //xyz where a point light is, w how far it reaches in world units (PointCutoff)
    Position: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    //xyz the way a directional light shines, unit length, w unused
    Direction: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    Kind: LightComponent.Kind,
    //the channels it shines on, as bits
    Channels: u32,
    //the FLAG_ bits
    Flags: u32 = 0,
    //a scalar, not an array: in a uniform buffer an array's every element would take 16 bytes
    _Pad: u32 = 0,

    /// This game light as the overlay pass gets it, or null for a kind that doesn't reach the overlay: only point lights
    /// do, so a torch or a muzzle flash near the camera tints the HUD by how close it is, while ambient and directional
    /// light, which would only tint all of it the same, leave the UI alone. `canvas` is the screen space the overlay's
    /// shapes are in (Renderer.mOverlayCanvas), null when they are in world space (FillView). Its cutoff is in world
    /// units, so it needs no change
    pub fn OverlayCopy(self: LightData, canvas: ?OverlayCanvas.CanvasTransform) ?LightData {
        if (self.Kind != .Point) return null;
        var copy = self;
        copy.Flags |= FLAG_IGNORES_FACING;
        if (canvas) |c| {
            const place = c.ToCanvasPoint(.{ .x = self.Position[0], .y = self.Position[1], .z = self.Position[2] });
            copy.Position = .{ place.x, place.y, place.z, self.Position[3] };
        }
        return copy;
    }
};

/// The most lights one pass has. The rest of a pass's lights are left out, with a warning
pub const MAX_LIGHTS = 32;

/// A pass's lights as its shaders read them, in a uniform buffer (SDL allows a compute pipeline only 8 read only
/// storage buffers, and the passes use all 8). The first push constants' mLightCount are the pass's
pub const LightsUniform = extern struct {
    Lights: [MAX_LIGHTS]LightData,

    /// `lights` (at most MAX_LIGHTS) at the front, the rest zero
    pub fn Of(lights: []const LightData) LightsUniform {
        std.debug.assert(lights.len <= MAX_LIGHTS);
        var uniform = std.mem.zeroes(LightsUniform);
        @memcpy(uniform.Lights[0..lights.len], lights);
        return uniform;
    }
};

pub const MedShadingData = extern struct {
    Color: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    Absorption: if (is_spirv) Vec3(f32).VectorT else Vec3(f32).ArrayT,
    Scattering: if (is_spirv) Vec3(f32).VectorT else Vec3(f32).ArrayT align(16),
};

comptime {
    GPUAsserts.AssertGPULayout(SurfShadingData);
    GPUAsserts.AssertGPULayout(MedShadingData);
    GPUAsserts.AssertGPULayout(LightData);
}

/// The camera this render looks through, which overlay scenes' canvases are placed in front of. Picking
/// takes the same one, so what it tests is where things were drawn.
pub const CameraView = struct {
    Pose: CameraRay.Pose,
    TanHalfFov: f32,
    //the size in pixels of what it's drawn into
    TargetWidth: f32,
    TargetHeight: f32,
    FarDistance: f32, //game layer shapes past this aren't drawn (overlay uses OverlayFarDistance)
    DisplayScale: f32, //the OS display scale, what ConstantPixelSize overlays size by

    /// How far the overlay pass traces through this view, the renderer and picking alike
    pub fn OverlayFarDistance(self: CameraView) f32 {
        const aspect = if (self.TargetHeight > 0) self.TargetWidth / self.TargetHeight else 1;
        return OverlayCanvas.FarDistance(self.TanHalfFov * aspect, self.TanHalfFov);
    }

    /// The view of a camera entity, from its transform and viewpoint. The viewpoint's size has to
    /// already be set for this frame, since the target height comes from it.
    pub fn FromViewpoint(transform: *const TransformComponent, viewpoint: *const ViewpointComponent, display_scale: f32) CameraView {
        return .{
            .Pose = .{ .Position = transform.GetWorldPosition(), .Rotation = transform.GetWorldRotation() },
            .TanHalfFov = viewpoint.TanHalfFov(),
            .TargetWidth = @floatFromInt(viewpoint.mViewportWidth),
            .TargetHeight = @floatFromInt(viewpoint.mViewportHeight),
            .FarDistance = viewpoint.mPerspectiveFar,
            .DisplayScale = display_scale,
        };
    }

    /// The ray this view traces through `pixel`, the same one the shaders build for it.
    pub fn PixelRay(transform: *const TransformComponent, viewpoint: *const ViewpointComponent, pixel: Vec2(f32)) CameraRay.Ray {
        const pose = CameraRay.Pose{ .Position = transform.GetWorldPosition(), .Rotation = transform.GetWorldRotation() };
        return CameraRay.MakeRay(pose, viewpoint.GetRayParams(), pixel);
    }
};

pub const ShapeType = enum(u32) {
    None = 0,
    Quad,
    Glyph,
    /// a compound SDF (MergeComponent), 2D: a plate in its root's plane, shaped by its program (SDFProgram)
    Merge,
    /// a solid box, its Size its half extents. A solid has an inside, so a ray through a see-through one is drawn
    /// where it goes in and again where it comes out, where a plate is one surface
    Box,
    /// a solid sphere, its radius in each of Size's components, so its box is its bounds
    Sphere,
    /// a solid box whose face at +z and face at -z can be different sizes, its sides leaning to join them: Size.z its
    /// half depth, Params the +z face's half width and height then the -z face's (SDFFunctions.rayIMTaperedBox)
    TaperedBox,

    /// Whether it's a solid, with an inside a ray goes into and comes out of, rather than a plate: drawn where the ray
    /// goes in and again where it comes out, so a see-through one is two surfaces along a ray
    pub fn IsSolid(self: ShapeType) bool {
        return switch (self) {
            .Box, .Sphere, .TaperedBox => true,
            .None, .Quad, .Glyph, .Merge => false,
        };
    }
};

pub const ShadingBuffers = struct {
    mSurfShadingBuff: SSBO = .{},
    mSurfShadingBuffBase: std.ArrayList(SurfShadingData) = .empty,
    mMedShadingBuff: SSBO = .{},
    mMedShadingBuffBase: std.ArrayList(MedShadingData) = .empty,
    /// each letter's atlas entry so far this render (GlyphSurface), emptied with the shadings by Reset
    mGlyphSurfaces: std.AutoHashMapUnmanaged(GlyphKey, u32) = .empty,

    /// Which letter of which font atlas an atlas entry is for: the atlas's texture manager slot and the letter's place
    /// in its font (TextLayout.GlyphPlacement.AtlasIndex)
    pub const GlyphKey = struct {
        AtlasTexture: u32,
        Glyph: u32,
    };

    pub fn Init(self: *ShadingBuffers, engine_context: *EngineContext) !void {
        self.mSurfShadingBuff.Init(engine_context, "Surface shading", @sizeOf(SurfShadingData) * 100, 0, .Compute);
        self.mSurfShadingBuffBase = try std.ArrayList(SurfShadingData).initCapacity(engine_context.Keep(), 100);

        self.mMedShadingBuff.Init(engine_context, "Medium shading", @sizeOf(MedShadingData) * 100, 1, .Compute);
        self.mMedShadingBuffBase = try std.ArrayList(MedShadingData).initCapacity(engine_context.Keep(), 100);
    }
    pub fn Deinit(self: *ShadingBuffers, engine_context: *EngineContext) void {
        self.mSurfShadingBuff.Deinit(engine_context);
        self.mSurfShadingBuffBase.deinit(engine_context.Keep());

        self.mMedShadingBuff.Deinit(engine_context);
        self.mMedShadingBuffBase.deinit(engine_context.Keep());
        self.mGlyphSurfaces.deinit(engine_context.Keep());
    }
    pub fn AddSurface(
        self: *ShadingBuffers,
        keep_allocator: std.mem.Allocator,
        tex_options: *const Texture2D.TexOptions,
        texture_asset: *Texture2D,
        lighting: SurfaceLighting,
    ) !usize {
        try self.mSurfShadingBuffBase.append(keep_allocator, .{
            .Color = tex_options.mColor.ToArray(),
            .TextureUV0 = tex_options.mTextureUV0.ToArray(),
            .TextureUV1 = tex_options.mTextureUV1.ToArray(),
            .TilingFactor = tex_options.mTilingFactor,
            .Texturehandle = @intCast(texture_asset.GetTextureHandle()),
            .TextureWidth = @intCast(texture_asset.GetWidth()),
            .TextureHeight = @intCast(texture_asset.GetHeight()),
            .LitAmount = lighting.LitAmount,
            .LightChannels = lighting.Channels,
            .Filter = tex_options.mFilter,
        });

        return self.mSurfShadingBuffBase.items.len - 1;
    }
    /// AddSurface for a texture manager slot that isn't a Texture2D asset: a render target shown on a quad. A render
    /// target's rows run top down (its rays start at the top left pixel), where a loaded texture's run bottom up, so v
    /// is turned over for it to show the right way up
    pub fn AddSurfaceSlot(
        self: *ShadingBuffers,
        keep_allocator: std.mem.Allocator,
        tex_options: *const Texture2D.TexOptions,
        texture_handle: u32,
        width: usize,
        height: usize,
        lighting: SurfaceLighting,
    ) !usize {
        try self.mSurfShadingBuffBase.append(keep_allocator, .{
            .Color = tex_options.mColor.ToArray(),
            .TextureUV0 = .{ tex_options.mTextureUV0.x, 1 - tex_options.mTextureUV0.y },
            .TextureUV1 = .{ tex_options.mTextureUV1.x, 1 - tex_options.mTextureUV1.y },
            .TilingFactor = tex_options.mTilingFactor,
            .Texturehandle = @intCast(texture_handle),
            .TextureWidth = @intCast(width),
            .TextureHeight = @intCast(height),
            .LitAmount = lighting.LitAmount,
            .LightChannels = lighting.Channels,
            .Filter = tex_options.mFilter,
        });
        return self.mSurfShadingBuffBase.items.len - 1;
    }
    /// The atlas entry for one letter: where it is in its font's atlas, which is all the coverage test reads. Every glyph
    /// of that letter in that atlas shares the one entry, so a text's eleven e's add one, not eleven. What a glyph is
    /// painted with is its text's fill, which its ShapeSurface points at itself. Where the letter is in the atlas is
    /// read from `font` (TextLayout.GlyphUVs) only when its entry is made. Good until the next Reset
    pub fn GlyphSurface(
        self: *ShadingBuffers,
        keep_allocator: std.mem.Allocator,
        key: GlyphKey,
        atlas_width: usize,
        atlas_height: usize,
        font: anytype,
    ) !usize {
        const entry = try self.mGlyphSurfaces.getOrPut(keep_allocator, key);
        if (!entry.found_existing) {
            errdefer _ = self.mGlyphSurfaces.remove(key);
            const uvs = TextLayout.GlyphUVs(@TypeOf(font.*), font, key.Glyph);
            try self.mSurfShadingBuffBase.append(keep_allocator, .{
                .Color = .{ 1.0, 1.0, 1.0, 1.0 },
                .TextureUV0 = uvs.UV0.ToArray(),
                .TextureUV1 = uvs.UV1.ToArray(),
                .TilingFactor = 1.0,
                .Texturehandle = key.AtlasTexture,
                .TextureWidth = @intCast(atlas_width),
                .TextureHeight = @intCast(atlas_height),
            });
            entry.value_ptr.* = @intCast(self.mSurfShadingBuffBase.items.len - 1);
        }
        return entry.value_ptr.*;
    }
    pub fn AddMedium(self: *ShadingBuffers, keep_allocator: std.mem.Allocator, color: Vec4(f32), absorption: Vec3(f32), scattering: Vec3(f32)) !usize {
        try self.mMedShadingBuffBase.append(keep_allocator, .{
            .Color = color.ToArray(),
            .Absorption = absorption.ToArray(),
            .Scattering = scattering.ToArray(),
        });

        return self.mMedShadingBuffBase.items.len - 1;
    }
    pub fn Reset(self: *ShadingBuffers, keep_allocator: std.mem.Allocator, reset_options: ResetOptions) void {
        switch (reset_options) {
            .ClearAndFree => {
                self.mSurfShadingBuffBase.clearAndFree(keep_allocator);
                self.mMedShadingBuffBase.clearAndFree(keep_allocator);
                self.mGlyphSurfaces.clearAndFree(keep_allocator);
            },
            .ClearRetainingCapacity => {
                self.mSurfShadingBuffBase.clearRetainingCapacity();
                self.mMedShadingBuffBase.clearRetainingCapacity();
                self.mGlyphSurfaces.clearRetainingCapacity();
            },
        }
    }
    pub fn SetBuffers(self: *ShadingBuffers, engine_context: *EngineContext, copy_pass: *anyopaque) !void {
        const zone = Tracy.ZoneInit("Renderer::ShadingBuffers::SetBuffers", @src());
        defer zone.Deinit();

        const surf_byte_size = self.mSurfShadingBuffBase.items.len * @sizeOf(SurfShadingData);
        const med_byte_size = self.mMedShadingBuffBase.items.len * @sizeOf(MedShadingData);

        //shadings
        _ = self.mSurfShadingBuff.SetData(engine_context, copy_pass, self.mSurfShadingBuffBase.items.ptr, surf_byte_size, 0);
        _ = self.mMedShadingBuff.SetData(engine_context, copy_pass, self.mMedShadingBuffBase.items.ptr, med_byte_size, 0);
    }
    /// Adds this draw's shadings to stats. Once a draw, since the overlay and game passes share the one set
    pub fn AddStats(self: ShadingBuffers, stats: *RenderStats) void {
        stats.Shadings.TotalShadings += self.mSurfShadingBuffBase.items.len + self.mMedShadingBuffBase.items.len;
        stats.Shadings.SurfShadings += self.mSurfShadingBuffBase.items.len;
        stats.Shadings.MedShadings += self.mMedShadingBuffBase.items.len;
    }
    pub fn BindBuffers(self: ShadingBuffers, render_pass: *anyopaque) void {
        self.mSurfShadingBuff.Bind(render_pass);
        self.mMedShadingBuff.Bind(render_pass);
    }
};

mPlatform: RenderPlatform = .{},
/// How frames reach the window: vsync until something switches it (SetPresentMode, from a PresentMode event)
mPresentMode: RenderPlatform.PresentMode = .VSync,
/// Init is done, so there is a device to take frames from. Until then, and in a test with no GPU, no pass renders
mReady: bool = false,
/// The shader heatmap: which count of each pixel's work every pass draws instead of the picture, null for the picture.
/// The editor's debug view (Editor > Shader Heatmap)
mHeatmap: ?HeatMetric = null,
/// Draws every collider as well, as if it had an area visualizer following it (Renderer2D.COLLIDER_STAND_IN, put in the
/// world's tree as an Area item by BVHBuildSystem). The editor's debug view
/// (Editor > Show Colliders)
mShowColliders: bool = false,
/// Draws what every camera of the project sees as well, as if it had an area visualizer following its view
/// (Renderer2D.CAMERA_STAND_IN), only in the project's world as it is edited (EngineContext.mGameWorld): never the
/// editor's own cameras, nor in Play. The editor's debug view (Editor > Show Camera Views)
mShowCameraViews: bool = false,
/// Writes the next overlay pass's camera, shapes and BVH to a file (BVHDump), then goes back off. The editor's debug
/// dump (F7), set just before the render it wants
mDumpOverlayBVH: bool = false,
/// A pass has had more than MAX_LIGHTS lights, already warned about
mWarnedLights: bool = false,
mFrameLimiter: FrameLimiter = .Init(FRAME_LIMIT),
mTextureManager: TextureManager = .{},
mOverlayPipeline: SDFPipeline(.Overlay) = .empty,
mGamePipeline: SDFPipeline(.Game) = .empty,
/// the editor's move handles pass (DrawTransformHandles), made only by the editor (HandlesPipeline.Init)
mHandlesPipeline: HandlesPipeline = .{},
/// what the passes' kernels hand rays on through, shared by both layers and every render (RayQueue)
mRayQueue: SDFRayQueue = .{},
mSDFPushConstants: PushConstants = undefined,
mR2D: Renderer2D = .{},
mR3D: Renderer3D = .{},
mSDFShading: ShadingBuffers = .{},
/// The render targets the shapes being drawn show (ViewportComponent), copied into their slots at the start of the draw's
/// command buffer, before anything samples them
mShownCopies: std.ArrayList(RenderTargetComponent.Shown) = .empty,
/// The world's screen space this render's overlay shapes are in (Fill), which the overlay pass looks at from
/// the camera as seen from there (OverlayPushConstants). Null when they were placed in world space (FillView)
mOverlayCanvas: ?OverlayCanvas.CanvasTransform = null,

pub fn Init(self: *Renderer, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Renderer::Init", @src());
    defer zone.Deinit();
    self.mPlatform.Init(engine_context);
    //a claimed window starts out with vsync, but the swapchain is set to it here anyway, so mPresentMode is always
    //what the window really does
    _ = self.SetPresentMode(engine_context, self.mPresentMode);

    //starts at one layer and grows as it fills, held to a game's video memory limit like everything else on the GPU
    try self.mTextureManager.Init(engine_context);

    try self.mGamePipeline.Init(engine_context);
    try self.mOverlayPipeline.Init(engine_context);
    try self.mRayQueue.Init(engine_context);

    try self.mR2D.Init(engine_context);
    self.mR3D.Init();

    try self.mSDFShading.Init(engine_context);
    self.mReady = true;
}

/// Switches vsync on or off, between frames only: from a pass, send a PresentMode event, which the next pass makes at
/// its start (WindowEventData.FrameStart). A driver that can't turn it off leaves it on, and mPresentMode stays what the
/// window really does
pub fn SetPresentMode(self: *Renderer, engine_context: *EngineContext, present_mode: RenderPlatform.PresentMode) bool {
    if (!self.mPlatform.SetPresentMode(&engine_context.mAppWindow, present_mode)) return false;
    self.mPresentMode = present_mode;
    return true;
}

/// Whether this pass renders, asked by the scheduler at the start of the pass (Scheduler.BeginLoop): the frame limit
/// has to say it's time, the window can't be minimized, and a window image has to be free to draw into. A frame taken
/// here holds its image and command buffer from now on, so the pass has to render it and EndFrame. False with no
/// renderer (before Init, or in a test).
/// Taking the image is the only way to know: SDL has no call that says whether it would hand one out. Checking GPU
/// fences instead was tried and measured worse (2026-12-02, see SDLPlatform.BeginFrame)
pub fn AcquireFrame(self: *Renderer, engine_context: *EngineContext, now: i96) bool {
    if (!self.mReady) return false;
    if (!self.mFrameLimiter.IsDue(now)) return false;
    if (engine_context.mAppWindow.IsMinimized()) return false;

    const began = self.mPlatform.BeginFrame(&engine_context.mAppWindow);
    if (began) {
        //only a frame that started counts against the limit, so one that found no image free is tried again next pass
        self.mFrameLimiter.FrameStarted(now);
        engine_context.mEngineStats.FrameAcquired();
    }
    return began;
}

/// Whether this pass renders: it took a frame at its start (AcquireFrame), which it then has to render and EndFrame
pub fn BeginFrame(_: *Renderer, engine_context: *EngineContext) bool {
    return engine_context.mScheduler.CanRun(.Render);
}

pub fn EndFrame(self: *Renderer, engine_context: *EngineContext) !void {
    self.mPlatform.EndFrame();
    //the frame is submitted, so what it used can go
    try self.mTextureManager.OnFrameEnd(engine_context);
}

pub fn Deinit(self: *Renderer, engine_context: *EngineContext) void {
    self.mReady = false;
    self.mShownCopies.deinit(engine_context.Keep());
    self.mSDFShading.Deinit(engine_context);
    self.mTextureManager.Deinit(engine_context);
    self.mGamePipeline.Deinit(engine_context);
    self.mOverlayPipeline.Deinit(engine_context);
    self.mHandlesPipeline.Deinit(engine_context);
    self.mRayQueue.Deinit(engine_context);
    self.mR2D.Deinit(engine_context);
    self.mR3D.Deinit(engine_context.Keep());
    self.mPlatform.Deinit(&engine_context.mAppWindow);
}

/// Paints the editor's move handles (TransformHandles) over what a render already drew into `compute_texture`, after
/// it in the frame: the last pass of the editor camera's render while an entity is selected
pub fn DrawTransformHandles(self: *Renderer, engine_context: *EngineContext, compute_texture: *ComputeOutput, uniform: *const TransformHandles.Uniform) void {
    const zone = Tracy.ZoneInit("Renderer::DrawTransformHandles", @src());
    defer zone.Deinit();
    if (!compute_texture.IsCreated()) return;
    self.mPlatform.PushDebugGroup("Draw - Transform Handles");
    defer self.mPlatform.PopDebugGroup();
    self.mHandlesPipeline.Draw(engine_context, compute_texture, uniform);
}

/// The per view uniforms every render hands the renderer, from the camera's transform and viewpoint. The viewpoint's
/// size has to be set for this frame before calling, since the ray params are derived from it. The shape counts and
/// flags are filled in by the renderer once it knows them.
pub fn BuildPushConstants(transform_component: *const TransformComponent, viewpoint_component: *const ViewpointComponent) PushConstants {
    const ray_params = viewpoint_component.GetRayParams();
    return .{
        .mPosition = transform_component.GetWorldPosition().ToArray(),
        .mRotation = transform_component.GetWorldRotation().ToArray(),
        .mRayScale = ray_params.Scale.ToArray(),
        .mRayOffset = ray_params.Offset.ToArray(),
        .mPerspectiveFar = viewpoint_component.mPerspectiveFar,
        .mShapesCount = 0,
        .mDirectCount = 0,
        .mViewportWidth = @floatFromInt(viewpoint_component.mViewportWidth),
        .mViewportHeight = @floatFromInt(viewpoint_component.mViewportHeight),
        .mFlags = 0,
        .mHeatMetric = 0,
        .mHeatRedAt = 1,
        .mMediumScale = 1,
    };
}

/// Which scenes a render draws, see ShapeGeometry.ViewScenes
pub const ViewScenes = ShapeGeometry.ViewScenes;

/// Draws what `view_scenes` shows of the world through the camera into compute_texture, and fills in stats with
/// what it drew
pub fn RenderWorld(self: *Renderer, world_manager: *WorldManager, view_scenes: ViewScenes, stats: *RenderStats, engine_context: *EngineContext, push_constants: PushConstants, camera_view: CameraView, compute_texture: *ComputeOutput, rendering_mode: RenderingMode) !void {
    const zone = Tracy.ZoneInit("Renderer::RenderWorld", @src());
    defer zone.Deinit();

    //the screen each overlay is drawn on is what its layout fits into
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ world_manager, view_scenes.Overlays, camera_view });
    try self.Render(engine_context, world_manager, view_scenes, camera_view, stats, push_constants, compute_texture, rendering_mode);
}

/// RenderWorld for only the shapes in one scene, e.g. one template out of the several open in the template editing world
pub fn RenderScene(self: *Renderer, scene: Scene, stats: *RenderStats, engine_context: *EngineContext, push_constants: PushConstants, camera_view: CameraView, compute_texture: *ComputeOutput, rendering_mode: RenderingMode) !void {
    const zone = Tracy.ZoneInit("Renderer::RenderScene", @src());
    defer zone.Deinit();

    const scene_id = [_]Scene.Type{scene.mID};
    const view_scenes: ViewScenes = switch (scene.GetLayer()) {
        .GameLayer => .{ .Game = .{ .One = scene.mID }, .Overlays = &.{} },
        .OverlayLayer => .{ .Game = .None, .Overlays = &scene_id },
    };
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ scene.mManager, view_scenes.Overlays, camera_view });
    try self.Render(engine_context, scene.mManager, view_scenes, camera_view, stats, push_constants, compute_texture, rendering_mode);
}

fn Render(self: *Renderer, engine_context: *EngineContext, world: *WorldManager, view_scenes: ViewScenes, camera_view: CameraView, stats: *RenderStats, push_constants: PushConstants, compute_texture: *ComputeOutput, rendering_mode: RenderingMode) !void {
    self.mSDFPushConstants = push_constants;
    try engine_context.mSystems.RunSystem(Fill, engine_context, .{ self, world, view_scenes, camera_view, stats });
    self.mSDFShading.AddStats(stats);
    try self.EndRendering(stats, engine_context, compute_texture, rendering_mode);
}

/// Fills both passes' shapes from the world's trees (WorldBVH), refit to where everything is this frame: one shape for
/// each of a layer's tree items, in the tree's order, so the tree's own nodes are the pass's BVH. A layer the view
/// shows none of is left empty, so its pass is skipped. Every shape is in its tree's units: the overlay's in the world's
/// screen space (canvas units), which the overlay pass looks at from the camera as seen from there (OverlayPushConstants).
/// The part of a render that reads the world, as a system; the GPU work after it (EndRendering)
/// reads none of it:
///
///     try engine_context.mSystems.RunSystem(Renderer.Fill, engine_context, .{ renderer, world, view_scenes, camera_view, stats });
pub const Fill = struct {
    pub const Name = "RenderFill";

    pub fn Run(engine_context: *EngineContext, self: *Renderer, world: *WorldManager, view_scenes: ViewScenes, camera_view: CameraView, stats: *RenderStats) !void {
        try self.BeginRendering(engine_context.Keep());

        const bvh = &world.mBVH;
        const canvas = ShapeGeometry.WorldCanvas(world, camera_view);
        self.mOverlayCanvas = canvas;

        const game_scenes: u64 = switch (view_scenes.Game) {
            .All => std.math.maxInt(u64),
            .One => |scene_id| bvh.SceneBits(&.{scene_id}),
            .None => 0,
        };
        try self.FillLayer(engine_context, world, bvh.Tree(.OverlayLayer), &self.mR2D.mOverlayData, bvh.SceneBits(view_scenes.Overlays), camera_view.DisplayScale, stats);
        try self.FillLayer(engine_context, world, bvh.Tree(.GameLayer), &self.mR2D.mGameData, game_scenes, camera_view.DisplayScale, stats);
        //the overlay's lights are in canvas units already, like its shapes
        try self.GatherLights(engine_context, world, view_scenes, null);
    }
};

/// The lights (LightComponent) of the scenes `view_scenes` shows, each layer's into its pass's buffers
/// (RenderBuffers.mLights), in that pass's units: a game light in world space, an overlay light in canvas units the
/// way its transform is, or placed in world space by `overlay_canvas` when the overlay's shapes are (FillView)
fn GatherLights(self: *Renderer, engine_context: *EngineContext, world: *WorldManager, view_scenes: ViewScenes, overlay_canvas: ?OverlayCanvas.CanvasTransform) !void {
    const zone = Tracy.ZoneInit("Renderer::GatherLights", @src());
    defer zone.Deinit();
    const scratch_allocator = engine_context.Scratch();
    const keep_allocator = engine_context.Keep();
    const overlay_query = GroupQuery{ .And = &[_]GroupQuery{ .{ .Component = LightComponent }, .{ .Component = OverlayLayerTag } } };
    const game_query = GroupQuery{ .And = &[_]GroupQuery{ .{ .Component = LightComponent }, .{ .Component = GameLayerTag } } };

    for (view_scenes.Overlays) |scene_id| {
        const scene = world.GetScene(scene_id);
        if (!scene.IsActive() or scene.GetLayer() != .OverlayLayer) continue;
        const entity_ids = try scene.GetEntityGroup(scratch_allocator, overlay_query);
        for (entity_ids.items) |entity_id| try self.AddLight(keep_allocator, &self.mR2D.mOverlayData.mLights, world.GetEntity(entity_id), overlay_canvas);
    }

    const game_ids = switch (view_scenes.Game) {
        .All => try world.GetEntityGroup(scratch_allocator, game_query),
        .One => |scene_id| try world.GetScene(scene_id).GetEntityGroup(scratch_allocator, game_query),
        .None => return,
    };
    for (game_ids.items) |entity_id| try self.AddLight(keep_allocator, &self.mR2D.mGameData.mLights, world.GetEntity(entity_id), null);

    //the game's point lights reach the overlay too, after its own lights, its surfaces' channels choosing which light them
    if (view_scenes.Overlays.len == 0) return;
    for (self.mR2D.mGameData.mLights.items) |light| {
        const copy = light.OverlayCopy(self.mOverlayCanvas) orelse continue;
        try self.AppendLight(keep_allocator, &self.mR2D.mOverlayData.mLights, copy);
    }
}

/// Adds one light, unless its pass already has MAX_LIGHTS: then it is left out, warned about once
fn AddLight(self: *Renderer, keep_allocator: std.mem.Allocator, lights: *std.ArrayList(LightData), entity: Entity, canvas: ?OverlayCanvas.CanvasTransform) !void {
    const light = entity.GetComponent(LightComponent) orelse return;
    const transform = entity.GetComponent(TransformComponent) orelse return;
    try self.AppendLight(keep_allocator, lights, LightFor(light.*, transform.GetWorldPosition(), transform.GetWorldRotation(), canvas));
}

/// Adds `light` to a pass's lights unless it already has MAX_LIGHTS: then it is left out, warned about once
fn AppendLight(self: *Renderer, keep_allocator: std.mem.Allocator, lights: *std.ArrayList(LightData), light: LightData) !void {
    if (lights.items.len >= MAX_LIGHTS) {
        if (!self.mWarnedLights) std.log.warn("a pass has more than {d} lights: the rest aren't drawn", .{MAX_LIGHTS});
        self.mWarnedLights = true;
        return;
    }
    try lights.append(keep_allocator, light);
}

/// A light placed at `position`, turned by `rotation`, as a pass's marcher reads it. With `canvas`, the place and turn
/// are in canvas units and are moved into world space by it, its range with them
pub fn LightFor(light: LightComponent, position: Vec3(f32), rotation: Quat(f32), canvas: ?OverlayCanvas.CanvasTransform) LightData {
    var place = position;
    var turn = rotation;
    if (canvas) |c| {
        place = c.ToWorldPoint(place);
        turn = c.ToWorldRotation(turn);
    }
    var direction = turn.GetForwardDir();
    direction.Normalize();
    const color = light.mColor.MulScalar(light.mIntensity);
    return .{
        .Color = .{ color.x, color.y, color.z, 1 },
        .Position = .{ place.x, place.y, place.z, PointCutoff(@max(color.x, @max(color.y, color.z))) },
        .Direction = .{ direction.x, direction.y, direction.z, 0 },
        .Kind = light.mKind,
        .Channels = light.mChannels.mask,
    };
}

/// How bright a point light still has to be to count: past where it's dimmer than this it is left out
/// (SDFRayMarcher.LightReaching), the fade to it smoothed so there's no edge
pub const MIN_POINT_LIGHT: f32 = 1.0 / 256.0;

/// How far, in world units, a point light of `brightness` (its brightest color channel times its intensity) reaches
/// before it is dimmer than MIN_POINT_LIGHT: brightness / d^2 = MIN_POINT_LIGHT. A brighter light reaches further
pub fn PointCutoff(brightness: f32) f32 {
    return @sqrt(@max(brightness, 0) / MIN_POINT_LIGHT);
}

/// One layer's shapes for this render, one for each of `tree`'s items. An item with nothing to draw (hidden or gone since
/// the tree was built, in a scene the view doesn't show, a text's click box, a see-through quad, cut off by its mask)
/// is a shape a ray never hits (RenderBuffers.AddNone), so every other item keeps its place in the tree's leaves.
/// `display_scale` (CameraView.DisplayScale) is what an area's edge band pixels are at
fn FillLayer(self: *Renderer, engine_context: *EngineContext, world: *WorldManager, tree: *const WorldBVH.LayerTree, buffers: *Renderer2D.RenderBuffers, scenes: u64, display_scale: f32, stats: *RenderStats) !void {
    if (scenes == 0) return;
    const scratch_allocator = engine_context.Scratch();
    const keep_allocator = engine_context.Keep();
    const items = tree.mItems.items;

    //which items are drawn and the masks they're cut by, all found first: the masks' programs go in ahead of every merge's
    var masks: ShapeGeometry.ViewMasks = .{};
    var mask_finder = ShapeGeometry.MaskFinder{ .mAllocator = scratch_allocator, .mMasks = &masks };
    const drawn = try scratch_allocator.alloc(bool, items.len);
    const item_masks = try scratch_allocator.alloc(u32, items.len);
    for (items, tree.mBVHItems.items, drawn, item_masks) |item, bvh_item, *draws, *mask| {
        draws.* = Draws(world, item, bvh_item.Mask, scenes);
        mask.* = if (draws.*) try ItemMask(world, &mask_finder, item) else SDFProgram.NO_MASK;
    }
    try buffers.SetMasks(keep_allocator, &masks);

    //one shape for each item. A text's is never hit (its letters are drawn instead, added after every item's shape)
    var texts: std.ArrayList(DrawnText) = .empty;
    for (items, drawn, item_masks, 0..) |item, draws, mask, item_ind| {
        const before = buffers.mShapeBufferBase.items.len;
        if (draws) {
            if (item.Kind == .Text) {
                if (DrawsLetters(world, item)) try texts.append(scratch_allocator, .{ .Item = item, .Shape = @intCast(item_ind), .Mask = mask });
            } else {
                try self.DrawItem(engine_context, world, buffers, item, mask, &masks, display_scale);
                if (buffers.mShapeBufferBase.items.len != before) stats.TotalObjects += 1;
            }
        }
        if (buffers.mShapeBufferBase.items.len == before) try buffers.AddNone(keep_allocator);
        std.debug.assert(buffers.mShapeBufferBase.items.len == before + 1);
    }

    //each text's letters, in the order the texts were added (WorldItem.Order) rather than the tree's, so a tie between
    //two texts' letters goes the same way however the tree is built. Its letter tree, placed where the text is now,
    //hangs under the leaf that holds the text, so the GPU walks one tree
    std.sort.pdq(DrawnText, texts.items, {}, DrawnText.AddedBefore);
    const leaf_of = try LeafOfEachItem(scratch_allocator, tree.mNodes.items, items.len);
    var grafts: std.ArrayList(BVH.Graft) = .empty;
    var text_fills: std.AutoHashMapUnmanaged(Entity.Type, Renderer2D.TextFill) = .empty;
    for (texts.items) |text| {
        const entry = world.mBVH.mTexts.items[text.Item.Index];
        try grafts.append(scratch_allocator, .{
            .Leaf = leaf_of[text.Shape],
            .Nodes = try PlacedLetterTree(scratch_allocator, world, text.Item, entry),
            .FirstItem = @intCast(buffers.mShapeBufferBase.items.len),
        });
        try self.DrawLetters(engine_context, world, buffers, text, entry, &masks, &text_fills, stats);
    }
    //in their leaves' order, as GraftTrees takes them; a stable sort keeps one leaf's texts in the order they were added
    std.sort.block(BVH.Graft, grafts.items, {}, struct {
        fn Before(_: void, a: BVH.Graft, b: BVH.Graft) bool {
            return a.Leaf < b.Leaf;
        }
    }.Before);
    try buffers.FinishTree(keep_allocator, scratch_allocator, tree, grafts.items);
}

/// The leaf each of a tree's `item_count` items is in
fn LeafOfEachItem(scratch_allocator: std.mem.Allocator, nodes: []const BVH.Node, item_count: usize) ![]u32 {
    const leaf_of = try scratch_allocator.alloc(u32, item_count);
    for (nodes, 0..) |node, node_ind| {
        if (!node.IsLeaf()) continue;
        for (leaf_of[node.FirstItem()..][0..node.ItemCount()]) |*leaf| leaf.* = @intCast(node_ind);
    }
    return leaf_of;
}

/// A copy of a drawn text's letter tree, each node boxed where the text is now (WorldBVH.PlacedInk), to hang under its
/// leaf. Its right children and items still count from its root and its first letter
fn PlacedLetterTree(scratch_allocator: std.mem.Allocator, world: *WorldManager, item: WorldBVH.WorldItem, entry: WorldBVH.TextEntry) ![]BVH.Node {
    const zone = Tracy.ZoneInit("Renderer::PlacedLetterTree", @src());
    defer zone.Deinit();
    zone.Value(entry.NodeCount);

    const entity = world.GetEntity(item.Entity);
    //DrawsLetters found both
    const transform = entity.GetComponent(TransformComponent).?;
    const params = ShapeGeometry.GetTextParams(transform, entity.GetComponent(TextComponent).?);
    const nodes = try scratch_allocator.dupe(BVH.Node, world.mBVH.LetterTree(entry));
    for (nodes) |*node| node.SetBounds(WorldBVH.PlacedInk(transform, params, node.Bounds()));
    return nodes;
}

/// A text drawn this render: its item, its item's place (and its never hit shape's) and the mask its letters are cut by
const DrawnText = struct {
    Item: WorldBVH.WorldItem,
    Shape: u32,
    Mask: u32,

    fn AddedBefore(_: void, a: DrawnText, b: DrawnText) bool {
        return a.Item.Order < b.Item.Order;
    }
};

/// Whether a text item's letters are drawn (DrawLetters): not for a text with nothing to draw, shown off, no letters,
/// or stretched to nothing
fn DrawsLetters(world: *WorldManager, item: WorldBVH.WorldItem) bool {
    const entity = world.GetEntity(item.Entity);
    const transform = entity.GetComponent(TransformComponent) orelse return false;
    const surface = entity.GetComponent(SurfaceComponent) orelse return false;
    if (!surface.mShouldRender) return false;
    const text = entity.GetComponent(TextComponent) orelse return false;
    if (world.mBVH.mTexts.items[item.Index].NodeCount == 0) return false;
    const stretch = ShapeGeometry.GetTextParams(transform, text).Stretch;
    return stretch.x != 0 and stretch.y != 0;
}

/// One shape for each of a text's letters, in its letter tree's order (its letters' own), placed where the text is now.
/// A letter its mask cuts off altogether is a shape a ray never hits, so every other keeps its place in the tree
fn DrawLetters(self: *Renderer, engine_context: *EngineContext, world: *WorldManager, buffers: *Renderer2D.RenderBuffers, text: DrawnText, entry: WorldBVH.TextEntry, masks: *const ShapeGeometry.ViewMasks, text_fills: *std.AutoHashMapUnmanaged(Entity.Type, Renderer2D.TextFill), stats: *RenderStats) !void {
    const keep_allocator = engine_context.Keep();
    const entity = world.GetEntity(text.Item.Entity);
    //DrawsLetters found all of these
    const transform = entity.GetComponent(TransformComponent).?;
    const surface = entity.GetComponent(SurfaceComponent).?;
    const text_component = entity.GetComponent(TextComponent).?;
    const fill = try text_fills.getOrPut(engine_context.Scratch(), entity.mID);
    if (!fill.found_existing) fill.value_ptr.* = try Renderer2D.TextFill.Of(engine_context, text_component, surface, &self.mSDFShading);
    const params = ShapeGeometry.GetTextParams(transform, text_component);
    for (world.mBVH.Letters(entry)) |letter| {
        const before = buffers.mShapeBufferBase.items.len;
        try self.mR2D.DrawGlyph(buffers, engine_context, transform, params, letter, fill.value_ptr.*, null, text.Mask, masks, &self.mSDFShading);
        if (buffers.mShapeBufferBase.items.len == before) {
            try buffers.AddNone(keep_allocator);
        } else {
            stats.TotalObjects += 1;
        }
    }
}

/// The mask a tree item is cut by: its mask region's, found at the build (WorldItem.MaskRegion), so its letters don't
/// each look up their parents again. Found again from where it is now if that region has gone or stopped being one
/// since. Colliders have none, the same as raycasts against them
fn ItemMask(world: *WorldManager, mask_finder: *ShapeGeometry.MaskFinder, item: WorldBVH.WorldItem) !u32 {
    if (item.MaskRegion == Entity.NullObject) return SDFProgram.NO_MASK;
    const region = world.GetEntity(item.MaskRegion);
    if (!region.IsActive() or !region.HasComponent(MaskComponent)) return mask_finder.MaskOf(world.GetEntity(item.Entity), null);
    return mask_finder.RegionMask(region, null);
}

/// Whether a tree item can be drawn this render: in a scene the view shows, still there and not folded away, and a
/// kind that is drawn: never a collider (shown colliders are drawn by their stand-in Area items), a text only with its
/// letters (`item_mask`, its
/// BVH.Mask, has RENDER)
fn Draws(world: *WorldManager, item: WorldBVH.WorldItem, item_mask: u4, scenes: u64) bool {
    if (scenes & (@as(u64, 1) << @intCast(item.SceneSlot)) == 0) return false;
    const entity = world.GetEntity(item.Entity);
    if (!entity.IsActive() or entity.HasComponent(LayoutHiddenTag)) return false;
    return switch (item.Kind) {
        .Quad, .Merge, .Area => true,
        .Collider => false,
        .Text => item_mask & BVH.Mask.RENDER != 0,
    };
}

/// Draws one tree item other than a text (DrawLetters), in its tree's units (no canvas). Adds at most one shape,
/// none for one with nothing to draw
fn DrawItem(self: *Renderer, engine_context: *EngineContext, world: *WorldManager, buffers: *Renderer2D.RenderBuffers, item: WorldBVH.WorldItem, mask: u32, masks: *const ShapeGeometry.ViewMasks, display_scale: f32) !void {
    const entity = world.GetEntity(item.Entity);
    switch (item.Kind) {
        //drawn as one shape for all its parts, whether its root has a shape, a surface or a transform or not
        .Merge => try self.mR2D.DrawMerge(buffers, engine_context, entity, null, mask, masks, &self.mSDFShading),
        .Quad => {
            const transform = entity.GetComponent(TransformComponent) orelse return;
            const surface = entity.GetComponent(SurfaceComponent) orelse return;
            if (!surface.mShouldRender) return;
            const quad = ShapeGeometry.QuadOf(entity) orelse return;
            try self.DrawEntityQuad(buffers, engine_context, entity, transform, quad.*, surface, null, mask, masks);
        },
        //each with its own look, so its own shadings
        .Area => {
            const vis = WorldBVH.AreaVisOf(entity, item.Index) orelse return;
            const area = WorldBVH.ItemArea(engine_context, entity, item.Index, null) orelse return;
            const shadings = try Renderer2D.AddAreaShadings(engine_context, &self.mSDFShading, Renderer2D.VisLook(vis), display_scale);
            try Renderer2D.DrawArea(buffers, engine_context.Keep(), area, shadings);
        },
        .Collider, .Text => unreachable,
    }
}

/// The overlay pass's push constants from the render's: its own far distance, since the canvas always sits
/// CANVAS_DISTANCE out whatever the game camera sees, and with its shapes in canvas units (a render filled from the
/// tree, `canvas` set) the camera as seen from there (CanvasCameraView). The ray offset is the view's top left corner
/// one unit out, which is how far its corner rays go, and the same seen from the canvas
pub fn OverlayPushConstants(push_constants: PushConstants, canvas: ?OverlayCanvas.CanvasTransform) PushConstants {
    var overlay = push_constants;
    overlay.mPerspectiveFar = OverlayCanvas.FarDistance(@abs(push_constants.mRayOffset[0]), @abs(push_constants.mRayOffset[1]));
    if (canvas) |c| {
        overlay.mPosition = c.ToCanvasPoint(Vec3(f32).FromArray(push_constants.mPosition)).ToArray();
        overlay.mRotation = c.Rotation.Conjugate().MulQuat(Quat(f32).FromArray(push_constants.mRotation)).ToArray();
        overlay.mPerspectiveFar /= c.Scale;
        overlay.mMediumScale = c.Scale;
    }
    return overlay;
}

/// Fill the old way, with no tree: what the view shows gathered (ShapeGeometry.GatherViewShapes) and each
/// shape placed in front of its camera one at a time, the overlay's in world space, then found by testing them all.
/// What Fill is checked against in the tests. Never called by the engine, so it isn't compiled into it
pub const FillView = struct {
    pub const Name = "RenderFillView";

    pub fn Run(engine_context: *EngineContext, self: *Renderer, world: *WorldManager, view_scenes: ViewScenes, camera_view: CameraView, stats: *RenderStats) !void {
        const keep_allocator = engine_context.Keep();
        const scratch_allocator = engine_context.Scratch();
        try self.BeginRendering(keep_allocator);
        self.mOverlayCanvas = null;

        const view = try ShapeGeometry.GatherViewShapes(scratch_allocator, world, camera_view, view_scenes, ShapeGeometry.VISUALS_QUERY);
        try self.mR2D.mOverlayData.SetMasks(keep_allocator, &view.Masks);
        try self.mR2D.mGameData.SetMasks(keep_allocator, &view.Masks);
        stats.TotalObjects += view.Shapes.items.len;
        for (view.Shapes.items) |shape| try self.DrawShape(engine_context, shape, &view.Masks);

        //every area visualizer, then every collider's stand-in while colliders are shown, the way the tree has them
        try self.DrawViewAreas(engine_context, world, camera_view, view_scenes, AreaVisComponent, .Component);
        if (self.mShowColliders) try self.DrawViewAreas(engine_context, world, camera_view, view_scenes, ColliderComponent, .ColliderStandIn);
        if (self.mShowCameraViews and world == &engine_context.mGameWorld) try self.DrawViewAreas(engine_context, world, camera_view, view_scenes, ViewpointComponent, .CameraStandIn);
        self.mR2D.mOverlayData.FinishView();
        self.mR2D.mGameData.FinishView();
        //the overlay's shapes are placed in world space here, so its lights are too
        try self.GatherLights(engine_context, world, view_scenes, ShapeGeometry.WorldCanvas(world, camera_view));
    }
};

/// FillView's areas: one for each entity with `component` the view shows, drawing `from` (WorldBVH.AreaVisOf)
fn DrawViewAreas(self: *Renderer, engine_context: *EngineContext, world: *WorldManager, camera_view: CameraView, view_scenes: ViewScenes, comptime component: type, from: WorldBVH.AreaFrom) !void {
    const view = try ShapeGeometry.GatherViewShapes(engine_context.Scratch(), world, camera_view, view_scenes, .{ .Component = component });
    for (view.Shapes.items) |shape| {
        const vis = WorldBVH.AreaVisOf(shape.Entity, @intFromEnum(from)) orelse continue;
        const area = WorldBVH.ItemArea(engine_context, shape.Entity, @intFromEnum(from), shape.Canvas) orelse continue;
        const shadings = try Renderer2D.AddAreaShadings(engine_context, &self.mSDFShading, Renderer2D.VisLook(vis), camera_view.DisplayScale);
        try Renderer2D.DrawArea(self.ViewBuffers(shape.Canvas), engine_context.Keep(), area, shadings);
    }
}

/// The pass a gathered shape is drawn in: the overlay's when it has a canvas
fn ViewBuffers(self: *Renderer, canvas: ?OverlayCanvas.CanvasTransform) *Renderer2D.RenderBuffers {
    return if (canvas != null) &self.mR2D.mOverlayData else &self.mR2D.mGameData;
}

fn BeginRendering(self: *Renderer, keep_allocator: std.mem.Allocator) !void {
    const zone = Tracy.ZoneInit("Renderer::BeginRendering", @src());
    defer zone.Deinit();

    self.mR2D.StartBatch(keep_allocator);
    self.mSDFShading.Reset(keep_allocator, .ClearRetainingCapacity);
    self.mShownCopies.clearRetainingCapacity();

    //NOTE: temporary just add air as the medium
    const air_mat = MediumMaterial.MediumDatabase.get(.Air);
    _ = try self.mSDFShading.AddMedium(keep_allocator, Vec4(f32){ .x = 0.0, .y = 0.0, .z = 0.0, .w = 0.0 }, air_mat.RenderData.Absorption, air_mat.RenderData.Scattering);
}

/// One gathered shape (FillView), placed by its canvas
fn DrawShape(self: *Renderer, engine_context: *EngineContext, shape: ShapeGeometry.ViewShape, masks: *const ShapeGeometry.ViewMasks) anyerror!void {
    const entity = shape.Entity;
    const buffers = self.ViewBuffers(shape.Canvas);
    //a merge is drawn as one shape for all its parts, whether its root has a shape, a surface or a transform or not
    if (shape.Merge) return self.mR2D.DrawMerge(buffers, engine_context, entity, shape.Canvas, shape.Mask, masks, &self.mSDFShading);
    const transform_component = entity.GetComponent(TransformComponent).?;

    //a surface paints whatever the entity has, its shape or its text. a hidden one is skipped here and by picking
    //alike, so nothing can be clicked that isn't drawn
    const surface = entity.GetComponent(SurfaceComponent) orelse return;
    if (!surface.mShouldRender) return;

    if (ShapeGeometry.QuadOf(entity)) |quad| try self.DrawEntityQuad(buffers, engine_context, entity, transform_component, quad.*, surface, shape.Canvas, shape.Mask, masks);
    if (entity.GetComponent(TextComponent)) |text_component| {
        try self.mR2D.DrawText(buffers, engine_context, transform_component, text_component, surface, shape.Canvas, shape.Mask, masks, &self.mSDFShading);
    }
}

/// An entity's quad: the render target it shows in place of its texture when it is a viewport (ViewportComponent)
fn DrawEntityQuad(self: *Renderer, buffers: *Renderer2D.RenderBuffers, engine_context: *EngineContext, entity: Entity, transform: *const TransformComponent, quad: ShapeComponent.Quad, surface: *const SurfaceComponent, canvas: ?OverlayCanvas.CanvasTransform, mask: u32, masks: *const ShapeGeometry.ViewMasks) !void {
    //a quad showing a player's view samples its render target instead of its texture
    const shown = if (entity.GetComponent(ViewportComponent)) |viewport| try Viewports.ShownTarget(engine_context, viewport.*) else null;
    if (shown) |target| try self.mShownCopies.append(engine_context.Keep(), target);
    try self.mR2D.DrawQuad(buffers, engine_context, transform, quad, surface, shown, canvas, mask, masks, &self.mSDFShading);
}

/// Which compile of the shader a pass runs: the heatmap one while it's shown, otherwise the lean one unless the pass has
/// merges or marched shapes. Only right once the pass's shapes are sorted (SetBuffers), for the direct count
fn PassVariant(self: *const Renderer, pipeline_kind: RenderPipeline.PipelineType) PassPlan.ShaderVariant {
    if (self.mHeatmap != null) return .Heatmap;
    return PassPlan.VariantFor(
        self.mR2D.GetMergeCount(pipeline_kind),
        self.mR2D.GetShapeCount(pipeline_kind),
        self.mR2D.GetDirectCount(pipeline_kind),
        self.mR2D.GetLitShapes(pipeline_kind),
    );
}

fn EndRendering(self: *Renderer, stats: *RenderStats, engine_context: *EngineContext, compute_texture: *ComputeOutput, rendering_mode: RenderingMode) !void {
    const zone = Tracy.ZoneInit("Renderer::EndRendering", @src());
    defer zone.Deinit();

    self.mPlatform.PushDebugGroup("End Rendering");
    defer self.mPlatform.PopDebugGroup();

    //a layer with nothing in it skips its pass, and the other pass is told what it would have done
    const plan = PassPlan.Init(
        rendering_mode != .Game,
        rendering_mode != .Overlay,
        self.mR2D.GetShapeCount(.OverlayPipeline),
        self.mR2D.GetShapeCount(.GamePipeline),
    );

    //what the heatmap colors by, read only by its compile. Set before the overlay pass copies the push constants
    if (self.mHeatmap) |metric| {
        self.mSDFPushConstants.mHeatMetric = @intFromEnum(metric);
        self.mSDFPushConstants.mHeatRedAt = @floatFromInt(metric.RedAt());
    }

    if (plan.ClearTo != .None) {
        self.mPlatform.PushDebugGroup("Clear");
        defer self.mPlatform.PopDebugGroup();
        compute_texture.Clear(engine_context, if (plan.ClearTo == .GameBackground) PushConstants.GAME_BACKGROUND else PushConstants.OVERLAY_BACKGROUND);
        return;
    }

    //everything this render reads, copied up front in one copy pass, before either compute pass reads any of it: the
    //render targets its quads show, as they were last drawn, into the slots they sample, then its shapes and
    //shadings. The shadings are shared by both passes, so they go up once. Uploading between the passes instead would
    //make the second upload wait for the first pass to finish reading
    {
        self.mPlatform.PushDebugGroup("Upload Buffers");
        defer self.mPlatform.PopDebugGroup();
        const copy_pass = self.mPlatform.BeginCopyPass();
        defer self.mPlatform.EndCopyPass(copy_pass);

        for (self.mShownCopies.items) |shown| self.mTextureManager.CopyFromTexture(copy_pass, shown.Source, shown.Handle, shown.Width, shown.Height);
        if (plan.Overlay) try self.mR2D.SetBuffers(stats, engine_context, copy_pass, .OverlayPipeline);
        if (plan.Game) try self.mR2D.SetBuffers(stats, engine_context, copy_pass, .GamePipeline);
        try self.mSDFShading.SetBuffers(engine_context, copy_pass);
        try self.mRayQueue.Fit(engine_context, @intCast(compute_texture.GetWidth() * compute_texture.GetHeight()));
        self.mRayQueue.Reset(copy_pass);
    }

    //====================first overlay render pipeline======================================
    if (plan.Overlay) {
        self.mPlatform.PushDebugGroup("Draw - Overlay");
        defer self.mPlatform.PopDebugGroup();

        //a copy, since the game pass below still needs the camera itself
        var overlay_push_constants = OverlayPushConstants(self.mSDFPushConstants, self.mOverlayCanvas);
        overlay_push_constants.mShapesCount = self.mR2D.GetShapeCount(.OverlayPipeline);
        overlay_push_constants.mDirectCount = self.mR2D.GetDirectCount(.OverlayPipeline);
        overlay_push_constants.mLightCount = self.mR2D.GetLightCount(.OverlayPipeline);
        overlay_push_constants.mFlags = if (plan.OverlayOnGameBackground) PushConstants.FLAG_GAME_BACKGROUND else 0;
        if (self.mDumpOverlayBVH) {
            self.mDumpOverlayBVH = false;
            const buffers = &self.mR2D.mOverlayData;
            if (BVHDump.Write(engine_context, .{
                .Camera = overlay_push_constants,
                .Shapes = buffers.mShapeBufferBase.items,
                .Nodes = buffers.mBVHNodes.items,
            })) {
                std.log.info("Wrote the overlay pass's BVH to {s}", .{BVHDump.FILE_NAME});
            } else |err| {
                std.log.warn("Couldn't write the BVH dump: {t}", .{err});
            }
        }

        self.DrawLayer(engine_context, compute_texture, &self.mOverlayPipeline, .OverlayPipeline, overlay_push_constants, true);
    }

    //====================then the game layer, under what the overlay drew======================================
    if (plan.Game) {
        self.mPlatform.PushDebugGroup("Draw - Game");
        defer self.mPlatform.PopDebugGroup();

        self.mSDFPushConstants.mShapesCount = self.mR2D.GetShapeCount(.GamePipeline);
        self.mSDFPushConstants.mDirectCount = self.mR2D.GetDirectCount(.GamePipeline);
        self.mSDFPushConstants.mLightCount = self.mR2D.GetLightCount(.GamePipeline);
        self.mSDFPushConstants.mFlags = if (plan.GameUnderOverlay) PushConstants.FLAG_UNDER_OVERLAY else 0;
        //under an overlay it reads what that pass wrote, so the texture can't be swapped for a fresh one
        self.DrawLayer(engine_context, compute_texture, &self.mGamePipeline, .GamePipeline, self.mSDFPushConstants, !plan.GameUnderOverlay);
    }
}

/// One layer's pass: First over every pixel, then, unless it's the heatmap's, which isn't split, Overflow for the pixels
/// First had no room to queue and as many rounds of FindNext and ColorNext as its see-through surfaces need
/// (RayQueue.RoundsFor). Without any see-through surface no ray goes on, so First is the whole pass. Each kernel is a
/// compute pass of its own, since each reads what the one before wrote. `cycle` is whether the first may swap in a
/// fresh texture
fn DrawLayer(self: *Renderer, engine_context: *EngineContext, compute_texture: *ComputeOutput, pipeline: anytype, comptime pipeline_kind: RenderPipeline.PipelineType, push_constants: PushConstants, cycle: bool) void {
    const zone = Tracy.ZoneInit("Renderer::DrawLayer", @src());
    defer zone.Deinit();
    //recorded into the frame's command buffer along with every other render this frame, and the present after them
    const cmd = self.mPlatform.GetFrameCmdBuff();
    const layer: RayQueue.Layer = switch (pipeline_kind) {
        .OverlayPipeline => .Overlay,
        .GamePipeline => .Game,
    };
    const variant = self.PassVariant(pipeline_kind);
    //the same for every kernel of the pass
    const lights = Renderer.LightsUniform.Of(switch (pipeline_kind) {
        .OverlayPipeline => self.mR2D.mOverlayData.mLights.items,
        .GamePipeline => self.mR2D.mGameData.mLights.items,
    });
    const rounds = if (variant == .Heatmap) 0 else RayQueue.RoundsFor(self.mR2D.GetSeeThroughSurfaces(pipeline_kind));

    //First, Overflow, then each round's FindNext and ColorNext
    const steps: usize = if (rounds == 0) 1 else 2 + 2 * rounds;
    for (0..steps) |step| {
        const round: u32 = @intCast(step / 2);
        const kernel: SDFPipelineKernel = if (step == 0) .First else if (step == 1) .Overflow else if (step % 2 == 0) .FindNext else .ColorNext;
        var lists: RayQueue.Lists = switch (kernel) {
            .First => .{ .Out = RayQueue.QueueCounter(layer, 1), .Last = @intFromBool(rounds == 0), .Overflow = RayQueue.OverflowCounter(layer) },
            .Overflow => .{ .In = RayQueue.OverflowCounter(layer) },
            .FindNext => .{ .In = RayQueue.QueueCounter(layer, round), .Out = RayQueue.HitCounter(layer, round) },
            .ColorNext => .{ .In = RayQueue.HitCounter(layer, round), .Out = RayQueue.QueueCounter(layer, round + 1), .Last = @intFromBool(round == rounds) },
        };
        lists.Capacity = self.mRayQueue.mCapacity;

        const pass = compute_texture.BeginComputePass(engine_context, cycle and step == 0, &self.mRayQueue.Buffers());
        pipeline.Bind(pass, kernel, variant);
        self.mR2D.BindBuffers(pass, pipeline_kind);
        self.mSDFShading.BindBuffers(pass);
        self.mTextureManager.BindCompute(pass);
        pipeline.PushUniforms(cmd, push_constants);
        pipeline.PushLists(cmd, lists);
        pipeline.PushLights(cmd, &lights);
        if (kernel == .First) {
            pipeline.Dispatch(pass, @intCast(compute_texture.GetWidth()), @intCast(compute_texture.GetHeight()));
        } else {
            pipeline.DispatchQueued(pass, self.mRayQueue.CountersBuffer(), lists.In);
        }
        compute_texture.EndComputePass(pass);
    }
}
