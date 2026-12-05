//! Renderer2D: what it leaves out of the shapes it draws. No engine needed. Run with `zig build test`.
const std = @import("std");
const Renderer2D = @import("../../Renderer/Renderer2D.zig");
const SurfaceComponent = @import("../../ECSComponents/Entity/SurfaceComponent.zig");

fn Surface(fill_alpha: f32, see_through: bool, border_width: f32, border_alpha: f32) SurfaceComponent {
    var surface = SurfaceComponent{};
    surface.mTexOptions.mColor.w = fill_alpha;
    surface.mTexOptions.mIsTransparent = see_through;
    surface.mBorderWidth = border_width;
    surface.mBorderColor.w = border_alpha;
    return surface;
}

test "a see-through quad with an invisible fill and no border draws nothing, whatever its texture" {
    try std.testing.expect(Renderer2D.QuadDrawsNothing(Surface(0, true, 0, 1)));
    //a border band that is itself invisible doesn't count
    try std.testing.expect(Renderer2D.QuadDrawsNothing(Surface(0, true, 2, 0)));
}

test "a quad with anything to see is still drawn" {
    //a faint fill
    try std.testing.expect(!Renderer2D.QuadDrawsNothing(Surface(0.01, true, 0, 1)));
    //an invisible fill with a border round it
    try std.testing.expect(!Renderer2D.QuadDrawsNothing(Surface(0, true, 2, 0.5)));
    //an ordinary opaque quad
    try std.testing.expect(!Renderer2D.QuadDrawsNothing(Surface(1, false, 0, 1)));
}

test "an invisible fill draws nothing without the texture's see-through flag too" {
    try std.testing.expect(Renderer2D.QuadDrawsNothing(Surface(0, false, 0, 1)));
}

test "a surface is see-through by its color alone, or by its flag when only its texture can be" {
    //the scoreboard's text: flag off, color faded out
    try std.testing.expect(Surface(0, false, 0, 1).mTexOptions.IsSeeThrough());
    try std.testing.expect(Surface(0.5, false, 0, 1).mTexOptions.IsSeeThrough());
    //an opaque color over a texture with holes
    try std.testing.expect(Surface(1, true, 0, 1).mTexOptions.IsSeeThrough());
    //neither: the ray can stop here
    try std.testing.expect(!Surface(1, false, 0, 1).mTexOptions.IsSeeThrough());
}

//==================================areas: colliders while the editor shows them, and the rest==================================

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ColliderComponent = EntityComponents.ColliderComponent;
const TransformComponent = EntityComponents.TransformComponent;
const SDFFunc = @import("../../Math/SDFFunctions.zig");
const SDFProgram = @import("../../Renderer/SDFProgram.zig");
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
