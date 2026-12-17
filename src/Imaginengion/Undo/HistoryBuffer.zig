//! One undo history (.claude/notes/undo-plan.md): the steps that can be undone, then the ones that can be redone, in
//! the order they were made. The main editor has one and each template edit window has its own, all of them keeping
//! their copies in the one HistoryECS. There is one timeline: a new step after an undo drops the steps that could have
//! been redone.
//!
//! It also says which files have changes not saved yet (step 7). The files are the objects that are saved on their
//! own: a scene (holding its entities), and a player or game context at the top of its hierarchy (holding the ones
//! under it), each by its UUID. Each step has a number of its own and the files it changed, and a file's version is the
//! number of the newest done step that changed it. Saving or opening a file remembers its version then
//! (MarkSaved), and it is modified while its version is something else: after a new step, and after undoing back past
//! the save too. Changes made without a step (the ones not recorded) don't count.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const HistoryECS = @import("HistoryECS.zig");
const PathType = @import("../ECSManagers/AManager.zig").PathType;
pub const TmplFile = @import("TmplFile.zig");

const HistoryBuffer = @This();

/// How many steps a history keeps to start with. Past it the oldest is dropped
pub const DEFAULT_LIMIT: usize = 50;

/// One object a step changed, found again by its UUID: its id can change, a deleted entity comes back with a new one
pub const Row = struct {
    mKind: HistoryECS.ObjectKind,
    mUUID: u64,
    /// Copies of the components the step touched, as they were before it. Null for an object the step made.
    /// A component on only one side was added or taken off by the step
    mBefore: ?HistoryECS.CopyID,
    /// The same as they are after it. Null for an object the step deleted
    mAfter: ?HistoryECS.CopyID,
    /// For an entity, the UUID of the scene it is in, to bring it back into. Null for every other object type
    mScene: ?u64 = null,
    /// The files that hold it before the step and after it (see the top of the file), by UUID: an entity's scene, or
    /// the object at the top of its hierarchy. Both null: the file is its scene's for an entity, its own otherwise
    mFiles: [2]?u64 = .{ null, null },
    /// Where it sat before the step and after it, for one the step moved, made or deleted. Null when that isn't kept
    mBeforePlace: ?Place = null,
    mAfterPlace: ?Place = null,
    /// Its scripts before the step and after it, in order, for one whose scripts the step changed (one added or
    /// deleted, a variable edited), or that it made or deleted. Null when they aren't kept. The history's
    mBeforeScripts: ?[]const ScriptCopy = null,
    mAfterScripts: ?[]const ScriptCopy = null,
};

/// Where an object sits in its hierarchy, by UUID: under its parent (null at the top), just before a sibling (null for
/// the end of its parent's children)
pub const Place = struct {
    mParent: ?u64,
    mNext: ?u64,
};

/// One script on an object, as the save writes it: its file, and its variables by name (ScriptValues.Write) as JSON,
/// null for a script that never loaded. The history's
pub const ScriptCopy = struct {
    mPath: []const u8,
    mPathType: PathType,
    mValues: ?[]const u8,
};

/// One undoable action ("Move Player"). Its name and rows belong to the history
pub const Step = struct {
    mName: []const u8,
    mRows: []Row,
    /// The press of a key or mouse button it was made in (Histories.mPress), null for one that never merges: the next
    /// step of the same press, with the same name and objects, is merged into it (a drag)
    mPress: ?u32 = null,
    /// The template file a Make Template step wrote, which undo parks and redo puts back (TmplFile)
    mFile: ?TmplFile = null,
    /// Its number, a new one each time it changes (merging), for the files' versions
    mID: u64 = 0,
    /// The files it changed (Row.mFiles), each once. The history's
    mFiles: std.ArrayList(u64) = .empty,
};

mHistory: *HistoryECS,
/// The Keep of whoever owns the history, for the step list and each step's name and rows
mKeep: std.mem.Allocator,
mSteps: std.ArrayList(Step) = .empty,
/// How many of mSteps are done: the ones before it can be undone (the newest last), the ones from it on redone
mDone: usize = 0,
/// At least 1
mLimit: usize = DEFAULT_LIMIT,
/// The number the next step gets. 0 is no step: the version of a file no step changed
mNextID: u64 = 1,
/// Each file's version from the steps dropped off the old end: the newest of them that changed it
mDropped: std.AutoHashMapUnmanaged(u64, u64) = .empty,
/// Each file's version when it was last saved or opened. One not in it was at 0
mSaved: std.AutoHashMapUnmanaged(u64, u64) = .empty,

pub fn Init(history: *HistoryECS, keep_allocator: std.mem.Allocator) HistoryBuffer {
    return .{ .mHistory = history, .mKeep = keep_allocator };
}

pub fn Deinit(self: *HistoryBuffer, engine_context: *EngineContext) void {
    self.Clear(engine_context);
    self.mSteps.deinit(self.mKeep);
    self.mSteps = .empty;
    self.mDropped.deinit(self.mKeep);
    self.mSaved.deinit(self.mKeep);
}

/// Drops every step, their copies in the HistoryECS with them: for when what they were about is gone (another project
/// opened)
pub fn Clear(self: *HistoryBuffer, engine_context: *EngineContext) void {
    for (self.mSteps.items) |step| self._DropStep(engine_context, step);
    self.mSteps.clearRetainingCapacity();
    self.mDone = 0;
    self.mDropped.clearRetainingCapacity();
    self.mSaved.clearRetainingCapacity();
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

/// Adds a step after the newest done one. The steps that could have been redone are dropped first, then the oldest
/// step once there are more than mLimit. The rows' copies belong to this history from the call on, even when it fails.
/// A step with no rows changed nothing, so it isn't added and the redo steps stay.
/// A step made in the same press as the newest step (`press`, see Step.mPress), with the same name and objects, and
/// touching nothing that one didn't, is merged into it instead: its before copies stay, the new after copies replace
/// its own. So a drag is one step however many frames it changed something in
pub fn Push(self: *HistoryBuffer, engine_context: *EngineContext, name: []const u8, rows: []const Row, press: ?u32) !void {
    return self.PushWithFile(engine_context, name, rows, press, null);
}

/// Push, for a step that also wrote a template file (Make Template): the file is the history's from the call on, like
/// the rows' copies, and the step is added even with no rows. Never merged
pub fn PushWithFile(self: *HistoryBuffer, engine_context: *EngineContext, name: []const u8, rows: []const Row, press: ?u32, file: ?TmplFile) !void {
    std.debug.assert(self.mLimit >= 1);
    if (rows.len == 0 and file == null) return;
    if (file == null) {
        if (self._MergeTarget(name, rows, press)) |into| {
            self._AddFiles(&into.mFiles, rows) catch |err| {
                self.DropCopies(engine_context, rows);
                return err;
            };
            into.mID = self.mNextID;
            self.mNextID += 1;
            return self._Merge(engine_context, into, rows);
        }
    }

    var step = self._MakeStep(name, rows, self.mNextID) catch |err| {
        self.DropCopies(engine_context, rows);
        if (file) |known| {
            var dropped = known;
            dropped.Drop(engine_context, self.mKeep);
        }
        return err;
    };
    self.mNextID += 1;
    step.mPress = press;
    step.mFile = file;
    errdefer self._DropStep(engine_context, step);
    // made room for before anything is dropped, so a failed push leaves the redo steps as they were
    try self.mSteps.ensureUnusedCapacity(self.mKeep, 1);

    while (self.mSteps.items.len > self.mDone) self._DropStep(engine_context, self.mSteps.pop().?);
    self.mSteps.appendAssumeCapacity(step);
    self.mDone = self.mSteps.items.len;

    // every step is done here, so the oldest ones are always undo steps
    while (self.mSteps.items.len > self.mLimit) {
        const oldest = self.mSteps.orderedRemove(0);
        // its files keep their version from it, the steps after them being newer
        for (oldest.mFiles.items) |dropped_file| {
            self.mDropped.put(self.mKeep, dropped_file, oldest.mID) catch {
                std.log.warn("Undo lost track of a file's changes, so it may show as modified when it isn't", .{});
            };
        }
        self._DropStep(engine_context, oldest);
        self.mDone -= 1;
    }
}

/// The step an undo would take back, null when there is none: for the Edit menu's "Undo Move Player".
/// Good until the next Push or Deinit
pub fn ToUndo(self: *const HistoryBuffer) ?*const Step {
    if (self.mDone == 0) return null;
    return &self.mSteps.items[self.mDone - 1];
}

/// The step a redo would make again, null when there is none. Good until the next Push or Deinit
pub fn ToRedo(self: *const HistoryBuffer) ?*const Step {
    if (self.mDone == self.mSteps.items.len) return null;
    return &self.mSteps.items[self.mDone];
}

/// Moves back over the newest done step and hands it back, for its befores to be put on its objects. Null when there
/// is nothing to undo
pub fn Undo(self: *HistoryBuffer) ?*Step {
    if (self.mDone == 0) return null;
    self.mDone -= 1;
    return &self.mSteps.items[self.mDone];
}

/// Moves forward over the next step and hands it back, for its afters to be put on its objects. Null when there is
/// nothing to redo
pub fn Redo(self: *HistoryBuffer) ?*Step {
    if (self.mDone == self.mSteps.items.len) return null;
    self.mDone += 1;
    return &self.mSteps.items[self.mDone - 1];
}

// the newest step, when `rows` made in `press` merge into it: it is the last step and done (nothing to redo after it),
// made in the same press, with the same name, and each row is of an object it has a row for, copying nothing that row
// doesn't
fn _MergeTarget(self: *HistoryBuffer, name: []const u8, rows: []const Row, press: ?u32) ?*Step {
    const this_press = press orelse return null;
    if (self.mDone == 0 or self.mDone != self.mSteps.items.len) return null;
    const top = &self.mSteps.items[self.mDone - 1];
    if (top.mPress != this_press or !std.mem.eql(u8, top.mName, name)) return null;
    for (rows) |row| {
        const old = _RowOf(top.mRows, row) orelse return null;
        // an object made or deleted part way through is a different action
        if ((old.mBefore == null) != (row.mBefore == null) or (old.mAfter == null) != (row.mAfter == null)) return null;
        // nor one that moves it or changes its scripts where the first didn't, or the other way round
        if ((old.mBeforePlace == null) != (row.mBeforePlace == null) or (old.mBeforeScripts == null) != (row.mBeforeScripts == null)) return null;
        if (!self.mHistory.Covers(row.mKind, .{ old.mBefore, old.mAfter }, .{ row.mBefore, row.mAfter })) return null;
    }
    return top;
}

// `rows`' after copies in place of `into`'s, their before copies dropped: `into` now goes from its own before to their after
fn _Merge(self: *HistoryBuffer, engine_context: *EngineContext, into: *Step, rows: []const Row) void {
    for (rows) |row| {
        const old = _RowOf(into.mRows, row).?;
        const dropped: Row = .{
            .mKind = row.mKind,
            .mUUID = row.mUUID,
            .mBefore = row.mBefore,
            .mAfter = old.mAfter,
            .mBeforeScripts = row.mBeforeScripts,
            .mAfterScripts = old.mAfterScripts,
        };
        old.mAfter = row.mAfter;
        old.mFiles[1] = row.mFiles[1];
        old.mAfterPlace = row.mAfterPlace;
        old.mAfterScripts = row.mAfterScripts;
        self.DropCopies(engine_context, &.{dropped});
    }
}

fn _RowOf(rows: []Row, of: Row) ?*Row {
    for (rows) |*row| {
        if (row.mKind == of.mKind and row.mUUID == of.mUUID) return row;
    }
    return null;
}

fn _MakeStep(self: *HistoryBuffer, name: []const u8, rows: []const Row, id: u64) !Step {
    var files: std.ArrayList(u64) = .empty;
    errdefer files.deinit(self.mKeep);
    try self._AddFiles(&files, rows);
    const owned_name = try self.mKeep.dupe(u8, name);
    errdefer self.mKeep.free(owned_name);
    return .{ .mName = owned_name, .mRows = try self.mKeep.dupe(Row, rows), .mID = id, .mFiles = files };
}

// the files `rows` changed that aren't in `files` yet
fn _AddFiles(self: *HistoryBuffer, files: *std.ArrayList(u64), rows: []const Row) !void {
    for (rows) |row| {
        var row_files = row.mFiles;
        if (row_files[0] == null and row_files[1] == null) row_files[0] = if (row.mKind == .Entity) row.mScene else row.mUUID;
        for (row_files) |maybe_file| {
            const known = maybe_file orelse continue;
            if (std.mem.indexOfScalar(u64, files.items, known) == null) try files.append(self.mKeep, known);
        }
    }
}

fn _DropStep(self: *HistoryBuffer, engine_context: *EngineContext, step: Step) void {
    var files = step.mFiles;
    files.deinit(self.mKeep);
    if (step.mFile) |known| {
        var file = known;
        file.Drop(engine_context, self.mKeep);
    }
    self.DropCopies(engine_context, step.mRows);
    self.mKeep.free(step.mRows);
    self.mKeep.free(step.mName);
}

/// Destroys the rows' copies in the HistoryECS, and frees their scripts: for rows that never made it into a step. Can't
/// fail outright, so a copy that can't be destroyed is logged and the rest still are
pub fn DropCopies(self: *HistoryBuffer, engine_context: *EngineContext, rows: []const Row) void {
    for (rows) |row| {
        self.FreeScripts(row.mBeforeScripts);
        self.FreeScripts(row.mAfterScripts);
        for ([_]?HistoryECS.CopyID{ row.mBefore, row.mAfter }) |maybe_copy| {
            const copy = maybe_copy orelse continue;
            self.mHistory.Destroy(engine_context, row.mKind, copy) catch |err| {
                std.log.err("An undo step's copy could not be destroyed: {s}", .{@errorName(err)});
            };
        }
    }
}

/// Frees a list of script copies made with this history's Keep (mKeep)
pub fn FreeScripts(self: *HistoryBuffer, maybe_scripts: ?[]const ScriptCopy) void {
    const scripts = maybe_scripts orelse return;
    for (scripts) |script| {
        self.mKeep.free(script.mPath);
        if (script.mValues) |values| self.mKeep.free(values);
    }
    self.mKeep.free(scripts);
}
