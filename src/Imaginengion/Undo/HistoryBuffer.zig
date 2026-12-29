//! One undo history: the steps that can be undone, then the ones that can be redone, in the order they were made. A step is
//! a name and how many entries of its world's Timeline (Core/Timeline.zig) it is, which hold what it changed: all of the
//! Timeline's entries are the steps', in the same order. There is one straight line, as there: a new step after an undo drops
//! the steps that could have been redone. Histories.zig keeps the two together.
//!
//! It also says which files have changes not saved yet. The files are the objects that are saved on their
//! own: a scene (holding its entities), and a player or game context at the top of its hierarchy (holding the ones
//! under it), each by its UUID. Each step has a number of its own and the files it changed (StepFiles.zig), and a file's version is the
//! number of the newest done step that changed it. Saving or opening a file remembers its version then
//! (MarkSaved), and it is modified while its version is something else: after a new step, and after undoing back past
//! the save too. Changes made without a step don't count.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const ResolveReq = @import("../Serializer/Serializer.zig").ResolveReq;
pub const TmplFile = @import("TmplFile.zig");
pub const TmplWindow = @import("TmplWindow.zig");

const HistoryBuffer = @This();

/// How many steps a history keeps to start with. Past it the oldest is dropped
pub const DEFAULT_LIMIT: usize = 50;

/// Which of the templates being edited: an entity's by the scene of its own it is in, a scene, or the player or game context at
/// the top
pub const TmplRoot = union(enum) { Scene: Scene, Player: Player, GameContext: GameContext };

/// One undoable action ("Move Player"). Its name and files belong to the history
pub const Step = struct {
    mName: []const u8,
    /// How many of the Timeline's entries it is: one, or for a drag one for each frame that changed something
    mEntries: usize = 1,
    /// The press of a key or mouse button it was made in (Histories.mPress), null for one that never merges: what is done
    /// next in the same press, with the same name and to the same objects, is part of it (a drag)
    mPress: ?u32 = null,
    /// The template file a Make Template step wrote, which undo parks and redo puts back (TmplFile)
    mFile: ?TmplFile = null,
    /// The template window it opened or closed, and for any other step in the template editing world which template it changed
    mWindow: ?TmplWindow = null,
    mRoot: ?TmplRoot = null,
    /// Its number, a new one each time something is merged into it, for the files' versions
    mID: u64,
    /// The files it changed, each once
    mFiles: std.ArrayList(u64) = .empty,
    /// The references still waiting for what they name to be loaded, of the objects that aren't there on this side of the step
    /// (HoldWaiting)
    mWaiting: std.ArrayList(ResolveReq) = .empty,
};

/// The Keep of whoever owns the history, for the step list and each step's name and files
mKeep: std.mem.Allocator,
mSteps: std.ArrayList(Step) = .empty,
/// How many of mSteps are done: the ones before it can be undone (the newest last), the ones from it on redone
mDone: usize = 0,
/// How many of the Timeline's entries all the steps are together
mEntries: usize = 0,
/// At least 1
mLimit: usize = DEFAULT_LIMIT,
/// The number the next step gets. 0 is no step: the version of a file no step changed
mNextID: u64 = 1,
/// Each file's version from the steps there are no more: the newest of them that changed it
mDropped: std.AutoHashMapUnmanaged(u64, u64) = .empty,
/// Each file's version when it was last saved or opened. One not in it was at 0
mSaved: std.AutoHashMapUnmanaged(u64, u64) = .empty,
/// The files saved or opened by the action being recorded, which are only as they are saved once it is a step
/// (Histories.MarkSaved)
mSavedInStep: std.ArrayList(u64) = .empty,

pub fn Init(keep_allocator: std.mem.Allocator) HistoryBuffer {
    return .{ .mKeep = keep_allocator };
}

pub fn Deinit(self: *HistoryBuffer, engine_context: *EngineContext) void {
    self.Clear(engine_context);
    self.mSteps.deinit(self.mKeep);
    self.mSteps = .empty;
    self.mDropped.deinit(self.mKeep);
    self.mSaved.deinit(self.mKeep);
    self.mSavedInStep.deinit(self.mKeep);
}

/// Drops every step and forgets what was saved: for when what they were about is gone (another project opened)
pub fn Clear(self: *HistoryBuffer, engine_context: *EngineContext) void {
    self.DropSteps(engine_context);
    self.mDropped.clearRetainingCapacity();
    self.mSaved.clearRetainingCapacity();
}

/// Drops every step, for when they can't be gone over any more. What they changed is still there, so the files with changes
/// not saved yet still have them
pub fn DropSteps(self: *HistoryBuffer, engine_context: *EngineContext) void {
    self.DropRedo(engine_context);
    for (self.mSteps.items) |*step| {
        self._KeepVersions(step);
        self._DropStep(engine_context, step);
    }
    self.mSteps.clearRetainingCapacity();
    self.mDone = 0;
}

fn DropRedo(self: *HistoryBuffer, engine_context: *EngineContext) void {
    while (self.mSteps.items.len > self.mDone) {
        var step = self.mSteps.pop().?;
        self._DropStep(engine_context, &step);
    }
}

/// The version of `file` (a UUID, see the top of the file): the number of the newest done step that changed it, 0 if
/// none did
pub fn VersionOf(self: *const HistoryBuffer, file: u64) u64 {
    var i = self.mDone;
    while (i > 0) {
        i -= 1;
        const step = &self.mSteps.items[i];
        if (std.mem.indexOfScalar(u64, step.mFiles.items, file) != null) return step.mID;
    }
    return self.mDropped.get(file) orelse 0;
}

/// `file` was just saved or opened: as it is now is what it is saved as
pub fn MarkSaved(self: *HistoryBuffer, file: u64) !void {
    try self.mSaved.put(self.mKeep, file, self.VersionOf(file));
}

/// Whether `file` has changes from steps since it was last saved or opened, or had them taken back by undo
pub fn IsModified(self: *const HistoryBuffer, file: u64) bool {
    return self.VersionOf(file) != (self.mSaved.get(file) orelse 0);
}

/// Adds a step for the Timeline's newest entry, after the newest done one. The steps that could have been redone are dropped,
/// as the Timeline has dropped their entries, then the oldest step once there are more than mLimit: how many of the Timeline's
/// oldest entries have to go with it is handed back. `file` is the history's from the call on, unless it fails: then the
/// steps are as they were
pub fn Push(self: *HistoryBuffer, engine_context: *EngineContext, name: []const u8, files: []const u64, press: ?u32, file: ?TmplFile) !usize {
    std.debug.assert(self.mLimit >= 1);
    try self.mSteps.ensureUnusedCapacity(self.mKeep, 1);
    const owned_name = try self.mKeep.dupe(u8, name);
    errdefer self.mKeep.free(owned_name);
    var owned_files: std.ArrayList(u64) = .empty;
    try owned_files.appendSlice(self.mKeep, files);

    self.DropRedo(engine_context);
    self.mSteps.appendAssumeCapacity(.{ .mName = owned_name, .mPress = press, .mFile = file, .mID = self._NewID(), .mFiles = owned_files });
    self.mDone = self.mSteps.items.len;
    self.mEntries += 1;

    // every step is done here, so the oldest ones are always undo steps
    var entries: usize = 0;
    while (self.mSteps.items.len > self.mLimit) {
        var oldest = self.mSteps.orderedRemove(0);
        entries += oldest.mEntries;
        self._KeepVersions(&oldest);
        self._DropStep(engine_context, &oldest);
        self.mDone -= 1;
    }
    return entries;
}

/// The newest step, when something called `name` done in `press` could be part of it: it is the last there is, and done
pub fn MergeTarget(self: *HistoryBuffer, name: []const u8, press: ?u32) ?*Step {
    const this_press = press orelse return null;
    if (self.mDone == 0 or self.mDone != self.mSteps.items.len) return null;
    const newest = &self.mSteps.items[self.mDone - 1];
    return if (newest.mPress == this_press and std.mem.eql(u8, newest.mName, name)) newest else null;
}

/// The Timeline's newest entry, which changed `files`, is part of `step` (MergeTarget) instead of a step of its own
pub fn Merge(self: *HistoryBuffer, step: *Step, files: []const u64) !void {
    for (files) |file| {
        if (std.mem.indexOfScalar(u64, step.mFiles.items, file) == null) try step.mFiles.append(self.mKeep, file);
    }
    step.mEntries += 1;
    self.mEntries += 1;
    step.mID = self._NewID();
}

/// The step an undo would take back, null when there is none: for the Edit menu's "Undo Move Player".
/// Good until the next step or Deinit
pub fn ToUndo(self: *const HistoryBuffer) ?*Step {
    if (self.mDone == 0) return null;
    return &self.mSteps.items[self.mDone - 1];
}

/// The step a redo would make again, null when there is none. Good until the next step or Deinit
pub fn ToRedo(self: *const HistoryBuffer) ?*Step {
    if (self.mDone == self.mSteps.items.len) return null;
    return &self.mSteps.items[self.mDone];
}

/// After `step` was done, undone or redone in `world`: the references waiting for something to be loaded go with the objects
/// that have them. An object made after an undo can have the id of one that went, and would be given what that one waited for
pub fn HoldWaiting(self: *HistoryBuffer, engine_context: *EngineContext, world: *const WorldManager, step: *Step) !void {
    const pending = &engine_context.mSerializer.mPendingResolves;
    try pending.ensureUnusedCapacity(engine_context.Keep(), step.mWaiting.items.len);
    try step.mWaiting.ensureUnusedCapacity(self.mKeep, pending.items.len);
    MoveWaiting(&step.mWaiting, pending, world, true);
    MoveWaiting(pending, &step.mWaiting, world, false);
    //what they wait for can have been loaded meanwhile
    engine_context.mSerializer.ResolveUUIDs();
}

// moves the ones of `world`'s objects that are there, or that aren't
fn MoveWaiting(from: *std.ArrayList(ResolveReq), to: *std.ArrayList(ResolveReq), world: *const WorldManager, there: bool) void {
    var i: usize = 0;
    while (i < from.items.len) {
        const requester = from.items[i].Requester;
        if (requester.IsOf(world) and requester.IsActive() == there) to.appendAssumeCapacity(from.swapRemove(i)) else i += 1;
    }
}

fn _NewID(self: *HistoryBuffer) u64 {
    defer self.mNextID += 1;
    return self.mNextID;
}

// a done step is about to go: its files keep their version from it, the steps after it being newer
fn _KeepVersions(self: *HistoryBuffer, step: *const Step) void {
    for (step.mFiles.items) |file| {
        self.mDropped.put(self.mKeep, file, step.mID) catch {
            std.log.warn("Undo lost track of a file's changes, so it may not show as modified when it is", .{});
        };
    }
}

fn _DropStep(self: *HistoryBuffer, engine_context: *EngineContext, step: *Step) void {
    self.mEntries -= step.mEntries;
    step.mFiles.deinit(self.mKeep);
    step.mWaiting.deinit(self.mKeep);
    if (step.mFile) |*file| file.Drop(engine_context, self.mKeep);
    if (step.mWindow) |*window| window.Drop();
    self.mKeep.free(step.mName);
}
