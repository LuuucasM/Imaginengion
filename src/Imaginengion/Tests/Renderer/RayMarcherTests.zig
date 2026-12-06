//! The SDF ray marcher the compute shaders run, run on the CPU instead: plain arrays for its buffers and a stand in
//! for the texture array. Each test traces one ray the way SDFComputeGame's main does and checks the color it comes
//! out with, so what a pixel shows can be pinned down without a GPU. Run with `zig build test-engine`.
const std = @import("std");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;
const Ray = @import("../../Math/CameraRay.zig").Ray;
const SDFFunc = @import("../../Math/SDFFunctions.zig");
const TextureManager = @import("../../TextureManager/TextureManager.zig");
const AtlasHandle = @import("../../TextureManager/AtlasHandle.zig");

const Renderer2D = @import("../../Renderer/Renderer2D.zig");
const ShapeData = Renderer2D.ShapeData;
const ShapeSurface = Renderer2D.ShapeSurface;
const SDFProgram = @import("../../Renderer/SDFProgram.zig");
const MaskData = SDFProgram.MaskData;
const NO_MASK = SDFProgram.NO_MASK;
const Renderer = @import("../../Renderer/Renderer.zig");
const SurfShadingData = Renderer.SurfShadingData;
const Texture2D = @import("../../ECSComponents/Asset/Texture2D.zig");
const MedShadingData = Renderer.MedShadingData;
const SDFRayMarcher = @import("../../Renderer/SDFRayMarcher.zig");
const Over = SDFRayMarcher.Over;
const PassPlan = @import("../../Renderer/PassPlan.zig");
const BVH = @import("../../Core/BVH.zig");
const Aabb = @import("../../Math/Aabb.zig");

const eps: f32 = 0.0001;

const IDENTITY = Quat(f32){ .w = 1, .x = 0, .y = 0, .z = 0 };
//what a ray that hits nothing comes out as, SDFComputeGame's sky
const DEFAULT_COLOR = Vec4(f32){ .x = 0, .y = 0.28, .z = 0.39, .w = 1.0 };
const FAR: f32 = 100;

const RED = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 1 };
const GREEN = Vec4(f32){ .x = 0, .y = 1, .z = 0, .w = 1 };
const BLUE = Vec4(f32){ .x = 0, .y = 0, .z = 1, .w = 1 };
const WHITE = Vec4(f32){ .x = 1, .y = 1, .z = 1, .w = 1 };

//==================================the stand in texture array==================================

/// Texture atlas handles at the top left of a layer, so the layer alone says which stand in texture a sample is from
fn LayerHandle(layer: u32) u32 {
    return AtlasHandle.Make(layer, 0, 0, 0);
}

const TEX_SIZE: u32 = 64;
/// plain white: a quad's surface comes out as its shading color
const WHITE_HANDLE = LayerHandle(0);
/// a glyph atlas whose one letter covers the left half of its box, and leaves a gap on the right
const ATLAS_HANDLE = LayerHandle(1);
/// plain green: the fill a glyph's letter is painted with
const GREEN_HANDLE = LayerHandle(2);
/// a red sprite across a quad's u, in four strips: clear, faint (alpha 0.25), mostly solid (0.75) and solid, the way a
/// filtered sprite's edge fades in from its holes
const SPRITE_HANDLE = LayerHandle(3);
/// TEX_SIZE texels across u, white and black in turn from a white first, read bilinear the way the GPU's sampler does:
/// pixel art, to see a Pixel filter's reads land on whole texels
const CHECKER_HANDLE = LayerHandle(4);

/// What a bilinear read of CHECKER_HANDLE gives at atlas `u`: the two texels either side blended by how far between
/// their centers it is
fn CheckerRead(u: f32) @Vector(4, f32) {
    const start = TextureManager.GetTextureUV(CHECKER_HANDLE, .{ .x = 0, .y = 0 }, TEX_SIZE, TEX_SIZE).x;
    const end = TextureManager.GetTextureUV(CHECKER_HANDLE, .{ .x = 1, .y = 0 }, TEX_SIZE, TEX_SIZE).x;
    const t = (u - start) / (end - start) * @as(f32, TEX_SIZE) - 0.5;
    const texel = @floor(t);
    const f = t - texel;
    const first: f32 = if (@mod(texel, 2) == 0) 1 else 0;
    const value = first + (1 - 2 * first) * f;
    return .{ value, value, value, 1 };
}

const FakeTextures = struct {};
const TEXTURES = FakeTextures{};

/// What the shaders' imageSampleExplicitLod does: a color from the texture array at a UV and layer
fn FakeSample(_: *const FakeTextures, uv_layer: @Vector(3, f32), _: f32) @Vector(4, f32) {
    const layer: u32 = @intFromFloat(uv_layer[2]);
    if (layer == TextureManager.GetLayerIndex(ATLAS_HANDLE)) {
        //the letter's edge is half way across the glyph, where the atlas UV of glyph u = 0.5 is
        const edge = TextureManager.GetTextureUV(ATLAS_HANDLE, .{ .x = 0.5, .y = 0 }, TEX_SIZE, TEX_SIZE).x;
        return if (uv_layer[0] < edge) .{ 1, 1, 1, 1 } else .{ 0, 0, 0, 1 };
    }
    if (layer == TextureManager.GetLayerIndex(GREEN_HANDLE)) return GREEN.ToVector();
    if (layer == TextureManager.GetLayerIndex(CHECKER_HANDLE)) return CheckerRead(uv_layer[0]);
    if (layer == TextureManager.GetLayerIndex(SPRITE_HANDLE)) {
        const u = uv_layer[0];
        if (u < TextureManager.GetTextureUV(SPRITE_HANDLE, .{ .x = 0.25, .y = 0 }, TEX_SIZE, TEX_SIZE).x) return .{ 1, 0, 0, 0 };
        if (u < TextureManager.GetTextureUV(SPRITE_HANDLE, .{ .x = 0.5, .y = 0 }, TEX_SIZE, TEX_SIZE).x) return .{ 1, 0, 0, 0.25 };
        if (u < TextureManager.GetTextureUV(SPRITE_HANDLE, .{ .x = 0.75, .y = 0 }, TEX_SIZE, TEX_SIZE).x) return .{ 1, 0, 0, 0.75 };
        return RED.ToVector();
    }
    return WHITE.ToVector();
}

//==================================building a scene==================================

fn Shading(color: Vec4(f32), texture_handle: u32) SurfShadingData {
    return .{
        .Color = color.ToArray(),
        .TextureUV0 = .{ 0, 0 },
        .TextureUV1 = .{ 1, 1 },
        .TilingFactor = 1,
        .Texturehandle = texture_handle,
        .TextureWidth = TEX_SIZE,
        .TextureHeight = TEX_SIZE,
    };
}

/// A plain colored surface, on the white texture
fn ColorShading(color: Vec4(f32)) SurfShadingData {
    return Shading(color, WHITE_HANDLE);
}

/// A shape and its surface, which Trace puts in their two buffers the way Renderer2D does
const TestShape = struct {
    Shape: ShapeData,
    Surface: ShapeSurface,
    /// When it was drawn, which is its SurfaceIndex. Its place in the scene's list when null. Set it to have the shape
    /// buffer's order differ from the draw order, the way sorting the shapes for the BVH leaves them
    DrawOrder: ?u32 = null,
};

fn MakeQuad(center: Vec3(f32), rotation: Quat(f32), half: Vec2(f32), shading: u32, flags: u32, mask_index: u32) TestShape {
    return MakeRoundedQuad(center, rotation, half, 0, shading, flags, mask_index);
}

/// A quad with every corner rounded by `radius`. 0 is a square cornered one, which takes the plain box's fast path
fn MakeRoundedQuad(center: Vec3(f32), rotation: Quat(f32), half: Vec2(f32), radius: f32, shading: u32, flags: u32, mask_index: u32) TestShape {
    const axes = Renderer2D.ShapeAxes(center, rotation);
    return .{
        .Shape = .{
            .AxisX = axes[0],
            .AxisY = axes[1],
            .AxisZ = axes[2],
            .Size = .{ half.x, half.y, SDFFunc.THICKNESS_2D },
            .Params = .{ radius, radius, radius, radius },
            .Type = .Quad,
            .MaskIndex = mask_index,
            .SurfaceIndex = undefined,
            .Flags = flags,
        },
        .Surface = .{ .ShadingHandle = shading, .BorderShadingHandle = shading, .BorderWidth = 0 },
    };
}

/// A glyph whose letter is atlas entry `atlas_shading`, painted with `fill_shading`, the way DrawText makes one
fn MakeGlyph(center: Vec3(f32), half: Vec2(f32), atlas_shading: u32, fill_shading: u32, flags: u32) TestShape {
    const axes = Renderer2D.ShapeAxes(center, IDENTITY);
    return .{
        .Shape = .{
            .AxisX = axes[0],
            .AxisY = axes[1],
            .AxisZ = axes[2],
            .Size = .{ half.x, half.y, SDFFunc.THICKNESS_2D },
            .Params = .{ 0, 0, 0, 0 },
            .Type = .Glyph,
            .MaskIndex = NO_MASK,
            .SurfaceIndex = undefined,
            .Flags = flags,
        },
        .Surface = .{ .ShadingHandle = fill_shading, .BorderShadingHandle = fill_shading, .BorderWidth = 0, .AtlasHandle = atlas_shading },
    };
}

/// The programs (SDFProgram) a scene's masks and merges run, and its masks: each mask a quad facing the camera, its
/// program that one quad
const TestPrograms = struct {
    const MAX = 16;
    Masks: [MAX]MaskData = undefined,
    Instrs: [MAX]SDFProgram.Instr = undefined,
    Parts: [MAX]SDFProgram.Part = undefined,
    MaskCount: u32 = 0,
    InstrCount: u32 = 0,
    PartCount: u32 = 0,

    /// Adds a mask of a `half` sized quad at `center`, which does `op`, inside mask `parent`. Returns its index
    fn Add(self: *TestPrograms, center: Vec3(f32), half: Vec2(f32), op: SDFProgram.MaskOp, parent: u32) u32 {
        const first = self.InstrCount;
        self.Push(.{ .Code = .Shape, .Part = self.AddPart(center, half, 0, 0) });
        const ind = self.MaskCount;
        self.Masks[ind] = .{ .First = first, .Count = 1, .Op = op, .Parent = parent };
        self.MaskCount += 1;
        return ind;
    }

    /// Adds a part, a quad facing the camera, `half` sized at `center`, its corners rounded by `radius`, painted with the
    /// scene's shading `shading`
    fn AddPart(self: *TestPrograms, center: Vec3(f32), half: Vec2(f32), radius: f32, shading: u32) u32 {
        const ind = self.PartCount;
        const axes = Renderer2D.ShapeAxes(center, IDENTITY);
        self.Parts[ind] = .{ .AxisX = axes[0], .AxisY = axes[1], .AxisZ = axes[2], .Size = half.ToArray(), .Kind = .Quad, .Shading = shading, .Params = .{ radius, radius, radius, radius } };
        self.PartCount += 1;
        return ind;
    }

    fn Push(self: *TestPrograms, instr: SDFProgram.Instr) void {
        self.Instrs[self.InstrCount] = instr;
        self.InstrCount += 1;
    }

    /// The instructions pushed since `first`, as a program
    fn Since(self: *const TestPrograms, first: u32) SDFProgram.Range {
        return .{ .First = first, .Count = self.InstrCount - first };
    }
};

/// A merge facing the camera over the box `center` +- `half`, running `range` of the scene's programs. `shading` is its
/// border's, which is only seen within `border_width` of its outline
fn MakeMerge(center: Vec3(f32), half: Vec2(f32), range: SDFProgram.Range, shading: u32, border_width: f32, flags: u32, mask_index: u32) TestShape {
    const axes = Renderer2D.ShapeAxes(center, IDENTITY);
    return .{
        .Shape = .{
            .AxisX = axes[0],
            .AxisY = axes[1],
            .AxisZ = axes[2],
            .Size = .{ half.x, half.y, SDFFunc.THICKNESS_2D },
            .Params = SDFProgram.MergeParams(range),
            .Type = .Merge,
            .MaskIndex = mask_index,
            .SurfaceIndex = undefined,
            .Flags = flags,
        },
        .Surface = .{ .ShadingHandle = shading, .BorderShadingHandle = shading, .BorderWidth = border_width },
    };
}

/// A solid box, `half` its half extents
fn MakeBox(center: Vec3(f32), rotation: Quat(f32), half: Vec3(f32), shading: u32, flags: u32) TestShape {
    return MakeSolid(.Box, center, rotation, half, shading, flags);
}

/// A solid sphere, its radius in every component of its Size the way Renderer2D sends one
fn MakeSphere(center: Vec3(f32), radius: f32, shading: u32, flags: u32) TestShape {
    return MakeSolid(.Sphere, center, IDENTITY, .{ .x = radius, .y = radius, .z = radius }, shading, flags);
}

/// A solid tapered box: its face at +z `front` (half width and height), its face at -z `back`, `half_depth` either
/// side of its center
fn MakeTaperedBox(center: Vec3(f32), rotation: Quat(f32), front: Vec2(f32), back: Vec2(f32), half_depth: f32, shading: u32, flags: u32) TestShape {
    var tapered = MakeSolid(.TaperedBox, center, rotation, .{ .x = @max(front.x, back.x), .y = @max(front.y, back.y), .z = half_depth }, shading, flags);
    tapered.Shape.Params = .{ front.x, front.y, back.x, back.y };
    return tapered;
}

fn MakeSolid(shape_type: Renderer.ShapeType, center: Vec3(f32), rotation: Quat(f32), size: Vec3(f32), shading: u32, flags: u32) TestShape {
    const axes = Renderer2D.ShapeAxes(center, rotation);
    return .{
        .Shape = .{
            .AxisX = axes[0],
            .AxisY = axes[1],
            .AxisZ = axes[2],
            .Size = size.ToArray(),
            .Params = .{ 0, 0, 0, 0 },
            .Type = shape_type,
            .MaskIndex = NO_MASK,
            .SurfaceIndex = undefined,
            .Flags = flags,
        },
        .Surface = .{ .ShadingHandle = shading, .BorderShadingHandle = shading, .BorderWidth = 0 },
    };
}

/// `solid` with an edge band `width` wide, painted with `band_shading`
fn WithBand(solid: TestShape, band_shading: u32, width: f32) TestShape {
    var banded = solid;
    banded.Surface.BorderShadingHandle = band_shading;
    banded.Surface.BorderWidth = width;
    return banded;
}

const TRANSPARENT = ShapeData.FLAG_TRANSPARENT;
const CUTOUT = ShapeData.FLAG_CUTOUT;

//a medium that changes nothing a ray passes through
const CLEAR_MEDIUM = MedShadingData{ .Color = .{ 0, 0, 0, 0 }, .Absorption = .{ 0, 0, 0 }, .Scattering = .{ 0, 0, 0 } };

const TestScene = struct {
    Shapes: []const TestShape = &.{},
    Programs: TestPrograms = .{},
    Shadings: []const SurfShadingData,
    //the air every segment goes through is medium 0, the only one used so far
    Mediums: []const MedShadingData = &.{CLEAR_MEDIUM},
    //what a ray ends on behind everything: solid here, see-through for the overlay pass
    Background: Vec4(f32) = DEFAULT_COLOR,
    //the pass's lights, which light only shapes flagged lit
    Lights: []const Renderer.LightData = &.{},
    //the camera a solid's band (in pixels) is sized from: where it is, and how wide a pixel is a unit away. The
    //default sits where RayAt's rays start, 9 from the shapes around z = 1, with a pixel 1/9 wide a unit away: so
    //there a pixel is 1 unit, and a band reads as about that many units wide
    CameraPosition: Vec3(f32) = .{ .x = 0, .y = 0, .z = 10 },
    PixelSpread: f32 = 1.0 / 9.0,
};

fn TestMarcher(comptime search: SDFRayMarcher.DirectSearch, comptime features: SDFRayMarcher.Features) type {
    return SDFRayMarcher.RayMarcher(
        [*]const ShapeData,
        [*]const ShapeSurface,
        [*]const BVH.Node,
        [*]const MaskData,
        [*]const SDFProgram.Instr,
        [*]const SDFProgram.Part,
        [*]const SurfShadingData,
        [*]const MedShadingData,
        SDFRayMarcher.LightList,
        *const FakeTextures,
        search,
        features,
    );
}

const MAX_TEST_SHAPES = 32;

/// The color one ray comes out with, found every way a shape can be: with every shape direct (a ray test straight
/// against each, by walking the BVH and by testing them all) and with every shape marched. They all have to agree,
/// which keeps the march working while nothing the engine draws uses it yet. Solids are only ever direct, so a scene
/// with one isn't marched
fn Trace(scene: TestScene, ray: Ray) !Vec4(f32) {
    const direct = try TraceWith(scene, ray, scene.Shapes.len);
    for (scene.Shapes) |shape| {
        if (shape.Shape.Type.IsSolid()) return direct;
    }
    const marched = try TraceSearch(scene, ray, 0, .BVH, .full);
    ExpectColor(direct, marched) catch |err| {
        std.debug.print("all direct and all marched disagree: direct {any}, marched {any}\n", .{ direct, marched });
        return err;
    };
    return direct;
}

/// The color one ray comes out with when the first `direct_count` shapes are direct and the rest marched, found both
/// ways the direct shapes can be searched: walking their BVH, and testing every one. The two have to agree, and so does
/// the heatmap marcher, whose counting mustn't change what it draws. A scene the lean shader can draw, every shape
/// direct and none a merge, is traced by the lean marcher too, which has to agree as well
fn TraceWith(scene: TestScene, ray: Ray, direct_count: usize) !Vec4(f32) {
    const bvh = try TraceSearch(scene, ray, direct_count, .BVH, .full);
    const linear = try TraceSearch(scene, ray, direct_count, .Linear, .full);
    ExpectColor(bvh, linear) catch |err| {
        std.debug.print("the BVH walk and testing every shape disagree: bvh {any}, linear {any}\n", .{ bvh, linear });
        return err;
    };
    const counted = try TraceSearch(scene, ray, direct_count, .BVH, .heatmap);
    ExpectColor(bvh, counted) catch |err| {
        std.debug.print("the full and heatmap marchers disagree: full {any}, heatmap {any}\n", .{ bvh, counted });
        return err;
    };
    if (PassPlan.VariantFor(MergeCount(scene), scene.Shapes.len, direct_count, LitCount(scene)) == .Lean) {
        const lean = try TraceSearch(scene, ray, direct_count, .BVH, .lean);
        ExpectColor(bvh, lean) catch |err| {
            std.debug.print("the full and lean marchers disagree: full {any}, lean {any}\n", .{ bvh, lean });
            return err;
        };
    }
    return bvh;
}

/// How many of a scene's shapes are lit, which only the full marcher lights
fn LitCount(scene: TestScene) usize {
    var count: usize = 0;
    for (scene.Shapes) |shape| count += @intFromBool(shape.Shape.Flags & ShapeData.FLAG_LIT != 0);
    return count;
}

/// How many of a scene's shapes are merges, which only the full marcher draws
fn MergeCount(scene: TestScene) usize {
    var count: usize = 0;
    for (scene.Shapes) |shape| count += @intFromBool(shape.Shape.Type == .Merge);
    return count;
}

//// Builds the BVH over the direct shapes the way Renderer2D.BuildBVH does, each item's Id its shape's place, and puts
/// the shapes in the order the build left the items: each leaf's shapes one run of them
fn BuildForBVH(shapes: []ShapeData, nodes: *std.ArrayList(BVH.Node)) !void {
    var items: [MAX_TEST_SHAPES]BVH.Item = undefined;
    for (shapes, items[0..shapes.len], 0..) |shape, *item, i| {
        item.* = .{ .Id = @intCast(i), .Bounds = SDFFunc.aabbIMShape(shape), .Mask = BVH.Mask.RENDER };
    }
    try BVH.Build(std.testing.allocator, items[0..shapes.len], nodes);

    var built: [MAX_TEST_SHAPES]ShapeData = undefined;
    for (items[0..shapes.len], built[0..shapes.len]) |item, *shape| shape.* = shapes[item.Id];
    @memcpy(shapes, built[0..shapes.len]);
}

/// The color one ray comes out with when the first `direct_count` shapes are direct and the rest marched, the direct
/// ones found by `search`
fn TraceSearch(scene: TestScene, ray: Ray, direct_count: usize, comptime search: SDFRayMarcher.DirectSearch, comptime features: SDFRayMarcher.Features) !Vec4(f32) {
    return (try TraceCounted(scene, ray, direct_count, search, features)).Color;
}

/// A traced ray's color, and the work it took (counted by a marcher with Features.Heatmap, all 0 otherwise)
const Traced = struct {
    Color: Vec4(f32),
    Counters: SDFRayMarcher.Counters,
};

/// The work one ray takes with every shape direct, found by walking the BVH: what the shader heatmap colors by
fn CountWork(scene: TestScene, ray: Ray) !SDFRayMarcher.Counters {
    return (try TraceCounted(scene, ray, scene.Shapes.len, .BVH, .heatmap)).Counters;
}

/// TraceSearch, with the work counted. Set up the way Renderer2D and SDFComputeGame's main set up a pixel's ray: the
/// tree built over the direct shapes and them put in its order, then the first node and edge
fn TraceCounted(scene: TestScene, ray: Ray, direct_count: usize, comptime search: SDFRayMarcher.DirectSearch, comptime features: SDFRayMarcher.Features) !Traced {
    var built = BuiltScene{ .Scene = scene, .DirectCount = direct_count };
    try built.Build();
    defer built.Deinit();

    var marcher = built.Marcher(search, features);
    return .{ .Color = marcher.Trace(ray, FakeSample, &TEXTURES), .Counters = marcher.mCounters };
}

/// A scene's buffers as Renderer2D uploads them, for marchers to read: the shapes and their surfaces, and the tree over
/// the first DirectCount shapes. Kept in one place while marchers are made from it, since they point into it
const BuiltScene = struct {
    Scene: TestScene,
    DirectCount: usize,
    Shapes: [MAX_TEST_SHAPES]ShapeData = undefined,
    Surfaces: [MAX_TEST_SHAPES]ShapeSurface = undefined,
    Nodes: std.ArrayList(BVH.Node) = .empty,

    fn Build(self: *BuiltScene) !void {
        const scene = self.Scene;
        std.debug.assert(scene.Shadings.len > 0);
        std.debug.assert(scene.Shapes.len <= MAX_TEST_SHAPES and self.DirectCount <= scene.Shapes.len);

        //surfaces are in draw order, the shapes wherever the scene put them, the way Renderer2D uploads them once sorted
        for (scene.Shapes, 0..) |test_shape, i| {
            const draw_order: u32 = test_shape.DrawOrder orelse @intCast(i);
            self.Shapes[i] = test_shape.Shape;
            self.Shapes[i].SurfaceIndex = draw_order;
            self.Surfaces[draw_order] = test_shape.Surface;
        }
        try BuildForBVH(self.Shapes[0..self.DirectCount], &self.Nodes);
    }

    fn Deinit(self: *BuiltScene) void {
        self.Nodes.deinit(std.testing.allocator);
    }

    /// A marcher over the scene, set up the way SDFComputeGame's main sets one up for a pixel
    fn Marcher(self: *const BuiltScene, comptime search: SDFRayMarcher.DirectSearch, comptime features: SDFRayMarcher.Features) TestMarcher(search, features) {
        return .{
            .mDefaultColor = self.Scene.Background,
            .mShapes = &self.Shapes,
            .mShapeSurfaces = &self.Surfaces,
            .mShapesCount = self.Scene.Shapes.len,
            .mDirectCount = self.DirectCount,
            .mBVHNodes = self.Nodes.items.ptr,
            .mMasks = &self.Scene.Programs.Masks,
            .mInstrs = &self.Scene.Programs.Instrs,
            .mParts = &self.Scene.Programs.Parts,
            .mSurfShading = self.Scene.Shadings.ptr,
            .mMedShading = self.Scene.Mediums.ptr,
            .mLights = .{ .Items = self.Scene.Lights.ptr },
            .mLightCount = @intCast(self.Scene.Lights.len),
            .mPerspectiveFar = FAR,
            .mCameraPosition = self.Scene.CameraPosition,
            .mPixelSpread = self.Scene.PixelSpread,
        };
    }
};

const MAX_TEST_RAYS = 16;

/// The colors `rays` come out with when traced the way a pass split into kernels traces them (SDFKernels.zig), every
/// shape direct. A: each ray's first segment traced, the ray then done, or queued at the next place in the entries
/// while fewer than `capacity` are, its pixel put on the overflow list past that. Overflow: each listed pixel's ray
/// traced again from the start in one go. Then for as many rounds as the scene's see-through surfaces need (RayQueue.RoundsFor), B: every queued ray's next surface
/// found and kept with it as a StoredHit, all of them before any is colored, a ray that finds none done there. C: each
/// hit colored, the ray then done, or queued for the next round unless this is the last. Every kernel's every ray gets
/// a marcher of its own, so nothing crosses from one kernel to the next but the queue's entries and lists
fn TraceInKernels(scene: TestScene, rays: []const Ray, capacity: u32, colors: []Vec4(f32)) !void {
    std.debug.assert(rays.len <= MAX_TEST_RAYS and colors.len == rays.len);
    var built = BuiltScene{ .Scene = scene, .DirectCount = scene.Shapes.len };
    try built.Build();
    defer built.Deinit();

    const RayQueue = SDFRayMarcher.RayQueue;
    //what Renderer2D counts as the shapes are added
    var see_through: u32 = 0;
    for (built.Shapes[0..scene.Shapes.len]) |shape| {
        if (shape.Flags & ShapeData.FLAG_TRANSPARENT != 0) see_through += if (shape.Type.IsSolid()) 2 else 1;
    }
    const rounds = RayQueue.RoundsFor(see_through);

    var entries: [MAX_TEST_RAYS]RayQueue.Entry = undefined;
    var queued: [MAX_TEST_RAYS]u32 = undefined;
    var queued_count: usize = 0;
    var hits: [MAX_TEST_RAYS]u32 = undefined;
    var overflow: [MAX_TEST_RAYS]u32 = undefined;
    var overflow_count: usize = 0;

    //A, one segment each
    for (rays, 0..) |ray, pixel| {
        var marcher = built.Marcher(.BVH, .full);
        var state = SDFRayMarcher.RayState.Begin(ray);
        if (!marcher.Step(&state, FakeSample, &TEXTURES) or rounds == 0) {
            colors[pixel] = marcher.Finish(state);
        } else if (queued_count < capacity) {
            const place: u32 = @intCast(queued_count);
            entries[place].State = state;
            entries[place].Pixel = @intCast(pixel);
            queued[queued_count] = place;
            queued_count += 1;
        } else {
            overflow[overflow_count] = @intCast(pixel);
            overflow_count += 1;
        }
    }

    //Overflow
    for (overflow[0..overflow_count]) |pixel| {
        var marcher = built.Marcher(.BVH, .full);
        colors[pixel] = marcher.Trace(rays[pixel], FakeSample, &TEXTURES);
    }

    for (1..rounds + 1) |round| {
        //B
        var hit_count: usize = 0;
        for (queued[0..queued_count]) |place| {
            var marcher = built.Marcher(.BVH, .full);
            var state = entries[place].State;
            const surface = marcher.FindSurface(state, FakeSample, &TEXTURES);
            if (!surface.Found) {
                marcher.AddMiss(&state);
                colors[entries[place].Pixel] = marcher.Finish(state);
                continue;
            }
            entries[place].Hit = SDFRayMarcher.StoredHit.From(surface);
            hits[hit_count] = place;
            hit_count += 1;
        }

        //C, into the next round's list
        queued_count = 0;
        for (hits[0..hit_count]) |place| {
            var marcher = built.Marcher(.BVH, .full);
            var state = entries[place].State;
            if (marcher.ColorSurface(&state, entries[place].Hit.Hit(), FakeSample, &TEXTURES) and round != rounds) {
                entries[place].State = state;
                queued[queued_count] = place;
                queued_count += 1;
            } else {
                colors[entries[place].Pixel] = marcher.Finish(state);
            }
        }
    }
    //the last round's C queues nothing, so every ray is done
    try std.testing.expectEqual(@as(usize, 0), queued_count);
}

/// TraceInKernels has to give every ray the color Trace gives it, both with room in the queue for every ray and with
/// room for only one, so the rest go through the overflow kernel
fn ExpectKernelsMatchTrace(scene: TestScene, rays: []const Ray) !void {
    for ([_]u32{ MAX_TEST_RAYS, 1 }) |capacity| {
        var colors: [MAX_TEST_RAYS]Vec4(f32) = undefined;
        try TraceInKernels(scene, rays, capacity, colors[0..rays.len]);
        for (rays, colors[0..rays.len]) |ray, color| {
            ExpectColor(try Trace(scene, ray), color) catch |err| {
                std.debug.print("split into kernels (queue room {d}) and traced in one go disagree for the ray {any}\n", .{ capacity, ray });
                return err;
            };
        }
    }
}

/// Straight down -z from in front of everything, at (x, y)
fn RayAt(x: f32, y: f32) Ray {
    return .{ .Origin = .{ .x = x, .y = y, .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
}

fn ExpectColor(expected: Vec4(f32), actual: Vec4(f32)) !void {
    try std.testing.expectApproxEqAbs(expected.x, actual.x, eps);
    try std.testing.expectApproxEqAbs(expected.y, actual.y, eps);
    try std.testing.expectApproxEqAbs(expected.z, actual.z, eps);
    try std.testing.expectApproxEqAbs(expected.w, actual.w, eps);
}

//==================================hitting and missing==================================

test "a ray that hits nothing comes out as the default color" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 5, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    try ExpectColor(DEFAULT_COLOR, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a quad seen straight on is its color" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    try ExpectColor(RED, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0.5, -0.5)));
}

test "a turned quad is hit just inside its edges and missed just past them" {
    //turned about two axes, but still facing the camera enough that its front is what is seen
    const rotation = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.5).MulQuat(Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, 0.35));
    const center = Vec3(f32){ .x = 0.3, .y = -0.2, .z = 0 };
    const half = Vec2(f32){ .x = 1, .y = 0.5 };
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(center, rotation, half, 0, 0, NO_MASK)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };

    const camera = Vec3(f32){ .x = 0, .y = 0, .z = 10 };
    const inside = center.AddVec((Vec3(f32){ .x = 0.9 * half.x, .y = 0.9 * half.y, .z = 0 }).QuatRotate(rotation));
    const past_side = center.AddVec((Vec3(f32){ .x = 1.1 * half.x, .y = 0, .z = 0 }).QuatRotate(rotation));
    const past_top = center.AddVec((Vec3(f32){ .x = 0, .y = 1.1 * half.y, .z = 0 }).QuatRotate(rotation));

    try ExpectColor(RED, try Trace(scene, .{ .Origin = camera, .Dir = inside.SubVec(camera).Dir() }));
    try ExpectColor(DEFAULT_COLOR, try Trace(scene, .{ .Origin = camera, .Dir = past_side.SubVec(camera).Dir() }));
    try ExpectColor(DEFAULT_COLOR, try Trace(scene, .{ .Origin = camera, .Dir = past_top.SubVec(camera).Dir() }));
}

test "a quad is drawn from behind as well as from the front, but not on its thin side" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    const from_behind = Ray{ .Origin = .{ .x = 0, .y = 0, .z = -10 }, .Dir = .{ .x = 0, .y = 0, .z = 1 } };
    const onto_side = Ray{ .Origin = .{ .x = -10, .y = 0, .z = 0 }, .Dir = .{ .x = 1, .y = 0, .z = 0 } };
    try ExpectColor(RED, try Trace(scene, from_behind));
    try ExpectColor(DEFAULT_COLOR, try Trace(scene, onto_side));
}

test "a quad turned to face away is drawn, the way a panel is mirrored" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const facing_away = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi);
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, facing_away, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    try ExpectColor(RED, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0.5, -0.5)));
}

test "a quad past the far distance is not drawn" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = -2 * FAR }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    try ExpectColor(DEFAULT_COLOR, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a ray grazing just past a thin quad misses it" {
    //nearly along the quad's face, passing above it by a few times its thickness: the case that used to creep along
    //a step at a time
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const grazing = Ray{
        .Origin = .{ .x = -20, .y = 0, .z = 0.01 },
        .Dir = (Vec3(f32){ .x = 1, .y = 0, .z = -0.0001 }).Dir(),
    };
    try ExpectColor(DEFAULT_COLOR, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, grazing));
}

//==================================which shape is in front==================================

test "the nearer of two overlapping quads is drawn, whichever order they are in" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const near = MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    const far = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK);

    const near_first = [_]TestShape{ near, far };
    const far_first = [_]TestShape{ far, near };
    try ExpectColor(RED, try Trace(.{ .Shapes = &near_first, .Shadings = &shadings }, RayAt(0, 0)));
    try ExpectColor(RED, try Trace(.{ .Shapes = &far_first, .Shadings = &shadings }, RayAt(0, 0)));
}

//How exact ties come out today. Step 4 of the renderer plan picks a tie rule on purpose; if it changes these,
//change them with it rather than to make them pass
test "of two quads at the same depth, the one drawn first is drawn" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    try ExpectColor(RED, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a tie at the same depth goes by draw order, wherever sorting put the shapes in the buffer" {
    //the red quad was drawn first, but the BVH's sort put the blue one ahead of it in the shape buffer
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    var red = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    red.DrawOrder = 0;
    var blue = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK);
    blue.DrawOrder = 1;
    const shapes = [_]TestShape{ blue, red };
    try ExpectColor(RED, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a quad and a glyph at the same depth: the quad is drawn, whichever comes first in the buffer" {
    //the glyph's letter covers its left half, which is where the ray goes
    const shadings = [_]SurfShadingData{
        ColorShading(RED),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    const quad = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    const glyph = MakeGlyph(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, 0);

    const quad_first = [_]TestShape{ quad, glyph };
    const glyph_first = [_]TestShape{ glyph, quad };
    try ExpectColor(RED, try Trace(.{ .Shapes = &quad_first, .Shadings = &shadings }, RayAt(-0.25, 0)));
    try ExpectColor(RED, try Trace(.{ .Shapes = &glyph_first, .Shadings = &shadings }, RayAt(-0.25, 0)));
}

//==================================seeing through==================================

test "drawing a color over another" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const half_blue = Vec4(f32){ .x = 0, .y = 0, .z = 1, .w = 0.5 };
    const nothing = Vec4(f32){ .x = 0, .y = 0, .z = 0, .w = 0 };
    //over something solid: half of each, and solid
    try ExpectColor(.{ .x = 0.5, .y = 0, .z = 0.5, .w = 1 }, Over(half_red, BLUE));
    //over nothing: itself, not darkened or thinned
    try ExpectColor(half_red, Over(half_red, nothing));
    //over something see-through: it counts for more than what is under it, and lets less through than either
    try ExpectColor(.{ .x = 2.0 / 3.0, .y = 0, .z = 1.0 / 3.0, .w = 0.75 }, Over(half_red, half_blue));
    //all the way see-through: only what is under it, whatever its color
    try ExpectColor(half_blue, Over(.{ .x = 1, .y = 0, .z = 0, .w = 0 }, half_blue));
    try ExpectColor(RED, Over(RED, BLUE));
    try ExpectColor(nothing, Over(nothing, nothing));
}

test "a see-through quad blends with the quad behind it" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    //half of each, and as solid as the quad behind
    try ExpectColor(.{ .x = 0.5, .y = 0, .z = 0.5, .w = 1 }, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a see-through quad with nothing behind it blends with the default color" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ColorShading(half_red)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, TRANSPARENT, NO_MASK)};
    try ExpectColor(Over(half_red, DEFAULT_COLOR), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a stack of see-through quads blends every layer, back to front" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const half_green = Vec4(f32){ .x = 0, .y = 1, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(half_green), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 2, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 2 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, TRANSPARENT, NO_MASK),
    };
    const middle = Over(half_green, BLUE);
    try ExpectColor(Over(half_red, middle), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "the ray past a see-through quad goes through the edge's own medium, not one picked by the quad's shading" {
    //the see-through quad is shading 1, and medium 1 is murky enough to swallow the blue behind it. The edge on
    //from the quad is still in air (medium 0), so the blend comes out the same as with only clear mediums
    const murky = MedShadingData{ .Color = .{ 0, 0, 0, 0 }, .Absorption = .{ 10, 10, 10 }, .Scattering = .{ 0, 0, 0 } };
    const mediums = [_]MedShadingData{ CLEAR_MEDIUM, murky };
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(BLUE), ColorShading(half_red) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
    };
    try ExpectColor(.{ .x = 0.5, .y = 0, .z = 0.5, .w = 1 }, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Mediums = &mediums }, RayAt(0, 0)));
}

test "a quad without the see-through flag hides what is behind it, even with a see-through color" {
    //its color still blends, but with the default color rather than the blue quad behind it
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    try ExpectColor(Over(half_red, DEFAULT_COLOR), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

//==================================solids==================================

test "a box is drawn on its sides as well as its front, unlike a plate's thin side" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 0, 0)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    const onto_side = Ray{ .Origin = .{ .x = -10, .y = 0, .z = 0 }, .Dir = .{ .x = 1, .y = 0, .z = 0 } };
    try ExpectColor(RED, try Trace(scene, RayAt(0.5, 0.5)));
    try ExpectColor(RED, try Trace(scene, onto_side));
}

test "a sphere is hit inside its radius and missed past it" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeSphere(.{ .x = 0, .y = 0, .z = 0 }, 1, 0, 0)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(0.9, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(0.6, 0.6)));
    try ExpectColor(DEFAULT_COLOR, try Trace(scene, RayAt(0.75, 0.75)));
}

test "a solid without the see-through flag hides what is behind it" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeBox(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 0, 0),
        MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    try ExpectColor(RED, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a see-through box is drawn where the ray goes in and again where it comes out, however it's turned" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    //the far side over the blue behind, then the near side over that: once each, the way out never hit again
    const expected = Over(half_red, Over(half_red, BLUE));
    const turned = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.5).MulQuat(Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, 0.35));
    for ([_]Quat(f32){ IDENTITY, turned }) |rotation| {
        const shapes = [_]TestShape{
            MakeBox(.{ .x = 0, .y = 0, .z = 0 }, rotation, .{ .x = 1, .y = 1, .z = 1 }, 0, TRANSPARENT),
            MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
        };
        try ExpectColor(expected, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0.2, -0.1)));
    }
}

test "a see-through sphere is drawn where the ray goes in and again where it comes out" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeSphere(.{ .x = 0, .y = 0, .z = 0 }, 1, 0, TRANSPARENT),
        MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    try ExpectColor(Over(half_red, Over(half_red, BLUE)), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0.3, 0.2)));
}

test "a see-through quad inside a see-through box is seen between the box's two sides" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const half_green = Vec4(f32){ .x = 0, .y = 1, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(half_green), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 0, TRANSPARENT),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 0.5, .y = 0.5 }, 1, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 2, 0, NO_MASK),
    };
    const far_side = Over(half_red, BLUE);
    try ExpectColor(Over(half_red, Over(half_green, far_side)), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "a ray starting inside a see-through solid sees its far side, and an opaque one's far side hides the rest" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE), ColorShading(RED) };
    const from_inside = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 0.5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };

    const see_through = [_]TestShape{
        MakeSphere(.{ .x = 0, .y = 0, .z = 0 }, 1, 0, TRANSPARENT),
        MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    try ExpectColor(Over(half_red, BLUE), try Trace(.{ .Shapes = &see_through, .Shadings = &shadings }, from_inside));

    const opaque_box = [_]TestShape{
        MakeBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 2, 0),
        MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    try ExpectColor(RED, try Trace(.{ .Shapes = &opaque_box, .Shadings = &shadings }, from_inside));
}

test "a box's band is along its edges, on its front and its sides, and the rest is its fill" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{WithBand(MakeBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 0, 0), 1, 0.1)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(0.85, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.95, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(-0.3, -0.95)));
    //onto its side: near the edge it shares with the front, and away from every edge
    const onto_side = Ray{ .Origin = .{ .x = 10, .y = 0, .z = 0.95 }, .Dir = .{ .x = -1, .y = 0, .z = 0 } };
    const side_middle = Ray{ .Origin = .{ .x = 10, .y = 0, .z = 0 }, .Dir = .{ .x = -1, .y = 0, .z = 0 } };
    try ExpectColor(BLUE, try Trace(scene, onto_side));
    try ExpectColor(RED, try Trace(scene, side_middle));
}

test "a see-through box's far edges show through its fill" {
    //aimed so it goes in through the front face away from its edges, and comes out the back one at its edge
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    const shapes = [_]TestShape{WithBand(MakeBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 0, TRANSPARENT), 1, 0.1)};
    const ray = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 10 }, .Dir = (Vec3(f32){ .x = 0.95, .y = 0, .z = -11 }).Dir() };
    try ExpectColor(Over(half_red, BLUE), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, ray));
}

test "a sphere's band is round its outline, as the ray sees it" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{WithBand(MakeSphere(.{ .x = 0, .y = 0, .z = 0 }, 1, 0, 0), 1, 0.1)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(0.6, 0.6)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.95, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(-0.66, -0.66)));
}

test "a solid with no band is its fill right up to its edges" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        WithBand(MakeBox(.{ .x = -2, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1, .z = 1 }, 0, 0), 1, 0),
        WithBand(MakeSphere(.{ .x = 2, .y = 0, .z = 0 }, 1, 0, 0), 1, 0),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(-1.01, 0.99)));
    try ExpectColor(RED, try Trace(scene, RayAt(2.99, 0)));
}

//a tapered box 0.5 across at +z and 1.5 across at -z, 1 either side of z = 0: looking down at it, its small face is in
//the middle and its four sides lean out around it, down to x = 1.5. On the +x side, x is 1 - 0.5z
const TAPER_SMALL = Vec2(f32){ .x = 0.5, .y = 0.5 };
const TAPER_BIG = Vec2(f32){ .x = 1.5, .y = 1.5 };

test "a tapered box is drawn on its small face and its leaning sides, and missed past its big face" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeTaperedBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, TAPER_SMALL, TAPER_BIG, 1, 0, 0)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(1.2, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(-1.4, 1.2)));
    try ExpectColor(DEFAULT_COLOR, try Trace(scene, RayAt(1.6, 0)));
}

test "a tapered box's band is along its edges, as wide measured up a leaning side as across a flat face" {
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{WithBand(MakeTaperedBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, TAPER_SMALL, TAPER_BIG, 1, 0, 0), 1, 0.1)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    //the small face: its middle, then 0.05 in from its x edge
    try ExpectColor(RED, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.45, 0)));
    //the +x side: halfway down it, then near its top and bottom edges, 0.045 up the slope from each
    try ExpectColor(RED, try Trace(scene, RayAt(1, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.52, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(1.48, 0)));
}

test "a solid's band is as many pixels wide far from the camera as near it, so wider in the world far away" {
    //a long box off to the side, from 2 to 20 ahead of a camera at the origin, seen along its -x face at x = 2. A
    //pixel is a hundredth of the distance across, so a band of 2 pixels is 0.07 wide 3.6 away and 0.36 18 away
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{WithBand(MakeBox(.{ .x = 3, .y = 0, .z = -11 }, IDENTITY, .{ .x = 1, .y = 1, .z = 9 }, 0, 0), 1, 2)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings, .CameraPosition = .{ .x = 0, .y = 0, .z = 0 }, .PixelSpread = 0.01 };
    const Toward = struct {
        fn Point(x: f32, y: f32, z: f32) Ray {
            return .{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = (Vec3(f32){ .x = x, .y = y, .z = z }).Dir() };
        }
    };
    //0.2 short of its top edge: fill near, band far
    try ExpectColor(RED, try Trace(scene, Toward.Point(2, 0.8, -3)));
    try ExpectColor(BLUE, try Trace(scene, Toward.Point(2, 0.8, -18)));
    //0.05 short of it: band at both
    try ExpectColor(BLUE, try Trace(scene, Toward.Point(2, 0.95, -3)));
    try ExpectColor(BLUE, try Trace(scene, Toward.Point(2, 0.95, -18)));
}

test "a see-through tapered box is drawn where the ray goes in and again where it comes out, however it's turned" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    const expected = Over(half_red, Over(half_red, BLUE));
    const turned = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.5).MulQuat(Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, 0.35));
    for ([_]Quat(f32){ IDENTITY, turned }) |rotation| {
        const shapes = [_]TestShape{
            MakeTaperedBox(.{ .x = 0, .y = 0, .z = 0 }, rotation, TAPER_SMALL, TAPER_BIG, 1, 0, TRANSPARENT),
            MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
        };
        try ExpectColor(expected, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0.2, -0.1)));
    }
}

//==================================cut off and gaps==================================

test "a masked quad is only drawn inside its mask, and the ray goes on past the rest" {
    //the red quad is cut to its left half, the blue one behind it isn't cut at all
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    var masks = TestPrograms{};
    const mask = masks.Add(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 1, .y = 2 }, .Intersect, NO_MASK);
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, mask),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Programs = masks, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(-0.5, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.5, 0)));
}

test "a subtract mask cuts a hole the ray goes through, and a mask inside it cuts too" {
    //a hole in the middle of the red quad, and the whole thing cut to above y = -0.5 by the mask around the hole
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    var masks = TestPrograms{};
    const outer = masks.Add(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 2, .y = 1.5 }, .Intersect, NO_MASK);
    const hole = masks.Add(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0.25, .y = 0.25 }, .Subtract, outer);
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, hole),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Programs = masks, .Shadings = &shadings };
    try ExpectColor(BLUE, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(0.5, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.5, -0.75)));
}

//==================================merges==================================

/// A quad 2 wide painted with shading `shading`, with a square hole half a unit wide cut in its middle, as a merge's
/// program in `programs`
fn HoledMerge(programs: *TestPrograms, z: f32, shading: u32) SDFProgram.Range {
    const first = programs.InstrCount;
    programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(.{ .x = 0, .y = 0, .z = z }, .{ .x = 1, .y = 1 }, 0, shading) });
    programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(.{ .x = 0, .y = 0, .z = z }, .{ .x = 0.25, .y = 0.25 }, 0, shading) });
    programs.Push(.{ .Code = .Subtract });
    return programs.Since(first);
}

test "a merge is drawn where its program says, in its parts' colors, and the ray goes on through its holes" {
    const shadings = [_]SurfShadingData{ ColorShading(GREEN), ColorShading(BLUE), ColorShading(RED) };
    var programs = TestPrograms{};
    const range = HoledMerge(&programs, 1, 2);
    const shapes = [_]TestShape{
        MakeMerge(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 1, .y = 1 }, range, 0, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Programs = programs, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(0.5, 0.5)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(1.5, 0)));
}

test "where two parts tie in a smooth union a merge is half each color, and its border goes round the whole outline" {
    const shadings = [_]SurfShadingData{ ColorShading(GREEN), ColorShading(RED), ColorShading(BLUE) };
    var programs = TestPrograms{};
    //a red square left of the middle, a blue one right of it, both 1.2 wide: the middle is 0.4 from each, filled in. The
    //blend reaches to where they are 4 times the smoothness apart, so each square's middle is all its own color
    const first = programs.InstrCount;
    programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 0.6, .y = 0.6 }, 0, 1) });
    programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(.{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0.6, .y = 0.6 }, 0, 2) });
    programs.Push(.{ .Code = .Union, .Smoothness = 0.5 });
    const shapes = [_]TestShape{MakeMerge(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 2.5, .y = 1.5 }, programs.Since(first), 0, 0.1, 0, NO_MASK)};
    const scene = TestScene{ .Shapes = &shapes, .Programs = programs, .Shadings = &shadings };
    try ExpectColor(.{ .x = 0.5, .y = 0, .z = 0.5, .w = 1 }, try Trace(scene, RayAt(0, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(-1, 0)));
    //just inside the left square's far edge: the border
    try ExpectColor(GREEN, try Trace(scene, RayAt(-1.55, 0)));
}

test "each part of a merge shows its own texture at its own place, and the fill past its edge takes the edge's" {
    //the left part shows the stand in atlas, white over its left half and black over its right, the right part the
    //green texture. Both 1.4 wide, 0.6 apart, joined smoothly enough to fill the gap but not to reach their middles
    const shadings = [_]SurfShadingData{
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    var programs = TestPrograms{};
    const first = programs.InstrCount;
    programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 0.7, .y = 0.7 }, 0, 0) });
    programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(.{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0.7, .y = 0.7 }, 0, 1) });
    programs.Push(.{ .Code = .Union, .Smoothness = 0.35 });
    const shapes = [_]TestShape{MakeMerge(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 2.5, .y = 1.5 }, programs.Since(first), 0, 0, 0, NO_MASK)};
    const scene = TestScene{ .Shapes = &shapes, .Programs = programs, .Shadings = &shadings };
    try ExpectColor(WHITE, try Trace(scene, RayAt(-1.3, 0)));
    try ExpectColor(.{ .x = 0, .y = 0, .z = 0, .w = 1 }, try Trace(scene, RayAt(-0.8, 0)));
    try ExpectColor(GREEN, try Trace(scene, RayAt(1, 0)));
    //the middle of the fill: half the left part's right edge (black), half the right part's left edge (green)
    try ExpectColor(.{ .x = 0, .y = 0.5, .z = 0, .w = 1 }, try Trace(scene, RayAt(0, 0)));
}

test "a masked merge is cut by its mask, and a see-through one shows what is behind it" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(GREEN), ColorShading(BLUE), ColorShading(RED), ColorShading(half_red) };
    var programs = TestPrograms{};
    const range = HoledMerge(&programs, 1, 2);
    const left_half = programs.Add(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 1, .y = 2 }, .Intersect, NO_MASK);
    const shapes = [_]TestShape{
        MakeMerge(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 1, .y = 1 }, range, 0, 0, 0, left_half),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Programs = programs, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(-0.5, 0.5)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.5, 0.5)));

    //the same merge painted half see-through red
    var see_through = TestPrograms{};
    const see_through_range = HoledMerge(&see_through, 1, 3);
    const see_through_shapes = [_]TestShape{
        MakeMerge(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 1, .y = 1 }, see_through_range, 0, 0, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    const see_through_scene = TestScene{ .Shapes = &see_through_shapes, .Programs = see_through, .Shadings = &shadings };
    try ExpectColor(Over(half_red, BLUE), try Trace(see_through_scene, RayAt(0.5, 0.5)));
}

test "a glyph is drawn where its letter covers it, and the ray goes through its gaps" {
    //the letter covers the glyph's left half and is filled green; a blue quad sits behind
    const shadings = [_]SurfShadingData{
        ColorShading(BLUE),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeGlyph(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, 0),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(GREEN, try Trace(scene, RayAt(-0.25, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.25, 0)));
}

test "a glyph seen from behind is its letter mirrored" {
    //the letter covers the glyph's left half. From behind, that half is on the viewer's right: the ray at x = -0.25
    //still meets the letter, and the one at x = 0.25 goes through the gap to the blue quad past it
    const shadings = [_]SurfShadingData{
        ColorShading(BLUE),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeGlyph(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, 0),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    const forward = Vec3(f32){ .x = 0, .y = 0, .z = 1 };
    try ExpectColor(GREEN, try Trace(scene, .{ .Origin = .{ .x = -0.25, .y = 0, .z = -10 }, .Dir = forward }));
    try ExpectColor(BLUE, try Trace(scene, .{ .Origin = .{ .x = 0.25, .y = 0, .z = -10 }, .Dir = forward }));
}

test "a glyph is tinted by its text's color" {
    //the text's fill is grey on a plain white texture, the way StyleSystem colors text. The atlas entry is always
    //white, and only says where the letter is
    const grey = Vec4(f32){ .x = 0.5, .y = 0.5, .z = 0.5, .w = 1 };
    const shadings = [_]SurfShadingData{
        Shading(WHITE, ATLAS_HANDLE),
        ColorShading(grey),
    };
    const shapes = [_]TestShape{MakeGlyph(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0.5, .y = 0.5 }, 0, 1, 0)};
    try ExpectColor(grey, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(-0.25, 0)));
}

test "glyphs of the same letter share one atlas entry, and each is painted with its own text's color" {
    //the same letter in a red text and a blue text: one atlas entry between them, the way ShadingBuffers.GlyphSurface
    //hands it out, and each glyph's own surface says which text it belongs to
    const shadings = [_]SurfShadingData{
        Shading(WHITE, ATLAS_HANDLE),
        ColorShading(RED),
        ColorShading(BLUE),
    };
    const shapes = [_]TestShape{
        MakeGlyph(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 0.5, .y = 0.5 }, 0, 1, 0),
        MakeGlyph(.{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0.5, .y = 0.5 }, 0, 2, 0),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    //the letter covers each glyph's left half
    try ExpectColor(RED, try Trace(scene, RayAt(-1.25, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.75, 0)));
    //and the gap on its right shows nothing
    try ExpectColor(DEFAULT_COLOR, try Trace(scene, RayAt(1.25, 0)));
}

test "see-through text blends with what is behind it" {
    //half see-through red text, flagged the way a color with alpha below 1 is (ShapeData.SeeThroughFlags), over a blue quad
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{
        ColorShading(BLUE),
        Shading(WHITE, ATLAS_HANDLE),
        ColorShading(half_red),
    };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeGlyph(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, TRANSPARENT),
    };
    try ExpectColor(.{ .x = 0.5, .y = 0, .z = 0.5, .w = 1 }, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(-0.25, 0)));
}

/// The SPRITE_HANDLE sprite on a quad flagged `flags` at z = 1, over a solid blue quad at z = 0. Rays at x -0.75, -0.25,
/// 0.25 and 0.75 land on its clear, faint, mostly solid and solid strips
fn SpriteScene(flags: u32, shapes: *[2]TestShape, shadings: *[2]SurfShadingData) TestScene {
    shadings.* = .{ ColorShading(BLUE), Shading(WHITE, SPRITE_HANDLE) };
    shapes.* = .{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, flags, NO_MASK),
    };
    return .{ .Shapes = shapes, .Shadings = shadings };
}

/// A quad 2 units across at z = 1 showing CHECKER_HANDLE, read with `filter`, under a camera where one of its texels
/// (2 / TEX_SIZE units) is 10 screen pixels wide
fn CheckerScene(filter: Texture2D.Filter, shapes: *[1]TestShape, shadings: *[1]SurfShadingData) TestScene {
    shadings.* = .{Shading(WHITE, CHECKER_HANDLE)};
    shadings[0].Filter = filter;
    shapes.* = .{MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const texel_width = 2.0 / @as(f32, TEX_SIZE);
    //the camera is 9 from the quad
    return .{ .Shapes = shapes, .Shadings = shadings, .PixelSpread = texel_width / 10.0 / 9.0 };
}

/// The ray through the spot `texels` in from the checker quad's first texel's center along u
fn CheckerRay(texels: f32) Ray {
    return RayAt((texels + 0.5) / @as(f32, TEX_SIZE) * 2.0 - 1.0, 0);
}

test "a Pixel filtered texture shows whole texels, blending only across the last pixel before a seam" {
    var shapes: [1]TestShape = undefined;
    var shadings: [1]SurfShadingData = undefined;
    const scene = CheckerScene(.Pixel, &shapes, &shadings);
    //0.3 of the way from white texel 10 to black texel 11 is 2 pixels short of the seam: still all white
    try ExpectColor(WHITE, try Trace(scene, CheckerRay(10.3)));
    try ExpectColor(.{ .x = 0, .y = 0, .z = 0, .w = 1 }, try Trace(scene, CheckerRay(10.7)));
    //on the seam itself, half of each
    try ExpectColor(.{ .x = 0.5, .y = 0.5, .z = 0.5, .w = 1 }, try Trace(scene, CheckerRay(10.5)));
}

test "a Smooth filtered texture blends texels by how far between them a read is" {
    var shapes: [1]TestShape = undefined;
    var shadings: [1]SurfShadingData = undefined;
    const scene = CheckerScene(.Smooth, &shapes, &shadings);
    try ExpectColor(.{ .x = 0.7, .y = 0.7, .z = 0.7, .w = 1 }, try Trace(scene, CheckerRay(10.3)));
}

test "a texture drawn so small its texels are under a pixel reads the same Pixel filtered as Smooth" {
    var shapes: [1]TestShape = undefined;
    var shadings: [1]SurfShadingData = undefined;
    var scene = CheckerScene(.Pixel, &shapes, &shadings);
    //a texel a fifth of a pixel
    scene.PixelSpread *= 50;
    try ExpectColor(.{ .x = 0.7, .y = 0.7, .z = 0.7, .w = 1 }, try Trace(scene, CheckerRay(10.3)));
}

test "a cutout quad is solid off its holes, and the ray goes through its holes and faint edge to what is behind" {
    var shapes: [2]TestShape = undefined;
    var shadings: [2]SurfShadingData = undefined;
    const scene = SpriteScene(CUTOUT, &shapes, &shadings);
    try ExpectColor(BLUE, try Trace(scene, RayAt(-0.75, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(-0.25, 0)));
    //past the halfway cut its filtered edge is solid, not blended with the background
    try ExpectColor(RED, try Trace(scene, RayAt(0.25, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(0.75, 0)));
}

test "a ray through a cutout's hole reaches what is behind in the same segment" {
    var shapes: [2]TestShape = undefined;
    var shadings: [2]SurfShadingData = undefined;
    const counted = try CountWork(SpriteScene(CUTOUT, &shapes, &shadings), RayAt(-0.75, 0));
    try std.testing.expectEqual(@as(u32, 1), counted.Segments);
    try std.testing.expectEqual(@as(u32, 2), counted.AcceptChecks);
}

test "a see-through cutout passes over only its clear pixels, and blends its faint ones" {
    var shapes: [2]TestShape = undefined;
    var shadings: [2]SurfShadingData = undefined;
    const scene = SpriteScene(CUTOUT | TRANSPARENT, &shapes, &shadings);
    try ExpectColor(BLUE, try Trace(scene, RayAt(-0.75, 0)));
    try ExpectColor(Over(.{ .x = 1, .y = 0, .z = 0, .w = 0.25 }, BLUE), try Trace(scene, RayAt(-0.25, 0)));
    try ExpectColor(Over(.{ .x = 1, .y = 0, .z = 0, .w = 0.75 }, BLUE), try Trace(scene, RayAt(0.25, 0)));
    try ExpectColor(RED, try Trace(scene, RayAt(0.75, 0)));
}

test "a cutout's border band is drawn over its holes" {
    var shapes: [2]TestShape = undefined;
    const shadings = [3]SurfShadingData{ ColorShading(BLUE), Shading(WHITE, SPRITE_HANDLE), ColorShading(GREEN) };
    var two: [2]SurfShadingData = undefined;
    var scene = SpriteScene(CUTOUT, &shapes, &two);
    shapes[1].Surface.BorderShadingHandle = 2;
    shapes[1].Surface.BorderWidth = 0.2;
    scene.Shadings = &shadings;
    //the left edge, on the sprite's clear strip
    try ExpectColor(GREEN, try Trace(scene, RayAt(-0.95, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(-0.6, 0)));
}

test "a ray through the gaps of several overlapping glyphs at the same depth reaches what is behind them" {
    //three glyph boxes on top of each other, the way neighbouring letters' boxes overlap. Every letter covers the left
    //half, so on the right the ray is turned down by each in turn before it gets to the blue quad behind
    const shadings = [_]SurfShadingData{
        ColorShading(BLUE),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    const glyph = MakeGlyph(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, 0);
    const shapes = [_]TestShape{
        glyph,
        glyph,
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        glyph,
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(GREEN, try Trace(scene, RayAt(-0.25, 0)));
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.25, 0)));
}

//==================================direct and marched together==================================

test "a marched quad in front of a direct quad is drawn" {
    //the blue quad is direct and the red one in front of it marched
    const shadings = [_]SurfShadingData{ ColorShading(BLUE), ColorShading(RED) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    try ExpectColor(RED, try TraceWith(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0), 1));
}

test "a direct quad in front hides a marched one behind it, which still shows past the direct one's edge" {
    //the small red quad is direct, the bigger blue one behind it marched
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 0.5, .y = 0.5 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try TraceWith(scene, RayAt(0, 0), 1));
    try ExpectColor(BLUE, try TraceWith(scene, RayAt(0.75, 0), 1));
}

test "a ray through the gaps of many glyphs at once still reaches what is behind them" {
    //a blue quad behind 30 glyph boxes the ray goes through the gaps of, nearly twice the 16 turn downs the direct
    //search used to give up after. Each glyph is passed over within the one search, so none of them costs it anything
    //more than its own check. Only direct: the march's own limit on what it can get past is its SkipList
    const shadings = [_]SurfShadingData{
        ColorShading(BLUE),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    var shapes: [31]TestShape = undefined;
    shapes[0] = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    for (shapes[1..]) |*shape| shape.* = MakeGlyph(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, 0);
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };

    //in the gaps, the quad behind
    try ExpectColor(BLUE, try TraceWith(scene, RayAt(0.25, 0), shapes.len));
    //on the letters, the nearest glyph
    try ExpectColor(GREEN, try TraceWith(scene, RayAt(-0.25, 0), shapes.len));
}

test "a quad's rounded corner is cut away: the ray goes past it there, and hits just inside the curve" {
    //every corner of the red quad is rounded by 0.5, so the top right one curves around (0.5, 0.5). A blue quad behind
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeRoundedQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0.5, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 2, .y = 2 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    //0.64 from the curve's center: in the cut away corner
    try ExpectColor(BLUE, try Trace(scene, RayAt(0.95, 0.95)));
    //0.42 from it: inside
    try ExpectColor(RED, try Trace(scene, RayAt(0.8, 0.8)));
    //well away from the corners, the flat part
    try ExpectColor(RED, try Trace(scene, RayAt(0.95, 0)));
}

//==================================the BVH walk against testing every shape==================================

test "walking the BVH finds the same color as testing every shape, on random scenes and rays" {
    //every kind of thing a search has to get right: quads turned or not, rounded or not, opaque and see-through,
    //masked or not, glyphs with gaps, and shapes at exactly the same depth so ties have to be settled. TraceWith
    //checks the BVH walk against testing every direct shape on each ray
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const half_blue = Vec4(f32){ .x = 0, .y = 0, .z = 1, .w = 0.5 };
    const shadings = [_]SurfShadingData{
        ColorShading(RED),
        ColorShading(GREEN),
        ColorShading(BLUE),
        ColorShading(half_red),
        ColorShading(half_blue),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    var masks = TestPrograms{};
    _ = masks.Add(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 1.5, .y = 3 }, .Intersect, NO_MASK);
    _ = masks.Add(.{ .x = 1, .y = 1, .z = 0 }, .{ .x = 2, .y = 1 }, .Intersect, NO_MASK);
    //a hole in the second one
    _ = masks.Add(.{ .x = 1.5, .y = 1, .z = 0 }, .{ .x = 0.5, .y = 0.5 }, .Subtract, 1);

    var prng = std.Random.DefaultPrng.init(0xB5B5);
    const random = prng.random();
    var hits: usize = 0;
    for (0..12) |_| {
        var shapes: [MAX_TEST_SHAPES]TestShape = undefined;
        const count = 8 + random.uintLessThan(usize, MAX_TEST_SHAPES - 8 + 1);
        for (shapes[0..count]) |*shape| {
            const half = Vec2(f32){ .x = 0.2 + random.float(f32) * 1.3, .y = 0.2 + random.float(f32) * 1.3 };
            //some on one of two shared planes facing the camera, so exact ties come up; the rest anywhere, tilted
            const on_plane = random.float(f32) < 0.4;
            const center = Vec3(f32){
                .x = random.float(f32) * 6 - 3,
                .y = random.float(f32) * 6 - 3,
                .z = if (on_plane) @floatFromInt(random.uintLessThan(u32, 2)) else random.float(f32) * 4 - 2,
            };
            if (random.float(f32) < 0.3) {
                shape.* = MakeGlyph(center, half, 5, 6, if (random.boolean()) TRANSPARENT else 0);
                continue;
            }
            const tilt_axis = (Vec3(f32){ .x = random.float(f32) - 0.5, .y = random.float(f32) - 0.5, .z = random.float(f32) - 0.5 }).Dir();
            const rotation = if (on_plane) IDENTITY else Quat(f32).FromAxisAngle(tilt_axis, random.float(f32) * 0.8);
            const radius = if (random.boolean()) 0 else random.float(f32) * @min(half.x, half.y);
            const shading = random.uintLessThan(u32, 5);
            const flags = if (shading >= 3) TRANSPARENT else 0;
            const mask_index = switch (random.uintLessThan(u32, 5)) {
                0 => @as(u32, 0),
                1 => 1,
                2 => 2,
                else => NO_MASK,
            };
            shape.* = MakeRoundedQuad(center, rotation, half, radius, shading, flags, mask_index);
        }
        //and a merge somewhere: two rounded parts joined smoothly, with a hole between them
        var programs = masks;
        const merge_center = Vec3(f32){ .x = random.float(f32) * 6 - 3, .y = random.float(f32) * 6 - 3, .z = @floatFromInt(random.uintLessThan(u32, 2)) };
        const first = programs.InstrCount;
        programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(merge_center.AddVec(.{ .x = -0.4, .y = 0, .z = 0 }), .{ .x = 0.3, .y = 0.3 }, 0.1, 0) });
        programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(merge_center.AddVec(.{ .x = 0.4, .y = 0, .z = 0 }), .{ .x = 0.3, .y = 0.3 }, 0.1, 5) });
        programs.Push(.{ .Code = .Union, .Smoothness = 0.2 });
        programs.Push(.{ .Code = .Shape, .Part = programs.AddPart(merge_center, .{ .x = 0.1, .y = 0.1 }, 0, 0) });
        programs.Push(.{ .Code = .Subtract });
        shapes[0] = MakeMerge(merge_center, .{ .x = 0.9, .y = 0.5 }, programs.Since(first), 1, 0.05, 0, if (random.boolean()) 0 else NO_MASK);
        const scene = TestScene{ .Shapes = shapes[0..count], .Programs = programs, .Shadings = &shadings };

        for (0..100) |_| {
            const origin = Vec3(f32){ .x = random.float(f32) * 8 - 4, .y = random.float(f32) * 8 - 4, .z = 10 };
            //half aimed near some shape's center, so most go through shapes, their overlaps, gaps and ties
            const aimed_at = SDFFunc.ShapeCenter(shapes[random.uintLessThan(usize, count)].Shape);
            const target = if (random.boolean())
                aimed_at.AddVec(.{ .x = random.float(f32) - 0.5, .y = random.float(f32) - 0.5, .z = 0 })
            else
                Vec3(f32){ .x = random.float(f32) * 8 - 4, .y = random.float(f32) * 8 - 4, .z = 0 };
            const ray = Ray{ .Origin = origin, .Dir = target.SubVec(origin).Dir() };
            const color = try TraceWith(scene, ray, count);
            if (!std.meta.eql(color, DEFAULT_COLOR)) hits += 1;
        }
    }
    //about half the 1200 rays land on something (631 with this seed), so the walk was really tested
    try std.testing.expect(hits > 500);
}

//==================================walking into a text's letters==================================

/// A text the way the renderer draws one from the world's tree (Renderer.FillLayer): a shape a ray never hits in the
/// world tree's leaf, its letters' shapes after every other, and its letter tree (BVH.BuildInOrder over their layout
/// boxes), each node placed where the text is, hung under that leaf (BVH.GraftTrees). Its letters are placed from their
/// layout boxes the way ShapeGeometry.GlyphBox places them: their centers off its left bound, stretched, turned and
/// moved, their sizes stretched
const TestText = struct {
    Position: Vec3(f32),
    Rotation: Quat(f32),
    Stretch: Vec2(f32),
    LeftBound: f32,
    /// each letter's box in the text's layout space (WorldBVH.LetterBounds), in reading order
    Letters: []const Aabb,
    /// where each new line starts
    LineStarts: []const u32,
    Flags: u32,

    fn LetterShape(self: TestText, layout: Aabb) ShapeData {
        const center = layout.Center();
        const local = Vec3(f32){ .x = (center.x - self.LeftBound) * self.Stretch.x, .y = center.y * self.Stretch.y, .z = 0 };
        const axes = Renderer2D.ShapeAxes(self.Position.AddVec(local.QuatRotate(self.Rotation)), self.Rotation);
        return .{
            .AxisX = axes[0],
            .AxisY = axes[1],
            .AxisZ = axes[2],
            .Size = .{ (layout.Max.x - layout.Min.x) * 0.5 * @abs(self.Stretch.x), (layout.Max.y - layout.Min.y) * 0.5 * @abs(self.Stretch.y), SDFFunc.THICKNESS_2D },
            .Params = .{ 0, 0, 0, 0 },
            .Type = .Glyph,
            .MaskIndex = NO_MASK,
            .SurfaceIndex = undefined,
            .Flags = self.Flags,
        };
    }
};

/// The shading slots TraceTexts paints with: quads with the first three, letters with the atlas and green fill
const TEXT_LETTER_SURFACE = ShapeSurface{ .ShadingHandle = 4, .BorderShadingHandle = 4, .BorderWidth = 0, .AtlasHandle = 3 };

/// The color one ray comes out with through `quads` and `texts`, laid out the way Renderer.FillLayer lays out a pass
/// from the world's tree, the direct shapes found by `search`
fn TraceTexts(quads: []const TestShape, texts: []const TestText, shadings: []const SurfShadingData, ray: Ray, comptime search: SDFRayMarcher.DirectSearch, comptime features: SDFRayMarcher.Features) !Vec4(f32) {
    const allocator = std.testing.allocator;
    var shapes: std.ArrayList(ShapeData) = .empty;
    defer shapes.deinit(allocator);
    var surfaces: std.ArrayList(ShapeSurface) = .empty;
    defer surfaces.deinit(allocator);
    var nodes: std.ArrayList(BVH.Node) = .empty;
    defer nodes.deinit(allocator);

    //the world tree over the quads and one item for each text, boxed around its letters
    var items: std.ArrayList(BVH.Item) = .empty;
    defer items.deinit(allocator);
    for (quads, 0..) |quad, i| try items.append(allocator, .{ .Id = @intCast(i), .Bounds = SDFFunc.aabbIMShape(quad.Shape), .Mask = BVH.Mask.RENDER });
    for (texts, 0..) |text, i| {
        var bounds = Aabb.empty;
        for (text.Letters) |letter| bounds = bounds.Union(SDFFunc.aabbIMShape(text.LetterShape(letter)));
        try items.append(allocator, .{ .Id = @intCast(quads.len + i), .Bounds = bounds, .Mask = BVH.Mask.RENDER });
    }
    var world_nodes: std.ArrayList(BVH.Node) = .empty;
    defer world_nodes.deinit(allocator);
    try BVH.Build(allocator, items.items, &world_nodes);
    for (items.items) |item| {
        if (item.Id < quads.len) {
            try shapes.append(allocator, quads[item.Id].Shape);
            try surfaces.append(allocator, quads[item.Id].Surface);
            continue;
        }
        //a text's own shape is never hit: its letters are drawn instead
        const zero = [4]f32{ 0, 0, 0, 0 };
        try shapes.append(allocator, .{ .AxisX = zero, .AxisY = zero, .AxisZ = zero, .Size = .{ 0, 0, 0 }, .Params = zero, .Type = .None, .MaskIndex = NO_MASK, .SurfaceIndex = undefined, .Flags = 0 });
        try surfaces.append(allocator, .{ .ShadingHandle = 0, .BorderShadingHandle = 0, .BorderWidth = 0 });
    }

    //then each text's letters, in the text's order, and its letter tree placed where it is, under the leaf that holds it
    var letter_trees = std.ArrayList([]BVH.Node).empty;
    defer {
        for (letter_trees.items) |tree| allocator.free(tree);
        letter_trees.deinit(allocator);
    }
    var grafts: std.ArrayList(BVH.Graft) = .empty;
    defer grafts.deinit(allocator);
    var letter_items: std.ArrayList(BVH.Item) = .empty;
    defer letter_items.deinit(allocator);
    for (texts, 0..) |text, text_ind| {
        const item_ind = for (items.items, 0..) |item, i| {
            if (item.Id == quads.len + text_ind) break i;
        } else unreachable;
        const leaf = for (world_nodes.items, 0..) |node, node_ind| {
            if (node.IsLeaf() and item_ind >= node.FirstItem() and item_ind < node.FirstItem() + node.ItemCount()) break node_ind;
        } else unreachable;
        letter_items.clearRetainingCapacity();
        for (text.Letters, 0..) |letter, i| try letter_items.append(allocator, .{ .Id = @intCast(i), .Bounds = letter, .Mask = BVH.Mask.RENDER });
        var letter_tree: std.ArrayList(BVH.Node) = .empty;
        try BVH.BuildInOrder(allocator, letter_items.items, text.LineStarts, &letter_tree);
        const placed = try letter_tree.toOwnedSlice(allocator);
        try letter_trees.append(allocator, placed);
        for (placed) |*node| node.SetBounds(SDFFunc.aabbIMShape(text.LetterShape(node.Bounds())));
        try grafts.append(allocator, .{ .Leaf = @intCast(leaf), .Nodes = placed, .FirstItem = @intCast(shapes.items.len) });
        for (text.Letters) |letter| {
            try shapes.append(allocator, text.LetterShape(letter));
            try surfaces.append(allocator, TEXT_LETTER_SURFACE);
        }
    }
    std.sort.block(BVH.Graft, grafts.items, {}, struct {
        fn Before(_: void, a: BVH.Graft, b: BVH.Graft) bool {
            return a.Leaf < b.Leaf;
        }
    }.Before);
    try BVH.GraftTrees(allocator, allocator, world_nodes.items, grafts.items, &nodes);
    //draw order is buffer order
    for (shapes.items, 0..) |*shape, i| shape.SurfaceIndex = @intCast(i);

    const no_programs = TestPrograms{};
    const Marcher = TestMarcher(search, features);
    var marcher = Marcher{
        .mDefaultColor = DEFAULT_COLOR,
        .mShapes = shapes.items.ptr,
        .mShapeSurfaces = surfaces.items.ptr,
        .mShapesCount = shapes.items.len,
        .mDirectCount = shapes.items.len,
        .mBVHNodes = nodes.items.ptr,
        .mMasks = &no_programs.Masks,
        .mInstrs = &no_programs.Instrs,
        .mParts = &no_programs.Parts,
        .mSurfShading = shadings.ptr,
        .mMedShading = &[_]MedShadingData{CLEAR_MEDIUM},
        .mPerspectiveFar = FAR,
    };
    return marcher.Trace(ray, FakeSample, &TEXTURES);
}

test "walking texts' letter trees hung under the world tree finds the same color as testing every letter, however the texts are turned and stretched" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{
        ColorShading(RED),
        ColorShading(BLUE),
        ColorShading(half_red),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    var prng = std.Random.DefaultPrng.init(0x7E77);
    const random = prng.random();

    var letter_hits: usize = 0;
    var drawn_rays: usize = 0;
    for (0..10) |_| {
        //a few quads among the texts, some see-through
        var quads: [6]TestShape = undefined;
        for (&quads) |*quad| {
            const center = Vec3(f32){ .x = random.float(f32) * 6 - 3, .y = random.float(f32) * 6 - 3, .z = random.float(f32) * 4 - 2 };
            const shading = random.uintLessThan(u32, 3);
            quad.* = MakeQuad(center, IDENTITY, .{ .x = 0.3 + random.float(f32), .y = 0.3 + random.float(f32) }, shading, if (shading == 2) TRANSPARENT else 0, NO_MASK);
        }

        //three texts of two or three lines, each turned, stretched (one way mirrored, sometimes) and moved
        var letters: [3][24]Aabb = undefined;
        var line_starts: [3][2]u32 = undefined;
        var texts: [3]TestText = undefined;
        for (&texts, &letters, &line_starts) |*text, *text_letters, *starts| {
            const per_line: u32 = 6 + random.uintLessThan(u32, 3);
            starts.* = .{ per_line, 2 * per_line };
            for (text_letters, 0..) |*letter, i| {
                const line: f32 = @floatFromInt(@as(u32, @intCast(i)) / per_line);
                const column: f32 = @floatFromInt(@as(u32, @intCast(i)) % per_line);
                const center = Vec3(f32){ .x = column * 0.6 + 0.25, .y = -line * 1.2 + 0.35, .z = 0 };
                const half = Vec3(f32){ .x = 0.25, .y = 0.35, .z = SDFFunc.THICKNESS_2D };
                letter.* = .{ .Min = center.SubVec(half), .Max = center.AddVec(half) };
            }
            const count = @min(text_letters.len, 2 * per_line + random.uintLessThan(u32, per_line));
            const axis = (Vec3(f32){ .x = random.float(f32) - 0.5, .y = random.float(f32) - 0.5, .z = 1 + random.float(f32) }).Dir();
            text.* = .{
                .Position = .{ .x = random.float(f32) * 4 - 2, .y = random.float(f32) * 4 - 2, .z = random.float(f32) * 4 - 2 },
                .Rotation = Quat(f32).FromAxisAngle(axis, random.float(f32) * 1.2 - 0.6),
                .Stretch = .{ .x = (0.4 + random.float(f32)) * @as(f32, if (random.uintLessThan(u32, 4) == 0) -1 else 1), .y = 0.4 + random.float(f32) },
                .LeftBound = random.float(f32) * 2,
                .Letters = text_letters[0..count],
                .LineStarts = if (count > 2 * per_line) starts[0..2] else starts[0..1],
                .Flags = if (random.boolean()) TRANSPARENT else 0,
            };
        }

        for (0..150) |_| {
            const origin = Vec3(f32){ .x = random.float(f32) * 8 - 4, .y = random.float(f32) * 8 - 4, .z = 10 };
            //most aimed near a letter, so they go through letters, their gaps and their neighbours
            const text = texts[random.uintLessThan(usize, texts.len)];
            const letter = text.LetterShape(text.Letters[random.uintLessThan(usize, text.Letters.len)]);
            const target = if (random.uintLessThan(u32, 4) != 0)
                SDFFunc.ShapeCenter(letter).AddVec(.{ .x = (random.float(f32) - 0.5) * 0.6, .y = (random.float(f32) - 0.5) * 0.6, .z = 0 })
            else
                Vec3(f32){ .x = random.float(f32) * 8 - 4, .y = random.float(f32) * 8 - 4, .z = 0 };
            const ray = Ray{ .Origin = origin, .Dir = target.SubVec(origin).Dir() };

            const walked = try TraceTexts(&quads, &texts, &shadings, ray, .BVH, .full);
            const every = try TraceTexts(&quads, &texts, &shadings, ray, .Linear, .full);
            ExpectColor(every, walked) catch |err| {
                std.debug.print("walking into the letters and testing every letter disagree: walked {any}, every {any}\n", .{ walked, every });
                return err;
            };
            try ExpectColor(walked, try TraceTexts(&quads, &texts, &shadings, ray, .BVH, .lean));
            try ExpectColor(walked, try TraceTexts(&quads, &texts, &shadings, ray, .BVH, .heatmap));
            if (std.meta.eql(walked, GREEN)) letter_hits += 1;
            if (!std.meta.eql(walked, DEFAULT_COLOR)) drawn_rays += 1;
        }
    }
    //plenty of the rays landed on an opaque letter's ink, so the walk into the letters was really tested
    try std.testing.expect(letter_hits > 150);
    try std.testing.expect(drawn_rays > 600);
}

//==================================the shader heatmap's counts==================================

test "a ray that misses everything tests the tree's root and nothing in it" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(5, 5));
    //it still loads the root's box, and the air it goes through
    const loaded = @sizeOf(BVH.Node) + @sizeOf(MedShadingData);
    try std.testing.expectEqualDeep(SDFRayMarcher.Counters{ .BVHNodes = 1, .ShapeTests = 0, .AcceptChecks = 0, .Segments = 1, .MarchSteps = 0, .BytesLoaded = loaded }, counted);
}

test "a ray onto one quad tests it once and checks it once" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0));
    //its bytes are added up on their own below
    try std.testing.expectEqualDeep(SDFRayMarcher.Counters{ .BVHNodes = 1, .ShapeTests = 1, .AcceptChecks = 1, .Segments = 1, .MarchSteps = 0, .BytesLoaded = counted.BytesLoaded }, counted);
}

test "a ray through a letter's gap checks both the glyph and the quad behind it, in one walk" {
    //whichever the leaf holds first, each becomes the nearest so far once and is checked once: the glyph is turned
    //down and the quad taken
    const shadings = [_]SurfShadingData{
        ColorShading(BLUE),
        Shading(WHITE, ATLAS_HANDLE),
        Shading(WHITE, GREEN_HANDLE),
    };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeGlyph(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.5, .y = 0.5 }, 1, 2, 0),
    };
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0.25, 0));
    try std.testing.expectEqualDeep(SDFRayMarcher.Counters{ .BVHNodes = 1, .ShapeTests = 2, .AcceptChecks = 2, .Segments = 1, .MarchSteps = 0, .BytesLoaded = counted.BytesLoaded }, counted);
}

test "a ray onto the front of a stack of shapes in one leaf checks only the front one" {
    //four quads one behind another, the way UI nests things DEPTH_STEP apart, few enough for the tree's one leaf. The
    //leaf holds them back first (the order they are given in, which a leaf keeps), so taking each that beats the nearest so
    //far, in the leaf's order, would check all four
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    var shapes: [BVH.MAX_LEAF_ITEMS]TestShape = undefined;
    for (&shapes, 0..) |*shape, i| {
        shape.* = MakeQuad(.{ .x = 0, .y = 0, .z = @as(f32, @floatFromInt(i)) * 0.01 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    }
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0));
    try std.testing.expectEqual(@as(u32, BVH.MAX_LEAF_ITEMS), counted.ShapeTests);
    try std.testing.expectEqual(@as(u32, 1), counted.AcceptChecks);
}

test "a ray onto the front of a deep stack of shapes searches the front leaf only, and passes over the rest" {
    //20 quads one behind another, over several leaves: the walk goes into the nearer child each time, so it reaches the
    //front leaf first, and every box behind then starts past the hit it found there
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    var shapes: [20]TestShape = undefined;
    for (&shapes, 0..) |*shape, i| {
        shape.* = MakeQuad(.{ .x = 0, .y = 0, .z = @as(f32, @floatFromInt(i)) * 0.01 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    }
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0));
    try std.testing.expect(counted.ShapeTests <= BVH.MAX_LEAF_ITEMS);
    try std.testing.expectEqual(@as(u32, 1), counted.AcceptChecks);
}

test "UI layers a thousandth of a unit apart, as far out as an overlay canvas, are still told apart by the walk" {
    //the overlay canvas sits 100 units out, and nested UI is DEPTH_STEP apart, about a thousandth of a world unit
    //there. The walk's rounding let off has to stay well under that gap, or every layer counts as the same distance
    //and nothing behind the front one is ever passed over
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    var shapes: [20]TestShape = undefined;
    for (&shapes, 0..) |*shape, i| {
        shape.* = MakeQuad(.{ .x = 0, .y = 0, .z = @as(f32, @floatFromInt(i)) * 0.001 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK);
    }
    const ray = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 100 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, ray);
    try std.testing.expect(counted.ShapeTests <= BVH.MAX_LEAF_ITEMS);
    try std.testing.expectEqual(@as(u32, 1), counted.AcceptChecks);
}

test "a ray onto one opaque quad loads exactly what it reads" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0));

    //the tree's one node, tested at the root and read going in; the quad read to ray test it and again to check it;
    //then Shade's shape, surface and shading; the hit's shading again for its color; the air in front of it; its flags
    const loaded = 2 * @sizeOf(BVH.Node) + 3 * @sizeOf(ShapeData) + @sizeOf(ShapeSurface) + 2 * @sizeOf(SurfShadingData) +
        @sizeOf(MedShadingData) + @sizeOf(u32);
    try std.testing.expectEqual(@as(u32, loaded), counted.BytesLoaded);
}

test "a see-through quad loads more than an opaque one, and only the heatmap marcher counts it" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(BLUE), ColorShading(half_red) };
    const opaque_shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const see_through_shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, TRANSPARENT, NO_MASK),
    };
    const opaque_work = try CountWork(.{ .Shapes = &opaque_shapes, .Shadings = &shadings }, RayAt(0, 0));
    const see_through_work = try CountWork(.{ .Shapes = &see_through_shapes, .Shadings = &shadings }, RayAt(0, 0));
    try std.testing.expect(see_through_work.BytesLoaded > opaque_work.BytesLoaded);
    //only the heatmap marcher counts
    const uncounted = (try TraceCounted(.{ .Shapes = &see_through_shapes, .Shadings = &shadings }, RayAt(0, 0), see_through_shapes.len, .BVH, .full)).Counters;
    try std.testing.expectEqualDeep(SDFRayMarcher.Counters{}, uncounted);
}

test "a see-through quad sends its ray on through, one more segment" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(BLUE), ColorShading(half_red) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, TRANSPARENT, NO_MASK),
    };
    const counted = try CountWork(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0));
    try std.testing.expectEqual(@as(u32, 2), counted.Segments);
}

/// The color of a stack of see-through `colors`, front first, over a solid `behind`, blended back to front
fn StackColor(colors: []const Vec4(f32), behind: Vec4(f32)) Vec4(f32) {
    var color = behind;
    var i = colors.len;
    while (i > 0) {
        i -= 1;
        color = Over(colors[i], color);
    }
    return color;
}

/// `count` see-through quads one behind another from z = count down to 1, each its own shading, over a solid blue quad at
/// z = 0, with spare room for their shadings
fn SeeThroughStack(comptime count: usize, shapes: *[count + 1]TestShape, shadings: *[count + 1]SurfShadingData, colors: *[count]Vec4(f32)) void {
    for (0..count) |i| {
        //each a different half see-through color, so a layer drawn twice or left out shows
        colors[i] = .{ .x = @as(f32, @floatFromInt(i)) / count, .y = 1 - @as(f32, @floatFromInt(i)) / count, .z = 0.25, .w = 0.5 };
        shadings[i] = ColorShading(colors[i]);
        shapes[i] = MakeQuad(.{ .x = 0, .y = 0, .z = @floatFromInt(count - i) }, IDENTITY, .{ .x = 1, .y = 1 }, @intCast(i), TRANSPARENT, NO_MASK);
    }
    shadings[count] = ColorShading(BLUE);
    shapes[count] = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, @intCast(count), 0, NO_MASK);
}

test "a deep stack of see-through quads blends every layer" {
    var shapes: [7]TestShape = undefined;
    var shadings: [7]SurfShadingData = undefined;
    var colors: [6]Vec4(f32) = undefined;
    SeeThroughStack(6, &shapes, &shadings, &colors);
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(StackColor(&colors, BLUE), try Trace(scene, RayAt(0, 0)));
    const counted = try CountWork(scene, RayAt(0, 0));
    try std.testing.expectEqual(@as(u32, 7), counted.Segments);
}

/// The air over `length` in front of `behind`, the way the old back to front ray tree blended it: what is behind thinned
/// by Beer-Lambert and the sky's scattered light added, its alpha kept
fn AirOver(behind: Vec4(f32), air: MedShadingData, length: f32) Vec4(f32) {
    const absorption = Vec3(f32).FromArray(air.Absorption);
    const scattering = Vec3(f32).FromArray(air.Scattering);
    const through = absorption.AddVec(scattering).Neg().MulScalar(length).Exp();
    const scattered = (Vec3(f32){ .x = 1, .y = 1, .z = 1 }).SubVec(scattering.Neg().MulScalar(length).Exp());
    const rgb = through.MulVec(behind.ToVec3()).AddVec(scattered.MulVec(SDFRayMarcher.SKY_COLOR));
    return .{ .x = rgb.x, .y = rgb.y, .z = rgb.z, .w = behind.w };
}

/// A ray's color blended back to front, the way the old ray tree did, as the answer key for Trace's front to back
/// blend: from `background` up, each of `colors` (front first) Over what is behind it, with the air of the gap in front
/// of it (`gaps`, front first) over that. A ray that `ends_on_miss` goes on through the last out to the far distance
/// in air; otherwise the last color is solid and the background sits right behind it. Then the start of the ray, which
/// adds nothing, over the lot (Over's drops a color with nothing to it)
fn BackToFront(colors: []const Vec4(f32), gaps: []const f32, ends_on_miss: bool, air: MedShadingData, background: Vec4(f32)) Vec4(f32) {
    var color = background;
    if (ends_on_miss) color = AirOver(color, air, FAR);
    var i = colors.len;
    while (i > 0) {
        i -= 1;
        color = AirOver(Over(colors[i], color), air, gaps[i]);
    }
    return Over(.{ .x = 0, .y = 0, .z = 0, .w = 0 }, color);
}

test "air that thins and lights what is behind it blends front to back the same as back to front" {
    //thick enough over a unit that both its thinning and its scattered light show
    const air = MedShadingData{ .Color = .{ 0, 0, 0, 0 }, .Absorption = .{ 0.3, 0.1, 0.05 }, .Scattering = .{ 0.05, 0.1, 0.2 } };
    var shapes: [4]TestShape = undefined;
    var shadings: [4]SurfShadingData = undefined;
    var colors: [3]Vec4(f32) = undefined;
    SeeThroughStack(3, &shapes, &shadings, &colors);
    const backgrounds = [_]Vec4(f32){ DEFAULT_COLOR, .{ .x = 0, .y = 0, .z = 0, .w = 0 }, .{ .x = 0.2, .y = 0.4, .z = 0.6, .w = 0.5 } };
    for (backgrounds) |background| {
        //ending on the solid blue quad: the ray starts at z 10, the see-through quads are at 3, 2 and 1, blue at 0
        const ends_on_blue = TestScene{ .Shapes = &shapes, .Shadings = &shadings, .Mediums = &.{air}, .Background = background };
        try ExpectColor(BackToFront(&(colors ++ [_]Vec4(f32){BLUE}), &.{ 7, 1, 1, 1 }, false, air, background), try Trace(ends_on_blue, RayAt(0, 0)));
        //and with nothing behind them, out through the air to the far distance
        const ends_on_miss = TestScene{ .Shapes = shapes[0..3], .Shadings = &shadings, .Mediums = &.{air}, .Background = background };
        try ExpectColor(BackToFront(&colors, &.{ 7, 1, 1 }, true, air, background), try Trace(ends_on_miss, RayAt(0, 0)));
        //missing everything: the air all the way out, over the background
        try ExpectColor(BackToFront(&.{}, &.{}, true, air, background), try Trace(ends_on_blue, RayAt(5, 5)));
    }
}

test "past MAX_SEGMENTS see-through layers, what is behind the last one is the background" {
    var shapes: [11]TestShape = undefined;
    var shadings: [11]SurfShadingData = undefined;
    var colors: [10]Vec4(f32) = undefined;
    SeeThroughStack(10, &shapes, &shadings, &colors);
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    //from further out than RayAt, since the front quad is at z 10
    const ray = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 20 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try ExpectColor(StackColor(colors[0..SDFRayMarcher.MAX_SEGMENTS], DEFAULT_COLOR), try Trace(scene, ray));
    try std.testing.expectEqual(SDFRayMarcher.MAX_SEGMENTS, (try CountWork(scene, ray)).Segments);
}

test "split into kernels, rays that end after different numbers of segments each come out as Trace gives them" {
    //a stack of three see-through quads over blue, a see-through sphere over blue to its right, a solid quad to its
    //left, and nothing further out: rays that end in one, two, three and four segments, or on a miss, all in one go
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    var shapes: [7]TestShape = undefined;
    var shadings: [7]SurfShadingData = undefined;
    var colors: [3]Vec4(f32) = undefined;
    SeeThroughStack(3, shapes[0..4], shadings[0..4], &colors);
    shadings[4] = ColorShading(half_red);
    shadings[5] = ColorShading(RED);
    shapes[4] = MakeSphere(.{ .x = 4, .y = 0, .z = 1 }, 1, 4, TRANSPARENT);
    shapes[5] = MakeQuad(.{ .x = 4, .y = 0, .z = -1 }, IDENTITY, .{ .x = 2, .y = 2 }, 3, 0, NO_MASK);
    shapes[6] = MakeQuad(.{ .x = -4, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 5, 0, NO_MASK);
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectKernelsMatchTrace(scene, &.{ RayAt(0, 0), RayAt(0.5, -0.5), RayAt(4, 0), RayAt(4.3, 0.2), RayAt(5.5, 0), RayAt(-4, 0), RayAt(10, 10) });
}

test "split into kernels, air and a see-through background come out as Trace gives them" {
    const air = MedShadingData{ .Color = .{ 0, 0, 0, 0 }, .Absorption = .{ 0.3, 0.1, 0.05 }, .Scattering = .{ 0.05, 0.1, 0.2 } };
    var shapes: [4]TestShape = undefined;
    var shadings: [4]SurfShadingData = undefined;
    var colors: [3]Vec4(f32) = undefined;
    SeeThroughStack(3, &shapes, &shadings, &colors);
    const backgrounds = [_]Vec4(f32){ DEFAULT_COLOR, .{ .x = 0, .y = 0, .z = 0, .w = 0 }, .{ .x = 0.2, .y = 0.4, .z = 0.6, .w = 0.5 } };
    for (backgrounds) |background| {
        //ending on the solid blue quad, and with it left out, ending out in the air
        try ExpectKernelsMatchTrace(.{ .Shapes = &shapes, .Shadings = &shadings, .Mediums = &.{air}, .Background = background }, &.{ RayAt(0, 0), RayAt(5, 5) });
        try ExpectKernelsMatchTrace(.{ .Shapes = shapes[0..3], .Shadings = &shadings, .Mediums = &.{air}, .Background = background }, &.{ RayAt(0, 0), RayAt(5, 5) });
    }
}

test "split into kernels, a ray stops at MAX_SEGMENTS as Trace's does" {
    var shapes: [11]TestShape = undefined;
    var shadings: [11]SurfShadingData = undefined;
    var colors: [10]Vec4(f32) = undefined;
    SeeThroughStack(10, &shapes, &shadings, &colors);
    const deep = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 20 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try ExpectKernelsMatchTrace(.{ .Shapes = &shapes, .Shadings = &shadings }, &.{ deep, RayAt(5, 5) });
}

test "split into kernels, a ray in and out of see-through solids, or starting inside one, comes out as Trace gives it" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const half_green = Vec4(f32){ .x = 0, .y = 1, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(half_green), ColorShading(BLUE) };
    const turned = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.5).MulQuat(Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, 0.35));
    const shapes = [_]TestShape{
        MakeBox(.{ .x = 0, .y = 0, .z = 0 }, turned, .{ .x = 1, .y = 1, .z = 1 }, 0, TRANSPARENT),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 0.5, .y = 0.5 }, 1, TRANSPARENT, NO_MASK),
        MakeSphere(.{ .x = 4, .y = 0, .z = 0 }, 1, 0, TRANSPARENT),
        MakeQuad(.{ .x = 2, .y = 0, .z = -3 }, IDENTITY, .{ .x = 4, .y = 2 }, 2, 0, NO_MASK),
    };
    const from_inside_box = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 0.5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    const from_inside_sphere = Ray{ .Origin = .{ .x = 4, .y = 0, .z = 0.5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try ExpectKernelsMatchTrace(.{ .Shapes = &shapes, .Shadings = &shadings }, &.{ RayAt(0, 0), RayAt(0.2, -0.1), RayAt(4.3, 0.2), from_inside_box, from_inside_sphere });
}

test "split into kernels, a ray through a see-through tapered box, or starting inside it, comes out as Trace gives it" {
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(BLUE) };
    const turned = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.5);
    const shapes = [_]TestShape{
        WithBand(MakeTaperedBox(.{ .x = 0, .y = 0, .z = 0 }, turned, TAPER_SMALL, TAPER_BIG, 1, 0, TRANSPARENT), 1, 0.1),
        MakeQuad(.{ .x = 0, .y = 0, .z = -3 }, IDENTITY, .{ .x = 3, .y = 3 }, 1, 0, NO_MASK),
    };
    const from_inside = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 0.3 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try ExpectKernelsMatchTrace(.{ .Shapes = &shapes, .Shadings = &shadings }, &.{ RayAt(0, 0), RayAt(1.1, 0.2), RayAt(0.5, 0), from_inside });
}

test "a see-through quad whose color turns out solid still hides what is behind it" {
    //marked see-through, but its color is solid red
    const shadings = [_]SurfShadingData{ ColorShading(RED), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, 0, NO_MASK),
    };
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings };
    try ExpectColor(RED, try Trace(scene, RayAt(0, 0)));
    try std.testing.expectEqual(@as(u32, 1), (try CountWork(scene, RayAt(0, 0))).Segments);
}

test "a marched see-through quad between two direct ones is still blended in its place" {
    //the first two shapes direct and the last two marched: the march wins the second edge
    const half_red = Vec4(f32){ .x = 1, .y = 0, .z = 0, .w = 0.5 };
    const half_green = Vec4(f32){ .x = 0, .y = 1, .z = 0, .w = 0.5 };
    const half_white = Vec4(f32){ .x = 1, .y = 1, .z = 1, .w = 0.5 };
    const shadings = [_]SurfShadingData{ ColorShading(half_red), ColorShading(half_green), ColorShading(half_white), ColorShading(BLUE) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 3 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, .{ .x = 1, .y = 1 }, 2, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 2 }, IDENTITY, .{ .x = 1, .y = 1 }, 1, TRANSPARENT, NO_MASK),
        MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 3, 0, NO_MASK),
    };
    const expected = StackColor(&.{ half_red, half_green, half_white }, BLUE);
    //the first two direct, the last two marched, and the whole of it both ways
    try ExpectColor(expected, try TraceWith(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0), 2));
    try ExpectColor(expected, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "marched shapes count their steps, and a search over no direct shapes tests no node" {
    const shadings = [_]SurfShadingData{ColorShading(RED)};
    const shapes = [_]TestShape{MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, .{ .x = 1, .y = 1 }, 0, 0, NO_MASK)};
    const counted = (try TraceCounted(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0), 0, .BVH, .heatmap)).Counters;
    try std.testing.expect(counted.MarchSteps > 0);
    try std.testing.expectEqual(@as(u32, 0), counted.BVHNodes);
    //the full marcher draws the same, but never counts
    const uncounted = (try TraceCounted(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0), 0, .BVH, .full)).Counters;
    try std.testing.expectEqualDeep(SDFRayMarcher.Counters{}, uncounted);
}

test "the heatmap goes from black for nothing through blue, green and yellow to red at its red count, and stays red" {
    const black = Vec4(f32){ .x = 0, .y = 0, .z = 0, .w = 1 };
    try ExpectColor(black, SDFRayMarcher.HeatColor(0, 8));
    try ExpectColor(.{ .x = 0, .y = 0, .z = 1, .w = 1 }, SDFRayMarcher.HeatColor(2, 8));
    try ExpectColor(.{ .x = 0, .y = 1, .z = 0, .w = 1 }, SDFRayMarcher.HeatColor(4, 8));
    try ExpectColor(.{ .x = 1, .y = 1, .z = 0, .w = 1 }, SDFRayMarcher.HeatColor(6, 8));
    try ExpectColor(RED, SDFRayMarcher.HeatColor(8, 8));
    try ExpectColor(RED, SDFRayMarcher.HeatColor(100, 8));
    //half way between blue and green
    try ExpectColor(.{ .x = 0, .y = 0.5, .z = 0.5, .w = 1 }, SDFRayMarcher.HeatColor(3, 8));
}

test "the heatmap is drawn over the picture dimmed, so where nothing is counted the picture still shows" {
    const share = SDFRayMarcher.HEAT_PICTURE_SHARE;
    const nothing = SDFRayMarcher.HeatColor(0, 8);
    //a white spot of the picture under no work: the picture, dimmed
    try ExpectColor(.{ .x = share, .y = share, .z = share, .w = 1 }, SDFRayMarcher.HeatOver(nothing, WHITE));
    //a see-through spot of the picture adds only as much of itself as it covers
    const half_white = Vec4(f32){ .x = 1, .y = 1, .z = 1, .w = 0.5 };
    try ExpectColor(.{ .x = share * 0.5, .y = share * 0.5, .z = share * 0.5, .w = 1 }, SDFRayMarcher.HeatOver(nothing, half_white));
    //the most work: mostly red, with the picture still under it
    try ExpectColor(.{ .x = 1 - share + share, .y = share, .z = share, .w = 1 }, SDFRayMarcher.HeatOver(RED, WHITE));
}

test "the heatmap's shortcut goes from off through every count and back to off" {
    var metric: ?SDFRayMarcher.HeatMetric = null;
    var seen: usize = 0;
    metric = SDFRayMarcher.HeatMetric.Next(metric);
    while (metric) |current| : (metric = SDFRayMarcher.HeatMetric.Next(metric)) {
        try std.testing.expectEqual(@as(usize, @intFromEnum(current)), seen);
        seen += 1;
    }
    try std.testing.expectEqual(std.enums.values(SDFRayMarcher.HeatMetric).len, seen);
}

test "every list of the kernels' queue has a counter of its own" {
    const RayQueue = SDFRayMarcher.RayQueue;
    var used: [RayQueue.COUNTER_COUNT]bool = @splat(false);
    for (std.enums.values(RayQueue.Layer)) |layer| {
        for (1..RayQueue.ROUNDS + 2) |round| {
            const counter = RayQueue.QueueCounter(layer, @intCast(round));
            try std.testing.expect(!used[counter]);
            used[counter] = true;
        }
        for (1..RayQueue.ROUNDS + 1) |round| {
            const counter = RayQueue.HitCounter(layer, @intCast(round));
            try std.testing.expect(!used[counter]);
            used[counter] = true;
        }
        const overflow = RayQueue.OverflowCounter(layer);
        try std.testing.expect(!used[overflow]);
        used[overflow] = true;
    }
    for (used) |u| try std.testing.expect(u);
}

test "a queued ray's pixel packs and unpacks" {
    const RayQueue = SDFRayMarcher.RayQueue;
    const pixel = RayQueue.PackPixel(8191, 4321);
    try std.testing.expectEqual(@as(u32, 8191), RayQueue.PixelX(pixel));
    try std.testing.expectEqual(@as(u32, 4321), RayQueue.PixelY(pixel));
}

//==================================lighting==================================

const LightData = Renderer.LightData;
const LIT = ShapeData.FLAG_LIT;
const BLACK = Vec4(f32){ .x = 0, .y = 0, .z = 0, .w = 1 };

/// A plain colored surface lit `lit_amount` of the way, listening to the `channels` bits
fn LitShading(color: Vec4(f32), lit_amount: f32, channels: u32) SurfShadingData {
    var shading = ColorShading(color);
    shading.LitAmount = lit_amount;
    shading.LightChannels = channels;
    return shading;
}

/// A white light of `strength` on the `channels` bits, everywhere the same
fn AmbientLight(strength: f32, channels: u32) LightData {
    return .{ .Color = .{ strength, strength, strength, 1 }, .Position = .{ 0, 0, 0, 0 }, .Direction = .{ 0, 0, -1, 0 }, .Kind = .Ambient, .Channels = channels };
}

/// A white light shining all one way, `direction` (unit length), on channel 0
fn DirectionalLight(direction: Vec3(f32)) LightData {
    return .{ .Color = .{ 1, 1, 1, 1 }, .Position = .{ 0, 0, 0, 0 }, .Direction = .{ direction.x, direction.y, direction.z, 0 }, .Kind = .Directional, .Channels = 1 };
}

/// A white light at `position` of `intensity`, on channel 0, the way the renderer sends one
fn PointLight(position: Vec3(f32), intensity: f32) LightData {
    return Renderer.LightFor(.{ .mKind = .Point, .mIntensity = intensity }, position, IDENTITY, null);
}

/// What a white point light of `intensity` gives a surface facing it squarely `distance` world units away, worked out
/// apart from the marcher: intensity / d^2, the bulb keeping it finite at the light, faded out by the cutoff
fn PointLit(intensity: f32, distance: f32) f32 {
    const cutoff = @sqrt(intensity * 256.0);
    if (distance >= cutoff) return 0;
    const near = distance / cutoff;
    const window = (1.0 - std.math.pow(f32, near, 4)) * (1.0 - std.math.pow(f32, near, 4));
    return intensity * window / (distance * distance + 0.01);
}

fn Gray(value: f32) Vec4(f32) {
    return .{ .x = value, .y = value, .z = value, .w = 1 };
}

const ORIGIN = Vec3(f32){ .x = 0, .y = 0, .z = 0 };
const HALF_UNIT = Vec2(f32){ .x = 1, .y = 1 };

test "a shape not flagged lit keeps its own color, whatever lights the pass has" {
    const shadings = [_]SurfShadingData{LitShading(RED, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, HALF_UNIT, 0, 0, NO_MASK)};
    const lights = [_]LightData{AmbientLight(0.25, 1)};
    try ExpectColor(RED, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, RayAt(0, 0)));
}

test "a fully lit shape with no light reaching it is black" {
    const shadings = [_]SurfShadingData{LitShading(RED, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, HALF_UNIT, 0, LIT, NO_MASK)};
    try ExpectColor(BLACK, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings }, RayAt(0, 0)));
}

test "ambient light multiplies a lit shape's color" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, HALF_UNIT, 0, LIT, NO_MASK)};
    const lights = [_]LightData{ AmbientLight(0.25, 1), AmbientLight(0.25, 1) };
    try ExpectColor(Gray(0.5), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, RayAt(0, 0)));
}

test "a half lit shape is half way between its own color and its lit color" {
    const shadings = [_]SurfShadingData{LitShading(RED, 0.5, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, HALF_UNIT, 0, LIT, NO_MASK)};
    const lights = [_]LightData{AmbientLight(0.5, 1)};
    try ExpectColor(.{ .x = 0.75, .y = 0, .z = 0, .w = 1 }, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, RayAt(0, 0)));
}

test "a light only lights shapes listening to one of its channels" {
    const shadings = [_]SurfShadingData{ LitShading(WHITE, 1, 0b01), LitShading(WHITE, 1, 0b10) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = -2, .y = 0, .z = 0 }, IDENTITY, HALF_UNIT, 0, LIT, NO_MASK),
        MakeQuad(.{ .x = 2, .y = 0, .z = 0 }, IDENTITY, HALF_UNIT, 1, LIT, NO_MASK),
    };
    const lights = [_]LightData{AmbientLight(1, 0b10)};
    const scene = TestScene{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights };
    try ExpectColor(BLACK, try Trace(scene, RayAt(-2, 0)));
    try ExpectColor(WHITE, try Trace(scene, RayAt(2, 0)));
}

test "a directional light lights a face by how squarely it faces the light" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, HALF_UNIT, 0, LIT, NO_MASK)};
    const angle: f32 = std.math.pi / 3.0;
    const cases = [_]struct { Direction: Vec3(f32), Expected: f32 }{
        //straight onto the face
        .{ .Direction = .{ .x = 0, .y = 0, .z = -1 }, .Expected = 1 },
        //60 degrees off it
        .{ .Direction = .{ .x = @sin(angle), .y = 0, .z = -@cos(angle) }, .Expected = 0.5 },
        //onto the other face
        .{ .Direction = .{ .x = 0, .y = 0, .z = 1 }, .Expected = 0 },
    };
    for (cases) |case| {
        const lights = [_]LightData{DirectionalLight(case.Direction)};
        try ExpectColor(Gray(case.Expected), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, RayAt(0, 0)));
    }
}

test "a plate seen from behind is lit on the face that is seen" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, HALF_UNIT, 0, LIT, NO_MASK)};
    const behind = Ray{ .Origin = .{ .x = 0, .y = 0, .z = -10 }, .Dir = .{ .x = 0, .y = 0, .z = 1 } };
    const onto_back = [_]LightData{DirectionalLight(.{ .x = 0, .y = 0, .z = 1 })};
    const onto_front = [_]LightData{DirectionalLight(.{ .x = 0, .y = 0, .z = -1 })};
    try ExpectColor(WHITE, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &onto_back }, behind));
    try ExpectColor(BLACK, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &onto_front }, behind));
}

test "a point light dims with the square of the distance" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, .{ .x = 5, .y = 5 }, 0, LIT, NO_MASK)};
    //the quad's face is a plate's thickness in front of its center, so measured from there
    const face = SDFFunc.THICKNESS_2D;
    for ([_]f32{ 1, 2 }) |height| {
        const lights = [_]LightData{PointLight(.{ .x = 0, .y = 0, .z = face + height }, 0.5)};
        try ExpectColor(Gray(PointLit(0.5, height)), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, RayAt(0, 0)));
    }
    //twice as far is about a quarter as bright
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), PointLit(0.5, 2) / PointLit(0.5, 1), 0.01);
}

test "a brighter point light reaches further" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, .{ .x = 30, .y = 30 }, 0, LIT, NO_MASK)};
    //an intensity of 1 reaches 16 units (1 / 16^2 is the dimmest counted), 4 reaches 32. 4 above the face, so a spot 20
    //along is about 20.4 away and the light isn't only grazing it
    const above = Vec3(f32){ .x = 0, .y = 0, .z = SDFFunc.THICKNESS_2D + 4 };
    const dim = [_]LightData{PointLight(above, 1)};
    const bright = [_]LightData{PointLight(above, 4)};
    try ExpectColor(BLACK, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &dim }, RayAt(20, 0)));
    const reached = try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &bright }, RayAt(20, 0));
    try std.testing.expect(reached.x > 0);
}

test "an overlay point light dims by world units, not canvas units" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, .{ .x = 50, .y = 50 }, 0, LIT, NO_MASK)};
    //canvas units a tenth of a world unit, the light 10 canvas units (1 world unit) above the face
    const face = SDFFunc.THICKNESS_2D;
    const lights = [_]LightData{PointLight(.{ .x = 0, .y = 0, .z = face + 10 }, 0.5)};
    var built = BuiltScene{ .Scene = .{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, .DirectCount = shapes.len };
    try built.Build();
    defer built.Deinit();
    var marcher = built.Marcher(.BVH, .full);
    marcher.mMediumScale = 0.1;
    const ray = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 100 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try ExpectColor(Gray(PointLit(0.5, 1)), marcher.Trace(ray, FakeSample, &TEXTURES));
}

test "a lit scene split into kernels comes out the same as traced in one go" {
    const shadings = [_]SurfShadingData{ LitShading(.{ .x = 1, .y = 1, .z = 1, .w = 0.5 }, 1, 1), LitShading(RED, 0.5, 1) };
    const shapes = [_]TestShape{
        MakeQuad(.{ .x = 0, .y = 0, .z = 1 }, IDENTITY, HALF_UNIT, 0, LIT | TRANSPARENT, NO_MASK),
        MakeQuad(ORIGIN, IDENTITY, .{ .x = 3, .y = 3 }, 1, LIT, NO_MASK),
    };
    const lights = [_]LightData{ AmbientLight(0.2, 1), PointLight(.{ .x = 0.5, .y = 0, .z = 2 }, 2) };
    const rays = [_]Ray{ RayAt(0, 0), RayAt(0.5, 0.5), RayAt(2, -2), RayAt(5, 5) };
    try ExpectKernelsMatchTrace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &lights }, &rays);
}

test "a game point light in the overlay lights a surface by distance, whichever way it faces" {
    const shadings = [_]SurfShadingData{LitShading(WHITE, 1, 1)};
    const shapes = [_]TestShape{MakeQuad(ORIGIN, IDENTITY, .{ .x = 5, .y = 5 }, 0, LIT, NO_MASK)};
    //behind the quad, the way a game light is behind the HUD. The back face is a plate's thickness behind its center
    const behind = PointLight(.{ .x = 0, .y = 0, .z = -SDFFunc.THICKNESS_2D - 1 }, 0.5);
    const own = [_]LightData{behind};
    const from_game = [_]LightData{behind.OverlayCopy(null).?};
    try ExpectColor(BLACK, try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &own }, RayAt(0, 0)));
    //from the front face it's 1 + 2 plate thicknesses away
    try ExpectColor(Gray(PointLit(0.5, 1 + 2 * SDFFunc.THICKNESS_2D)), try Trace(.{ .Shapes = &shapes, .Shadings = &shadings, .Lights = &from_game }, RayAt(0, 0)));
}

test "only a game point light reaches the overlay, moved into the canvas's space" {
    const OverlayCanvas = @import("../../Math/OverlayCanvas.zig");
    const canvas = OverlayCanvas.CanvasTransform{
        .Position = .{ .x = 3, .y = -1, .z = 5 },
        .Rotation = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.4),
        .Scale = 0.5,
    };
    const place = Vec3(f32){ .x = 2, .y = 4, .z = -6 };
    const point = Renderer.LightFor(.{ .mKind = .Point, .mIntensity = 2 }, place, IDENTITY, null);
    const copy = point.OverlayCopy(canvas).?;
    const expected = canvas.ToCanvasPoint(place);
    try std.testing.expectApproxEqAbs(expected.x, copy.Position[0], eps);
    try std.testing.expectApproxEqAbs(expected.y, copy.Position[1], eps);
    try std.testing.expectApproxEqAbs(expected.z, copy.Position[2], eps);
    //its reach is in world units already
    try std.testing.expectEqual(point.Position[3], copy.Position[3]);
    try std.testing.expect(copy.Flags & LightData.FLAG_IGNORES_FACING != 0);

    for ([_]@import("../../ECSComponents/Entity/LightComponent.zig").Kind{ .Ambient, .Directional }) |kind| {
        try std.testing.expect(Renderer.LightFor(.{ .mKind = kind }, place, IDENTITY, null).OverlayCopy(canvas) == null);
    }
}
