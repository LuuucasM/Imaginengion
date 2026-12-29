//! The editor's undo histories (.claude/notes/timeline-plan.md, "Undo on the Timeline"): the main one, for everything in the
//! game world, and one for the template editing world, which every open template window shares. Each is a list of steps
//! (HistoryBuffer) over its world's Timeline (Core/Timeline.zig), which holds what they changed: undo goes back over a step's
//! entries, redo forward. The editor owns this and points engine_context.mHistories at it.
//!
//! An editor action that changes objects runs through Record, named for what it does ("Delete Player"), and becomes one
//! step of the history its object belongs to. With no history to go in (an object in another world, an audio bus, or no
//! editor at all: the game) it just runs. An action that fails is taken back whole, and one that changes nothing isn't a step.
//! Everything that makes or deletes something in either world has to be done by one: made on the side, it gives out ids the
//! steps don't know of, and they are all dropped (Timeline.DropCutOff).
//! A drag's frames each run through RecordDrag: they are one step while they are of the same press of a mouse
//! button (mPress, moved on by the editor at each press of a key or mouse button).
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Tracy = @import("../Core/Tracy.zig");
const HistoryBuffer = @import("HistoryBuffer.zig");
const StepFiles = @import("StepFiles.zig");
pub const TmplFile = @import("TmplFile.zig");
pub const TmplWindow = @import("TmplWindow.zig");
pub const TmplRoot = HistoryBuffer.TmplRoot;

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const UIElement = @import("../ECSObjects/UIElement.zig");
const EntitySceneComponent = @import("../ECSComponents/EComponents.zig").EntitySceneComponent;
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const EntityTagComponent = @import("../ECS/Components.zig").EntityTagComponent;

const Histories = @This();

/// A history and the world its steps are in
pub const Target = struct {
    mBuffer: *HistoryBuffer,
    mWorld: *WorldManager,
    /// The template what is about to change is in (TargetOf), for the template windows' history
    mRoot: ?TmplRoot = null,
};

/// What else goes with a step, the step's once it is one and then set to null
const With = struct { mFile: ?*?TmplFile = null, mWindow: ?*?TmplWindow = null };

/// The game world's
mMain: HistoryBuffer = undefined,
/// The template editing world's
mTmpls: HistoryBuffer = undefined,
/// Moved on at each press of a key or mouse button: the steps of one press merge (HistoryBuffer.Step.mPress)
mPress: u32 = 0,
/// Moved on at each action on an object of the game being played, which has no history: going back over its newest tick would
/// take that away (Programs/TickRerun.zig)
mPlayedEdits: u32 = 0,

/// `keep_allocator` is the editor's Keep
pub fn Init(self: *Histories, keep_allocator: std.mem.Allocator) void {
    self.* = .{ .mMain = .Init(keep_allocator), .mTmpls = .Init(keep_allocator) };
}

/// Before the worlds are gone
pub fn Deinit(self: *Histories, engine_context: *EngineContext) void {
    for ([_]Target{ self.MainTarget(engine_context), self.TmplTarget(engine_context) }) |target| {
        target.mBuffer.Deinit(engine_context);
        target.mWorld.mTimeline.Stop(engine_context);
    }
}

/// A press of a key or mouse button: what is recorded from now on is no longer part of the drag before it
pub fn NewPress(self: *Histories) void {
    self.mPress +%= 1;
}

/// Drops every step of the main history, and which files are modified: for when what they were about is gone (another
/// project opened)
pub fn ClearMain(self: *Histories, engine_context: *EngineContext) void {
    Clear(engine_context, self.MainTarget(engine_context));
}

/// ClearMain for the template windows' history
pub fn ClearTmpls(self: *Histories, engine_context: *EngineContext) void {
    Clear(engine_context, self.TmplTarget(engine_context));
}

fn Clear(engine_context: *EngineContext, target: Target) void {
    target.mBuffer.Clear(engine_context);
    target.mWorld.mTimeline.DropAll(engine_context);
}

fn MainTarget(self: *Histories, engine_context: *EngineContext) Target {
    return .{ .mBuffer = &self.mMain, .mWorld = &engine_context.mGameWorld };
}

fn TmplTarget(self: *Histories, engine_context: *EngineContext) Target {
    return .{ .mBuffer = &self.mTmpls, .mWorld = &engine_context.mTmplEditWorld };
}

/// The main history, in the game world
pub fn Main(self: *Histories, engine_context: *EngineContext) Target {
    return CaughtUp(engine_context, self.MainTarget(engine_context));
}

/// The template windows' history, in the template editing world
pub fn Tmpls(self: *Histories, engine_context: *EngineContext) Target {
    return CaughtUp(engine_context, self.TmplTarget(engine_context));
}

/// `target`, its steps dropped if the Timeline has had to drop their entries: something was made or deleted without a step
fn CaughtUp(engine_context: *EngineContext, target: Target) Target {
    const timeline = &target.mWorld.mTimeline;
    if (timeline.mIsOpen) return target;
    timeline.DropCutOff(engine_context);
    if (timeline.mCount == target.mBuffer.mEntries) return target;
    target.mBuffer.DropSteps(engine_context);
    timeline.DropAll(engine_context);
    return target;
}

/// The history what `on` changes goes in, null for none. `on` is a world (an action that makes a new top level object
/// in it), one of the four object types or a UI element, or a union of them (a SelectedObject, an Inspector.ObjectRef), or an
/// optional of one of those (none for null)
pub fn TargetOf(self: *Histories, engine_context: *EngineContext, on: anytype) ?Target {
    const On = @TypeOf(on);
    if (On == *WorldManager) {
        if (on == &engine_context.mSimulateWorld) self.mPlayedEdits +%= 1;
        if (on == &engine_context.mGameWorld) return self.Main(engine_context);
        return if (on == &engine_context.mTmplEditWorld) self.Tmpls(engine_context) else null;
    }
    if (On == Entity or On == Scene or On == Player or On == GameContext) {
        if (!on.IsActive()) return null;
        var target = self.TargetOf(engine_context, on.mManager) orelse return null;
        if (on.mManager == &engine_context.mTmplEditWorld) target.mRoot = RootOf(on);
        return target;
    }
    if (On == UIElement) return if (on.IsActive()) self.TargetOf(engine_context, on.GetOwner()) else null;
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

/// The template an object in the template editing world is in
fn RootOf(object: anytype) ?TmplRoot {
    const Object = @TypeOf(object);
    var top = object;
    while (true) {
        if (Object == Entity) {
            if (top.GetComponent(EntitySceneComponent)) |in_scene| return .{ .Scene = in_scene.mScene };
        }
        top = top.GetParent() orelse break;
    }
    return switch (Object) {
        Entity => null,
        Scene => .{ .Scene = top },
        Player => .{ .Player = top },
        GameContext => .{ .GameContext = top },
        else => comptime unreachable,
    };
}

/// What `func` returns
fn ReturnOf(comptime func: anytype) type {
    return @typeInfo(@TypeOf(func)).@"fn".return_type.?;
}

/// Runs `func` with `args` as one undo step called `name`, in the history of what it changes (`on`, see TargetOf), or
/// just runs it when that has none. When `func` hands back an error what it did is taken back, and there is no step
pub fn Record(engine_context: *EngineContext, on: anytype, name: []const u8, comptime func: anytype, args: anytype) ReturnOf(func) {
    return RecordAt(engine_context, TargetFor(engine_context, on), name, func, args);
}

/// Record for one frame of a drag: the frames of one press (mPress) with the same name and objects are one step
pub fn RecordDrag(engine_context: *EngineContext, on: anytype, name: []const u8, comptime func: anytype, args: anytype) ReturnOf(func) {
    const target = TargetFor(engine_context, on) orelse return @call(.auto, func, args);
    return _Record(engine_context, target, name, engine_context.mHistories.?.mPress, .{}, func, args);
}

/// Record into `target` (from TargetFor), or just running `func` for null: for an action whose history is worked out
/// apart from it, the history to record in being different for each thing it can do
pub fn RecordAt(engine_context: *EngineContext, target: ?Target, name: []const u8, comptime func: anytype, args: anytype) ReturnOf(func) {
    const known = target orelse return @call(.auto, func, args);
    return _Record(engine_context, known, name, null, .{}, func, args);
}

/// Record into `target` for Make Template, whose step also gets the template file `func` writes (TmplFile.Prepare'd for it):
/// `file` is null after if the step has it, and the caller's to Abandon if not
pub fn RecordTmpl(engine_context: *EngineContext, target: Target, name: []const u8, file: *?TmplFile, comptime func: anytype, args: anytype) ReturnOf(func) {
    return _Record(engine_context, target, name, null, .{ .mFile = file }, func, args);
}

/// Record for opening or closing a template window (EditorPanels/TmplWindows.zig), `func` loading or deleting the template's
/// objects. The step gets `window`, which `func` can set: null after if it has it, and the caller's to Drop if not
pub fn RecordTmplWindow(engine_context: *EngineContext, name: []const u8, window: *?TmplWindow, comptime func: anytype, args: anytype) ReturnOf(func) {
    const target = TargetFor(engine_context, &engine_context.mTmplEditWorld) orelse return @call(.auto, func, args);
    return _Record(engine_context, target, name, null, .{ .mWindow = window }, func, args);
}

/// The history what `on` changes goes in (TargetOf), null for none or outside the editor
pub fn TargetFor(engine_context: *EngineContext, on: anytype) ?Target {
    const self = engine_context.mHistories orelse return null;
    return self.TargetOf(engine_context, on);
}

fn _Record(engine_context: *EngineContext, target: Target, name: []const u8, press: ?u32, with: With, comptime func: anytype, args: anytype) ReturnOf(func) {
    //an action done by another is part of its step
    if (target.mWorld.mTimeline.mIsOpen or !Begin(engine_context, target, name)) return @call(.auto, func, args);
    const result = @call(.auto, func, args);
    End(engine_context, target, name, press, with, IsError(result));
    return result;
}

fn IsError(result: anytype) bool {
    if (@typeInfo(@TypeOf(result)) != .error_union) return false;
    _ = result catch return true;
    return false;
}

// false when it can't be recorded, which is logged: it is still done
fn Begin(engine_context: *EngineContext, target: Target, name: []const u8) bool {
    if (engine_context.mSystems.mRunDepth != 0) {
        std.log.err("'{s}' was done in the middle of a system's run, so it can't be undone", .{name});
        return false;
    }
    const timeline = &target.mWorld.mTimeline;
    if (!timeline.mIsOn) timeline.Start(engine_context) catch |err| {
        std.log.err("'{s}' can't be undone: {s}", .{ name, @errorName(err) });
        return false;
    };
    timeline.Begin(engine_context);
    return true;
}

fn End(engine_context: *EngineContext, target: Target, name: []const u8, press: ?u32, with: With, failed: bool) void {
    const zone = Tracy.ZoneInit("Histories::End", @src());
    defer zone.Deinit();
    EndOrErr(engine_context, target, name, press, with, failed) catch |err| {
        std.log.err("'{s}' can't be undone, nor what was done before it: {s}", .{ name, @errorName(err) });
        target.mBuffer.DropSteps(engine_context);
        target.mWorld.mTimeline.Stop(engine_context);
    };
}

fn EndOrErr(engine_context: *EngineContext, target: Target, name: []const u8, press: ?u32, with: With, failed: bool) !void {
    const buffer = target.mBuffer;
    const timeline = &target.mWorld.mTimeline;
    defer buffer.mSavedInStep.clearRetainingCapacity();
    //what it deleted goes with it: the UI elements of what is gone wait for the end of the frame otherwise
    try target.mWorld.ProcessDeletes(engine_context);
    if (failed) {
        try timeline.Cancel(engine_context);
        //what it loaded isn't there any more to wait for anything
        return engine_context.mSerializer.ResolveUUIDs();
    }
    const is_changed = try timeline.EndIfChanged(engine_context);
    if (is_changed) try AddStep(engine_context, target, name, press, with);
    for (buffer.mSavedInStep.items) |saved| try buffer.MarkSaved(saved);
}

// the Timeline's newest entry becomes a step, or part of the newest one
fn AddStep(engine_context: *EngineContext, target: Target, name: []const u8, press: ?u32, with: With) !void {
    const buffer = target.mBuffer;
    const timeline = &target.mWorld.mTimeline;

    const newest = timeline.mCount - 1;
    const files = try StepFiles.Of(engine_context.Scratch(), target.mWorld, newest);
    if (with.mFile == null and with.mWindow == null) {
        if (buffer.MergeTarget(name, press)) |step| {
            //the steps' entries are the Timeline's: this one's are the last before the newest
            if (timeline.IsWithin(newest, newest - step.mEntries)) return try buffer.Merge(step, files);
        }
    }
    if (with.mFile) |made| {
        if (made.*) |*written| written.Wrote(engine_context) catch |err| {
            std.log.warn("Undo can't tell if {s} changes after Make Template, so undo will leave it there: {s}", .{ written.mPath, @errorName(err) });
        };
    }
    timeline.DropOldest(engine_context, try buffer.Push(engine_context, name, files, press, if (with.mFile) |made| made.* else null));
    //the step's from here
    if (with.mFile) |made| made.* = null;
    const step = buffer.ToUndo().?;
    step.mRoot = target.mRoot;
    if (with.mWindow) |window| {
        step.mWindow = window.*;
        window.* = null;
    }
    try buffer.HoldWaiting(engine_context, target.mWorld, step);
}

/// Takes back the newest step of `target`'s history. False when there was nothing to undo. The tree of its world has to be
/// built again before anything looks in it (WorldManager.BuildBVH), as after anything that goes over a Timeline
pub fn Undo(engine_context: *EngineContext, target: Target) !bool {
    const buffer = CaughtUp(engine_context, target).mBuffer;
    const step = buffer.ToUndo() orelse return false;
    for (0..step.mEntries) |_| {
        const went = target.mWorld.mTimeline.Back(engine_context);
        std.debug.assert(went);
    }
    buffer.mDone -= 1;
    if (step.mFile) |*file| file.Undo(engine_context);
    try buffer.HoldWaiting(engine_context, target.mWorld, step);
    return true;
}

/// Makes the next undone step of `target`'s history again. False when there was nothing to redo. Its world's tree as in Undo
pub fn Redo(engine_context: *EngineContext, target: Target) !bool {
    const buffer = CaughtUp(engine_context, target).mBuffer;
    const step = buffer.ToRedo() orelse return false;
    if (step.mFile) |*file| file.Redo(engine_context);
    for (0..step.mEntries) |_| {
        const went = target.mWorld.mTimeline.Forward(engine_context);
        std.debug.assert(went);
    }
    buffer.mDone += 1;
    try buffer.HoldWaiting(engine_context, target.mWorld, step);
    return true;
}

/// `object`'s file (its scene's for an entity, the top of its hierarchy's otherwise, see HistoryBuffer) was just saved or
/// opened, so it isn't modified. Does nothing outside the editor. Can't stop the save: a failure is logged
pub fn MarkSaved(engine_context: *EngineContext, object: anytype) void {
    const self = engine_context.mHistories orelse return;
    const target = self.TargetOf(engine_context, object) orelse return;
    const file = FileOf(object) orelse return;
    //opened by an action: it changes the file's version once it is a step
    const marked = if (target.mWorld.mTimeline.mIsOpen) target.mBuffer.mSavedInStep.append(target.mBuffer.mKeep, file) else target.mBuffer.MarkSaved(file);
    marked catch |err| {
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
