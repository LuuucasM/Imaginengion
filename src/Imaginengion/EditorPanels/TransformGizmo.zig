//! The move handles over the selected entity in the editor camera's view: three arrows along the world's axes, X red,
//! Y green and Z blue, the same size on screen however far away the entity is. This works out the shapes and the part
//! of the image they can land in (Renderer.TransformHandles.Uniform); the renderer paints them over the finished image
//! (Renderer.DrawTransformHandles). Only plain math, so it is tested without the engine
const std = @import("std");
const MathTypes = @import("../Math/MathTypes.zig");
const CameraRay = @import("../Math/CameraRay.zig");
const TransformHandles = @import("../Renderer/TransformHandles.zig");
const RayIntersect = @import("../Math/RayIntersect.zig");

const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Uniform = TransformHandles.Uniform;
const Shape = TransformHandles.Shape;
const Ray = CameraRay.Ray;

/// The arrows' sizes in screen pixels, at a display scale of 1: how long each is, from the entity to its point, how
/// thick its shaft, and how long and wide its head
pub const LENGTH_PIXELS: f32 = 90;
pub const SHAFT_RADIUS_PIXELS: f32 = 2;
pub const HEAD_LENGTH_PIXELS: f32 = 20;
pub const HEAD_RADIUS_PIXELS: f32 = 6;

pub const Axis = enum(u2) { X, Y, Z };

/// Which way an axis's arrow points: the world's axes, not the entity's own
pub fn AxisDir(axis: Axis) Vec3(f32) {
    return switch (axis) {
        .X => .{ .x = 1, .y = 0, .z = 0 },
        .Y => .{ .x = 0, .y = 1, .z = 0 },
        .Z => .{ .x = 0, .y = 0, .z = 1 },
    };
}

/// How far toward white the arrow under the mouse, or being dragged, is lightened
pub const HIGHLIGHT: f32 = 0.5;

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

/// Which arrows to show, and which to show lightened
pub const Options = struct {
    /// an entity layout places keeps only its z: layout puts its x and y back (LayoutSystem.IsPlacedByLayout)
    Axes: std.EnumSet(Axis) = .full,
    /// the one under the mouse, or being dragged
    Highlight: ?Axis = null,
};

/// The handles as the pass draws them, and which axis each of its shapes belongs to, for picking
pub const Handles = struct {
    Uniform: Uniform,
    ShapeAxes: [TransformHandles.MAX_SHAPES]Axis,

    /// The axis of the arrow `ray` hits first, null if it hits none: the pass's own test, so it is what was drawn
    pub fn AxisAt(self: Handles, ray: Ray) ?Axis {
        const hit = TransformHandles.Nearest(self.Uniform, ray) orelse return null;
        return self.ShapeAxes[hit.Index];
    }
};

/// The handles over an entity at `position`, seen through `view`, with the rectangle of the image they can land in.
/// Null when the entity is level with the camera or behind it, the handles are all off the image, or no arrow is shown
pub fn HandlesFor(position: Vec3(f32), view: View, options: Options) ?Handles {
    const depth = view.Depth(position);
    if (!(depth > 0)) return null;
    //world units per screen pixel at the entity: every size is in pixels, so the arrows look the same at any distance
    const unit = view.UnitsPerPixel(depth) * view.DisplayScale;
    const length = LENGTH_PIXELS * unit;
    const head_length = HEAD_LENGTH_PIXELS * unit;
    const shaft_radius = SHAFT_RADIUS_PIXELS * unit;
    const head_radius = HEAD_RADIUS_PIXELS * unit;

    var uniform = std.mem.zeroes(Uniform);
    uniform.CameraRotation = view.Pose.Rotation.ToArray();
    uniform.CameraPosition = .{ view.Pose.Position.x, view.Pose.Position.y, view.Pose.Position.z, 0 };
    uniform.RayParams = .{ view.Params.Scale.x, view.Params.Scale.y, view.Params.Offset.x, view.Params.Offset.y };

    var shape_axes: [TransformHandles.MAX_SHAPES]Axis = @splat(.X);
    var count: u32 = 0;
    for (std.enums.values(Axis)) |axis| {
        if (!options.Axes.contains(axis)) continue;
        const dir = AxisDir(axis);
        const base = AxisColor(axis);
        const color = if (options.Highlight == axis) base.Lerp(.{ .x = 1, .y = 1, .z = 1 }, HIGHLIGHT) else base;
        const head_start = position.AddVec(dir.MulScalar(length - head_length));
        const tip = position.AddVec(dir.MulScalar(length));
        //the shaft, and its head after it
        uniform.Shapes[count] = MakeShape(position, shaft_radius, head_start, shaft_radius, color);
        uniform.Shapes[count + 1] = MakeShape(head_start, head_radius, tip, 0, color);
        shape_axes[count] = axis;
        shape_axes[count + 1] = axis;
        count += 2;
    }
    if (count == 0) return null;
    uniform.Count = count;

    const rect = ShapesRect(uniform.Shapes[0..uniform.Count], view);
    if (rect.Width == 0 or rect.Height == 0) return null;
    uniform.RectX = rect.X;
    uniform.RectY = rect.Y;
    uniform.RectWidth = rect.Width;
    uniform.RectHeight = rect.Height;
    return .{ .Uniform = uniform, .ShapeAxes = shape_axes };
}

/// A drag along one axis, from where it was grabbed: the entity follows the point on the axis line nearest the mouse's
/// ray, by as much as that point has moved since the grab, so the spot grabbed stays under the mouse
pub const Drag = struct {
    Axis: Axis,
    /// where the entity was in the world when it was grabbed: the axis line runs through it
    Origin: Vec3(f32),
    /// how far along the axis line the grab was
    Grab: f32,

    /// A drag of `axis` grabbed with `ray`, of an entity at `origin`. Null when the axis points so nearly along the
    /// ray that the spot grabbed can't be told (RayIntersect.AxisNearRay)
    pub fn Start(axis: Axis, origin: Vec3(f32), ray: Ray) ?Drag {
        const grab = RayIntersect.AxisNearRay(origin, AxisDir(axis), ray) orelse return null;
        return .{ .Axis = axis, .Origin = origin, .Grab = grab };
    }

    /// How far the entity has moved in the world since the grab, with the mouse's ray now `ray`. Null when that ray
    /// runs nearly along the axis or meets it behind the camera: then the entity stays where it last was
    pub fn WorldMove(self: Drag, ray: Ray) ?Vec3(f32) {
        const along = RayIntersect.AxisNearRay(self.Origin, AxisDir(self.Axis), ray) orelse return null;
        return AxisDir(self.Axis).MulScalar(along - self.Grab);
    }
};

fn MakeShape(a: Vec3(f32), radius_a: f32, b: Vec3(f32), radius_b: f32, color: Vec3(f32)) Shape {
    return .{
        .A = .{ a.x, a.y, a.z, radius_a },
        .B = .{ b.x, b.y, b.z, radius_b },
        .Color = .{ color.x, color.y, color.z, 1 },
    };
}

/// A rectangle of the image, in whole pixels
pub const Rect = struct {
    X: u32,
    Y: u32,
    Width: u32,
    Height: u32,
};

/// The pixels `shapes` can cover, kept to the image: each is inside the spheres around its two ends (a capped cone is
/// within their hull), and a sphere is seen at most its radius over its depth from where its center is, a little more
/// toward the image's edges, so each end is padded by half again that and a pixel. An end level with the camera or
/// behind it can't be placed, and then it's the whole image
pub fn ShapesRect(shapes: []const Shape, view: View) Rect {
    const whole = Rect{ .X = 0, .Y = 0, .Width = @intFromFloat(@max(view.Width, 0)), .Height = @intFromFloat(@max(view.Height, 0)) };
    var min = Vec2(f32){ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var max = Vec2(f32){ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };
    for (shapes) |shape| {
        const ends = [2][4]f32{ shape.A, shape.B };
        for (ends) |end| {
            const point = Vec3(f32){ .x = end[0], .y = end[1], .z = end[2] };
            const depth = view.Depth(point);
            if (!(depth > 0)) return whole;
            const pixel = CameraRay.PointToPixel(view.Pose, view.Params, point) orelse return whole;
            const pad = 1.5 * end[3] / view.UnitsPerPixel(depth) + 1;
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
