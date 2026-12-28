//! ECSManager.GetGroup hands its entities back by id, whatever order adding and removing left the component lists in. No
//! window and no GPU. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const GroupQuery = @import("../../ECS/ECSManager.zig").GroupQuery;
const Entity = @import("../../ECSObjects/Entity.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const NameComponent = EntityComponents.NameComponent;
const TextComponent = EntityComponents.TextComponent;

test "a group comes by id after things were deleted and made, from whichever lists it is found" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    const world = &engine_context.mGameWorld;
    try world.Init(engine_context);
    defer {
        world.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
    }
    const scene = try world.NewScene(engine_context, .GameLayer, .{ .bAddSceneName = true, .bAddSceneUUID = false });
    const config: Entity.CreateConfig = .{ .bAddUUID = false, .bAddName = true, .bAddTransform = true };
    var made: [100]Entity = undefined;
    for (&made) |*entity| entity.* = try scene.CreateEntity(engine_context, config);
    //the last of each list goes into the gap of what is removed
    for ([_]usize{ 0, 70, 3 }) |i| try made[i].Delete(engine_context);
    try world.ProcessDeletes(engine_context);
    //these get the ids of the deleted ones again, and the texts are put on from the last to the first
    for (0..2) |_| _ = try scene.CreateEntity(engine_context, config);
    for ([_]usize{ 98, 12, 5, 1 }) |i| _ = try made[i].AddComponent(engine_context, TextComponent{});

    const transform = GroupQuery{ .Component = TransformComponent };
    const name = GroupQuery{ .Component = NameComponent };
    const text = GroupQuery{ .Component = TextComponent };
    const queries = .{
        .{ transform, 99 },
        .{ text, 4 },
        .{ GroupQuery{ .And = &.{ transform, text } }, 4 },
        .{ GroupQuery{ .Or = &.{ text, name } }, 99 },
        .{ GroupQuery{ .Not = .{ .mFirst = &transform, .mSecond = &text } }, 95 },
    };
    inline for (queries) |query| {
        const ids = (try world.GetEntityGroup(engine_context.Scratch(), query[0])).items;
        try std.testing.expectEqual(@as(usize, query[1]), ids.len);
        try std.testing.expect(std.sort.isSorted(Entity.Type, ids, {}, std.sort.asc(Entity.Type)));
    }
}
