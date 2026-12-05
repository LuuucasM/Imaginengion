//! The editor's move, scale and rotate handles over a selected entity, as the small last pass of the editor camera's render
//! draws them (EngineAssets/shaders/TransformHandles.zig) and as the editor picks them: the same shapes and the same ray
//! test on both, so what is clicked is what was drawn. A handle shape is a capped cone (RayIntersect.RayCappedCone): a
//! cylinder for a shaft, a cone to a point for an arrow's head; or a cube (RayIntersect.RayBox), for a scale handle's
//! end and its centre; or a ring (RayHalfRing), for a rotate handle, of which only the half nearer the camera is
//! there. The pass paints them over whatever the image already holds there, with no depth test, so they
//! show through everything. Shared with the shaders, so it imports only what they can compile
const std = @import("std");
const builtin = @import("builtin");
const MathTypes = @import("../Math/MathTypes.zig");
const CameraRay = @import("../Math/CameraRay.zig");
const RayIntersect = @import("../Math/RayIntersect.zig");
const GPUAsserts = @import("../Core/GPUAsserts.zig");

const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;
const Ray = CameraRay.Ray;
const HitInfo = RayIntersect.HitInfo;

const is_spirv = builtin.target.cpu.arch.isSpirV();
const GPUVec4 = if (is_spirv) Vec4(f32).VectorT else Vec4(f32).ArrayT;

/// The scale handles: three shafts, each with a cube on its end, and the cube in the centre. The move handles' three
/// shafts and heads are one fewer, the rotate handles' three rings fewer still
pub const MAX_SHAPES = 7;

/// The pass's threads per group on each side: it runs one per pixel of the uniform's rectangle
pub const GROUP_SIZE = 8;

pub const ShapeKind = enum(u32) {
    /// from A to B, as wide as each one's w there
    CappedCone,
    /// a cube around A, its half size A's w, turned by B
    Cube,
    /// a ring around A, A's w from it to the middle of its tube, going around B's xyz, its tube B's w thick. Only its
    /// half nearer the camera (RayHalfRing)
    Ring,
};

/// One handle shape. What A and B hold depends on Kind: make one with CappedCone, Cube or Ring
pub const Shape = extern struct {
    //a capped cone's: xyz the end it starts at, w how wide it is there (its radius). A cube's: xyz its center, w its
    //half size. A ring's: xyz its center, w its radius, to the middle of its tube
    A: GPUVec4,
    //a capped cone's: xyz the end it runs to, w how wide it is there, the same as A's for a cylinder, 0 for a cone to a
    //point. A cube's: how it is turned, a quaternion, w first (Quat.ToArray). A ring's: xyz the axis it goes around,
    //unit length, w its tube's radius
    B: GPUVec4,
    //rgb what it's painted, before shading; alpha unused, the handles are opaque
    Color: GPUVec4,
    //a ring's: xyz which way the camera looks from, the way it faces turned around, unit length: the half of the ring
    //farther that way than its center is cut off. w unused, and the others leave it all 0
    C: GPUVec4 = .{ 0, 0, 0, 0 },
    Kind: ShapeKind = .CappedCone,
    /// 1 to paint it over the other shapes wherever it's hit, nearer to the camera or not, and pick it first: the scale
    /// handles' centre cube, which an axis's handle pointing at the camera would otherwise hide
    OnTop: u32 = 0,
    _Pad1: u32 = 0,
    _Pad2: u32 = 0,

    /// A capped cone from `a`, `radius_a` wide there, to `b`, `radius_b` wide there
    pub fn CappedCone(a: Vec3(f32), radius_a: f32, b: Vec3(f32), radius_b: f32, color: Vec3(f32)) Shape {
        return .{
            .A = .{ a.x, a.y, a.z, radius_a },
            .B = .{ b.x, b.y, b.z, radius_b },
            .Color = .{ color.x, color.y, color.z, 1 },
            .Kind = .CappedCone,
        };
    }

    /// A cube centered on `center`, `half_size` from its center to each face, turned by `rotation`, which has to be
    /// unit length
    pub fn Cube(center: Vec3(f32), half_size: f32, rotation: Quat(f32), color: Vec3(f32)) Shape {
        return .{
            .A = .{ center.x, center.y, center.z, half_size },
            .B = rotation.ToArray(),
            .Color = .{ color.x, color.y, color.z, 1 },
            .Kind = .Cube,
        };
    }

    /// The half nearer the camera of a ring around `center`, `radius` from it to the middle of its tube, going around
    /// `axis`, its tube `tube_radius` thick. `toward_camera` is the way the camera faces turned around. Both have to be
    /// unit length
    pub fn Ring(center: Vec3(f32), radius: f32, axis: Vec3(f32), tube_radius: f32, toward_camera: Vec3(f32), color: Vec3(f32)) Shape {
        return .{
            .A = .{ center.x, center.y, center.z, radius },
            .B = .{ axis.x, axis.y, axis.z, tube_radius },
            .Color = .{ color.x, color.y, color.z, 1 },
            .C = .{ toward_camera.x, toward_camera.y, toward_camera.z, 0 },
            .Kind = .Ring,
        };
    }

    /// Two spheres the shape is inside (a capped cone is in the hull of the spheres around its ends, a cube in the one
    /// around its corners, a ring in the one around its outer edge, given twice), for finding where on the image it can
    /// land
    pub fn Bounds(self: Shape) [2]Sphere {
        return switch (self.Kind) {
            .CappedCone => .{ .{ .Center = Xyz(self.A), .Radius = self.A[3] }, .{ .Center = Xyz(self.B), .Radius = self.B[3] } },
            .Cube => .{ .{ .Center = Xyz(self.A), .Radius = self.A[3] * SQRT3 }, .{ .Center = Xyz(self.A), .Radius = self.A[3] * SQRT3 } },
            .Ring => .{ .{ .Center = Xyz(self.A), .Radius = self.A[3] + self.B[3] }, .{ .Center = Xyz(self.A), .Radius = self.A[3] + self.B[3] } },
        };
    }
};

/// a cube's corner is its half size times this from its center
const SQRT3: f32 = 1.7320508075688772;

pub const Sphere = struct {
    Center: Vec3(f32),
    Radius: f32,
};

/// Everything the pass reads, in one uniform buffer: the shapes, the camera they're seen through, and the rectangle of
/// the image they can land in, which the pass runs over instead of the whole image
pub const Uniform = extern struct {
    Shapes: [MAX_SHAPES]Shape,
    CameraRotation: GPUVec4,
    //xyz, w unused
    CameraPosition: GPUVec4,
    //xy the ray params' Scale, zw their Offset (CameraRay.RayParams)
    RayParams: GPUVec4,
    //the rectangle, in pixels of the image: its top left corner and its size
    RectX: u32,
    RectY: u32,
    RectWidth: u32,
    RectHeight: u32,
    //how many of Shapes are used, from the front
    Count: u32,
    _Pad0: u32 = 0,
    _Pad1: u32 = 0,
    _Pad2: u32 = 0,

    pub fn Pose(self: Uniform) CameraRay.Pose {
        //w first, the way Quat.ToArray lays it out
        return .{ .Position = Xyz(self.CameraPosition), .Rotation = .{ .w = self.CameraRotation[0], .x = self.CameraRotation[1], .y = self.CameraRotation[2], .z = self.CameraRotation[3] } };
    }

    pub fn Params(self: Uniform) CameraRay.RayParams {
        return .{
            .Scale = .{ .x = self.RayParams[0], .y = self.RayParams[1] },
            .Offset = .{ .x = self.RayParams[2], .y = self.RayParams[3] },
        };
    }
};

comptime {
    GPUAsserts.AssertGPULayout(Shape);
}

fn Xyz(v: GPUVec4) Vec3(f32) {
    return .{ .x = v[0], .y = v[1], .z = v[2] };
}

/// A shape `ray` hit, which of them, and where. The shape itself too, so the shader never has to look one up by a
/// number it only knows at run time
pub const Hit = struct {
    Index: u32,
    Shape: Shape,
    Hit: HitInfo,
};

/// Where `ray` hits `shape`
pub fn ShapeHit(shape: Shape, ray: Ray) HitInfo {
    return switch (shape.Kind) {
        .CappedCone => RayIntersect.RayCappedCone(ray, Xyz(shape.A), Xyz(shape.B), shape.A[3], shape.B[3]),
        .Cube => RayIntersect.RayBox(ray, Xyz(shape.A), .{ .w = shape.B[0], .x = shape.B[1], .y = shape.B[2], .z = shape.B[3] }, .{ .x = shape.A[3], .y = shape.A[3], .z = shape.A[3] }),
        .Ring => RayHalfRing(ray, Xyz(shape.A), Xyz(shape.B), shape.A[3], shape.B[3], Xyz(shape.C)),
    };
}

/// The most steps RayHalfRing takes along a ray before it gives up on it as a miss
pub const RING_MAX_STEPS: u32 = 64;
/// How near a ring's surface RayHalfRing's march has to come to count as on it, as a share of the tube's radius
pub const RING_HIT_SHARE: f32 = 0.01;

/// Ray against the nearer half of a ring around `center`, `radius` from it to the middle of its tube, going around the
/// unit `axis`, its tube `tube_radius` thick. Seen at a slant its back half would cross the other rings behind the
/// entity, so it's cut off where it is deeper in the view than the center by more than a tube's radius: deeper along
/// `toward_camera` turned around, the way the camera looks, unit length. Measured that way rather than from the
/// camera's position, a ring level with the screen is whole wherever on the screen it is, the way it is seen: a round
/// circle. Ray.Dir must be normalized.
///
/// Marched along the ring's distance function, the way the main renderer draws its shapes, from where the ray enters
/// the sphere around the ring: the exact crossing is a 4th degree equation, which loses a thin ring in f32 math. A
/// ray that grazes it for more than RING_MAX_STEPS steps misses it. TExit is only where the ray leaves that sphere:
/// nothing reads more for the handles
pub fn RayHalfRing(ray: Ray, center: Vec3(f32), axis: Vec3(f32), radius: f32, tube_radius: f32, toward_camera: Vec3(f32)) HitInfo {
    const bounds = RayIntersect.RaySphere(ray, center, radius + tube_radius);
    if (!bounds.IsHit()) return .miss;
    //all from the center, so the march's numbers are only as big as the ring
    const from_center = ray.Origin.SubVec(center);

    if (bounds.StartedInside and HalfRingDistances(from_center, axis, radius, tube_radius, toward_camera).Max() < 0) {
        return .{ .T = 0, .TExit = bounds.TExit, .Normal = ray.Dir.Neg(), .StartedInside = true };
    }

    const start = from_center.AddVec(ray.Dir.MulScalar(bounds.T));
    const length = bounds.TExit - bounds.T;
    const epsilon = RING_HIT_SHARE * tube_radius;
    var along: f32 = 0;
    var step: u32 = 0;
    while (step < RING_MAX_STEPS and along <= length) : (step += 1) {
        const point = start.AddVec(ray.Dir.MulScalar(along));
        const distances = HalfRingDistances(point, axis, radius, tube_radius, toward_camera);
        const distance = distances.Max();
        if (distance < epsilon) {
            return .{ .T = bounds.T + along, .TExit = bounds.TExit, .Normal = distances.Normal(point, axis, radius, toward_camera), .StartedInside = false };
        }
        along += distance;
    }
    return .miss;
}

/// How far a point is from a ring's tube and from the plane cutting its back half off, both from `point`, which is
/// from the ring's center: the half ring is where both are inside, so its distance is the larger
const RingDistances = struct {
    Tube: f32,
    Cut: f32,

    fn Max(self: RingDistances) f32 {
        return @max(self.Tube, self.Cut);
    }

    /// Straight out from the surface the nearer of them is on, at `point` on it
    fn Normal(self: RingDistances, point: Vec3(f32), axis: Vec3(f32), radius: f32, toward: Vec3(f32)) Vec3(f32) {
        if (self.Cut > self.Tube) return toward.Neg();
        //out from the middle of the tube nearest the point
        const flat = point.SubVec(axis.MulScalar(point.Dot(axis)));
        return point.SubVec(flat.Dir().MulScalar(radius)).Dir();
    }
};

fn HalfRingDistances(point: Vec3(f32), axis: Vec3(f32), radius: f32, tube_radius: f32, toward: Vec3(f32)) RingDistances {
    const height = point.Dot(axis);
    const across = point.SubVec(axis.MulScalar(height)).Len() - radius;
    return .{
        .Tube = @sqrt(across * across + height * height) - tube_radius,
        .Cut = -point.Dot(toward) - tube_radius,
    };
}

/// The nearest of the uniform's shapes `ray` hits ahead of it, one OnTop before any other, null if it hits none. The shapes are read with constant
/// indices, so on the GPU they stay in registers rather than being copied to slow local memory
pub fn Nearest(uniform: Uniform, ray: Ray) ?Hit {
    var best: ?Hit = null;
    inline for (0..MAX_SHAPES) |index| {
        if (index < uniform.Count) {
            const hit = ShapeHit(uniform.Shapes[index], ray);
            if (hit.IsHit() and !hit.StartedInside) {
                const shape = uniform.Shapes[index];
                const nearer = if (best) |b| (if (shape.OnTop != b.Shape.OnTop) shape.OnTop > b.Shape.OnTop else hit.T < b.Hit.T) else true;
                if (nearer) best = .{ .Index = index, .Shape = uniform.Shapes[index], .Hit = hit };
            }
        }
    }
    return best;
}

/// The color a hit on `shape` is painted: its own, darker the more its surface turns away from the camera, so the
/// round shapes look round with no light to shade them
pub fn ShadeHit(shape: Shape, hit: HitInfo, ray: Ray) Vec4(f32) {
    const facing = @max(hit.Normal.Dot(ray.Dir.Neg()), 0.0);
    const light = 0.45 + 0.55 * facing;
    return .{ .x = shape.Color[0] * light, .y = shape.Color[1] * light, .z = shape.Color[2] * light, .w = 1.0 };
}

/// The ray through the center of pixel (x, y), the one the pass tests there
pub fn PixelRay(uniform: Uniform, x: u32, y: u32) Ray {
    const pixel = Vec2(f32){ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 };
    return CameraRay.MakeRay(uniform.Pose(), uniform.Params(), pixel);
}
