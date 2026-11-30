//! MoveBefore for every object type: a child moved among its siblings is walked in its new place, and an entity's parent
//! is laid out again for it. The links themselves are ECSTests'. No window or renderer needed.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const LayoutDirtyTag = @import("../../ECSComponents/EComponents.zig").LayoutDirtyTag;

/// `parent`'s children in the order it walks them
fn ExpectOrder(parent: anytype, expected: []const @TypeOf(parent)) !void {
    var children = parent.GetIterator(.Child);
    var index: usize = 0;
    while (children.next()) |child| : (index += 1) {
        try std.testing.expect(index < expected.len);
        try std.testing.expect(child.Eq(expected[index]));
    }
    try std.testing.expectEqual(expected.len, index);
}

/// Three children of `parent`, moved around: the last to the front, then the first to the end
fn ExpectMoves(engine_context: *EngineContext, parent: anytype, config: anytype) !void {
    const a = try parent.CreateChild(engine_context, .Entity, config);
    const b = try parent.CreateChild(engine_context, .Entity, config);
    const c = try parent.CreateChild(engine_context, .Entity, config);
    try ExpectOrder(parent, &.{ a, b, c });
    try c.MoveBefore(engine_context, a);
    try ExpectOrder(parent, &.{ c, a, b });
    try c.MoveBefore(engine_context, null);
    try ExpectOrder(parent, &.{ a, b, c });
    //an object at the top has no siblings to move among
    try std.testing.expectError(error.NoParent, parent.MoveBefore(engine_context, null));
}

test "every object type moves a child among its siblings, and an entity's parent is laid out again" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    //UUIDs are drawn from the context's Io, which forwards to this
    engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
        .concurrent_limit = .nothing,
        .async_limit = .nothing,
    });
    defer _ = engine_context._Internal.KeepHeap.deinit();

    const world = &engine_context.mEditorWorld;
    try world.Init(engine_context);
    defer world.Deinit(engine_context);

    const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    const player = try world.CreatePlayer(engine_context, Player.DefaultConfig);
    const game_context = try world.CreateGameContext(engine_context, GameContext.DefaultConfig);

    try ExpectMoves(engine_context, entity, Entity.DefaultConfig);
    try ExpectMoves(engine_context, scene, Scene.DefaultConfig);
    try ExpectMoves(engine_context, player, Player.DefaultConfig);
    try ExpectMoves(engine_context, game_context, GameContext.DefaultConfig);

    //a row or column lays its children out in this order, so the entity's is laid out again
    try entity.SetTag(engine_context, LayoutDirtyTag, false);
    var children = entity.GetIterator(.Child);
    const first = children.next().?;
    try first.MoveBefore(engine_context, null);
    try std.testing.expect(entity.HasComponent(LayoutDirtyTag));
}
