//! One ECS's part of a world's Timeline (Core/Timeline.zig): what its objects were before each entry changed them. An object an
//! entry touches has a row in it, and a grave: an object in an ECS of the same kind that nothing else knows, the graveyard,
//! holding what the entry changed as it was on the other side of it. While the world is past the entry that is before it, and
//! once gone back over, after.
//!
//!   - A value is kept at the first write to it (Take, which the component arrays call through their mRecorder): copied for code
//!     about to write in place (ECSManager.GetComponentMut), or taken over from code that puts another in its place (a
//!     transaction's commit, ResetComponent)
//!   - A component put on is only noted, one taken off moves to the grave whole (ComponentManager.mRecorder). A deleted object
//!     is all of its components taken off. Parents and siblings are components too, so moving an object comes back with them
//!   - Which ids were made and destroyed is noted in order. Taken back in reverse, every id comes back the same, generation and
//!     all, and what is made after gets the ids it would have had (SparseSet.UndoAdd, UndoRemove)
//!
//! Going back swaps the entry's side with the world's, so the same entry goes forward again, any number of times.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const InternalComponentArray = @import("InternalComponentArray.zig");
const BuiltinComponentCount = @import("Components.zig").BuiltinComponentCount;

/// Whether a Timeline goes back over `component_type`'s values: not a tag's, which has none, nor a type's that says so
/// (InTimeline). One of those still goes and comes back whole when it is taken off, or its object deleted
pub fn Records(comptime component_type: type) bool {
    if (@sizeOf(component_type) == 0) return false;
    return !@hasDecl(component_type, "InTimeline") or component_type.InTimeline;
}

pub fn ECSTimeline(comptime ECS: type) type {
    const entity_t = ECS.EntityT;
    //the tags the ECS puts on itself never change on an object, and the skip field goes with its id
    const recorded_types = [_]type{ ECS.ParentComponent, ECS.ChildComponent } ++ ECS.ComponentTypes[0..ECS.ComponentTypes.len].*;
    const COMPONENT_COUNT = ECS.ComponentTypes.len + BuiltinComponentCount;
    return struct {
        const Self = @This();

        const ComponentSet = std.StaticBitSet(COMPONENT_COUNT);

        /// The tags that only ask for something to be worked out again
        const WORKED_OUT = blk: {
            var set: ComponentSet = .empty;
            for (ECS.ComponentTypes) |component_type| {
                if (@hasDecl(component_type, "WorkedOut")) set.set(ECS.ComponentInd(component_type));
            }
            break :blk set;
        };

        /// An object an entry touched, and its grave
        pub const Row = struct {
            mEntity: entity_t,
            mGrave: entity_t,
            /// The components the entry changed, put on or took off. One neither here nor there on the grave was put on by it.
            /// Only for an object that is there on both sides: one made or deleted has all of its components go with it
            mTouched: ComponentSet = .empty,
            /// Whether the object is there before the entry, and after
            mBefore: bool,
            mAfter: bool = true,
        };

        /// An id given out, or freed
        const IDChange = struct { mID: entity_t, mMade: bool };

        const Entry = struct { mRows: []const Row, mIDs: []const IDChange };

        pub const empty: Self = .{};

        /// The ECS it records, null while it doesn't
        mECS: ?*ECS = null,
        mGraves: ECS = .empty,
        /// Oldest first
        mEntries: std.ArrayList(Entry) = .empty,
        /// The rows of the entry being recorded, where each object's is among them, and the ids it changed, in order
        mRows: std.ArrayList(Row) = .empty,
        mRowOf: std.AutoHashMapUnmanaged(entity_t, usize) = .empty,
        mIDs: std.ArrayList(IDChange) = .empty,
        /// While an entry is being recorded: the context it was begun with, which GetComponentMut has none of its own of
        mEngineContext: ?*EngineContext = null,
        /// Something was made or deleted while no entry was being recorded: the ids of the entries there are don't line up any
        /// more, so they can't be gone back over (Timeline.DropCutOff)
        mIsCutOff: bool = false,

        /// Starts recording `ecs`. This has to stay where it is until Stop. The graveyard's memory is taken from
        /// `keep_allocator`, but what a component owns stays its array's in `ecs`, which it can go back into any time
        pub fn Start(self: *Self, ecs: *ECS, keep_allocator: std.mem.Allocator) !void {
            std.debug.assert(self.mECS == null);
            try self.mGraves.Init(keep_allocator);
            self.mECS = ecs;
            inline for (recorded_types) |component_type| {
                const array = ArrayOf(ecs, component_type);
                ArrayOf(&self.mGraves, component_type).mValueKeep = array.mValueKeep;
                if (comptime Records(component_type)) {
                    std.debug.assert(array.mRecorder == null);
                    array.mRecorder = .{ .mCtx = self, .mTake = TakeFn(component_type) };
                }
            }
            ecs.mComponentManager.mRecorder = .{ .mCtx = self, .mMade = OnMade, .mDestroyed = OnDestroyed, .mAdded = OnAdded, .mTakeOff = OnTakeOff };
        }

        /// Stops recording and forgets every entry
        pub fn Stop(self: *Self, engine_context: *EngineContext) void {
            const ecs = self.mECS orelse return;
            ecs.mComponentManager.mRecorder = null;
            inline for (recorded_types) |component_type| {
                if (comptime Records(component_type)) ArrayOf(ecs, component_type).mRecorder = null;
            }
            const keep_allocator = self.mGraves.Keep();
            for (self.mEntries.items) |entry| {
                keep_allocator.free(entry.mRows);
                keep_allocator.free(entry.mIDs);
            }
            self.mEntries.deinit(keep_allocator);
            self.mRows.deinit(keep_allocator);
            self.mRowOf.deinit(keep_allocator);
            self.mIDs.deinit(keep_allocator);
            self.mGraves.Deinit(engine_context);
            self.* = .empty;
        }

        pub fn Begin(self: *Self, engine_context: *EngineContext) void {
            std.debug.assert(self.mEngineContext == null and self.mRows.items.len == 0 and self.mIDs.items.len == 0);
            self.mEngineContext = engine_context;
        }

        /// Ends the entry. What is as it was after all is dropped from it: a value handed out to be changed, a tag put on and
        /// taken off again, an object made and deleted
        pub fn End(self: *Self, engine_context: *EngineContext) !void {
            self.mEngineContext = null;
            const live = &self.mECS.?.mComponentManager;
            const keep_allocator = self.mGraves.Keep();
            var kept: usize = 0;
            for (self.mRows.items) |*row| {
                row.mAfter = live.IsActiveEntity(row.mEntity);
                if (row.mBefore and row.mAfter) self._DropUnchanged(engine_context, row);
                const is_changed = if (row.mBefore and row.mAfter) row.mTouched.count() > 0 else row.mBefore != row.mAfter;
                if (!is_changed) {
                    self.mGraves.mComponentManager.DestroyEntity(engine_context, row.mGrave);
                    continue;
                }
                self.mRows.items[kept] = row.*;
                kept += 1;
            }
            const rows = try keep_allocator.dupe(Row, self.mRows.items[0..kept]);
            errdefer keep_allocator.free(rows);
            const ids = try keep_allocator.dupe(IDChange, self.mIDs.items);
            errdefer keep_allocator.free(ids);
            try self.mEntries.append(keep_allocator, .{ .mRows = rows, .mIDs = ids });
            self.mRows.clearRetainingCapacity();
            self.mRowOf.clearRetainingCapacity();
            self.mIDs.clearRetainingCapacity();
        }

        /// Swaps entry `index`'s side with the world's: puts the ECS as it was before it (`back`), or after it. Out of memory
        /// panics, as half of it can't be left
        pub fn Swap(self: *Self, engine_context: *EngineContext, index: usize, back: bool) void {
            self._Swap(engine_context, self.mEntries.items[index], back) catch |err| std.debug.panic("Going over a Timeline's entry: {s}", .{@errorName(err)});
        }

        fn _Swap(self: *Self, engine_context: *EngineContext, entry: Entry, back: bool) !void {
            const live = &self.mECS.?.mComponentManager;
            const graves = &self.mGraves.mComponentManager;
            //what won't be there leaves its id first, so that it can go
            for (entry.mRows) |row| {
                const is_there = if (back) row.mAfter else row.mBefore;
                const will_be = if (back) row.mBefore else row.mAfter;
                std.debug.assert(live.IsActiveEntity(row.mEntity) == is_there);
                if (!is_there) continue;
                if (!will_be) {
                    try live.MoveAllComponents(engine_context, row.mEntity, graves, row.mGrave, .Swapped);
                    continue;
                }
                var touched = row.mTouched.iterator(.{});
                while (touched.next()) |ind| {
                    const has = live.HasComponentInd(ind, row.mEntity);
                    const had = graves.HasComponentInd(ind, row.mGrave);
                    if (has and had) {
                        live.SwapComponent(ind, row.mEntity, graves, row.mGrave);
                    } else if (has) {
                        try live.MoveComponent(engine_context, ind, row.mEntity, graves, row.mGrave, .Swapped);
                    } else if (had) try graves.MoveComponent(engine_context, ind, row.mGrave, live, row.mEntity, .Swapped);
                }
            }

            if (back) {
                var i = entry.mIDs.len;
                while (i > 0) {
                    i -= 1;
                    const change = entry.mIDs[i];
                    if (change.mMade) live.UnmakeEntity(change.mID) else live.UndestroyEntity(change.mID);
                }
            } else for (entry.mIDs) |change| {
                if (change.mMade) live.RemakeEntity(change.mID) else live.RedestroyEntity(change.mID);
            }

            for (entry.mRows) |row| {
                const was_there = if (back) row.mAfter else row.mBefore;
                if (!was_there) try graves.MoveAllComponents(engine_context, row.mGrave, live, row.mEntity, .Swapped);
            }
        }

        /// Forgets entries `from` up to `to`, freeing what is in their graves
        pub fn Drop(self: *Self, engine_context: *EngineContext, from: usize, to: usize) void {
            const keep_allocator = self.mGraves.Keep();
            for (self.mEntries.items[from..to]) |entry| {
                for (entry.mRows) |row| self._DropGrave(engine_context, row.mGrave);
                keep_allocator.free(entry.mRows);
                keep_allocator.free(entry.mIDs);
            }
            self.mEntries.replaceRangeAssumeCapacity(from, to - from, &.{});
        }

        // a component in it that says what it names in the world (ForgetWorld) no longer does
        fn _DropGrave(self: *Self, engine_context: *EngineContext, grave: entity_t) void {
            const graves = &self.mGraves.mComponentManager;
            inline for (ECS.ComponentTypes) |component_type| {
                if (@hasDecl(component_type, "ForgetWorld")) {
                    if (graves.HasComponentInd(ECS.ComponentInd(component_type), grave)) graves.GetComponent(component_type, grave).?.ForgetWorld();
                }
            }
            graves.DestroyEntity(engine_context, grave);
        }

        /// The objects entry `index` changed, made or deleted
        pub fn RowsOf(self: *const Self, index: usize) []const Row {
            return self.mEntries.items[index].mRows;
        }

        /// Whether entry `index` made, deleted or changed anything, other than putting on or taking off a tag that asks for
        /// something to be worked out again (WorkedOut)
        pub fn IsChangedIn(self: *const Self, index: usize) bool {
            for (self.RowsOf(index)) |row| {
                if (!row.mBefore or !row.mAfter) return true;
                var touched = row.mTouched.iterator(.{});
                while (touched.next()) |ind| if (!WORKED_OUT.isSet(ind)) return true;
            }
            return false;
        }

        /// Whether entry `index` only changed values of what entry `of` did too: what is done in one goes on in the other
        pub fn IsWithin(self: *const Self, index: usize, of: usize) bool {
            for (self.RowsOf(index)) |row| {
                if (!row.mBefore or !row.mAfter) return false;
                const touched = row.mTouched.differenceWith(WORKED_OUT);
                if (touched.count() == 0) continue;
                for (self.RowsOf(of)) |other| {
                    if (other.mEntity != row.mEntity) continue;
                    if (!other.mBefore or !other.mAfter or !touched.subsetOf(other.mTouched)) return false;
                    break;
                } else return false;
            }
            return true;
        }

        /// The value `row`'s grave holds of `component_type`: the one the object has on the other side of the entry
        pub fn OtherSideOf(self: *Self, comptime component_type: type, row: Row) ?*const component_type {
            return self.mGraves.mComponentManager.GetComponent(component_type, row.mGrave);
        }

        // takes what didn't change off an object that is there on both sides
        fn _DropUnchanged(self: *Self, engine_context: *EngineContext, row: *Row) void {
            const live = &self.mECS.?.mComponentManager;
            const graves = &self.mGraves.mComponentManager;
            var touched = row.mTouched.iterator(.{});
            while (touched.next()) |ind| {
                const has = live.HasComponentInd(ind, row.mEntity);
                const had = graves.HasComponentInd(ind, row.mGrave);
                if (has != had) continue;
                if (has) {
                    if (!live.IsTag(ind) and !self._IsSameAt(ind, row.*)) continue;
                    graves.RemoveComponent(engine_context, row.mGrave, ind);
                }
                row.mTouched.unset(ind);
            }
        }

        fn _IsSameAt(self: *Self, component_ind: usize, row: Row) bool {
            inline for (recorded_types) |component_type| {
                if (comptime Records(component_type)) {
                    if (component_ind == ECS.ComponentInd(component_type)) {
                        const component: *const component_type = self.mECS.?.mComponentManager.GetComponent(component_type, row.mEntity).?;
                        return Same(component, self.mGraves.mComponentManager.GetComponent(component_type, row.mGrave).?);
                    }
                }
            }
            //one whose value isn't gone back over: taken off and put on again
            return false;
        }

        //----------------told by the ECS----------------
        //failing is out of memory, which panics as it does for a transaction's copies

        fn OnMade(ctx: *anyopaque, entity_id: entity_t) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (self.mEngineContext == null) {
                self.mIsCutOff = true;
                return;
            }
            self._NoteID(entity_id, true);
            _ = self._RowFor(entity_id, false);
        }

        fn OnDestroyed(ctx: *anyopaque, entity_id: entity_t) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (self.mEngineContext == null) {
                self.mIsCutOff = true;
                return;
            }
            self._NoteID(entity_id, false);
            _ = self._RowFor(entity_id, true);
        }

        fn OnAdded(ctx: *anyopaque, entity_id: entity_t, component_ind: usize) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (self.mEngineContext == null) return;
            const row = self._RowFor(entity_id, true);
            if (row.mBefore) row.mTouched.set(component_ind);
        }

        fn OnTakeOff(ctx: *anyopaque, engine_context: *EngineContext, entity_id: entity_t, component_ind: usize) bool {
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (self.mEngineContext == null) return false;
            const row = self._RowFor(entity_id, true);
            //made in this entry, or touched before: what it was before the entry is kept already
            if (!row.mBefore or row.mTouched.isSet(component_ind)) return false;
            row.mTouched.set(component_ind);
            const graves = &self.mGraves.mComponentManager;
            self.mECS.?.mComponentManager.MoveComponent(engine_context, component_ind, entity_id, graves, row.mGrave, .TakenOff) catch |err| OutOfMemory(err);
            return true;
        }

        // an array's mTake for `component_type`: see InternalComponentArray.Recorder
        fn TakeFn(comptime component_type: type) *const fn (*anyopaque, entity_t, *component_type, InternalComponentArray.TakeHow) bool {
            return &struct {
                fn Take(ctx: *anyopaque, entity_id: entity_t, component: *component_type, how: InternalComponentArray.TakeHow) bool {
                    const self: *Self = @ptrCast(@alignCast(ctx));
                    const engine_context = self.mEngineContext orelse return false;
                    engine_context.mTransactions.CheckMainThread("Changing a component in place");
                    return self._Take(engine_context, component_type, entity_id, component, how) catch |err| OutOfMemory(err);
                }
            }.Take;
        }

        fn _Take(self: *Self, engine_context: *EngineContext, comptime component_type: type, entity_id: entity_t, component: *component_type, how: InternalComponentArray.TakeHow) !bool {
            const component_ind = ECS.ComponentInd(component_type);
            const row = self._RowFor(entity_id, true);
            if (!row.mBefore or row.mTouched.isSet(component_ind)) return false;

            const old = switch (how) {
                .Move => component.*,
                .Copy => try ArrayOf(self.mECS.?, component_type).CopyExact(engine_context, component),
            };
            //a copy that leaves something out would lose it by going back: the type needs a CloneExact
            if (std.debug.runtime_safety and how == .Copy and !Same(@as(*const component_type, component), &old)) {
                std.debug.panic("A copy of {s} isn't all of it, so the Timeline can't go back to it. Give it a CloneExact", .{@typeName(component_type)});
            }
            _ = try self.mGraves.mComponentManager.AddComponent(row.mGrave, old);
            row.mTouched.set(component_ind);
            return true;
        }

        // the entity's row in the entry being recorded, made now if it hasn't been touched yet. Good until the next one is
        fn _RowFor(self: *Self, entity_id: entity_t, was_there: bool) *Row {
            const keep_allocator = self.mGraves.Keep();
            const row = self.mRowOf.getOrPut(keep_allocator, entity_id) catch |err| OutOfMemory(err);
            if (!row.found_existing) {
                row.value_ptr.* = self.mRows.items.len;
                const grave = self.mGraves.mComponentManager.ReuseFreeEntity() orelse blk: {
                    const next_id = self.mGraves.mNextID;
                    self.mGraves.mComponentManager.CreateNewEntity(next_id) catch |err| OutOfMemory(err);
                    self.mGraves.mNextID += 1;
                    break :blk next_id;
                };
                self.mRows.append(keep_allocator, .{ .mEntity = entity_id, .mGrave = grave, .mBefore = was_there }) catch |err| OutOfMemory(err);
            }
            return &self.mRows.items[row.value_ptr.*];
        }

        fn _NoteID(self: *Self, entity_id: entity_t, made: bool) void {
            self.mIDs.append(self.mGraves.Keep(), .{ .mID = entity_id, .mMade = made }) catch |err| OutOfMemory(err);
        }

        fn OutOfMemory(err: anyerror) noreturn {
            std.debug.panic("Writing down a change for the Timeline: {s}", .{@errorName(err)});
        }

        fn ArrayOf(ecs: *ECS, comptime component_type: type) *InternalComponentArray.InternalComponentArray(entity_t, component_type) {
            return @ptrCast(@alignCast(ecs.mComponentManager.ArrayOf(component_type)));
        }
    };
}

/// Whether two values are the same by what is in them: a list by its items, wherever they are in memory and however much
/// room it has. Any other pointer by where it points. A type that keeps some of what it is elsewhere has an IsSame
pub fn Same(a: anytype, b: @TypeOf(a)) bool {
    const T = @typeInfo(@TypeOf(a)).pointer.child;
    switch (@typeInfo(T)) {
        .int, .bool, .@"enum" => return a.* == b.*,
        //by their bits: a NaN is the same as itself
        .float => return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(b)),
        .vector => |info| {
            const a_items: [info.len]info.child = a.*;
            const b_items: [info.len]info.child = b.*;
            return Same(&a_items, &b_items);
        },
        .array => {
            for (a, b) |*a_item, *b_item| if (!Same(a_item, b_item)) return false;
            return true;
        },
        .optional => {
            if ((a.* == null) != (b.* == null)) return false;
            return a.* == null or Same(&a.*.?, &b.*.?);
        },
        .@"union" => |info| {
            if (info.tag_type == null) return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(b));
            if (std.meta.activeTag(a.*) != std.meta.activeTag(b.*)) return false;
            switch (a.*) {
                inline else => |*a_value, tag| return Same(a_value, &@field(b, @tagName(tag))),
            }
        },
        .@"struct" => |info| {
            if (@hasDecl(T, "IsSame")) return a.IsSame(b);
            if (info.layout == .@"packed") return a.* == b.*;
            //a list
            if (@hasField(T, "items") and @hasField(T, "capacity")) return Same(&a.items, &b.items);
            inline for (info.field_names) |field| {
                if (!Same(&@field(a, field), &@field(b, field))) return false;
            }
            return true;
        },
        .pointer => |info| {
            if (info.size != .slice) return a.* == b.*;
            if (a.len != b.len) return false;
            for (a.*, b.*) |*a_item, *b_item| if (!Same(a_item, b_item)) return false;
            return true;
        },
        .void => return true,
        else => @compileError("Same can't compare a " ++ @typeName(T)),
    }
}
