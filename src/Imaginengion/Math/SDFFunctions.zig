const std = @import("std");
const MathTypes = @import("MathTypes.zig");
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;
const Vec2 = MathTypes.Vec2;
const Vec4 = MathTypes.Vec4;

const ShapeData = @import("../Renderer/Renderer2D.zig").ShapeData;
const SurfShadingData = @import("../Renderer/Renderer.zig").SurfShadingData;

const RayIntersect = @import("RayIntersect.zig");
const HitInfo = RayIntersect.HitInfo;
const Aabb = @import("Aabb.zig");
const Ray = @import("CameraRay.zig").Ray;

pub const THICKNESS_2D: f32 = 0.001;

/// A sphere of `radius` around the origin
pub fn sdSphere(point: Vec3(f32), radius: f32) f32 {
    return point.Len() - radius;
}

/// The gradient of sdSphere: straight out from the center. At the center itself every direction is as
/// good as any other, so it picks +x
pub fn gradSphere(point: Vec3(f32)) Vec3(f32) {
    const length = point.Len();
    if (length <= 0.00001) return .{ .x = 1.0, .y = 0.0, .z = 0.0 };
    return point.DivScalar(length);
}

/// A box of `half_extents` around the origin
pub fn sdBox(point: Vec3(f32), half_extents: Vec3(f32)) f32 {
    const q = point.Abs().SubVec(half_extents);
    return q.ClampScalar(0).Len() + @min(@max(q.x, @max(q.y, q.z)), 0.0);
}

/// The gradient of sdBox, which is the surface normal at a hit, worked out directly rather than by
/// sampling the distance around the point (iq's sdgBox with no rounding).
pub fn gradBox(point: Vec3(f32), half_extents: Vec3(f32)) Vec3(f32) {
    const w = point.Abs().SubVec(half_extents);
    const g = @max(w.x, @max(w.y, w.z));

    //outside: toward the nearest point on the box, which blends faces around edges and corners.
    //inside: straight out of the nearest face, g > 0 above guarantees q is not zero
    const grad = if (g > 0.0) w.ClampScalar(0).Dir() else (Vec3(f32){
        .x = if (w.x == g) 1.0 else 0.0,
        .y = if (w.y == g) 1.0 else 0.0,
        .z = if (w.z == g) 1.0 else 0.0,
    }).Dir();

    //both of the above are for the positive octant, mirror back into the point's one
    return .{
        .x = if (point.x < 0.0) -grad.x else grad.x,
        .y = if (point.y < 0.0) -grad.y else grad.y,
        .z = if (point.z < 0.0) -grad.z else grad.z,
    };
}

/// The bounding box of a box of `half_extents` centered on `center` and turned so its own axes point along `axis_x`,
/// `axis_y` and `axis_z` (unit length, in world space). Each of its axes reaches |axis| times its half extent along
/// the world axes, and those add up. Exact: it touches the box's furthest corner on every side, however it is turned
pub fn aabbBox(center: Vec3(f32), axis_x: Vec3(f32), axis_y: Vec3(f32), axis_z: Vec3(f32), half_extents: Vec3(f32)) Aabb {
    const reach = axis_x.Abs().MulScalar(half_extents.x)
        .AddVec(axis_y.Abs().MulScalar(half_extents.y))
        .AddVec(axis_z.Abs().MulScalar(half_extents.z));
    return .{ .Min = center.SubVec(reach), .Max = center.AddVec(reach) };
}

/// iq's opRound: pushes a shape's surface out by `radius`, which rounds its edges and corners. It takes
/// the primitive's distance rather than the primitive, so it goes around any sd function.
pub fn opRound(distance: f32, radius: f32) f32 {
    return distance - radius;
}

/// A box with its edges and corners rounded off by `radius`. The rounding cuts into `half_extents`
/// rather than growing past it, so radius can be at most the smallest half extent.
pub fn sdRoundedBox(point: Vec3(f32), half_extents: Vec3(f32), radius: f32) f32 {
    return opRound(sdBox(point, half_extents.SubVec(.FromScalar(radius))), radius);
}

/// Normal of sdRoundedBox (iq's roundedboxNormal): straight out from the nearest point on the box the
/// rounding is swept around.
pub fn normalRoundedBox(point: Vec3(f32), half_extents: Vec3(f32), radius: f32) Vec3(f32) {
    return gradBox(point, half_extents.SubVec(.FromScalar(radius)));
}

/// The radius of whichever corner's quarter `point` is in. `radii` is in iq's order: x top right,
/// y bottom right, z top left, w bottom left.
fn CornerRadius(point: Vec2(f32), radii: Vec4(f32)) f32 {
    if (point.x > 0.0) {
        return if (point.y > 0.0) radii.x else radii.y;
    }
    return if (point.y > 0.0) radii.z else radii.w;
}

/// A 2D box with each corner rounded off by its own radius from `radii` (x top right, y bottom right,
/// z top left, w bottom left, iq's order). Pass the same radius four times to round them all alike.
/// Like sdRoundedBox, the rounding cuts into `half_extents`, so each radius can be at most the smaller half extent.
pub fn sdRoundedBox2D(point: Vec2(f32), half_extents: Vec2(f32), radii: Vec4(f32)) f32 {
    const r = CornerRadius(point, radii);
    const qx = @abs(point.x) - half_extents.x + r;
    const qy = @abs(point.y) - half_extents.y + r;
    const outside = (Vec2(f32){ .x = @max(qx, 0.0), .y = @max(qy, 0.0) }).Len();
    return opRound(@min(@max(qx, qy), 0.0) + outside, r);
}

/// Normal of sdRoundedBox2D, the 2D version of gradBox around the corner's inner box.
pub fn normalRoundedBox2D(point: Vec2(f32), half_extents: Vec2(f32), radii: Vec4(f32)) Vec2(f32) {
    const r = CornerRadius(point, radii);
    const wx = @abs(point.x) - half_extents.x + r;
    const wy = @abs(point.y) - half_extents.y + r;
    const g = @max(wx, wy);

    const grad = if (g > 0.0) (Vec2(f32){ .x = @max(wx, 0.0), .y = @max(wy, 0.0) }).Dir() else (Vec2(f32){
        .x = if (wx == g) 1.0 else 0.0,
        .y = if (wy == g) 1.0 else 0.0,
    }).Dir();

    return .{
        .x = if (point.x < 0.0) -grad.x else grad.x,
        .y = if (point.y < 0.0) -grad.y else grad.y,
    };
}

/// iq's opExtrusion: turns a 2D shape in the xy plane into a 3D slab of it `half_thickness` either side of
/// z = 0. Takes the 2D distance at point.xy rather than the shape, the same as opRound. Round in 2D first,
/// then extrude, for a plate with rounded corners and a thickness the rounding doesn't limit.
pub fn opExtrusion(point: Vec3(f32), distance_2d: f32, half_thickness: f32) f32 {
    const wz = @abs(point.z) - half_thickness;
    const outside = (Vec2(f32){ .x = @max(distance_2d, 0.0), .y = @max(wz, 0.0) }).Len();
    return @min(@max(distance_2d, wz), 0.0) + outside;
}

/// Normal of opExtrusion, from the 2D shape's distance and normal at point.xy.
pub fn normalExtrusion(point: Vec3(f32), distance_2d: f32, normal_2d: Vec2(f32), half_thickness: f32) Vec3(f32) {
    const wz = @abs(point.z) - half_thickness;
    const z_sign: f32 = if (point.z < 0.0) -1.0 else 1.0;

    //past both the side and the front/back is round the edge between them, which blends the two
    if (distance_2d > 0.0 and wz > 0.0) {
        return (Vec3(f32){ .x = normal_2d.x * distance_2d, .y = normal_2d.y * distance_2d, .z = z_sign * wz }).Dir();
    }
    //otherwise whichever is nearer, the same as the max() in opExtrusion
    if (distance_2d > wz) return .{ .x = normal_2d.x, .y = normal_2d.y, .z = 0.0 };
    return .{ .x = 0.0, .y = 0.0, .z = z_sign };
}

pub fn GetLocalPoint(point: Vec3(f32), position: Vec3(f32), rotation: Quat(f32)) Vec3(f32) {
    return point.SubVec(position).InvQuatRotate(rotation);
}

/// A world point in a shape's own space, where it is axis aligned and centered on the origin, by its precomputed axes
pub fn ShapeLocalPoint(shape: ShapeData, point: Vec3(f32)) Vec3(f32) {
    const axis_x: Vec4(f32) = .FromVector(shape.AxisX);
    const axis_y: Vec4(f32) = .FromVector(shape.AxisY);
    const axis_z: Vec4(f32) = .FromVector(shape.AxisZ);
    return .{
        .x = axis_x.ToVec3().Dot(point) + axis_x.w,
        .y = axis_y.ToVec3().Dot(point) + axis_y.w,
        .z = axis_z.ToVec3().Dot(point) + axis_z.w,
    };
}

/// A world direction in a shape's own space: turned, not moved
pub fn ShapeLocalDir(shape: ShapeData, dir: Vec3(f32)) Vec3(f32) {
    return .{
        .x = Vec4(f32).FromVector(shape.AxisX).ToVec3().Dot(dir),
        .y = Vec4(f32).FromVector(shape.AxisY).ToVec3().Dot(dir),
        .z = Vec4(f32).FromVector(shape.AxisZ).ToVec3().Dot(dir),
    };
}

/// A direction in a shape's own space back in world space, the other way from ShapeLocalDir: along each of its axes
pub fn ShapeWorldDir(shape: ShapeData, local_dir: Vec3(f32)) Vec3(f32) {
    return Vec4(f32).FromVector(shape.AxisX).ToVec3().MulScalar(local_dir.x)
        .AddVec(Vec4(f32).FromVector(shape.AxisY).ToVec3().MulScalar(local_dir.y))
        .AddVec(Vec4(f32).FromVector(shape.AxisZ).ToVec3().MulScalar(local_dir.z));
}

/// Where a shape is centered, back out of its precomputed axes: each axis's w is -dot(axis, center), and the axes are
/// at right angles to each other and unit length, so the center is minus the sum of each axis times its w
pub fn ShapeCenter(shape: ShapeData) Vec3(f32) {
    const axis_x: Vec4(f32) = .FromVector(shape.AxisX);
    const axis_y: Vec4(f32) = .FromVector(shape.AxisY);
    const axis_z: Vec4(f32) = .FromVector(shape.AxisZ);
    return axis_x.ToVec3().MulScalar(-axis_x.w)
        .AddVec(axis_y.ToVec3().MulScalar(-axis_y.w))
        .AddVec(axis_z.ToVec3().MulScalar(-axis_z.w));
}

/// aabbBox for a shape whose bounds are its Size box, turned by its axes
fn aabbIMBoxShape(shape: ShapeData) Aabb {
    return aabbBox(
        ShapeCenter(shape),
        Vec4(f32).FromVector(shape.AxisX).ToVec3(),
        Vec4(f32).FromVector(shape.AxisY).ToVec3(),
        Vec4(f32).FromVector(shape.AxisZ).ToVec3(),
        .FromVector(shape.Size),
    );
}

/// A quad's bounding box: its whole plate. Rounded corners only cut into it, so the box around the square one still
/// touches its flat sides and is as tight as any box can be
pub fn aabbIMQuad(quad: ShapeData) Aabb {
    return aabbIMBoxShape(quad);
}

/// A glyph's bounding box: its box
pub fn aabbIMGlyph(glyph: ShapeData) Aabb {
    return aabbIMBoxShape(glyph);
}

/// Any shape's bounding box, by its kind: the aabb function of each, the way the shader picks each one's sd and ray
/// functions. A new kind of shape adds its own here
pub fn aabbIMShape(shape: ShapeData) Aabb {
    return switch (shape.Type) {
        .Quad => aabbIMQuad(shape),
        .Glyph => aabbIMGlyph(shape),
        //the rectangle its parts lie within
        .Merge => aabbIMBoxShape(shape),
        //a sphere's Size is its radius on every axis, so the box around it is exact
        .Box, .Sphere => aabbIMBoxShape(shape),
        .TaperedBox => aabbIMTaperedBox(shape),
        .None => Aabb.empty,
    };
}

fn HasSquareCorners(quad: ShapeData) bool {
    const radii: Vec4(f32) = .FromVector(quad.Params);
    return radii.x == 0 and radii.y == 0 and radii.z == 0 and radii.w == 0;
}

/// A quad is a thin plate: its 2D rounded box extruded to its thickness. Square corners (radii of 0) make it
/// exactly the plain box, which is what one with them gets, without the rounding's math. Its corner radii are its Params
pub fn sdIMQuad(point: Vec3(f32), quad: ShapeData) f32 {
    const local_point = ShapeLocalPoint(quad, point);
    const half_extents: Vec3(f32) = .FromVector(quad.Size);
    if (HasSquareCorners(quad)) return sdBox(local_point, half_extents);
    const distance_2d = sdRoundedBox2D(
        .{ .x = local_point.x, .y = local_point.y },
        .{ .x = half_extents.x, .y = half_extents.y },
        .FromVector(quad.Params),
    );
    return opExtrusion(local_point, distance_2d, half_extents.z);
}

/// Whether a point on the quad is in its border band: within border_width (its ShapeSurface's) of its (rounded) edge
pub fn InIMQuadBorder(point: Vec3(f32), quad: ShapeData, border_width: f32) bool {
    if (border_width <= 0) return false;
    const local_point = ShapeLocalPoint(quad, point);
    const half_extents: Vec3(f32) = .FromVector(quad.Size);
    const distance_2d = sdRoundedBox2D(
        .{ .x = local_point.x, .y = local_point.y },
        .{ .x = half_extents.x, .y = half_extents.y },
        .FromVector(quad.Params),
    );
    return distance_2d > -border_width;
}

/// iq's opIntersection: inside where both shapes are, so the distance to it is the further of the two
pub fn opIntersection(distance_a: f32, distance_b: f32) f32 {
    return @max(distance_a, distance_b);
}

/// iq's opUnion: inside either shape, so the distance to it is the nearer of the two
pub fn opUnion(distance_a: f32, distance_b: f32) f32 {
    return @min(distance_a, distance_b);
}

/// iq's opSubtraction: a with b cut out of it, inside a and outside b. b's inside turned outward is what bounds it,
/// which is why both have to be signed
pub fn opSubtraction(distance_a: f32, distance_b: f32) f32 {
    return @max(distance_a, -distance_b);
}

/// Two shapes combined smoothly, and how much of b is in the result: 0 is all a, 1 all b, what their colors are
/// mixed by. A smoothness of 0 is the sharp op exactly, with a weight of 0 or 1 (a when they tie)
pub const Blend = struct {
    D: f32,
    W: f32,
};

/// iq's quadratic smooth minimum (with its mix factor): a union that fills in where the two meet. `smoothness` is the
/// most the surface moves out, right where they are the same distance; the blend reaches to where they are 4 times
/// that apart
pub fn opSmoothUnion(distance_a: f32, distance_b: f32, smoothness: f32) Blend {
    if (smoothness <= 0) {
        return if (distance_a <= distance_b) .{ .D = distance_a, .W = 0 } else .{ .D = distance_b, .W = 1 };
    }
    const k = smoothness * 4.0;
    const h = @max(k - @abs(distance_a - distance_b), 0.0) / k;
    const m = h * h * 0.5;
    const s = m * k * 0.5;
    return if (distance_a < distance_b) .{ .D = distance_a - s, .W = m } else .{ .D = distance_b - s, .W = 1.0 - m };
}

/// The smooth maximum, opSmoothUnion turned inside out: what the smooth subtract and intersect are made of
fn SmoothMax(distance_a: f32, distance_b: f32, smoothness: f32) Blend {
    const inverted = opSmoothUnion(-distance_a, -distance_b, smoothness);
    return .{ .D = -inverted.D, .W = inverted.W };
}

/// opSubtraction with the edge of the cut rounded off by `smoothness`. The weight is how much of the cutter's side the
/// result is on
pub fn opSmoothSubtraction(distance_a: f32, distance_b: f32, smoothness: f32) Blend {
    return SmoothMax(distance_a, -distance_b, smoothness);
}

/// opIntersection with the edge where the two meet rounded off by `smoothness`
pub fn opSmoothIntersection(distance_a: f32, distance_b: f32, smoothness: f32) Blend {
    return SmoothMax(distance_a, distance_b, smoothness);
}

/// Where on which texture a hit reads, as the textures it is read from put it (their Locate): for the texture atlas,
/// the UV in its texture array and the layer; with bindless textures, the texture's own UV and its id. Only the
/// textures read inside it (their Sample), so the marcher works the same over either. A texture accessor, what the
/// marcher is handed as `textures`, has the two:
///   Locate(textures, texture: u32, local_uv: Vec2(f32), width: u32, height: u32) TextureCoord
///   Sample(textures, coord: TextureCoord) Vec4(f32)
pub const TextureCoord = extern struct {
    U: f32,
    V: f32,
    Texture: u32,

    /// no texture, just the surface's color, for surfaces like a border that are a solid color
    pub const untextured: TextureCoord = .{ .U = 0, .V = 0, .Texture = UNTEXTURED };
    /// nothing to read: comes out clear (a SurfaceHit that found nothing)
    pub const none: TextureCoord = .{ .U = 0, .V = 0, .Texture = NONE };

    const UNTEXTURED: u32 = std.math.maxInt(u32);
    const NONE: u32 = std.math.maxInt(u32) - 1;

    pub fn IsUntextured(self: TextureCoord) bool {
        return self.Texture == UNTEXTURED;
    }

    pub fn IsNone(self: TextureCoord) bool {
        return self.Texture == NONE;
    }
};

pub fn sdIMGlyph(point: Vec3(f32), glyph: ShapeData) f32 {
    return sdBox(ShapeLocalPoint(glyph, point), .FromVector(glyph.Size));
}

/// The ray against the quad's box: where it hits, which face, and where on it. Tested in the quad's own space, with
/// the normal turned back into world space
pub fn rayIMQuad(ray: Ray, quad: ShapeData) HitInfo {
    var hit = RayIntersect.RayRoundedBox2DLocal(ShapeLocalPoint(quad, ray.Origin), ShapeLocalDir(quad, ray.Dir), .FromVector(quad.Size), .FromVector(quad.Params));
    if (hit.IsHit()) hit.Normal = ShapeWorldDir(quad, hit.Normal);
    return hit;
}

/// The ray against the glyph's box, the same way as rayIMQuad.
/// UV is where in the glyph's box, which is what GetMSD and TextureUV take, not a texture manager UV.
pub fn rayIMGlyph(ray: Ray, glyph: ShapeData) HitInfo {
    var hit = RayIntersect.RayBoxLocal(ShapeLocalPoint(glyph, ray.Origin), ShapeLocalDir(glyph, ray.Dir), .FromVector(glyph.Size));
    if (hit.IsHit()) hit.Normal = ShapeWorldDir(glyph, hit.Normal);
    return hit;
}

/// The ray against a merge's box, its plate over the rectangle its parts lie within, the same way as rayIMGlyph: where
/// in the box it is hit decides nothing, its program does (SDFProgram)
pub fn rayIMMerge(ray: Ray, merge: ShapeData) HitInfo {
    return rayIMGlyph(ray, merge);
}

/// The ray against a solid box, every face of it, the same way as rayIMGlyph
pub fn rayIMBox(ray: Ray, box: ShapeData) HitInfo {
    return rayIMGlyph(ray, box);
}

/// The ray against a solid sphere, its radius Size.x, tested in its own space with the normal turned back into world
/// space. The axes are unit length, so the ray's direction still is there
pub fn rayIMSphere(ray: Ray, sphere: ShapeData) HitInfo {
    const local_ray = Ray{ .Origin = ShapeLocalPoint(sphere, ray.Origin), .Dir = ShapeLocalDir(sphere, ray.Dir) };
    var hit = RayIntersect.RaySphere(local_ray, .{ .x = 0, .y = 0, .z = 0 }, Vec3(f32).FromVector(sphere.Size).x);
    if (hit.IsHit()) hit.Normal = ShapeWorldDir(sphere, hit.Normal);
    return hit;
}

/// Whether a point on a solid box is in its edge band: within `edge_width` of one of its 12 edges, which is being that
/// close to two of its faces at once. A point on a face is already on one, so it's in the band near any edge of that
/// face, on whichever side of the box. Drawn in the border's color, it's the box's wireframe
pub fn InIMBoxEdge(point: Vec3(f32), box: ShapeData, edge_width: f32) bool {
    if (edge_width <= 0) return false;
    //how far into the band of each pair of faces: past 0 is within edge_width of it
    const near = ShapeLocalPoint(box, point).Abs().SubVec(.FromVector(box.Size)).AddVec(.FromScalar(edge_width));
    const faces = @as(u32, @intFromBool(near.x > 0)) + @intFromBool(near.y > 0) + @intFromBool(near.z > 0);
    return faces >= 2;
}

/// Whether a ray's hit on a solid sphere is in its rim band: the ray passes within `rim_width` of the sphere's outline
/// as the ray sees it, its closest approach to the center more than the radius less rim_width. A sphere has no edges,
/// so its outline is what stands in for them. Both the near and far side of the ray's way through are in it alike
pub fn InIMSphereRim(ray: Ray, sphere: ShapeData, rim_width: f32) bool {
    if (rim_width <= 0) return false;
    const inner = Vec3(f32).FromVector(sphere.Size).x - rim_width;
    if (inner <= 0) return true;
    //the ray in the sphere's own space, centered on the origin. Dir is unit length, so this is the squared distance
    //from the center to the closest point along the ray
    const origin = ShapeLocalPoint(sphere, ray.Origin);
    const along = origin.Dot(ShapeLocalDir(sphere, ray.Dir));
    return origin.Dot(origin) - along * along > inner * inner;
}

/// The normal where a ray comes out of a solid box at `point`, facing back toward the ray the way a hit's normal does:
/// into the box, the opposite of the way out of its surface
pub fn exitNormalIMBox(point: Vec3(f32), box: ShapeData) Vec3(f32) {
    return ShapeWorldDir(box, gradBox(ShapeLocalPoint(box, point), .FromVector(box.Size))).Neg();
}

/// exitNormalIMBox for a solid sphere: toward its center
pub fn exitNormalIMSphere(point: Vec3(f32), sphere: ShapeData) Vec3(f32) {
    return ShapeWorldDir(sphere, gradSphere(ShapeLocalPoint(sphere, point))).Neg();
}

//==================================tapered box==================================
//A solid box whose face at +z and face at -z can be different sizes, its four sides leaning to join them: a box when
//they match, a camera's view (a small face near the camera, a big one far away) when they don't. In its own space it is
//centered on the origin, Size.z deep either side of z = 0. Params: the face at +z's half width and half height, then
//the face at -z's. Size.x and Size.y are the bigger of each, so the plain box Size makes is around it.
//
//It's six flat planes: the two faces, and the four sides. Each side is where the half width (or height) is, which runs
//straight from one face's to the other's: half(z) = Mid + Slope * z.

/// A tapered box's six planes, in its own space. A point's signed distance to each is how far outside that plane it is,
/// negative inside: inside the solid is inside all six
const TaperedPlanes = struct {
    //half width and height at z = 0, halfway between the faces
    MidX: f32,
    MidY: f32,
    //how much each grows going toward +z, per unit of z
    SlopeX: f32,
    SlopeY: f32,
    HalfDepth: f32,
    //1 over the length of the sides' normals before they're made unit length: (+-1, 0, -SlopeX) and (0, +-1, -SlopeY)
    InvLenX: f32,
    InvLenY: f32,

    fn Of(shape: ShapeData) TaperedPlanes {
        const faces: Vec4(f32) = .FromVector(shape.Params);
        const half_depth = Vec3(f32).FromVector(shape.Size).z;
        //a box with no depth has no sides to lean: its slope is 0, and its two faces are the same plate
        const slope_x = if (half_depth > 0) (faces.x - faces.z) / (2 * half_depth) else 0;
        const slope_y = if (half_depth > 0) (faces.y - faces.w) / (2 * half_depth) else 0;
        return .{
            .MidX = (faces.x + faces.z) * 0.5,
            .MidY = (faces.y + faces.w) * 0.5,
            .SlopeX = slope_x,
            .SlopeY = slope_y,
            .HalfDepth = half_depth,
            .InvLenX = 1 / @sqrt(1 + slope_x * slope_x),
            .InvLenY = 1 / @sqrt(1 + slope_y * slope_y),
        };
    }

    //each plane's outward normal, unit length
    fn NormalPosX(self: TaperedPlanes) Vec3(f32) {
        return .{ .x = self.InvLenX, .y = 0, .z = -self.SlopeX * self.InvLenX };
    }
    fn NormalNegX(self: TaperedPlanes) Vec3(f32) {
        return .{ .x = -self.InvLenX, .y = 0, .z = -self.SlopeX * self.InvLenX };
    }
    fn NormalPosY(self: TaperedPlanes) Vec3(f32) {
        return .{ .x = 0, .y = self.InvLenY, .z = -self.SlopeY * self.InvLenY };
    }
    fn NormalNegY(self: TaperedPlanes) Vec3(f32) {
        return .{ .x = 0, .y = -self.InvLenY, .z = -self.SlopeY * self.InvLenY };
    }

    /// The signed distance from `point` (in the shape's own space) to each plane: the +x, +y and +z ones in Pos, the
    /// -x, -y and -z ones in Neg
    fn Distances(self: TaperedPlanes, point: Vec3(f32)) PlaneDistances {
        const side_x = -self.SlopeX * point.z - self.MidX;
        const side_y = -self.SlopeY * point.z - self.MidY;
        return .{
            .Pos = .{ .x = (point.x + side_x) * self.InvLenX, .y = (point.y + side_y) * self.InvLenY, .z = point.z - self.HalfDepth },
            .Neg = .{ .x = (-point.x + side_x) * self.InvLenX, .y = (-point.y + side_y) * self.InvLenY, .z = -point.z - self.HalfDepth },
        };
    }
};

const PlaneDistances = struct {
    Pos: Vec3(f32),
    Neg: Vec3(f32),
};

/// How much of a ray is inside the planes clipped so far: from Enter to Exit, and the normal of the plane it went in
/// through last. Every plane cuts it down, the way the slab test does a box's three pairs of walls
const PlaneClip = struct {
    Enter: f32 = -std.math.inf(f32),
    Exit: f32 = std.math.inf(f32),
    EnterNormal: Vec3(f32) = .{ .x = 0, .y = 0, .z = 0 },
    //parallel to a plane and outside it: never inside
    Missed: bool = false,

    /// Cut by one plane: `start` is the ray origin's signed distance to it, `rate` how fast that changes along the
    /// ray, and `normal` its outward normal. Going in (getting more inside) moves Enter up, coming out moves Exit down
    fn Plane(self: PlaneClip, start: f32, rate: f32, normal: Vec3(f32)) PlaneClip {
        var clip = self;
        if (rate < 0) {
            const t = -start / rate;
            if (t > clip.Enter) {
                clip.Enter = t;
                clip.EnterNormal = normal;
            }
        } else if (rate > 0) {
            clip.Exit = @min(clip.Exit, -start / rate);
        } else if (start > 0) {
            clip.Missed = true;
        }
        return clip;
    }
};

/// The ray against a tapered box, every face of it, the same way as rayIMBox: where it goes in, its normal facing back
/// toward the ray, and where it comes out. A ray that starts inside hits at T = 0. No face or UV, like any solid's.
/// A tapered box with no depth is never hit
pub fn rayIMTaperedBox(ray: Ray, shape: ShapeData) HitInfo {
    const planes = TaperedPlanes.Of(shape);
    if (planes.HalfDepth <= 0) return .miss;
    const origin = ShapeLocalPoint(shape, ray.Origin);
    const dir = ShapeLocalDir(shape, ray.Dir);

    //each plane's distance is linear along the ray: where it starts, and how fast it changes (the normal along Dir)
    const start = planes.Distances(origin);
    const pos_x = planes.NormalPosX();
    const neg_x = planes.NormalNegX();
    const pos_y = planes.NormalPosY();
    const neg_y = planes.NormalNegY();
    const clip = (PlaneClip{})
        .Plane(start.Pos.x, pos_x.Dot(dir), pos_x)
        .Plane(start.Neg.x, neg_x.Dot(dir), neg_x)
        .Plane(start.Pos.y, pos_y.Dot(dir), pos_y)
        .Plane(start.Neg.y, neg_y.Dot(dir), neg_y)
        .Plane(start.Pos.z, dir.z, .{ .x = 0, .y = 0, .z = 1 })
        .Plane(start.Neg.z, -dir.z, .{ .x = 0, .y = 0, .z = -1 });

    if (clip.Missed or clip.Enter > clip.Exit or clip.Exit < 0) return .miss;
    if (clip.Enter < 0) {
        return .{ .T = 0, .TExit = clip.Exit, .Normal = ray.Dir.Neg(), .StartedInside = true };
    }
    return .{ .T = clip.Enter, .TExit = clip.Exit, .Normal = ShapeWorldDir(shape, clip.EnterNormal), .StartedInside = false };
}

/// Whether a point on a tapered box is in its edge band: within `edge_width` of one of its 12 edges, measured along the
/// face it's on, the way InIMBoxEdge is for a box. Its faces don't all meet at right angles, so how far a point is from
/// an edge isn't just how far it is from the other face: that's divided by the sine of the angle between the two
/// faces. Two sides that face each other (+x and -x) only meet past a face, where the box would come to a point, so
/// that line is only in reach of a face narrower than the band, which is then all band
pub fn InIMTaperedBoxEdge(point: Vec3(f32), shape: ShapeData, edge_width: f32) bool {
    if (edge_width <= 0) return false;
    const planes = TaperedPlanes.Of(shape);
    const d = planes.Distances(ShapeLocalPoint(shape, point));
    const w = edge_width;

    //the cosine between each pair of planes' normals, from the normals above
    const side_side = planes.SlopeX * planes.SlopeY * planes.InvLenX * planes.InvLenY;
    const x_front = -planes.SlopeX * planes.InvLenX; //+-x with +z, and the negative of it with -z
    const y_front = -planes.SlopeY * planes.InvLenY;
    const x_across = (planes.SlopeX * planes.SlopeX - 1) * planes.InvLenX * planes.InvLenX;
    const y_across = (planes.SlopeY * planes.SlopeY - 1) * planes.InvLenY * planes.InvLenY;

    //the four edges along the sides, the eight round the two faces, then where opposite sides meet
    return NearEdge(d.Pos.x, d.Pos.y, side_side, w) or NearEdge(d.Pos.x, d.Neg.y, side_side, w) or
        NearEdge(d.Neg.x, d.Pos.y, side_side, w) or NearEdge(d.Neg.x, d.Neg.y, side_side, w) or
        NearEdge(d.Pos.x, d.Pos.z, x_front, w) or NearEdge(d.Neg.x, d.Pos.z, x_front, w) or
        NearEdge(d.Pos.x, d.Neg.z, -x_front, w) or NearEdge(d.Neg.x, d.Neg.z, -x_front, w) or
        NearEdge(d.Pos.y, d.Pos.z, y_front, w) or NearEdge(d.Neg.y, d.Pos.z, y_front, w) or
        NearEdge(d.Pos.y, d.Neg.z, -y_front, w) or NearEdge(d.Neg.y, d.Neg.z, -y_front, w) or
        NearEdge(d.Pos.x, d.Neg.x, x_across, w) or NearEdge(d.Pos.y, d.Neg.y, y_across, w);
}

/// Whether a point `a` and `b` from two planes (signed distances) is within `width` of the line where they meet, the
/// cosine of the angle between their normals `cos`. Its distance from that line squared is
/// (a^2 + b^2 - 2ab cos) / sin^2, kept multiplied out so planes that never meet (sin of 0) are never near
fn NearEdge(a: f32, b: f32, cos: f32, width: f32) bool {
    const sin_squared = 1 - cos * cos;
    return a * a + b * b - 2 * a * b * cos < width * width * sin_squared;
}

/// The normal where a ray comes out of a tapered box at `point`, facing back toward the ray the way a hit's normal
/// does: into the solid, the opposite of the outward normal of the plane it is nearest the outside of
pub fn exitNormalIMTaperedBox(point: Vec3(f32), shape: ShapeData) Vec3(f32) {
    const planes = TaperedPlanes.Of(shape);
    const d = planes.Distances(ShapeLocalPoint(shape, point));
    var nearest = d.Pos.x;
    var normal = planes.NormalPosX();
    if (d.Neg.x > nearest) {
        nearest = d.Neg.x;
        normal = planes.NormalNegX();
    }
    if (d.Pos.y > nearest) {
        nearest = d.Pos.y;
        normal = planes.NormalPosY();
    }
    if (d.Neg.y > nearest) {
        nearest = d.Neg.y;
        normal = planes.NormalNegY();
    }
    if (d.Pos.z > nearest) {
        nearest = d.Pos.z;
        normal = .{ .x = 0, .y = 0, .z = 1 };
    }
    if (d.Neg.z > nearest) normal = .{ .x = 0, .y = 0, .z = -1 };
    return ShapeWorldDir(shape, normal).Neg();
}

/// A tapered box's bounding box: around its two faces, which hold all eight of its corners, so it touches the
/// furthest one on every side however it's turned
pub fn aabbIMTaperedBox(shape: ShapeData) Aabb {
    const faces: Vec4(f32) = .FromVector(shape.Params);
    const half_depth = Vec3(f32).FromVector(shape.Size).z;
    const center = ShapeCenter(shape);
    const axis_x = Vec4(f32).FromVector(shape.AxisX).ToVec3();
    const axis_y = Vec4(f32).FromVector(shape.AxisY).ToVec3();
    const axis_z = Vec4(f32).FromVector(shape.AxisZ).ToVec3();
    //each face is a flat rectangle: a box with no depth
    const front = aabbBox(center.AddVec(axis_z.MulScalar(half_depth)), axis_x, axis_y, axis_z, .{ .x = faces.x, .y = faces.y, .z = 0 });
    const back = aabbBox(center.SubVec(axis_z.MulScalar(half_depth)), axis_x, axis_y, axis_z, .{ .x = faces.z, .y = faces.w, .z = 0 });
    return front.Union(back);
}

/// `uv` along a side `size` texels long, kept between its first and last texel's centers: what a blended read clamped
/// to the texture's edge reads anyway, so textures that can't rely on that (the atlas, whose slots have padding
/// round them) keep their reads on their own texels with it
pub fn InsideTexels(uv: f32, size: f32) f32 {
    if (!(size > 0)) return uv;
    const half_texel = 0.5 / size;
    return @min(@max(uv, half_texel), 1.0 - half_texel);
}

/// The most screen pixels a texel is taken to cover (PixelUV). Far past where a texel's blended edge is already well
/// under a pixel, and it keeps a face seen edge on from making the blend infinite
pub const MAX_PIXELS_PER_TEXEL: f32 = 65536.0;

/// How many screen pixels one texel covers along u and v, on a face `face_half_size` world units from its center to
/// its edges that shows `uv_span` of its texture across itself (1 for all of it), where one screen pixel is
/// `pixel_world` world units wide
pub fn PixelsPerTexel(face_half_size: Vec2(f32), uv_span: Vec2(f32), tex_width: u32, tex_height: u32, pixel_world: f32) Vec2(f32) {
    const pixel = @max(pixel_world, 1e-20);
    const texels_x = @max(@abs(uv_span.x) * @as(f32, @floatFromInt(tex_width)), 1e-6);
    const texels_y = @max(@abs(uv_span.y) * @as(f32, @floatFromInt(tex_height)), 1e-6);
    return .{
        .x = 2.0 * face_half_size.x / (texels_x * pixel),
        .y = 2.0 * face_half_size.y / (texels_y * pixel),
    };
}

/// `local_uv` (0 to 1 across the texture) moved so a bilinear read shows each texel as a solid block, blended into
/// the next one only across its last screen pixel: crisp pixel art at any size, with no staircase where a texel lands
/// part way across a pixel ("sharp bilinear"). `pixels_per_texel` from PixelsPerTexel. A texture drawn smaller than
/// its own size (under 1 pixel a texel) is read plain bilinear
pub fn PixelUV(local_uv: Vec2(f32), tex_width: u32, tex_height: u32, pixels_per_texel: Vec2(f32)) Vec2(f32) {
    return .{
        .x = PixelAxis(local_uv.x, @floatFromInt(tex_width), pixels_per_texel.x),
        .y = PixelAxis(local_uv.y, @floatFromInt(tex_height), pixels_per_texel.y),
    };
}

/// PixelUV along one side `size` texels long
fn PixelAxis(uv: f32, size: f32, pixels_per_texel: f32) f32 {
    if (!(size > 0)) return uv;
    //in texels from the first texel's center: a bilinear read at texel + f blends texel and texel + 1 by f
    const t = uv * size - 0.5;
    const texel = @floor(t);
    //f held at 0 or 1 (all one texel) except within half a screen pixel either side of the seam halfway between them
    const sharpness = @min(@max(pixels_per_texel, 1.0), MAX_PIXELS_PER_TEXEL);
    const f = @min(@max((t - texel - 0.5) * sharpness + 0.5, 0.0), 1.0);
    return (texel + f + 0.5) / size;
}

/// `face_uv` (0 to 1 across a shape's face, bottom left (0, 0)) as a spot in the part of the texture the shading
/// covers, TextureUV0 to TextureUV1. The texture still 0 to 1 over itself; the textures' Locate finds it from there
pub fn SurfaceUV(shading_data: SurfShadingData, face_uv: Vec2(f32)) Vec2(f32) {
    //uv0 + (uv1 - uv0) * t. multiplying after the add instead gives uv1 * t, which for a glyph samples everything
    //from the atlas corner to the glyph and paints a patch of other glyphs into this one's box
    const uv0 = Vec2(f32).FromArray(shading_data.TextureUV0);
    return uv0.AddVec(Vec2(f32).FromArray(shading_data.TextureUV1).SubVec(uv0).MulVec(face_uv));
}

/// `glyph_uv` is where in the glyph's box, from rayIMGlyph. TextureUV0/1 are the glyph's
/// bottom-left and top-right in the atlas: textures load flipped so v runs bottom up, the same as
/// the font json's yOrigin bottom, and the same as glyph_uv.
/// `textures` is the texture accessor (TextureCoord) the font's atlas texture is read through.
pub fn GetMSD(glyph_uv: Vec2(f32), atlas_shading_data: SurfShadingData, textures: anytype) f32 {
    const raw_uv = SurfaceUV(atlas_shading_data, glyph_uv);
    const coord = textures.Locate(atlas_shading_data.Texturehandle, raw_uv, atlas_shading_data.TextureWidth, atlas_shading_data.TextureHeight);
    const msd = textures.Sample(coord);
    return Median(msd.x, msd.y, msd.z);
}

fn Median(a: f32, b: f32, c: f32) f32 {
    return @max(@min(a, b), @min(@max(a, b), c));
}
