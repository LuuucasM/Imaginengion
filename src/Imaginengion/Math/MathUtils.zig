const std = @import("std");
const math = std.math;
const MathTypes = @import("MathTypes.zig");
const Mat4 = MathTypes.Mat4;
const Vec4 = MathTypes.Vec4;
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;
const _ValidateNumberType = MathTypes._ValidateNumberType;
const _EnsureFloat = MathTypes._EnsureFloat;

/// A move in world space as the move of a child's local translation that makes it, under a parent with this world
/// rotation and scale: a child's world position is the parent's plus its translation scaled and then turned by the
/// parent (Entity._CalculateWorldTransform), so this turns back and then unscales. A parent scaled to 0 on an axis
/// squashes everything along it flat, so no move of the child shows there: that part of the move is dropped
pub fn WorldMoveToLocal(world_move: Vec3(f32), parent_rotation: Quat(f32), parent_scale: Vec3(f32)) Vec3(f32) {
    const turned = world_move.InvQuatRotate(parent_rotation);
    return .{
        .x = if (parent_scale.x == 0) 0 else turned.x / parent_scale.x,
        .y = if (parent_scale.y == 0) 0 else turned.y / parent_scale.y,
        .z = if (parent_scale.z == 0) 0 else turned.z / parent_scale.z,
    };
}

pub fn DegreesToRadians(degrees: anytype) @TypeOf(degrees) {
    const deg_t = @TypeOf(degrees);
    _ValidateNumberType(deg_t);
    _EnsureFloat(deg_t);
    return degrees * math.pi / 180.0;
}

pub fn RadiansToDegrees(radians: anytype) @TypeOf(radians) {
    const rad_t = @TypeOf(radians);
    _ValidateNumberType(rad_t);
    _EnsureFloat(rad_t);
    return radians * 180.0 / math.pi;
}

/// A camera looking down -Z, with y flipped so up on screen is -1. What is zNear away gets a depth of -1 and zFar 1
pub fn PerspectiveRHNO(fovy_radians: anytype, aspect: anytype, zNear: anytype, zFar: anytype) Mat4(@TypeOf(fovy_radians)) {
    _ValidateNumberType(@TypeOf(fovy_radians));
    _EnsureSame(.{ @TypeOf(fovy_radians), @TypeOf(aspect), @TypeOf(zNear), @TypeOf(zFar) });
    const number_type = @TypeOf(fovy_radians);

    const tanHalfFovy = math.tan(fovy_radians / 2);
    return .{
        .cols = [4]Vec4(number_type){
            Vec4(number_type){ .x = 1.0 / (aspect * tanHalfFovy), .y = 0.0, .z = 0.0, .w = 0.0 },
            Vec4(number_type){ .x = 0.0, .y = -1 / tanHalfFovy, .z = 0.0, .w = 0.0 },
            Vec4(number_type){ .x = 0.0, .y = 0.0, .z = -((zFar + zNear) / (zFar - zNear)), .w = -1.0 },
            Vec4(number_type){ .x = 0.0, .y = 0.0, .z = -((2.0 * zFar * zNear) / (zFar - zNear)), .w = 0.0 },
        },
    };
}

/// 1 or -1, never 0: 0 counts as positive, unlike std.math.sign
pub fn Sign(f: anytype) @TypeOf(f) {
    _ValidateNumberType(@TypeOf(f));
    _ValidateSignedType(@TypeOf(f));

    return if (f >= 0) 1 else -1;
}

pub fn _EnsureSame(comptime args: anytype) void {
    const args_type = @TypeOf(args);
    const info = @typeInfo(args_type);
    if (info != .@"struct" or !info.@"struct".is_tuple) {
        @compileError("Expected a tuple");
    }

    if (args.len == 0) return;

    const first = args[0];

    inline for (args) |item| {
        if (item != first) {
            @compileError("Types must be the same for args");
        }
    }
}

pub fn _ValidateSignedType(comptime number_type: type) void {
    const info = @typeInfo(number_type);
    if (info == .int and info.int.signedness == .unsigned) {
        @compileError(@typeName(number_type) ++ "Must be a type that can be negative");
    }
}
