const std = @import("std");
const MathTypes = @import("../../Math/MathTypes.zig");
const CameraRay = @import("../../Math/CameraRay.zig");
const TransformGizmo = @import("../../EditorPanels/TransformGizmo.zig");
const TransformHandles = @import("../../Renderer/TransformHandles.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;

const FOV: f32 = std.math.degreesToRadians(60.0);
const IDENTITY = Quat(f32){ .w = 1, .x = 0, .y = 0, .z = 0 };

/// A camera at `position` turned by `rotation`, its image `width` by `height`
fn MakeView(position: Vec3(f32), rotation: Quat(f32), width: f32, height: f32, display_scale: f32) TransformGizmo.View {
    return .{
        .Pose = .{ .Position = position, .Rotation = rotation },
        .Params = CameraRay.ComputeRayParams(FOV, width, height),
        .Width = width,
        .Height = height,
        .DisplayScale = display_scale,
    };
}

fn End(v: [4]f32) Vec3(f32) {
    return .{ .x = v[0], .y = v[1], .z = v[2] };
}

test "HandlesFor makes a shaft and a head along each world axis, from the entity" {
    const position = Vec3(f32){ .x = 1, .y = 2, .z = -10 };
    const handles = TransformGizmo.HandlesFor(position, MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, 1), .{}).?.Uniform;
    try std.testing.expectEqual(@as(u32, TransformHandles.MAX_SHAPES), handles.Count);
    for (std.enums.values(TransformGizmo.Axis), 0..) |axis, i| {
        const shaft = handles.Shapes[2 * i];
        const head = handles.Shapes[2 * i + 1];
        //the shaft starts at the entity, the head starts where the shaft ends and comes to a point further along
        try std.testing.expectEqual(position, End(shaft.A));
        try std.testing.expectEqual(End(shaft.B), End(head.A));
        try std.testing.expectEqual(@as(f32, 0), head.B[3]);
        try std.testing.expect(head.A[3] > shaft.A[3]);
        const along = End(head.B).SubVec(position);
        try std.testing.expectApproxEqAbs(@as(f32, 0), along.SubVec(TransformGizmo.AxisDir(axis).MulScalar(along.Len())).Len(), 0.0001);
    }
}

test "HandlesFor's arrows are the same length on screen near and far, times the display scale" {
    for ([_]f32{ 1, 1.5 }) |scale| {
        const view = MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, scale);
        for ([_]f32{ -3, -10, -60 }) |z| {
            const position = Vec3(f32){ .x = 0.2, .y = -0.1, .z = z };
            const handles = TransformGizmo.HandlesFor(position, view, .{}).?.Uniform;
            //the X arrow runs across the view at the entity's depth, so its length on screen is all of it
            const start = CameraRay.PointToPixel(view.Pose, view.Params, position).?;
            const tip = CameraRay.PointToPixel(view.Pose, view.Params, End(handles.Shapes[1].B)).?;
            try std.testing.expectApproxEqAbs(TransformGizmo.LENGTH_PIXELS * scale, tip.SubVec(start).Len(), 0.01);
        }
    }
}

test "HandlesFor has none for an entity behind the camera, or one far off the image" {
    const view = MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, 1);
    try std.testing.expect(TransformGizmo.HandlesFor(.{ .x = 0, .y = 0, .z = 5 }, view, .{}) == null);
    try std.testing.expect(TransformGizmo.HandlesFor(.{ .x = 0, .y = 0, .z = 0 }, view, .{}) == null);
    try std.testing.expect(TransformGizmo.HandlesFor(.{ .x = 200, .y = 0, .z = -10 }, view, .{}) == null);
}

test "HandlesFor's camera is the view's, w first, so the pass's rays are the editor's" {
    const view = MakeView(.{ .x = 1, .y = 2, .z = 3 }, Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = 1, .z = 0 }).Dir(), 0.4), 800, 600, 1);
    const handles = TransformGizmo.HandlesFor(view.Pose.Position.AddVec(view.Pose.Rotation.GetForwardDir().MulScalar(10)), view, .{}).?.Uniform;
    const pixel = Vec2(f32){ .x = 123.5, .y = 456.5 };
    const expected = CameraRay.MakeRay(view.Pose, view.Params, pixel);
    const ray = TransformHandles.PixelRay(handles, 123, 456);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ray.Dir.SubVec(expected.Dir).Len(), 0.00001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ray.Origin.SubVec(expected.Origin).Len(), 0.00001);
}

test "every pixel the pass paints is inside the rectangle it runs over, and it paints some" {
    //the pass's own test, run here over every pixel of the image: front on, looking down at an angle, one arrow
    //pointing nearly at the camera, near the image's edge, and close up
    const Case = struct { Camera: Vec3(f32), Rotation: Quat(f32), Entity: Vec3(f32) };
    const down = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 1, .y = 0.4, .z = 0 }).Dir(), -0.6);
    const cases = [_]Case{
        .{ .Camera = .{ .x = 0, .y = 0, .z = 0 }, .Rotation = IDENTITY, .Entity = .{ .x = 0, .y = 0, .z = -10 } },
        .{ .Camera = .{ .x = 2, .y = 6, .z = 8 }, .Rotation = down, .Entity = .{ .x = 2, .y = 0, .z = -1 } },
        .{ .Camera = .{ .x = 0.05, .y = 0.03, .z = 6 }, .Rotation = IDENTITY, .Entity = .{ .x = 0, .y = 0, .z = 0 } },
        .{ .Camera = .{ .x = 0, .y = 0, .z = 0 }, .Rotation = IDENTITY, .Entity = .{ .x = 6.5, .y = 3, .z = -10 } },
        .{ .Camera = .{ .x = 0, .y = 0, .z = 0 }, .Rotation = IDENTITY, .Entity = .{ .x = 0, .y = 0, .z = -0.3 } },
    };
    const width = 320;
    const height = 180;
    for (cases) |case| {
        const view = MakeView(case.Camera, case.Rotation, width, height, 1);
        const handles = TransformGizmo.HandlesFor(case.Entity, view, .{}).?.Uniform;
        var painted: u32 = 0;
        for (0..height) |y| {
            for (0..width) |x| {
                const ray = TransformHandles.PixelRay(handles, @intCast(x), @intCast(y));
                if (TransformHandles.Nearest(handles, ray) == null) continue;
                painted += 1;
                try std.testing.expect(x >= handles.RectX and x < handles.RectX + handles.RectWidth);
                try std.testing.expect(y >= handles.RectY and y < handles.RectY + handles.RectHeight);
            }
        }
        try std.testing.expect(painted > 50);
        try std.testing.expect(handles.RectX + handles.RectWidth <= width and handles.RectY + handles.RectHeight <= height);
    }
}

test "ShadeHit paints a handle its color facing the camera and darker turned away" {
    const shape = TransformHandles.Shape{ .A = .{ 0, 0, 0, 1 }, .B = .{ 0, 1, 0, 1 }, .Color = .{ 0.5, 1, 0.25, 1 } };
    const ray = CameraRay.Ray{ .Origin = .{ .x = 0, .y = 0.5, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    const facing = TransformHandles.ShadeHit(shape, TransformHandles.ShapeHit(shape, ray), ray);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), facing.x, 0.0001);
    try std.testing.expectEqual(@as(f32, 1), facing.w);
    const grazing = CameraRay.Ray{ .Origin = .{ .x = 0.99, .y = 0.5, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expect(TransformHandles.ShadeHit(shape, TransformHandles.ShapeHit(shape, grazing), grazing).x < 0.3);
}

//==================================Which arrows, picking, dragging==================================

const FRONT_VIEW = struct {
    fn Get() TransformGizmo.View {
        return MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, 1);
    }
};
const ENTITY = Vec3(f32){ .x = 0, .y = 0, .z = -10 };

/// The ray through where `point` is seen
fn RayAt(view: TransformGizmo.View, point: Vec3(f32)) CameraRay.Ray {
    return CameraRay.MakeRay(view.Pose, view.Params, CameraRay.PointToPixel(view.Pose, view.Params, point).?);
}

test "HandlesFor shows only the arrows asked for, and none is nothing to show" {
    const view = FRONT_VIEW.Get();
    const z_only = TransformGizmo.HandlesFor(ENTITY, view, .{ .Axes = .initOne(.Z) }).?;
    try std.testing.expectEqual(@as(u32, 2), z_only.Uniform.Count);
    try std.testing.expectEqual(TransformGizmo.Axis.Z, z_only.ShapeAxes[0]);
    try std.testing.expectEqual(TransformGizmo.Axis.Z, z_only.ShapeAxes[1]);
    try std.testing.expect(TransformGizmo.HandlesFor(ENTITY, view, .{ .Axes = .empty }) == null);
}

test "HandlesFor lightens only the highlighted arrow" {
    const view = FRONT_VIEW.Get();
    const plain = TransformGizmo.HandlesFor(ENTITY, view, .{}).?;
    const lit = TransformGizmo.HandlesFor(ENTITY, view, .{ .Highlight = .Y }).?;
    for (0..TransformHandles.MAX_SHAPES) |i| {
        const before = plain.Uniform.Shapes[i].Color;
        const after = lit.Uniform.Shapes[i].Color;
        if (lit.ShapeAxes[i] == .Y) {
            try std.testing.expect(after[0] > before[0] and after[2] > before[2]);
        } else {
            try std.testing.expectEqual(before, after);
        }
    }
}

test "AxisAt picks the arrow under a pixel, the head and the shaft alike, and none beside them" {
    const view = FRONT_VIEW.Get();
    const handles = TransformGizmo.HandlesFor(ENTITY, view, .{}).?;
    const unit = view.UnitsPerPixel(10);
    //along the X arrow's shaft, and on its head
    try std.testing.expectEqual(TransformGizmo.Axis.X, handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 30 * unit, .y = 0, .z = 0 }))).?);
    try std.testing.expectEqual(TransformGizmo.Axis.X, handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 80 * unit, .y = 0, .z = 0 }))).?);
    try std.testing.expectEqual(TransformGizmo.Axis.Y, handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 0, .y = 50 * unit, .z = 0 }))).?);
    //between the arrows, and past the X arrow's point
    try std.testing.expect(handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 40 * unit, .y = 40 * unit, .z = 0 }))) == null);
    try std.testing.expect(handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 100 * unit, .y = 0, .z = 0 }))) == null);
}

test "Drag moves along its axis only, by as much as the mouse moved, keeping the spot grabbed under it" {
    const view = FRONT_VIEW.Get();
    const unit = view.UnitsPerPixel(10);
    const grab_point = ENTITY.AddVec(.{ .x = 30 * unit, .y = 0, .z = 0 });
    const grab_pixel = CameraRay.PointToPixel(view.Pose, view.Params, grab_point).?;
    const drag = TransformGizmo.Drag.Start(.X, ENTITY, RayAt(view, grab_point)).?;

    //50 pixels straight right: the spot grabbed, moved with the entity, is seen exactly where the mouse is
    const right = grab_pixel.AddVec(.{ .x = 50, .y = 0 });
    const move = drag.WorldMove(CameraRay.MakeRay(view.Pose, view.Params, right)).?;
    try std.testing.expectApproxEqAbs(50 * unit, move.x, 0.0001);
    try std.testing.expectEqual(@as(f32, 0), move.y);
    try std.testing.expectEqual(@as(f32, 0), move.z);
    const moved_grab = CameraRay.PointToPixel(view.Pose, view.Params, grab_point.AddVec(move)).?;
    try std.testing.expectApproxEqAbs(right.x, moved_grab.x, 0.01);
    try std.testing.expectApproxEqAbs(right.y, moved_grab.y, 0.01);

    //50 right and 20 down: still only along x, about as far. Not exactly: the nearest point on the axis to a ray
    //sloping down to it is a little nearer than straight across
    const diagonal = drag.WorldMove(CameraRay.MakeRay(view.Pose, view.Params, grab_pixel.AddVec(.{ .x = 50, .y = 20 }))).?;
    try std.testing.expectApproxEqAbs(50 * unit, diagonal.x, 0.01 * 50 * unit);
    try std.testing.expectEqual(@as(f32, 0), diagonal.y);
    try std.testing.expectEqual(@as(f32, 0), diagonal.z);

    //not moved yet: no move
    const still = drag.WorldMove(RayAt(view, grab_point)).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0), still.Len(), 0.00001);
}

test "Drag can't start or follow along an arrow pointing straight at the camera" {
    const view = FRONT_VIEW.Get();
    //the Z arrow points at the camera, which looks down -z
    try std.testing.expect(TransformGizmo.Drag.Start(.Z, ENTITY, RayAt(view, ENTITY)) == null);
    const drag = TransformGizmo.Drag.Start(.X, ENTITY, RayAt(view, ENTITY)).?;
    //a ray running along the X axis gives no place on it
    try std.testing.expect(drag.WorldMove(.{ .Origin = ENTITY.AddVec(.{ .x = -5, .y = 0, .z = 0 }), .Dir = .{ .x = 1, .y = 0, .z = 0 } }) == null);
}

test "AxisAt names the right arrow when only some are shown, which packs their shapes from the front" {
    const view = FRONT_VIEW.Get();
    const handles = TransformGizmo.HandlesFor(ENTITY, view, .{ .Axes = .initOne(.Y) }).?;
    const unit = view.UnitsPerPixel(10);
    try std.testing.expectEqual(TransformGizmo.Axis.Y, handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 0, .y = 50 * unit, .z = 0 }))).?);
    try std.testing.expect(handles.AxisAt(RayAt(view, ENTITY.AddVec(.{ .x = 50 * unit, .y = 0, .z = 0 }))) == null);
}
