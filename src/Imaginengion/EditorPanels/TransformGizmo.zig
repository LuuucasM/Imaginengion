//! The move, scale and rotate handles over the selected entity in the editor camera's view, X red, Y green and Z blue,
//! the same size on screen however far away the entity is. Move's are three arrows along the axes the entity moves on;
//! scale's are three shafts with a cube on each end, along the entity's own axes, and a cube in the centre for all three
//! at once; rotate's are three rings, each going around one of the entity's own axes, the half nearer the camera of
//! each (Frame). This works out the shapes and the part of the image they can land in
//! (Renderer.TransformHandles.Uniform); the renderer paints them over the finished image (Renderer.DrawTransformHandles).
//! Only plain math, so it is tested without the engine
const std = @import("std");
const MathTypes = @import("../Math/MathTypes.zig");
const CameraRay = @import("../Math/CameraRay.zig");
const TransformHandles = @import("../Renderer/TransformHandles.zig");
const RayIntersect = @import("../Math/RayIntersect.zig");
const OverlayCanvas = @import("../Math/OverlayCanvas.zig");

const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;
const Uniform = TransformHandles.Uniform;
const Shape = TransformHandles.Shape;
const Ray = CameraRay.Ray;

/// The arrows' sizes in screen pixels, at a display scale of 1: how long each is, from the entity to its point, how
/// thick its shaft, and how long and wide its head
pub const LENGTH_PIXELS: f32 = 90;
pub const SHAFT_RADIUS_PIXELS: f32 = 2;
pub const HEAD_LENGTH_PIXELS: f32 = 20;
pub const HEAD_RADIUS_PIXELS: f32 = 6;
/// Half the size of the cube on each scale handle's end, and of the one in the centre, in screen pixels at a display
/// scale of 1. The scale handles are as long as the arrows, to their cubes' far faces
pub const CUBE_HALF_PIXELS: f32 = 6;
pub const CENTRE_HALF_PIXELS: f32 = 7;
/// The rotate rings' radius, to the middle of their tubes, in screen pixels at a display scale of 1. Their tubes are as
/// thick as the arrows' shafts
pub const RING_RADIUS_PIXELS: f32 = 40;

/// Which handles are shown: arrows that move the entity, shafts with cubes that scale it, or rings that turn it
pub const Mode = enum {
    Move,
    Scale,
    Rotate,

    /// Whether its handles are along the entity's own axes (Frame.Turned), which its scale and rotation are: a move is
    /// along the axes its translation is in
    pub fn OnOwnAxes(self: Mode) bool {
        return self != .Move;
    }
};

/// A part of the handles that can be grabbed: an axis's arrow, scale handle or ring, or the scale handles' centre cube,
/// which scales all three axes together
pub const Part = enum {
    X,
    Y,
    Z,
    Centre,

    pub fn Of(axis: Axis) Part {
        return switch (axis) {
            .X => .X,
            .Y => .Y,
            .Z => .Z,
        };
    }

    /// The axis it's the handle of, null for the centre
    pub fn AxisOf(self: Part) ?Axis {
        return switch (self) {
            .X => .X,
            .Y => .Y,
            .Z => .Z,
            .Centre => null,
        };
    }
};

pub const Axis = enum(u2) { X, Y, Z };

/// The world's own direction for an axis
pub fn AxisDir(axis: Axis) Vec3(f32) {
    return switch (axis) {
        .X => .{ .x = 1, .y = 0, .z = 0 },
        .Y => .{ .x = 0, .y = 1, .z = 0 },
        .Z => .{ .x = 0, .y = 0, .z = 1 },
    };
}

/// Where the handles start and which way each points, in the world. For moving, the axes the entity's translation
/// moves it along: the world's own for a game layer entity, the canvas's for an overlay one
/// (OverlayCanvas.CanvasTransform), which turn with the camera. For scaling and rotating, those turned by the entity's
/// own rotation (Turned), since its scale stretches it along its own axes and it turns around them
pub const Frame = struct {
    Origin: Vec3(f32),
    /// how its axes are turned from the world's, unit length: they are the world's X, Y and Z turned by it
    Rotation: Quat(f32),

    /// At `origin`, along the world's axes
    pub fn World(origin: Vec3(f32)) Frame {
        return .{ .Origin = origin, .Rotation = .{ .w = 1, .x = 0, .y = 0, .z = 0 } };
    }

    /// An overlay entity's, at `canvas_position` on `canvas`: placed in the world the way the overlay is drawn, along the
    /// canvas's axes, which are the screen's right, up and toward the camera
    pub fn Canvas(canvas_position: Vec3(f32), canvas: OverlayCanvas.CanvasTransform) Frame {
        return .{ .Origin = canvas.ToWorldPoint(canvas_position), .Rotation = canvas.Rotation.Normalized() };
    }

    /// Its axes turned by `rotation` as well, which is in the frame's own space: an entity's own axes, from its world
    /// rotation (on the canvas, for an overlay entity). Renormalized, since a cube has to be turned by a unit rotation
    pub fn Turned(self: Frame, rotation: Quat(f32)) Frame {
        return .{ .Origin = self.Origin, .Rotation = self.Rotation.MulQuat(rotation).Normalized() };
    }

    /// Which way `axis` points, unit length
    pub fn Dir(self: Frame, axis: Axis) Vec3(f32) {
        return AxisDir(axis).QuatRotate(self.Rotation);
    }
};

/// A move in the world as the same move in `canvas`'s units, which an overlay entity's translation is in
pub fn CanvasMove(canvas: OverlayCanvas.CanvasTransform, world_move: Vec3(f32)) Vec3(f32) {
    return world_move.InvQuatRotate(canvas.Rotation).DivScalar(canvas.Scale);
}

/// The handles an overlay entity gets. Arrows and scale handles on X and Y: its Z points straight at the camera, where
/// it can't be grabbed. A ring only around Z, which faces the camera, so it turns the entity flat on the screen, the
/// way UI turns: X's and Y's would tilt it out of the screen
pub fn OverlayAxes(mode: Mode) std.EnumSet(Axis) {
    return switch (mode) {
        .Move, .Scale => .initMany(&.{ .X, .Y }),
        .Rotate => .initOne(.Z),
    };
}

/// How far toward white the handle under the mouse, or being dragged, is lightened
pub const HIGHLIGHT: f32 = 0.5;

/// The scale handles' centre cube, which belongs to no one axis
pub const CENTRE_COLOR = Vec3(f32){ .x = 0.7, .y = 0.7, .z = 0.7 };

pub fn AxisColor(axis: Axis) Vec3(f32) {
    return switch (axis) {
        .X => .{ .x = 0.90, .y = 0.22, .z = 0.20 },
        .Y => .{ .x = 0.35, .y = 0.80, .z = 0.25 },
        .Z => .{ .x = 0.20, .y = 0.45, .z = 0.95 },
    };
}

/// The camera a view is drawn through, and the size of its image in pixels
pub const View = struct {
    Pose: CameraRay.Pose,
    Params: CameraRay.RayParams,
    Width: f32,
    Height: f32,
    /// the OS display scale, which the handles' pixel sizes are multiplied by
    DisplayScale: f32 = 1,

    /// How far in front of the camera `point` is, along the way it looks: the distance perspective divides by. Not
    /// positive for a point level with the camera or behind it
    pub fn Depth(self: View, point: Vec3(f32)) f32 {
        return -point.SubVec(self.Pose.Position).InvQuatRotate(self.Pose.Rotation).z;
    }

    /// How many world units one pixel covers at `depth`: the view plane at depth 1 is Params.Scale per pixel, and it
    /// grows with the depth
    pub fn UnitsPerPixel(self: View, depth: f32) f32 {
        return @abs(self.Params.Scale.y) * depth;
    }
};

/// Which handles to show, and which to show lightened
pub const Options = struct {
    Mode: Mode = .Move,
    /// the axes that get a handle. An entity layout stacks keeps only its z arrow: layout puts its x and y back
    /// (LayoutSystem.IsPlacedByLayout), but one it pins has them all (LayoutSystem.PinOffset). An overlay entity's are OverlayAxes. The scale handles' centre cube is there
    /// whichever are shown
    Axes: std.EnumSet(Axis) = .full,
    /// the one under the mouse, or being dragged
    Highlight: ?Part = null,
    /// how far each scale handle is stretched out, by the scale it is dragging to (ScaleDrag.Stretch), so its cube stays
    /// under the mouse
    Stretch: Vec3(f32) = .{ .x = 1, .y = 1, .z = 1 },
};

/// The handles as the pass draws them, and which part each of its shapes belongs to, for picking
pub const Handles = struct {
    Uniform: Uniform,
    ShapeParts: [TransformHandles.MAX_SHAPES]Part,

    /// The part `ray` hits first, null if it hits none: the pass's own test, so it is what was drawn
    pub fn PartAt(self: Handles, ray: Ray) ?Part {
        const hit = TransformHandles.Nearest(self.Uniform, ray) orelse return null;
        return self.ShapeParts[hit.Index];
    }
};

/// The handles of `frame`, seen through `view`, with the rectangle of the image they can land in. Null when the entity
/// is level with the camera or behind it, the handles are all off the image, or none is shown
pub fn HandlesFor(frame: Frame, view: View, options: Options) ?Handles {
    const position = frame.Origin;
    const unit = Unit(position, view) orelse return null;
    const length = LENGTH_PIXELS * unit;
    const head_length = HEAD_LENGTH_PIXELS * unit;
    const shaft_radius = SHAFT_RADIUS_PIXELS * unit;
    const head_radius = HEAD_RADIUS_PIXELS * unit;
    const cube_half = CUBE_HALF_PIXELS * unit;

    var uniform = std.mem.zeroes(Uniform);
    uniform.CameraRotation = view.Pose.Rotation.ToArray();
    uniform.CameraPosition = .{ view.Pose.Position.x, view.Pose.Position.y, view.Pose.Position.z, 0 };
    uniform.RayParams = .{ view.Params.Scale.x, view.Params.Scale.y, view.Params.Offset.x, view.Params.Offset.y };

    var shape_parts: [TransformHandles.MAX_SHAPES]Part = @splat(.X);
    var count: u32 = 0;
    for (std.enums.values(Axis)) |axis| {
        if (!options.Axes.contains(axis)) continue;
        const dir = frame.Dir(axis);
        const color = Lit(AxisColor(axis), options.Highlight == Part.Of(axis));
        const added: u32 = switch (options.Mode) {
            //the shaft, and its head after it
            .Move => blk: {
                const head_start = position.AddVec(dir.MulScalar(length - head_length));
                const tip = position.AddVec(dir.MulScalar(length));
                uniform.Shapes[count] = Shape.CappedCone(position, shaft_radius, head_start, shaft_radius, color);
                uniform.Shapes[count + 1] = Shape.CappedCone(head_start, head_radius, tip, 0, color);
                break :blk 2;
            },
            //the shaft, to the middle of the cube on its end, turned with the frame
            .Scale => blk: {
                const cube_center = position.AddVec(dir.MulScalar(length * Component(options.Stretch, axis) - cube_half));
                uniform.Shapes[count] = Shape.CappedCone(position, shaft_radius, cube_center, shaft_radius, color);
                uniform.Shapes[count + 1] = Shape.Cube(cube_center, cube_half, frame.Rotation, color);
                break :blk 2;
            },
            .Rotate => blk: {
                uniform.Shapes[count] = RingOf(frame, view, unit, axis, color);
                break :blk 1;
            },
        };
        for (count..count + added) |index| shape_parts[index] = Part.Of(axis);
        count += added;
    }
    if (options.Mode == .Scale) {
        //on top, so it can always be grabbed: seen down an axis, that axis's cube is right in front of it
        uniform.Shapes[count] = Shape.Cube(position, CENTRE_HALF_PIXELS * unit, frame.Rotation, Lit(CENTRE_COLOR, options.Highlight == .Centre));
        uniform.Shapes[count].OnTop = 1;
        shape_parts[count] = .Centre;
        count += 1;
    }
    if (count == 0) return null;
    uniform.Count = count;

    const rect = ShapesRect(uniform.Shapes[0..uniform.Count], view);
    if (rect.Width == 0 or rect.Height == 0) return null;
    uniform.RectX = rect.X;
    uniform.RectY = rect.Y;
    uniform.RectWidth = rect.Width;
    uniform.RectHeight = rect.Height;
    return .{ .Uniform = uniform, .ShapeParts = shape_parts };
}

/// The world units one of the handles' pixels covers at `origin`, display scale included: every size is in pixels, so
/// the handles look the same at any distance. Null for a point level with the camera or behind it
fn Unit(origin: Vec3(f32), view: View) ?f32 {
    const depth = view.Depth(origin);
    if (!(depth > 0)) return null;
    return view.UnitsPerPixel(depth) * view.DisplayScale;
}

/// `axis`'s ring, going around it, as thick as a shaft, its back half cut off by the way `view` looks. `unit` is
/// Unit's at the frame's origin
fn RingOf(frame: Frame, view: View, unit: f32, axis: Axis, color: Vec3(f32)) Shape {
    const toward_camera = view.Pose.Rotation.GetForwardDir().Neg().Dir();
    return Shape.Ring(frame.Origin, RING_RADIUS_PIXELS * unit, frame.Dir(axis), SHAFT_RADIUS_PIXELS * unit, toward_camera, color);
}

fn Component(v: Vec3(f32), axis: Axis) f32 {
    return switch (axis) {
        .X => v.x,
        .Y => v.y,
        .Z => v.z,
    };
}

/// `color`, lightened toward white if `lit`
fn Lit(color: Vec3(f32), lit: bool) Vec3(f32) {
    return if (lit) color.Lerp(.{ .x = 1, .y = 1, .z = 1 }, HIGHLIGHT) else color;
}

/// A drag along one axis, from where it was grabbed: the entity follows the point on the axis line nearest the mouse's
/// ray, by as much as that point has moved since the grab, so the spot grabbed stays under the mouse
pub const Drag = struct {
    Axis: Axis,
    /// where the entity was in the world when it was grabbed: the axis line runs through it
    Origin: Vec3(f32),
    /// which way the axis line runs, unit length
    Dir: Vec3(f32),
    /// how far along the axis line the grab was
    Grab: f32,

    /// A drag of `frame`'s `axis` grabbed with `ray`. Null when the axis points so nearly along the ray that the spot
    /// grabbed can't be told (RayIntersect.AxisNearRay)
    pub fn Start(axis: Axis, frame: Frame, ray: Ray) ?Drag {
        const dir = frame.Dir(axis);
        const grab = RayIntersect.AxisNearRay(frame.Origin, dir, ray) orelse return null;
        return .{ .Axis = axis, .Origin = frame.Origin, .Dir = dir, .Grab = grab };
    }

    /// How far the entity has moved in the world since the grab, with the mouse's ray now `ray`. Null when that ray
    /// runs nearly along the axis or meets it behind the camera: then the entity stays where it last was
    pub fn WorldMove(self: Drag, ray: Ray) ?Vec3(f32) {
        const along = RayIntersect.AxisNearRay(self.Origin, self.Dir, ray) orelse return null;
        return self.Dir.MulScalar(along - self.Grab);
    }
};

/// The least a scale drag can shrink by: an entity never scales down past this much of its scale when grabbed, so it
/// never reaches 0 or turns inside out
pub const MIN_SCALE_FACTOR: f32 = 0.01;

/// A drag of one of the scale handles: like a move drag (Drag), it follows the point on a line nearest the mouse's ray,
/// and how far that point has moved since the grab, over the handles' length when grabbed, is how much the scale grows,
/// so dragging a handle's length out doubles it. An axis's handle runs along that axis and scales only it. The centre
/// cube's line runs up and to the right on the screen, so dragging that way grows all three axes and the other way
/// shrinks them
pub const ScaleDrag = struct {
    Part: Part,
    /// where the entity was in the world when it was grabbed: the line runs through it
    Origin: Vec3(f32),
    /// which way the line runs, unit length
    Dir: Vec3(f32),
    /// how far along the line the grab was
    Grab: f32,
    /// the handles' length in the world when grabbed: a drag this far doubles the scale
    Length: f32,

    /// A drag of `frame`'s `part` seen through `view`, grabbed with `ray`. Null when the entity is behind the camera, or
    /// an axis points so nearly along the ray that the spot grabbed can't be told (RayIntersect.AxisNearRay)
    pub fn Start(part: Part, frame: Frame, view: View, ray: Ray) ?ScaleDrag {
        const unit = Unit(frame.Origin, view) orelse return null;
        const dir = if (part.AxisOf()) |axis| frame.Dir(axis) else view.Pose.Rotation.GetRightDir().AddVec(view.Pose.Rotation.GetUpDir()).Dir();
        const grab = RayIntersect.AxisNearRay(frame.Origin, dir, ray) orelse return null;
        return .{ .Part = part, .Origin = frame.Origin, .Dir = dir, .Grab = grab, .Length = LENGTH_PIXELS * unit };
    }

    /// What the scale grabbed is multiplied by, with the mouse's ray now `ray`: 1 where it was grabbed, never less than
    /// MIN_SCALE_FACTOR. Null when the ray runs nearly along the line or meets it behind the camera: then the scale
    /// stays as it last was
    pub fn Factor(self: ScaleDrag, ray: Ray) ?f32 {
        const along = RayIntersect.AxisNearRay(self.Origin, self.Dir, ray) orelse return null;
        return @max(1 + (along - self.Grab) / self.Length, MIN_SCALE_FACTOR);
    }

    /// `start_scale`, the entity's own when grabbed, multiplied by `factor` on the axis dragged, or all three for the
    /// centre. Its own scale is along its own axes, which its handles are, so its parents don't change this
    pub fn Scaled(self: ScaleDrag, start_scale: Vec3(f32), factor: f32) Vec3(f32) {
        return start_scale.MulVec(self.Stretch(factor));
    }

    /// How far each axis is multiplied by `factor`: the one dragged, or all three for the centre. Also how far the
    /// handles stretch (Options.Stretch)
    pub fn Stretch(self: ScaleDrag, factor: f32) Vec3(f32) {
        return switch (self.Part) {
            .X => .{ .x = factor, .y = 1, .z = 1 },
            .Y => .{ .x = 1, .y = factor, .z = 1 },
            .Z => .{ .x = 1, .y = 1, .z = factor },
            .Centre => .{ .x = factor, .y = factor, .z = factor },
        };
    }
};

/// A drag of one of the rings, along the way the ring runs where it was grabbed, like pulling a rope wrapped around a
/// wheel: how far the mouse has moved that way on the screen since the grab, over the ring's radius on the screen, is
/// the angle the entity turns around that ring's axis, so a ring's radius is a radian (about 57 degrees). Measured on
/// the screen rather than along the ring in the world, so a ring seen at a slant turns as fast for the same mouse move
/// as one seen straight on
pub const RotateDrag = struct {
    Axis: Axis,
    /// the view it was grabbed in, which the mouse's rays are turned back into pixels with
    View: View,
    /// where on the image the grab was
    GrabPixel: Vec2(f32),
    /// which way the ring runs on the image where it was grabbed, unit length: the way the entity turns forward
    ScreenDir: Vec2(f32),

    /// A drag of `frame`'s `axis` ring seen through `view`, grabbed with `ray`. Null when the entity is behind the
    /// camera, the ray misses the ring, or the ring runs straight at the camera where it was grabbed, so it has no way
    /// on the image
    pub fn Start(axis: Axis, frame: Frame, view: View, ray: Ray) ?RotateDrag {
        const unit = Unit(frame.Origin, view) orelse return null;
        const ring = RingOf(frame, view, unit, axis, .{ .x = 0, .y = 0, .z = 0 });
        const hit = TransformHandles.ShapeHit(ring, ray);
        if (!hit.IsHit() or hit.StartedInside) return null;
        const grab = ray.Origin.AddVec(ray.Dir.MulScalar(hit.T));

        //the way the ring runs at the grab: around the axis, a right hand's turn, the way a positive angle turns
        const axis_dir = frame.Dir(axis);
        const from_center = grab.SubVec(frame.Origin);
        const out = from_center.SubVec(axis_dir.MulScalar(from_center.Dot(axis_dir)));
        if (!(out.Len() > 0)) return null;
        const along_ring = axis_dir.Cross(out).Dir();

        const grab_pixel = CameraRay.PointToPixel(view.Pose, view.Params, grab) orelse return null;
        const ahead_pixel = CameraRay.PointToPixel(view.Pose, view.Params, grab.AddVec(along_ring.MulScalar(ring.A[3]))) orelse return null;
        const screen = ahead_pixel.SubVec(grab_pixel);
        const screen_len = screen.Len();
        if (!(screen_len > 0)) return null;
        return .{ .Axis = axis, .View = view, .GrabPixel = grab_pixel, .ScreenDir = screen.DivScalar(screen_len) };
    }

    /// The angle the entity has turned since the grab, in radians, with the mouse's ray now `ray`. Null for a ray that
    /// isn't from the view's camera ahead of it
    pub fn Angle(self: RotateDrag, ray: Ray) ?f32 {
        const pixel = CameraRay.PointToPixel(self.View.Pose, self.View.Params, ray.Origin.AddVec(ray.Dir)) orelse return null;
        return pixel.SubVec(self.GrabPixel).Dot(self.ScreenDir) / (RING_RADIUS_PIXELS * self.View.DisplayScale);
    }

    /// `start_rotation`, the entity's own when grabbed, turned `angle` further around its own axis that was dragged:
    /// turned after its own rotation, so its parents don't change this
    pub fn Rotated(self: RotateDrag, start_rotation: Quat(f32), angle: f32) Quat(f32) {
        return start_rotation.MulQuat(Quat(f32).FromAxisAngle(AxisDir(self.Axis), angle)).Normalized();
    }
};

/// A rectangle of the image, in whole pixels
pub const Rect = struct {
    X: u32,
    Y: u32,
    Width: u32,
    Height: u32,
};

/// The pixels `shapes` can cover, kept to the image: each is inside two spheres (Shape.Bounds), and a sphere is seen at
/// most its radius over its depth from where its center is, a little more toward the image's edges, so each is padded
/// by half again that and a pixel. A sphere level with the camera or behind it can't be placed, and then it's the whole
/// image
pub fn ShapesRect(shapes: []const Shape, view: View) Rect {
    const whole = Rect{ .X = 0, .Y = 0, .Width = @intFromFloat(@max(view.Width, 0)), .Height = @intFromFloat(@max(view.Height, 0)) };
    var min = Vec2(f32){ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var max = Vec2(f32){ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };
    for (shapes) |shape| {
        for (shape.Bounds()) |sphere| {
            const depth = view.Depth(sphere.Center);
            if (!(depth > 0)) return whole;
            const pixel = CameraRay.PointToPixel(view.Pose, view.Params, sphere.Center) orelse return whole;
            const pad = 1.5 * sphere.Radius / view.UnitsPerPixel(depth) + 1;
            min = .{ .x = @min(min.x, pixel.x - pad), .y = @min(min.y, pixel.y - pad) };
            max = .{ .x = @max(max.x, pixel.x + pad), .y = @max(max.y, pixel.y + pad) };
        }
    }
    const left = std.math.clamp(@floor(min.x), 0, view.Width);
    const top = std.math.clamp(@floor(min.y), 0, view.Height);
    const right = std.math.clamp(@ceil(max.x), 0, view.Width);
    const bottom = std.math.clamp(@ceil(max.y), 0, view.Height);
    return .{
        .X = @intFromFloat(left),
        .Y = @intFromFloat(top),
        .Width = @intFromFloat(@max(right - left, 0)),
        .Height = @intFromFloat(@max(bottom - top, 0)),
    };
}
