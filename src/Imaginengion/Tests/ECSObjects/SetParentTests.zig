//! SetParent for every object type: a child moved under another object, or to the top level, and what an entity's
//! move sets off (its world transform worked out again from its new parent, both layout trees laid out again, staying
//! in its scene). The links themselves are ECSTests'. No window or renderer needed.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const LayoutDirtyTag = EntityComponents.LayoutDirtyTag;

fn InitContext() !*EngineContext {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    engine_context.* = .{};
    //UUIDs are drawn from the context's Io, which forwards to this
    engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
        .concurrent_limit = .nothing,
        .async_limit = .nothing,
    });
    try engine_context.mEditorWorld.Init(engine_context);
    return engine_context;
}

fn DeinitContext(engine_context: *EngineContext) void {
    engine_context.mEditorWorld.Deinit(engine_context);
    _ = engine_context._Internal.KeepHeap.deinit();
    std.heap.page_allocator.destroy(engine_context);
}

/// `parent`'s children in the order it walks them
fn ExpectChildren(parent: anytype, expected: []const @TypeOf(parent)) !void {
    var children = parent.GetIterator(.Child);
    var index: usize = 0;
    while (children.next()) |child| : (index += 1) {
        try std.testing.expect(index < expected.len);
        try std.testing.expect(child.Eq(expected[index]));
    }
    try std.testing.expectEqual(expected.len, index);
}

/// A child of `first` moved under `second`, then to the top level, then refused a place under itself
fn ExpectMoves(engine_context: *EngineContext, first: anytype, second: @TypeOf(first), config: anytype) !void {
    const child = try first.CreateChild(engine_context, .Entity, config);
    const grandchild = try child.CreateChild(engine_context, .Entity, config);

    try child.SetParent(engine_context, second);
    try ExpectChildren(first, &.{});
    try ExpectChildren(second, &.{child});
    try std.testing.expect(child.GetParent().?.Eq(second));
    try ExpectChildren(child, &.{grandchild});

    try child.SetParent(engine_context, null);
    try std.testing.expect(child.GetParent() == null);
    try ExpectChildren(second, &.{});

    try std.testing.expectError(error.WouldLoop, child.SetParent(engine_context, grandchild));
}

test "every object type moves a child under another object and to the top level" {
    const engine_context = try InitContext();
    defer DeinitContext(engine_context);
    const world = &engine_context.mEditorWorld;

    const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    try ExpectMoves(engine_context, try scene.CreateEntity(engine_context, Entity.DefaultConfig), try scene.CreateEntity(engine_context, Entity.DefaultConfig), Entity.DefaultConfig);
    try ExpectMoves(engine_context, scene, try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig), Scene.DefaultConfig);
    try ExpectMoves(engine_context, try world.CreatePlayer(engine_context, Player.DefaultConfig), try world.CreatePlayer(engine_context, Player.DefaultConfig), Player.DefaultConfig);
    try ExpectMoves(engine_context, try world.CreateGameContext(engine_context, GameContext.DefaultConfig), try world.CreateGameContext(engine_context, GameContext.DefaultConfig), GameContext.DefaultConfig);
}

test "a moved entity keeps its local transform, is placed from its new parent, and both trees are laid out again" {
    const engine_context = try InitContext();
    defer DeinitContext(engine_context);
    const world = &engine_context.mEditorWorld;

    const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const left = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    const right = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    try left.SetTranslation(engine_context, .{ .x = -10, .y = 0, .z = 0 });
    try right.SetTranslation(engine_context, .{ .x = 10, .y = 0, .z = 0 });
    const child = try left.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try child.SetTranslation(engine_context, .{ .x = 1, .y = 0, .z = 0 });

    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
    try std.testing.expectEqual(@as(f32, -9), child.GetComponent(TransformComponent).?.GetWorldPosition().x);
    try left.SetTag(engine_context, LayoutDirtyTag, false);
    try child.SetTag(engine_context, LayoutDirtyTag, false);

    try child.SetParent(engine_context, right);
    try std.testing.expect(left.HasComponent(LayoutDirtyTag));
    try std.testing.expect(child.HasComponent(LayoutDirtyTag));

    //the same local offset, now from the other parent
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
    try std.testing.expectEqual(@as(f32, 1), child.GetComponent(TransformComponent).?.GetTranslation().x);
    try std.testing.expectEqual(@as(f32, 11), child.GetComponent(TransformComponent).?.GetWorldPosition().x);

    //at the top level its local transform is its world one
    try child.SetParent(engine_context, null);
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
    try std.testing.expectEqual(@as(f32, 1), child.GetComponent(TransformComponent).?.GetWorldPosition().x);
}

test "an entity is only moved under one in its own scene" {
    const engine_context = try InitContext();
    defer DeinitContext(engine_context);
    const world = &engine_context.mEditorWorld;

    const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const other_scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    const elsewhere = try other_scene.CreateEntity(engine_context, Entity.DefaultConfig);

    try std.testing.expectError(error.OtherScene, entity.SetParent(engine_context, elsewhere));
    try std.testing.expect(entity.GetParent() == null);
    try ExpectChildren(elsewhere, &.{});
}
