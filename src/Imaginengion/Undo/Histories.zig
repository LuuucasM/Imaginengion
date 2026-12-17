//! The editor's undo histories (.claude/notes/undo-plan.md, step 4): the main one, for everything in the game world,
//! and one for each open template window, for its template in the template editing world, all keeping their copies in
//! the one HistoryECS. The editor owns it and points engine_context.mHistories at it.
//!
//! An editor action that changes objects runs through Record, named for what it does ("Delete Player"), and becomes one
//! step of the history its object belongs to. With no history to go in (an object in another world, a UI element, an
//! audio bus, or no editor at all: the game) it just runs.
//! A drag's frames each run through RecordDrag: they merge into one step while they are of the same press of a mouse
//! button (mPress, moved on by the editor at each press of a key or mouse button).
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Transactions = @import("../ECS/Transactions.zig");
const HistoryECS = @import("HistoryECS.zig");
const HistoryBuffer = @import("HistoryBuffer.zig");
const Recorder = @import("Recorder.zig");
pub const TmplFile = @import("TmplFile.zig");
const Apply = @import("Apply.zig");
const ObjectKind = HistoryECS.ObjectKind;

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const EntitySceneComponent = @import("../ECSComponents/EComponents.zig").EntitySceneComponent;
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const EntityTagComponent = @import("../ECS/Components.zig").EntityTagComponent;

const Histories = @This();

/// Which template window a history is for, by the template's root in the template editing world: an entity
/// template's own scene, a scene template's scene, or a player or game context template's top object
pub const TmplRoot = struct {
    mKind: ObjectKind,
    mID: u32,
};

/// A history and the world its objects are in, for undoing and redoing it (Apply)
pub const Target = struct {
    mBuffer: *HistoryBuffer,
    mWorld: *WorldManager,
};

const TmplHistory = struct {
    mRoot: TmplRoot,
    /// On the heap, so a Target's pointer to it stays good while windows open and close
    mBuffer: *HistoryBuffer,
};

mHistory: HistoryECS = .empty,
/// The game world's
mMain: HistoryBuffer = undefined,
mTmpls: std.ArrayList(TmplHistory) = .empty,
/// The editor's Keep
mKeep: std.mem.Allocator = undefined,
/// Moved on at each press of a key or mouse button: the steps of one press merge (HistoryBuffer.Step.mPress)
mPress: u32 = 0,

/// `keep_allocator` is the editor's Keep
pub fn Init(self: *Histories, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) !void {
    self.* = .{ .mKeep = keep_allocator };
    try self.mHistory.Init(engine_context, keep_allocator);
    self.mMain = .Init(&self.mHistory, keep_allocator);
}

pub fn Deinit(self: *Histories, engine_context: *EngineContext) void {
    for (self.mTmpls.items) |tmpl| self._Free(engine_context, tmpl);
    self.mTmpls.deinit(self.mKeep);
    self.mMain.Deinit(engine_context);
    self.mHistory.Deinit(engine_context);
}

/// A press of a key or mouse button: what is recorded from now on is no longer part of the drag before it
pub fn NewPress(self: *Histories) void {
    self.mPress +%= 1;
}

/// Drops every step of the main history: for when what they were about is gone (another project opened)
pub fn ClearMain(self: *Histories, engine_context: *EngineContext) void {
    self.mMain.Clear(engine_context);
}

/// A new, empty history for the template window whose template's root is `root`
pub fn AddTmpl(self: *Histories, root: TmplRoot) !void {
    const buffer = try self.mKeep.create(HistoryBuffer);
    errdefer self.mKeep.destroy(buffer);
    buffer.* = .Init(&self.mHistory, self.mKeep);
    try self.mTmpls.append(self.mKeep, .{ .mRoot = root, .mBuffer = buffer });
}

/// Drops the history of the template window whose template's root is `root`, when the window closes
pub fn DropTmpl(self: *Histories, engine_context: *EngineContext, root: TmplRoot) void {
    for (self.mTmpls.items, 0..) |tmpl, i| {
        if (!std.meta.eql(tmpl.mRoot, root)) continue;
        self._Free(engine_context, tmpl);
        _ = self.mTmpls.swapRemove(i);
        return;
    }
}

fn _Free(self: *Histories, engine_context: *EngineContext, tmpl: TmplHistory) void {
    tmpl.mBuffer.Deinit(engine_context);
    self.mKeep.destroy(tmpl.mBuffer);
}

/// The main history, in the game world
pub fn Main(self: *Histories, engine_context: *EngineContext) Target {
    return .{ .mBuffer = &self.mMain, .mWorld = &engine_context.mGameWorld };
}

/// The history of the template window whose template's root is `root`, null if it has none
pub fn Tmpl(self: *Histories, engine_context: *EngineContext, root: TmplRoot) ?Target {
    for (self.mTmpls.items) |tmpl| {
        if (std.meta.eql(tmpl.mRoot, root)) return .{ .mBuffer = tmpl.mBuffer, .mWorld = &engine_context.mTmplEditWorld };
    }
    return null;
}

/// The history what `on` changes goes in, null for none. `on` is a world (an action that makes a new top level object
/// in it), one of the four object types, or a union of them (a SelectedObject, an Inspector.ObjectRef), or an optional
/// of one of those (none for null): the game
/// world's objects go in the main history, a template's in its window's, and everything else in none
pub fn TargetOf(self: *Histories, engine_context: *EngineContext, on: anytype) ?Target {
    const On = @TypeOf(on);
    if (On == *WorldManager) {
        return if (on == &engine_context.mGameWorld) self.Main(engine_context) else null;
    }
    if (On == Entity or On == Scene or On == Player or On == GameContext) {
        if (!on.IsActive()) return null;
        if (on.mManager == &engine_context.mGameWorld) return self.Main(engine_context);
        if (on.mManager != &engine_context.mTmplEditWorld) return null;
        return self.Tmpl(engine_context, RootOf(on) orelse return null);
    }
    if (@typeInfo(On) == .optional) {
        return if (on) |object| self.TargetOf(engine_context, object) else null;
    }
    if (@typeInfo(On) == .@"union") {
        return switch (on) {
            inline else => |object| self.TargetOf(engine_context, object),
        };
    }
    return null;
}

/// The template root an object in the template editing world is under (see TmplRoot)
pub fn RootOf(object: anytype) ?TmplRoot {
    const Object = @TypeOf(object);
    if (Object == Entity) {
        const scene = (object.GetComponent(EntitySceneComponent) orelse return null).mScene;
        return .{ .mKind = .Scene, .mID = scene.mID };
    }
    if (Object == Scene) return .{ .mKind = .Scene, .mID = object.mID };
    var top = object;
    while (top.GetParent()) |parent| top = parent;
    return .{ .mKind = if (Object == Player) .Player else .GameContext, .mID = top.mID };
}

/// Runs `func` with `args` as one undo step called `name`, in the history of what it changes (`on`, see TargetOf), or
/// just runs it when that has none. The step is kept unless `func` hands back an error, when what it did is dropped too
pub fn Record(engine_context: *EngineContext, on: anytype, name: []const u8, comptime func: anytype, args: anytype) Transactions.ReturnOf(func) {
    return _Record(engine_context, on, name, false, func, args);
}

/// Record for one frame of a drag: the frames of one press (mPress) with the same name and objects merge into one step
pub fn RecordDrag(engine_context: *EngineContext, on: anytype, name: []const u8, comptime func: anytype, args: anytype) Transactions.ReturnOf(func) {
    return _Record(engine_context, on, name, true, func, args);
}

/// Record into `target` (from TargetFor), or just running `func` for null: for an action whose history is worked out
/// apart from it, the history to record in being different for each thing it can do
pub fn RecordAt(engine_context: *EngineContext, target: ?Target, name: []const u8, comptime func: anytype, args: anytype) Transactions.ReturnOf(func) {
    const known = target orelse return @call(.auto, func, args);
    return Recorder.RunRecorded(engine_context, known.mBuffer, known.mWorld, name, null, func, args, KeepUnlessError);
}

/// Record into `target` for Make Template, whose step also gets the template file (Recorder.RunRecordedTmpl): `file` is
/// null after if the step has it, and the caller's to Abandon if not
pub fn RecordTmpl(engine_context: *EngineContext, target: Target, name: []const u8, file: *?TmplFile, comptime func: anytype, args: anytype) Transactions.ReturnOf(func) {
    return Recorder.RunRecordedTmpl(engine_context, target.mBuffer, target.mWorld, name, file, func, args, KeepUnlessError);
}

/// The history what `on` changes goes in (TargetOf), null for none or outside the editor
pub fn TargetFor(engine_context: *EngineContext, on: anytype) ?Target {
    const self = engine_context.mHistories orelse return null;
    return self.TargetOf(engine_context, on);
}

fn _Record(engine_context: *EngineContext, on: anytype, name: []const u8, merges: bool, comptime func: anytype, args: anytype) Transactions.ReturnOf(func) {
    const self = engine_context.mHistories orelse return @call(.auto, func, args);
    const target = self.TargetOf(engine_context, on) orelse return @call(.auto, func, args);
    const press: ?u32 = if (merges) self.mPress else null;
    return Recorder.RunRecorded(engine_context, target.mBuffer, target.mWorld, name, press, func, args, KeepUnlessError);
}

/// Takes back the newest step of `target`'s history. False when there was nothing to undo
pub fn Undo(engine_context: *EngineContext, target: Target) !bool {
    return Apply.Undo(engine_context, target.mBuffer, target.mWorld);
}

/// Makes the next undone step of `target`'s history again. False when there was nothing to redo
pub fn Redo(engine_context: *EngineContext, target: Target) !bool {
    return Apply.Redo(engine_context, target.mBuffer, target.mWorld);
}

/// `object`'s file (its scene's for an entity, the top of its hierarchy's otherwise, see HistoryBuffer) was just saved or
/// opened, so it isn't modified. Does nothing outside the editor. Can't stop the save: a failure is logged
pub fn MarkSaved(engine_context: *EngineContext, object: anytype) void {
    const self = engine_context.mHistories orelse return;
    const target = self.TargetOf(engine_context, object) orelse return;
    const file = FileOf(object) orelse return;
    target.mBuffer.MarkSaved(file) catch |err| {
        std.log.warn("Undo lost track of whether {s} is saved: {s}", .{ object.GetName(), @errorName(err) });
    };
}

/// Whether `object`'s file has changes not saved yet (HistoryBuffer.IsModified). False outside the editor
pub fn IsModified(engine_context: *EngineContext, object: anytype) bool {
    const self = engine_context.mHistories orelse return false;
    const target = self.TargetOf(engine_context, object) orelse return false;
    const file = FileOf(object) orelse return false;
    return target.mBuffer.IsModified(file);
}

/// The objects of type `obj_t` (Scene, Player or GameContext) at the top of the edited world whose files have changes
/// not saved yet: what Save All saves. In `scratch_allocator`
pub fn Modified(comptime obj_t: type, engine_context: *EngineContext, scratch_allocator: std.mem.Allocator) ![]obj_t {
    const Queries = struct {
        const ChildComponent = WorldManager.ManagerT(obj_t).ECSManagerT.ChildComponent;
        const tagged = GroupQuery{ .Component = EntityTagComponent };
        const child = GroupQuery{ .Component = ChildComponent };
        /// real objects, minus anything that is someone's child
        const top = GroupQuery{ .Not = .{ .mFirst = &tagged, .mSecond = &child } };
    };
    const world = &engine_context.mGameWorld;
    const ids = switch (obj_t) {
        Scene => try world.GetSceneGroup(scratch_allocator, Queries.top),
        Player => try world.GetPlayerGroup(scratch_allocator, Queries.top),
        GameContext => try world.GetGameContextGroup(scratch_allocator, Queries.top),
        else => @compileError("only scenes, players and game contexts are saved in files of their own"),
    };
    var modified: std.ArrayList(obj_t) = .empty;
    for (ids.items) |id| {
        const object: obj_t = .{ .mID = id, .mManager = world };
        if (IsModified(engine_context, object)) try modified.append(scratch_allocator, object);
    }
    return modified.items;
}

/// The UUID of the file `object` is kept in: its scene's for an entity, the one of the object at the top of its
/// hierarchy otherwise
pub fn FileOf(object: anytype) ?u64 {
    if (@TypeOf(object) == Entity) {
        const scene = (object.GetComponent(EntitySceneComponent) orelse return null).mScene;
        return if (scene.IsActive()) scene.GetUUID() else null;
    }
    var top = object;
    while (top.GetParent()) |parent| top = parent;
    return top.GetUUID();
}

/// The name a step gets for doing `verb` to `object` ("Delete Player"), in the program's Scratch: Push copies it
pub fn StepName(engine_context: *EngineContext, verb: []const u8, object: anytype) []const u8 {
    const name = switch (@typeInfo(@TypeOf(object))) {
        .@"union" => switch (object) {
            inline else => |typed| typed.GetName(),
        },
        else => object.GetName(),
    };
    return std.fmt.allocPrint(engine_context.ProgramScratch(), "{s} {s}", .{ verb, name }) catch verb;
}

// what an editor action hands back is kept unless it is an error
fn KeepUnlessError(result: anytype) bool {
    if (@typeInfo(@TypeOf(result)) != .error_union) return true;
    _ = result catch return false;
    return true;
}
