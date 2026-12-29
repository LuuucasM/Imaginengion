const std = @import("std");
const InternalComponentArray = @import("InternalComponentArray.zig").InternalComponentArray;
const ComponentArray = @import("ComponentArray.zig").ComponentArray;
const LeaveHow = @import("InternalComponentArray.zig").LeaveHow;
const BuiltinComponentCount = @import("Components.zig").BuiltinComponentCount;
const MainObjectComponent = @import("Components.zig").MainObjectComponent;
const EntityTagComponent = @import("Components.zig").EntityTagComponent;
const ScriptTagComponent = @import("Components.zig").ScriptTagComponent;
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const GroupQuery = @import("ECSManager.zig").GroupQuery;

pub fn ComponentManager(entity_t: type, comptime components_types: []const type) type {
    return struct {
        pub const ParentComponent = @import("Components.zig").ParentComponent(entity_t);
        pub const ChildComponent = @import("Components.zig").ChildComponent(entity_t);
        pub const SkipFieldComponent = @import("Components.zig").SkipFieldComponent(components_types.len);

        const Self = @This();

        const SkipFieldArrayT = InternalComponentArray(entity_t, SkipFieldComponent);

        /// A component's slot in this manager's arrays. Builtin components sit at fixed
        /// indices; every other component's slot is its position in THIS manager's
        /// components_types, which is what lets one component type be shared by several
        /// managers that list it at different positions.
        pub fn ComponentInd(comptime component_type: type) usize {
            if (component_type == ParentComponent) return ParentComponent.Ind;
            if (component_type == ChildComponent) return ChildComponent.Ind;
            if (component_type == SkipFieldComponent) return SkipFieldComponent.Ind;
            if (component_type == MainObjectComponent) return MainObjectComponent.Ind;
            if (component_type == EntityTagComponent) return EntityTagComponent.Ind;
            if (component_type == ScriptTagComponent) return ScriptTagComponent.Ind;
            inline for (components_types, 0..) |list_type, i| {
                if (list_type == component_type) return i + BuiltinComponentCount;
            }
            @compileError(@typeName(component_type) ++ " is not in this manager's components list");
        }

        pub const empty: Self = .{
            .mComponentsArrays = .empty,
            .mKeep = undefined,
        };

        /// Told of every entity made or destroyed and every component put on or taken off, while a Timeline records this ECS
        /// (ECSTimeline). Its arrays tell of changed values themselves (InternalComponentArray.Recorder)
        pub const Recorder = struct {
            mCtx: *anyopaque,
            mMade: *const fn (ctx: *anyopaque, entity_id: entity_t) void,
            mDestroyed: *const fn (ctx: *anyopaque, entity_id: entity_t) void,
            /// A component was put on
            mAdded: *const fn (ctx: *anyopaque, entity_id: entity_t, component_ind: usize) void,
            /// A component is to come off. True when it was moved out, so that there is nothing left to remove
            mTakeOff: *const fn (ctx: *anyopaque, engine_context: *EngineContext, entity_id: entity_t, component_ind: usize) bool,
        };

        mComponentsArrays: std.ArrayList(ComponentArray(entity_t)),
        /// The Keep of whoever owns this ECS (the engine, or one world), given to Init: every array is made with it
        mKeep: std.mem.Allocator,
        mRecorder: ?Recorder = null,

        pub fn Init(self: *Self, keep_allocator: std.mem.Allocator) !void {
            self.mKeep = keep_allocator;

            //add the components for entity hiearchy
            const parent_array = try ComponentArray(entity_t).Init(keep_allocator, ParentComponent);
            try self.mComponentsArrays.append(keep_allocator, parent_array);

            const child_array = try ComponentArray(entity_t).Init(keep_allocator, ChildComponent);
            try self.mComponentsArrays.append(keep_allocator, child_array);

            const skip_array = try ComponentArray(entity_t).Init(keep_allocator, SkipFieldComponent);
            try self.mComponentsArrays.append(keep_allocator, skip_array);

            const main_object_array = try ComponentArray(entity_t).Init(keep_allocator, MainObjectComponent);
            try self.mComponentsArrays.append(keep_allocator, main_object_array);

            const entity_tag_array = try ComponentArray(entity_t).Init(keep_allocator, EntityTagComponent);
            try self.mComponentsArrays.append(keep_allocator, entity_tag_array);

            const script_tag_array = try ComponentArray(entity_t).Init(keep_allocator, ScriptTagComponent);
            try self.mComponentsArrays.append(keep_allocator, script_tag_array);

            std.debug.assert(self.mComponentsArrays.items.len == BuiltinComponentCount);

            inline for (components_types) |component_type| {
                const new_component_array = try ComponentArray(entity_t).Init(keep_allocator, component_type);
                try self.mComponentsArrays.append(keep_allocator, new_component_array);
            }
        }

        pub fn Deinit(self: *Self, engine_context: *EngineContext) void {
            // every component is deinitialized before any array is freed, since a component's Deinit
            // can reach into other arrays (an asset releasing a handle to another asset)
            for (self.mComponentsArrays.items) |component_array| {
                component_array.DeinitComponents(engine_context);
            }
            for (self.mComponentsArrays.items) |component_array| {
                component_array.Deinit();
            }

            self.mComponentsArrays.deinit(self.mKeep);
        }

        pub fn clearAndFree(self: *Self, engine_context: *EngineContext) void {
            // same two passes as Deinit
            for (self.mComponentsArrays.items) |component_array| {
                component_array.DeinitComponents(engine_context);
            }
            for (self.mComponentsArrays.items) |component_array| {
                component_array.clearAndFree();
            }
        }

        /// Reuses the most recently destroyed id (generation already incremented) and gives it its SkipFieldComponent.
        /// Returns null if there are no destroyed ids to reuse. Never allocates, so it cannot fail halfway.
        pub fn ReuseFreeEntity(self: *Self) ?entity_t {
            const entity_id = self._SkipFieldArray().mComponents.AddValueToFreeID(_NewSkipField()) orelse return null;
            if (self.mRecorder) |recorder| recorder.mMade(recorder.mCtx, entity_id);
            return entity_id;
        }

        /// Gives a never before used id its SkipFieldComponent. Only valid when ReuseFreeEntity returned null.
        pub fn CreateNewEntity(self: *Self, entity_id: entity_t) !void {
            _ = try self._SkipFieldArray().AddComponent(entity_id, _NewSkipField());
            if (self.mRecorder) |recorder| recorder.mMade(recorder.mCtx, entity_id);
        }

        //for going back and forward over entities made and destroyed (ECSTimeline). Nothing is told of these

        /// Takes back that the entity was made, the last thing done to any id. It has no components any more
        pub fn UnmakeEntity(self: *Self, entity_id: entity_t) void {
            self._SkipFieldArray().mComponents.UndoAdd(entity_id);
        }
        /// Makes it again, the first thing done to any id since UnmakeEntity
        pub fn RemakeEntity(self: *Self, entity_id: entity_t) void {
            const remade = self._SkipFieldArray().mComponents.AddValueToFreeID(_NewSkipField());
            std.debug.assert(remade.? == entity_id);
        }
        /// Takes back that the entity was destroyed, the last thing done to any id. It comes back with no components
        pub fn UndestroyEntity(self: *Self, entity_id: entity_t) void {
            _ = self._SkipFieldArray().mComponents.UndoRemove(entity_id, _NewSkipField());
        }
        /// Destroys it again, once it has no components
        pub fn RedestroyEntity(self: *Self, entity_id: entity_t) void {
            self._SkipFieldArray().mComponents.Remove(entity_id);
        }

        /// Moves the entity's component onto `other_id` of `other`, an ECS of the same kind, which has none
        pub fn MoveComponent(self: *Self, engine_context: *EngineContext, component_ind: usize, entity_id: entity_t, other: *Self, other_id: entity_t, how: LeaveHow) !void {
            try self.mComponentsArrays.items[component_ind].MoveTo(engine_context, entity_id, other.mComponentsArrays.items[component_ind], other_id, how);
            self.GetComponent(SkipFieldComponent, entity_id).?.mSkipField.ChangeToSkipped(component_ind);
            other.GetComponent(SkipFieldComponent, other_id).?.mSkipField.ChangeToUnskipped(component_ind);
        }

        /// MoveComponent for every one it has
        pub fn MoveAllComponents(self: *Self, engine_context: *EngineContext, entity_id: entity_t, other: *Self, other_id: entity_t, how: LeaveHow) !void {
            //a copy: it changes as they go
            var entity_skipfield = self.GetComponent(SkipFieldComponent, entity_id).?.mSkipField;
            var field_iter = entity_skipfield.Iterator();
            while (field_iter.next()) |component_ind| {
                if (component_ind == SkipFieldComponent.Ind) continue;
                try self.MoveComponent(engine_context, component_ind, entity_id, other, other_id, how);
            }
        }

        /// Swaps the entity's component with `other_id`'s in `other`, an ECS of the same kind
        pub fn SwapComponent(self: *Self, component_ind: usize, entity_id: entity_t, other: *Self, other_id: entity_t) void {
            self.mComponentsArrays.items[component_ind].SwapWith(entity_id, other.mComponentsArrays.items[component_ind], other_id);
        }

        pub fn DestroyEntity(self: *Self, engine_context: *EngineContext, entity_id: entity_t) void {
            // iterate a copy of the skipfield because removing the SkipFieldComponent swap-removes it
            // inside its array, which would move another entity's skipfield under the iterator
            var entity_skipfield = self.GetComponent(SkipFieldComponent, entity_id).?.mSkipField;

            var field_iter = entity_skipfield.Iterator();
            while (field_iter.next()) |comp_arr_ind| {
                if (comp_arr_ind == SkipFieldComponent.Ind) continue;
                if (self.mRecorder) |recorder| {
                    if (recorder.mTakeOff(recorder.mCtx, engine_context, entity_id, comp_arr_ind)) continue;
                }
                self.mComponentsArrays.items[comp_arr_ind].DestroyEntity(engine_context, entity_id);
            }

            // remove the skipfield last so the entity stays active while its other components deinit.
            // this also puts the id on the skipfield sparse set's free list for ReuseFreeEntity
            self.mComponentsArrays.items[SkipFieldComponent.Ind].DestroyEntity(engine_context, entity_id);
            if (self.mRecorder) |recorder| recorder.mDestroyed(recorder.mCtx, entity_id);
        }

        /// An entity's slot: the same for every generation of its id, and below the number of ids ever made
        /// (ECSManager.SlotCount). For tables indexed by entity, like the group queries' marks
        pub fn SlotOf(entity_id: entity_t) usize {
            return SkipFieldArrayT.SparseSetT.GetIndexFrom(entity_id);
        }

        fn _SkipFieldArray(self: Self) *SkipFieldArrayT {
            return @ptrCast(@alignCast(self.mComponentsArrays.items[SkipFieldComponent.Ind].mPtr));
        }

        fn _NewSkipField() SkipFieldComponent {
            var new_skipfield = SkipFieldComponent{};
            // the skipfield tracks itself so it shows up in queries and gets removed in DestroyEntity
            new_skipfield.mSkipField.ChangeToUnskipped(SkipFieldComponent.Ind);
            return new_skipfield;
        }

        /// Deep copies every component array into `other`, which must be initialized and empty.
        /// Entity ids, their generations and the free id list all carry over, so the copy holds the
        /// same entities under the same ids.
        pub fn CopyInto(self: *Self, engine_context: *EngineContext, other: *Self) !void {
            std.debug.assert(other.mComponentsArrays.items.len == self.mComponentsArrays.items.len);

            var copied: usize = 0;
            errdefer {
                // the arrays already copied own their components, so they are emptied again
                // rather than left as a half built ECS
                for (other.mComponentsArrays.items[0..copied]) |component_array| {
                    component_array.DeinitComponents(engine_context);
                }
                for (other.mComponentsArrays.items[0..copied]) |component_array| {
                    component_array.clearAndFree();
                }
            }
            while (copied < self.mComponentsArrays.items.len) : (copied += 1) {
                try self.mComponentsArrays.items[copied].CopyInto(engine_context, other.mComponentsArrays.items[copied]);
            }
        }

        /// A copy of one of the entity's components in `arena`, for DuplicateEntity to stage onto the copy
        pub fn StageDuplicate(self: *Self, engine_context: *EngineContext, arena: std.mem.Allocator, component_ind: usize, original_entity_id: entity_t) !*anyopaque {
            std.debug.assert(self.mComponentsArrays.items[component_ind].HasComponent(original_entity_id));
            return try self.mComponentsArrays.items[component_ind].StageDuplicate(engine_context, arena, original_entity_id);
        }

        /// A value of the type in `component_ind` moved into `arena` (ComponentArray.MoveStaged)
        pub fn MoveStaged(self: *Self, arena: std.mem.Allocator, component_ind: usize, source: *const anyopaque) !*anyopaque {
            return try self.mComponentsArrays.items[component_ind].MoveStaged(arena, source);
        }

        /// A copy of a staged component in `arena`, for an ECS copy to have staged adds of its own
        pub fn CloneStaged(self: *Self, engine_context: *EngineContext, arena: std.mem.Allocator, component_ind: usize, source: *const anyopaque) !*anyopaque {
            return try self.mComponentsArrays.items[component_ind].CloneStaged(engine_context, arena, source);
        }

        pub fn AddComponent(self: *Self, entity_id: entity_t, component: anytype) !*@TypeOf(component) {
            const component_t = @TypeOf(component);
            std.debug.assert(!self.HasComponent(component_t, entity_id));

            const entity_skipfield = self.GetComponent(SkipFieldComponent, entity_id).?;
            entity_skipfield.mSkipField.ChangeToUnskipped(ComponentInd(component_t));

            const internal_array: *InternalComponentArray(entity_t, component_t) = @ptrCast(@alignCast(self.mComponentsArrays.items[ComponentInd(component_t)].mPtr));

            const added = try internal_array.AddComponent(entity_id, component);
            if (self.mRecorder) |recorder| recorder.mAdded(recorder.mCtx, entity_id, ComponentInd(component_t));
            return added;
        }

        pub fn RemoveComponent(self: *Self, engine_context: *EngineContext, entity_id: entity_t, component_ind: usize) void {
            std.debug.assert(component_ind < components_types.len + BuiltinComponentCount);
            std.debug.assert(component_ind != SkipFieldComponent.Ind); // only removed through DestroyEntity
            std.debug.assert(self.mComponentsArrays.items[component_ind].HasComponent(entity_id));
            if (self.mRecorder) |recorder| {
                if (recorder.mTakeOff(recorder.mCtx, engine_context, entity_id, component_ind)) return;
            }

            const entity_skipfield = self.GetComponent(SkipFieldComponent, entity_id).?;
            entity_skipfield.mSkipField.ChangeToSkipped(component_ind);

            self.mComponentsArrays.items[component_ind].RemoveComponent(engine_context, entity_id);
        }

        /// Copies a staged component (see ECSManager.AddComponent) onto the entity
        pub fn AddStaged(self: *Self, entity_id: entity_t, component_ind: usize, staged: *anyopaque) !void {
            std.debug.assert(component_ind < components_types.len + BuiltinComponentCount);
            std.debug.assert(component_ind != SkipFieldComponent.Ind); // only added through entity creation
            std.debug.assert(!self.mComponentsArrays.items[component_ind].HasComponent(entity_id));

            // added before the skipfield bit is set, so a failed add leaves the entity as it was
            try self.mComponentsArrays.items[component_ind].AddStaged(entity_id, staged);
            self.GetComponent(SkipFieldComponent, entity_id).?.mSkipField.ChangeToUnskipped(component_ind);
            if (self.mRecorder) |recorder| recorder.mAdded(recorder.mCtx, entity_id, component_ind);
        }

        /// Puts the tag in this slot on the entity: a tag has no value, so none is needed
        pub fn AddTagInd(self: *Self, entity_id: entity_t, component_ind: usize) !void {
            std.debug.assert(self.IsTag(component_ind));
            var no_value: u8 = 0;
            try self.AddStaged(entity_id, component_ind, &no_value);
        }

        /// Whether the component in this slot is zero sized
        pub fn IsTag(self: Self, component_ind: usize) bool {
            return self.mComponentsArrays.items[component_ind].mIsTag;
        }

        /// Deinitializes a staged component that will never be added
        pub fn DeinitStaged(self: *Self, engine_context: *EngineContext, component_ind: usize, staged: *anyopaque) void {
            self.mComponentsArrays.items[component_ind].DeinitStaged(engine_context, staged);
        }

        pub fn HasComponent(self: Self, comptime component_type: type, entityID: entity_t) bool {
            const internal_array_t = InternalComponentArray(entity_t, component_type);
            const internal_array: *internal_array_t = @ptrCast(@alignCast(self.mComponentsArrays.items[ComponentInd(component_type)].mPtr));

            return internal_array.HasComponent(entityID);
        }

        /// HasComponent for a component known only by its slot (ComponentInd) at runtime, e.g. one picked from a
        /// list stored in another component
        pub fn HasComponentInd(self: Self, component_ind: usize, entityID: entity_t) bool {
            return self.mComponentsArrays.items[component_ind].HasComponent(entityID);
        }

        pub fn GetComponent(self: Self, comptime component_type: type, entityID: entity_t) ?*component_type {
            const internal_array_t = InternalComponentArray(entity_t, component_type);
            const internal_array: *internal_array_t = @ptrCast(@alignCast(self.mComponentsArrays.items[ComponentInd(component_type)].mPtr));

            return internal_array.GetComponent(entityID);
        }

        /// Before the entity's component is changed where it is: a Timeline recording this ECS keeps it as it was. Nothing for
        /// an entity without one
        pub fn KeepOld(self: Self, comptime component_type: type, entity_id: entity_t) void {
            const internal_array = self._InternalArray(component_type);
            if (internal_array.mRecorder == null) return;
            const component = internal_array.GetComponent(entity_id) orelse return;
            _ = internal_array.KeepOld(entity_id, component, .Copy);
        }

        /// Whether a Timeline records changes to this type (KeepOld), entry or not
        pub fn IsRecorded(self: Self, comptime component_type: type) bool {
            return self._InternalArray(component_type).mRecorder != null;
        }

        /// ArrayOf for a component known only by its slot
        pub fn ArrayOfInd(self: Self, component_ind: usize) *anyopaque {
            return self.mComponentsArrays.items[component_ind].mPtr;
        }

        /// The array `component_type` lives in, behind its erased pointer: what a transaction's copy names it by
        pub fn ArrayOf(self: Self, comptime component_type: type) *anyopaque {
            return self.mComponentsArrays.items[ComponentInd(component_type)].mPtr;
        }

        /// Every `component_type` in this manager, in dense order. Adding or removing one of that
        /// type moves them, so the slice is only good until then.
        pub fn GetComponentSlice(self: Self, comptime component_type: type) []component_type {
            const internal_array: *InternalComponentArray(entity_t, component_type) = @ptrCast(@alignCast(self.mComponentsArrays.items[ComponentInd(component_type)].mPtr));
            return internal_array.mComponents.mValues.items;
        }

        pub fn ResetComponent(self: Self, engine_context: *EngineContext, entity_id: entity_t, component: anytype) void {
            const component_t = @TypeOf(component);
            std.debug.assert(self.HasComponent(component_t, entity_id));

            const internal_array_t = InternalComponentArray(entity_t, component_t);
            const internal_array: *internal_array_t = @ptrCast(@alignCast(self.mComponentsArrays.items[ComponentInd(component_t)].mPtr));

            internal_array.ResetComponent(engine_context, entity_id, component);
        }

        pub fn IsActiveEntity(self: Self, entity_id: entity_t) bool {
            return self._SkipFieldArray().mComponents.HasSparse(entity_id);
        }

        /// How many entities currently have `component_type`: the length of its dense array, so no walk.
        /// Every live entity carries a SkipFieldComponent, which makes that one the total live count.
        pub fn NumWithComponent(self: Self, comptime component_type: type) usize {
            return self._InternalArray(component_type).NumOfComponents();
        }

        /// Every entity matching `query`. Each part of the query is a node (QueryNode) that answers two questions:
        /// which component lists hold every entity it can match (Sources), and whether one entity matches it
        /// (Matches). GetGroup walks the lists the whole query's node picks once, checking each entity against it
        pub fn GetGroup(self: Self, comptime query: GroupQuery, allocator: std.mem.Allocator) !std.ArrayList(entity_t) {
            var result: std.ArrayList(entity_t) = .empty;

            // every entity in a component's list has that component, so there is nothing to check
            if (query == .Component) {
                try result.appendSlice(allocator, self._InternalArray(query.Component).mComponents.mDenseToSparse.items);
                return result;
            }

            const Node = QueryNode(query);

            var sources: [Node.MaxSources]GroupSource = undefined;
            const source_count = Node.Sources(self, &sources);

            // there can't be more matches than entities walked, so this is the only allocation
            try result.ensureTotalCapacity(allocator, TotalEntities(sources[0..source_count]));

            const skip_array = self._SkipFieldArray();
            for (sources[0..source_count], 0..) |source, i| {
                for (source.mEntities) |entity_id| {
                    const skip_field = &skip_array.GetComponentAssume(entity_id).mSkipField;
                    // an entity in an earlier list was already checked there
                    if (InSources(sources[0..i], skip_field)) continue;
                    if (Node.Matches(skip_field)) result.appendAssumeCapacity(entity_id);
                }
            }

            return result;
        }

        /// One component's entity list for GetGroup to walk, and that component's slot for telling whether an
        /// entity is in it
        const GroupSource = struct {
            mEntities: []const entity_t,
            mInd: SkipFieldComponent.StaticSkipFieldT.SkipFieldType,
        };

        /// The node for one part of a query. Every node has:
        ///  - MaxSources: the most lists its Sources can fill, to size the buffer for it
        ///  - Sources: fills the buffer with component lists that between them hold every entity it can match,
        ///    and returns how many it filled
        ///  - Matches: whether the entity with a skipfield matches it. The query is comptime, so a whole query's
        ///    Matches unrolls into a fixed check of a few skipfield slots, e.g. has A and has B and not C
        fn QueryNode(comptime query: GroupQuery) type {
            return switch (query) {
                .Component => |component_type| ComponentNode(component_type),
                .And => |ands| AndNode(ands),
                .Or => |ors| OrNode(ors),
                .Not => |not| NotNode(not.mFirst.*, not.mSecond.*),
            };
        }

        /// One component, the leaf every other node is built from
        fn ComponentNode(comptime component_type: type) type {
            return struct {
                const MaxSources = 1;
                const Ind: SkipFieldComponent.StaticSkipFieldT.SkipFieldType = ComponentInd(component_type);

                /// its own list holds everything that has it
                fn Sources(manager: Self, sources: []GroupSource) usize {
                    sources[0] = .{
                        .mEntities = manager._InternalArray(component_type).mComponents.mDenseToSparse.items,
                        .mInd = Ind,
                    };
                    return 1;
                }

                fn Matches(skip_field: *const SkipFieldComponent.StaticSkipFieldT) bool {
                    return skip_field.IndexIsUnskipped(Ind);
                }
            };
        }

        /// Matches every side
        fn AndNode(comptime ands: []const GroupQuery) type {
            return struct {
                const MaxSources = blk: {
                    var max: usize = 0;
                    for (ands) |and_query| max = @max(max, QueryNode(and_query).MaxSources);
                    break :blk max;
                };

                /// a match has to be in every side, so the lists of the side with the fewest entities hold them all
                fn Sources(manager: Self, sources: []GroupSource) usize {
                    var best_count = QueryNode(ands[0]).Sources(manager, sources);
                    var best_total = TotalEntities(sources[0..best_count]);
                    inline for (ands[1..]) |and_query| {
                        var side: [QueryNode(and_query).MaxSources]GroupSource = undefined;
                        const side_count = QueryNode(and_query).Sources(manager, &side);
                        const side_total = TotalEntities(side[0..side_count]);
                        if (side_total < best_total) {
                            @memcpy(sources[0..side_count], side[0..side_count]);
                            best_count = side_count;
                            best_total = side_total;
                        }
                    }
                    return best_count;
                }

                fn Matches(skip_field: *const SkipFieldComponent.StaticSkipFieldT) bool {
                    inline for (ands) |and_query| {
                        if (!QueryNode(and_query).Matches(skip_field)) return false;
                    }
                    return true;
                }
            };
        }

        /// Matches any side
        fn OrNode(comptime ors: []const GroupQuery) type {
            return struct {
                const MaxSources = blk: {
                    var total: usize = 0;
                    for (ors) |or_query| total += QueryNode(or_query).MaxSources;
                    break :blk total;
                };

                /// a match can come from any side, so it takes every side's lists. a list already taken from
                /// another side is only taken once
                fn Sources(manager: Self, sources: []GroupSource) usize {
                    var count: usize = 0;
                    inline for (ors) |or_query| {
                        var side: [QueryNode(or_query).MaxSources]GroupSource = undefined;
                        const side_count = QueryNode(or_query).Sources(manager, &side);
                        for (side[0..side_count]) |source| {
                            if (HasSource(sources[0..count], source.mInd)) continue;
                            sources[count] = source;
                            count += 1;
                        }
                    }
                    return count;
                }

                fn Matches(skip_field: *const SkipFieldComponent.StaticSkipFieldT) bool {
                    inline for (ors) |or_query| {
                        if (QueryNode(or_query).Matches(skip_field)) return true;
                    }
                    return false;
                }
            };
        }

        /// Matches the first side but not the second
        fn NotNode(comptime first: GroupQuery, comptime second: GroupQuery) type {
            return struct {
                const MaxSources = QueryNode(first).MaxSources;

                /// a match has to match the first side, so its lists hold them all
                fn Sources(manager: Self, sources: []GroupSource) usize {
                    return QueryNode(first).Sources(manager, sources);
                }

                fn Matches(skip_field: *const SkipFieldComponent.StaticSkipFieldT) bool {
                    return QueryNode(first).Matches(skip_field) and !QueryNode(second).Matches(skip_field);
                }
            };
        }

        fn TotalEntities(sources: []const GroupSource) usize {
            var total: usize = 0;
            for (sources) |source| total += source.mEntities.len;
            return total;
        }

        fn HasSource(sources: []const GroupSource, ind: SkipFieldComponent.StaticSkipFieldT.SkipFieldType) bool {
            for (sources) |source| {
                if (source.mInd == ind) return true;
            }
            return false;
        }

        /// Whether the entity with `skip_field` is in any of `sources`
        fn InSources(sources: []const GroupSource, skip_field: *const SkipFieldComponent.StaticSkipFieldT) bool {
            for (sources) |source| {
                if (skip_field.IndexIsUnskipped(source.mInd)) return true;
            }
            return false;
        }

        /// Removes from `result` every id in `list2`. Both lists have to hold ids from this ECS
        pub fn EntityListDifference(self: Self, result: *std.ArrayList(entity_t), list2: std.ArrayList(entity_t), allocator: std.mem.Allocator) !void {
            const zone = Tracy.ZoneInit("ComponentManager::EntityListDifference", @src());
            defer zone.Deinit();

            if (result.items.len == 0) return;

            const list2_marks = try self._MarkEntities(list2.items, allocator);
            defer allocator.free(list2_marks);

            var end_index: usize = result.items.len;
            var i: usize = 0;
            while (i < end_index) {
                if (_IsMarked(list2_marks, result.items[i])) {
                    result.items[i] = result.items[end_index - 1];
                    end_index -= 1;
                } else {
                    i += 1;
                }
            }

            result.shrinkRetainingCapacity(end_index);
        }

        /// Appends to `result` every id in `list2` it doesn't already have. Both lists have to hold ids from this ECS
        pub fn EntityListUnion(self: Self, result: *std.ArrayList(entity_t), list2: std.ArrayList(entity_t), allocator: std.mem.Allocator) !void {
            const zone = Tracy.ZoneInit("ComponentManager::EntityListUnion", @src());
            defer zone.Deinit();

            const result_marks = try self._MarkEntities(result.items, allocator);
            defer allocator.free(result_marks);

            try result.ensureUnusedCapacity(allocator, list2.items.len);
            for (list2.items) |entity_id| {
                if (_IsMarked(result_marks, entity_id)) continue;
                // marked as well, so a repeat inside list2 is not appended twice
                result_marks[SkipFieldArrayT.SparseSetT.GetIndexFrom(entity_id)] = entity_id;
                result.appendAssumeCapacity(entity_id);
            }
        }

        /// Keeps only the ids in `result` that are also in `list2`. Both lists have to hold ids from this ECS
        pub fn EntityListIntersection(self: Self, result: *std.ArrayList(entity_t), list2: std.ArrayList(entity_t), allocator: std.mem.Allocator) !void {
            const zone = Tracy.ZoneInit("ComponentManager::EntityListIntersection", @src());
            defer zone.Deinit();

            if (result.items.len == 0) return;

            const list2_marks = try self._MarkEntities(list2.items, allocator);
            defer allocator.free(list2_marks);

            var end_index: usize = result.items.len;
            var i: usize = 0;
            while (i < end_index) {
                if (_IsMarked(list2_marks, result.items[i])) {
                    i += 1;
                } else {
                    result.items[i] = result.items[end_index - 1];
                    end_index -= 1;
                }
            }

            result.shrinkRetainingCapacity(end_index);
        }

        /// One slot per entity index this ECS has ever handed out, holding the id from `list` at that index and
        /// NoEntity everywhere else. Lets the EntityList functions ask "is this id in the list" with one read
        /// (_IsMarked) instead of a hash lookup. The full id is kept rather than a bit so an id from an older
        /// generation of the same index doesn't count
        fn _MarkEntities(self: Self, list: []const entity_t, allocator: std.mem.Allocator) ![]entity_t {
            const marks = try allocator.alloc(entity_t, self._SkipFieldArray().mComponents.mSparseToDense.items.len);
            @memset(marks, NoEntity);
            for (list) |entity_id| {
                marks[SkipFieldArrayT.SparseSetT.GetIndexFrom(entity_id)] = entity_id;
            }
            return marks;
        }

        fn _IsMarked(marks: []const entity_t, entity_id: entity_t) bool {
            return marks[SkipFieldArrayT.SparseSetT.GetIndexFrom(entity_id)] == entity_id;
        }

        /// The empty mark in _MarkEntities. Its index is the largest there is, so it only clashes with a real id
        /// once an ECS has handed out every index
        const NoEntity: entity_t = std.math.maxInt(entity_t);

        /// The Keep of `component_type`'s array: what a component of that type owns is taken from it, since that is what
        /// frees it (the component's Deinit). Its own node's when the ECS has a node, the ECS's allocator otherwise
        pub fn KeepFor(self: Self, comptime component_type: type) std.mem.Allocator {
            return self._InternalArray(component_type).mKeep;
        }

        fn _InternalArray(self: Self, comptime component_type: type) *InternalComponentArray(entity_t, component_type) {
            return @ptrCast(@alignCast(self.mComponentsArrays.items[ComponentInd(component_type)].mPtr));
        }
    };
}
