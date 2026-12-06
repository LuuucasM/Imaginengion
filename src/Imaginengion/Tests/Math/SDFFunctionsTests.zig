const std = @import("std");
const MathTypes = @import("../../Math/MathTypes.zig");
const SDFFunc = @import("../../Math/SDFFunctions.zig");
const RayIntersect = @import("../../Math/RayIntersect.zig");
const Ray = @import("../../Math/CameraRay.zig").Ray;
const ShapeData = @import("../../Renderer/Renderer2D.zig").ShapeData;
const ShapeAxes = @import("../../Renderer/Renderer2D.zig").ShapeAxes;
const Aabb = @import("../../Math/Aabb.zig");
const TextureManager = @import("../../TextureManager/TextureManager.zig");
const AtlasHandle = @import("../../TextureManager/AtlasHandle.zig");
const NO_MASK = @import("../../Renderer/SDFProgram.zig").NO_MASK;
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;

const eps: f32 = 0.0001;

const IDENTITY = Quat(f32){ .w = 1, .x = 0, .y = 0, .z = 0 };

fn MakeQuad(center: Vec3(f32), rotation: Quat(f32), half: Vec3(f32)) ShapeData {
    return MakeRoundedQuad(center, rotation, half, .{ .x = 0, .y = 0, .z = 0, .w = 0 });
}

fn MakeRoundedQuad(center: Vec3(f32), rotation: Quat(f32), half: Vec3(f32), radii: Vec4(f32)) ShapeData {
    const axes = ShapeAxes(center, rotation);
    return .{
        .AxisX = axes[0],
        .AxisY = axes[1],
        .AxisZ = axes[2],
        .Size = half.ToArray(),
        .Params = radii.ToArray(),
        .Type = .Quad,
        .MaskIndex = NO_MASK,
        .SurfaceIndex = 0,
        .Flags = 0,
    };
}

fn ExpectVec3(expected: Vec3(f32), actual: Vec3(f32)) !void {
    try std.testing.expectApproxEqAbs(expected.x, actual.x, eps);
    try std.testing.expectApproxEqAbs(expected.y, actual.y, eps);
    try std.testing.expectApproxEqAbs(expected.z, actual.z, eps);
}

//gradBox, through normalRoundedBox with no rounding

test "gradBox on each face points out of that face" {
    const half = Vec3(f32){ .x = 1, .y = 2, .z = 3 };
    try ExpectVec3(.{ .x = 1, .y = 0, .z = 0 }, SDFFunc.normalRoundedBox(.{ .x = 1, .y = 0.5, .z = 0.5 }, half, 0));
    try ExpectVec3(.{ .x = -1, .y = 0, .z = 0 }, SDFFunc.normalRoundedBox(.{ .x = -1, .y = 0.5, .z = 0.5 }, half, 0));
    try ExpectVec3(.{ .x = 0, .y = -1, .z = 0 }, SDFFunc.normalRoundedBox(.{ .x = 0.5, .y = -2, .z = 0.5 }, half, 0));
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, SDFFunc.normalRoundedBox(.{ .x = 0.5, .y = 0.5, .z = 3 }, half, 0));
}

test "gradBox just outside and just inside a face agree" {
    const half = Vec3(f32){ .x = 1, .y = 1, .z = 0.001 };
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, SDFFunc.normalRoundedBox(.{ .x = 0.3, .y = -0.4, .z = 0.0015 }, half, 0));
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, SDFFunc.normalRoundedBox(.{ .x = 0.3, .y = -0.4, .z = 0.0005 }, half, 0));
}

test "gradBox past an edge blends the two faces" {
    const d = std.math.sqrt1_2;
    try ExpectVec3(.{ .x = d, .y = d, .z = 0 }, SDFFunc.normalRoundedBox(.{ .x = 1.1, .y = 1.1, .z = 0 }, .{ .x = 1, .y = 1, .z = 1 }, 0));
}

//==================================rayIM==================================

fn MakeGlyph(center: Vec3(f32), rotation: Quat(f32), half: Vec3(f32)) ShapeData {
    const axes = ShapeAxes(center, rotation);
    return .{
        .AxisX = axes[0],
        .AxisY = axes[1],
        .AxisZ = axes[2],
        .Size = half.ToArray(),
        .Params = .{ 0, 0, 0, 0 },
        .Type = .Glyph,
        .MaskIndex = NO_MASK,
        .SurfaceIndex = 0,
        .Flags = 0,
    };
}

test "rayIMQuad front and back" {
    const quad = MakeQuad(.{ .x = 1, .y = 2, .z = 3 }, IDENTITY, .{ .x = 1, .y = 1, .z = SDFFunc.THICKNESS_2D });

    const front = SDFFunc.rayIMQuad(.{ .Origin = .{ .x = 1.5, .y = 2.5, .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } }, quad);
    try std.testing.expectEqual(RayIntersect.BoxFace.PosZ, front.Face.?);
    try std.testing.expectApproxEqAbs(@as(f32, 7 - SDFFunc.THICKNESS_2D), front.T, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), front.UV.x, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), front.UV.y, eps);

    //the marcher turns this one down, only fronts are drawn
    const back = SDFFunc.rayIMQuad(.{ .Origin = .{ .x = 1.5, .y = 2.5, .z = -10 }, .Dir = .{ .x = 0, .y = 0, .z = 1 } }, quad);
    try std.testing.expectEqual(RayIntersect.BoxFace.NegZ, back.Face.?);
}

test "rayIMGlyph box is centered on its position and turns with it" {
    //a quarter turn about z lays the glyph's 0.5 tall side along world x and its 0.25 wide side along world y
    const rotation = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, std.math.pi / 2.0);
    const glyph = MakeGlyph(.{ .x = 2, .y = 0.5, .z = 0 }, rotation, .{ .x = 0.25, .y = 0.5, .z = SDFFunc.THICKNESS_2D });

    const center = SDFFunc.rayIMGlyph(.{ .Origin = .{ .x = 2, .y = 0.5, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } }, glyph);
    try std.testing.expectEqual(RayIntersect.BoxFace.PosZ, center.Face.?);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), center.UV.x, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), center.UV.y, eps);
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, center.Normal);

    //turned, it reaches 0.5 either way along x but only 0.25 along y
    try std.testing.expect(SDFFunc.rayIMGlyph(.{ .Origin = .{ .x = 2.4, .y = 0.5, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } }, glyph).IsHit());
    try std.testing.expect(!SDFFunc.rayIMGlyph(.{ .Origin = .{ .x = 2, .y = 0.1, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } }, glyph).IsHit());

    //and the box agrees with the distance the march uses
    const point = Vec3(f32){ .x = 2, .y = 0.5, .z = 5 - center.T };
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdIMGlyph(point, glyph), eps);
}

test "opRound pushes the surface out by the radius" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), SDFFunc.opRound(1.0, 0.25), eps);
    try std.testing.expectApproxEqAbs(@as(f32, -0.25), SDFFunc.opRound(0.0, 0.25), eps);
}

test "sdRoundedBox keeps the flat faces where the plain box has them" {
    const half = Vec3(f32){ .x = 1, .y = 1, .z = 1 };
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdRoundedBox(.{ .x = 0, .y = 0, .z = 1 }, half, 0.25), eps);
    //a plain box's corner is cut away, by sqrt(3) * 0.25 - 0.25 along the diagonal
    try std.testing.expectApproxEqAbs(@sqrt(@as(f32, 3)) * 0.25 - 0.25, SDFFunc.sdRoundedBox(.{ .x = 1, .y = 1, .z = 1 }, half, 0.25), eps);
}

test "sdRoundedBox and normalRoundedBox agree with RayRoundedBox" {
    var prng = std.Random.DefaultPrng.init(0x0B0C5D0F);
    const random = prng.random();

    var hits: usize = 0;
    for (0..500) |_| {
        const half = Vec3(f32){ .x = 0.2 + random.float(f32) * 2, .y = 0.2 + random.float(f32) * 2, .z = 0.2 + random.float(f32) * 2 };
        const radius = random.float(f32) * @min(half.x, @min(half.y, half.z));

        const offset = Vec3(f32){ .x = random.float(f32) - 0.5, .y = random.float(f32) - 0.5, .z = random.float(f32) - 0.5 };
        const origin = offset.Dir().MulScalar(8);
        const target = Vec3(f32){ .x = random.float(f32) * 3 - 1.5, .y = random.float(f32) * 3 - 1.5, .z = random.float(f32) * 3 - 1.5 };
        const ray = Ray{ .Origin = origin, .Dir = target.SubVec(origin).Dir() };

        const hit = RayIntersect.RayRoundedBox(ray, .{ .x = 0, .y = 0, .z = 0 }, IDENTITY, half, radius);
        if (!hit.IsHit()) continue;
        hits += 1;

        const point = ray.Origin.AddVec(ray.Dir.MulScalar(hit.T));
        try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdRoundedBox(point, half, radius), 0.001);
        try std.testing.expectApproxEqAbs(@as(f32, 1), SDFFunc.normalRoundedBox(point, half, radius).Dot(hit.Normal), 0.001);
    }
    try std.testing.expect(hits > 100);
}

test "sdRoundedBox2D rounds each corner by its own radius" {
    const half = Vec2(f32){ .x = 1, .y = 1 };
    //only the top right is rounded, iq's radii.x
    const radii = Vec4(f32){ .x = 0.5, .y = 0, .z = 0, .w = 0 };
    const cut = @sqrt(@as(f32, 2)) * 0.5 - 0.5;
    try std.testing.expectApproxEqAbs(cut, SDFFunc.sdRoundedBox2D(.{ .x = 1, .y = 1 }, half, radii), eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdRoundedBox2D(.{ .x = -1, .y = 1 }, half, radii), eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdRoundedBox2D(.{ .x = 1, .y = -1 }, half, radii), eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdRoundedBox2D(.{ .x = -1, .y = -1 }, half, radii), eps);
}

test "opExtrusion keeps the 2D shape and adds the thickness" {
    const half = Vec2(f32){ .x = 1, .y = 1 };
    const radii = Vec4(f32){ .x = 0.25, .y = 0.25, .z = 0.25, .w = 0.25 };
    const front = Vec3(f32){ .x = 0.2, .y = 0.3, .z = 0.1 };
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.opExtrusion(front, SDFFunc.sdRoundedBox2D(.{ .x = front.x, .y = front.y }, half, radii), 0.1), eps);
    //straight out past the rounded side, level with the slab, is only the 2D distance
    const side = Vec3(f32){ .x = 1.5, .y = 0, .z = 0.05 };
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), SDFFunc.opExtrusion(side, SDFFunc.sdRoundedBox2D(.{ .x = side.x, .y = side.y }, half, radii), 0.1), eps);
}

test "opExtrusion of sdRoundedBox2D and normalExtrusion agree with RayRoundedBox2D" {
    var prng = std.Random.DefaultPrng.init(0x0E0B2D0F);
    const random = prng.random();

    var hits: usize = 0;
    for (0..1000) |n| {
        const half = Vec3(f32){ .x = 0.2 + random.float(f32) * 2, .y = 0.2 + random.float(f32) * 2, .z = if (n % 3 == 0) SDFFunc.THICKNESS_2D else 0.05 + random.float(f32) };
        const max_r = @min(half.x, half.y);
        const radii = Vec4(f32){ .x = random.float(f32) * max_r, .y = random.float(f32) * max_r, .z = random.float(f32) * max_r, .w = random.float(f32) * max_r };

        const offset = Vec3(f32){ .x = random.float(f32) - 0.5, .y = random.float(f32) - 0.5, .z = random.float(f32) - 0.5 };
        const origin = offset.Dir().MulScalar(8);
        const target = Vec3(f32){ .x = random.float(f32) * 3 - 1.5, .y = random.float(f32) * 3 - 1.5, .z = (random.float(f32) * 2 - 1) * half.z };
        const ray = Ray{ .Origin = origin, .Dir = target.SubVec(origin).Dir() };

        const hit = RayIntersect.RayRoundedBox2D(ray, .{ .x = 0, .y = 0, .z = 0 }, IDENTITY, half, radii);
        if (!hit.IsHit()) continue;

        const point = ray.Origin.AddVec(ray.Dir.MulScalar(hit.T));
        const point_2d = Vec2(f32){ .x = point.x, .y = point.y };
        const half_2d = Vec2(f32){ .x = half.x, .y = half.y };
        const distance_2d = SDFFunc.sdRoundedBox2D(point_2d, half_2d, radii);
        try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.opExtrusion(point, distance_2d, half.z), 0.001);

        //where the side meets the front the two are an edge apart, and either normal is fair
        if (@abs(distance_2d) < 0.001 and @abs(@abs(point.z) - half.z) < 0.001) continue;
        hits += 1;

        const normal = SDFFunc.normalExtrusion(point, distance_2d, SDFFunc.normalRoundedBox2D(point_2d, half_2d, radii), half.z);
        try std.testing.expectApproxEqAbs(@as(f32, 1), normal.Dot(hit.Normal), 0.001);
    }
    try std.testing.expect(hits > 200);
}

//a quad as the marcher sees it: a rounded plate, and its border band

test "a quad with square corners is exactly the plain box, and rounding only cuts the corners" {
    const half = Vec3(f32){ .x = 2, .y = 1, .z = SDFFunc.THICKNESS_2D };
    const square = MakeQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, half);
    const rounded = MakeRoundedQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, half, .{ .x = 0.5, .y = 0.5, .z = 0.5, .w = 0.5 });

    //in front of the middle, and off the right edge: rounding changes neither
    for ([_]Vec3(f32){ .{ .x = 0, .y = 0, .z = 3 }, .{ .x = 3, .y = 0, .z = 0 } }) |point| {
        try std.testing.expectApproxEqAbs(@as(f32, point.x + point.z - (if (point.x > 0) half.x else half.z)), SDFFunc.sdIMQuad(point, square), eps);
        try std.testing.expectApproxEqAbs(SDFFunc.sdIMQuad(point, square), SDFFunc.sdIMQuad(point, rounded), eps);
    }

    //just inside the square corner is on the square quad, but outside the rounded one
    const corner = Vec3(f32){ .x = 1.95, .y = 0.95, .z = 0 };
    try std.testing.expect(SDFFunc.sdIMQuad(corner, square) <= 0);
    try std.testing.expect(SDFFunc.sdIMQuad(corner, rounded) > 0);
}

test "the border band runs along the edge, round the rounded corners, and only as wide as the border" {
    const half = Vec3(f32){ .x = 2, .y = 1, .z = SDFFunc.THICKNESS_2D };
    const quad = MakeRoundedQuad(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, half, .{ .x = 0.5, .y = 0.5, .z = 0.5, .w = 0.5 });
    const border: f32 = 0.1;

    try std.testing.expect(SDFFunc.InIMQuadBorder(.{ .x = 1.95, .y = 0, .z = 0 }, quad, border));
    try std.testing.expect(!SDFFunc.InIMQuadBorder(.{ .x = 1.85, .y = 0, .z = 0 }, quad, border));
    try std.testing.expect(!SDFFunc.InIMQuadBorder(.{ .x = 0, .y = 0, .z = 0 }, quad, border));
    //on the curve of the top right corner, whose center is (1.5, 0.5), 0.05 in from it
    const along_curve = Vec3(f32){ .x = 1.5 + 0.45 * 0.7071, .y = 0.5 + 0.45 * 0.7071, .z = 0 };
    try std.testing.expect(SDFFunc.InIMQuadBorder(along_curve, quad, border));

    //no border: nothing is in it
    try std.testing.expect(!SDFFunc.InIMQuadBorder(.{ .x = 1.99, .y = 0, .z = 0 }, quad, 0));
}

//==================================combining==================================

test "opIntersection is inside only where both are" {
    try std.testing.expectEqual(@as(f32, 2), SDFFunc.opIntersection(-1, 2));
    try std.testing.expectEqual(@as(f32, -1), SDFFunc.opIntersection(-1, -3));
}

//==================================a shape's own space==================================

test "a shape's axes take a world point into its own space, and a direction there and back" {
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 1, .y = -2, .z = 0.5 }).Dir(), 1.1);
    const center = Vec3(f32){ .x = 3, .y = -1, .z = 2 };
    const shape = MakeQuad(center, rotation, .{ .x = 1, .y = 1, .z = SDFFunc.THICKNESS_2D });

    //a point that is `local` in the shape's space is the center plus `local` turned by the shape
    const local = Vec3(f32){ .x = 0.4, .y = -0.7, .z = 0.2 };
    try ExpectVec3(local, SDFFunc.ShapeLocalPoint(shape, center.AddVec(local.QuatRotate(rotation))));
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 0 }, SDFFunc.ShapeLocalPoint(shape, center));

    //directions turn the same way, aren't moved by the center, and come back out as they went in
    try ExpectVec3(.{ .x = 1, .y = 0, .z = 0 }, SDFFunc.ShapeLocalDir(shape, (Vec3(f32){ .x = 1, .y = 0, .z = 0 }).QuatRotate(rotation)));
    const dir = (Vec3(f32){ .x = -0.3, .y = 0.8, .z = 0.5 }).Dir();
    try ExpectVec3(dir, SDFFunc.ShapeWorldDir(shape, SDFFunc.ShapeLocalDir(shape, dir)));
}

test "a turned quad's ray hit and distance agree with a quaternion turned one" {
    //the precomputed axes have to put the quad where RayRoundedBox2D with its center and rotation does
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.2, .y = 1, .z = -0.4 }).Dir(), 0.6);
    const center = Vec3(f32){ .x = -1, .y = 0.5, .z = 0.3 };
    const half = Vec3(f32){ .x = 1.5, .y = 0.75, .z = SDFFunc.THICKNESS_2D };
    const radii = Vec4(f32){ .x = 0.2, .y = 0.1, .z = 0.3, .w = 0 };
    const quad = MakeRoundedQuad(center, rotation, half, radii);

    const ray = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 8 }, .Dir = center.SubVec(.{ .x = 0, .y = 0, .z = 8 }).Dir() };
    const expected = RayIntersect.RayRoundedBox2D(ray, center, rotation, half, radii);
    const actual = SDFFunc.rayIMQuad(ray, quad);
    try std.testing.expect(expected.IsHit() and actual.IsHit());
    try std.testing.expectApproxEqAbs(expected.T, actual.T, eps);
    try ExpectVec3(expected.Normal, actual.Normal);
    try std.testing.expectEqual(expected.Face, actual.Face);

    const point = ray.Origin.AddVec(ray.Dir.MulScalar(actual.T));
    try std.testing.expectApproxEqAbs(@as(f32, 0), SDFFunc.sdIMQuad(point, quad), 0.001);
}

//==================================bounding boxes==================================

/// The 8 corners of a box of `half` around `center`, turned by `rotation`
fn BoxCorners(center: Vec3(f32), rotation: Quat(f32), half: Vec3(f32)) [8]Vec3(f32) {
    var corners: [8]Vec3(f32) = undefined;
    for (&corners, 0..) |*corner, i| {
        const local = Vec3(f32){
            .x = if (i & 1 != 0) half.x else -half.x,
            .y = if (i & 2 != 0) half.y else -half.y,
            .z = if (i & 4 != 0) half.z else -half.z,
        };
        corner.* = center.AddVec(local.QuatRotate(rotation));
    }
    return corners;
}

fn Axis(rotation: Quat(f32), x: f32, y: f32, z: f32) Vec3(f32) {
    return (Vec3(f32){ .x = x, .y = y, .z = z }).QuatRotate(rotation);
}

test "an unturned box's bounding box is its center plus and minus its half extents" {
    const center = Vec3(f32){ .x = 2, .y = -1, .z = 3 };
    const half = Vec3(f32){ .x = 1, .y = 0.5, .z = 2 };
    const bounds = SDFFunc.aabbBox(center, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 }, half);
    try ExpectVec3(center.SubVec(half), bounds.Min);
    try ExpectVec3(center.AddVec(half), bounds.Max);
}

test "a turned box's bounding box holds all its corners and touches one on every side" {
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = -1, .z = 0.7 }).Dir(), 0.9);
    const center = Vec3(f32){ .x = -1, .y = 2, .z = 0.5 };
    const half = Vec3(f32){ .x = 1.5, .y = 0.4, .z = 0.8 };
    const bounds = SDFFunc.aabbBox(center, Axis(rotation, 1, 0, 0), Axis(rotation, 0, 1, 0), Axis(rotation, 0, 0, 1), half);
    //the box around the corners themselves: holding every corner, and reaching one on every side, is being exactly it
    var around_corners = Aabb.empty;
    for (BoxCorners(center, rotation, half)) |corner| around_corners = around_corners.Union(.{ .Min = corner, .Max = corner });
    try ExpectVec3(around_corners.Min, bounds.Min);
    try ExpectVec3(around_corners.Max, bounds.Max);
}

test "a thin plate facing the camera keeps its thickness in its bounding box" {
    const quad = MakeQuad(.{ .x = 0, .y = 0, .z = 5 }, IDENTITY, .{ .x = 2, .y = 1, .z = SDFFunc.THICKNESS_2D });
    const bounds = SDFFunc.aabbIMQuad(quad);
    try std.testing.expectApproxEqAbs(@as(f32, 2 * SDFFunc.THICKNESS_2D), bounds.Max.z - bounds.Min.z, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 4), bounds.Max.x - bounds.Min.x, eps);
}

test "a shape's bounding box comes from its axes the same as from its center and rotation" {
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 1, .y = 0.5, .z = -0.2 }).Dir(), 2.1);
    const center = Vec3(f32){ .x = 4, .y = -3, .z = 1 };
    const half = Vec3(f32){ .x = 0.6, .y = 1.2, .z = SDFFunc.THICKNESS_2D };
    const expected = SDFFunc.aabbBox(center, Axis(rotation, 1, 0, 0), Axis(rotation, 0, 1, 0), Axis(rotation, 0, 0, 1), half);

    const quad = MakeRoundedQuad(center, rotation, half, .{ .x = 0.2, .y = 0.2, .z = 0.2, .w = 0.2 });
    try ExpectVec3(center, SDFFunc.ShapeCenter(quad));
    for ([_]Aabb{ SDFFunc.aabbIMQuad(quad), SDFFunc.aabbIMShape(quad), SDFFunc.aabbIMShape(MakeGlyph(center, rotation, half)) }) |bounds| {
        try ExpectVec3(expected.Min, bounds.Min);
        try ExpectVec3(expected.Max, bounds.Max);
    }
}

test "the sharp ops: union is the nearer, intersection the further, subtraction a outside b" {
    try std.testing.expectEqual(@as(f32, -1), SDFFunc.opUnion(-1, 2));
    try std.testing.expectEqual(@as(f32, 2), SDFFunc.opIntersection(-1, 2));
    //inside a and inside the cutter: cut out, so outside
    try std.testing.expectEqual(@as(f32, 0.5), SDFFunc.opSubtraction(-1, -0.5));
    //inside a, outside the cutter: kept
    try std.testing.expectEqual(@as(f32, -1), SDFFunc.opSubtraction(-1, 3));
}

test "a smoothness of 0 is the sharp op, with all of whichever side wins" {
    const pairs = [_][2]f32{ .{ -1, 2 }, .{ 3, 0.5 }, .{ 0.25, 0.25 }, .{ -2, -3 } };
    for (pairs) |pair| {
        const a = pair[0];
        const b = pair[1];
        const join = SDFFunc.opSmoothUnion(a, b, 0);
        try std.testing.expectEqual(SDFFunc.opUnion(a, b), join.D);
        try std.testing.expectEqual(@as(f32, if (a <= b) 0 else 1), join.W);
        try std.testing.expectEqual(SDFFunc.opSubtraction(a, b), SDFFunc.opSmoothSubtraction(a, b, 0).D);
        try std.testing.expectEqual(SDFFunc.opIntersection(a, b), SDFFunc.opSmoothIntersection(a, b, 0).D);
    }
}

test "a smooth union fills in by the smoothness where the two tie, half each, and not at all 4 times it apart" {
    const tie = SDFFunc.opSmoothUnion(1, 1, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), tie.D, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), tie.W, eps);

    const apart = SDFFunc.opSmoothUnion(1, 3, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), apart.D, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0), apart.W, eps);

    //nearer b, so mostly b
    const leaning = SDFFunc.opSmoothUnion(1.5, 1, 0.5);
    try std.testing.expect(leaning.D < 1);
    try std.testing.expect(leaning.W > 0.5 and leaning.W < 1);
}

test "smooth subtraction and intersection round the edge the other way, pushing the surface in" {
    //on both surfaces at once: the sharp ops say 0, the rounded edge is further out of the shape
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), SDFFunc.opSmoothIntersection(0, 0, 0.5).D, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), SDFFunc.opSmoothSubtraction(0, 0, 0.5).D, eps);
}

//solids: a box and a sphere drawn whole, and where a ray comes out of one

fn MakeSolid(shape_type: @import("../../Renderer/Renderer.zig").ShapeType, center: Vec3(f32), rotation: Quat(f32), size: Vec3(f32)) ShapeData {
    var shape = MakeQuad(center, rotation, size);
    shape.Type = shape_type;
    return shape;
}

test "a moved and turned sphere is hit where the plain one is" {
    const center = Vec3(f32){ .x = 2, .y = -1, .z = 0.5 };
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 1, .y = 2, .z = -0.5 }).Dir(), 0.8);
    const sphere = MakeSolid(.Sphere, center, rotation, .{ .x = 1.5, .y = 1.5, .z = 1.5 });
    const ray = Ray{ .Origin = .{ .x = 0, .y = 0, .z = 10 }, .Dir = (Vec3(f32){ .x = 0.15, .y = -0.1, .z = -1 }).Dir() };

    const expected = RayIntersect.RaySphere(ray, center, 1.5);
    const hit = SDFFunc.rayIMSphere(ray, sphere);
    try std.testing.expect(hit.IsHit());
    try std.testing.expectApproxEqAbs(expected.T, hit.T, eps);
    try std.testing.expectApproxEqAbs(expected.TExit, hit.TExit, eps);
    try ExpectVec3(expected.Normal, hit.Normal);
}

test "where a ray comes out of a solid, its normal faces back toward the ray, into the solid" {
    const rotation = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, 0.3);
    const box = MakeSolid(.Box, .{ .x = 0, .y = 0, .z = 0 }, rotation, .{ .x = 1, .y = 2, .z = 1 });
    //out through the bottom face, z = -1, whatever the turn about z
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, SDFFunc.exitNormalIMBox(.{ .x = 0.2, .y = 0.3, .z = -1 }, box));

    const sphere = MakeSolid(.Sphere, .{ .x = 1, .y = 0, .z = 0 }, IDENTITY, .{ .x = 2, .y = 2, .z = 2 });
    try ExpectVec3(.{ .x = -1, .y = 0, .z = 0 }, SDFFunc.exitNormalIMSphere(.{ .x = 3, .y = 0, .z = 0 }, sphere));
}

test "a solid's bounding box is its Size around its center, a sphere's exactly its radius on every side" {
    const sphere = MakeSolid(.Sphere, .{ .x = 1, .y = 2, .z = 3 }, IDENTITY, .{ .x = 0.5, .y = 0.5, .z = 0.5 });
    const bounds = SDFFunc.aabbIMShape(sphere);
    try ExpectVec3(.{ .x = 0.5, .y = 1.5, .z = 2.5 }, bounds.Min);
    try ExpectVec3(.{ .x = 1.5, .y = 2.5, .z = 3.5 }, bounds.Max);
}

test "a box's edge band is near two of its faces at once, whichever face the point is on and however it's turned" {
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = 1, .z = -0.2 }).Dir(), 0.7);
    const center = Vec3(f32){ .x = 1, .y = -2, .z = 0.5 };
    const box = MakeSolid(.Box, center, rotation, .{ .x = 1, .y = 2, .z = 0.5 });
    const Point = struct {
        fn At(c: Vec3(f32), r: Quat(f32), local: Vec3(f32)) Vec3(f32) {
            return c.AddVec(local.QuatRotate(r));
        }
    };
    //on the front face (z = 0.5): its middle, near its x edge, near its y edge, and near the corner
    try std.testing.expect(!SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 0, .y = 0, .z = 0.5 }), box, 0.1));
    try std.testing.expect(SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 0.95, .y = 0, .z = 0.5 }), box, 0.1));
    try std.testing.expect(SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 0, .y = -1.95, .z = 0.5 }), box, 0.1));
    try std.testing.expect(SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = -0.95, .y = 1.95, .z = 0.5 }), box, 0.1));
    //just outside the band
    try std.testing.expect(!SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 0.85, .y = 0, .z = 0.5 }), box, 0.1));
    //on a side face (x = 1): near the back edge, and its middle
    try std.testing.expect(SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 1, .y = 0.3, .z = -0.45 }), box, 0.1));
    try std.testing.expect(!SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 1, .y = 0.3, .z = 0 }), box, 0.1));
    //no band at all
    try std.testing.expect(!SDFFunc.InIMBoxEdge(Point.At(center, rotation, .{ .x = 1, .y = 2, .z = 0.5 }), box, 0));
}

test "a sphere's rim band is where the ray passes near its outline, from any side" {
    const sphere = MakeSolid(.Sphere, .{ .x = 0, .y = 0, .z = -5 }, IDENTITY, .{ .x = 2, .y = 2, .z = 2 });
    const down = Vec3(f32){ .x = 0, .y = 0, .z = -1 };
    try std.testing.expect(!SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = down }, sphere, 0.2));
    try std.testing.expect(!SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 1.75, .y = 0, .z = 0 }, .Dir = down }, sphere, 0.2));
    try std.testing.expect(SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 0, .y = -1.85, .z = 0 }, .Dir = down }, sphere, 0.2));
    //sideways, from inside it: the same distance from its center decides
    const across = Vec3(f32){ .x = 1, .y = 0, .z = 0 };
    try std.testing.expect(SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 0, .y = 1.9, .z = -5 }, .Dir = across }, sphere, 0.2));
    try std.testing.expect(!SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 0, .y = 0.5, .z = -5 }, .Dir = across }, sphere, 0.2));
    //a band as wide as the radius is all of it, and none is nothing
    try std.testing.expect(SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = down }, sphere, 2));
    try std.testing.expect(!SDFFunc.InIMSphereRim(.{ .Origin = .{ .x = 0, .y = -1.85, .z = 0 }, .Dir = down }, sphere, 0));
}

//tapered boxes: a box whose face at +z and face at -z can be different sizes

/// A tapered box: the face at +z `front` (half width and height), the face at -z `back`, `half_depth` either side of
/// its center, the way SDFFunctions reads one
fn MakeTaperedBox(center: Vec3(f32), rotation: Quat(f32), front: Vec2(f32), back: Vec2(f32), half_depth: f32) ShapeData {
    var shape = MakeSolid(.TaperedBox, center, rotation, .{ .x = @max(front.x, back.x), .y = @max(front.y, back.y), .z = half_depth });
    shape.Params = .{ front.x, front.y, back.x, back.y };
    return shape;
}

/// A point given in a shape's own space, in world space
fn WorldPoint(center: Vec3(f32), rotation: Quat(f32), local: Vec3(f32)) Vec3(f32) {
    return center.AddVec(local.QuatRotate(rotation));
}

const SKEW_CENTER = Vec3(f32){ .x = 1, .y = -2, .z = 0.5 };
fn SkewRotation() Quat(f32) {
    return Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = 1, .z = -0.2 }).Dir(), 0.7);
}

test "a tapered box with both faces the same is hit, left and banded exactly like a box" {
    const rotation = SkewRotation();
    const half = Vec3(f32){ .x = 1, .y = 2, .z = 0.5 };
    const box = MakeSolid(.Box, SKEW_CENTER, rotation, half);
    const tapered = MakeTaperedBox(SKEW_CENTER, rotation, .{ .x = 1, .y = 2 }, .{ .x = 1, .y = 2 }, 0.5);

    const rays = [_]Ray{
        //in through a face from far off, and out the other side
        .{ .Origin = SKEW_CENTER.AddVec(.{ .x = 0.2, .y = 0.1, .z = 10 }), .Dir = (Vec3(f32){ .x = 0.05, .y = -0.02, .z = -1 }).Dir() },
        .{ .Origin = SKEW_CENTER.AddVec(.{ .x = -8, .y = 0.3, .z = 0.1 }), .Dir = (Vec3(f32){ .x = 1, .y = 0.01, .z = 0.02 }).Dir() },
        //starting inside
        .{ .Origin = SKEW_CENTER, .Dir = (Vec3(f32){ .x = 0.3, .y = 0.6, .z = -0.2 }).Dir() },
        //pointing away, and passing by
        .{ .Origin = SKEW_CENTER.AddVec(.{ .x = 0, .y = 0, .z = 10 }), .Dir = .{ .x = 0, .y = 0, .z = 1 } },
        .{ .Origin = SKEW_CENTER.AddVec(.{ .x = 6, .y = 0, .z = 10 }), .Dir = .{ .x = 0, .y = 0, .z = -1 } },
    };
    for (rays) |ray| {
        const expected = SDFFunc.rayIMBox(ray, box);
        const hit = SDFFunc.rayIMTaperedBox(ray, tapered);
        try std.testing.expectEqual(expected.IsHit(), hit.IsHit());
        if (!expected.IsHit()) continue;
        try std.testing.expectEqual(expected.StartedInside, hit.StartedInside);
        try std.testing.expectApproxEqAbs(expected.T, hit.T, eps);
        try std.testing.expectApproxEqAbs(expected.TExit, hit.TExit, eps);
        try ExpectVec3(expected.Normal, hit.Normal);
    }

    //leaving through the middle of each face
    const faces = [_]Vec3(f32){ .{ .x = 1, .y = 0.3, .z = 0.1 }, .{ .x = -1, .y = 0.3, .z = 0.1 }, .{ .x = 0.2, .y = 2, .z = 0.1 }, .{ .x = 0.2, .y = -2, .z = 0.1 }, .{ .x = 0.2, .y = 0.3, .z = 0.5 }, .{ .x = 0.2, .y = 0.3, .z = -0.5 } };
    for (faces) |local| {
        const point = WorldPoint(SKEW_CENTER, rotation, local);
        try ExpectVec3(SDFFunc.exitNormalIMBox(point, box), SDFFunc.exitNormalIMTaperedBox(point, tapered));
    }

    //the same points the box's band test uses: in, out, and near each kind of edge
    const band_points = [_]Vec3(f32){ .{ .x = 0, .y = 0, .z = 0.5 }, .{ .x = 0.95, .y = 0, .z = 0.5 }, .{ .x = 0, .y = -1.95, .z = 0.5 }, .{ .x = -0.95, .y = 1.95, .z = 0.5 }, .{ .x = 0.85, .y = 0, .z = 0.5 }, .{ .x = 1, .y = 0.3, .z = -0.45 }, .{ .x = 1, .y = 0.3, .z = 0 } };
    for (band_points) |local| {
        const point = WorldPoint(SKEW_CENTER, rotation, local);
        try std.testing.expectEqual(SDFFunc.InIMBoxEdge(point, box, 0.1), SDFFunc.InIMTaperedBoxEdge(point, tapered, 0.1));
    }

    const expected_bounds = SDFFunc.aabbIMShape(box);
    const bounds = SDFFunc.aabbIMTaperedBox(tapered);
    try ExpectVec3(expected_bounds.Min, bounds.Min);
    try ExpectVec3(expected_bounds.Max, bounds.Max);
}

//the one used below: 1 by 0.5 at +z, 3 by 1.5 at -z, 1 either side of the middle. Halfway its half size is 2 by 1, and
//each side leans out 1 (x) or 0.5 (y) for every unit toward -z
const TAPER_FRONT = Vec2(f32){ .x = 1, .y = 0.5 };
const TAPER_BACK = Vec2(f32){ .x = 3, .y = 1.5 };

test "a ray goes into a tapered box through the face or leaning side it meets first, and out through another" {
    const shape = MakeTaperedBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, TAPER_FRONT, TAPER_BACK, 1);

    //straight down the middle: in the small face, out the big one
    const down = SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 0, .y = 0, .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } }, shape);
    try std.testing.expectApproxEqAbs(@as(f32, 9), down.T, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 11), down.TExit, eps);
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, down.Normal);

    //across the middle: in through the -x side where it is 2 out, whose normal leans toward +z
    const across = SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = -10, .y = 0, .z = 0 }, .Dir = .{ .x = 1, .y = 0, .z = 0 } }, shape);
    try std.testing.expectApproxEqAbs(@as(f32, 8), across.T, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 12), across.TExit, eps);
    try ExpectVec3((Vec3(f32){ .x = -1, .y = 0, .z = 1 }).Dir(), across.Normal);

    //at x = 2.5: past the side near the small face, inside it near the big one
    const toward_y = Vec3(f32){ .x = 0, .y = 1, .z = 0 };
    try std.testing.expect(!SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 2.5, .y = -10, .z = 0.9 }, .Dir = toward_y }, shape).IsHit());
    try std.testing.expect(SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 2.5, .y = -10, .z = -0.9 }, .Dir = toward_y }, shape).IsHit());

    //from inside: hit straight away, out where it leaves
    const inside = SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = .{ .x = 0, .y = 0, .z = 1 } }, shape);
    try std.testing.expect(inside.StartedInside);
    try std.testing.expectEqual(@as(f32, 0), inside.T);
    try std.testing.expectApproxEqAbs(@as(f32, 1), inside.TExit, eps);

    //pointing away
    try std.testing.expect(!SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 0, .y = 0, .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = 1 } }, shape).IsHit());
}

test "a camera's view as a tapered box: from the camera, every ray inside its spread goes in the near face and out the far one" {
    //looking down -z from the origin, taking in 0.8 across and 0.5 up for every unit ahead, from 1 to 3 ahead
    const spread = Vec2(f32){ .x = 0.8, .y = 0.5 };
    const view = MakeTaperedBox(.{ .x = 0, .y = 0, .z = -2 }, IDENTITY, spread, spread.MulScalar(3), 1);

    const inside = (Vec3(f32){ .x = 0.3, .y = -0.2, .z = -1 }).Dir();
    const hit = SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = inside }, view);
    try std.testing.expect(hit.IsHit() and !hit.StartedInside);
    //along a ray, a unit of z ahead is 1 / -dir.z of it
    try std.testing.expectApproxEqAbs(1 / -inside.z, hit.T, eps);
    try std.testing.expectApproxEqAbs(3 / -inside.z, hit.TExit, eps);
    try ExpectVec3(.{ .x = 0, .y = 0, .z = 1 }, hit.Normal);

    //just past its spread across, and up: never in it, however far ahead
    try std.testing.expect(!SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = (Vec3(f32){ .x = 0.85, .y = 0, .z = -1 }).Dir() }, view).IsHit());
    try std.testing.expect(!SDFFunc.rayIMTaperedBox(.{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = (Vec3(f32){ .x = 0, .y = 0.55, .z = -1 }).Dir() }, view).IsHit());
}

test "a tapered box turned and moved is hit where the plain one is" {
    const rotation = SkewRotation();
    const plain = MakeTaperedBox(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, TAPER_FRONT, TAPER_BACK, 1);
    const moved = MakeTaperedBox(SKEW_CENTER, rotation, TAPER_FRONT, TAPER_BACK, 1);
    const local_ray = Ray{ .Origin = .{ .x = -10, .y = 0.3, .z = -0.4 }, .Dir = (Vec3(f32){ .x = 1, .y = 0.05, .z = 0.1 }).Dir() };
    const world_ray = Ray{ .Origin = WorldPoint(SKEW_CENTER, rotation, local_ray.Origin), .Dir = local_ray.Dir.QuatRotate(rotation) };

    const expected = SDFFunc.rayIMTaperedBox(local_ray, plain);
    const hit = SDFFunc.rayIMTaperedBox(world_ray, moved);
    try std.testing.expect(expected.IsHit());
    try std.testing.expectApproxEqAbs(expected.T, hit.T, eps);
    try std.testing.expectApproxEqAbs(expected.TExit, hit.TExit, eps);
    try ExpectVec3(expected.Normal.QuatRotate(rotation), hit.Normal);
}

test "where a ray comes out of a tapered box, its normal faces into it, off the leaning side or the face it left by" {
    const rotation = SkewRotation();
    const shape = MakeTaperedBox(SKEW_CENTER, rotation, TAPER_FRONT, TAPER_BACK, 1);
    //out the big face
    try ExpectVec3((Vec3(f32){ .x = 0, .y = 0, .z = 1 }).QuatRotate(rotation), SDFFunc.exitNormalIMTaperedBox(WorldPoint(SKEW_CENTER, rotation, .{ .x = 0.5, .y = 0.2, .z = -1 }), shape));
    //out the +x side halfway, 2 out, which leans back toward -z
    try ExpectVec3((Vec3(f32){ .x = -1, .y = 0, .z = -1 }).Dir().QuatRotate(rotation), SDFFunc.exitNormalIMTaperedBox(WorldPoint(SKEW_CENTER, rotation, .{ .x = 2, .y = 0.1, .z = 0 }), shape));
    //out the -y side halfway, 1 out, which leans half as much
    try ExpectVec3((Vec3(f32){ .x = 0, .y = 1, .z = -0.5 }).Dir().QuatRotate(rotation), SDFFunc.exitNormalIMTaperedBox(WorldPoint(SKEW_CENTER, rotation, .{ .x = 0.1, .y = -1, .z = 0 }), shape));
}

test "a tapered box's edge band is measured along the face, so it is as wide on a leaning side as on a flat face" {
    const rotation = SkewRotation();
    const shape = MakeTaperedBox(SKEW_CENTER, rotation, TAPER_FRONT, TAPER_BACK, 1);
    const Banded = struct {
        fn At(s: ShapeData, local: Vec3(f32)) bool {
            return SDFFunc.InIMTaperedBoxEdge(WorldPoint(SKEW_CENTER, SkewRotation(), local), s, 0.1);
        }
    };

    //on the small face (z = 1, 1 by 0.5): its middle, 0.05 from its x edge, 0.15 from it
    try std.testing.expect(!Banded.At(shape, .{ .x = 0, .y = 0, .z = 1 }));
    try std.testing.expect(Banded.At(shape, .{ .x = 0.95, .y = 0, .z = 1 }));
    try std.testing.expect(!Banded.At(shape, .{ .x = 0.85, .y = 0, .z = 1 }));
    //on the +x side halfway (x = 2): its middle, then toward its +y edge (y = 1 there), 0.05 then 0.2 short of it
    //across the side, which is 0.047 then 0.19 along the leaning side to the leaning edge
    try std.testing.expect(!Banded.At(shape, .{ .x = 2, .y = 0, .z = 0 }));
    try std.testing.expect(Banded.At(shape, .{ .x = 2, .y = 0.95, .z = 0 }));
    try std.testing.expect(!Banded.At(shape, .{ .x = 2, .y = 0.8, .z = 0 }));
    //on the +x side near the big face: 0.05 short of it in z is 0.07 up the slope, 0.1 short 0.14
    try std.testing.expect(Banded.At(shape, .{ .x = 2.95, .y = 0, .z = -0.95 }));
    try std.testing.expect(!Banded.At(shape, .{ .x = 2.9, .y = 0, .z = -0.9 }));
    //no band at all
    try std.testing.expect(!SDFFunc.InIMTaperedBoxEdge(WorldPoint(SKEW_CENTER, rotation, .{ .x = 0.95, .y = 0, .z = 1 }), shape, 0));
}

test "a tapered box's bounding box holds all eight corners and touches the furthest each way, however it's turned" {
    const rotation = SkewRotation();
    const shape = MakeTaperedBox(SKEW_CENTER, rotation, TAPER_FRONT, TAPER_BACK, 1);
    var expected = Aabb.empty;
    const signs = [_]f32{ -1, 1 };
    for (signs) |sx| {
        for (signs) |sy| {
            for (signs) |sz| {
                const face = if (sz > 0) TAPER_FRONT else TAPER_BACK;
                const corner = WorldPoint(SKEW_CENTER, rotation, .{ .x = sx * face.x, .y = sy * face.y, .z = sz });
                expected = expected.Union(.{ .Min = corner, .Max = corner });
            }
        }
    }
    for ([_]Aabb{ SDFFunc.aabbIMTaperedBox(shape), SDFFunc.aabbIMShape(shape) }) |bounds| {
        try ExpectVec3(expected.Min, bounds.Min);
        try ExpectVec3(expected.Max, bounds.Max);
    }
}

//==================================texture reads (TextureUV, PixelUV)==================================

/// The 0 to 1 spot along a side `size` texels long that is `texels` in from its first texel's center
fn TexelSpot(texels: f32, size: f32) f32 {
    return (texels + 0.5) / size;
}

test "PixelUV leaves every texel's center where it is" {
    const ppt = Vec2(f32){ .x = 10, .y = 10 };
    for (0..8) |i| {
        const spot = TexelSpot(@floatFromInt(i), 8);
        const uv = SDFFunc.PixelUV(.{ .x = spot, .y = spot }, 8, 8, ppt);
        try std.testing.expectApproxEqAbs(spot, uv.x, eps);
        try std.testing.expectApproxEqAbs(spot, uv.y, eps);
    }
}

test "PixelUV holds a texel solid and blends into the next only across the last screen pixel before the seam" {
    //10 screen pixels a texel: half a pixel is 0.05 of a texel either side of the seam halfway between two centers
    const ppt = Vec2(f32){ .x = 10, .y = 10 };
    //0.3 of the way to the next texel, 2 pixels short of the seam: all texel 3
    const inside = SDFFunc.PixelUV(.{ .x = TexelSpot(3.3, 8), .y = TexelSpot(3.3, 8) }, 8, 8, ppt);
    try std.testing.expectApproxEqAbs(TexelSpot(3, 8), inside.x, eps);
    //on the seam: half of each
    const seam = SDFFunc.PixelUV(.{ .x = TexelSpot(3.5, 8), .y = 0.5 }, 8, 8, ppt);
    try std.testing.expectApproxEqAbs(TexelSpot(3.5, 8), seam.x, eps);
    //a fifth of a pixel past the seam: 0.7 of the way to texel 4
    const past = SDFFunc.PixelUV(.{ .x = TexelSpot(3.52, 8), .y = 0.5 }, 8, 8, ppt);
    try std.testing.expectApproxEqAbs(TexelSpot(3.7, 8), past.x, eps);
    //a pixel past it: all texel 4
    const next = SDFFunc.PixelUV(.{ .x = TexelSpot(3.6, 8), .y = 0.5 }, 8, 8, ppt);
    try std.testing.expectApproxEqAbs(TexelSpot(4, 8), next.x, eps);
}

test "PixelUV reads plain bilinear where a texel covers less than a screen pixel" {
    const spot = TexelSpot(3.3, 8);
    const uv = SDFFunc.PixelUV(.{ .x = spot, .y = spot }, 8, 8, .{ .x = 0.25, .y = 1 });
    try std.testing.expectApproxEqAbs(spot, uv.x, eps);
    try std.testing.expectApproxEqAbs(spot, uv.y, eps);
}

test "PixelsPerTexel is a texel's width on the face over a screen pixel's, along each side" {
    //a face 2 units wide showing 64 by 32 texels, a pixel 0.01 wide
    const ppt = SDFFunc.PixelsPerTexel(.{ .x = 1, .y = 1 }, .{ .x = 1, .y = 1 }, 64, 32, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 3.125), ppt.x, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 6.25), ppt.y, eps);
    //showing half the texture across the same face (either way round) makes its texels twice as big
    const half = SDFFunc.PixelsPerTexel(.{ .x = 1, .y = 1 }, .{ .x = 0.5, .y = -0.5 }, 64, 32, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 6.25), half.x, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 12.5), half.y, eps);
    //a slot with no width or a pixel of no size still gives a number PixelUV can use
    const none = SDFFunc.PixelsPerTexel(.{ .x = 1, .y = 1 }, .{ .x = 0, .y = 1 }, 64, 32, 0);
    try std.testing.expect(!std.math.isNan(none.x) and !std.math.isNan(none.y));
    const uv = SDFFunc.PixelUV(.{ .x = 0.3, .y = 0.3 }, 64, 32, none);
    try std.testing.expect(!std.math.isNan(uv.x) and !std.math.isNan(uv.y));
}

test "TextureUV keeps a read on the texture's own texels, off the padding round its slot" {
    const handle = AtlasHandle.Make(0, 0, 1, 1);
    const corner = SDFFunc.TextureUV(handle, .{ .x = 0, .y = 1 }, 8, 4);
    const kept = TextureManager.GetTextureUV(handle, .{ .x = TexelSpot(0, 8), .y = TexelSpot(3, 4) }, 8, 4);
    try std.testing.expectApproxEqAbs(kept.x, corner.x, eps);
    try std.testing.expectApproxEqAbs(kept.y, corner.y, eps);
    //inside the outer texels' centers nothing moves
    const middle = SDFFunc.TextureUV(handle, .{ .x = 0.4, .y = 0.6 }, 8, 4);
    const plain = TextureManager.GetTextureUV(handle, .{ .x = 0.4, .y = 0.6 }, 8, 4);
    try std.testing.expectApproxEqAbs(plain.x, middle.x, eps);
    try std.testing.expectApproxEqAbs(plain.y, middle.y, eps);
}
