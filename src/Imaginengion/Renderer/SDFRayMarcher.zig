const std = @import("std");
const ShapeData = @import("Renderer2D.zig").ShapeData;
const ShapeSurface = @import("Renderer2D.zig").ShapeSurface;

const MathTypes = @import("../Math/MathTypes.zig");
const Ray = @import("../Math/CameraRay.zig").Ray;
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;

const SDFFunc = @import("../Math/SDFFunctions.zig");
const RayIntersect = @import("../Math/RayIntersect.zig");
const HitInfo = RayIntersect.HitInfo;
const BVH = @import("../Core/BVH.zig");
const BVHNode = BVH.Node;
const SDFProgram = @import("SDFProgram.zig");

const ShapeType = @import("Renderer.zig").ShapeType;
/// what the shading buffers hold, for the heatmap's byte counts
const SurfShading = @import("Renderer.zig").SurfShadingData;
const MedShading = @import("Renderer.zig").MedShadingData;
const LightData = @import("Renderer.zig").LightData;

const THICKNESS_2D = SDFFunc.THICKNESS_2D;


//A ray that runs out of steps is treated as a miss, so this is a budget rather than a safety net:
//every step costs one SDF evaluation against every marched shape, for every pixel. At 9999 a
//single grazing band of pixels was enough to push one dispatch into the seconds and trip the
//driver's watchdog. With a distance-scaled hit threshold (see SurfaceEpsilon) rays converge in
//far fewer steps than this, so the budget is only reached by rays that were going to miss.
const MAX_STEPS: u32 = 256;

//The hit threshold at the camera. SurfaceEpsilon grows it with distance; this is the t = 0 value.
const SURF_DIST: f32 = 0.00099;

/// How close a ray has to get to a surface before it counts as a hit.
///
/// This grows with how far the ray has already travelled, because a pixel covers more world space
/// the further out you look. Held constant, the threshold asks a distant ray to resolve detail far
/// smaller than the pixel it is shading: it can never get there, so it creeps forward a fraction of
/// a unit per step until the budget runs out. That is what let one off-centre quad hang the GPU,
/// since rays grazing past a 0.002-thick plate stay just outside a constant threshold for hundreds
/// of units of travel.
///
/// max(1, t) keeps close-up geometry at full precision and only relaxes the threshold once the ray
/// is far enough out that the extra precision is smaller than a pixel. A truer version would take
/// the camera's actual per-pixel cone angle rather than assuming one, which would need the ray
/// footprint passing through from the camera UBO.
fn SurfaceEpsilon(dist_origin: f32) f32 {
    return SURF_DIST * @max(1.0, dist_origin);
}

/// The most segments one pixel's ray is traced in: the first, and one more for each see-through surface it goes on
/// through. Behind the last one's surface is the background
pub const MAX_SEGMENTS: u32 = 8;
/// the light air scatters in toward the camera, for now one fixed sky color (Trace)
pub const SKY_COLOR: Vec3(f32) = .{ .x = 0.53, .y = 0.81, .z = 0.92 }; //FOR SIMULATING

/// The shapes a segment starts on, which its search treats differently from any other. Skip: the shape it starts on, a
/// plate it passed through or a solid it came out of. A segment starts within epsilon of that surface, so without this
/// it would hit it again straight away, forever; a plate is one surface and a solid is convex, so a straight ray can't
/// really hit either again. Inside: the solid it starts in, having just gone in through its surface, only hit where the
/// ray comes out the far side. Kept rather than trusting the ray test to see the ray starts inside, since within
/// epsilon of the surface it can just as well find it outside and hit the same spot again
pub const SegmentStart = extern struct {
    Skip: u32 = NO_SHAPE,
    Inside: u32 = NO_SHAPE,
};

/// A shape index that is no shape: what a miss or an empty skip slot holds
const NO_SHAPE: u32 = std.math.maxInt(u32);

/// A ray on its way: the segment it traces next, and everything in front of it so far. All one step of a ray needs,
/// so Trace's loop carries nothing else from one segment to the next, and a pass split into kernels (find the surface,
/// then color it and carry on) can hand one from kernel to kernel
pub const RayState = extern struct {
    /// where the next segment starts, and the way it goes
    Ray: Ray,
    Start: SegmentStart = .{},
    /// which segment is next, the first being 1
    Segment: u32 = 1,
    /// everything in front so far, surfaces and air
    Front: Blend = .none,

    /// A ray starting out, with nothing in front of it yet
    pub fn Begin(ray: Ray) RayState {
        return .{ .Ray = ray };
    }
};

/// A hit the march has checked against the shape itself.
pub const SurfaceHit = struct {
    Found: bool,
    //the shape's index in the shape buffer, and its kind
    Shape: u32,
    Type: ShapeType,
    T: f32,
    Normal: Vec3(f32),
    TextureUV: Vec3(f32),
    //which surface the hit is shaded with: usually the shape's own, but a quad's border band has its own. OWN_COLOR for
    //a merge, whose color at the hit is Color
    ShadingHandle: u32,
    Color: Vec4(f32) = .{ .x = 0, .y = 0, .z = 0, .w = 0 },
    //the hit is where the ray comes out of a solid, rather than where it goes in or on a plate
    Exit: bool = false,

    const none: SurfaceHit = .{
        .Found = false,
        .Shape = NO_SHAPE,
        .Type = .None,
        .T = 0,
        .Normal = .{ .x = 0, .y = 0, .z = 0 },
        .TextureUV = .{ .x = -1, .y = -1, .z = -1 },
        .ShadingHandle = 0,
    };
};

/// A found SurfaceHit as a GPU buffer can hold it, with no bools: what kernel B leaves for kernel C (RayQueue.Entry)
pub const StoredHit = extern struct {
    Shape: u32,
    Type: ShapeType,
    T: f32,
    Normal: Vec3(f32),
    TextureUV: Vec3(f32),
    ShadingHandle: u32,
    Color: Vec4(f32),
    Exit: u32,

    pub fn From(hit: SurfaceHit) StoredHit {
        return .{
            .Shape = hit.Shape,
            .Type = hit.Type,
            .T = hit.T,
            .Normal = hit.Normal,
            .TextureUV = hit.TextureUV,
            .ShadingHandle = hit.ShadingHandle,
            .Color = hit.Color,
            .Exit = @intFromBool(hit.Exit),
        };
    }

    pub fn Hit(self: StoredHit) SurfaceHit {
        return .{
            .Found = true,
            .Shape = self.Shape,
            .Type = self.Type,
            .T = self.T,
            .Normal = self.Normal,
            .TextureUV = self.TextureUV,
            .ShadingHandle = self.ShadingHandle,
            .Color = self.Color,
            .Exit = self.Exit != 0,
        };
    }
};

/// A pass split into kernels: A makes each pixel's ray and traces its first segment, and a ray that goes on through a
/// see-through surface is queued. Then rounds of B (find the next surface of every queued ray, finishing a ray that
/// finds none) and C (color every hit B found, queuing again a ray that goes on through it). Each round traces one more
/// segment of the rays still going, so a pass runs at most ROUNDS of them, and fewer when its layer has fewer
/// see-through surfaces than that for a ray to go through
pub const RayQueue = struct {
    /// threads in one group of kernels B and C, which run one per queued ray or hit
    pub const GROUP_SIZE: u32 = 64;
    /// the most rounds a pass runs: one per segment after the first, which A traces
    pub const ROUNDS: u32 = MAX_SEGMENTS - 1;

    /// A queued ray, at the place A gave it in the entry buffer, which it keeps through every round: everything its next
    /// step needs, the pixel it is for, and the hit B found for it, which C colors
    pub const Entry = extern struct {
        State: RayState,
        Hit: StoredHit,
        /// x in the low 16 bits, y in the high (PackPixel)
        Pixel: u32,
    };

    /// How long one list of a round is, laid out as an indirect dispatch's group counts first, so the round's next
    /// kernel is dispatched straight from it with one thread per item. Every kernel adding to a list counts the groups
    /// up as it goes. Starts every render as `empty`
    pub const Counter = extern struct {
        GroupsX: u32,
        GroupsY: u32,
        GroupsZ: u32,
        Count: u32,

        pub const empty: Counter = .{ .GroupsX = 0, .GroupsY = 1, .GroupsZ = 1, .Count = 0 };
    };

    /// What one kernel dispatch is told about the queue: which counters it reads its list's length from (A has none)
    /// and counts what it adds to the next list on, by their place in the counter buffer, whether no round runs after
    /// it, so it finishes every ray rather than queue one, how many entries the queue has room for, and (A's) the
    /// counter of the pixels it had no room for
    pub const Lists = extern struct {
        In: u32 = 0,
        Out: u32 = 0,
        Last: u32 = 0,
        Capacity: u32 = 0,
        Overflow: u32 = 0,
    };

    pub const Layer = enum(u32) { Overlay, Game };

    /// each layer's counters: its rays queued for each round, and one more for after the last round, which stays empty,
    /// then the hits of each round, then the pixels A had no room to queue
    pub const COUNTERS_PER_LAYER: u32 = (ROUNDS + 1) + ROUNDS + 1;
    pub const COUNTER_COUNT: u32 = COUNTERS_PER_LAYER * std.enums.values(Layer).len;

    /// The counter of the rays queued for `round` (1 to ROUNDS + 1) of `layer`
    pub fn QueueCounter(layer: Layer, round: u32) u32 {
        return @intFromEnum(layer) * COUNTERS_PER_LAYER + (round - 1);
    }
    /// The counter of the hits `round` (1 to ROUNDS) of `layer` found
    pub fn HitCounter(layer: Layer, round: u32) u32 {
        return @intFromEnum(layer) * COUNTERS_PER_LAYER + (ROUNDS + 1) + (round - 1);
    }
    /// The counter of the pixels of `layer` whose rays A had no room to queue, which the overflow kernel traces again
    /// from the start
    pub fn OverflowCounter(layer: Layer) u32 {
        return @intFromEnum(layer) * COUNTERS_PER_LAYER + 2 * ROUNDS + 1;
    }

    /// How many rays a pass over `pixels` pixels can queue: a quarter of them. The pixel of a ray A can't queue past
    /// that goes on the overflow list instead, which has room for every pixel
    pub fn Capacity(pixels: u32) u32 {
        return @max(GROUP_SIZE, (pixels + 3) / 4);
    }

    /// The rounds a layer with `see_through_surfaces` (Renderer2D.RenderBuffers.mSeeThroughSurfaces) needs: a ray only
    /// gets another segment by going through one, and a straight ray goes through each at most once
    pub fn RoundsFor(see_through_surfaces: u32) u32 {
        return @min(ROUNDS, see_through_surfaces);
    }

    pub fn PackPixel(x: u32, y: u32) u32 {
        return x | (y << 16);
    }
    pub fn PixelX(pixel: u32) u32 {
        return pixel & 0xFFFF;
    }
    pub fn PixelY(pixel: u32) u32 {
        return pixel >> 16;
    }
};

/// A marcher's lights (RayMarcher mLights) in memory the CPU reads: the tests' scenes and passes
pub const LightList = extern struct {
    Items: [*]const LightData,

    pub fn Get(self: LightList, index: u32) LightData {
        return self.Items[index];
    }
};

/// How far from a point light, in world units squared, its light stops growing as d gets smaller: as if it were a bulb
/// this size (0.1 units across the radius), so right at the light it doesn't blow up
const POINT_BULB_SQUARED: f32 = 0.01;

/// How much of `light` reaches `point` on a surface facing `normal` (toward the ray): its color, times how squarely the
/// surface faces it for a directional or point light. A point light also dims with the square of the distance d, color
/// / (d^2 + POINT_BULB_SQUARED), smoothly faded out by its cutoff (Renderer.PointCutoff) so lights can be left out past
/// it without an edge. d is in world units, `world_scale` per unit of the pass (RayMarcher mMediumScale), so an overlay
/// light, in canvas units, dims the same as one in the world
fn LightReaching(light: LightData, point: Vec3(f32), normal: Vec3(f32), world_scale: f32) Vec3(f32) {
    const color4 = Vec4(f32).FromVector(light.Color);
    const color = Vec3(f32){ .x = color4.x, .y = color4.y, .z = color4.z };
    switch (light.Kind) {
        .Ambient => return color,
        .Directional => {
            const direction = Vec4(f32).FromVector(light.Direction);
            const to_light = Vec3(f32){ .x = -direction.x, .y = -direction.y, .z = -direction.z };
            return color.MulScalar(@max(0.0, normal.Dot(to_light)));
        },
        .Point => {
            const place = Vec4(f32).FromVector(light.Position);
            const cutoff = place.w;
            const offset = Vec3(f32){ .x = place.x - point.x, .y = place.y - point.y, .z = place.z - point.z };
            const length = offset.Len();
            const distance = length * world_scale;
            if (distance >= cutoff) return .{ .x = 0, .y = 0, .z = 0 };
            //a game light lighting the HUD counts whichever way the HUD faces (LightData.FLAG_IGNORES_FACING)
            const facing = if (light.Flags & LightData.FLAG_IGNORES_FACING != 0 or length <= 0) 1.0 else @max(0.0, normal.Dot(offset.MulScalar(1.0 / length)));
            //1 near the light, falling to 0 at the cutoff: (1 - (d / cutoff)^4)^2
            const near = distance / cutoff;
            const near_squared = near * near;
            const window = (1.0 - near_squared * near_squared) * (1.0 - near_squared * near_squared);
            return color.MulScalar(facing * window / (distance * distance + POINT_BULB_SQUARED));
        },
    }
}

/// A plate is drawn on both faces, the back as a mirror image of the front: its UV is the same spot from either side.
/// Its thin sides, or a ray starting inside it, are nothing there.
fn IsFaceHit(hit: HitInfo) bool {
    if (!hit.IsHit() or hit.StartedInside) return false;
    const face = hit.Face orelse return false;
    return face == .PosZ or face == .NegZ;
}

/// The ray straight against a shape, by its kind. A kind `features` leaves out is never hit, so its code isn't compiled
fn HitShape(comptime features: Features, ray: Ray, shape: ShapeData) HitInfo {
    return switch (shape.Type) {
        .Quad => SDFFunc.rayIMQuad(ray, shape),
        .Glyph => SDFFunc.rayIMGlyph(ray, shape),
        .Merge => if (features.Merges) SDFFunc.rayIMMerge(ray, shape) else .miss,
        .Box => SDFFunc.rayIMBox(ray, shape),
        .Sphere => SDFFunc.rayIMSphere(ray, shape),
        .TaperedBox => SDFFunc.rayIMTaperedBox(ray, shape),
        .None => .miss,
    };
}

/// Whether a kind of shape is a solid, with an inside a ray goes into and comes out of, rather than a plate
fn IsSolid(shape_type: ShapeType) bool {
    return shape_type.IsSolid();
}

/// A hit a search can take on a shape, and whether it's where the ray comes out of a solid
const DrawnHit = struct {
    Hit: HitInfo,
    Exit: bool = false,

    const miss: DrawnHit = .{ .Hit = .miss };
};

/// Where a ray is drawn on a shape, if anywhere. A plate only on its faces (IsFaceHit). A solid on any face, on
/// whichever side the ray reaches first: where it goes in, or for a ray already inside it, where it comes out. `inside`
/// is a solid the segment has just gone into (SegmentStart.Inside), which counts as inside whatever the ray test says. The
/// segment's SegmentStart.Skip is the caller's to leave out, before it reads the shape at all
fn DrawnHitOn(comptime features: Features, ray: Ray, shape: ShapeData, inside: bool) DrawnHit {
    const hit = HitShape(features, ray, shape);
    if (!IsSolid(shape.Type)) return if (IsFaceHit(hit)) .{ .Hit = hit } else .miss;
    if (!hit.IsHit()) return .miss;
    if (hit.StartedInside or inside) return .{ .Hit = SolidExit(ray, shape, hit.TExit), .Exit = true };
    return .{ .Hit = hit };
}

/// The hit where a ray comes out of a solid, `t_exit` along it, its normal facing back toward the ray like any hit's.
/// No face or UV: a solid's faces aren't textured yet
fn SolidExit(ray: Ray, shape: ShapeData, t_exit: f32) HitInfo {
    const point = ray.Origin.AddVec(ray.Dir.MulScalar(t_exit));
    return .{
        .T = t_exit,
        .TExit = t_exit,
        .Normal = switch (shape.Type) {
            .Sphere => SDFFunc.exitNormalIMSphere(point, shape),
            .TaperedBox => SDFFunc.exitNormalIMTaperedBox(point, shape),
            else => SDFFunc.exitNormalIMBox(point, shape),
        },
        .StartedInside = false,
    };
}

/// Which kind of shape wins an exact tie: a quad, then a merge or a solid, then a glyph, so text on any stays on top
fn TieRank(shape_type: ShapeType) u32 {
    return switch (shape_type) {
        .Quad => 0,
        .Merge, .Box, .Sphere, .TaperedBox => 1,
        .Glyph => 2,
        .None => 3,
    };
}

/// A node's MaterialHandle when its surface color was worked out at the hit and is already in its AccumColor: a merge,
/// whose color comes from its program, not a surface shading
const OWN_COLOR: u32 = std.math.maxInt(u32);

/// Where a hit comes along a ray, which settles exact ties too: nearer first, then a quad before a glyph, then the
/// one drawn first. Draw order is each shape's SurfaceIndex, since surfaces are added in the order shapes are drawn
/// and are never reordered, where the shapes are (sorted for the BVH)
const HitOrder = struct {
    T: f32,
    Rank: u32,
    DrawOrder: u32,
    //the shape's place in the shape buffer, which isn't compared: what the search hands back
    Shape: u32,

    /// No hit: after every one, so it's never the nearest of anything
    const none: HitOrder = .{ .T = std.math.inf(f32), .Rank = std.math.maxInt(u32), .DrawOrder = std.math.maxInt(u32), .Shape = NO_SHAPE };

    fn Of(t: f32, shape: ShapeData, shape_ind: u32) HitOrder {
        return .{ .T = t, .Rank = TieRank(shape.Type), .DrawOrder = shape.SurfaceIndex, .Shape = shape_ind };
    }

    fn Before(self: HitOrder, other: HitOrder) bool {
        if (self.T != other.T) return self.T < other.T;
        if (self.Rank != other.Rank) return self.Rank < other.Rank;
        return self.DrawOrder < other.DrawOrder;
    }
};

const MAX_SKIPS: u32 = 4;

/// What one edge's march ignores: the shape the edge starts on, and any the march has come within
/// epsilon of and SurfaceAt turned down. A straight ray can't come back round to a flat plate it has
/// passed, so a turned down shape stays skipped for the rest of the segment, which also stops the march
/// sitting on it. When it's full the oldest goes, the one furthest behind the ray. Skipping is only to
/// get past things: a shape that drops out and gets touched again is just turned down again.
const SkipList = struct {
    mShapes: [MAX_SKIPS]u32,
    mNext: u32,

    fn Init(first: u32) SkipList {
        var list = SkipList{
            .mShapes = @splat(NO_SHAPE),
            .mNext = 1,
        };
        list.mShapes[0] = first;
        return list;
    }

    fn Add(self: *SkipList, shape: u32) void {
        self.mShapes[self.mNext] = shape;
        self.mNext = (self.mNext + 1) % MAX_SKIPS;
    }

    fn Contains(self: SkipList, shape: u32) bool {
        for (self.mShapes) |skipped| {
            if (skipped == shape) return true;
        }
        return false;
    }
};

const MarchData = extern struct {
    min_dist: f32,
    shape: u32,
};

/// How the direct search finds which shapes to ray test, picked when the marcher is compiled. Everything else about
/// the search is the same either way (DirectSurface, ConsiderShape), so the two differ only in NearestByBVH and
/// NearestByLinearSearch
pub const DirectSearch = enum {
    /// Walks the BVH over the direct shapes, testing only the shapes in leaves the ray reaches. What the shaders use
    BVH,
    /// Tests every direct shape. Kept as the answer key the BVH walk is tested against, and as a way to rule the
    /// tree out when hunting a rendering bug. Never compiled into the shaders
    Linear,
};

/// What kinds of work a marcher is compiled to do. A GPU reserves registers for the most demanding path in the whole
/// shader, taken or not, so a pass with none of a kind runs a variant without it and fits more pixels in flight. The
/// CPU picks the variant from the pass's own counts
pub const Features = struct {
    /// compound shapes (MergeComponent), drawn by running their programs (SDFProgram)
    Merges: bool = true,
    /// shapes found by marching, past the direct ones (mDirectCount < mShapesCount)
    Marched: bool = true,
    /// counts the work each pixel's ray does (Counters), for the shader heatmap, a debug view of where it costs most
    Heatmap: bool = false,
    /// lit shapes (ShapeData.FLAG_LIT) lit by the pass's lights (Lit)
    Lighting: bool = true,

    /// everything: what a pass needs when it has merges, marched shapes or lit shapes
    pub const full: Features = .{};
    /// only direct shapes and their masks, unlit: the editor's own UI
    pub const lean: Features = .{ .Merges = false, .Marched = false, .Lighting = false };
    /// everything, counted: draws any pass, as a heatmap of one of its Counters
    pub const heatmap: Features = .{ .Heatmap = true };
};

/// What the shader heatmap colors a pixel by: one of the counts of the work its ray did
pub const HeatMetric = enum(u32) {
    /// BVH nodes the direct search tested its ray against
    BVHNodes,
    /// direct shapes ray tested, in the leaves the search reached
    ShapeTests,
    /// hits checked for really being drawn (Accepts): masks, letters' coverage, merges' programs
    AcceptChecks,
    /// segments the ray was traced in: 1, and one more for each see-through surface it went on through
    Segments,
    /// march steps, for marched shapes
    MarchSteps,
    /// bytes of scene data read: shapes, BVH nodes and their shadings, as the code asks for them. Where the memory
    /// traffic comes from, not whether it was in cache. Mask programs aren't counted
    BytesLoaded,

    /// What the heatmap's shortcut switches to from `current`: off, then each count in turn, then off again
    pub fn Next(current: ?HeatMetric) ?HeatMetric {
        const metric = current orelse return @enumFromInt(0);
        const next = @intFromEnum(metric) + 1;
        return if (next < std.enums.values(HeatMetric).len) @enumFromInt(next) else null;
    }

    /// The count shown fully red. Fixed, so the colors mean the same numbers from one screenshot to the next
    pub fn RedAt(self: HeatMetric) u32 {
        return switch (self) {
            .BVHNodes => 64,
            .ShapeTests => 32,
            .AcceptChecks => 8,
            .Segments => 8,
            .MarchSteps => 64,
            .BytesLoaded => 4096,
        };
    }
};

/// `top` drawn over `bottom`: as much of the bottom shows as the top lets through. Neither color is multiplied by its
/// alpha, and neither is the result
pub fn Over(top: Vec4(f32), bottom: Vec4(f32)) Vec4(f32) {
    const out_a = top.w + bottom.w * (1.0 - top.w);
    if (out_a <= 0) return .{ .x = 0, .y = 0, .z = 0, .w = 0 };
    const out_rgb = top.ToVec3().MulScalar(top.w).AddVec(bottom.ToVec3().MulScalar(bottom.w * (1.0 - top.w))).DivScalar(out_a);
    return .{ .x = out_rgb.x, .y = out_rgb.y, .z = out_rgb.z, .w = out_a };
}

/// What everything in front of a point along a ray does to the color behind it (RayMarcher.Trace). In premultiplied
/// color (P, the color times its alpha, and A, the alpha), each surface and each stretch of air changes what is behind
/// it in a fixed linear way:
///   a surface of color c and alpha a:  P -> a c + (1 - a) P,  A -> a + (1 - a) A   (Over)
///   air letting Through through and scattering in Light:  P -> Through P + Light A,  A -> A
/// so any run of them is one change of the same shape, P -> Scale P + FromAlpha A + Add, A -> Keep A + AddAlpha, kept
/// here and grown at its back one surface or stretch of air at a time. Air's scattered light counts only as much as what
/// is behind it is there (A), as blending back to front gives it
pub const Blend = extern struct {
    Scale: Vec3(f32),
    FromAlpha: Vec3(f32),
    Add: Vec3(f32),
    Keep: f32,
    AddAlpha: f32,

    /// nothing in front: what is behind comes through as it is
    pub const none: Blend = .{
        .Scale = .{ .x = 1, .y = 1, .z = 1 },
        .FromAlpha = .{ .x = 0, .y = 0, .z = 0 },
        .Add = .{ .x = 0, .y = 0, .z = 0 },
        .Keep = 1,
        .AddAlpha = 0,
    };

    /// A stretch of air: how much of each color comes through it, and the light it scatters in
    pub const Medium = struct {
        Through: Vec3(f32),
        Light: Vec3(f32),
    };

    /// A surface of `color` (not multiplied by its alpha) behind everything so far
    pub fn AddSurface(self: *Blend, color: Vec4(f32)) void {
        const alpha = color.w;
        self.Add = self.Add.AddVec(self.Scale.MulVec(color.ToVec3()).AddVec(self.FromAlpha).MulScalar(alpha));
        self.AddAlpha += self.Keep * alpha;
        self.Scale = self.Scale.MulScalar(1 - alpha);
        self.FromAlpha = self.FromAlpha.MulScalar(1 - alpha);
        self.Keep *= 1 - alpha;
    }

    /// A stretch of air behind everything so far
    pub fn AddMedium(self: *Blend, medium: Medium) void {
        self.FromAlpha = self.FromAlpha.AddVec(self.Scale.MulVec(medium.Light));
        self.Scale = self.Scale.MulVec(medium.Through);
    }

    /// `background` (not multiplied by its alpha) behind everything: the color that comes out, not multiplied by its
    /// alpha either, like Over's
    pub fn Over(self: Blend, background: Vec4(f32)) Vec4(f32) {
        const alpha = self.Keep * background.w + self.AddAlpha;
        if (alpha <= 0) return .{ .x = 0, .y = 0, .z = 0, .w = 0 };
        const behind = background.ToVec3().MulScalar(background.w);
        const rgb = self.Scale.MulVec(behind).AddVec(self.FromAlpha.MulScalar(background.w)).AddVec(self.Add).DivScalar(alpha);
        return .{ .x = rgb.x, .y = rgb.y, .z = rgb.z, .w = alpha };
    }
};

/// The heatmap's color for `count` of a metric that is fully red at `red_at`: black for none, then blue, green, yellow
/// and red at a quarter, half, three quarters and all of `red_at`, and red past it. Opaque, so it hides what's below
pub fn HeatColor(count: u32, red_at: f32) Vec4(f32) {
    const stops = [_]Vec4(f32){
        .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        .{ .x = 0, .y = 0, .z = 1, .w = 1 },
        .{ .x = 0, .y = 1, .z = 0, .w = 1 },
        .{ .x = 1, .y = 1, .z = 0, .w = 1 },
        .{ .x = 1, .y = 0, .z = 0, .w = 1 },
    };
    //where between the stops, 0 to 4. Each stop picked with a constant index, as a runtime indexed array would sit in
    //a GPU's slow local memory
    const at = std.math.clamp(@as(f32, @floatFromInt(count)) / red_at, 0.0, 1.0) * 4.0;
    if (at < 1) return stops[0].Lerp(stops[1], at);
    if (at < 2) return stops[1].Lerp(stops[2], at - 1);
    if (at < 3) return stops[2].Lerp(stops[3], at - 2);
    return stops[3].Lerp(stops[4], at - 3);
}

/// How much of the picture shows under the heatmap's colors
pub const HEAT_PICTURE_SHARE: f32 = 0.4;

/// The heatmap as it's drawn: its color over the picture dimmed underneath, so what each spot belongs to can still be
/// seen and read, the editor's own menus included (where it's turned off). Where nothing is counted it's only the dimmed
/// picture, never solid black
pub fn HeatOver(heat: Vec4(f32), picture: Vec4(f32)) Vec4(f32) {
    const rgb = heat.ToVec3().MulScalar(1.0 - HEAT_PICTURE_SHARE).AddVec(picture.ToVec3().MulScalar(picture.w * HEAT_PICTURE_SHARE));
    return .{ .x = rgb.x, .y = rgb.y, .z = rgb.z, .w = 1 };
}

/// The work one pixel's ray did, counted by a marcher compiled with Features.Heatmap. Every other variant keeps it at 0
/// and never writes it, so the shader compiler drops it
pub const Counters = extern struct {
    BVHNodes: u32 = 0,
    ShapeTests: u32 = 0,
    AcceptChecks: u32 = 0,
    Segments: u32 = 0,
    MarchSteps: u32 = 0,
    BytesLoaded: u32 = 0,

    pub fn Of(self: Counters, metric: HeatMetric) u32 {
        return self.OfIndex(@intFromEnum(metric));
    }

    /// Of, for a metric given as its number, the way the shader gets it in its push constants. 0 for one that isn't
    pub fn OfIndex(self: Counters, metric: u32) u32 {
        return switch (metric) {
            @intFromEnum(HeatMetric.BVHNodes) => self.BVHNodes,
            @intFromEnum(HeatMetric.ShapeTests) => self.ShapeTests,
            @intFromEnum(HeatMetric.AcceptChecks) => self.AcceptChecks,
            @intFromEnum(HeatMetric.Segments) => self.Segments,
            @intFromEnum(HeatMetric.MarchSteps) => self.MarchSteps,
            @intFromEnum(HeatMetric.BytesLoaded) => self.BytesLoaded,
            else => 0,
        };
    }
};

/// How far a BVH node's box can reach past what it was built around and still count, as a share of the distance
/// along the ray (at least 1 unit's worth). A box is worked out on the CPU from a shape's axes and a hit on the GPU
/// in the shape's own space, so for a plate facing the ray the box's face and the plate's are the same distance away
/// up to rounding. Without this a box could round to just past a hit it holds and be pruned, losing an exact tie.
/// A few float steps, no more: UI layers sit Widgets.DEPTH_STEP apart, about a thousandth of a world unit on an
/// overlay canvas 100 units out, and any more than this hid that gap, so nothing behind a menu was ever pruned
const BVH_BOX_SLACK: f32 = 4.0 * std.math.floatEps(f32);

/// A solid cutout's texture alpha at or below which a hit is in a hole (SDFRayMarcher's CutoutCovers): halfway, so the
/// texture's filtering between a hole and the solid pixels beside it cuts the edge through the middle
pub const CUTOUT_ALPHA: f32 = 0.5;
/// A see-through cutout's: only where the texture is all but clear, so its part see-through pixels still blend
pub const HOLE_ALPHA: f32 = 1.0 / 512.0;
/// The least a face is taken to face the camera (the cosine between it and the ray) when working out how much of it a
/// pixel covers (PixelWorld): a face seen edge on would have one pixel cover all of it
const MIN_FACING: f32 = 0.05;

pub fn RayMarcher(comptime shapes_type: type, comptime shape_surfaces_type: type, comptime bvh_nodes_type: type, comptime masks_type: type, comptime instrs_type: type, comptime parts_type: type, comptime surf_shading_type: type, comptime med_shading_type: type, comptime lights_type: type, comptime textures_array_type: type, comptime direct_search: DirectSearch, comptime features: Features) type {
    return extern struct {
        const Self = @This();

        mDefaultColor: Vec4(f32),
        /// every shape a ray looks for, every kind in one buffer (ShapeData), and what only a hit one needs
        /// (ShapeSurface), by each shape's SurfaceIndex
        mShapes: shapes_type,
        mShapeSurfaces: shape_surfaces_type,
        mShapesCount: usize,
        /// the shapes are sorted direct first (ShapeSort): [0, mDirectCount) are found with a ray test straight
        /// against each, the rest by marching
        mDirectCount: usize,
        /// the BVH over the direct shapes (Core/BVH.zig), its leaves' items their place in mShapes. The root's Skip is
        /// the node count, and there are no nodes when mDirectCount is 0
        mBVHNodes: bvh_nodes_type,
        /// the masks shapes are cut by, by their MaskIndex, and the programs of the masks' shapes (SDFProgram)
        mMasks: masks_type,
        mInstrs: instrs_type,
        mParts: parts_type,
        mSurfShading: surf_shading_type,
        mMedShading: med_shading_type,
        /// where the pass's lights (LightData, in its units) are read from: anything with Get(index), a LightList on
        /// the CPU. The shaders read their uniform straight from the global each time, since a pointer to a uniform
        /// can't be kept in the marcher the way the storage buffers' are. And how many there are: none for a marcher
        /// that is never handed any
        mLights: lights_type = undefined,
        mLightCount: u32 = 0,
        mPerspectiveFar: f32,
        /// world units per unit of distance along the rays (SDFPushConstants.mMediumScale): what a segment's length is
        /// turned into before the medium it goes through thins its color, so the overlay pass, in canvas units, is
        /// thinned the same as in world space
        mMediumScale: f32 = 1.0,
        /// where the camera is (SDFPushConstants.mPosition), and how wide one of its pixels is a unit of distance away
        /// (the size of mRayScale), both in the pass's units: a solid's edge band is given in pixels, and is that many
        /// pixels wide wherever along it the ray hits, near or far
        mCameraPosition: Vec3(f32) = .{ .x = 0, .y = 0, .z = 0 },
        mPixelSpread: f32 = 0,
        /// the work this pixel's ray did, counted only by the heatmap variant (Features.Heatmap)
        mCounters: Counters = .{},

        /// Counts one more of `counter` for the heatmap. Nothing at all in a variant without it
        inline fn Count(self: *Self, comptime counter: std.meta.FieldEnum(Counters)) void {
            self.CountBy(counter, 1);
        }
        /// Count, by `amount`
        inline fn CountBy(self: *Self, comptime counter: std.meta.FieldEnum(Counters), comptime amount: u32) void {
            if (features.Heatmap) @field(self.mCounters, @tagName(counter)) += amount;
        }
        /// Counts a read of a `T` of scene data (Counters.BytesLoaded)
        inline fn Loaded(self: *Self, comptime T: type) void {
            self.CountBy(.BytesLoaded, @sizeOf(T));
        }
        /// What Accepts reads for a shape past the shape itself: a glyph's atlas entry, a cutout quad's surface shading
        inline fn LoadedForAccept(self: *Self, shape: ShapeData) void {
            if (features.Heatmap) {
                if (shape.Type == .Glyph or (shape.Type == .Quad and shape.Flags & ShapeData.FLAG_CUTOUT != 0)) {
                    self.Loaded(ShapeSurface);
                    self.Loaded(SurfShading);
                }
            }
        }
        /// What Shade reads: the shape, its surface and its shading
        inline fn LoadedForShade(self: *Self) void {
            self.Loaded(ShapeData);
            self.Loaded(ShapeSurface);
            self.Loaded(SurfShading);
        }


        /// The color `ray` comes out with: its nearest drawn surface, and through each see-through one whatever is behind
        /// it, front to back, in up to MAX_SEGMENTS segments, with the background behind the last. Each segment goes
        /// through the air (Medium), which thins what is behind it and adds the light it scatters in.
        ///
        /// Blended as it goes, keeping nothing of the surfaces already passed: everything in front so far is one Blend,
        /// which each new surface and stretch of air is added to the back of, and the background finally goes through.
        /// The same color as blending each surface Over what is behind it, back to front
        pub fn Trace(self: *Self, ray: Ray, sample_sampler: anytype, textures_array: textures_array_type) Vec4(f32) {
            if (features.Heatmap) self.mCounters = .{};
            var state = RayState.Begin(ray);
            while (self.Step(&state, sample_sampler, textures_array)) {}
            return self.Finish(state);
        }

        /// Traces `state`'s next segment and adds it: the surface it ends on, or for none the air out to the far
        /// distance. True when the ray goes on, with `state` moved on to its next segment. Kernel A's, and Trace's
        pub fn Step(self: *Self, state: *RayState, sample_sampler: anytype, textures_array: textures_array_type) bool {
            const surface = self.FindSurface(state.*, sample_sampler, textures_array);
            if (!surface.Found) {
                self.AddMiss(state);
                return false;
            }
            return self.ColorSurface(state, surface, sample_sampler, textures_array);
        }

        /// The surface `state`'s next segment ends on, if any: the direct shapes first, then the marched ones only as
        /// far as that hit, since nothing behind it can show. With no marched shapes, every pixel skips the march
        /// together. Only finds it: ColorSurface (or AddMiss, for none) is what adds it to the ray
        pub fn FindSurface(self: *Self, state: RayState, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            self.Count(.Segments);
            var surface = self.DirectSurface(state.Ray, state.Start, sample_sampler, textures_array);
            if (features.Marched and self.mDirectCount < self.mShapesCount) {
                const limit = if (surface.Found) surface.T else self.mPerspectiveFar;
                const marched = self.MarchedSurface(state.Ray, state.Start.Skip, limit, sample_sampler, textures_array);
                if (marched.Found and marched.T < limit) surface = marched;
            }
            return surface;
        }

        /// Adds the surface `state`'s segment ended on (FindSurface), and the air up to it, behind everything in front.
        /// True when the ray goes on through it, with `state` moved on to the segment past it: only for a surface
        /// flagged see-through that really is, while a segment is left. Through a solid's near side the ray is inside
        /// it and still has its far side to hit; past a plate or out of a solid's far side, it's done with that shape
        pub fn ColorSurface(self: *Self, state: *RayState, surface: SurfaceHit, sample_sampler: anytype, textures_array: textures_array_type) bool {
            const shading_flags = self.mShapes[surface.Shape].Flags;
            self.Loaded(u32);

            //grown in a copy of its own: a shader can only pass a whole variable's pointer to a function (AddMedium's
            //self), not one to a field of another
            var front = state.Front;
            front.AddMedium(self.Medium(surface.T));
            var color = self.Lit(state.Ray, surface, shading_flags, self.SurfaceColor(surface, sample_sampler, textures_array));
            //a cutout that isn't see-through is solid wherever its hit test took it: any alpha left is only the texture's
            //filtering blending a hole into its edge
            if (shading_flags & (ShapeData.FLAG_CUTOUT | ShapeData.FLAG_TRANSPARENT) == ShapeData.FLAG_CUTOUT) color.w = 1;
            front.AddSurface(color);
            state.Front = front;

            if (shading_flags & ShapeData.FLAG_TRANSPARENT == 0 or color.w >= 1.0 or state.Segment >= MAX_SEGMENTS) return false;
            const went_in = IsSolid(surface.Type) and !surface.Exit;
            state.Start = .{ .Skip = if (went_in) NO_SHAPE else surface.Shape, .Inside = if (went_in) surface.Shape else NO_SHAPE };
            state.Ray.Origin = state.Ray.Origin.AddVec(state.Ray.Dir.MulScalar(surface.T));
            state.Segment += 1;
            return true;
        }

        /// For a segment that ends on nothing (FindSurface): the air all the way out to the far distance, behind
        /// everything in front. The ray is done
        pub fn AddMiss(self: *Self, state: *RayState) void {
            //a copy of its own, as in ColorSurface
            var front = state.Front;
            front.AddMedium(self.Medium(self.mPerspectiveFar));
            state.Front = front;
        }

        /// The color a ray that is done comes out with: everything in front of it over the background
        pub fn Finish(self: *const Self, state: RayState) Vec4(f32) {
            return state.Front.Over(self.mDefaultColor);
        }

        /// The nearest surface a ray draws among the direct shapes, found by a ray test straight against each candidate
        /// (picked by `direct_search`). A candidate is only taken as the nearest once it's checked to really be drawn
        /// (Accepts), so one cut off by its masks or in a gap in a letter is passed over within the same search and the
        /// ray goes on to whatever is behind it, without ever searching again
        fn DirectSurface(self: *Self, ray: Ray, start: SegmentStart, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            if (self.mDirectCount == 0) return .none;
            const nearest = switch (direct_search) {
                .BVH => self.NearestByBVH(ray, start, sample_sampler, textures_array),
                .Linear => self.NearestByLinearSearch(ray, start, sample_sampler, textures_array),
            };
            if (nearest.Order.Shape == NO_SHAPE) return .none;
            self.LoadedForShade();
            var surface = self.Shade(ray, nearest.Order.Shape, nearest.Hit, sample_sampler, textures_array);
            surface.Exit = nearest.Exit;
            return surface;
        }

        /// The nearest drawn direct hit a search has found so far, and the hit itself for Shade
        const Candidate = struct {
            Order: HitOrder,
            Hit: HitInfo,
            //the hit is where the ray comes out of a solid (DrawnHit)
            Exit: bool = false,
        };

        /// Nothing found yet: anything nearer than the far distance beats it
        fn NoCandidate(self: *const Self) Candidate {
            return .{
                .Order = .{ .T = self.mPerspectiveFar, .Rank = std.math.maxInt(u32), .DrawOrder = std.math.maxInt(u32), .Shape = NO_SHAPE },
                .Hit = .miss,
            };
        }

        /// Ray tests one direct shape, and makes it the nearest if a face of it is hit before the nearest so far and it is
        /// really drawn there. Only a hit that would win is checked, so a shape the search has already beaten never
        /// pays for its masks or its letter. All a search does with a shape, whichever way it found it
        fn ConsiderShape(self: *Self, ray: Ray, shape_ind: u32, start: SegmentStart, nearest: *Candidate, sample_sampler: anytype, textures_array: textures_array_type) void {
            if (shape_ind == start.Skip) return;
            const shape: ShapeData = self.mShapes[shape_ind];
            self.Count(.ShapeTests);
            self.Loaded(ShapeData);
            const drawn = DrawnHitOn(features, ray, shape, shape_ind == start.Inside);
            if (!drawn.Hit.IsHit()) return;
            const order = HitOrder.Of(drawn.Hit.T, shape, shape_ind);
            if (!order.Before(nearest.Order)) return;
            self.Count(.AcceptChecks);
            self.LoadedForAccept(shape);
            if (self.Accepts(ray, shape, drawn.Hit, sample_sampler, textures_array)) nearest.* = .{ .Order = order, .Hit = drawn.Hit, .Exit = drawn.Exit };
        }

        /// The shapes of one BVH leaf, checked nearest first: each is ray tested, then the ones that beat the nearest so
        /// far are checked (Accepts) in order along the ray, stopping at the first that's really drawn, since every one
        /// after it is further away. Whatever order the leaf holds them in, a stack of shapes facing the ray costs one
        /// check, not one per shape that was nearest for a moment. Every loop over the leaf is unrolled, so each slot is
        /// read with a constant index and stays in a register: a runtime indexed array would sit in slow local memory
        fn ConsiderLeaf(self: *Self, ray: Ray, leaf: BVHNode, start: SegmentStart, nearest: *Candidate, sample_sampler: anytype, textures_array: textures_array_type) void {
            const first = leaf.FirstItem();
            const count = leaf.ItemCount();

            //where along the ray each slot's shape is hit, none for one that's missed, skipped or can't win
            var orders: [BVH.MAX_LEAF_ITEMS]HitOrder = undefined;
            inline for (&orders, 0..) |*order, slot| {
                order.* = .none;
                const shape_ind: u32 = first + @as(u32, slot);
                if (slot < count and shape_ind != start.Skip) {
                    const shape: ShapeData = self.mShapes[shape_ind];
                    self.Count(.ShapeTests);
                    self.Loaded(ShapeData);
                    const drawn = DrawnHitOn(features, ray, shape, shape_ind == start.Inside);
                    if (drawn.Hit.IsHit()) {
                        const hit_order = HitOrder.Of(drawn.Hit.T, shape, shape_ind);
                        if (hit_order.Before(nearest.Order)) order.* = hit_order;
                    }
                }
            }

            //the nearest left each time, until one is drawn or none is left
            var picks: u32 = 0;
            while (picks < count) : (picks += 1) {
                var best: HitOrder = .none;
                inline for (orders) |order| {
                    if (order.Before(best)) best = order;
                }
                if (best.Shape == NO_SHAPE) return;

                //its hit again, rather than keeping every slot's whole hit in registers for the one or two checked
                const shape: ShapeData = self.mShapes[best.Shape];
                const drawn = DrawnHitOn(features, ray, shape, best.Shape == start.Inside);
                self.Count(.AcceptChecks);
                self.Loaded(ShapeData);
                self.LoadedForAccept(shape);
                if (self.Accepts(ray, shape, drawn.Hit, sample_sampler, textures_array)) {
                    nearest.* = .{ .Order = best, .Hit = drawn.Hit, .Exit = drawn.Exit };
                    return;
                }
                inline for (&orders) |*order| {
                    if (order.Shape == best.Shape) order.* = .none;
                }
            }
        }

        //==================================the two direct searches (DirectSearch)==================================

        /// DirectSearch.BVH: walks the tree over the direct shapes (Core/BVH.zig) into the nearer child first, considering
        /// the shapes of every leaf it reaches. The farther child waits its turn, and by then a hit found in the nearer
        /// one usually starts before its box does, so it's passed over without going in: a menu in front of a panel is
        /// searched first, and everything behind it skipped. Each inner node has its left child right after it and its
        /// right one in its Info. A leaf's shapes are a run of mShapes, since the tree was built over them in that order.
        /// A text's letters are a branch like any other, its letter tree hung under the leaf that holds the text
        /// (BVH.GraftTrees)
        fn NearestByBVH(self: *Self, ray: Ray, start: SegmentStart, sample_sampler: anytype, textures_array: textures_array_type) Candidate {
            var nearest = self.NoCandidate();
            const inv_dir = Vec3(f32).FromVector(@as(Vec3(f32).VectorT, @splat(1.0)) / ray.Dir.ToVector());
            //the farther children still to come back to, the next on top: at most one per level (BVH.MAX_GRAFTED_DEPTH)
            var waiting: [BVH.MAX_GRAFTED_DEPTH]u32 = undefined;
            var waiting_count: u32 = 0;

            self.Count(.BVHNodes);
            self.Loaded(BVHNode);
            if (NodeEnter(ray, inv_dir, self.mBVHNodes[0], nearest.Order) == null) return nearest;
            var node_ind: u32 = 0;
            while (true) {
                const node: BVHNode = self.mBVHNodes[node_ind];
                self.Loaded(BVHNode);
                if (node.IsLeaf()) {
                    self.ConsiderLeaf(ray, node, start, &nearest, sample_sampler, textures_array);
                } else {
                    const left_ind = node_ind + 1;
                    const right_ind = node.RightChild();
                    self.Count(.BVHNodes);
                    self.Loaded(BVHNode);
                    const left_enter = NodeEnter(ray, inv_dir, self.mBVHNodes[left_ind], nearest.Order);
                    self.Count(.BVHNodes);
                    self.Loaded(BVHNode);
                    const right_enter = NodeEnter(ray, inv_dir, self.mBVHNodes[right_ind], nearest.Order);
                    if (left_enter) |left| {
                        if (right_enter) |right| {
                            //both: into the one the ray reaches first, the other waits
                            const left_first = left <= right;
                            waiting[waiting_count] = if (left_first) right_ind else left_ind;
                            waiting_count += 1;
                            node_ind = if (left_first) left_ind else right_ind;
                        } else node_ind = left_ind;
                        continue;
                    }
                    if (right_enter != null) {
                        node_ind = right_ind;
                        continue;
                    }
                }

                //back to the last waiting child whose box still starts before the nearest hit, or done
                while (waiting_count > 0) {
                    waiting_count -= 1;
                    const next = waiting[waiting_count];
                    self.Count(.BVHNodes);
                    self.Loaded(BVHNode);
                    if (NodeEnter(ray, inv_dir, self.mBVHNodes[next], nearest.Order) != null) {
                        node_ind = next;
                        break;
                    }
                } else return nearest;
            }
        }

        /// DirectSearch.Linear: considers every direct shape, the BVH walk's answer key
        fn NearestByLinearSearch(self: *Self, ray: Ray, start: SegmentStart, sample_sampler: anytype, textures_array: textures_array_type) Candidate {
            var nearest = self.NoCandidate();
            for (0..self.mDirectCount) |shape_ind| {
                self.ConsiderShape(ray, @intCast(shape_ind), start, &nearest, sample_sampler, textures_array);
            }
            return nearest;
        }

        /// How far along the ray a BVH walk reaches `node`'s box, null when it doesn't go in: the node holds nothing to
        /// draw, the ray misses its box or only meets it behind its origin, or the box starts past the nearest hit so
        /// far, so it can't hold anything nearer. Let off by BVH_BOX_SLACK, and an exact equal is kept, so a tie at the
        /// same distance still gets looked at
        fn NodeEnter(ray: Ray, inv_dir: Vec3(f32), node: BVHNode, nearest: HitOrder) ?f32 {
            if (node.ItemMask() & BVH.Mask.RENDER == 0) return null;
            const bounds = node.Bounds();
            const span = RayIntersect.RayAabb(ray.Origin, inv_dir, bounds.Min, bounds.Max) orelse return null;
            const slack = BVH_BOX_SLACK * @max(1.0, @abs(nearest.T));
            return if (span.Enter <= nearest.T + slack) span.Enter else null;
        }

        /// The nearest surface a ray draws among the marched shapes, stepping along it no further than `limit`. Each
        /// shape the march gets within epsilon of is checked against the shape itself, and one turned down is skipped
        /// for the rest of the segment (SkipList)
        fn MarchedSurface(self: *Self, ray: Ray, skip_shape: u32, limit: f32, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            var skips = SkipList.Init(skip_shape);
            var dist_origin: f32 = 0;

            var i: u32 = 0;
            while (i < MAX_STEPS and dist_origin < limit) : (i += 1) {
                self.Count(.MarchSteps);
                //every marched shape, read for its distance
                if (features.Heatmap) self.mCounters.BytesLoaded += @intCast((self.mShapesCount - self.mDirectCount) * @sizeOf(ShapeData));
                const point = ray.Origin.AddVec(ray.Dir.MulScalar(dist_origin));
                const march_data = self.NextSurface(point, skips);
                if (march_data.min_dist > SurfaceEpsilon(dist_origin)) {
                    dist_origin += march_data.min_dist;
                    continue;
                }

                //close enough to count, so ask the shape itself where exactly the ray meets it. only
                //a plate's faces are drawn, and a glyph only where the letter covers it: at its thin
                //sides or a gap in the letter the ray goes on to whatever is behind
                self.Count(.AcceptChecks);
                self.Loaded(ShapeData);
                if (features.Heatmap) self.LoadedForAccept(self.mShapes[march_data.shape]);
                const surface = self.SurfaceAt(ray, march_data.shape, sample_sampler, textures_array);
                if (features.Heatmap) {
                    if (surface.Found) self.LoadedForShade();
                }
                if (surface.Found) return surface;
                skips.Add(march_data.shape);
            }
            return .none;
        }

        /// The nearest marched shape to `point`, cut by its masks
        fn NextSurface(self: *const Self, point: Vec3(f32), skips: SkipList) MarchData {
            var data = MarchData{ .min_dist = self.mPerspectiveFar, .shape = NO_SHAPE };
            var nearest_rank: u32 = std.math.maxInt(u32);
            var nearest_draw_order: u32 = std.math.maxInt(u32);

            for (self.mDirectCount..self.mShapesCount) |i| {
                const shape_ind: u32 = @intCast(i);
                if (skips.Contains(shape_ind)) continue;
                const shape: ShapeData = self.mShapes[i];
                const shape_dist = switch (shape.Type) {
                    .Quad => SDFFunc.sdIMQuad(point, shape),
                    .Glyph => SDFFunc.sdIMGlyph(point, shape),
                    .Merge => SDFProgram.sdIMMerge(point, shape, self.mInstrs, self.mParts),
                    //solids are only ever direct: marching into and out of one would need the march to know when
                    //it's inside, which nothing needs yet
                    .Box, .Sphere, .TaperedBox, .None => continue,
                };
                const dist = SDFProgram.Masked(self.mMasks, self.mInstrs, self.mParts, shape.MaskIndex, shape_dist, point);
                //an exact tie goes the way HitOrder settles one: a quad before a glyph, then the one drawn first
                const rank = TieRank(shape.Type);
                const wins_tie = dist == data.min_dist and
                    (rank < nearest_rank or (rank == nearest_rank and shape.SurfaceIndex < nearest_draw_order));
                if (dist < data.min_dist or wins_tie) {
                    data.min_dist = dist;
                    data.shape = shape_ind;
                    nearest_rank = rank;
                    nearest_draw_order = shape.SurfaceIndex;
                }
            }
            return data;
        }

        /// Whether a hit on a shape is kept by its masks. One cut off isn't drawn, and the ray goes on to whatever is
        /// behind, the same as through a gap in a letter
        fn InMasks(self: *const Self, point: Vec3(f32), mask_ind: u32) bool {
            return SDFProgram.InMasks(self.mMasks, self.mInstrs, self.mParts, mask_ind, point);
        }

        /// Where the ray meets shape `shape_ind`, if it does in a way that's drawn: a face of a plate, and for
        /// a glyph, only where the letter covers it. Neither where its masks cut it off
        fn SurfaceAt(self: *const Self, ray: Ray, shape_ind: u32, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            return self.SurfaceFromHit(ray, shape_ind, HitShape(features, ray, self.mShapes[shape_ind]), sample_sampler, textures_array);
        }

        /// SurfaceAt for a hit already found against the shape (HitShape), so the march doesn't test the ray against it
        /// twice: checked, then shaded
        fn SurfaceFromHit(self: *const Self, ray: Ray, shape_ind: u32, hit: HitInfo, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            if (!IsFaceHit(hit)) return .none;
            if (!self.Accepts(ray, self.mShapes[shape_ind], hit, sample_sampler, textures_array)) return .none;
            return self.Shade(ray, shape_ind, hit, sample_sampler, textures_array);
        }

        /// Whether a face hit on a shape is really drawn there: inside its masks, and for a glyph where its letter
        /// covers it, for a merge where its program says it is, for a cutout quad off its texture's holes. Nothing
        /// colored: what a search checks for every hit that would be its nearest. One turned down lets the ray go on to
        /// whatever is behind it
        fn Accepts(self: *const Self, ray: Ray, shape: ShapeData, hit: HitInfo, sample_sampler: anytype, textures_array: textures_array_type) bool {
            const hit_point = ray.Origin.AddVec(ray.Dir.MulScalar(hit.T));
            if (!self.InMasks(hit_point, shape.MaskIndex)) return false;
            return switch (shape.Type) {
                .Quad => shape.Flags & ShapeData.FLAG_CUTOUT == 0 or self.CutoutCovers(ray, hit_point, shape, hit, sample_sampler, textures_array),
                .Box, .Sphere, .TaperedBox => true,
                //the coverage test needs where in the glyph's box the hit is, against its letter's atlas entry
                .Glyph => SDFFunc.GetMSD(hit.UV, self.mSurfShading[self.mShapeSurfaces[shape.SurfaceIndex].AtlasHandle], textures_array, sample_sampler) >= 0.5,
                //the box only says where it could be: the program says whether it is there. Left out of a variant
                //without merges (Features), along with all it calls
                .Merge => features.Merges and SDFProgram.Eval(self.mInstrs, self.mParts, SDFProgram.MergeRange(shape), hit_point, SDFProgram.NoColor{}, {}, {}).D <= 0,
                .None => false,
            };
        }

        /// Whether a hit on a cutout quad (ShapeData.FLAG_CUTOUT) is off its texture's holes: its texture's alpha there
        /// at least CUTOUT_ALPHA, or for one also see-through anything above HOLE_ALPHA, so its soft edges still blend.
        /// Its border band is a solid color, drawn over the holes. Read the way Shade reads the color (QuadTextureUV), so
        /// a pixel art cutout's outline follows its texels
        fn CutoutCovers(self: *const Self, ray: Ray, hit_point: Vec3(f32), shape: ShapeData, hit: HitInfo, sample_sampler: anytype, textures_array: textures_array_type) bool {
            const surface = self.mShapeSurfaces[shape.SurfaceIndex];
            if (SDFFunc.InIMQuadBorder(hit_point, shape, surface.BorderWidth)) return true;
            const shading = self.mSurfShading[surface.ShadingHandle];
            const texture_uv = self.QuadTextureUV(ray, hit_point, shape, hit, shading);
            const cutoff: f32 = if (shape.Flags & ShapeData.FLAG_TRANSPARENT != 0) HOLE_ALPHA else CUTOUT_ALPHA;
            return SampleTexture(texture_uv, sample_sampler, textures_array).w > cutoff;
        }

        /// The surface a hit Accepts took is shaded with: which shading, and where on its texture
        fn Shade(self: *const Self, ray: Ray, shape_ind: u32, hit: HitInfo, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            const shape: ShapeData = self.mShapes[shape_ind];
            const surface: ShapeSurface = self.mShapeSurfaces[shape.SurfaceIndex];
            switch (shape.Type) {
                .Quad => {
                    //the band around the edge is the border's solid color, the rest is the quad's own surface
                    if (SDFFunc.InIMQuadBorder(ray.Origin.AddVec(ray.Dir.MulScalar(hit.T)), shape, surface.BorderWidth)) {
                        return .{
                            .Found = true,
                            .Shape = shape_ind,
                            .Type = shape.Type,
                            .T = hit.T,
                            .Normal = hit.Normal,
                            .TextureUV = SDFFunc.UNTEXTURED_UV,
                            .ShadingHandle = surface.BorderShadingHandle,
                        };
                    }

                    const texture_shading_data = self.mSurfShading[surface.ShadingHandle];
                    return .{
                        .Found = true,
                        .Shape = shape_ind,
                        .Type = shape.Type,
                        .T = hit.T,
                        .Normal = hit.Normal,
                        .TextureUV = self.QuadTextureUV(ray, ray.Origin.AddVec(ray.Dir.MulScalar(hit.T)), shape, hit, texture_shading_data),
                        .ShadingHandle = surface.ShadingHandle,
                    };
                },
                .Glyph => {
                    //the atlas only says where the letter is, and is shared by every glyph of that letter. What it is
                    //painted with, the text's color and texture, is the glyph's own surface. Its UV is a spot in that
                    //texture's texture manager slot, a different thing from where in the glyph's box the hit is
                    const fill_handle = surface.ShadingHandle;
                    const texture_shading_data = self.mSurfShading[fill_handle];
                    return .{
                        .Found = true,
                        .Shape = shape_ind,
                        .Type = shape.Type,
                        .T = hit.T,
                        .Normal = hit.Normal,
                        .TextureUV = SDFFunc.TextureUV(
                            texture_shading_data.Texturehandle,
                            FilterUV(texture_shading_data, hit.UV, .{ .x = 1, .y = 1 }, ShapeHalfSize(shape), self.PixelWorld(ray, hit)),
                            texture_shading_data.TextureWidth,
                            texture_shading_data.TextureHeight,
                        ),
                        .ShadingHandle = fill_handle,
                    };
                },
                //left out of a variant without merges (Features), along with all it calls
                .Merge => return if (features.Merges) self.ShadeMerge(ray, shape_ind, shape, surface, hit, sample_sampler, textures_array) else .none,
                //its surface's color, untextured: a solid's faces have no UVs yet, only the face a box is entered by.
                //The band along a box's edges, or round a sphere's outline, is the border's. Its BorderWidth is in
                //pixels, so how wide it is here is how big a pixel is at the hit's distance from the camera: the
                //same on screen along all of a long shape, and on its far side through a see-through one
                .Box, .Sphere, .TaperedBox => {
                    const hit_point = ray.Origin.AddVec(ray.Dir.MulScalar(hit.T));
                    const band_width = surface.BorderWidth * self.mPixelSpread * hit_point.SubVec(self.mCameraPosition).Len();
                    const in_band = switch (shape.Type) {
                        .Sphere => SDFFunc.InIMSphereRim(ray, shape, band_width),
                        .TaperedBox => SDFFunc.InIMTaperedBoxEdge(hit_point, shape, band_width),
                        else => SDFFunc.InIMBoxEdge(hit_point, shape, band_width),
                    };
                    return .{
                        .Found = true,
                        .Shape = shape_ind,
                        .Type = shape.Type,
                        .T = hit.T,
                        .Normal = hit.Normal,
                        .TextureUV = SDFFunc.UNTEXTURED_UV,
                        .ShadingHandle = if (in_band) surface.BorderShadingHandle else surface.ShadingHandle,
                    };
                },
                .None => return .none,
            }
        }

        /// Shade for a merge: its program run again, this time with each part's color, to color the hit
        fn ShadeMerge(self: *const Self, ray: Ray, shape_ind: u32, shape: ShapeData, surface: ShapeSurface, hit: HitInfo, sample_sampler: anytype, textures_array: textures_array_type) SurfaceHit {
            const hit_point = ray.Origin.AddVec(ray.Dir.MulScalar(hit.T));
            const colorer = PartShader(sample_sampler){ .PixelWorld = self.PixelWorld(ray, hit) };
            const value = SDFProgram.Eval(self.mInstrs, self.mParts, SDFProgram.MergeRange(shape), hit_point, colorer, self.mSurfShading, textures_array);

            //the band around the whole merged outline is the border's solid color
            if (surface.BorderWidth > 0 and value.D > -surface.BorderWidth) {
                return .{
                    .Found = true,
                    .Shape = shape_ind,
                    .Type = shape.Type,
                    .T = hit.T,
                    .Normal = hit.Normal,
                    .TextureUV = SDFFunc.UNTEXTURED_UV,
                    .ShadingHandle = surface.BorderShadingHandle,
                };
            }
            return .{
                .Found = true,
                .Shape = shape_ind,
                .Type = shape.Type,
                .T = hit.T,
                .Normal = hit.Normal,
                .TextureUV = SDFFunc.UNTEXTURED_UV,
                .ShadingHandle = OWN_COLOR,
                .Color = value.Color,
            };
        }

        /// The colorer a merge's hit is shaded with (SDFProgram.Eval), given the surface shadings and the textures: each
        /// part painted at the hit the way a quad's surface is, its texture at its own UV tinted by its color. `PixelWorld`
        /// is the merge hit's (PixelWorld), shared by every part
        fn PartShader(comptime sample_sampler: anytype) type {
            return struct {
                PixelWorld: f32,

                pub fn Color(self: @This(), _: u32, part: SDFProgram.Part, point: Vec3(f32), shadings: surf_shading_type, textures: textures_array_type) Vec4(f32) {
                    const shading = shadings[part.Shading];
                    const part_uv = FilterUV(shading, SDFProgram.PartUV(part, point), .{ .x = 1, .y = 1 }, .FromVector(part.Size), self.PixelWorld);
                    const texture_uv = SDFFunc.TextureUV(shading.Texturehandle, part_uv, shading.TextureWidth, shading.TextureHeight);
                    return Vec4(f32).FromVector(shading.Color).MulVec(SampleTexture(texture_uv, sample_sampler, textures));
                }
            };
        }

        /// Where on its texture a hit on a quad's face reads: its face UV into the part of the texture its shading shows
        /// (SurfaceUV), as that shading's Filter reads it
        fn QuadTextureUV(self: *const Self, ray: Ray, hit_point: Vec3(f32), shape: ShapeData, hit: HitInfo, shading: SurfShading) Vec3(f32) {
            const uv0 = Vec2(f32).FromArray(shading.TextureUV0);
            const uv_span = Vec2(f32).FromArray(shading.TextureUV1).SubVec(uv0);
            const pixel_world = self.PixelWorldAt(ray, hit_point, hit.Normal);
            const local_uv = FilterUV(shading, SDFFunc.SurfaceUV(shading, hit.UV), uv_span, ShapeHalfSize(shape), pixel_world);
            return SDFFunc.TextureUV(shading.Texturehandle, local_uv, shading.TextureWidth, shading.TextureHeight);
        }

        /// How wide one screen pixel is, in the pass's units, on the face `ray` hit: wider the further the hit is from
        /// the camera, and wider again the more the face is turned away from it, since the pixel then lies across more
        /// of it
        fn PixelWorld(self: *const Self, ray: Ray, hit: HitInfo) f32 {
            return self.PixelWorldAt(ray, ray.Origin.AddVec(ray.Dir.MulScalar(hit.T)), hit.Normal);
        }

        /// PixelWorld for a hit already worked out
        fn PixelWorldAt(self: *const Self, ray: Ray, hit_point: Vec3(f32), normal: Vec3(f32)) f32 {
            const facing = @max(@abs(ray.Dir.Dot(normal)), MIN_FACING);
            return self.mPixelSpread * hit_point.SubVec(self.mCameraPosition).Len() / facing;
        }

        /// `local_uv` (0 to 1 across the texture) as `shading` reads its texture: as it is for Smooth, moved to show
        /// whole texels for Pixel (SDFFunc.PixelUV), on a face `face_half_size` from its center to its edges that shows
        /// `uv_span` of the texture, where a screen pixel is `pixel_world` wide
        fn FilterUV(shading: SurfShading, local_uv: Vec2(f32), uv_span: Vec2(f32), face_half_size: Vec2(f32), pixel_world: f32) Vec2(f32) {
            if (shading.Filter != .Pixel) return local_uv;
            const pixels_per_texel = SDFFunc.PixelsPerTexel(face_half_size, uv_span, shading.TextureWidth, shading.TextureHeight, pixel_world);
            return SDFFunc.PixelUV(local_uv, shading.TextureWidth, shading.TextureHeight, pixels_per_texel);
        }

        /// A quad's or glyph's half width and height, the face its UV runs across
        fn ShapeHalfSize(shape: ShapeData) Vec2(f32) {
            const size = Vec3(f32).FromVector(shape.Size);
            return .{ .x = size.x, .y = size.y };
        }

        /// The color of the surface a ray hit, before anything behind it shows through: its surface shading's color
        /// tinting its texture, or for a merge the color its program gave it at the hit
        fn SurfaceColor(self: *Self, surface: SurfaceHit, sample_sampler: anytype, textures_array: textures_array_type) Vec4(f32) {
            if (surface.ShadingHandle == OWN_COLOR) return surface.Color;
            self.Loaded(SurfShading);
            const material = self.mSurfShading[surface.ShadingHandle];
            const texture_color = SampleTexture(surface.TextureUV, sample_sampler, textures_array);
            return Vec4(f32).FromVector(material.Color).MulVec(texture_color); // tint
        }

        /// `color`, the color of the surface `ray` hit, lit by the pass's lights: for a shape flagged lit, every light on
        /// a channel its surface listens to adds what reaches the hit (LightReaching), and the color is multiplied by the
        /// sum, then mixed back with the unlit color by how lit the surface is (its LitAmount). With nothing reaching it, a
        /// fully lit surface is black. Alpha stays as it is. A shape not flagged lit, or a variant without lighting, keeps
        /// its color
        fn Lit(self: *Self, ray: Ray, surface: SurfaceHit, shape_flags: u32, color: Vec4(f32)) Vec4(f32) {
            if (!features.Lighting or shape_flags & ShapeData.FLAG_LIT == 0) return color;

            //a merge's color was worked out at the hit, from its parts. How it's lit is its root's surface's
            const shading_handle = if (surface.ShadingHandle == OWN_COLOR) self.mShapeSurfaces[self.mShapes[surface.Shape].SurfaceIndex].ShadingHandle else surface.ShadingHandle;
            const shading = self.mSurfShading[shading_handle];
            self.Loaded(SurfShading);

            const point = ray.Origin.AddVec(ray.Dir.MulScalar(surface.T));
            //the side the ray sees, since a plate's hit can be on either face
            const normal = if (surface.Normal.Dot(ray.Dir) > 0) surface.Normal.Neg() else surface.Normal;
            var light = Vec3(f32){ .x = 0, .y = 0, .z = 0 };
            var i: u32 = 0;
            while (i < self.mLightCount) : (i += 1) {
                const source: LightData = self.mLights.Get(i);
                self.Loaded(LightData);
                if (source.Channels & shading.LightChannels == 0) continue;
                light = light.AddVec(LightReaching(source, point, normal, self.mMediumScale));
            }

            const base = Vec3(f32){ .x = color.x, .y = color.y, .z = color.z };
            const mixed = base.AddVec(base.MulVec(light).SubVec(base).MulScalar(shading.LitAmount));
            return .{ .x = mixed.x, .y = mixed.y, .z = mixed.z, .w = color.w };
        }

        /// The air along `length` of a segment (medium shading 0, the only medium so far), in world units
        /// (mMediumScale): how much of what is behind comes through it, by Beer-Lambert over its length, and the sky's
        /// light it scatters in
        fn Medium(self: *Self, length: f32) Blend.Medium {
            const material = self.mMedShading[0];
            self.Loaded(MedShading);
            const extinction = Vec3(f32).FromArray(material.Absorption).AddVec(.FromArray(material.Scattering));
            const world_length = length * self.mMediumScale;
            const ONE = Vec3(f32){ .x = 1, .y = 1, .z = 1 };
            const scatter_amount = ONE.SubVec(Vec3(f32).FromArray(material.Scattering).Neg().MulScalar(world_length).Exp());
            return .{ .Through = extinction.Neg().MulScalar(world_length).Exp(), .Light = scatter_amount.MulVec(SKY_COLOR) };
        }

        fn SampleTexture(texture_uv: Vec3(f32), sample_sampler: anytype, textures_array: textures_array_type) Vec4(f32) {
            //a solid color surface: the surface's color comes through as it is
            if (texture_uv.z == SDFFunc.UNTEXTURED_UV.z) return Vec4(f32){ .x = 1.0, .y = 1.0, .z = 1.0, .w = 1.0 };
            if (texture_uv.x < 0 or texture_uv.y < 0 or texture_uv.z < 0) return Vec4(f32){ .x = 0.0, .y = 0.0, .z = 0.0, .w = 0.0 };

            return .FromVector(sample_sampler(textures_array, texture_uv.ToVector(), 0.0));
        }
    };
}
