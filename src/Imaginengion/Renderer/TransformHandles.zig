//! The editor's move handles over a selected entity, as the small last pass of the editor camera's render draws them
//! (EngineAssets/shaders/TransformHandles.zig) and as the editor picks them: the same shapes and the same ray test on
//! both, so what is clicked is what was drawn. Each handle shape is a capped cone (RayIntersect.RayCappedCone): a
//! cylinder for an arrow's shaft, a cone to a point for its head. The pass paints them over whatever the image already
//! holds there, with no depth test, so they show through everything. Shared with the shaders, so it imports only what
//! they can compile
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

/// Three arrows, each a shaft and a head
pub const MAX_SHAPES = 6;

/// The pass's threads per group on each side: it runs one per pixel of the uniform's rectangle
pub const GROUP_SIZE = 8;

/// One handle shape: a capped cone from A to B
pub const Shape = extern struct {
    //xyz the end it starts at, w how wide it is there (its radius)
    A: GPUVec4,
    //xyz the end it runs to, w how wide it is there: the same as A's for a cylinder, 0 for a cone to a point
    B: GPUVec4,
    //rgb what it's painted, before shading; alpha unused, the handles are opaque
    Color: GPUVec4,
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
    return RayIntersect.RayCappedCone(ray, Xyz(shape.A), Xyz(shape.B), shape.A[3], shape.B[3]);
}

/// The nearest of the uniform's shapes `ray` hits ahead of it, null if it hits none. The shapes are read with constant
/// indices, so on the GPU they stay in registers rather than being copied to slow local memory
pub fn Nearest(uniform: Uniform, ray: Ray) ?Hit {
    var best: ?Hit = null;
    inline for (0..MAX_SHAPES) |index| {
        if (index < uniform.Count) {
            const hit = ShapeHit(uniform.Shapes[index], ray);
            if (hit.IsHit() and !hit.StartedInside) {
                const nearer = if (best) |b| hit.T < b.Hit.T else true;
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
