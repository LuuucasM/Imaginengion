const std = @import("std");
const MathTypes = @import("../../Math/MathTypes.zig");
const MathUtils = @import("../../Math/MathUtils.zig");
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;

const eps: f32 = 0.0001;
const IDENTITY = Quat(f32){ .w = 1, .x = 0, .y = 0, .z = 0 };
const ONE = Vec3(f32){ .x = 1, .y = 1, .z = 1 };

fn ExpectVec3(expected: Vec3(f32), actual: Vec3(f32)) !void {
    try std.testing.expectApproxEqAbs(expected.x, actual.x, eps);
    try std.testing.expectApproxEqAbs(expected.y, actual.y, eps);
    try std.testing.expectApproxEqAbs(expected.z, actual.z, eps);
}

test "WorldMoveToLocal under an unturned, unscaled parent is the move itself" {
    const move = Vec3(f32){ .x = 1, .y = -2, .z = 3 };
    try ExpectVec3(move, MathUtils.WorldMoveToLocal(move, IDENTITY, ONE));
}

test "WorldMoveToLocal turns back and unscales, and the parent's transform takes it to the world move again" {
    const rotation = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = 1, .z = -0.5 }).Dir(), 1.1);
    const scale = Vec3(f32){ .x = 2, .y = 0.5, .z = 3 };
    const move = Vec3(f32){ .x = 1, .y = -2, .z = 3 };
    const local = MathUtils.WorldMoveToLocal(move, rotation, scale);
    //scaled and then turned by the parent, the way Entity._CalculateWorldTransform places a child
    try ExpectVec3(move, local.MulVec(scale).QuatRotate(rotation));
}

test "WorldMoveToLocal drops the part along an axis the parent is scaled flat on" {
    const local = MathUtils.WorldMoveToLocal(.{ .x = 1, .y = 2, .z = 3 }, IDENTITY, .{ .x = 1, .y = 0, .z = 2 });
    try ExpectVec3(.{ .x = 1, .y = 0, .z = 1.5 }, local);
}
