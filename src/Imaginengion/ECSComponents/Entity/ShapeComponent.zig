const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;
const Vec3 = MathTypes.Vec3;
const Vec2 = MathTypes.Vec2;
const Anchoring = @import("../../UI/Layout.zig").Anchoring;
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const ShapeComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "ShapeComponent";

/// What shape the entity is: only its geometry. How it looks is its SurfaceComponent, and an entity with a shape but no
/// surface isn't drawn or clicked
mKind: Kind = .{ .Quad = .{} },

pub const Kind = union(enum) {
    Quad: Quad,
};

/// A flat 2D rectangle, a plate THICKNESS_2D deep
pub const Quad = struct {
    //full width and height at scale 1. the transform's scale multiplies it, and the renderer halves it
    //into the half extents the GPU wants
    Size: Vec2(f32) = .{ .x = 1, .y = 1 },
    //how far in each corner is rounded, in the same units as Size, in the order the rounded SDFs take them:
    //x top right, y bottom right, z top left, w bottom left. 0 is a square corner
    CornerRadii: Vec4(f32) = .{ .x = 0, .y = 0, .z = 0, .w = 0 },
    //the point of the quad that sits on the entity's origin, from -1 to 1 across each axis around its middle, the way
    //Layout.Anchoring's points are: (0, 0) the middle, (0, -1) the middle of the bottom edge, (-1, -1) the bottom left
    //corner. So it is what the entity's translation places, and what its scale and rotation grow and turn it around
    Pivot: Vec2(f32) = .{ .x = 0, .y = 0 },

    /// From the entity's origin to the quad's middle, in the entity's own space before its rotation, at `scale` (its
    /// world scale, or its own for placing it in its parent): zero for a quad pivoted on its middle
    pub fn PivotOffset(self: Quad, scale: Vec3(f32)) Vec3(f32) {
        return .{ .x = -self.Pivot.x * self.Size.x * scale.x * 0.5, .y = -self.Pivot.y * self.Size.y * scale.y * 0.5, .z = 0 };
    }

    pub fn UIRender(self: *Quad, ui: *Inspector.Builder) !void {
        //a negative size would turn the box inside out
        try ui.Vec2Field(&self.Size, "Size", .{ .Speed = 0.05, .Min = 0 });
        try ui.Choice(&self.Pivot, "Pivot On", &Anchoring.PIN_NAMES, &PIVOT_ACCESS, .{});
        try ui.Vec2Field(&self.Pivot, "Pivot", .{ .Speed = 0.01, .Min = -1, .Max = 1, .Decimals = 2 });
        //the renderer keeps each radius to at most half the quad's smaller side
        try ui.Vec4Field(&self.CornerRadii, "Corner Radii", .{ .Speed = 0.01, .Min = 0 });
        try ui.Note("top right, bottom right, top left, bottom left");
    }

    /// The pivot as one of Anchoring's points (Top Left ... Bottom Right), Custom if it is at none of them
    const PIVOT_ACCESS = Inspector.Access{
        .Read = struct {
            fn Read(field: *anyopaque) Inspector.Value {
                const pivot: *Vec2(f32) = @ptrCast(@alignCast(field));
                for (Anchoring.PIN_POINTS, 0..) |point, i| {
                    if (pivot.x == point.x and pivot.y == point.y) return .{ .Choice = i };
                }
                return .{ .Choice = Anchoring.PIN_POINTS.len };
            }
        }.Read,
        .Write = struct {
            fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Inspector.Value) anyerror!void {
                if (written.Choice >= Anchoring.PIN_POINTS.len) return;
                const pivot: *Vec2(f32) = @ptrCast(@alignCast(field));
                pivot.* = Anchoring.PIN_POINTS[written.Choice];
            }
        }.Write,
    };
};

pub fn Deinit(_: *ShapeComponent, _: *EngineContext, _: std.mem.Allocator) void {}

/// A quad shape
pub fn MakeQuad(quad: Quad) ShapeComponent {
    return .{ .mKind = .{ .Quad = quad } };
}

/// The quad, if the shape is one
pub fn GetQuad(self: *const ShapeComponent) ?*const Quad {
    return switch (self.mKind) {
        .Quad => |*quad| quad,
    };
}

/// GetQuad for changing it
pub fn GetQuadMut(self: *ShapeComponent) ?*Quad {
    return switch (self.mKind) {
        .Quad => |*quad| quad,
    };
}

pub fn UIRender(self: *ShapeComponent, ui: *Inspector.Builder) !void {
    try ui.Union(&self.mKind, "Shape", .{});
}

const Json = JsonUtils.JsonFields(ShapeComponent, .{
    .Kind = "mKind",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
