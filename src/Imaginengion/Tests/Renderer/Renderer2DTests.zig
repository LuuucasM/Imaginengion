//! Renderer2D: what it leaves out of the shapes it draws. No engine needed. Run with `zig build test`.
const std = @import("std");
const Renderer2D = @import("../../Renderer/Renderer2D.zig");
const SurfaceComponent = @import("../../ECSComponents/Entity/SurfaceComponent.zig");
const Texture2D = @import("../../ECSComponents/Asset/Texture2D.zig");

fn Surface(fill_alpha: f32, border_width: f32, border_alpha: f32) SurfaceComponent {
    var surface = SurfaceComponent{};
    surface.mTexOptions.mColor.w = fill_alpha;
    surface.mBorderWidth = border_width;
    surface.mBorderColor.w = border_alpha;
    return surface;
}

test "a quad with an invisible fill and no border draws nothing, whatever its texture" {
    try std.testing.expect(Renderer2D.QuadDrawsNothing(Surface(0, 0, 1)));
    //a border band that is itself invisible doesn't count
    try std.testing.expect(Renderer2D.QuadDrawsNothing(Surface(0, 2, 0)));
}

test "a quad with anything to see is still drawn" {
    //a faint fill
    try std.testing.expect(!Renderer2D.QuadDrawsNothing(Surface(0.01, 0, 1)));
    //an invisible fill with a border round it
    try std.testing.expect(!Renderer2D.QuadDrawsNothing(Surface(0, 2, 0.5)));
    //an ordinary opaque quad
    try std.testing.expect(!Renderer2D.QuadDrawsNothing(Surface(1, 0, 1)));
}

//==================================what a texture's alpha holds, and the flags it gives==================================

fn Pixels(comptime alphas: []const u8) [alphas.len * 4]u8 {
    var rgba: [alphas.len * 4]u8 = undefined;
    for (alphas, 0..) |a, i| rgba[i * 4 ..][0..4].* = .{ 200, 100, 50, a };
    return rgba;
}

test "a texture's alpha is read as solid, holes, part see-through, or both" {
    const solid = Texture2D.Alpha.Scan(&Pixels(&.{ 255, 255, 255 }));
    try std.testing.expect(!solid.HasHoles and !solid.HasPartial);
    //pixel art: only clear or solid
    const cutout = Texture2D.Alpha.Scan(&Pixels(&.{ 0, 255, 0, 255 }));
    try std.testing.expect(cutout.HasHoles and !cutout.HasPartial);
    //glass: part see-through all over, no clear pixel
    const glass = Texture2D.Alpha.Scan(&Pixels(&.{ 128, 255, 1 }));
    try std.testing.expect(!glass.HasHoles and glass.HasPartial);
    //a sprite with clear corners and soft edges
    const soft = Texture2D.Alpha.Scan(&Pixels(&.{ 0, 90, 255 }));
    try std.testing.expect(soft.HasHoles and soft.HasPartial);
}

test "a clear pixel next to visible ones takes their color, weighted by their alpha, and keeps its alpha" {
    //3 by 3: a solid red center, a faint blue on its right, everything else clear black
    var rgba = [_]u8{0} ** (9 * 4);
    rgba[4 * 4 ..][0..4].* = .{ 255, 0, 0, 255 };
    rgba[5 * 4 ..][0..4].* = .{ 0, 0, 255, 85 };
    Texture2D.BleedAlpha(&rgba, 3, 3);
    //next to the red only: red
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 0 }, rgba[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 0 }, rgba[3 * 4 ..][0..4]);
    //next to both: three parts red to one part blue
    try std.testing.expectEqualSlices(u8, &.{ 191, 0, 64, 0 }, rgba[2 * 4 ..][0..4]);
    //the visible pixels are left as they were
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, rgba[4 * 4 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 85 }, rgba[5 * 4 ..][0..4]);
}

test "a clear pixel with no visible neighbour, and a texture with no holes, are left as they are" {
    //4 by 1: solid green on the left, then three clear, the last two out of its reach
    var rgba = [_]u8{ 0, 255, 0, 255, 9, 9, 9, 0, 7, 7, 7, 0, 5, 5, 5, 0 };
    Texture2D.BleedAlpha(&rgba, 4, 1);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 0 }, rgba[4..8]);
    try std.testing.expectEqualSlices(u8, &.{ 7, 7, 7, 0, 5, 5, 5, 0 }, rgba[8..16]);

    var solid = [_]u8{ 1, 2, 3, 255, 4, 5, 6, 128 };
    const before = solid;
    Texture2D.BleedAlpha(&solid, 2, 1);
    try std.testing.expectEqualSlices(u8, &before, &solid);
}

test "a big texture's alpha is read past its runs of solid pixels, and in the pixels left over after them" {
    //40 pixels: two 16 pixel runs and 8 left over
    var rgba: [40 * 4]u8 = @splat(255);
    try std.testing.expectEqual(Texture2D.Alpha.solid, Texture2D.Alpha.Scan(&rgba));
    //a hole in the second run
    rgba[20 * 4 + 3] = 0;
    try std.testing.expectEqual(Texture2D.Alpha{ .HasHoles = true }, Texture2D.Alpha.Scan(&rgba));
    //and a part see-through pixel in the ones left over
    rgba[37 * 4 + 3] = 128;
    try std.testing.expectEqual(Texture2D.Alpha{ .HasHoles = true, .HasPartial = true }, Texture2D.Alpha.Scan(&rgba));
    //a dark solid pixel is still solid: only alpha counts
    var dark: [40 * 4]u8 = @splat(255);
    dark[5 * 4] = 0;
    try std.testing.expectEqual(Texture2D.Alpha.solid, Texture2D.Alpha.Scan(&dark));
}

const TRANSPARENT = Renderer2D.ShapeData.FLAG_TRANSPARENT;
const CUTOUT = Renderer2D.ShapeData.FLAG_CUTOUT;

test "a solid texture under a solid tint lets nothing through" {
    try std.testing.expectEqual(@as(u32, 0), Renderer2D.ShapeData.SeeThroughFlags(Surface(1, 0, 1).mTexOptions, .solid, true));
}

test "a tint below 1 is see-through whatever the texture" {
    try std.testing.expectEqual(TRANSPARENT, Renderer2D.ShapeData.SeeThroughFlags(Surface(0.5, 0, 1).mTexOptions, .solid, true));
    try std.testing.expectEqual(TRANSPARENT, Renderer2D.ShapeData.SeeThroughFlags(Surface(0, 0, 1).mTexOptions, .solid, false));
}

test "a texture's holes are a cutout on a quad and see-through on anything else" {
    const holes = Texture2D.Alpha{ .HasHoles = true };
    try std.testing.expectEqual(CUTOUT, Renderer2D.ShapeData.SeeThroughFlags(Surface(1, 0, 1).mTexOptions, holes, true));
    try std.testing.expectEqual(TRANSPARENT, Renderer2D.ShapeData.SeeThroughFlags(Surface(1, 0, 1).mTexOptions, holes, false));
}

test "a texture's part see-through pixels make it see-through, its holes still cut out" {
    const partial = Texture2D.Alpha{ .HasPartial = true };
    try std.testing.expectEqual(TRANSPARENT, Renderer2D.ShapeData.SeeThroughFlags(Surface(1, 0, 1).mTexOptions, partial, true));
    const both = Texture2D.Alpha{ .HasHoles = true, .HasPartial = true };
    try std.testing.expectEqual(TRANSPARENT | CUTOUT, Renderer2D.ShapeData.SeeThroughFlags(Surface(1, 0, 1).mTexOptions, both, true));
}

//==================================areas: colliders while the editor shows them, and the rest==================================

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ColliderComponent = EntityComponents.ColliderComponent;
const TransformComponent = EntityComponents.TransformComponent;
const SDFFunc = @import("../../Math/SDFFunctions.zig");
const SDFProgram = @import("../../Renderer/SDFProgram.zig");
const AreaVisComponent = EntityComponents.AreaVisComponent;
const ViewpointComponent = EntityComponents.ViewpointComponent;
const CameraRay = @import("../../Math/CameraRay.zig");
const Quat = MathTypes.Quat;
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec3 = MathTypes.Vec3;

const eps: f32 = 0.0001;

fn PlacedAt(position: Vec3(f32), scale: Vec3(f32)) TransformComponent {
    var transform: TransformComponent = .{};
    transform.SetWorldPosition(position);
    transform.SetWorldScale(scale);
    return transform;
}

fn ExpectVec3(expected: Vec3(f32), actual: Vec3(f32)) !void {
    try std.testing.expectApproxEqAbs(expected.x, actual.x, eps);
    try std.testing.expectApproxEqAbs(expected.y, actual.y, eps);
    try std.testing.expectApproxEqAbs(expected.z, actual.z, eps);
}

test "a box collider is drawn as a see-through box the size physics tests, where its entity is" {
    const transform = PlacedAt(.{ .x = 1, .y = 2, .z = -10 }, .{ .x = 2, .y = 1, .z = 1 });
    const collider = ColliderComponent{ .mShape = .Box, .mBoxSize = .{ .x = 1, .y = 1, .z = 3 } };
    const drawn = Renderer2D.AreaShapeData(Renderer2D.ColliderArea(&transform, &collider, null));
    try std.testing.expectEqual(.Box, drawn.Type);
    try std.testing.expect(drawn.Flags & Renderer2D.ShapeData.FLAG_TRANSPARENT != 0);
    try ExpectVec3(.{ .x = 1, .y = 0.5, .z = 1.5 }, Vec3(f32).FromArray(drawn.Size));
    try ExpectVec3(.{ .x = 1, .y = 2, .z = -10 }, SDFFunc.ShapeCenter(drawn));
}

test "a sphere collider is drawn as a sphere its radius grown by its largest scale axis" {
    const transform = PlacedAt(.{ .x = 0, .y = 0, .z = -10 }, .{ .x = 1, .y = 3, .z = 1 });
    const collider = ColliderComponent{ .mShape = .Sphere, .mRadius = 0.5 };
    const drawn = Renderer2D.AreaShapeData(Renderer2D.ColliderArea(&transform, &collider, null));
    try std.testing.expectEqual(.Sphere, drawn.Type);
    try ExpectVec3(.{ .x = 1.5, .y = 1.5, .z = 1.5 }, Vec3(f32).FromArray(drawn.Size));
}

test "a tapered area keeps both faces' sizes, its bounds sized by the bigger of each, see-through and never cut" {
    const area = Renderer2D.Area{
        .Center = .{ .x = 0, .y = 1, .z = -5 },
        .Shape = .{ .TaperedBox = .{ .Front = .{ .x = 0.5, .y = 2 }, .Back = .{ .x = 3, .y = 1 }, .HalfDepth = 4 } },
    };
    const drawn = Renderer2D.AreaShapeData(area);
    try std.testing.expectEqual(.TaperedBox, drawn.Type);
    try ExpectVec3(.{ .x = 3, .y = 2, .z = 4 }, Vec3(f32).FromArray(drawn.Size));
    try std.testing.expectEqual([4]f32{ 0.5, 2, 3, 1 }, drawn.Params);
    try std.testing.expect(drawn.Flags & Renderer2D.ShapeData.FLAG_TRANSPARENT != 0);
    try std.testing.expectEqual(SDFProgram.NO_MASK, drawn.MaskIndex);
    try ExpectVec3(area.Center, SDFFunc.ShapeCenter(drawn));
}

test "an area of its own is placed and grown by its transform: each axis for a box, the largest for a sphere" {
    const transform = PlacedAt(.{ .x = 1, .y = 2, .z = -10 }, .{ .x = 2, .y = 1, .z = 3 });
    const box = Renderer2D.VisArea(&transform, &AreaVisComponent{ .mShape = .Box, .mBoxSize = .{ .x = 1, .y = 2, .z = 1 } }, .{}, null).?;
    try ExpectVec3(.{ .x = 1, .y = 2, .z = -10 }, box.Center);
    try ExpectVec3(.{ .x = 1, .y = 1, .z = 1.5 }, box.Shape.Box);
    const sphere = Renderer2D.VisArea(&transform, &AreaVisComponent{ .mShape = .Sphere, .mRadius = 0.5 }, .{}, null).?;
    try std.testing.expectApproxEqAbs(1.5, sphere.Shape.Sphere, eps);
}

test "a tapered area's faces are grown across by the transform, its depth along z, all halved" {
    const transform = PlacedAt(.{ .x = 0, .y = 0, .z = -10 }, .{ .x = 2, .y = 3, .z = 4 });
    const vis = AreaVisComponent{ .mShape = .TaperedBox, .mFrontSize = .{ .x = 1, .y = 1 }, .mBackSize = .{ .x = 2, .y = 4 }, .mDepth = 5 };
    const tapered = Renderer2D.VisArea(&transform, &vis, .{}, null).?.Shape.TaperedBox;
    try std.testing.expectApproxEqAbs(1, tapered.Front.x, eps);
    try std.testing.expectApproxEqAbs(1.5, tapered.Front.y, eps);
    try std.testing.expectApproxEqAbs(2, tapered.Back.x, eps);
    try std.testing.expectApproxEqAbs(6, tapered.Back.y, eps);
    try std.testing.expectApproxEqAbs(10, tapered.HalfDepth, eps);
}

test "an area following a collider is that collider's area, and nothing without one" {
    const transform = PlacedAt(.{ .x = 1, .y = 2, .z = -10 }, .{ .x = 2, .y = 1, .z = 1 });
    const vis = AreaVisComponent{ .mSource = .Collider, .mShape = .Sphere };
    try std.testing.expect(Renderer2D.VisArea(&transform, &vis, .{}, null) == null);
    const collider = ColliderComponent{ .mShape = .Box, .mBoxSize = .{ .x = 1, .y = 1, .z = 3 } };
    const area = Renderer2D.VisArea(&transform, &vis, .{ .Collider = &collider }, null).?;
    try ExpectVec3(.{ .x = 1, .y = 0.5, .z = 1.5 }, area.Shape.Box);
    //and a collider's stand-in is one of those
    try std.testing.expectEqual(.Collider, Renderer2D.COLLIDER_STAND_IN.mSource);
}

/// A camera seeing 90 degrees from top to bottom (tan of half its FOV is 1), from 1 out to 11
fn TestLens() ViewpointComponent {
    var viewpoint = ViewpointComponent{};
    viewpoint.SetPerspective(std.math.pi / 2.0, 1, 11);
    return viewpoint;
}

test "a camera's view is a tapered box from its near to its far, as tall as its FOV and as wide as the game's shape" {
    //its scale makes no difference: a camera's rays aren't grown by it
    const transform = PlacedAt(.{ .x = 1, .y = 2, .z = 3 }, .{ .x = 3, .y = 3, .z = 3 });
    const area = Renderer2D.CameraViewArea(&transform, &TestLens(), 2).?;
    try ExpectVec3(.{ .x = 1, .y = 2, .z = -3 }, area.Center);
    const view = area.Shape.TaperedBox;
    try std.testing.expectApproxEqAbs(2, view.Front.x, eps);
    try std.testing.expectApproxEqAbs(1, view.Front.y, eps);
    try std.testing.expectApproxEqAbs(22, view.Back.x, eps);
    try std.testing.expectApproxEqAbs(11, view.Back.y, eps);
    try std.testing.expectApproxEqAbs(5, view.HalfDepth, eps);
}

test "a camera's view holds what its rays see between near and far, and nothing outside its picture" {
    //turned, so its view isn't along an axis
    var transform = PlacedAt(.{ .x = 1, .y = -2, .z = 0.5 }, .{ .x = 1, .y = 1, .z = 1 });
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = 1, .z = -0.2 }).Dir(), 0.7);
    transform.SetWorldRotation(rotation);
    const lens = TestLens();
    const shape = Renderer2D.AreaShapeData(Renderer2D.CameraViewArea(&transform, &lens, 2).?);

    //a picture of the game's shape, 200 by 100: a pixel in from each corner is inside the whole way, one past it never
    const params = CameraRay.ComputeRayParamsTan(1, 200, 100);
    const pose = CameraRay.Pose{ .Position = transform.GetWorldPosition(), .Rotation = rotation };
    for ([_][2]f32{ .{ 1, 1 }, .{ 199, 1 }, .{ 1, 99 }, .{ 199, 99 }, .{ 100, 50 } }) |pixel| {
        const ray = CameraRay.MakeRay(pose, params, .{ .x = pixel[0], .y = pixel[1] });
        const hit = SDFFunc.rayIMTaperedBox(ray, shape);
        try std.testing.expect(hit.IsHit() and !hit.StartedInside);
        //in through the near face and out through the far one: along the view, from 1 to 11
        const along = ray.Dir.QuatRotate(rotation.Conjugate()).z;
        try std.testing.expectApproxEqAbs(-1, hit.T * along, 0.001);
        try std.testing.expectApproxEqAbs(-11, hit.TExit * along, 0.001);
    }
    for ([_][2]f32{ .{ -1, -1 }, .{ 201, -1 }, .{ -1, 101 }, .{ 201, 101 } }) |pixel| {
        const ray = CameraRay.MakeRay(pose, params, .{ .x = pixel[0], .y = pixel[1] });
        try std.testing.expect(!SDFFunc.rayIMTaperedBox(ray, shape).IsHit());
    }
}

test "a camera's view is nothing when it sees nothing, and an area following one is nothing without a camera" {
    const transform = PlacedAt(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 1, .z = 1 });
    var lens = TestLens();
    lens.SetPerspective(std.math.pi / 2.0, 5, 5);
    try std.testing.expect(Renderer2D.CameraViewArea(&transform, &lens, 2) == null);
    const vis = AreaVisComponent{ .mSource = .CameraView };
    try std.testing.expect(Renderer2D.VisArea(&transform, &vis, .{}, null) == null);
    const follows = Renderer2D.VisArea(&transform, &vis, .{ .Viewpoint = &TestLens(), .ScreenAspect = 2 }, null).?;
    try std.testing.expectApproxEqAbs(22, follows.Shape.TaperedBox.Back.x, eps);
    try std.testing.expectEqual(.CameraView, Renderer2D.CAMERA_STAND_IN.mSource);
}
