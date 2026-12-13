const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec3 = MathTypes.Vec3;
const Vec2 = MathTypes.Vec2;
const Quat = MathTypes.Quat;
const Layout = @import("../../UI/Layout.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const CollisionFilter = @import("../../Physics/CollisionManager.zig").CollisionFilter;
const CollisionManager = @import("../../Physics/CollisionManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const SDF = @import("../../Math/SDFFunctions.zig");

const ColliderComponent = @This();

pub const Shapes = enum {
    Box,
    Sphere,
};

pub const Editable: bool = true;
pub const Name: []const u8 = "ColliderComponent";

mShape: Shapes = .Sphere,
//each shape's own size at scale 1, only the one for mShape is used. the defaults fit a default quad
mBoxSize: Vec3(f32) = .{ .x = 1, .y = 1, .z = 1 }, //full width, height and depth, like a quad's size
mRadius: f32 = 0.5,
//how far a box's edges and corners are rounded off, at scale 1. A sharp box catches on the seam between two
//boxes it slides over (two floor tiles side by side): resting on the first, the corner of the next is straight
//ahead of it, a wall. Rounded, the corner is a bump it rides over. A pair's roundings add up, so rounding the
//box that moves is enough, see GetWorldCornerRadius for how big
mCornerRadius: f32 = 0.0,
//the point of the shape that sits on the entity's origin, from -1 to 1 across x and y around its middle, the same as
//a quad's pivot (ShapeComponent.Quad.Pivot): (0, -1) puts its bottom there, for a sphere the bottom of its circle.
//Give it the quad's pivot to collide where the quad is drawn
mPivot: Vec2(f32) = .{ .x = 0, .y = 0 },
mCollisionFilter: CollisionFilter = .default,
//hand this collider's solid contacts to OnPreSolve scripts every substep before the solver acts on them, which can
//switch a contact off (e.g. a one way platform). Off by default, since that is a script call per contact per substep.
//Either collider of a pair asking is enough, and the scripts of both main objects are run
mPreSolveEvents: bool = false,

pub fn Deinit(_: *ColliderComponent, _: *EngineContext, _: std.mem.Allocator) void {}

/// The box's half extents in world units: its full size, grown by the transform's scale, halved. A size below 0 is 0
/// (the BVH build sets it to 0 and warns, FixNegativeSize), never a box turned inside out
pub fn GetWorldHalfExtents(self: ColliderComponent, world_scale: Vec3(f32)) Vec3(f32) {
    const size: Vec3(f32) = .{ .x = @max(self.mBoxSize.x, 0), .y = @max(self.mBoxSize.y, 0), .z = @max(self.mBoxSize.z, 0) };
    return size.MulVec(world_scale).MulScalar(0.5);
}

/// Sizes below 0 (a script working one out wrong) brought up to 0: each axis of the box, the radius and the corner
/// radius. Whether there was one to fix, for the caller to warn about
pub fn FixNegativeSize(self: *ColliderComponent) bool {
    const box = self.mBoxSize;
    if (box.x >= 0 and box.y >= 0 and box.z >= 0 and self.mRadius >= 0 and self.mCornerRadius >= 0) return false;
    self.mBoxSize = .{ .x = @max(box.x, 0), .y = @max(box.y, 0), .z = @max(box.z, 0) };
    self.mRadius = @max(self.mRadius, 0);
    self.mCornerRadius = @max(self.mCornerRadius, 0);
    return true;
}

/// The box's corner radius in world units: grown by the transform's smallest scale axis, since a rounding can only
/// grow evenly, and at most the smallest half extent, which rounds that side off completely.
/// It has to be well above CollisionManager's SLOP (0.01) to stop a box catching on a seam, since a resting body
/// sits up to that far into the floor and a rounding not much bigger is still mostly a wall ahead of it
pub fn GetWorldCornerRadius(self: ColliderComponent, world_scale: Vec3(f32)) f32 {
    const half_extents = self.GetWorldHalfExtents(world_scale);
    const smallest_half = @min(half_extents.x, @min(half_extents.y, half_extents.z));
    const radius = self.mCornerRadius * @min(world_scale.x, @min(world_scale.y, world_scale.z));
    return std.math.clamp(radius, 0.0, @max(smallest_half, 0.0));
}

/// The sphere's radius in world units. A sphere can only grow evenly, so it takes the largest scale axis. A radius
/// below 0 is 0, the same as a box's size
pub fn GetWorldRadius(self: ColliderComponent, world_scale: Vec3(f32)) f32 {
    return @max(self.mRadius, 0) * @max(world_scale.x, @max(world_scale.y, world_scale.z));
}

/// From the entity's origin to the shape's middle, in its own space before its rotation, at `world_scale`: zero
/// pivoted on its middle
pub fn PivotOffset(self: ColliderComponent, world_scale: Vec3(f32)) Vec3(f32) {
    const half: Vec2(f32) = switch (self.mShape) {
        .Box => blk: {
            const half_extents = self.GetWorldHalfExtents(world_scale);
            break :blk .{ .x = half_extents.x, .y = half_extents.y };
        },
        .Sphere => blk: {
            const radius = self.GetWorldRadius(world_scale);
            break :blk .{ .x = radius, .y = radius };
        },
    };
    return .{ .x = -self.mPivot.x * half.x, .y = -self.mPivot.y * half.y, .z = 0 };
}

/// The shape's middle in the world, for an entity at `world_position`, turned by `world_rotation` and grown by
/// `world_scale`: the entity's origin, moved by the pivot. Where every test and cast measures it from
pub fn WorldCenter(self: ColliderComponent, world_position: Vec3(f32), world_rotation: Quat(f32), world_scale: Vec3(f32)) Vec3(f32) {
    return world_position.AddVec(self.PivotOffset(world_scale).QuatRotate(world_rotation));
}

/// The collider's signed distance at a point in its own space: relative to its world position and unrotated
/// (SDF.GetLocalPoint), negative inside. The same SDF primitives the renderer draws shapes with. The shape's
/// size is grown by world_scale rather than the point being shrunk, so the distance stays a true distance
pub fn LocalDistance(self: ColliderComponent, local_point: Vec3(f32), world_scale: Vec3(f32)) f32 {
    return switch (self.mShape) {
        .Box => SDF.sdRoundedBox(local_point, self.GetWorldHalfExtents(world_scale), self.GetWorldCornerRadius(world_scale)),
        .Sphere => SDF.sdSphere(local_point, self.GetWorldRadius(world_scale)),
    };
}

/// The direction out of the collider's surface at a point in its own space, the gradient of LocalDistance
pub fn LocalNormal(self: ColliderComponent, local_point: Vec3(f32), world_scale: Vec3(f32)) Vec3(f32) {
    return switch (self.mShape) {
        .Box => SDF.normalRoundedBox(local_point, self.GetWorldHalfExtents(world_scale), self.GetWorldCornerRadius(world_scale)),
        .Sphere => SDF.gradSphere(local_point),
    };
}

pub fn UIRender(self: *ColliderComponent, ui: *Inspector.Builder) !void {
    //which shape it is decides which sizes there are
    try ui.Enum(Shapes, &self.mShape, "Shape", .{ .Rebuilds = true });
    switch (self.mShape) {
        .Box => {
            try ui.Vec3Field(&self.mBoxSize, "Box Size", .{ .Speed = 0.05, .Min = 0 });
            try ui.Float(&self.mCornerRadius, "Corner Radius", .{ .Speed = 0.01, .Min = 0 });
        },
        .Sphere => try ui.Float(&self.mRadius, "Radius", .{ .Speed = 0.05, .Min = 0 }),
    }
    try Layout.PivotRows(&self.mPivot, ui);
    try ui.Struct(&self.mCollisionFilter, "Collision Filter");
    try ui.Bool(&self.mPreSolveEvents, "Pre-Solve Events", .{});
}

const Json = JsonUtils.JsonFields(ColliderComponent, .{
    .Shape = "mShape",
    .BoxSize = "mBoxSize",
    .Radius = "mRadius",
    .CornerRadius = "mCornerRadius",
    .Pivot = "mPivot",
    .CollisionFilter = "mCollisionFilter",
    .PreSolveEvents = "mPreSolveEvents",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
