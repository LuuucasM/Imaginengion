//! Undo and redo (Undo/Apply.zig): a recorded step taken back puts its objects as they were before it, and made again
//! as they were after, found by UUID, deleted objects coming back with theirs. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const TestUndo = @import("TestUndo.zig").TestUndo;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const NameComponent = EntityComponents.NameComponent;
const TransformComponent = EntityComponents.TransformComponent;
const TransformDirtyTag = EntityComponents.TransformDirtyTag;
const AttribComponent = EntityComponents.AttribComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;

fn Rename(engine_context: *EngineContext, entity: Entity, name: []const u8) !void {
    try entity.SetName(engine_context, name);
}

test "undo puts a value back, redo makes the change again, and there is nothing past either end" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");
    try fixture.Record("Rename Player", Rename, .{ fixture.mEngineContext, player, "Hero" });

    try std.testing.expect(try fixture.Undo());
    try std.testing.expectEqualStrings("Player", player.GetName());
    try std.testing.expect(!try fixture.Undo());

    try std.testing.expect(try fixture.Redo());
    try std.testing.expectEqualStrings("Hero", player.GetName());
    try std.testing.expect(!try fixture.Redo());
}

fn AddAttrib(engine_context: *EngineContext, entity: Entity) !void {
    _ = try entity.AddComponent(engine_context, AttribComponent{ .mData = .{ .int32 = 5 } });
}

fn RemoveName(engine_context: *EngineContext, entity: Entity) !void {
    try entity.RemoveComponent(engine_context, NameComponent);
}

test "undoing an add takes the component off, undoing a removal puts it back" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");

    try fixture.Record("Add Attrib", AddAttrib, .{ fixture.mEngineContext, player });
    _ = try fixture.Undo();
    try std.testing.expect(!player.HasComponent(AttribComponent));
    _ = try fixture.Redo();
    try std.testing.expectEqual(@as(i32, 5), player.GetComponent(AttribComponent).?.mData.int32);

    try fixture.Record("Remove Name", RemoveName, .{ fixture.mEngineContext, player });
    _ = try fixture.Undo();
    try std.testing.expectEqualStrings("Player", player.GetName());
    _ = try fixture.Redo();
    try std.testing.expect(!player.HasComponent(NameComponent));
}

fn Move(engine_context: *EngineContext, entity: Entity) !void {
    try entity.SetTranslation(engine_context, .{ .x = 3, .y = 4, .z = 5 });
}

test "a value put back runs its after-edit hook" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity("Player");

    try fixture.Record("Move Player", Move, .{ engine_context, player });
    try player.ClearTransformDirty(engine_context);
    _ = try fixture.Undo();

    try std.testing.expectEqual(@as(f32, 0), player.GetComponent(TransformComponent).?.GetTranslation().x);
    try std.testing.expect(player.HasComponent(TransformDirtyTag));
}

fn Delete(engine_context: *EngineContext, entity: Entity) !void {
    try entity.Delete(engine_context);
}

test "undoing a delete brings the entity back with its UUID, into its scene, and redo deletes it again" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity("Player");
    try player.SetTranslation(engine_context, .{ .x = 7, .y = 0, .z = 0 });
    const uuid = player.GetUUID();

    try fixture.Record("Delete Player", Delete, .{ engine_context, player });
    try std.testing.expect(fixture.Find(uuid) == null);

    _ = try fixture.Undo();
    const back = fixture.Find(uuid).?;
    try std.testing.expectEqual(uuid, back.GetUUID());
    try std.testing.expectEqualStrings("Player", back.GetName());
    try std.testing.expectEqual(@as(f32, 7), back.GetComponent(TransformComponent).?.GetTranslation().x);
    try std.testing.expectEqual(fixture.mScene.mID, back.GetComponent(EntitySceneComponent).?.mScene.mID);

    _ = try fixture.Redo();
    try std.testing.expect(fixture.Find(uuid) == null);
}

fn MakeEntity(engine_context: *EngineContext, scene: Scene, made: *Entity) !void {
    made.* = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    try made.SetName(engine_context, "Made");
}

test "undoing a made entity deletes it, and redo makes it again with the same UUID" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    var made: Entity = .uninit;

    try fixture.Record("Add Entity", MakeEntity, .{ fixture.mEngineContext, fixture.mScene, &made });
    const uuid = made.GetUUID();

    _ = try fixture.Undo();
    try std.testing.expect(fixture.Find(uuid) == null);

    _ = try fixture.Redo();
    try std.testing.expectEqualStrings("Made", fixture.Find(uuid).?.GetName());
}
