//! Undo's recording (.claude/notes/undo-plan.md, step 2). An editor action runs inside a transaction (RunRecorded), and
//! once it is going to be kept, what it is about to change in one world is copied into the history as one step, just
//! before it commits: each object's touched components as they were (the before copy, read from the ECSs, which are
//! still untouched) and as they will be (the after copy, read through the transaction).
//!
//! What a step keeps of an object (a HistoryBuffer.Row) is only what the save writes (each object type's
//! SerializeList), so tags and other worked-out state never go in: the after-edit hooks catch those up after an undo.
//! A component on only one side was added or taken off. An object the action made has no before copy, and one it
//! deleted no after copy; that one's before copy holds every saved component, to bring it back with, and the objects
//! under it, deleted with it, get a row each. An object with no UUID isn't recorded: rows find their object again by UUID.
//!
//! Two things change right away rather than through the transaction's copies (step 5): links, and script variables (in
//! their script's DLL). The transaction writes down where each child it moves sat (Transaction.mMoved), and each
//! script's variables before their first write (Transaction.mScriptValues). From those:
//!   - a row keeps where its object sits (HistoryBuffer.Place, by UUID) when the action moved, made or deleted it
//!   - a script child has no UUID, so it is kept as part of the object it is on: the row keeps that object's scripts,
//!     each as the save writes it (its file and its variables by name), when the action added or deleted one of them,
//!     edited one's variables, or made or deleted the object
//! Not recorded: UIElementComponent, whose copy would make a live UI element.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Tracy = @import("../Core/Tracy.zig");
const Transaction = @import("../ECS/Transaction.zig");
const Transactions = @import("../ECS/Transactions.zig");
const HistoryECS = @import("HistoryECS.zig");
const HistoryBuffer = @import("HistoryBuffer.zig");
const ObjectKind = HistoryECS.ObjectKind;
const Row = HistoryBuffer.Row;

const UUIDComponent = @import("../ECSComponents/Shared/UUIDComponent.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const ScriptTagComponent = @import("../ECS/Components.zig").ScriptTagComponent;
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");

const Recorder = @This();

mBuffer: *HistoryBuffer,
mWorld: *WorldManager,
mName: []const u8,
/// The press it was made in, for merging (HistoryBuffer.Step.mPress), null for a step that never merges
mPress: ?u32,
/// The template file the action writes (Make Template), taken into the step when it is recorded: set to null then
mFile: ?*?HistoryBuffer.TmplFile = null,

/// Runs `func` with `args` in a transaction (Transactions.RunTransactionKept), kept when `keep(result)` says so, and
/// records what it changes in `world` into `buffer` as one step called `name`, made in `press` (null: never merged).
/// A step that changed nothing there isn't added. Inside a transaction already, nothing is recorded: `func` is part of
/// that one. Recording can't stop the action, so a failure to record is logged and the action kept anyway
pub fn RunRecorded(engine_context: *EngineContext, buffer: *HistoryBuffer, world: *WorldManager, name: []const u8, press: ?u32, comptime func: anytype, args: anytype, comptime keep: anytype) Transactions.ReturnOf(func) {
    var recorder: Recorder = .{ .mBuffer = buffer, .mWorld = world, .mName = name, .mPress = press };
    return engine_context.mTransactions.RunTransactionKept(engine_context, func, args, keep, &recorder);
}

/// RunRecorded for Make Template: the step also gets `file` (TmplFile.Prepare'd for the file `func` writes), which is
/// set to null once the step has it. Still set after: no step was recorded, and it is the caller's to Abandon
pub fn RunRecordedTmpl(engine_context: *EngineContext, buffer: *HistoryBuffer, world: *WorldManager, name: []const u8, file: *?HistoryBuffer.TmplFile, comptime func: anytype, args: anytype, comptime keep: anytype) Transactions.ReturnOf(func) {
    var recorder: Recorder = .{ .mBuffer = buffer, .mWorld = world, .mName = name, .mPress = null, .mFile = file };
    return engine_context.mTransactions.RunTransactionKept(engine_context, func, args, keep, &recorder);
}

/// Transactions.RunTransactionKept's on_keep
pub fn Kept(self: *Recorder, engine_context: *EngineContext, transaction: *Transaction) void {
    const zone = Tracy.ZoneInit("Undo Recorder::Kept", @src());
    defer zone.Deinit();
    self._Record(engine_context, transaction) catch |err| {
        std.log.err("Undo couldn't record '{s}', so it can't be undone: {s}", .{ self.mName, @errorName(err) });
    };
}

/// What the transaction did to one object
const Touched = struct {
    /// The component slots (ComponentInd) it changed, added, tagged or took off, each once
    mSlots: std.ArrayList(usize) = .empty,
    /// The slots it took off and didn't put back after: a held removal still reads as there through the transaction
    mRemoved: std.ArrayList(usize) = .empty,
    mCreated: bool = false,
    mDestroyed: bool = false,
    /// Where it sat before the transaction first moved it, if it did (by id)
    mMoved: ?Transaction.Moved = null,
    /// One of its scripts was added, deleted or had its variables changed
    mScripts: bool = false,

    fn Note(self: *Touched, scratch: std.mem.Allocator, slot: usize) !void {
        if (!self.Has(slot)) try self.mSlots.append(scratch, slot);
    }

    fn Has(self: *const Touched, slot: usize) bool {
        return std.mem.indexOfScalar(usize, self.mSlots.items, slot) != null;
    }

    fn SetRemoved(self: *Touched, scratch: std.mem.Allocator, slot: usize, removed: bool) !void {
        const found = std.mem.indexOfScalar(usize, self.mRemoved.items, slot);
        if (removed and found == null) try self.mRemoved.append(scratch, slot);
        if (!removed) {
            if (found) |index| _ = self.mRemoved.swapRemove(index);
        }
    }

    fn Removed(self: *const Touched, slot: usize) bool {
        return std.mem.indexOfScalar(usize, self.mRemoved.items, slot) != null;
    }
};

/// What the transaction touched of each object type, by object id
const TouchedObjects = std.EnumArray(ObjectKind, std.AutoArrayHashMapUnmanaged(u32, Touched));

fn _Record(self: *Recorder, engine_context: *EngineContext, transaction: *Transaction) !void {
    const scratch = engine_context.Scratch();
    // the file is the step's from here, so it is let go of if the step can't be made
    var file: ?HistoryBuffer.TmplFile = null;
    if (self.mFile) |slot| {
        file = slot.*;
        slot.* = null;
        if (file) |*known| known.Wrote(engine_context) catch |err| {
            std.log.warn("Undo can't tell if {s} changes after Make Template, so undo will leave it there: {s}", .{ known.mPath, @errorName(err) });
        };
    }
    errdefer if (file) |*known| known.Drop(engine_context, self.mBuffer.mKeep);
    var touched = TouchedObjects.initFill(.empty);
    try self._Gather(engine_context, scratch, transaction, &touched);
    const rows = try self._Rows(engine_context, scratch, transaction, &touched);
    const owned = file;
    file = null;
    try self.mBuffer.PushWithFile(engine_context, self.mName, rows, self.mPress, owned);
}

// what the transaction touched of this world: the values it copied, the ops it holds, the objects it made and moved,
// and the scripts whose variables it wrote. A script touched in any way has the object it is on touched in its scripts
fn _Gather(self: *Recorder, engine_context: *EngineContext, scratch: std.mem.Allocator, transaction: *Transaction, touched: *TouchedObjects) !void {
    for (transaction.mEntries.items) |entry| {
        const place = self._Locate(entry.mKey.mArray) orelse continue;
        try (try _Object(scratch, touched, place.mKind, @intCast(entry.mKey.mEntityID))).Note(scratch, place.mSlot);
    }
    for (transaction.mOps.items) |op| {
        const kind = self._KindOf(op.mECS) orelse continue;
        const id: u32 = @intCast(op.mEntityID);
        switch (op.mKind) {
            .Add, .Tag, .Remove => {
                const object = try _Object(scratch, touched, kind, id);
                try object.Note(scratch, op.mComponentInd);
                const removed = op.mKind == .Remove or (op.mKind == .Tag and !op.mOn);
                try object.SetRemoved(scratch, op.mComponentInd, removed);
            },
            .Destroy => switch (kind) {
                inline else => |known| try self._NoteDestroyed(known, scratch, touched, id),
            },
        }
    }
    for (transaction.mCreated.items) |created| {
        const kind = self._KindOf(created.mECS) orelse continue;
        (try _Object(scratch, touched, kind, @intCast(created.mEntityID))).mCreated = true;
    }
    for (transaction.mMoved.items) |moved| {
        const kind = self._KindOf(moved.mECS) orelse continue;
        const object = try _Object(scratch, touched, kind, @intCast(moved.mEntityID));
        if (object.mMoved == null) object.mMoved = moved;
    }
    for (transaction.mScriptValues.items) |values| {
        const kind = self._KindOf(values.mECS) orelse continue;
        _ = try _Object(scratch, touched, kind, @intCast(values.mEntityID));
    }

    // the objects scripts are on, found after, so the maps aren't added to while they are walked
    inline for (comptime std.enums.values(ObjectKind)) |kind| {
        var owners: std.ArrayList(u32) = .empty;
        for (touched.getPtr(kind).keys()) |id| {
            if (engine_context.mTransactions.Peek(transaction, OwnerOfScript, .{ self, kind, id })) |owner| try owners.append(scratch, owner);
        }
        for (owners.items) |owner| (try _Object(scratch, touched, kind, owner)).mScripts = true;
    }
}

// the object script child `id` is on, null if it isn't a script. Read through the transaction: a new script's tag is held
fn OwnerOfScript(self: *Recorder, comptime kind: ObjectKind, id: u32) ?u32 {
    const ecs = self._ECS(kind);
    if (!ecs.IsActiveEntity(id) or !ecs.HasComponent(ScriptTagComponent, id)) return null;
    const child = ecs.GetComponent(@TypeOf(ecs.*).ChildComponent, id) orelse return null;
    return child.mParent;
}

// the object and everything under it, which the destroy takes with it, read as they are before the transaction
fn _NoteDestroyed(self: *Recorder, comptime kind: ObjectKind, scratch: std.mem.Allocator, touched: *TouchedObjects, id: u32) !void {
    const ecs = self._ECS(kind);
    const ECS = @TypeOf(ecs.*);
    if (!ecs.IsActiveEntity(id)) return;
    const object = try _Object(scratch, touched, kind, id);
    if (object.mDestroyed) return;
    object.mDestroyed = true;

    const parent = ecs.GetComponent(ECS.ParentComponent, id) orelse return;
    for ([_]u32{ parent.mFirstEntity, parent.mFirstScript }) |first| {
        if (first == std.math.maxInt(u32)) continue;
        var child = first;
        while (true) {
            const next = ecs.GetComponent(ECS.ChildComponent, child).?.mNext;
            try self._NoteDestroyed(kind, scratch, touched, child);
            // the list is circular
            if (next == first) break;
            child = next;
        }
    }
}

fn _Object(scratch: std.mem.Allocator, touched: *TouchedObjects, kind: ObjectKind, id: u32) !*Touched {
    const entry = try touched.getPtr(kind).getOrPut(scratch, id);
    if (!entry.found_existing) entry.value_ptr.* = .{};
    return entry.value_ptr;
}

// a row for each object touched that has something to keep. The copies are the history's once Push has the rows
fn _Rows(self: *Recorder, engine_context: *EngineContext, scratch: std.mem.Allocator, transaction: *Transaction, touched: *TouchedObjects) ![]const Row {
    var rows: std.ArrayList(Row) = .empty;
    errdefer self.mBuffer.DropCopies(engine_context, rows.items);
    inline for (comptime std.enums.values(ObjectKind)) |kind| {
        var objects = touched.getPtr(kind).iterator();
        while (objects.next()) |object| {
            try rows.ensureUnusedCapacity(scratch, 1);
            const row = try self._MakeRow(engine_context, transaction, touched, kind, object.key_ptr.*, object.value_ptr) orelse continue;
            rows.appendAssumeCapacity(row);
        }
    }
    return rows.items;
}

fn _MakeRow(self: *Recorder, engine_context: *EngineContext, transaction: *Transaction, touched: *TouchedObjects, comptime kind: ObjectKind, id: u32, object: *const Touched) !?Row {
    // made and deleted again in the one action: there is nothing to undo
    if (object.mCreated and object.mDestroyed) return null;
    if (!object.mCreated and !object.mDestroyed and object.mMoved == null and !object.mScripts and !_AnyRecorded(kind, object)) return null;

    const transactions = &engine_context.mTransactions;
    const Read = Reads(kind);
    // one the action made only has its UUID through the transaction
    const uuid = (if (object.mCreated) transactions.Peek(transaction, Read.UUID, .{ self, id }) else Read.UUID(self, id)) orelse return null;

    const history = self.mBuffer.mHistory;
    var row: Row = .{ .mKind = kind, .mUUID = uuid, .mBefore = null, .mAfter = null };
    // the scene an entity is to come back into
    if (kind == .Entity) row.mScene = if (object.mCreated) transactions.Peek(transaction, SceneUUID, .{ self, id }) else SceneUUID(self, id);
    // the files it is in, for what is modified: its scene's, else the one of the object at the top of its hierarchy,
    // which can be another after a move
    if (kind == .Entity) {
        row.mFiles = .{ row.mScene, null };
    } else {
        // a move has happened already (links change right away): where it was is the move's note
        if (!object.mCreated) row.mFiles[0] = if (object.mMoved) |moved|
            (if (moved.mParent) |parent| self._FileOf(kind, @intCast(parent)) else Reads(kind).UUID(self, id))
        else
            self._FileOf(kind, id);
        if (!object.mDestroyed) row.mFiles[1] = transactions.Peek(transaction, _FileOf, .{ self, kind, id });
    }
    errdefer self.mBuffer.DropCopies(engine_context, &.{row});
    if (!object.mCreated) {
        row.mBefore = try history.Create(kind);
        try Read.Copy(self, engine_context, id, row.mBefore.?, object, Side.Before);
    }
    if (!object.mDestroyed) {
        row.mAfter = try history.Create(kind);
        try transactions.Peek(transaction, Read.Copy, .{ self, engine_context, id, row.mAfter.?, object, Side.After });
    }

    // where it sat: before a move (written down by the move) or a delete, and after a move or being made
    if (object.mMoved) |moved| {
        row.mBeforePlace = self._PlaceOf(kind, moved.mParent, moved.mNext);
    } else if (object.mDestroyed) {
        row.mBeforePlace = self._LivePlace(kind, id);
    }
    if ((object.mMoved != null or object.mCreated) and !object.mDestroyed) row.mAfterPlace = transactions.Peek(transaction, _LivePlace, .{ self, kind, id });

    // its scripts, when they changed or the whole object did
    if ((object.mScripts or object.mDestroyed) and !object.mCreated) {
        row.mBeforeScripts = try self._Scripts(kind, transaction, touched, id, .Before);
    }
    if ((object.mScripts or object.mCreated) and !object.mDestroyed) {
        row.mAfterScripts = try transactions.Peek(transaction, _Scripts, .{ self, kind, transaction, touched, id, Side.After });
    }
    return row;
}

// the UUID of the object at the top of object `id`'s hierarchy, whose file holds it
fn _FileOf(self: *Recorder, comptime kind: ObjectKind, id: u32) ?u64 {
    const ecs = self._ECS(kind);
    var top = id;
    while (ecs.GetComponent(@TypeOf(ecs.*).ChildComponent, top)) |child| top = @intCast(child.mParent);
    return Reads(kind).UUID(self, top);
}

// where object `id` sits now: read through the transaction for the side after it. Null if its parent has no UUID, which
// couldn't be found again
fn _LivePlace(self: *Recorder, comptime kind: ObjectKind, id: u32) ?HistoryBuffer.Place {
    const ecs = self._ECS(kind);
    const child = ecs.GetComponent(@TypeOf(ecs.*).ChildComponent, id) orelse return .{ .mParent = null, .mNext = null };
    return self._PlaceOf(kind, child.mParent, if (child.mNext == child.mFirst) null else child.mNext);
}

// a place by ids (Transaction.Moved's) as one by UUIDs. A next sibling with no UUID is passed over for the one after it
fn _PlaceOf(self: *Recorder, comptime kind: ObjectKind, parent: ?u64, next: ?u64) ?HistoryBuffer.Place {
    const ecs = self._ECS(kind);
    const Read = Reads(kind);
    const parent_uuid: ?u64 = if (parent) |parent_id| (Read.UUID(self, @intCast(parent_id)) orelse return null) else null;
    var next_uuid: ?u64 = null;
    var sibling: ?u64 = next;
    while (sibling) |sibling_id| {
        if (Read.UUID(self, @intCast(sibling_id))) |uuid| {
            next_uuid = uuid;
            break;
        }
        const child = ecs.GetComponent(@TypeOf(ecs.*).ChildComponent, @intCast(sibling_id)) orelse break;
        sibling = if (child.mNext == child.mFirst) null else child.mNext;
    }
    return .{ .mParent = parent_uuid, .mNext = next_uuid };
}

// object `id`'s scripts as they are on one side of the step, made with the history's Keep. Before: read with the
// transaction closed, less the scripts it made, with the variables the transaction wrote down for a script it edited.
// After: read through it, less the scripts it deletes. A script with no file is left out: it can't be added again
fn _Scripts(self: *Recorder, comptime kind: ObjectKind, transaction: *Transaction, touched: *TouchedObjects, id: u32, side: Side) anyerror![]const HistoryBuffer.ScriptCopy {
    const ecs = self._ECS(kind);
    const ECS = @TypeOf(ecs.*);
    const keep = self.mBuffer.mKeep;
    var scripts: std.ArrayList(HistoryBuffer.ScriptCopy) = .empty;
    errdefer {
        for (scripts.items) |script| {
            keep.free(script.mPath);
            if (script.mValues) |values| keep.free(values);
        }
        scripts.deinit(keep);
    }

    const parent = ecs.GetComponent(ECS.ParentComponent, id) orelse return try scripts.toOwnedSlice(keep);
    const first = parent.mFirstScript;
    if (first == std.math.maxInt(u32)) return try scripts.toOwnedSlice(keep);
    var script_id = first;
    while (true) {
        const next = ecs.GetComponent(ECS.ChildComponent, script_id).?.mNext;
        const own = touched.getPtr(kind).get(script_id);
        const left_out = if (own) |t| (if (side == .Before) t.mCreated else t.mDestroyed) else false;
        if (!left_out) {
            if (ecs.GetComponent(ScriptComponent, script_id)) |component| {
                if (try self._ScriptCopy(kind, transaction, script_id, component, side)) |copy| {
                    try scripts.append(keep, copy);
                }
            }
        }
        if (next == first) break;
        script_id = next;
    }
    return try scripts.toOwnedSlice(keep);
}

fn _ScriptCopy(self: *Recorder, comptime kind: ObjectKind, transaction: *Transaction, script_id: u32, component: *const ScriptComponent, side: Side) !?HistoryBuffer.ScriptCopy {
    const handle = component.mScriptAssetHandle;
    if (!handle.IsIDValid()) return null;
    const file_data = handle.GetFileMetaData();
    if (file_data.mPathType == .Gen) return null;
    const keep = self.mBuffer.mKeep;
    const path = try keep.dupe(u8, file_data.mRelPath.items);
    errdefer keep.free(path);

    var instance = ScriptValues.InstanceOf(component) orelse {
        // still compiling, or it doesn't compile: the saved values waiting for it
        const waiting = if (component.mWaiting.IsSet()) try keep.dupe(u8, component.mWaiting.mJson.items) else null;
        return .{ .mPath = path, .mPathType = file_data.mPathType, .mValues = waiting };
    };
    // the variables as they were before the action wrote them
    if (side == .Before) {
        const ecs: *anyopaque = @ptrCast(self._ECS(kind));
        for (transaction.mScriptValues.items) |values| {
            if (values.mECS == ecs and values.mEntityID == script_id) instance.mData = @ptrCast(@constCast(values.mBytes.ptr));
        }
    }
    var out: std.Io.Writer.Allocating = .init(keep);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try ScriptValues.Write(component, instance, &jw);
    return .{ .mPath = path, .mPathType = file_data.mPathType, .mValues = try out.toOwnedSlice() };
}

const Side = enum { Before, After };

// reading an object of `kind`, as functions Peek can call
fn Reads(comptime kind: ObjectKind) type {
    return struct {
        fn UUID(self: *Recorder, id: u32) ?u64 {
            const ecs = self._ECS(kind);
            if (!ecs.IsActiveEntity(id)) return null;
            const uuid = ecs.GetComponent(UUIDComponent, id) orelse return null;
            return uuid.ID;
        }

        // copies the object's recorded components that the action touched, or all of them for the side it doesn't exist
        // on the other side of, into history entity `copy`. Before: read with the transaction closed. After: read
        // through it, less what it holds taken off
        fn Copy(self: *Recorder, engine_context: *EngineContext, id: u32, copy: HistoryECS.CopyID, object: *const Touched, side: Side) !void {
            const ecs = self._ECS(kind);
            const ECS = @TypeOf(ecs.*);
            const history = self.mBuffer.mHistory;
            const whole = if (side == .Before) object.mDestroyed else object.mCreated;
            inline for (comptime SerializeList(kind)) |component_type| {
                if (comptime _Recorded(component_type)) {
                    const slot = ECS.ComponentInd(component_type);
                    const taken_off = side == .After and object.Removed(slot);
                    if ((whole or object.Has(slot)) and !taken_off and ecs.HasComponent(component_type, id)) {
                        if (@sizeOf(component_type) == 0) {
                            try history.Put(engine_context, kind, copy, &@as(component_type, .{}));
                        } else {
                            try history.Put(engine_context, kind, copy, ecs.GetComponent(component_type, id).?);
                        }
                    }
                }
            }
        }
    };
}

// the UUID of the scene entity `id` is in, null if it is in none
fn SceneUUID(self: *Recorder, id: u32) ?u64 {
    const in_scene = self._ECS(.Entity).GetComponent(EntityComponents.EntitySceneComponent, id) orelse return null;
    if (!in_scene.mScene.IsActive()) return null;
    return in_scene.mScene.GetUUID();
}

// whether any slot the action touched is one that is recorded
fn _AnyRecorded(comptime kind: ObjectKind, object: *const Touched) bool {
    const ECS = HistoryECS.ECSType(kind);
    inline for (comptime SerializeList(kind)) |component_type| {
        if (comptime _Recorded(component_type)) {
            if (object.Has(ECS.ComponentInd(component_type))) return true;
        }
    }
    return false;
}

// a saved type that is left out: a copy of a UIElementComponent makes a live UI element
fn _Recorded(comptime component_type: type) bool {
    return component_type != EntityComponents.UIElementComponent;
}

fn SerializeList(comptime kind: ObjectKind) []const type {
    return switch (kind) {
        .Entity => &EntityComponents.SerializeList,
        .Scene => &SceneComponents.SerializeList,
        .Player => &PlayerComponents.SerializeList,
        .GameContext => &GameContextComponents.SerializeList,
    };
}

// the world's ECS for objects of `kind`
fn _ECS(self: *Recorder, comptime kind: ObjectKind) *WorldECSType(kind) {
    return &@field(self.mWorld, switch (kind) {
        .Entity => "mEManager",
        .Scene => "mSManager",
        .Player => "mPManager",
        .GameContext => "mGCManager",
    }).mECSManager;
}

fn WorldECSType(comptime kind: ObjectKind) type {
    return switch (kind) {
        .Entity => @FieldType(WorldManager, "mEManager").ECSManagerT,
        .Scene => @FieldType(WorldManager, "mSManager").ECSManagerT,
        .Player => @FieldType(WorldManager, "mPManager").ECSManagerT,
        .GameContext => @FieldType(WorldManager, "mGCManager").ECSManagerT,
    };
}

// the object type and slot of a component array in this world's four ECSs, null for any other array
fn _Locate(self: *Recorder, array: *anyopaque) ?struct { mKind: ObjectKind, mSlot: usize } {
    inline for (comptime std.enums.values(ObjectKind)) |kind| {
        for (self._ECS(kind).mComponentManager.mComponentsArrays.items, 0..) |component_array, slot| {
            if (component_array.mPtr == array) return .{ .mKind = kind, .mSlot = slot };
        }
    }
    return null;
}

// which of this world's four ECSs `ecs` is, null for any other
fn _KindOf(self: *Recorder, ecs: *anyopaque) ?ObjectKind {
    inline for (comptime std.enums.values(ObjectKind)) |kind| {
        if (@as(*anyopaque, @ptrCast(self._ECS(kind))) == ecs) return kind;
    }
    return null;
}
