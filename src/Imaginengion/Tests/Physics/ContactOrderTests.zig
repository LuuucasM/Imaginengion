//! The order contacts are solved in goes by the two colliders and nothing else (CollisionManager.BroadPass): the same pile of
//! boxes falls exactly the same with more to draw around it, with its colliders shown, and with another level's objects
//! deleted before it. No window and no GPU. Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Components = @import("../../ECSComponents/EComponents.zig");
const ScenePhysicsComponent = @import("../../ECSComponents/SComponents.zig").PhysicsComponent;
const Vec3 = @import("../../Math/MathTypes.zig").Vec3;

const What = enum {
    Plain,
    PlainAgain,
    /// things without colliders among the boxes, which are in the tree the pairs are found with
    DrawnThings,
    /// Show Colliders on, which puts an area for each in that tree
    ShowColliders,
    /// objects made before it and deleted after, which leaves the colliders' list in another order
    OldLevelGone,
};

const Program = struct {
    pub fn HandOutInput(_: *Program, _: *EngineContext, _: *const TickInput) !void {}
    pub fn IsPlaying(_: *const Program) bool {
        return true;
    }
};

fn Collider(sphere: bool) Components.ColliderComponent {
    var c: Components.ColliderComponent = .{ .mShape = if (sphere) .Sphere else .Box };
    c.mCollisionFilter.CategoryMask.set(0);
    c.mCollisionFilter.RespondMask.set(0);
    return c;
}

/// Where a pile's boxes are after four seconds
fn Play(what: What) ![12]Vec3(f32) {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    const world = &engine_context.mGameWorld;
    try world.Init(engine_context);
    defer {
        world.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
    }
    const cfg: Entity.CreateConfig = .{ .bAddUUID = false, .bAddName = true, .bAddTransform = true };
    const scene = try world.NewScene(engine_context, .GameLayer, .{ .bAddSceneName = true, .bAddSceneUUID = false });
    _ = try scene.AddComponent(engine_context, ScenePhysicsComponent{});
    var old: [7]Entity = undefined;
    if (what == .OldLevelGone) for (&old, 0..) |*o, i| {
        o.* = try scene.CreateEntity(engine_context, cfg);
        _ = try o.AddComponent(engine_context, Collider(false));
        _ = try o.AddComponent(engine_context, Components.RigidBodyComponent{});
        try o.SetTranslation(engine_context, .{ .x = 500 + @as(f32, @floatFromInt(i)) * 10, .y = 300, .z = 0 });
    };
    const floor = try scene.CreateEntity(engine_context, cfg);
    var fc = Collider(false);
    fc.mBoxSize = .{ .x = 50, .y = 1, .z = 50 };
    _ = try floor.AddComponent(engine_context, fc);
    var boxes: [12]Entity = undefined;
    for (&boxes, 0..) |*box, i| {
        const n: f32 = @floatFromInt(i);
        box.* = try scene.CreateEntity(engine_context, cfg);
        _ = try box.AddComponent(engine_context, Collider(i % 3 == 0));
        _ = try box.AddComponent(engine_context, Components.RigidBodyComponent{});
        try box.SetTranslation(engine_context, .{ .x = @mod(n, 3) * 0.7, .y = 1.5 + n * 0.8, .z = 0 });
        box.GetComponentMut(Components.RigidBodyComponent).?.SetVelocity(.{ .x = @mod(n, 5) - 2, .y = 0, .z = 0 });
    }
    //only drawn: no colliders
    if (what == .DrawnThings) for (0..9) |i| {
        const n: f32 = @floatFromInt(i);
        const e = try scene.CreateEntity(engine_context, cfg);
        _ = try e.AddComponent(engine_context, Components.ShapeComponent{});
        _ = try e.AddComponent(engine_context, Components.SurfaceComponent{});
        try e.SetTranslation(engine_context, .{ .x = n * 0.6 - 2, .y = 1 + n * 0.9, .z = 0.2 });
    };
    if (what == .ShowColliders) engine_context.mRenderer.mShowColliders = true;
    if (what == .OldLevelGone) {
        for (old) |o| try o.Delete(engine_context);
        try world.ProcessDeletes(engine_context);
    }
    var program = Program{};
    var input: TickInput = .empty;
    for (0..240) |_| {
        try GameTick.BuildTree(.Game, engine_context);
        try GameTick.Tick(.Game, engine_context, &program, &input);
    }
    var out: [12]Vec3(f32) = undefined;
    for (boxes, &out) |b, *o| o.* = b.GetComponent(Components.TransformComponent).?.GetTranslation();
    return out;
}

test "a pile falls exactly the same whatever is drawn around it and whatever was there before" {
    const plain = try Play(.Plain);
    for (std.enums.values(What)) |what| {
        const other = try Play(what);
        std.testing.expectEqualSlices(Vec3(f32), &plain, &other) catch |err| {
            std.debug.print("It fell differently with {s}\n", .{@tagName(what)});
            return err;
        };
    }
}
