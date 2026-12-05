const MathTypes = @import("MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;

/// Maps a pixel coordinate to a point on the view plane at z = -1 (camera looks down -Z, +Y up).
pub const RayParams = struct {
    Scale: Vec2(f32),
    Offset: Vec2(f32),
};

pub const Pose = struct {
    Position: Vec3(f32),
    Rotation: Quat(f32),
};

pub const Ray = extern struct {
    Origin: Vec3(f32),
    Dir: Vec3(f32), // normalized
};

/// CPU only. Perspective params with square pixels; aspect comes from width/height directly.
pub fn ComputeRayParams(fov_rad: f32, width: f32, height: f32) RayParams {
    return ComputeRayParamsTan(@tan(fov_rad / 2), width, height);
}

/// ComputeRayParams from the tangent of half the vertical FOV
pub fn ComputeRayParamsTan(t: f32, width: f32, height: f32) RayParams {
    return .{
        .Scale = .{ .x = 2 * t / height, .y = -2 * t / height },
        .Offset = .{ .x = -t * width / height, .y = t },
    };
}

/// `pixel` is a continuous coordinate: pixel i covers [i, i+1), origin top-left, +y down.
/// Shaders pass `index + 0.5` (pixel center); the CPU passes the mouse position as-is.
pub fn PixelToViewDir(params: RayParams, pixel: Vec2(f32)) Vec3(f32) {
    const plane_point = params.Scale.MulVec(pixel).AddVec(params.Offset);
    return Vec3(f32).Dir(.{ .x = plane_point.x, .y = plane_point.y, .z = -1.0 });
}

/// The ray through `pixel`. Its Dir is unit length even when the pose's rotation is a little off unit length, which
/// QuatRotate would otherwise scale it by: ray tests that solve for crossings (RayCappedCone) lose whole shapes over
/// as little as 0.002%
pub fn MakeRay(pose: Pose, params: RayParams, pixel: Vec2(f32)) Ray {
    return .{
        .Origin = pose.Position,
        .Dir = PixelToViewDir(params, pixel).QuatRotate(pose.Rotation).Dir(),
    };
}

/// The pixel `point` is seen at, the one whose ray (MakeRay) goes through it: the other way from MakeRay. A continuous
/// coordinate, the way MakeRay takes it, and it may be off the view's edges. Null for a point level with the camera or
/// behind it, which no ray reaches
pub fn PointToPixel(pose: Pose, params: RayParams, point: Vec3(f32)) ?Vec2(f32) {
    const view = point.SubVec(pose.Position).InvQuatRotate(pose.Rotation);
    //the camera looks down -z, so in front of it is a negative z
    if (!(view.z < 0)) return null;
    //where the ray meets the view plane at z = -1, which PixelToViewDir maps pixels onto
    const plane_point = Vec2(f32){ .x = view.x / -view.z, .y = view.y / -view.z };
    return plane_point.SubVec(params.Offset).DivVec(params.Scale);
}
