//! Undo's recording (Undo/Recorder.zig): an action run through RunRecorded leaves one step in the history, holding what
//! it changed of each object as it was and as it is now. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const HistoryECS = @import("../../Undo/HistoryECS.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");
const TestUndo = @import("TestUndo.zig").TestUndo;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const NameComponent = EntityComponents.NameComponent;
const TransformComponent = EntityComponents.TransformComponent;
const AttribComponent = EntityComponents.AttribComponent;
const UUIDComponent = EntityComponents.UUIDComponent;

fn Rename(engine_context: *EngineContext, entity: Entity, name: []const u8) !void {
    try entity.SetName(engine_context, name);
}

test "a kept change is recorded with its value before and after, and lands" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");

    try fixture.Record("Rename Player", Rename, .{ fixture.mEngineContext, player, "Hero" });

    try std.testing.expectEqualStrings("Rename Player", fixture.mBuffer.ToUndo().?.mName);
    const row = try fixture.OnlyRow();
    try std.testing.expectEqual(HistoryECS.ObjectKind.Entity, row.mKind);
    try std.testing.expectEqual(player.GetUUID(), row.mUUID);
    try std.testing.expectEqualStrings("Player", fixture.CopiedName(row.mBefore).?);
    try std.testing.expectEqualStrings("Hero", fixture.CopiedName(row.mAfter).?);
    //only what was touched is kept
    try std.testing.expect(fixture.mHistory.Get(.Entity, TransformComponent, row.mBefore.?) == null);
    try std.testing.expectEqualStrings("Hero", player.GetName());
}

fn RenameThenFail(engine_context: *EngineContext, entity: Entity) !void {
    try entity.SetName(engine_context, "Hero");
    return error.ChangedMyMind;
}

test "a dropped change records nothing" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");

    try std.testing.expectError(error.ChangedMyMind, fixture.Record("Rename Player", RenameThenFail, .{ fixture.mEngineContext, player }));

    try std.testing.expect(fixture.mBuffer.ToUndo() == null);
    try std.testing.expectEqualStrings("Player", player.GetName());
}

fn AddAttrib(engine_context: *EngineContext, entity: Entity) !void {
    _ = try entity.AddComponent(engine_context, AttribComponent{ .mData = .{ .int32 = 5 } });
}

fn RemoveName(engine_context: *EngineContext, entity: Entity) !void {
    try entity.RemoveComponent(engine_context, NameComponent);
}

test "an added component is only in the after copy, a removed one only in the before copy" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");

    try fixture.Record("Add Attrib", AddAttrib, .{ fixture.mEngineContext, player });
    const added = try fixture.OnlyRow();
    try std.testing.expect(fixture.mHistory.Get(.Entity, AttribComponent, added.mBefore.?) == null);
    try std.testing.expectEqual(@as(i32, 5), fixture.mHistory.Get(.Entity, AttribComponent, added.mAfter.?).?.mData.int32);

    try fixture.Record("Remove Name", RemoveName, .{ fixture.mEngineContext, player });
    const removed = try fixture.OnlyRow();
    try std.testing.expectEqualStrings("Player", fixture.CopiedName(removed.mBefore).?);
    try std.testing.expect(fixture.CopiedName(removed.mAfter) == null);
}

fn Delete(engine_context: *EngineContext, entity: Entity) !void {
    try entity.Delete(engine_context);
}

test "a deleted entity is copied whole, and so is everything under it" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const parent = try fixture.NewEntity("Parent");
    const child = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try child.SetName(engine_context, "Child");
    const parent_uuid = parent.GetUUID();
    const child_uuid = child.GetUUID();

    try fixture.Record("Delete Parent", Delete, .{ engine_context, parent });

    const step = fixture.mBuffer.ToUndo().?;
    try std.testing.expectEqual(@as(usize, 2), step.mRows.len);
    const parent_row = fixture.RowFor(parent_uuid).?;
    const child_row = fixture.RowFor(child_uuid).?;
    try std.testing.expect(parent_row.mAfter == null);
    try std.testing.expect(child_row.mAfter == null);
    try std.testing.expectEqualStrings("Parent", fixture.CopiedName(parent_row.mBefore).?);
    try std.testing.expectEqualStrings("Child", fixture.CopiedName(child_row.mBefore).?);
    try std.testing.expect(fixture.mHistory.Get(.Entity, TransformComponent, parent_row.mBefore.?) != null);
    try std.testing.expectEqual(parent_uuid, fixture.mHistory.Get(.Entity, UUIDComponent, parent_row.mBefore.?).?.ID);
}

fn MakeEntity(engine_context: *EngineContext, scene: Scene, made: *Entity) !void {
    made.* = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    try made.SetName(engine_context, "Made");
}

test "a made entity has only an after copy, with everything it was made with" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    var made: Entity = .uninit;

    try fixture.Record("Add Entity", MakeEntity, .{ fixture.mEngineContext, fixture.mScene, &made });

    const row = fixture.RowFor(made.GetUUID()).?;
    try std.testing.expect(row.mBefore == null);
    try std.testing.expectEqualStrings("Made", fixture.CopiedName(row.mAfter).?);
    try std.testing.expect(fixture.mHistory.Get(.Entity, TransformComponent, row.mAfter.?) != null);
}

fn MarkDirty(engine_context: *EngineContext, entity: Entity) !void {
    try entity.MarkTransformDirty(engine_context);
}

test "a change to worked-out state only is not a step" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");
    try player.ClearTransformDirty(fixture.mEngineContext);

    try fixture.Record("Mark Dirty", MarkDirty, .{ fixture.mEngineContext, player });

    try std.testing.expect(fixture.mBuffer.ToUndo() == null);
}
