//! Undo and redo (.claude/notes/undo-plan.md, step 3): a step's copies put back on its objects, found by UUID. Undo
//! puts each row's before copy on, redo its after copy:
//!   - a component in the copy goes on the object, over the one it has or as a new one
//!   - a component only in the other copy comes off, the step having added it (undo) or taken it off (redo)
//!   - an object with no copy on this side is deleted, and one that has a copy but isn't there is made again from it,
//!     with its old UUID (a new id is fine): an entity into its scene, a scene into the scene stack by its layer tag
//! What a component's value is worked out from is caught up after: adding and removing set that off themselves
//! (Manager.OnComponentAdded and OnComponentRemoved), and a value put over another runs the same after-edit hook a field
//! edit does (Inspector.AfterEditFor).
//! Then each row's scripts are made to be the copy's (HistoryBuffer.ScriptCopy): the ones already running the right
//! script keep their place and get the copy's variables, the rest are deleted and added again. Then each object is put
//! back under its parent and just before the sibling it was before (HistoryBuffer.Place), and every reference waiting
//! for an object that is back is linked to it again (WorldManager.RelinkRefs), so a script variable pointing at a
//! deleted object points at it again once it is back.
//! Not yet: a scene's place among the others of its layer (it comes back on top of them).
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Tracy = @import("../Core/Tracy.zig");
const Inspector = @import("../UI/Inspector.zig");
const ECSObject = @import("../ECSObjects/ECSObject.zig");
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const HistoryECS = @import("HistoryECS.zig");
const HistoryBuffer = @import("HistoryBuffer.zig");
const ObjectKind = HistoryECS.ObjectKind;
const Row = HistoryBuffer.Row;
const Step = HistoryBuffer.Step;

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const UUIDComponent = @import("../ECSComponents/Shared/UUIDComponent.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");

const Side = enum { Before, After };

/// Takes back the newest done step of `buffer` in `world`. False when there was nothing to undo
pub fn Undo(engine_context: *EngineContext, buffer: *HistoryBuffer, world: *WorldManager) !bool {
    const step = buffer.Undo() orelse return false;
    try _Apply(engine_context, buffer.mHistory, world, step, .Before);
    if (step.mFile) |*file| file.Undo(engine_context);
    return true;
}

/// Makes the next undone step of `buffer` again in `world`. False when there was nothing to redo
pub fn Redo(engine_context: *EngineContext, buffer: *HistoryBuffer, world: *WorldManager) !bool {
    const step = buffer.Redo() orelse return false;
    if (step.mFile) |*file| file.Redo(engine_context);
    try _Apply(engine_context, buffer.mHistory, world, step, .After);
    return true;
}

fn _Apply(engine_context: *EngineContext, history: *HistoryECS, world: *WorldManager, step: *const Step, side: Side) !void {
    const zone = Tracy.ZoneInit("Undo Apply", @src());
    defer zone.Deinit();
    // what doesn't exist on this side goes first, the entities before the scenes they are in
    inline for (.{ ObjectKind.Entity, ObjectKind.Player, ObjectKind.GameContext, ObjectKind.Scene }) |kind| {
        for (step.mRows) |row| {
            if (row.mKind == kind and _CopyOn(row, side) == null) try _Remove(kind, engine_context, world, row);
        }
    }
    // then the rest, the scenes before the entities in them
    inline for (.{ ObjectKind.Scene, ObjectKind.Player, ObjectKind.GameContext, ObjectKind.Entity }) |kind| {
        for (step.mRows) |row| {
            if (row.mKind == kind and _CopyOn(row, side) != null) try _Put(kind, engine_context, history, world, row, side);
        }
    }
    // once every object of the step is there: their scripts, where each sits, and what was waiting for them
    inline for (comptime std.enums.values(ObjectKind)) |kind| {
        for (step.mRows) |row| {
            if (row.mKind == kind) try _PutScripts(kind, engine_context, world, row, side);
        }
        try _PutPlaces(kind, engine_context, world, step, side);
    }
    try world.RelinkRefs(engine_context);
}

fn _ScriptsOn(row: Row, side: Side) ?[]const HistoryBuffer.ScriptCopy {
    return if (side == .Before) row.mBeforeScripts else row.mAfterScripts;
}

fn _PlaceOn(row: Row, side: Side) ?HistoryBuffer.Place {
    return if (side == .Before) row.mBeforePlace else row.mAfterPlace;
}

// makes the object's scripts the row's on this side, in order: the ones already running the script they should keep
// their place, the rest go and the missing ones are added. Each then gets its variables as the copy has them
fn _PutScripts(comptime kind: ObjectKind, engine_context: *EngineContext, world: *WorldManager, row: Row, side: Side) !void {
    const T = ObjectType(kind);
    const copies = _ScriptsOn(row, side) orelse return;
    const object = world.GetObjectByUUID(T, row.mUUID) orelse return;
    const scratch = engine_context.Scratch();

    var live: std.ArrayList(T) = .empty;
    var iter = object.GetIterator(.Script);
    while (iter.next()) |script| try live.append(scratch, script);
    var kept: usize = 0;
    while (kept < live.items.len and kept < copies.len and _Runs(live.items[kept], copies[kept])) kept += 1;
    for (live.items[kept..]) |script| try script.Delete(engine_context);

    const scripts = try scratch.alloc(?T, copies.len);
    for (scripts[0..kept], live.items[0..kept]) |*script, has| script.* = has;
    for (copies[kept..], scripts[kept..]) |copy, *script| {
        const handle = engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = copy.mPath, .path_type = copy.mPathType } }) catch |err| {
            std.log.warn("Undo can't put the script {s} back: {s}", .{ copy.mPath, @errorName(err) });
            script.* = null;
            continue;
        };
        // AddScript keeps the reference
        script.* = try ECSObject.Core(T).AddScript(object, engine_context, handle);
    }
    for (copies, scripts) |copy, maybe_script| {
        const script = maybe_script orelse continue;
        const values = copy.mValues orelse continue;
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, scratch, values, .{});
        try ScriptValues.Restore(engine_context, script, parsed);
    }
}

// whether script child `script` runs the copy's script
fn _Runs(script: anytype, copy: HistoryBuffer.ScriptCopy) bool {
    const component = script.GetComponent(ScriptComponent) orelse return false;
    const handle = component.mScriptAssetHandle;
    if (!handle.IsIDValid()) return false;
    const file_data = handle.GetFileMetaData();
    return file_data.mPathType == copy.mPathType and std.mem.eql(u8, file_data.mRelPath.items, copy.mPath);
}

// puts each object of `kind` with a place on this side under its parent, then just before the sibling it was before:
// the ones nearest the end of their lists first, so the sibling one goes before is in its own place already
fn _PutPlaces(comptime kind: ObjectKind, engine_context: *EngineContext, world: *WorldManager, step: *const Step, side: Side) !void {
    const T = ObjectType(kind);
    const Pending = struct { mObject: T, mNext: ?u64 };
    const scratch = engine_context.Scratch();
    var pending: std.ArrayList(Pending) = .empty;
    for (step.mRows) |row| {
        if (row.mKind != kind) continue;
        const place = _PlaceOn(row, side) orelse continue;
        const object = world.GetObjectByUUID(T, row.mUUID) orelse continue;
        const parent: ?T = if (place.mParent) |uuid| world.GetObjectByUUID(T, uuid) orelse {
            std.log.warn("Undo can't put a {s} back under its parent: it isn't loaded", .{@tagName(kind)});
            continue;
        } else null;
        object.SetParent(engine_context, parent) catch |err| {
            std.log.warn("Undo can't put a {s} back under its parent: {s}", .{ @tagName(kind), @errorName(err) });
            continue;
        };
        // one at the top has no order kept
        if (parent != null) try pending.append(scratch, .{ .mObject = object, .mNext = place.mNext });
    }
    while (pending.items.len > 0) {
        var pick: usize = 0;
        for (pending.items, 0..) |item, i| {
            if (!_IsPending(pending.items, item.mNext)) {
                pick = i;
                break;
            }
        }
        const item = pending.orderedRemove(pick);
        const before: ?T = if (item.mNext) |uuid| world.GetObjectByUUID(T, uuid) else null;
        item.mObject.MoveBefore(engine_context, before) catch {
            // its old sibling is somewhere else now: the end of the list is the nearest there is
            try item.mObject.MoveBefore(engine_context, null);
        };
    }
}

fn _IsPending(pending: anytype, uuid: ?u64) bool {
    const wanted = uuid orelse return false;
    for (pending) |item| {
        if (item.mObject.GetUUID() == wanted) return true;
    }
    return false;
}

fn _CopyOn(row: Row, side: Side) ?HistoryECS.CopyID {
    return if (side == .Before) row.mBefore else row.mAfter;
}

// deletes an object that doesn't exist on this side of the step. Gone already when its parent went first
fn _Remove(comptime kind: ObjectKind, engine_context: *EngineContext, world: *WorldManager, row: Row) !void {
    const object = world.GetObjectByUUID(ObjectType(kind), row.mUUID) orelse return;
    try object.Delete(engine_context);
}

// puts this side's copy on the object, making it again first if it isn't there
fn _Put(comptime kind: ObjectKind, engine_context: *EngineContext, history: *HistoryECS, world: *WorldManager, row: Row, side: Side) !void {
    const copy = _CopyOn(row, side).?;
    const other = _CopyOn(row, if (side == .Before) .After else .Before);
    var made = false;
    const object = world.GetObjectByUUID(ObjectType(kind), row.mUUID) orelse blk: {
        // only a copy of the whole object can make it again: one with no copy on the other side
        if (other != null) {
            std.log.warn("Undo: a {s} the step changed isn't loaded any more, so it is left out", .{@tagName(kind)});
            return;
        }
        made = true;
        break :blk try _Make(kind, engine_context, world, row) orelse return;
    };
    errdefer if (made) object.Delete(engine_context) catch {};

    inline for (comptime SerializeList(kind)) |component_type| {
        if (history.Has(kind, component_type, copy)) {
            // a UUID never changes, and one made again has its UUID put on and looked up by
            if (component_type == UUIDComponent) {
                if (made) try _PutUUID(engine_context, object, history.Get(kind, UUIDComponent, copy).?.ID);
            } else if (try _Set(engine_context, object, component_type, if (@sizeOf(component_type) == 0) null else history.Get(kind, component_type, copy).?)) {
                _ = try Inspector.AfterEditFor(ObjectType(kind), component_type)(engine_context, Inspector.ObjectRef.Of(object));
            }
        } else if (other) |other_copy| {
            if (history.Has(kind, component_type, other_copy) and object.HasComponent(component_type)) {
                try object.RemoveComponent(engine_context, component_type);
            }
        }
    }
}

// a new blank object for a row whose copy is the whole of it, an entity into the scene it was in. Null when that can't
// be done. A scene gets its place in the stack from its layer tag, put on with the rest
fn _Make(comptime kind: ObjectKind, engine_context: *EngineContext, world: *WorldManager, row: Row) !?ObjectType(kind) {
    if (kind != .Entity) return try world.CreateBlank(ObjectType(kind), engine_context);
    const scene_uuid = row.mScene orelse return null;
    const scene = world.GetObjectByUUID(Scene, scene_uuid) orelse {
        std.log.warn("Undo can't bring an entity back: its scene isn't loaded", .{});
        return null;
    };
    return try scene.CreateEntity(engine_context, Entity.BlankConfig);
}

fn _PutUUID(engine_context: *EngineContext, object: anytype, uuid: u64) !void {
    _ = try object.AddComponent(engine_context, UUIDComponent{ .ID = uuid });
    const manager = object.mManager.GetManager(@TypeOf(object));
    try manager.AddUUID(manager.mECSManager.Keep(), uuid, object.mID);
}

// puts a copy of `copy` on the object (a tag when null): over the one it has, or as a new one. True when it went over
// one, whose after-edit hook then has to run. Either way it then hooks up what it does when loaded from a file
// (PostParse), as a template's copy does: a scene's layer tag gives it its place in the scene stack
fn _Set(engine_context: *EngineContext, object: anytype, comptime component_type: type, copy: ?*const component_type) !bool {
    if (@sizeOf(component_type) == 0) {
        if (object.HasComponent(component_type)) return false;
        const tag = try object.AddComponent(engine_context, component_type{});
        if (comptime @hasDecl(component_type, "PostParse")) try tag.PostParse(engine_context, object);
        return false;
    }
    const keep_allocator = object.KeepFor(component_type);
    const has_clone = comptime @hasDecl(component_type, "Clone");
    var fresh: component_type = if (has_clone) try copy.?.Clone(engine_context, keep_allocator) else copy.?.*;
    if (object.GetComponentMut(component_type)) |current| {
        var old = current.*;
        current.* = fresh;
        old.Deinit(engine_context, keep_allocator);
        if (comptime @hasDecl(component_type, "PostParse")) try current.PostParse(engine_context, object);
        return true;
    }
    errdefer if (has_clone) fresh.Deinit(engine_context, keep_allocator);
    const added = try object.AddComponent(engine_context, fresh);
    if (comptime @hasDecl(component_type, "PostParse")) try added.PostParse(engine_context, object);
    return false;
}

fn ObjectType(comptime kind: ObjectKind) type {
    return switch (kind) {
        .Entity => Entity,
        .Scene => Scene,
        .Player => Player,
        .GameContext => GameContext,
    };
}

fn SerializeList(comptime kind: ObjectKind) []const type {
    return switch (kind) {
        .Entity => &EntityComponents.SerializeList,
        .Scene => &SceneComponents.SerializeList,
        .Player => &PlayerComponents.SerializeList,
        .GameContext => &GameContextComponents.SerializeList,
    };
}
