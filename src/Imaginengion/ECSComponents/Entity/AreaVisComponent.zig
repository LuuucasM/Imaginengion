const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");

/// Shows an area see-through with its edges marked (Renderer2D.Area): a trigger zone, a stealth guard's sight. Placed,
/// turned and grown by the entity's transform, and drawn while editing and in game alike: a script hides it by removing
/// it, and changes its shape by setting its fields. Never clicked and never collided with: a game that needs to know
/// what is inside uses a trigger collider or a raycast. The editor's Show Colliders and Show Camera Views draw every
/// collider and camera as if it had one following it (Renderer2D.COLLIDER_STAND_IN, CAMERA_STAND_IN), without adding any
const AreaVisComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "AreaVisComponent";

/// Where the area's shape comes from
pub const Source = enum {
    /// its own shape, below
    Own,
    /// the entity's collider (ColliderComponent), the size physics tests. Nothing is drawn while it has none
    Collider,
    /// what the entity's camera (ViewpointComponent) sees, from near to far, as wide as the game's screen shape.
    /// Nothing is drawn while it has none
    CameraView,
};

pub const Shapes = enum {
    Box,
    Sphere,
    /// a box whose front (+z) and back (-z) faces are different sizes, like a camera's view from near to far
    TaperedBox,
};

mSource: Source = .Own,
mShape: Shapes = .Box,
//each shape's own size at scale 1, only the one for mShape is used
mBoxSize: Vec3(f32) = .{ .x = 1, .y = 1, .z = 1 }, //full width, height and depth, like a collider's
mRadius: f32 = 0.5,
mFrontSize: Vec2(f32) = .{ .x = 0.5, .y = 0.5 }, //full width and height of the +z face
mBackSize: Vec2(f32) = .{ .x = 2, .y = 2 }, //full width and height of the -z face
mDepth: f32 = 2, //from face to face
//how it looks: a see-through fill and a band along its edges this many pixels wide, however near or far
mFillColor: Vec4(f32) = .{ .x = 1.0, .y = 0.55, .z = 0.1, .w = 0.15 },
mEdgeColor: Vec4(f32) = .{ .x = 1.0, .y = 0.55, .z = 0.1, .w = 0.9 },
mEdgePixels: f32 = 2,

pub fn Deinit(_: *AreaVisComponent, _: *EngineContext, _: std.mem.Allocator) void {}

pub fn UIRender(self: *AreaVisComponent, ui: *Inspector.Builder) !void {
    try ui.Enum(Source, &self.mSource, "Source", .{ .Rebuilds = true });
    if (self.mSource == .Own) {
        //which shape it is decides which sizes there are
        try ui.Enum(Shapes, &self.mShape, "Shape", .{ .Rebuilds = true });
        switch (self.mShape) {
            .Box => try ui.Vec3Field(&self.mBoxSize, "Box Size", .{ .Speed = 0.05, .Min = 0 }),
            .Sphere => try ui.Float(&self.mRadius, "Radius", .{ .Speed = 0.05, .Min = 0 }),
            .TaperedBox => {
                try ui.Vec2Field(&self.mFrontSize, "Front Size", .{ .Speed = 0.05, .Min = 0 });
                try ui.Vec2Field(&self.mBackSize, "Back Size", .{ .Speed = 0.05, .Min = 0 });
                try ui.Float(&self.mDepth, "Depth", .{ .Speed = 0.05, .Min = 0 });
            },
        }
    } else {
        try ui.Note(switch (self.mSource) {
            .Own => unreachable,
            .Collider => "Follows this entity's collider. Nothing is drawn while it has none.",
            .CameraView => "Follows what this entity's camera sees, near to far, as wide as the game's screen shape. Nothing is drawn while it has no camera.",
        });
    }
    try ui.Color(&self.mFillColor, "Fill Color", .{});
    try ui.Color(&self.mEdgeColor, "Edge Color", .{});
    try ui.Float(&self.mEdgePixels, "Edge Pixels", .{ .Speed = 0.1, .Min = 0 });
}

const Json = JsonUtils.JsonFields(AreaVisComponent, .{
    .Source = "mSource",
    .Shape = "mShape",
    .BoxSize = "mBoxSize",
    .Radius = "mRadius",
    .FrontSize = "mFrontSize",
    .BackSize = "mBackSize",
    .Depth = "mDepth",
    .FillColor = "mFillColor",
    .EdgeColor = "mEdgeColor",
    .EdgePixels = "mEdgePixels",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
