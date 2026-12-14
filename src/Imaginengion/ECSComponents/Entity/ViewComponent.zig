const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const MathUtils = @import("../../Math/MathUtils.zig");
const Mat4 = MathTypes.Mat4;
const Vec4 = MathTypes.Vec4;
const CameraRay = @import("../../Math/CameraRay.zig");

const ViewComponent = @This();

const JsonUtils = @import("../../Serializer/JsonUtils.zig");

pub const Editable = true;
pub const Name: []const u8 = "ViewComponent";

const DEFAULT_WIDTH: usize = 1600;
const DEFAULT_HEIGHT: usize = 900;
const DEFAULT_ASPECT: f32 = @as(f32, @floatFromInt(DEFAULT_WIDTH)) / @as(f32, @floatFromInt(DEFAULT_HEIGHT));
const DEFAULT_FOV_RAD: f32 = MathUtils.DegreesToRadians(@as(f32, 60.0));
const DEFAULT_NEAR: f32 = 0.01;
const DEFAULT_FAR: f32 = 1000.0;

//viewport stuff
//the defaults have to agree with each other: SetViewportSize returns early when the size is
//unchanged, so a first call with exactly the default size would otherwise leave a zero aspect
//ratio and an identity projection behind
mViewportWidth: usize = DEFAULT_WIDTH,
mViewportHeight: usize = DEFAULT_HEIGHT,
mAspectRatio: f32 = DEFAULT_ASPECT,

mProjection: Mat4(f32) = MathUtils.PerspectiveRHNO(DEFAULT_FOV_RAD, DEFAULT_ASPECT, DEFAULT_NEAR, DEFAULT_FAR),

//what it takes in from top to bottom when what it is drawn into is the game's screen shape (Renderer/ScreenFit.zig)
mPerspectiveFOVRad: f32 = DEFAULT_FOV_RAD,
//how much wider than its FOV it looks to fit the game's shape in what it is drawn into: 1 for a camera that doesn't
//fit, or is drawn into something the game's shape or wider (ScreenFit.Fitted.FovScale)
mFovScale: f32 = 1,
mPerspectiveNear: f32 = DEFAULT_NEAR,
mPerspectiveFar: f32 = DEFAULT_FAR,
mAreaRect: Vec4(f32) = .{ .x = 0.0, .y = 0.0, .z = 1.0, .w = 1.0 },
//the shape (width over height) of the screen its overlays are laid out for and drawn on, centered in what it draws as
//big as fits: null for all of what it draws. Set on a view that stands in for the game's screen without being it, the
//editor camera's. Never saved
mScreenShape: ?f32 = null,

pub fn Deinit(_: *ViewComponent, _: *EngineContext, _: std.mem.Allocator) void {}

pub fn SetPerspective(self: *ViewComponent, fov_radians: f32, near_clip: f32, far_clip: f32) void {
    self.mPerspectiveFOVRad = fov_radians;
    self.mPerspectiveNear = near_clip;
    self.mPerspectiveFar = far_clip;
    self.RecalculateProjection();
}

pub fn SetAreaRect(self: *ViewComponent, new_area: Vec4(f32)) void {
    self.mAreaRect = new_area;
}

/// The size in pixels of what it draws, and how much wider than its FOV it looks there (ScreenFit.Fitted.FovScale, 1 for
/// a camera that doesn't fit the game's shape)
pub fn SetViewportSize(self: *ViewComponent, width: usize, height: usize, fov_scale: f32) void {
    if (width == self.mViewportWidth and height == self.mViewportHeight and fov_scale == self.mFovScale) return;
    self.mFovScale = fov_scale;
    self.mViewportWidth = width;
    self.mViewportHeight = height;
    if (height > 0) {
        self.mAspectRatio = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(height));
    } else {
        self.mAspectRatio = 0.0;
    }
    self.RecalculateProjection();
}

pub fn SetScreenShape(self: *ViewComponent, shape: ?f32) void {
    self.mScreenShape = shape;
}

/// The params that turn a pixel of this viewpoint's render target into a view space ray. Both
/// the shaders and CPU picking go through these, so what gets clicked is what got drawn.
pub fn GetRayParams(self: ViewComponent) CameraRay.RayParams {
    return CameraRay.ComputeRayParamsTan(self.TanHalfFov(), @floatFromInt(self.mViewportWidth), @floatFromInt(self.mViewportHeight));
}

/// The tangent of half of what it takes in from top to bottom now: its FOV, widened to fit the game's shape
pub fn TanHalfFov(self: ViewComponent) f32 {
    return @tan(self.mPerspectiveFOVRad * 0.5) * self.mFovScale;
}

fn RecalculateProjection(self: *ViewComponent) void {
    self.mProjection = MathUtils.PerspectiveRHNO(2 * std.math.atan(self.TanHalfFov()), self.mAspectRatio, self.mPerspectiveNear, self.mPerspectiveFar);
}

pub fn UIRender(self: *ViewComponent, ui: *Inspector.Builder) !void {
    try ui.Float(&self.mPerspectiveFOVRad, "FOV", .{ .Speed = 1, .Min = 1, .Max = 179, .Decimals = 1, .Convert = DEGREES, .OnChange = Reproject });
    try ui.Float(&self.mPerspectiveNear, "Near", .{ .Speed = 0.01, .Min = 0, .OnChange = Reproject });
    try ui.Float(&self.mPerspectiveFar, "Far", .{ .Speed = 1, .Min = 0, .OnChange = Reproject });
    //the part of the target it is drawn into, 0 to 1 across it: x, y, width, height
    try ui.Vec4Field(&self.mAreaRect, "Area", .{ .Speed = 0.01, .Min = 0, .Max = 1 });
}

/// The FOV is kept in radians and shown in degrees
const DEGREES = Inspector.Conversion{
    .ToShown = struct {
        fn ToShown(radians: f64) f64 {
            return std.math.radiansToDegrees(radians);
        }
    }.ToShown,
    .FromShown = struct {
        fn FromShown(degrees: f64) f64 {
            return std.math.degreesToRadians(degrees);
        }
    }.FromShown,
};

/// After a lens setting is edited: the projection worked out again from it
fn Reproject(component: *anyopaque) void {
    const self: *ViewComponent = @ptrCast(@alignCast(component));
    self.RecalculateProjection();
}

const Json = JsonUtils.JsonFields(ViewComponent, .{
    .PerspectiveFOVRad = "mPerspectiveFOVRad",
    .PerspectiveNear = "mPerspectiveNear",
    .PerspectiveFar = "mPerspectiveFar",
    .AreaRect = "mAreaRect",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;

pub fn PostParse(self: *ViewComponent, _: *EngineContext, _: anytype) !void {
    self.RecalculateProjection();
}
