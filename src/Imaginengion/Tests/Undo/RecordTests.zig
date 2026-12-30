//! What becomes a step (Undo/Histories.zig): an action that changed something, whole, called what it was named, and none for
//! one that failed or changed nothing, which leaves what was undone to be redone. And what can be changed by one: any
//! component there is. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const Histories = @import("../../Undo/Histories.zig");
const UIManager = @import("../../UI/UIManager.zig");
const TestUndo = @import("TestUndo.zig").TestUndo;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;

fn Rename(engine_context: *EngineContext, entity: Entity, name: []const u8) !void {
    try entity.SetName(engine_context, name);
}

test "an action that changed something is one step, called what it was named" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const player = try fixture.NewEntity("Player");
    try std.testing.expect(fixture.Buffer().ToUndo() == null);

    //the name can be a temporary
    var name = "Rename Player".*;
    try fixture.Record(&name, Rename, .{ fixture.mEngineContext, player, "Hero" });
    @memset(&name, 'x');
    try std.testing.expectEqualStrings("Rename Player", fixture.Buffer().ToUndo().?.mName);
    try std.testing.expectEqual(@as(usize, 1), fixture.Steps());
    try std.testing.expectEqualStrings("Hero", player.GetName());
}

fn BreakEverything(engine_context: *EngineContext, scene: Scene, entity: Entity) !void {
    try entity.SetName(engine_context, "Half done");
    const made = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try made.AddComponent(engine_context, EntityComponents.UIElementComponent{});
    try entity.Delete(engine_context);
    return error.ChangedMyMind;
}

fn MarkDirty(engine_context: *EngineContext, entity: Entity) !void {
    try entity.MarkTransformDirty(engine_context);
}

test "an action that fails is taken back whole, and like one that changes nothing it is no step and leaves redo alone" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity("Player");
    try player.ClearTransformDirty(engine_context);
    try fixture.Record("Rename Player", Rename, .{ engine_context, player, "Hero" });
    _ = try fixture.Undo();
    const entities = fixture.World().NumEntitiesWith(TransformComponent);

    try std.testing.expectError(error.ChangedMyMind, fixture.Record("Break", BreakEverything, .{ engine_context, fixture.mScene, player }));
    try std.testing.expectEqualStrings("Player", player.GetName());
    try std.testing.expectEqual(entities, fixture.World().NumEntitiesWith(TransformComponent));
    try fixture.Record("Rename Player", Rename, .{ engine_context, player, "Player" });
    //only asks for something to be worked out again
    try fixture.Record("Mark Dirty", MarkDirty, .{ engine_context, player });

    try std.testing.expect(fixture.Buffer().ToUndo() == null);
    try std.testing.expect(try fixture.Redo());
    try std.testing.expectEqualStrings("Hero", player.GetName());
}

fn RenameByAnother(engine_context: *EngineContext, entity: Entity) !void {
    try Histories.Record(engine_context, entity, "Inner", Rename, .{ engine_context, entity, "Inner" });
    try entity.SetTranslation(engine_context, .{ .x = 4, .y = 0, .z = 0 });
}

test "an action done by another is part of its step" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity("Player");
    try fixture.Record("Outer", RenameByAnother, .{ engine_context, player });
    try std.testing.expectEqual(@as(usize, 1), fixture.Steps());
    try std.testing.expectEqualStrings("Outer", fixture.Buffer().ToUndo().?.mName);
    _ = try fixture.Undo();
    try std.testing.expectEqualStrings("Player", player.GetName());
    try std.testing.expectEqual(@as(f32, 0), player.GetComponent(TransformComponent).?.GetTranslation().x);
}

test "something made without a step drops the steps there are, and what they changed is still not saved" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const player = try fixture.NewEntity("Player");
    try fixture.Record("Rename Player", Rename, .{ engine_context, player, "Hero" });
    _ = try fixture.NewEntity("Made on the side");

    try std.testing.expect(fixture.Buffer().ToUndo() == null);
    try std.testing.expect(!try fixture.Undo());
    try std.testing.expectEqualStrings("Hero", player.GetName());
    try std.testing.expect(Histories.IsModified(engine_context, fixture.mScene));
    //and it goes on from there
    try fixture.Record("Rename Player", Rename, .{ engine_context, player, "Villain" });
    try std.testing.expect(try fixture.Undo());
    try std.testing.expectEqualStrings("Hero", player.GetName());
}

/// Adds one of each of `types` to `object`, then hands each out to be changed, as an edit of one of its fields does. The
/// Timeline keeps what it was, and in a safe build panics on a type whose copy leaves something out
fn EditEach(engine_context: *EngineContext, object: anytype, comptime types: []const type) !usize {
    var count: usize = 0;
    inline for (types) |component_type| {
        if (comptime @sizeOf(component_type) == 0) continue;
        if (!object.HasComponent(component_type)) {
            const Add = struct {
                fn Run(ec: *EngineContext, on: @TypeOf(object)) !void {
                    _ = try on.AddComponent(ec, component_type{});
                }
            };
            try Histories.Record(engine_context, object, "Add", Add.Run, .{ engine_context, object });
        }
        const Edit = struct {
            fn Run(on: @TypeOf(object)) void {
                _ = on.GetComponentMut(component_type).?;
            }
        };
        Histories.Record(engine_context, object, "Edit", Edit.Run, .{object});
        count += 1;
    }
    return count;
}

test "a UI component added or deleted from the Components panel is one step, its UI element with it" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const entity = try fixture.NewEntity("Button");
    const List = @import("../../EditorPanels/ComponentList.zig").ComponentList(Entity, &.{UIComponents.SelectionGroupComponent});
    const list = List{ .mObject = entity };

    try list.Run(engine_context, .{ .Add = 0 });
    try std.testing.expect(UIManager.HasUIComponent(entity, UIComponents.SelectionGroupComponent));
    try std.testing.expect(try fixture.Undo());
    try std.testing.expect(!entity.HasComponent(EntityComponents.UIElementComponent));
    try std.testing.expect(try fixture.Redo());
    try std.testing.expect(UIManager.HasUIComponent(entity, UIComponents.SelectionGroupComponent));

    try list.Run(engine_context, .{ .Delete = 0 });
    try std.testing.expect(!entity.HasComponent(EntityComponents.UIElementComponent));
    try std.testing.expect(try fixture.Undo());
    try std.testing.expect(UIManager.HasUIComponent(entity, UIComponents.SelectionGroupComponent));
}

test "every component the panels show can be changed in a step, on every kind of object" {
    const fixture = try TestUndo.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const world = fixture.World();
    const entity = try fixture.NewEntity("Everything");
    try std.testing.expect(try EditEach(engine_context, entity, &(EntityComponents.ComponentPanelList ++ [_]type{EntityComponents.UIElementComponent})) > 15);
    const element = UIManager.ElementOf(entity).?;
    try std.testing.expect(try EditEach(engine_context, element, &UIComponents.SerializeList) > 5);
    const player = try world.CreatePlayer(engine_context, Player.DefaultConfig);
    try std.testing.expect(try EditEach(engine_context, player, &@import("../../ECSComponents/PComponents.zig").ComponentsPanelList) > 5);
    const rules = try world.CreateGameContext(engine_context, GameContext.DefaultConfig);
    try std.testing.expect(try EditEach(engine_context, rules, &@import("../../ECSComponents/GCComponents.zig").ComponentsPanelList) > 5);
    try std.testing.expect(try EditEach(engine_context, fixture.mScene, &@import("../../ECSComponents/SComponents.zig").ComponentsPanelList) > 5);
    while (try fixture.Undo()) {}
    while (try fixture.Redo()) {}
}
