const std = @import("std");
const RenderTargetComponent = @import("../ECSComponents/Shared/RenderTargetComponent.zig");
const builtin = @import("builtin");
const SSBO = @import("../SSBOs/SSBO.zig");
const sdl = @import("../Core/CImports.zig").sdl;
const VertexArray = @import("../VertexArrays/VertexArray.zig");
const VertexBuffer = @import("../VertexBuffers/VertexBuffer.zig");
const UniformBuffer = @import("../UniformBuffers/UniformBuffer.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const IndexBuffer = @import("../IndexBuffers/IndexBuffer.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const RenderStats = @import("../Core/EngineStats.zig").RenderStats;
const PipelineType = @import("RenderPipeline.zig").PipelineType;
const ShadingBuffers = @import("Renderer.zig").ShadingBuffers;
const SurfaceLighting = @import("Renderer.zig").SurfaceLighting;
const LightData = @import("Renderer.zig").LightData;
const ShapeType = @import("Renderer.zig").ShapeType;
const GPUAsserts = @import("../Core/GPUAsserts.zig");

const Assets = @import("../ECSComponents/AComponents.zig");
const Texture2D = Assets.Texture2D;
const TextAsset = Assets.TextAsset;

const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;
const Mat4 = MathTypes.Mat4;

const SDFFunctions = @import("../Math/SDFFunctions.zig");
const THICKNESS_2D = SDFFunctions.THICKNESS_2D;
const Aabb = @import("../Math/Aabb.zig");

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const EntityTransformComponent = EntityComponents.TransformComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const AreaVisComponent = EntityComponents.AreaVisComponent;
const ViewpointComponent = EntityComponents.ViewpointComponent;

const StorageBufferBinding = @import("RenderPlatform.zig").StorageBufferBinding;
const TextLayout = @import("TextLayout.zig");
const CanvasTransform = @import("../Math/OverlayCanvas.zig").CanvasTransform;
const ShapeGeometry = @import("ShapeGeometry.zig");
const WorldBVH = @import("../Core/WorldBVH.zig");
const BVH = @import("../Core/BVH.zig");
const SDFProgram = @import("SDFProgram.zig");
const SDFCompiler = @import("SDFCompiler.zig");
const Entity = @import("../ECSObjects/Entity.zig");

const Tracy = @import("../Core/Tracy.zig");

const Renderer2D = @This();

const MAX_PATH_LEN = 256;

const is_spirv = builtin.target.cpu.arch.isSpirV();

const ResetOptions = enum {
    ClearAndFree,
    ClearRetainingCapacity,
};

/// One shape as the marcher finds it: everything every step of the search reads, the same layout for every kind of
/// shape. What is only needed once a shape is the one hit lives in its ShapeSurface, so the search reads less per shape
pub const ShapeData = extern struct {
    /// The ray checks how see-through the surface it hits is, and if it is at all, goes on to what is behind it.
    /// Without it a surface hides what is behind it whatever its alpha
    pub const FLAG_TRANSPARENT: u32 = 1 << 0;
    /// Lit by the pass's lights (SurfaceComponent mLitAmount above 0). Without it the color is the surface's own, and
    /// the marcher never looks at a light for it
    pub const FLAG_LIT: u32 = 1 << 1;
    /// A quad whose texture has holes (Texture2D.Alpha.HasHoles): its hit test reads the texture where the ray hits and
    /// passes over a hole within the same search, the way a gap in a letter is, so the ray never spends a see-through
    /// segment on it. Without FLAG_TRANSPARENT the rest of it is solid
    pub const FLAG_CUTOUT: u32 = 1 << 2;

    /// FLAG_LIT for a shape painted with `lighting`
    pub fn LitFlag(lighting: SurfaceLighting) u32 {
        return if (lighting.IsLit()) FLAG_LIT else 0;
    }

    /// The FLAG_ bits for what a surface painted with `options` over a texture whose alpha holds `alpha` lets through:
    /// see-through for a tint below 1 or part see-through pixels, and for holes a cutout on a quad (`cuts_holes`), the
    /// only shape whose hit test reads its texture. Any other shape is see-through where its texture has holes
    pub fn SeeThroughFlags(options: Texture2D.TexOptions, alpha: Texture2D.Alpha, comptime cuts_holes: bool) u32 {
        var flags: u32 = 0;
        if (options.mColor.w < 1 or alpha.HasPartial) flags |= FLAG_TRANSPARENT;
        if (alpha.HasHoles) flags |= if (cuts_holes) FLAG_CUTOUT else FLAG_TRANSPARENT;
        return flags;
    }

    //where the shape is and how it is turned, as the move from world space into the shape's own space, where it is axis
    //aligned and centered on the origin: the shape's own x, y and z axes in world space, each with -dot(axis, center)
    //in w. A world point's coordinate along one is dot(axis.xyz, point) + axis.w, and a direction's dot(axis.xyz, dir).
    //Worked out once on the CPU (ShapeAxes) rather than rotating by a quaternion for every ray test. For a glyph the
    //center is its box's center, not the pen position it was laid out from
    AxisX: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    AxisY: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    AxisZ: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT,
    //half extents for the box shapes, quads and glyphs, including their THICKNESS_2D depth
    Size: if (is_spirv) Vec3(f32).VectorT else Vec3(f32).ArrayT,
    //what Type says. A quad's corner radii: world units, already scaled and clamped to at most half the smaller
    //side, in SDFFunctions' order (x top right, y bottom right, z top left, w bottom left). Unused (0) for a glyph
    Params: if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT align(16),
    Type: ShapeType,
    //the mask it is cut by (SDFProgram.MaskData), which is cut by the masks around it in turn. SDFProgram.NO_MASK for none
    MaskIndex: u32,
    //its ShapeSurface
    SurfaceIndex: u32,
    //the FLAG_ bits: behavior the developer turns on per shape that costs extra checks. A shape without a flag never
    //pays for what it turns on. Never set on their own, only from what the shape's component asks for
    Flags: u32,
};

/// The AxisX, AxisY and AxisZ of a shape centered at `center` and turned by `rotation`: its own axes in world space,
/// each with -dot(axis, center) in w (see ShapeData)
pub fn ShapeAxes(center: Vec3(f32), rotation: Quat(f32)) [3]Vec4(f32).ArrayT {
    var axes: [3]Vec4(f32).ArrayT = undefined;
    for (rotation.Axes(), &axes) |world_axis, *axis| {
        axis.* = .{ world_axis.x, world_axis.y, world_axis.z, -world_axis.Dot(center) };
    }
    return axes;
}

/// What only the shape that was hit needs: which surfaces it is shaded with. The same slots for every kind of shape,
/// read the way its Type says
pub const ShapeSurface = extern struct {
    //what a hit on the shape is painted with: a quad's surface, a glyph's text fill (its color and texture)
    ShadingHandle: u32,
    //a quad's border band's solid color surface, drawn instead of ShadingHandle's within BorderWidth of its edge. A
    //solid's band is along a box's edges or round a sphere's outline (SDFFunctions.InIMBoxEdge, InIMSphereRim).
    //ShadingHandle again for a shape without a border
    BorderShadingHandle: u32,
    //a quad's border: world units, already scaled and kept to at most half the smaller side. A solid's band: pixels
    //on screen, sized at each hit by its distance from the camera (SDFRayMarcher's mPixelSpread). 0 for none
    BorderWidth: f32,
    //a glyph's atlas entry: where its letter is in the font atlas, shared by every glyph of that letter
    //(ShadingBuffers.GlyphSurface). Unused by other shapes
    AtlasHandle: u32 = 0,
};

comptime {
    GPUAsserts.AssertGPULayout(ShapeData);
    GPUAsserts.AssertGPULayout(ShapeSurface);
}

pub const RenderBuffers = struct {
    mShapeBuffer: SSBO = .{},
    mShapeBufferBase: std.ArrayList(ShapeData) = .empty,

    mSurfaceBuffer: SSBO = .{},
    mSurfaceBufferBase: std.ArrayList(ShapeSurface) = .empty,

    /// The view's masks (ShapeGeometry.ViewMasks), shared by every shape under each. Uploaded as they are: a shape's
    /// MaskIndex is into them
    mMaskBuffer: SSBO = .{},
    mMaskBufferBase: std.ArrayList(SDFProgram.MaskData) = .empty,
    /// Every program this batch runs: the masks' first, as the view made them, then each merge's (DrawMerge)
    mPrograms: SDFCompiler.Programs = .{},
    mInstrBuffer: SSBO = .{},
    mPartBuffer: SSBO = .{},

    /// How many of the shapes, from the front, are found with a ray test straight against them; the rest are marched.
    /// Every shape is direct for now. Set by FinishTree or FinishView
    mDirectCount: u32 = 0,

    /// The BVH over the direct shapes: the world's tree for this layer with its texts' letter trees under their leaves
    /// (FinishTree), whose leaves' items are runs of the shapes, since they were added in its order. Empty for a view
    /// filled the old way (FinishView)
    mBVHNodes: std.ArrayList(BVH.Node) = .empty,
    /// mBVHNodes on the GPU, uploaded with the shapes. Its node count is the root's Skip, and there is no tree when
    /// there are no direct shapes
    mNodeBuffer: SSBO = .{},

    /// How many of the shapes are quads and how many glyphs, for the stats
    mQuadCount: usize = 0,
    mGlyphCount: usize = 0,
    mMergeCount: usize = 0,
    /// The surfaces of the shapes flagged see-through, two for a solid's near and far sides: the most a ray can go on
    /// through, so how many rounds the pass's queued rays need (RayQueue.RoundsFor)
    mSeeThroughSurfaces: u32 = 0,
    /// The shapes flagged lit, which need the full shader (PassPlan.VariantFor) even with no light in the pass, since
    /// then they are black
    mLitShapes: u32 = 0,

    /// The pass's lights (LightComponent), in its units, at most Renderer.MAX_LIGHTS. Pushed to the GPU as a uniform
    /// (Renderer.LightsUniform), their count in the push constants
    mLights: std.ArrayList(LightData) = .empty,

    /// `layer` names the layer they are for, at the front of their names ("Game layer shapes")
    pub fn Init(self: *RenderBuffers, engine_context: *EngineContext, comptime layer: []const u8) !void {
        self.mShapeBuffer.Init(engine_context, layer ++ " shapes", @sizeOf(ShapeData) * 100, 2, .Compute);
        self.mShapeBufferBase = try std.ArrayList(ShapeData).initCapacity(engine_context.Keep(), 100);

        self.mSurfaceBuffer.Init(engine_context, layer ++ " surfaces", @sizeOf(ShapeSurface) * 100, 3, .Compute);
        self.mSurfaceBufferBase = try std.ArrayList(ShapeSurface).initCapacity(engine_context.Keep(), 100);

        self.mMaskBuffer.Init(engine_context, layer ++ " masks", @sizeOf(SDFProgram.MaskData) * 16, 4, .Compute);

        //a tree over 100 shapes in leaves of up to 4 is around 50 to 70 nodes
        self.mNodeBuffer.Init(engine_context, layer ++ " BVH nodes", @sizeOf(BVH.Node) * 64, 5, .Compute);

        //a one shape mask is one instruction and one part
        self.mInstrBuffer.Init(engine_context, layer ++ " mask instructions", @sizeOf(SDFProgram.Instr) * 16, 6, .Compute);
        self.mPartBuffer.Init(engine_context, layer ++ " mask parts", @sizeOf(SDFProgram.Part) * 16, 7, .Compute);
    }
    pub fn Deinit(self: *RenderBuffers, engine_context: *EngineContext) void {
        self.mShapeBuffer.Deinit(engine_context);
        self.mShapeBufferBase.deinit(engine_context.Keep());

        self.mSurfaceBuffer.Deinit(engine_context);
        self.mSurfaceBufferBase.deinit(engine_context.Keep());

        self.mMaskBuffer.Deinit(engine_context);
        self.mMaskBufferBase.deinit(engine_context.Keep());
        self.mPrograms.Deinit(engine_context.Keep());
        self.mInstrBuffer.Deinit(engine_context);
        self.mPartBuffer.Deinit(engine_context);

        self.mBVHNodes.deinit(engine_context.Keep());
        self.mNodeBuffer.Deinit(engine_context);

        self.mLights.deinit(engine_context.Keep());
    }
    pub fn Reset(self: *RenderBuffers, keep_allocator: std.mem.Allocator, reset_options: ResetOptions) void {
        switch (reset_options) {
            .ClearAndFree => {
                self.mShapeBufferBase.clearAndFree(keep_allocator);
                self.mSurfaceBufferBase.clearAndFree(keep_allocator);
                self.mMaskBufferBase.clearAndFree(keep_allocator);
                self.mPrograms.Deinit(keep_allocator);
                self.mPrograms = .{};
                self.mBVHNodes.clearAndFree(keep_allocator);
                self.mLights.clearAndFree(keep_allocator);
            },
            .ClearRetainingCapacity => {
                self.mShapeBufferBase.clearRetainingCapacity();
                self.mSurfaceBufferBase.clearRetainingCapacity();
                self.mMaskBufferBase.clearRetainingCapacity();
                self.mPrograms.Clear();
                self.mBVHNodes.clearRetainingCapacity();
                self.mLights.clearRetainingCapacity();
            },
        }
        self.mQuadCount = 0;
        self.mGlyphCount = 0;
        self.mMergeCount = 0;
        self.mSeeThroughSurfaces = 0;
        self.mLitShapes = 0;
        self.mDirectCount = 0;
    }
    pub fn SetBuffers(self: *RenderBuffers, stats: *RenderStats, engine_context: *EngineContext, copy_pass: *anyopaque) !void {
        const zone = Tracy.ZoneInit("Renderer2D::SetBuffers", @src());
        defer zone.Deinit();

        const shape_byte_size = self.mShapeBufferBase.items.len * @sizeOf(ShapeData);
        _ = self.mShapeBuffer.SetData(engine_context, copy_pass, self.mShapeBufferBase.items.ptr, shape_byte_size, 0);

        const surface_byte_size = self.mSurfaceBufferBase.items.len * @sizeOf(ShapeSurface);
        _ = self.mSurfaceBuffer.SetData(engine_context, copy_pass, self.mSurfaceBufferBase.items.ptr, surface_byte_size, 0);

        //masks and their shapes' programs
        const mask_byte_size = self.mMaskBufferBase.items.len * @sizeOf(SDFProgram.MaskData);
        _ = self.mMaskBuffer.SetData(engine_context, copy_pass, self.mMaskBufferBase.items.ptr, mask_byte_size, 0);
        const instrs = self.mPrograms.mInstrs.items;
        _ = self.mInstrBuffer.SetData(engine_context, copy_pass, instrs.ptr, instrs.len * @sizeOf(SDFProgram.Instr), 0);
        const parts = self.mPrograms.mParts.items;
        _ = self.mPartBuffer.SetData(engine_context, copy_pass, parts.ptr, parts.len * @sizeOf(SDFProgram.Part), 0);

        //the BVH over the direct shapes
        const node_byte_size = self.mBVHNodes.items.len * @sizeOf(BVH.Node);
        _ = self.mNodeBuffer.SetData(engine_context, copy_pass, self.mBVHNodes.items.ptr, node_byte_size, 0);
        //added to stats: the overlay and game passes each have their own quads and glyphs
        stats.OutputQuadNum += self.mQuadCount;
        stats.OutputGlyphNum += self.mGlyphCount;
        stats.OutputMergeNum += self.mMergeCount;
    }
    pub fn BindBuffers(self: RenderBuffers, render_pass: *anyopaque) void {
        self.mShapeBuffer.Bind(render_pass);
        self.mSurfaceBuffer.Bind(render_pass);
        self.mMaskBuffer.Bind(render_pass);
        self.mNodeBuffer.Bind(render_pass);
        self.mInstrBuffer.Bind(render_pass);
        self.mPartBuffer.Bind(render_pass);
    }

    /// The masks every shape added after points into by its MaskIndex (ShapeGeometry.ViewMasks). First, while the
    /// programs are empty, so the masks' program ranges stay right
    pub fn SetMasks(self: *RenderBuffers, keep_allocator: std.mem.Allocator, masks: *const ShapeGeometry.ViewMasks) !void {
        std.debug.assert(self.mPrograms.mInstrs.items.len == 0);
        try self.mMaskBufferBase.appendSlice(keep_allocator, masks.mMasks.items);
        try self.mPrograms.mInstrs.appendSlice(keep_allocator, masks.mPrograms.mInstrs.items);
        try self.mPrograms.mParts.appendSlice(keep_allocator, masks.mPrograms.mParts.items);
        try self.mPrograms.mPartSurfaces.appendSlice(keep_allocator, masks.mPrograms.mPartSurfaces.items);
    }

    /// Adds a shape and its surface, pointing the shape at it. The shape's SurfaceIndex is filled in here
    fn AddShape(self: *RenderBuffers, keep_allocator: std.mem.Allocator, shape: ShapeData, surface: ShapeSurface) !void {
        var added = shape;
        added.SurfaceIndex = @intCast(self.mSurfaceBufferBase.items.len);
        try self.mSurfaceBufferBase.append(keep_allocator, surface);
        try self.mShapeBufferBase.append(keep_allocator, added);
        switch (shape.Type) {
            .Quad => self.mQuadCount += 1,
            .Glyph => self.mGlyphCount += 1,
            .Merge => self.mMergeCount += 1,
            .Box, .Sphere, .TaperedBox, .None => {},
        }
        if (shape.Flags & ShapeData.FLAG_TRANSPARENT != 0) self.mSeeThroughSurfaces += if (shape.Type.IsSolid()) 2 else 1;
        if (shape.Flags & ShapeData.FLAG_LIT != 0) self.mLitShapes += 1;
    }

    /// A shape that is never drawn, which a ray test always misses: a tree item with nothing to draw this render (a
    /// text's click box, a see-through quad, something hidden or in a scene the view doesn't show), so every other
    /// item stays at its place in the tree's leaves
    pub fn AddNone(self: *RenderBuffers, keep_allocator: std.mem.Allocator) !void {
        const zero = [4]f32{ 0, 0, 0, 0 };
        try self.AddShape(keep_allocator, .{
            .AxisX = zero,
            .AxisY = zero,
            .AxisZ = zero,
            .Size = .{ 0, 0, 0 },
            .Params = zero,
            .Type = .None,
            .MaskIndex = SDFProgram.NO_MASK,
            .SurfaceIndex = undefined,
            .Flags = 0,
        }, .{ .ShadingHandle = 0, .BorderShadingHandle = 0, .BorderWidth = 0 });
    }

    /// Done adding one shape for each of `tree`'s items, in its order, then its texts' letters' shapes: this layer's BVH
    /// is the tree with `grafts`, the texts' letter trees, hung under their leaves (BVH.GraftTrees). Every shape is
    /// direct. Each item's shape's SurfaceIndex, which is what a tie at exactly the same depth goes by
    /// (SDFRayMarcher.HitOrder), becomes its item's Order, so the tie goes the same way whatever shape the tree is in.
    /// A letter's is its own place, after every item's, its texts in the order they were added
    pub fn FinishTree(self: *RenderBuffers, keep_allocator: std.mem.Allocator, scratch_allocator: std.mem.Allocator, tree: *const WorldBVH.LayerTree, grafts: []const BVH.Graft) !void {
        const items = tree.mItems.items;
        std.debug.assert(self.mShapeBufferBase.items.len >= items.len);
        const added = try scratch_allocator.dupe(ShapeSurface, self.mSurfaceBufferBase.items[0..items.len]);
        for (self.mShapeBufferBase.items[0..items.len], items) |*shape, item| {
            self.mSurfaceBufferBase.items[item.Order] = added[shape.SurfaceIndex];
            shape.SurfaceIndex = item.Order;
        }
        try BVH.GraftTrees(keep_allocator, scratch_allocator, tree.mNodes.items, grafts, &self.mBVHNodes);
        self.mDirectCount = @intCast(self.mShapeBufferBase.items.len);
    }

    /// Done adding a view's shapes the old way, one at a time with no tree (Renderer.FillView): every shape direct, found
    /// by testing them all
    pub fn FinishView(self: *RenderBuffers) void {
        self.mDirectCount = @intCast(self.mShapeBufferBase.items.len);
    }
};

mGameData: RenderBuffers = .{},
mOverlayData: RenderBuffers = .{},
/// The merges already warned about being nested too deep to draw, so each is only warned about once
mWarnedMerges: std.AutoHashMapUnmanaged(Entity.Type, void) = .empty,

pub fn Init(self: *Renderer2D, engine_context: *EngineContext) !void {
    try self.mGameData.Init(engine_context, "Game layer");
    try self.mOverlayData.Init(engine_context, "Overlay layer");
}

pub fn Deinit(self: *Renderer2D, engine_context: *EngineContext) void {
    self.mGameData.Deinit(engine_context);
    self.mOverlayData.Deinit(engine_context);
    self.mWarnedMerges.deinit(engine_context.Keep());
}

pub fn StartBatch(self: *Renderer2D, keep_allocator: std.mem.Allocator) void {
    self.mGameData.Reset(keep_allocator, .ClearRetainingCapacity);
    self.mOverlayData.Reset(keep_allocator, .ClearRetainingCapacity);
}

pub fn SetBuffers(self: *Renderer2D, stats: *RenderStats, engine_context: *EngineContext, copy_pass: *anyopaque, pipeline_t: PipelineType) !void {
    switch (pipeline_t) {
        .GamePipeline => {
            try self.mGameData.SetBuffers(stats, engine_context, copy_pass);
            stats.GameBVH = stats.GameBVH.Bigger(BVH.Stats(self.mGameData.mBVHNodes.items));
        },
        .OverlayPipeline => {
            try self.mOverlayData.SetBuffers(stats, engine_context, copy_pass);
            stats.OverlayBVH = stats.OverlayBVH.Bigger(BVH.Stats(self.mOverlayData.mBVHNodes.items));
        },
    }
}

pub fn BindBuffers(self: Renderer2D, render_pass: *anyopaque, pipeline_t: PipelineType) void {
    switch (pipeline_t) {
        .GamePipeline => self.mGameData.BindBuffers(render_pass),
        .OverlayPipeline => self.mOverlayData.BindBuffers(render_pass),
    }
}

/// How many shapes a pass has to march past, every kind together
pub fn GetShapeCount(self: Renderer2D, pipeline_kind: PipelineType) u32 {
    return switch (pipeline_kind) {
        .GamePipeline => @intCast(self.mGameData.mShapeBufferBase.items.len),
        .OverlayPipeline => @intCast(self.mOverlayData.mShapeBufferBase.items.len),
    };
}

/// How many of a pass's shapes, from the front of its buffer, are found with a ray test straight against them. The
/// rest are marched. Only right once its SetBuffers has sorted them
pub fn GetDirectCount(self: Renderer2D, pipeline_kind: PipelineType) u32 {
    return switch (pipeline_kind) {
        .GamePipeline => self.mGameData.mDirectCount,
        .OverlayPipeline => self.mOverlayData.mDirectCount,
    };
}

/// How many merges (MergeComponent) a pass draws, which decide whether it needs the full shader (PassPlan.VariantFor)
pub fn GetSeeThroughSurfaces(self: Renderer2D, pipeline_kind: PipelineType) u32 {
    return switch (pipeline_kind) {
        .GamePipeline => self.mGameData.mSeeThroughSurfaces,
        .OverlayPipeline => self.mOverlayData.mSeeThroughSurfaces,
    };
}

pub fn GetMergeCount(self: Renderer2D, pipeline_kind: PipelineType) usize {
    return switch (pipeline_kind) {
        .GamePipeline => self.mGameData.mMergeCount,
        .OverlayPipeline => self.mOverlayData.mMergeCount,
    };
}

/// How many of a pass's shapes are lit (ShapeData.FLAG_LIT), which decide whether it needs the full shader
pub fn GetLitShapes(self: Renderer2D, pipeline_kind: PipelineType) u32 {
    return switch (pipeline_kind) {
        .GamePipeline => self.mGameData.mLitShapes,
        .OverlayPipeline => self.mOverlayData.mLitShapes,
    };
}

/// How many lights a pass has
pub fn GetLightCount(self: Renderer2D, pipeline_kind: PipelineType) u32 {
    return switch (pipeline_kind) {
        .GamePipeline => @intCast(self.mGameData.mLights.items.len),
        .OverlayPipeline => @intCast(self.mOverlayData.mLights.items.len),
    };
}

/// Whether a quad painted with `surface` draws nothing at all: a fill and a border (if it has one) both fully
/// see-through. Its texture doesn't matter, since the fill color tints it (SDFRayMarcher.SurfaceColor). Such a quad is
/// only there to be clicked, like a menu row's button until it is hovered, and picking tests its box on the CPU, so it
/// is left out of the shapes
pub fn QuadDrawsNothing(surface: SurfaceComponent) bool {
    if (surface.mTexOptions.mColor.w > 0) return false;
    return surface.mBorderWidth <= 0 or surface.mBorderColor.w <= 0;
}

pub fn DrawQuad(
    self: *Renderer2D,
    buffers: *RenderBuffers, //the pass it is drawn in
    engine_context: *EngineContext,
    transform_component: *const EntityTransformComponent,
    quad: ShapeComponent.Quad,
    surface: *const SurfaceComponent, //what it is painted with
    shown: ?RenderTargetComponent.Shown, //a render target it shows in place of its texture (ViewportComponent)
    canvas: ?CanvasTransform, //set for overlay scenes, whose transforms are in canvas units, and drawn in the overlay pass
    mask: u32, //the mask it is cut by, into `masks`, SDFProgram.NO_MASK for none
    masks: *const ShapeGeometry.ViewMasks,
    shading_buff: *ShadingBuffers,
) !void {
    _ = self;
    //invisible: nothing to draw, and every pixel under it would start a whole new walk past it
    if (QuadDrawsNothing(surface.*)) return;
    //the same box picking tests against
    const box = ShapeGeometry.QuadBox(transform_component, quad, surface.mBorderWidth, canvas);
    //cut off altogether: nothing to draw, and nothing for every pixel to march past
    if (masks.CutsOff(mask, box)) return;

    const texture_asset = try surface.mTexture.GetAsset(engine_context, Texture2D);

    const lighting = SurfaceLighting.Of(surface);
    const shading_handle = if (shown) |target|
        try shading_buff.AddSurfaceSlot(engine_context.Keep(), &surface.mTexOptions, target.Handle, target.Width, target.Height, lighting)
    else
        try shading_buff.AddSurface(engine_context.Keep(), &surface.mTexOptions, texture_asset, lighting);

    //a render target shown in place of the texture is drawn solid: only its tint lets anything through
    const texture_alpha: Texture2D.Alpha = if (shown != null) .solid else texture_asset.GetAlpha();
    var shading_flag: u32 = ShapeData.LitFlag(lighting) | ShapeData.SeeThroughFlags(surface.mTexOptions, texture_alpha, true);

    //the border is a solid color: its own surface, which the marcher draws untextured
    var border_shading_handle = shading_handle;
    if (box.BorderWidth > 0) {
        var border_options: Texture2D.TexOptions = .default;
        border_options.mColor = surface.mBorderColor;
        border_shading_handle = try shading_buff.AddSurface(engine_context.Keep(), &border_options, texture_asset, lighting);
        if (surface.mBorderColor.w < 1.0) shading_flag |= ShapeData.FLAG_TRANSPARENT;
    }

    const axes = ShapeAxes(box.Center, box.Rotation);
    try buffers.AddShape(engine_context.Keep(), .{
        .AxisX = axes[0],
        .AxisY = axes[1],
        .AxisZ = axes[2],
        .Size = box.HalfExtents.ToArray(),
        .Params = box.CornerRadii.ToArray(),
        .Type = .Quad,
        .MaskIndex = mask,
        .SurfaceIndex = undefined,
        .Flags = shading_flag,
    }, .{
        .ShadingHandle = @intCast(shading_handle),
        .BorderShadingHandle = @intCast(border_shading_handle),
        .BorderWidth = box.BorderWidth,
    });
}

/// Draws a merge (MergeComponent) as one shape: compiled into its pass's programs, a plate over the rectangle its parts
/// lie within, where its program says, each part painted with its surface the way a quad is, blended where they meet.
/// Its root's surface, if it has one, gives its border, around the whole merged outline
pub fn DrawMerge(
    self: *Renderer2D,
    buffers: *RenderBuffers, //the pass it is drawn in
    engine_context: *EngineContext,
    root: Entity,
    canvas: ?CanvasTransform, //set for overlay scenes, whose transforms are in canvas units, and drawn in the overlay pass
    mask: u32, //the mask it is cut by, into `masks`, SDFProgram.NO_MASK for none
    masks: *const ShapeGeometry.ViewMasks,
    shading_buff: *ShadingBuffers,
) !void {
    const zone = Tracy.ZoneInit("Renderer2D::DrawMerge", @src());
    defer zone.Deinit();
    const keep_allocator = engine_context.Keep();

    const compiled = SDFCompiler.Compile(keep_allocator, root, canvas, &buffers.mPrograms) catch |err| switch (err) {
        error.MergeTooDeep => {
            const warned = try self.mWarnedMerges.getOrPut(keep_allocator, root.mID);
            if (!warned.found_existing) std.log.warn("merge on entity {d} isn't drawn: merges subtracted or intersected inside each other need more than {d} stack slots", .{ root.mID, SDFProgram.MAX_STACK });
            return;
        },
        else => return err,
    };
    if (compiled.Parts.Count == 0) return;

    const box = ShapeGeometry.MergeBox(compiled);
    //cut off altogether: nothing to draw, and nothing for every pixel to march past
    if (masks.CutsOff(mask, box)) return;

    //a root with no surface draws with a plain one
    var plain = SurfaceComponent{};
    plain.mTexture.mManager = &engine_context.mAssetManager;
    const surface = root.GetComponent(SurfaceComponent) orelse &plain;
    const texture_asset = try surface.mTexture.GetAsset(engine_context, Texture2D);
    //the whole merge is lit the way its root's surface is, after its parts' colors are blended (SDFRayMarcher.Lit)
    const lighting = SurfaceLighting.Of(surface);
    const shading_handle = try shading_buff.AddSurface(keep_allocator, &surface.mTexOptions, texture_asset, lighting);

    //each part's shading, from the surface that paints it, added once for every part it paints. See-through where any
    //of them is, the way a quad's surface is
    var shading_flag: u32 = ShapeData.LitFlag(lighting);
    var painters: std.AutoHashMapUnmanaged(Entity.Type, u32) = .empty;
    defer painters.deinit(keep_allocator);
    var plain_shading: ?u32 = null;
    const first = compiled.Parts.First;
    for (buffers.mPrograms.mParts.items[first..][0..compiled.Parts.Count], buffers.mPrograms.mPartSurfaces.items[first..][0..compiled.Parts.Count]) |*part, painter| {
        const painter_entity = painter orelse {
            if (plain_shading == null) plain_shading = @intCast(try PlainShading(engine_context, shading_buff, &plain));
            part.Shading = plain_shading.?;
            continue;
        };
        const known = try painters.getOrPut(keep_allocator, painter_entity.mID);
        if (!known.found_existing) {
            const painter_surface = painter_entity.GetComponent(SurfaceComponent).?;
            const painter_texture = try painter_surface.mTexture.GetAsset(engine_context, Texture2D);
            known.value_ptr.* = @intCast(try shading_buff.AddSurface(keep_allocator, &painter_surface.mTexOptions, painter_texture, .unlit));
            shading_flag |= ShapeData.SeeThroughFlags(painter_surface.mTexOptions, painter_texture.GetAlpha(), false);
        }
        part.Shading = known.value_ptr.*;
    }

    //the border grows with the root, by its smaller axis, the way a quad's does
    var border_width: f32 = 0;
    var border_shading_handle = shading_handle;
    if (surface.mBorderWidth > 0) {
        const world_scale = if (root.GetComponent(EntityTransformComponent)) |transform| transform.GetWorldScale() else Vec3(f32){ .x = 1, .y = 1, .z = 1 };
        border_width = surface.mBorderWidth * @min(world_scale.x, world_scale.y) * if (canvas) |c| c.Scale else 1.0;
        var border_options: Texture2D.TexOptions = .default;
        border_options.mColor = surface.mBorderColor;
        border_shading_handle = try shading_buff.AddSurface(keep_allocator, &border_options, texture_asset, lighting);
        if (surface.mBorderColor.w < 1.0) shading_flag |= ShapeData.FLAG_TRANSPARENT;
    }

    const axes = ShapeAxes(box.Center, box.Rotation);
    try buffers.AddShape(keep_allocator, .{
        .AxisX = axes[0],
        .AxisY = axes[1],
        .AxisZ = axes[2],
        .Size = box.HalfExtents.ToArray(),
        .Params = SDFProgram.MergeParams(compiled.Range),
        .Type = .Merge,
        .MaskIndex = mask,
        .SurfaceIndex = undefined,
        .Flags = shading_flag,
    }, .{
        .ShadingHandle = @intCast(shading_handle),
        .BorderShadingHandle = @intCast(border_shading_handle),
        .BorderWidth = border_width,
    });
}

/// A see-through area with its edges marked: a collider while colliders are shown, a camera's view, a stealth guard's
/// sight. Its place and shape only; how it looks is an AreaLook. In its pass's units (canvas units in the overlay)
pub const Area = struct {
    Center: Vec3(f32),
    Rotation: Quat(f32) = .{ .w = 1, .x = 0, .y = 0, .z = 0 },
    Shape: AreaShape,
};

/// The shapes an area can be, each a solid the marcher tests directly (ShapeType.IsSolid)
pub const AreaShape = union(enum) {
    /// half width, height and depth
    Box: Vec3(f32),
    /// radius
    Sphere: f32,
    /// a box whose two faces along z are different sizes, a camera's view from near to far: each face's half width
    /// and height, and half the depth between them
    TaperedBox: struct { Front: Vec2(f32), Back: Vec2(f32), HalfDepth: f32 },
};

/// How an area looks: a see-through fill, and a band along its edges (round a sphere's outline) EdgePixels wide on
/// screen at the display's scale, however near or far each part of it is
pub const AreaLook = struct {
    Fill: Vec4(f32),
    Edge: Vec4(f32),
    EdgePixels: f32 = 2.0,
};

/// The area visualizer every collider is drawn as while the editor shows colliders (Renderer.mShowColliders): one
/// following its collider, green. Never put on the entity, so nothing is saved, shown in the inspector or found by a
/// query, and a collider made while colliders are shown is drawn straight away
pub const COLLIDER_STAND_IN = AreaVisComponent{
    .mSource = .Collider,
    .mFillColor = .{ .x = 0.2, .y = 1.0, .z = 0.4, .w = 0.15 },
    .mEdgeColor = .{ .x = 0.2, .y = 1.0, .z = 0.4, .w = 0.9 },
};

/// The area visualizer every camera of the project is drawn as while the editor shows camera views
/// (Renderer.mShowCameraViews): one following its view, blue, its fill fainter than a collider's since an editor camera
/// is often inside it. Never put on the entity, the same as COLLIDER_STAND_IN
pub const CAMERA_STAND_IN = AreaVisComponent{
    .mSource = .CameraView,
    .mFillColor = .{ .x = 0.3, .y = 0.6, .z = 1.0, .w = 0.06 },
    .mEdgeColor = .{ .x = 0.3, .y = 0.6, .z = 1.0, .w = 0.9 },
};

/// One look's shadings and band width, added once for every area of it a render draws
pub const AreaShadings = struct {
    Fill: u32,
    Edge: u32,
    /// pixels, at the display's scale (ShapeSurface.BorderWidth)
    EdgeWidth: f32,
};

/// Adds `look`'s fill and edge shadings, plain white tinted by each color, with its band at `display_scale` (the OS
/// display scale, CameraView.DisplayScale)
pub fn AddAreaShadings(engine_context: *EngineContext, shading_buff: *ShadingBuffers, look: AreaLook, display_scale: f32) !AreaShadings {
    var plain = SurfaceComponent{};
    plain.mTexture.mManager = &engine_context.mAssetManager;
    const texture_asset = try plain.mTexture.GetAsset(engine_context, Texture2D);
    var fill: Texture2D.TexOptions = .default;
    fill.mColor = look.Fill;
    var edge: Texture2D.TexOptions = .default;
    edge.mColor = look.Edge;
    return .{
        .Fill = @intCast(try shading_buff.AddSurface(engine_context.Keep(), &fill, texture_asset, .unlit)),
        .Edge = @intCast(try shading_buff.AddSurface(engine_context.Keep(), &edge, texture_asset, .unlit)),
        .EdgeWidth = look.EdgePixels * display_scale,
    };
}

/// Draws an area (AreaShapeData) painted with `shadings`
pub fn DrawArea(buffers: *RenderBuffers, keep_allocator: std.mem.Allocator, area: Area, shadings: AreaShadings) !void {
    try buffers.AddShape(keep_allocator, AreaShapeData(area), .{
        .ShadingHandle = shadings.Fill,
        .BorderShadingHandle = shadings.Edge,
        .BorderWidth = shadings.EdgeWidth,
    });
}

/// An area as the shape the marcher draws: see-through, never cut by a mask and never picked. Its SurfaceIndex is
/// AddShape's to fill in
pub fn AreaShapeData(area: Area) ShapeData {
    var size: Vec3(f32) = undefined;
    var params = [4]f32{ 0, 0, 0, 0 };
    const shape_type: ShapeType = switch (area.Shape) {
        .Box => |half| blk: {
            size = half;
            break :blk .Box;
        },
        .Sphere => |radius| blk: {
            size = .{ .x = radius, .y = radius, .z = radius };
            break :blk .Sphere;
        },
        .TaperedBox => |tapered| blk: {
            size = .{ .x = @max(tapered.Front.x, tapered.Back.x), .y = @max(tapered.Front.y, tapered.Back.y), .z = tapered.HalfDepth };
            params = .{ tapered.Front.x, tapered.Front.y, tapered.Back.x, tapered.Back.y };
            break :blk .TaperedBox;
        },
    };
    const axes = ShapeAxes(area.Center, area.Rotation);
    return .{
        .AxisX = axes[0],
        .AxisY = axes[1],
        .AxisZ = axes[2],
        .Size = size.ToArray(),
        .Params = params,
        .Type = shape_type,
        .MaskIndex = SDFProgram.NO_MASK,
        .SurfaceIndex = undefined,
        .Flags = ShapeData.FLAG_TRANSPARENT,
    };
}

/// A collider as the solid physics tests: its box (with the corners sharp, the way picking and raycasts test it) or its
/// sphere. Never cut by a mask, the same as raycasts against colliders, and never picked, since picking tests the
/// entities' visuals
pub fn ColliderArea(transform_component: *const EntityTransformComponent, collider: *const ColliderComponent, canvas: ?CanvasTransform) Area {
    return switch (collider.mShape) {
        .Box => blk: {
            const box = ShapeGeometry.ColliderBox(transform_component, collider, canvas);
            break :blk .{ .Center = box.Center, .Rotation = box.Rotation, .Shape = .{ .Box = box.HalfExtents } };
        },
        .Sphere => blk: {
            const sphere = ShapeGeometry.ColliderSphere(transform_component, collider, canvas);
            break :blk .{ .Center = sphere.Center, .Shape = .{ .Sphere = sphere.Radius } };
        },
    };
}

/// What an area visualizer can follow on its entity (AreaVisComponent.mSource), each null when the entity has none
pub const AreaSources = struct {
    Collider: ?*const ColliderComponent = null,
    Viewpoint: ?*const ViewpointComponent = null,
    /// the game's screen shape, width over height (ScreenFit.Aspect): how wide a camera's view is for its height
    ScreenAspect: f32 = 1,
};

/// An area visualizer's area (AreaVisComponent): its own shape, placed, turned and grown by the entity's transform the
/// way a collider is, or what it follows of `sources`. Null when it follows something the entity doesn't have
pub fn VisArea(transform_component: *const EntityTransformComponent, vis: *const AreaVisComponent, sources: AreaSources, canvas: ?CanvasTransform) ?Area {
    var area = switch (vis.mSource) {
        .Collider => return ColliderArea(transform_component, sources.Collider orelse return null, canvas),
        .CameraView => CameraViewArea(transform_component, sources.Viewpoint orelse return null, sources.ScreenAspect) orelse return null,
        .Own => OwnArea(transform_component, vis),
    };
    if (canvas) |c| {
        area.Center = c.ToWorldPoint(area.Center);
        area.Rotation = c.ToWorldRotation(area.Rotation);
        area.Shape = switch (area.Shape) {
            .Box => |half| .{ .Box = half.MulScalar(c.Scale) },
            .Sphere => |radius| .{ .Sphere = radius * c.Scale },
            .TaperedBox => |tapered| .{ .TaperedBox = .{ .Front = tapered.Front.MulScalar(c.Scale), .Back = tapered.Back.MulScalar(c.Scale), .HalfDepth = tapered.HalfDepth * c.Scale } },
        };
    }
    return area;
}

/// An area visualizer's own shape, placed, turned and grown by the entity's transform: each axis for a box, the largest
/// for a sphere (which can only grow evenly, the same as a sphere collider), across for a tapered box's faces and along
/// z for its depth
fn OwnArea(transform_component: *const EntityTransformComponent, vis: *const AreaVisComponent) Area {
    const grow = transform_component.GetWorldScale();
    return .{
        .Center = transform_component.GetWorldPosition(),
        .Rotation = transform_component.GetWorldRotation(),
        .Shape = switch (vis.mShape) {
            .Box => .{ .Box = vis.mBoxSize.MulVec(grow).MulScalar(0.5) },
            .Sphere => .{ .Sphere = vis.mRadius * @max(grow.x, @max(grow.y, grow.z)) },
            .TaperedBox => .{ .TaperedBox = .{
                .Front = .{ .x = vis.mFrontSize.x * grow.x * 0.5, .y = vis.mFrontSize.y * grow.y * 0.5 },
                .Back = .{ .x = vis.mBackSize.x * grow.x * 0.5, .y = vis.mBackSize.y * grow.y * 0.5 },
                .HalfDepth = vis.mDepth * grow.z * 0.5,
            } },
        },
    };
}

/// What a camera sees, from its near distance to its far one along its -z: a tapered box, the near face at the front.
/// As tall as its FOV and as wide as the game's screen shape (`screen_aspect`, ScreenFit.Aspect) makes that, not as wide
/// as whatever it is drawn into right now. Placed and turned by its transform, never grown by its scale, the same as
/// the camera's own rays. Null when it sees nothing (far not past near)
pub fn CameraViewArea(transform_component: *const EntityTransformComponent, viewpoint: *const ViewpointComponent, screen_aspect: f32) ?Area {
    const near = @max(viewpoint.mPerspectiveNear, 0);
    const far = viewpoint.mPerspectiveFar;
    if (far <= near) return null;
    const tan_half = @tan(viewpoint.mPerspectiveFOVRad * 0.5);
    const rotation = transform_component.GetWorldRotation();
    const middle = Vec3(f32){ .x = 0, .y = 0, .z = -(near + far) * 0.5 };
    return .{
        .Center = transform_component.GetWorldPosition().AddVec(middle.QuatRotate(rotation)),
        .Rotation = rotation,
        .Shape = .{ .TaperedBox = .{
            .Front = .{ .x = near * tan_half * screen_aspect, .y = near * tan_half },
            .Back = .{ .x = far * tan_half * screen_aspect, .y = far * tan_half },
            .HalfDepth = (far - near) * 0.5,
        } },
    };
}

/// An area visualizer's look (AreaVisComponent), for AddAreaShadings
pub fn VisLook(vis: *const AreaVisComponent) AreaLook {
    return .{ .Fill = vis.mFillColor, .Edge = vis.mEdgeColor, .EdgePixels = vis.mEdgePixels };
}

/// A plain white surface's shading, for a merge's parts that nothing paints
fn PlainShading(engine_context: *EngineContext, shading_buff: *ShadingBuffers, plain: *SurfaceComponent) !usize {
    const texture_asset = try plain.mTexture.GetAsset(engine_context, Texture2D);
    return shading_buff.AddSurface(engine_context.Keep(), &plain.mTexOptions, texture_asset, .unlit);
}

pub fn DrawText(
    self: *Renderer2D,
    buffers: *RenderBuffers, //the pass it is drawn in
    engine_context: *EngineContext,
    transform_component: *const EntityTransformComponent,
    text_component: *const TextComponent,
    surface: *const SurfaceComponent, //what it is painted with
    canvas: ?CanvasTransform, //set for overlay scenes, whose transforms are in canvas units, and drawn in the overlay pass
    mask: u32, //the mask it is cut by, into `masks`, SDFProgram.NO_MASK for none
    masks: *const ShapeGeometry.ViewMasks,
    shading_buff: *ShadingBuffers,
) !void {
    const zone = Tracy.ZoneInit("Renderer2D::DrawText", @src());
    defer zone.Deinit();

    const fill = try TextFill.Of(engine_context, text_component, surface, shading_buff);
    //laid out in the text's own space, the same as picking measures it, then stretched by its scale on each axis
    const params = ShapeGeometry.GetTextParams(transform_component, text_component);
    var layout = TextLayout.Iterator(TextAsset).Init(text_component.mText.items, fill.Font, params.FontSize, params.WrapWidth);
    while (layout.Next()) |glyph| try self.DrawGlyph(buffers, engine_context, transform_component, params, glyph, fill, canvas, mask, masks, shading_buff);
}

/// What every letter of one text is painted with: its fill's shading (the text's color and texture), whether that is
/// see-through, and the font whose atlas its letters are cut from
pub const TextFill = struct {
    Shading: u32,
    Flags: u32,
    Font: *TextAsset,

    /// Adds the text's fill shading
    pub fn Of(engine_context: *EngineContext, text_component: *const TextComponent, surface: *const SurfaceComponent, shading_buff: *ShadingBuffers) !TextFill {
        const font = try text_component.mTextAssetHandle.GetAsset(engine_context, TextAsset);
        const texture_asset = try surface.mTexture.GetAsset(engine_context, Texture2D);
        const lighting = SurfaceLighting.Of(surface);
        const shading = try shading_buff.AddSurface(engine_context.Keep(), &surface.mTexOptions, texture_asset, lighting);
        return .{
            .Shading = @intCast(shading),
            .Flags = ShapeData.LitFlag(lighting) | ShapeData.SeeThroughFlags(surface.mTexOptions, texture_asset.GetAlpha(), false),
            .Font = font,
        };
    }
};

/// Draws one laid out letter of a text (TextLayout.GlyphPlacement), painted with its text's fill. Nothing is drawn for a
/// letter its mask cuts off altogether
pub fn DrawGlyph(
    self: *Renderer2D,
    buffers: *RenderBuffers, //the pass it is drawn in
    engine_context: *EngineContext,
    transform_component: *const EntityTransformComponent,
    params: ShapeGeometry.TextParams,
    glyph: TextLayout.GlyphPlacement,
    fill: TextFill,
    canvas: ?CanvasTransform, //set for overlay scenes, whose transforms are in canvas units, and drawn in the overlay pass
    mask: u32, //the mask it is cut by, into `masks`, SDFProgram.NO_MASK for none
    masks: *const ShapeGeometry.ViewMasks,
    shading_buff: *ShadingBuffers,
) !void {
    _ = self;
    //placed once here rather than for every pixel and step on the GPU
    const glyph_box = ShapeGeometry.GlyphBox(transform_component, params, glyph, canvas);
    //a letter cut off altogether isn't sent
    if (masks.CutsOff(mask, glyph_box)) return;

    //where the letter is in the font atlas, shared with every other glyph of the same letter this render
    const atlas_asset = &fill.Font.mAtlas;
    const atlas_shading_handle = try shading_buff.GlyphSurface(
        engine_context.Keep(),
        .{ .AtlasTexture = @intCast(atlas_asset.GetTextureHandle()), .Glyph = glyph.AtlasIndex },
        atlas_asset.GetWidth(),
        atlas_asset.GetHeight(),
        fill.Font,
    );

    const axes = ShapeAxes(glyph_box.Center, glyph_box.Rotation);
    try buffers.AddShape(engine_context.Keep(), .{
        .AxisX = axes[0],
        .AxisY = axes[1],
        .AxisZ = axes[2],
        .Size = glyph_box.HalfExtents.ToArray(),
        .Params = .{ 0, 0, 0, 0 },
        .Type = .Glyph,
        .MaskIndex = mask,
        .SurfaceIndex = undefined,
        .Flags = fill.Flags,
    }, .{
        .ShadingHandle = @intCast(fill.Shading),
        .BorderShadingHandle = @intCast(fill.Shading),
        .BorderWidth = 0,
        .AtlasHandle = @intCast(atlas_shading_handle),
    });
}
