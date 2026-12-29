//! One ECS's part of a world's Timeline (Core/Timeline.zig): what its components were before each entry changed them. The old
//! values are components too, in an ECS of the same kind that nothing else knows, the graveyard: an object changed in an
//! entry has a grave there, holding each of its components the entry changed, as it was. An entry itself is only a list of
//! which grave is whose.
//!
//! A value is kept at the first write to it in an entry (Take, which the component arrays call through their mRecorder):
//! copied for code about to write in place (ECSManager.GetComponentMut), or taken over from code that puts another in its
//! place (a transaction's commit, ResetComponent). Going back swaps the entry's values with the ones there are, so the
//! same entry goes forward again, any number of times.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const InternalComponentArray = @import("InternalComponentArray.zig");

/// Whether a Timeline goes back over `component_type`'s values: not a tag's, which has none, nor a type's that says so
/// (InTimeline)
pub fn Records(comptime component_type: type) bool {
    if (@sizeOf(component_type) == 0) return false;
    return !@hasDecl(component_type, "InTimeline") or component_type.InTimeline;
}

pub fn ECSTimeline(comptime ECS: type) type {
    const entity_t = ECS.EntityT;
    return struct {
        const Self = @This();

        /// An object an entry changed, and its grave
        const Row = struct { mEntity: entity_t, mGrave: entity_t };

        pub const empty: Self = .{};

        /// The ECS it records, null while it doesn't
        mECS: ?*ECS = null,
        mGraves: ECS = .empty,
        /// The entries' rows, oldest first
        mEntries: std.ArrayList([]const Row) = .empty,
        /// The rows of the entry being recorded, and where each object's is among them
        mRows: std.ArrayList(Row) = .empty,
        mRowOf: std.AutoHashMapUnmanaged(entity_t, usize) = .empty,
        /// While an entry is being recorded: the context it was begun with, which GetComponentMut has none of its own of
        mEngineContext: ?*EngineContext = null,

        /// Starts recording `ecs`. This has to stay where it is until Stop. The graveyard's memory is taken from
        /// `keep_allocator`, but what a component owns stays its array's in `ecs`, which it can go back into any time
        pub fn Start(self: *Self, ecs: *ECS, keep_allocator: std.mem.Allocator) !void {
            std.debug.assert(self.mECS == null);
            try self.mGraves.Init(keep_allocator);
            self.mECS = ecs;
            inline for (ECS.ComponentTypes) |component_type| {
                if (comptime Records(component_type)) {
                    const array = ArrayOf(ecs, component_type);
                    ArrayOf(&self.mGraves, component_type).mValueKeep = array.mValueKeep;
                    std.debug.assert(array.mRecorder == null);
                    array.mRecorder = .{ .mCtx = self, .mTake = TakeFn(component_type) };
                }
            }
        }

        /// Stops recording and forgets every entry
        pub fn Stop(self: *Self, engine_context: *EngineContext) void {
            const ecs = self.mECS orelse return;
            inline for (ECS.ComponentTypes) |component_type| {
                if (comptime Records(component_type)) ArrayOf(ecs, component_type).mRecorder = null;
            }
            const keep_allocator = self.mGraves.Keep();
            for (self.mEntries.items) |rows| keep_allocator.free(rows);
            self.mEntries.deinit(keep_allocator);
            self.mRows.deinit(keep_allocator);
            self.mRowOf.deinit(keep_allocator);
            self.mGraves.Deinit(engine_context);
            self.* = .empty;
        }

        pub fn Begin(self: *Self, engine_context: *EngineContext) void {
            std.debug.assert(self.mEngineContext == null and self.mRows.items.len == 0);
            self.mEngineContext = engine_context;
        }

        /// Ends the entry. What was handed out to be changed and is as it was after all is dropped from it
        pub fn End(self: *Self, engine_context: *EngineContext) !void {
            self.mEngineContext = null;
            const keep_allocator = self.mGraves.Keep();
            var kept: usize = 0;
            for (self.mRows.items) |row| {
                if (self._DropUnchanged(engine_context, row)) {
                    self.mGraves.mComponentManager.DestroyEntity(engine_context, row.mGrave);
                    continue;
                }
                self.mRows.items[kept] = row;
                kept += 1;
            }
            const rows = try keep_allocator.dupe(Row, self.mRows.items[0..kept]);
            errdefer keep_allocator.free(rows);
            try self.mEntries.append(keep_allocator, rows);
            self.mRows.clearRetainingCapacity();
            self.mRowOf.clearRetainingCapacity();
        }

        /// Swaps entry `index`'s values with the ones the objects have now. One gone meanwhile is left out
        pub fn Swap(self: *Self, index: usize) void {
            const live = &self.mECS.?.mComponentManager;
            const graves = &self.mGraves.mComponentManager;
            for (self.mEntries.items[index]) |row| {
                if (!live.IsActiveEntity(row.mEntity)) continue;
                inline for (ECS.ComponentTypes) |component_type| {
                    if (comptime Records(component_type)) {
                        if (graves.GetComponent(component_type, row.mGrave)) |kept| {
                            if (live.GetComponent(component_type, row.mEntity)) |component| std.mem.swap(component_type, component, kept);
                        }
                    }
                }
            }
        }

        /// Forgets entries `from` up to `to`, freeing what their values own
        pub fn Drop(self: *Self, engine_context: *EngineContext, from: usize, to: usize) void {
            for (self.mEntries.items[from..to]) |rows| {
                for (rows) |row| self.mGraves.mComponentManager.DestroyEntity(engine_context, row.mGrave);
                self.mGraves.Keep().free(rows);
            }
            self.mEntries.replaceRangeAssumeCapacity(from, to - from, &.{});
        }

        /// How many objects entry `index` changed
        pub fn CountOf(self: *const Self, index: usize) usize {
            return self.mEntries.items[index].len;
        }

        // takes the components that didn't change off a row's grave, and says whether that was all of them
        fn _DropUnchanged(self: *Self, engine_context: *EngineContext, row: Row) bool {
            const live = &self.mECS.?.mComponentManager;
            const graves = &self.mGraves.mComponentManager;
            var changed = false;
            inline for (ECS.ComponentTypes) |component_type| {
                if (comptime Records(component_type)) {
                    if (graves.GetComponent(component_type, row.mGrave)) |kept| {
                        const component: ?*const component_type = if (live.IsActiveEntity(row.mEntity)) live.GetComponent(component_type, row.mEntity) else null;
                        if (component != null and Same(component.?, kept)) {
                            graves.RemoveComponent(engine_context, row.mGrave, ECS.ComponentInd(component_type));
                        } else changed = true;
                    }
                }
            }
            return !changed;
        }

        // an array's mTake for `component_type`: see InternalComponentArray.Recorder. Failing is out of memory, which panics
        // as it does for a transaction's copies
        fn TakeFn(comptime component_type: type) *const fn (*anyopaque, entity_t, *component_type, InternalComponentArray.TakeHow) bool {
            return &struct {
                fn Take(ctx: *anyopaque, entity_id: entity_t, component: *component_type, how: InternalComponentArray.TakeHow) bool {
                    const self: *Self = @ptrCast(@alignCast(ctx));
                    const engine_context = self.mEngineContext orelse return false;
                    engine_context.mTransactions.CheckMainThread("Changing a component in place");
                    return self._Take(engine_context, component_type, entity_id, component, how) catch |err| {
                        std.debug.panic("Keeping an old {s} for the Timeline: {s}", .{ @typeName(component_type), @errorName(err) });
                    };
                }
            }.Take;
        }

        fn _Take(self: *Self, engine_context: *EngineContext, comptime component_type: type, entity_id: entity_t, component: *component_type, how: InternalComponentArray.TakeHow) !bool {
            const graves = &self.mGraves.mComponentManager;
            const keep_allocator = self.mGraves.Keep();
            const row = try self.mRowOf.getOrPut(keep_allocator, entity_id);
            if (!row.found_existing) {
                errdefer _ = self.mRowOf.remove(entity_id);
                row.value_ptr.* = self.mRows.items.len;
                try self.mRows.append(keep_allocator, .{ .mEntity = entity_id, .mGrave = try self.mGraves.CreateEntity() });
            }
            const grave = self.mRows.items[row.value_ptr.*].mGrave;
            if (graves.HasComponent(component_type, grave)) return false;

            const old = switch (how) {
                .Move => component.*,
                .Copy => try ArrayOf(self.mECS.?, component_type).CopyExact(engine_context, component),
            };
            //a copy that leaves something out would lose it by going back: the type needs a CloneExact
            if (std.debug.runtime_safety and how == .Copy and !Same(@as(*const component_type, component), &old)) {
                std.debug.panic("A copy of {s} isn't all of it, so the Timeline can't go back to it. Give it a CloneExact", .{@typeName(component_type)});
            }
            _ = try graves.AddComponent(grave, old);
            return true;
        }

        fn ArrayOf(ecs: *ECS, comptime component_type: type) *InternalComponentArray.InternalComponentArray(entity_t, component_type) {
            return @ptrCast(@alignCast(ecs.mComponentManager.ArrayOf(component_type)));
        }
    };
}

/// Whether two values are the same by what is in them: a list by its items, wherever they are in memory and however much
/// room it has. Any other pointer by where it points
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
