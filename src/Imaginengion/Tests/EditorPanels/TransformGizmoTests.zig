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
/// An entity turned about all three axes
const TURNED_ENTITY = Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.5, .y = 1, .z = 0.3 }).Dir(), 0.8);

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
    const handles = TransformGizmo.HandlesFor(.World(position), MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, 1), .{}).?.Uniform;
    try std.testing.expectEqual(@as(u32, 6), handles.Count);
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
            const handles = TransformGizmo.HandlesFor(.World(position), view, .{}).?.Uniform;
            //the X arrow runs across the view at the entity's depth, so its length on screen is all of it
            const start = CameraRay.PointToPixel(view.Pose, view.Params, position).?;
            const tip = CameraRay.PointToPixel(view.Pose, view.Params, End(handles.Shapes[1].B)).?;
            try std.testing.expectApproxEqAbs(TransformGizmo.LENGTH_PIXELS * scale, tip.SubVec(start).Len(), 0.01);
        }
    }
}

test "HandlesFor has none for an entity behind the camera, or one far off the image" {
    const view = MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, 1);
    try std.testing.expect(TransformGizmo.HandlesFor(.World(.{ .x = 0, .y = 0, .z = 5 }), view, .{}) == null);
    try std.testing.expect(TransformGizmo.HandlesFor(.World(.{ .x = 0, .y = 0, .z = 0 }), view, .{}) == null);
    try std.testing.expect(TransformGizmo.HandlesFor(.World(.{ .x = 200, .y = 0, .z = -10 }), view, .{}) == null);
}

test "HandlesFor's camera is the view's, w first, so the pass's rays are the editor's" {
    const view = MakeView(.{ .x = 1, .y = 2, .z = 3 }, Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.3, .y = 1, .z = 0 }).Dir(), 0.4), 800, 600, 1);
    const handles = TransformGizmo.HandlesFor(.World(view.Pose.Position.AddVec(view.Pose.Rotation.GetForwardDir().MulScalar(10))), view, .{}).?.Uniform;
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
        //the arrows, then the scale handles and rings on an entity turned so its cubes' corners stick out toward the
        //camera and its rings are at a slant
        const turned = TransformGizmo.Frame.World(case.Entity).Turned(TURNED_ENTITY);
        const frames = [_]TransformGizmo.Frame{ .World(case.Entity), turned, turned };
        for (frames, [_]TransformGizmo.Mode{ .Move, .Scale, .Rotate }) |frame, mode| {
            const handles = TransformGizmo.HandlesFor(frame, view, .{ .Mode = mode }).?.Uniform;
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
    const z_only = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Axes = .initOne(.Z) }).?;
    try std.testing.expectEqual(@as(u32, 2), z_only.Uniform.Count);
    try std.testing.expectEqual(TransformGizmo.Part.Z, z_only.ShapeParts[0]);
    try std.testing.expectEqual(TransformGizmo.Part.Z, z_only.ShapeParts[1]);
    try std.testing.expect(TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Axes = .empty }) == null);
}

test "HandlesFor lightens only the highlighted arrow" {
    const view = FRONT_VIEW.Get();
    const plain = TransformGizmo.HandlesFor(.World(ENTITY), view, .{}).?;
    const lit = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Highlight = .Y }).?;
    for (0..lit.Uniform.Count) |i| {
        const before = plain.Uniform.Shapes[i].Color;
        const after = lit.Uniform.Shapes[i].Color;
        if (lit.ShapeParts[i] == .Y) {
            try std.testing.expect(after[0] > before[0] and after[2] > before[2]);
        } else {
            try std.testing.expectEqual(before, after);
        }
    }
}

test "PartAt picks the arrow under a pixel, the head and the shaft alike, and none beside them" {
    const view = FRONT_VIEW.Get();
    const handles = TransformGizmo.HandlesFor(.World(ENTITY), view, .{}).?;
    const unit = view.UnitsPerPixel(10);
    //along the X arrow's shaft, and on its head
    try std.testing.expectEqual(TransformGizmo.Part.X, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 30 * unit, .y = 0, .z = 0 }))).?);
    try std.testing.expectEqual(TransformGizmo.Part.X, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 80 * unit, .y = 0, .z = 0 }))).?);
    try std.testing.expectEqual(TransformGizmo.Part.Y, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 0, .y = 50 * unit, .z = 0 }))).?);
    //between the arrows, and past the X arrow's point
    try std.testing.expect(handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 40 * unit, .y = 40 * unit, .z = 0 }))) == null);
    try std.testing.expect(handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 100 * unit, .y = 0, .z = 0 }))) == null);
}

test "Drag moves along its axis only, by as much as the mouse moved, keeping the spot grabbed under it" {
    const view = FRONT_VIEW.Get();
    const unit = view.UnitsPerPixel(10);
    const grab_point = ENTITY.AddVec(.{ .x = 30 * unit, .y = 0, .z = 0 });
    const grab_pixel = CameraRay.PointToPixel(view.Pose, view.Params, grab_point).?;
    const drag = TransformGizmo.Drag.Start(.X, .World(ENTITY), RayAt(view, grab_point)).?;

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
    try std.testing.expect(TransformGizmo.Drag.Start(.Z, .World(ENTITY), RayAt(view, ENTITY)) == null);
    const drag = TransformGizmo.Drag.Start(.X, .World(ENTITY), RayAt(view, ENTITY)).?;
    //a ray running along the X axis gives no place on it
    try std.testing.expect(drag.WorldMove(.{ .Origin = ENTITY.AddVec(.{ .x = -5, .y = 0, .z = 0 }), .Dir = .{ .x = 1, .y = 0, .z = 0 } }) == null);
}

test "PartAt names the right arrow when only some are shown, which packs their shapes from the front" {
    const view = FRONT_VIEW.Get();
    const handles = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Axes = .initOne(.Y) }).?;
    const unit = view.UnitsPerPixel(10);
    try std.testing.expectEqual(TransformGizmo.Part.Y, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 0, .y = 50 * unit, .z = 0 }))).?);
    try std.testing.expect(handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 50 * unit, .y = 0, .z = 0 }))) == null);
}

//==================================Overlay entities==================================

const OverlayCanvas = @import("../../Math/OverlayCanvas.zig");

/// A camera turned and moved off the origin, and its canvas with 2 pixels to a canvas unit
const TurnedOverlay = struct {
    View: TransformGizmo.View,
    Canvas: OverlayCanvas.CanvasTransform,

    fn Get() TurnedOverlay {
        const view = MakeView(.{ .x = 3, .y = 1, .z = 4 }, Quat(f32).FromAxisAngle((Vec3(f32){ .x = 0.4, .y = 1, .z = 0.2 }).Dir(), 0.9), 800, 600, 1);
        return .{ .View = view, .Canvas = OverlayCanvas.ComputeCanvasTransform(view.Pose, @tan(FOV / 2), 600, 2) };
    }
};

test "an overlay entity's arrows start where it's drawn and run along the screen, for a turned camera" {
    const overlay = TurnedOverlay.Get();
    const canvas_position = Vec3(f32){ .x = 40, .y = -30, .z = 0 };
    const frame = TransformGizmo.Frame.Canvas(canvas_position, overlay.Canvas);
    try std.testing.expectApproxEqAbs(@as(f32, 0), frame.Origin.SubVec(overlay.Canvas.ToWorldPoint(canvas_position)).Len(), 0.0001);

    const handles = TransformGizmo.HandlesFor(frame, overlay.View, .{ .Axes = TransformGizmo.OverlayAxes(.Move) }).?;
    try std.testing.expectEqual(@as(u32, 4), handles.Uniform.Count);
    //X's point is level with the entity on screen and to its right, Y's straight above it, both the arrows' length away
    const start = CameraRay.PointToPixel(overlay.View.Pose, overlay.View.Params, frame.Origin).?;
    const x_tip = CameraRay.PointToPixel(overlay.View.Pose, overlay.View.Params, End(handles.Uniform.Shapes[1].B)).?;
    const y_tip = CameraRay.PointToPixel(overlay.View.Pose, overlay.View.Params, End(handles.Uniform.Shapes[3].B)).?;
    try std.testing.expectApproxEqAbs(start.y, x_tip.y, 0.01);
    try std.testing.expectApproxEqAbs(start.x + TransformGizmo.LENGTH_PIXELS, x_tip.x, 0.01);
    try std.testing.expectApproxEqAbs(start.x, y_tip.x, 0.01);
    try std.testing.expectApproxEqAbs(start.y - TransformGizmo.LENGTH_PIXELS, y_tip.y, 0.01);
    try std.testing.expect(!TransformGizmo.OverlayAxes(.Move).contains(.Z));
}

test "dragging an overlay entity's arrow moves it by the pixels dragged, in canvas units" {
    const overlay = TurnedOverlay.Get();
    const frame = TransformGizmo.Frame.Canvas(.{ .x = 40, .y = -30, .z = 0 }, overlay.Canvas);
    const grab_pixel = CameraRay.PointToPixel(overlay.View.Pose, overlay.View.Params, frame.Origin.AddVec(frame.Dir(.X).MulScalar(0.01))).?;
    const drag = TransformGizmo.Drag.Start(.X, frame, CameraRay.MakeRay(overlay.View.Pose, overlay.View.Params, grab_pixel)).?;
    const world_move = drag.WorldMove(CameraRay.MakeRay(overlay.View.Pose, overlay.View.Params, grab_pixel.AddVec(.{ .x = 50, .y = 0 }))).?;
    //2 pixels to a canvas unit
    const move = TransformGizmo.CanvasMove(overlay.Canvas, world_move);
    try std.testing.expectApproxEqAbs(@as(f32, 25), move.x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), move.y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), move.z, 0.001);
    //the same as moving the point on the canvas
    const by_points = overlay.Canvas.ToCanvasPoint(frame.Origin.AddVec(world_move)).SubVec(overlay.Canvas.ToCanvasPoint(frame.Origin));
    try std.testing.expectApproxEqAbs(@as(f32, 0), by_points.SubVec(move).Len(), 0.001);
}

test "the pass paints every arrow whole for a camera whose rotation has drifted a little off unit length" {
    //what the editor camera's script did before it renormalized: products of small turns, a few parts in 100000 off.
    //A ray that long or short swells or empties the cones, since RayCappedCone solves for unit rays
    const turned = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.6).MulQuat(Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, -0.5));
    for ([_]f32{ 0.99998, 1.00002 }) |drift| {
        const drifted = Quat(f32){ .w = turned.w * drift, .x = turned.x * drift, .y = turned.y * drift, .z = turned.z * drift };
        const camera = ENTITY.SubVec(turned.GetForwardDir().MulScalar(25));
        const exact = MakeView(camera, turned, 1600, 900, 1.5);
        const handles = TransformGizmo.HandlesFor(.World(ENTITY), MakeView(camera, drifted, 1600, 900, 1.5), .{}).?.Uniform;
        for (handles.Shapes[0..handles.Count]) |shape| {
            //a point a third of the way in from the side facing the camera, so well inside the shape: its pixel (found
            //with the exact camera) has to hit it
            const middle = End(shape.A).Lerp(End(shape.B), 0.3);
            const ray = RayAt(exact, middle);
            const pixel = CameraRay.PointToPixel(exact.Pose, exact.Params, middle).?;
            try std.testing.expect(TransformHandles.ShapeHit(shape, TransformHandles.PixelRay(handles, @intFromFloat(pixel.x), @intFromFloat(pixel.y))).IsHit());
            //and a pixel well beside the shaft must not
            const beside = CameraRay.PointToPixel(exact.Pose, exact.Params, middle.AddVec(ray.Dir.Cross(End(shape.B).SubVec(End(shape.A))).Dir().MulScalar(@max(shape.A[3], shape.B[3]) * 4 + 0.01))).?;
            try std.testing.expect(!TransformHandles.ShapeHit(shape, TransformHandles.PixelRay(handles, @intFromFloat(beside.x), @intFromFloat(beside.y))).IsHit());
        }
    }
}

//==================================Scale handles==================================

test "a Cube shape is hit where its turned faces are, its turn read w first" {
    //a cube of half size 1 turned 45 degrees about z: its corner reaches out to x = sqrt(2)
    const turned = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, std.math.pi / 4.0);
    const cube = TransformHandles.Shape.Cube(.{ .x = 0, .y = 0, .z = 0 }, 1, turned, .{ .x = 1, .y = 1, .z = 1 });
    const straight = TransformHandles.Shape.Cube(.{ .x = 0, .y = 0, .z = 0 }, 1, IDENTITY, .{ .x = 1, .y = 1, .z = 1 });
    const past_face = CameraRay.Ray{ .Origin = .{ .x = 1.3, .y = 0, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expect(TransformHandles.ShapeHit(cube, past_face).IsHit());
    try std.testing.expect(!TransformHandles.ShapeHit(straight, past_face).IsHit());
    //straight on through the middle, the front face is 1 in front of the center
    const middle = CameraRay.Ray{ .Origin = .{ .x = 0, .y = 0, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expectApproxEqAbs(@as(f32, 4), TransformHandles.ShapeHit(straight, middle).T, 0.0001);
    //a ray past its corner misses
    const past_corner = CameraRay.Ray{ .Origin = .{ .x = 1.5, .y = 0, .z = 5 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expect(!TransformHandles.ShapeHit(cube, past_corner).IsHit());
}

test "HandlesFor's scale handles are a shaft and a cube along each of the entity's own axes, and a cube in the centre" {
    const view = FRONT_VIEW.Get();
    const frame = TransformGizmo.Frame.World(ENTITY).Turned(TURNED_ENTITY);
    const handles = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Scale }).?;
    const uniform = handles.Uniform;
    try std.testing.expectEqual(@as(u32, 7), uniform.Count);
    const unit = view.UnitsPerPixel(view.Depth(ENTITY));
    for (std.enums.values(TransformGizmo.Axis), 0..) |axis, i| {
        const shaft = uniform.Shapes[2 * i];
        const cube = uniform.Shapes[2 * i + 1];
        try std.testing.expectEqual(TransformHandles.ShapeKind.CappedCone, shaft.Kind);
        try std.testing.expectEqual(TransformHandles.ShapeKind.Cube, cube.Kind);
        try std.testing.expectEqual(TransformGizmo.Part.Of(axis), handles.ShapeParts[2 * i]);
        try std.testing.expectEqual(TransformGizmo.Part.Of(axis), handles.ShapeParts[2 * i + 1]);
        //the shaft runs from the entity to the cube's middle, which is along the entity's own axis, turned with it, so
        //its far face is the arrows' length out
        const own_dir = TransformGizmo.AxisDir(axis).QuatRotate(TURNED_ENTITY);
        try std.testing.expectEqual(ENTITY, End(shaft.A));
        try std.testing.expectEqual(End(shaft.B), End(cube.A));
        const expected_center = ENTITY.AddVec(own_dir.MulScalar((TransformGizmo.LENGTH_PIXELS - TransformGizmo.CUBE_HALF_PIXELS) * unit));
        try std.testing.expectApproxEqAbs(@as(f32, 0), End(cube.A).SubVec(expected_center).Len(), 0.0001);
        try std.testing.expectApproxEqAbs(TransformGizmo.CUBE_HALF_PIXELS * unit, cube.A[3], 0.00001);
        for (cube.B, TURNED_ENTITY.Normalized().ToArray()) |got, want| try std.testing.expectApproxEqAbs(want, got, 0.00001);
    }
    const centre = uniform.Shapes[6];
    try std.testing.expectEqual(TransformHandles.ShapeKind.Cube, centre.Kind);
    try std.testing.expectEqual(TransformGizmo.Part.Centre, handles.ShapeParts[6]);
    try std.testing.expectEqual(ENTITY, End(centre.A));
    try std.testing.expectApproxEqAbs(TransformGizmo.CENTRE_HALF_PIXELS * unit, centre.A[3], 0.00001);
}

test "PartAt picks a scale handle's cube and shaft, the centre cube, and nothing past a cube" {
    const view = FRONT_VIEW.Get();
    //turned about z only, so all of X and Y's handles are across the view
    const spin = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, 0.5);
    const frame = TransformGizmo.Frame.World(ENTITY).Turned(spin);
    const handles = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Scale }).?;
    const unit = view.UnitsPerPixel(10);
    const x_dir = frame.Dir(.X);
    const y_dir = frame.Dir(.Y);
    try std.testing.expectEqual(TransformGizmo.Part.X, handles.PartAt(RayAt(view, ENTITY.AddVec(x_dir.MulScalar(84 * unit)))).?);
    try std.testing.expectEqual(TransformGizmo.Part.X, handles.PartAt(RayAt(view, ENTITY.AddVec(x_dir.MulScalar(40 * unit)))).?);
    try std.testing.expectEqual(TransformGizmo.Part.Y, handles.PartAt(RayAt(view, ENTITY.AddVec(y_dir.MulScalar(84 * unit)))).?);
    //on top of the Z cube, which points straight at the camera and is right in front of it
    try std.testing.expectEqual(TransformGizmo.Part.Centre, handles.PartAt(RayAt(view, ENTITY.AddVec(x_dir.MulScalar(3 * unit)))).?);
    try std.testing.expect(handles.PartAt(RayAt(view, ENTITY.AddVec(x_dir.MulScalar(100 * unit)))) == null);
    //the cube is turned with the entity: 4 pixels across the axis from the middle of the X cube is on it, past the
    //shaft's 2. Turned with the world instead, that point would be off its edge for a different spot
    try std.testing.expectEqual(TransformGizmo.Part.X, handles.PartAt(RayAt(view, ENTITY.AddVec(x_dir.MulScalar(88 * unit)).AddVec(y_dir.MulScalar(5 * unit)))).?);
}

test "HandlesFor lightens only the centre cube when it's highlighted" {
    const view = FRONT_VIEW.Get();
    const plain = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Mode = .Scale }).?;
    const lit = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Mode = .Scale, .Highlight = .Centre }).?;
    for (0..lit.Uniform.Count) |i| {
        const before = plain.Uniform.Shapes[i].Color;
        const after = lit.Uniform.Shapes[i].Color;
        if (lit.ShapeParts[i] == .Centre) {
            try std.testing.expect(after[0] > before[0]);
        } else {
            try std.testing.expectEqual(before, after);
        }
    }
}

test "the scale handles keep their centre cube with no axis shown" {
    const handles = TransformGizmo.HandlesFor(.World(ENTITY), FRONT_VIEW.Get(), .{ .Mode = .Scale, .Axes = .empty }).?;
    try std.testing.expectEqual(@as(u32, 1), handles.Uniform.Count);
    try std.testing.expectEqual(TransformGizmo.Part.Centre, handles.ShapeParts[0]);
}

test "an overlay entity's scale handles turn on screen with the entity's own turn on the canvas" {
    const overlay = TurnedOverlay.Get();
    //turned a quarter of the way round, counterclockwise as the canvas's x and y go
    const angle: f32 = 0.6;
    const frame = TransformGizmo.Frame.Canvas(.{ .x = 40, .y = -30, .z = 0 }, overlay.Canvas).Turned(Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, angle));
    const handles = TransformGizmo.HandlesFor(frame, overlay.View, .{ .Mode = .Scale, .Axes = TransformGizmo.OverlayAxes(.Scale) }).?;
    const start = CameraRay.PointToPixel(overlay.View.Pose, overlay.View.Params, frame.Origin).?;
    const x_cube = CameraRay.PointToPixel(overlay.View.Pose, overlay.View.Params, End(handles.Uniform.Shapes[1].A)).?;
    const reach = TransformGizmo.LENGTH_PIXELS - TransformGizmo.CUBE_HALF_PIXELS;
    //the screen's y runs down
    try std.testing.expectApproxEqAbs(start.x + reach * @cos(angle), x_cube.x, 0.01);
    try std.testing.expectApproxEqAbs(start.y - reach * @sin(angle), x_cube.y, 0.01);
}

test "Nearest takes a shape painted on top over a nearer one, and the nearer of two alike" {
    var uniform = std.mem.zeroes(TransformHandles.Uniform);
    const white = Vec3(f32){ .x = 1, .y = 1, .z = 1 };
    //along the ray: a near cube, a far one on top, and one between that isn't
    uniform.Shapes[0] = TransformHandles.Shape.Cube(.{ .x = 0, .y = 0, .z = -2 }, 0.5, IDENTITY, white);
    uniform.Shapes[1] = TransformHandles.Shape.Cube(.{ .x = 0, .y = 0, .z = -8 }, 0.5, IDENTITY, white);
    uniform.Shapes[1].OnTop = 1;
    uniform.Shapes[2] = TransformHandles.Shape.Cube(.{ .x = 0, .y = 0, .z = -5 }, 0.5, IDENTITY, white);
    uniform.Count = 3;
    const ray = CameraRay.Ray{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expectEqual(@as(u32, 1), TransformHandles.Nearest(uniform, ray).?.Index);
    //past the one on top, the nearest of the rest
    const beside = CameraRay.Ray{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = (Vec3(f32){ .x = 0.1, .y = 0, .z = -1 }).Dir() };
    try std.testing.expectEqual(@as(u32, 0), TransformHandles.Nearest(uniform, beside).?.Index);
}

//==================================Scale dragging==================================

/// The pixel `point` is seen at
fn PixelOf(view: TransformGizmo.View, point: Vec3(f32)) Vec2(f32) {
    return CameraRay.PointToPixel(view.Pose, view.Params, point).?;
}

fn RayThrough(view: TransformGizmo.View, pixel: Vec2(f32)) CameraRay.Ray {
    return CameraRay.MakeRay(view.Pose, view.Params, pixel);
}

test "dragging a scale handle a handle's length out doubles that axis's scale, and only that axis's" {
    const view = FRONT_VIEW.Get();
    const frame = TransformGizmo.Frame.World(ENTITY);
    const unit = view.UnitsPerPixel(view.Depth(ENTITY));
    const grab_pixel = PixelOf(view, ENTITY.AddVec(.{ .x = 84 * unit, .y = 0, .z = 0 }));
    const drag = TransformGizmo.ScaleDrag.Start(.X, frame, view, RayThrough(view, grab_pixel)).?;
    //where it was grabbed, nothing changes; a handle's length to the right doubles; half of one to the left halves
    try std.testing.expectApproxEqAbs(@as(f32, 1), drag.Factor(RayThrough(view, grab_pixel)).?, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2), drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = TransformGizmo.LENGTH_PIXELS, .y = 0 }))).?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = -TransformGizmo.LENGTH_PIXELS / 2, .y = 0 }))).?, 0.001);
    //up and down the screen barely count: the nearest point on the axis to a ray above it shifts only a little with
    //perspective
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = -TransformGizmo.LENGTH_PIXELS / 2, .y = 40 }))).?, 0.01);
    const scaled = drag.Scaled(.{ .x = 2, .y = 3, .z = 4 }, 2);
    try std.testing.expectEqual(Vec3(f32){ .x = 4, .y = 3, .z = 4 }, scaled);
}

test "a scale drag never shrinks past MIN_SCALE_FACTOR, so the scale never reaches 0 or flips" {
    const view = FRONT_VIEW.Get();
    const unit = view.UnitsPerPixel(view.Depth(ENTITY));
    const grab_pixel = PixelOf(view, ENTITY.AddVec(.{ .x = 0, .y = 84 * unit, .z = 0 }));
    const drag = TransformGizmo.ScaleDrag.Start(.Y, .World(ENTITY), view, RayThrough(view, grab_pixel)).?;
    //far past the entity, down the screen
    const factor = drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = 0, .y = 300 }))).?;
    try std.testing.expectEqual(TransformGizmo.MIN_SCALE_FACTOR, factor);
    try std.testing.expect(drag.Scaled(.{ .x = 1, .y = 2, .z = 1 }, factor).y > 0);
}

test "a scale handle's cube stays under the mouse as it's dragged, along an entity's turned axis" {
    const view = FRONT_VIEW.Get();
    const spin = Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, 0.5);
    const frame = TransformGizmo.Frame.World(ENTITY).Turned(spin);
    const before = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Scale }).?.Uniform;
    //grabbed at the X cube's middle
    const grab_pixel = PixelOf(view, End(before.Shapes[1].A));
    const drag = TransformGizmo.ScaleDrag.Start(.X, frame, view, RayThrough(view, grab_pixel)).?;
    for ([_]f32{ 50, -30 }) |pixels| {
        //moved along the turned axis on screen (the screen's y runs down)
        const mouse = grab_pixel.AddVec(.{ .x = pixels * @cos(0.5), .y = -pixels * @sin(0.5) });
        const factor = drag.Factor(RayThrough(view, mouse)).?;
        const after = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Scale, .Stretch = drag.Stretch(factor) }).?.Uniform;
        const cube = PixelOf(view, End(after.Shapes[1].A));
        try std.testing.expectApproxEqAbs(mouse.x, cube.x, 0.05);
        try std.testing.expectApproxEqAbs(mouse.y, cube.y, 0.05);
        //the other handles stay as they were
        try std.testing.expectEqual(before.Shapes[3].A, after.Shapes[3].A);
        try std.testing.expectEqual(before.Shapes[6].A, after.Shapes[6].A);
    }
}

test "dragging the centre cube up and right grows all three axes, down and left shrinks them" {
    //a turned camera: up and right are the screen's, not the world's
    const view = TurnedOverlay.Get().View;
    const entity = view.Pose.Position.AddVec(view.Pose.Rotation.GetForwardDir().MulScalar(10));
    const frame = TransformGizmo.Frame.World(entity).Turned(TURNED_ENTITY);
    const grab_pixel = PixelOf(view, entity);
    const handles = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Scale }).?;
    try std.testing.expectEqual(TransformGizmo.Part.Centre, handles.PartAt(RayThrough(view, grab_pixel)).?);
    const drag = TransformGizmo.ScaleDrag.Start(.Centre, frame, view, RayThrough(view, grab_pixel)).?;
    const grow = drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = 30, .y = -30 }))).?;
    const shrink = drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = -30, .y = 30 }))).?;
    try std.testing.expect(grow > 1.2);
    try std.testing.expect(shrink < 0.8);
    //across that line, it stays
    try std.testing.expectApproxEqAbs(@as(f32, 1), drag.Factor(RayThrough(view, grab_pixel.AddVec(.{ .x = 30, .y = 30 }))).?, 0.001);
    try std.testing.expectEqual(Vec3(f32){ .x = 2 * grow, .y = 3 * grow, .z = 4 * grow }, drag.Scaled(.{ .x = 2, .y = 3, .z = 4 }, grow));
    try std.testing.expectEqual(Vec3(f32){ .x = grow, .y = grow, .z = grow }, drag.Stretch(grow));
}

test "a scale handle pointing straight at the camera can't be dragged" {
    const view = FRONT_VIEW.Get();
    try std.testing.expect(TransformGizmo.ScaleDrag.Start(.Z, .World(ENTITY), view, RayAt(view, ENTITY)) == null);
    //nor can anything of an entity behind the camera
    try std.testing.expect(TransformGizmo.ScaleDrag.Start(.Centre, .World(.{ .x = 0, .y = 0, .z = 5 }), view, RayAt(view, ENTITY)) == null);
}

//==================================Rotate rings==================================

const RING_COLOR = Vec3(f32){ .x = 1, .y = 1, .z = 1 };
const BACK = Vec3(f32){ .x = 0, .y = 0, .z = 1 };

test "a Ring shape is hit on its tube, whole all the way round when it faces the camera, and not in its middle" {
    //radius 1 around z, tube 0.05, seen straight on from z = 10
    const ring = TransformHandles.Shape.Ring(.{ .x = 0, .y = 0, .z = 0 }, 1, BACK, 0.05, BACK, RING_COLOR);
    for (0..8) |i| {
        const angle = @as(f32, @floatFromInt(i)) * std.math.pi / 4.0;
        const on_tube = CameraRay.Ray{ .Origin = .{ .x = @cos(angle), .y = @sin(angle), .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
        const hit = TransformHandles.ShapeHit(ring, on_tube);
        try std.testing.expect(hit.IsHit());
        //the tube's front, a tube's radius in front of the ring's plane, facing the camera
        try std.testing.expectApproxEqAbs(@as(f32, 10 - 0.05), hit.T, 0.05 * 2 * TransformHandles.RING_HIT_SHARE);
        try std.testing.expectApproxEqAbs(@as(f32, 1), hit.Normal.z, 0.01);
    }
    const middle = CameraRay.Ray{ .Origin = .{ .x = 0.2, .y = 0.1, .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expect(!TransformHandles.ShapeHit(ring, middle).IsHit());
    const beside = CameraRay.Ray{ .Origin = .{ .x = 1.07, .y = 0, .z = 10 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expect(!TransformHandles.ShapeHit(ring, beside).IsHit());
    //nor from inside its tube
    const inside = CameraRay.Ray{ .Origin = .{ .x = 1, .y = 0, .z = 0 }, .Dir = .{ .x = 0, .y = 0, .z = -1 } };
    try std.testing.expect(TransformHandles.ShapeHit(ring, inside).StartedInside);
}

test "a Ring shape seen at a slant is only its nearer half" {
    //radius 1 around y, lying flat, seen from up and in front, looking down at it
    const camera = Vec3(f32){ .x = 0, .y = 6, .z = 8 };
    const toward_camera = camera.Dir();
    const ring = TransformHandles.Shape.Ring(.{ .x = 0, .y = 0, .z = 0 }, 1, .{ .x = 0, .y = 1, .z = 0 }, 0.05, toward_camera, RING_COLOR);
    const at = struct {
        fn Ray(from: Vec3(f32), point: Vec3(f32)) CameraRay.Ray {
            return .{ .Origin = from, .Dir = point.SubVec(from).Dir() };
        }
    };
    //the near side, and its two ends at the sides
    try std.testing.expect(TransformHandles.ShapeHit(ring, at.Ray(camera, .{ .x = 0, .y = 0, .z = 1 })).IsHit());
    try std.testing.expect(TransformHandles.ShapeHit(ring, at.Ray(camera, .{ .x = 0.71, .y = 0, .z = 0.71 })).IsHit());
    try std.testing.expect(TransformHandles.ShapeHit(ring, at.Ray(camera, .{ .x = -0.99, .y = 0, .z = 0.1 })).IsHit());
    //the far side is cut away
    try std.testing.expect(!TransformHandles.ShapeHit(ring, at.Ray(camera, .{ .x = 0, .y = 0, .z = -1 })).IsHit());
    try std.testing.expect(!TransformHandles.ShapeHit(ring, at.Ray(camera, .{ .x = -0.71, .y = 0, .z = -0.71 })).IsHit());
}

test "a Ring shape level with the screen is whole off to the side of it too" {
    //the camera looks down -z at a ring far to its right: the ring's right side is farther from the camera than its
    //center, but no deeper in the view, and it's seen as a whole circle
    const ring = TransformHandles.Shape.Ring(.{ .x = 6, .y = 0, .z = -10 }, 1, BACK, 0.05, BACK, RING_COLOR);
    for (0..8) |i| {
        const angle = @as(f32, @floatFromInt(i)) * std.math.pi / 4.0;
        const point = Vec3(f32){ .x = 6 + @cos(angle), .y = @sin(angle), .z = -10 };
        try std.testing.expect(TransformHandles.ShapeHit(ring, .{ .Origin = .{ .x = 0, .y = 0, .z = 0 }, .Dir = point.Dir() }).IsHit());
    }
}

test "HandlesFor's rotate handles are a ring around each of the entity's own axes, the same size on screen" {
    const view = FRONT_VIEW.Get();
    const frame = TransformGizmo.Frame.World(ENTITY).Turned(TURNED_ENTITY);
    const handles = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Rotate }).?;
    try std.testing.expectEqual(@as(u32, 3), handles.Uniform.Count);
    const unit = view.UnitsPerPixel(view.Depth(ENTITY));
    for (std.enums.values(TransformGizmo.Axis), 0..) |axis, i| {
        const ring = handles.Uniform.Shapes[i];
        try std.testing.expectEqual(TransformHandles.ShapeKind.Ring, ring.Kind);
        try std.testing.expectEqual(TransformGizmo.Part.Of(axis), handles.ShapeParts[i]);
        try std.testing.expectEqual(ENTITY, End(ring.A));
        try std.testing.expectApproxEqAbs(TransformGizmo.RING_RADIUS_PIXELS * unit, ring.A[3], 0.00001);
        try std.testing.expectApproxEqAbs(TransformGizmo.SHAFT_RADIUS_PIXELS * unit, ring.B[3], 0.00001);
        try std.testing.expectApproxEqAbs(@as(f32, 0), End(ring.B).SubVec(TransformGizmo.AxisDir(axis).QuatRotate(TURNED_ENTITY)).Len(), 0.0001);
        //cut by the way the camera looks, -z
        try std.testing.expectEqual(BACK, End(ring.C));
    }
    //a ring level with the screen is its radius in pixels from its center on screen, times the display scale
    const scaled = MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, 1.5);
    const z_ring = TransformGizmo.HandlesFor(.World(ENTITY), scaled, .{ .Mode = .Rotate, .Axes = .initOne(.Z) }).?.Uniform.Shapes[0];
    const edge = PixelOf(scaled, ENTITY.AddVec(.{ .x = z_ring.A[3], .y = 0, .z = 0 }));
    try std.testing.expectApproxEqAbs(PixelOf(scaled, ENTITY).x + TransformGizmo.RING_RADIUS_PIXELS * 1.5, edge.x, 0.01);
}

test "PartAt picks the ring under the mouse, a ring facing the camera all the way round, and not a ring's back half" {
    //the camera up and in front of an unturned entity, looking down at it
    const camera_offset = Vec3(f32){ .x = 0, .y = 6, .z = 8 };
    const view = MakeView(ENTITY.AddVec(camera_offset), Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, -std.math.atan2(@as(f32, 6), 8)), 800, 600, 1);
    const handles = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Mode = .Rotate }).?;
    const radius = handles.Uniform.Shapes[0].A[3];
    const d = radius * std.math.sqrt1_2;
    //the Y ring lies flat: its front right is on it, its back left is cut away and nothing else is there
    try std.testing.expectEqual(TransformGizmo.Part.Y, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = d, .y = 0, .z = d }))).?);
    try std.testing.expect(handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = -d, .y = 0, .z = -d }))) == null);
    //the Z ring, up and to the side, which is in front; the X ring, up and in front
    try std.testing.expectEqual(TransformGizmo.Part.Z, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = d, .y = d, .z = 0 }))).?);
    try std.testing.expectEqual(TransformGizmo.Part.X, handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 0, .y = d, .z = d }))).?);
    //the middle is empty
    try std.testing.expect(handles.PartAt(RayAt(view, ENTITY.AddVec(.{ .x = 0.3 * radius, .y = 0.2 * radius, .z = 0 }))) == null);

    //straight on, the Z ring faces the camera and is whole: between the other two rings, which are lines across
    const front = FRONT_VIEW.Get();
    const straight = TransformGizmo.HandlesFor(.World(ENTITY), front, .{ .Mode = .Rotate }).?;
    const r = straight.Uniform.Shapes[0].A[3] * std.math.sqrt1_2;
    for ([_][2]f32{ .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 }, .{ 1, -1 } }) |signs| {
        try std.testing.expectEqual(TransformGizmo.Part.Z, straight.PartAt(RayAt(front, ENTITY.AddVec(.{ .x = signs[0] * r, .y = signs[1] * r, .z = 0 }))).?);
    }
}

test "an overlay entity's ring goes around its Z only, whole, wherever it is on the screen" {
    const overlay = TurnedOverlay.Get();
    try std.testing.expectEqual(std.EnumSet(TransformGizmo.Axis).initOne(.Z), TransformGizmo.OverlayAxes(.Rotate));
    //far off to the side of the screen: the canvas faces the camera, so the ring is level with the screen
    const frame = TransformGizmo.Frame.Canvas(.{ .x = 170, .y = -110, .z = 0 }, overlay.Canvas).Turned(Quat(f32).FromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, 0.6));
    const handles = TransformGizmo.HandlesFor(frame, overlay.View, .{ .Mode = .Rotate, .Axes = TransformGizmo.OverlayAxes(.Rotate) }).?;
    try std.testing.expectEqual(@as(u32, 1), handles.Uniform.Count);
    try std.testing.expectEqual(TransformGizmo.Part.Z, handles.ShapeParts[0]);
    //round on screen: a point every eighth of the way round, its radius in pixels from the center, is on it
    const center = PixelOf(overlay.View, frame.Origin);
    for (0..8) |i| {
        const angle = @as(f32, @floatFromInt(i)) * std.math.pi / 4.0;
        const pixel = center.AddVec(.{ .x = TransformGizmo.RING_RADIUS_PIXELS * @cos(angle), .y = TransformGizmo.RING_RADIUS_PIXELS * @sin(angle) });
        try std.testing.expectEqual(TransformGizmo.Part.Z, handles.PartAt(RayThrough(overlay.View, pixel)).?);
    }
}

test "the rotate handles turn with the entity: a Mode on its own axes is any but Move" {
    try std.testing.expect(!TransformGizmo.Mode.Move.OnOwnAxes());
    try std.testing.expect(TransformGizmo.Mode.Scale.OnOwnAxes());
    try std.testing.expect(TransformGizmo.Mode.Rotate.OnOwnAxes());
}

//==================================Rotate dragging==================================

test "dragging a ring turns by the pixels moved the way it runs on screen, over its radius on screen" {
    for ([_]f32{ 1, 1.5 }) |display_scale| {
        const view = MakeView(.{ .x = 0, .y = 0, .z = 0 }, IDENTITY, 800, 600, display_scale);
        const handles = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Mode = .Rotate }).?;
        //the Z ring faces the camera: grabbed up and to the right, it runs up and to the left there, counterclockwise
        const d = handles.Uniform.Shapes[2].A[3] * std.math.sqrt1_2;
        const grab_pixel = PixelOf(view, ENTITY.AddVec(.{ .x = d, .y = d, .z = 0 }));
        const drag = TransformGizmo.RotateDrag.Start(.Z, .World(ENTITY), view, RayThrough(view, grab_pixel)).?;
        //the screen's y runs down
        try std.testing.expectApproxEqAbs(-std.math.sqrt1_2, drag.ScreenDir.x, 0.01);
        try std.testing.expectApproxEqAbs(-std.math.sqrt1_2, drag.ScreenDir.y, 0.01);

        const radius_pixels = TransformGizmo.RING_RADIUS_PIXELS * display_scale;
        try std.testing.expectApproxEqAbs(@as(f32, 0), drag.Angle(RayThrough(view, drag.GrabPixel)).?, 0.0001);
        //half the ring's radius along it is half a radian, back the other way is less
        const forward = drag.GrabPixel.AddVec(drag.ScreenDir.MulScalar(radius_pixels / 2));
        try std.testing.expectApproxEqAbs(@as(f32, 0.5), drag.Angle(RayThrough(view, forward)).?, 0.0001);
        const back = drag.GrabPixel.SubVec(drag.ScreenDir.MulScalar(radius_pixels));
        try std.testing.expectApproxEqAbs(@as(f32, -1), drag.Angle(RayThrough(view, back)).?, 0.0001);
        //straight out from the ring, across the way it runs, doesn't turn it
        const across = drag.GrabPixel.AddVec(.{ .x = 20, .y = -20 });
        try std.testing.expectApproxEqAbs(@as(f32, 0), drag.Angle(RayThrough(view, across)).?, 0.01);
    }
}

test "the spot grabbed on each ring turns the way the mouse moves, for a turned entity seen at a slant" {
    const view = MakeView(ENTITY.AddVec(.{ .x = 3, .y = 6, .z = 8 }), Quat(f32).FromAxisAngle((Vec3(f32){ .x = 1, .y = -0.3, .z = 0 }).Dir(), -0.6), 800, 600, 1);
    const frame = TransformGizmo.Frame.World(ENTITY).Turned(TURNED_ENTITY);
    const toward_camera = view.Pose.Rotation.GetForwardDir().Neg();
    const radius = TransformGizmo.HandlesFor(frame, view, .{ .Mode = .Rotate }).?.Uniform.Shapes[0].A[3];
    for (std.enums.values(TransformGizmo.Axis)) |axis| {
        const axis_dir = frame.Dir(axis);
        //on the ring, on the side nearest the camera
        const out = toward_camera.SubVec(axis_dir.MulScalar(toward_camera.Dot(axis_dir))).Dir();
        const grab = ENTITY.AddVec(out.MulScalar(radius));
        const drag = TransformGizmo.RotateDrag.Start(axis, frame, view, RayAt(view, grab)).?;
        try std.testing.expectEqual(axis, drag.Axis);
        //10 pixels the way the ring runs
        const angle = drag.Angle(RayThrough(view, drag.GrabPixel.AddVec(drag.ScreenDir.MulScalar(10)))).?;
        try std.testing.expectApproxEqAbs(10 / TransformGizmo.RING_RADIUS_PIXELS, angle, 0.0001);
        //the spot grabbed, turned that far around the ring's axis, has moved on screen that way, not back or across
        const turned = ENTITY.AddVec(grab.SubVec(ENTITY).QuatRotate(Quat(f32).FromAxisAngle(axis_dir, angle)));
        const moved = PixelOf(view, turned).SubVec(PixelOf(view, grab));
        try std.testing.expect(moved.Dot(drag.ScreenDir) > 0.95 * moved.Len());
        try std.testing.expect(moved.Len() > 2);
    }
}

test "a ring drag turns the entity around its own axis dragged, after its own rotation, whatever its parents" {
    const drag = TransformGizmo.RotateDrag{ .Axis = .X, .View = FRONT_VIEW.Get(), .GrabPixel = .{ .x = 0, .y = 0 }, .ScreenDir = .{ .x = 1, .y = 0 } };
    const angle: f32 = 0.7;
    const parent = Quat(f32).FromAxisAngle((Vec3(f32){ .x = -0.2, .y = 0.4, .z = 1 }).Dir(), 1.1);
    const start = TURNED_ENTITY;
    const rotated = drag.Rotated(start, angle);
    //the entity's own X stays put, its own Y and Z turn around it
    const own_x = TransformGizmo.AxisDir(.X).QuatRotate(start);
    const turn = Quat(f32).FromAxisAngle(own_x, angle);
    for ([_]TransformGizmo.Axis{ .X, .Y, .Z }) |axis| {
        const before = TransformGizmo.AxisDir(axis).QuatRotate(start);
        const after = TransformGizmo.AxisDir(axis).QuatRotate(rotated);
        try std.testing.expectApproxEqAbs(@as(f32, 0), after.SubVec(before.QuatRotate(turn)).Len(), 0.0001);
    }
    //under a turned parent, the same: the entity turns around its own X as it is in the world
    const world_before = parent.MulQuat(start);
    const world_after = parent.MulQuat(rotated);
    const world_turn = Quat(f32).FromAxisAngle(TransformGizmo.AxisDir(.X).QuatRotate(world_before), angle);
    for ([_]TransformGizmo.Axis{ .X, .Y, .Z }) |axis| {
        const before = TransformGizmo.AxisDir(axis).QuatRotate(world_before);
        const after = TransformGizmo.AxisDir(axis).QuatRotate(world_after);
        try std.testing.expectApproxEqAbs(@as(f32, 0), after.SubVec(before.QuatRotate(world_turn)).Len(), 0.0001);
    }
    //unit length, even from a saved rotation a little off it, which would otherwise drift further every drag
    const drifted = Quat(f32){ .w = start.w * 1.001, .x = start.x * 1.001, .y = start.y * 1.001, .z = start.z * 1.001 };
    try std.testing.expectApproxEqAbs(@as(f32, 1), drag.Rotated(drifted, angle).Len(), 0.00001);
}

test "a ring drag can't start off the ring, in its empty middle or its cut-away back half" {
    const view = MakeView(ENTITY.AddVec(.{ .x = 0, .y = 6, .z = 8 }), Quat(f32).FromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, -std.math.atan2(@as(f32, 6), 8)), 800, 600, 1);
    const radius = TransformGizmo.HandlesFor(.World(ENTITY), view, .{ .Mode = .Rotate }).?.Uniform.Shapes[0].A[3];
    const d = radius * std.math.sqrt1_2;
    try std.testing.expect(TransformGizmo.RotateDrag.Start(.Y, .World(ENTITY), view, RayAt(view, ENTITY.AddVec(.{ .x = d, .y = 0, .z = d }))) != null);
    try std.testing.expect(TransformGizmo.RotateDrag.Start(.Y, .World(ENTITY), view, RayAt(view, ENTITY.AddVec(.{ .x = -d, .y = 0, .z = -d }))) == null);
    try std.testing.expect(TransformGizmo.RotateDrag.Start(.Y, .World(ENTITY), view, RayAt(view, ENTITY)) == null);
}
