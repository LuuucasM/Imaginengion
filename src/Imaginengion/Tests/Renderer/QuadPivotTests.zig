//! A quad's pivot (ShapeComponent.Quad.Pivot): the point of the quad on its entity's origin, so its box (what is drawn,
//! picked and put in the BVH, ShapeGeometry.QuadBox) is moved off the origin, grown by its scale and turned by its
//! rotation around it. Run with `zig build test-engine`.
const std = @import("std");
const ShapeGeometry = @import("../../Renderer/ShapeGeometry.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ShapeComponent = EntityComponents.ShapeComponent;
const TransformComponent = EntityComponents.TransformComponent;
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;

const eps: f32 = 0.0001;

/// A transform whose world values are already worked out, as the transform pass would leave them
fn PlacedAt(position: Vec3(f32), scale: Vec3(f32), degrees_about_z: f32) TransformComponent {
    var transform: TransformComponent = .{};
    transform._SetWorldPosition(position);
    transform._SetWorldScale(scale);
    transform._SetWorldRotation(Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, std.math.degreesToRadians(degrees_about_z)));
    return transform;
}

fn ExpectCenter(expected_x: f32, expected_y: f32, box: ShapeGeometry.Box) !void {
    try std.testing.expectApproxEqAbs(expected_x, box.Center.x, eps);
    try std.testing.expectApproxEqAbs(expected_y, box.Center.y, eps);
}

const ONE = Vec3(f32){ .x = 1, .y = 1, .z = 1 };
const AT = Vec3(f32){ .x = 5, .y = 5, .z = 0 };

test "a quad pivoted on its middle is centered on the origin, as before pivots" {
    const box = ShapeGeometry.QuadBox(&PlacedAt(AT, ONE, 0), .{ .Size = .{ .x = 2, .y = 4 } }, 0, null);
    try ExpectCenter(5, 5, box);
}

test "a quad pivoted on its bottom sits on the origin, and grows up from it" {
    const quad = ShapeComponent.Quad{ .Size = .{ .x = 2, .y = 4 }, .Pivot = .{ .x = 0, .y = -1 } };
    try ExpectCenter(5, 7, ShapeGeometry.QuadBox(&PlacedAt(AT, ONE, 0), quad, 0, null));
    //3 times as tall: its bottom stays put, its middle is 6 up
    const tall = ShapeGeometry.QuadBox(&PlacedAt(AT, .{ .x = 2, .y = 3, .z = 1 }, 0), quad, 0, null);
    try ExpectCenter(5, 11, tall);
    try std.testing.expectApproxEqAbs(@as(f32, 6), tall.HalfExtents.y, eps);
}

test "a pivoted quad turns around its pivot" {
    //turned a quarter left, the bottom pivot's quad lies to the left of the origin
    const quad = ShapeComponent.Quad{ .Size = .{ .x = 2, .y = 4 }, .Pivot = .{ .x = 0, .y = -1 } };
    try ExpectCenter(3, 5, ShapeGeometry.QuadBox(&PlacedAt(AT, ONE, 90), quad, 0, null));
}

test "a quad pivoted on a corner has that corner on the origin" {
    const quad = ShapeComponent.Quad{ .Size = .{ .x = 2, .y = 4 }, .Pivot = .{ .x = -1, .y = -1 } };
    try ExpectCenter(6, 7, ShapeGeometry.QuadBox(&PlacedAt(AT, ONE, 0), quad, 0, null));
    const top_right = ShapeComponent.Quad{ .Size = .{ .x = 2, .y = 4 }, .Pivot = .{ .x = 1, .y = 1 } };
    try ExpectCenter(4, 3, ShapeGeometry.QuadBox(&PlacedAt(AT, ONE, 0), top_right, 0, null));
}
