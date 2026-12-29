const std = @import("std");
const SparseSet = @import("../Core/SparseSet.zig").SparseSet;
const EngineContext = @import("../Core/EngineContext.zig");
const MemoryNode = @import("../Core/Allocators.zig").MemoryNode;

/// How a Timeline gets a component's old value (InternalComponentArray.KeepOld)
pub const TakeHow = enum {
    /// a copy of it: it is about to be changed where it is
    Copy,
    /// it itself, with what it owns: another value is about to be put in its place
    Move,
};

/// Why a component goes to a Timeline's graveyard rather than being deinitialized (InternalComponentArray.MoveTo)
pub const LeaveHow = enum {
    /// it was taken off its object, or its object deleted
    TakenOff,
    /// the world went back to where it wasn't there, or forward to where it no longer is
    Swapped,
};

pub fn InternalComponentArray(comptime entity_t: type, comptime component_type: type) type {
    return struct {
        const Self = @This();
        // only the component that owns entity lifetime (SkipFieldComponent) opts in to the free id list
        const track_free_ids = @hasDecl(component_type, "TrackFreeIDs") and component_type.TrackFreeIDs;
        pub const SparseSetT = SparseSet(entity_t, u20, component_type, track_free_ids);

        mComponents: SparseSetT = .empty,
        /// The Keep of whoever owns the ECS this array is in (the engine, or one world): the array's storage, and every
        /// component's own memory, handed to the component's Deinit and Clone
        mKeep: std.mem.Allocator,
        /// This array's node of the memory tree, under its ECS's, that mKeep takes through. Unused (detached) when the ECS
        /// was given an allocator that isn't a node's
        mMemory: MemoryNode = .{},
        /// Where what the components own is taken from, and given back to by their Deinit: mKeep, but for a Timeline's
        /// graveyard, whose components are the recorded array's (ECSTimeline.Start)
        mValueKeep: std.mem.Allocator,
        /// Told of each value before it changes, while a Timeline records this array's ECS (ECSTimeline). A pointer into the
        /// engine's own code, as Transaction.CopyFns are
        mRecorder: ?Recorder = null,
        /// What the array itself was made with, its ECS's Keep, to give it back with
        mArrayKeep: std.mem.Allocator,

        pub const Recorder = struct {
            mCtx: *anyopaque,
            /// Has the old value of the entity's component, if this is its first change of an entry. True when it was, and
            /// for .Move the value is no longer the array's
            mTake: *const fn (ctx: *anyopaque, entity_id: entity_t, component: *component_type, how: TakeHow) bool,
        };

        /// Before the entity's component, at `component` in this array, is changed or written over: has a Timeline keep the old
        /// value if one records it. True when it took it over (.Move), so that it mustn't be deinitialized
        pub fn KeepOld(self: *const Self, entity_id: entity_t, component: *component_type, how: TakeHow) bool {
            const recorder = self.mRecorder orelse return false;
            return recorder.mTake(recorder.mCtx, entity_id, component, how);
        }

        /// Moves the entity's component, with what it owns, onto `other_id` of `other`, which has none. A type that something
        /// outside its world goes by has a LeaveWorld, told of it first
        pub fn MoveTo(self: *Self, engine_context: *EngineContext, entity_id: entity_t, other: *Self, other_id: entity_t, how: LeaveHow) !void {
            const component = self.mComponents.GetValueBySparse(entity_id);
            if (@hasDecl(component_type, "LeaveWorld")) component.LeaveWorld(engine_context, how);
            _ = try other.mComponents.AddValue(other.mKeep, other_id, component.*);
            self.mComponents.Remove(entity_id);
        }

        /// Swaps the entity's component with `other_id`'s in `other`. A type that something outside goes by which of the two
        /// it is has a SwapValues, which swaps the rest
        pub fn SwapWith(self: *Self, entity_id: entity_t, other: *Self, other_id: entity_t) void {
            const component = self.mComponents.GetValueBySparse(entity_id);
            const others = other.mComponents.GetValueBySparse(other_id);
            if (@hasDecl(component_type, "SwapValues")) component.SwapValues(others) else std.mem.swap(component_type, component, others);
        }

        /// A copy of `source` with everything in it, to go on as it (a transaction's copy, an old value). A type whose Clone
        /// makes a fresh start of some of it, for a copy that becomes another object's, has a CloneExact too
        pub fn CopyExact(self: *const Self, engine_context: *EngineContext, source: *const component_type) !component_type {
            if (@hasDecl(component_type, "CloneExact")) return try source.CloneExact(engine_context, self.mValueKeep);
            if (@hasDecl(component_type, "Clone")) return try source.Clone(engine_context, self.mValueKeep);
            return source.*;
        }

        /// CopyExact into `arena`, erased for Transaction.CopyFns.mClone
        pub fn CopyExactStaged(erased: *anyopaque, engine_context: *EngineContext, arena: std.mem.Allocator, source: *const anyopaque) !*anyopaque {
            const self: *Self = @ptrCast(@alignCast(erased));
            const copy = try arena.create(component_type);
            copy.* = try self.CopyExact(engine_context, @ptrCast(@alignCast(source)));
            return copy;
        }

        /// Runs every component's Deinit without freeing the storage. A component's Deinit can reach into
        /// other arrays of the same ECS (a ThemeAsset releasing its font handle), so the ComponentManager
        /// calls this on every array before any of them are freed.
        pub fn DeinitComponents(self: *Self, engine_context: *EngineContext) void {
            for (self.mComponents.mValues.items) |*component| {
                component.Deinit(engine_context, self.mValueKeep);
            }
        }
        /// Frees the storage only, DeinitComponents has to have run first
        pub fn Deinit(self: *Self) void {
            self.mComponents.Deinit(self.mKeep);
        }
        /// A copy of the entity's component in `arena`, for DuplicateEntity to stage onto the copy
        pub fn StageDuplicate(self: *Self, engine_context: *EngineContext, arena: std.mem.Allocator, original_entity_id: entity_t) !*anyopaque {
            std.debug.assert(self.mComponents.HasSparse(original_entity_id));
            return try CloneStaged(self, engine_context, arena, self.mComponents.GetValueBySparse(original_entity_id));
        }
        /// A copy of `source` in `arena`: a component that owns memory copies itself, anything else is a plain value copy.
        /// Erased like CommitCopy, for Transaction.CopyFns.mClone through ComponentArray
        pub fn CloneStaged(erased: *anyopaque, engine_context: *EngineContext, arena: std.mem.Allocator, source: *const anyopaque) !*anyopaque {
            const self: *Self = @ptrCast(@alignCast(erased));
            const source_component: *const component_type = @ptrCast(@alignCast(source));
            const staged_component = try arena.create(component_type);
            staged_component.* = if (@hasDecl(component_type, "Clone"))
                try source_component.Clone(engine_context, self.mValueKeep)
            else
                source_component.*;
            return staged_component;
        }
        /// Deep copies this array into `other`, which must be empty.
        /// Entity ids and the free id list carry over, so the copy is addressed by the same ids.
        pub fn CopyInto(self: *Self, engine_context: *EngineContext, other: *Self) !void {
            try self.mComponents.CopyInto(other.mKeep, &other.mComponents);

            // a component that owns memory is still aliasing this array's copy, so it is replaced
            // by a real clone. anything else is already a finished value copy
            if (!@hasDecl(component_type, "Clone")) return;

            var cloned: usize = 0;
            errdefer {
                // only the finished clones own anything, the rest still alias this array
                for (other.mComponents.mValues.items[0..cloned]) |*component| {
                    component.Deinit(engine_context, other.mKeep);
                }
                other.mComponents.clearAndFree(other.mKeep);
            }
            while (cloned < other.mComponents.mValues.items.len) : (cloned += 1) {
                other.mComponents.mValues.items[cloned] = try self.mComponents.mValues.items[cloned].Clone(engine_context, other.mKeep);
            }
        }
        pub fn AddComponent(self: *Self, entity_id: entity_t, component: component_type) !*component_type {
            std.debug.assert(!self.mComponents.HasSparse(entity_id));

            return try self.mComponents.AddValue(self.mKeep, entity_id, component);
        }
        pub fn RemoveComponent(self: *Self, engine_context: *EngineContext, entityID: entity_t) void {
            std.debug.assert(self.mComponents.HasSparse(entityID));
            const component = self.mComponents.GetValueBySparse(entityID);
            component.Deinit(engine_context, self.mValueKeep);
            self.mComponents.Remove(entityID);
        }
        pub fn HasComponent(self: Self, entityID: entity_t) bool {
            return self.mComponents.HasSparse(entityID);
        }
        pub fn GetComponent(self: Self, entity_id: entity_t) ?*component_type {
            if (self.mComponents.HasSparse(entity_id)) {
                return self.mComponents.GetValueBySparse(entity_id);
            }
            return null;
        }
        /// Asserts the entity has this component, rather than checking like GetComponent does.
        pub fn GetComponentAssume(self: Self, entity_id: entity_t) *component_type {
            return self.mComponents.GetValueBySparse(entity_id);
        }
        pub fn ResetComponent(self: *Self, engine_context: *EngineContext, entity_id: entity_t, component: component_type) void {
            const old_component = self.mComponents.GetValueBySparse(entity_id);
            if (!self.KeepOld(entity_id, old_component, .Move)) old_component.Deinit(engine_context, self.mValueKeep);
            old_component.* = component;
        }
        pub fn NumOfComponents(self: *Self) usize {
            return self.mComponents.mValues.items.len;
        }
        pub fn GetAllEntities(self: *Self, allocator: std.mem.Allocator) !std.ArrayList(entity_t) {
            var entity_set: std.ArrayList(entity_t) = .empty;
            try entity_set.appendSlice(allocator, self.mComponents.mDenseToSparse.items);
            return entity_set;
        }
        /// Frees the storage only, DeinitComponents has to have run first
        pub fn clearAndFree(self: *Self) void {
            self.mComponents.clearAndFree(self.mKeep);
        }
        pub fn DestroyEntity(self: *Self, engine_context: *EngineContext, entity_id: entity_t) void {
            std.debug.assert(self.mComponents.HasSparse(entity_id));
            self.RemoveComponent(engine_context, entity_id);
        }
        /// Copies the staged value in. The value now belongs to this array, so the staged copy is left as is and
        /// goes when the staging arena is reset.
        pub fn AddStaged(self: *Self, entity_id: entity_t, staged: *anyopaque) !void {
            const staged_component: *component_type = @ptrCast(@alignCast(staged));
            _ = try self.AddComponent(entity_id, staged_component.*);
        }
        /// Puts a transaction's copy of the entity's component (Transaction.Copy) in its place, the old one deinitialized.
        /// One the entity no longer has takes the copy with it. Transaction.CopyFns.mCommit, through ComponentArray
        pub fn CommitCopy(erased: *anyopaque, engine_context: *EngineContext, entity_id: u64, copy: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(erased));
            const typed_copy: *component_type = @ptrCast(@alignCast(copy));
            const component = self.GetComponent(@intCast(entity_id)) orelse {
                typed_copy.Deinit(engine_context, self.mValueKeep);
                return;
            };
            if (!self.KeepOld(@intCast(entity_id), component, .Move)) component.Deinit(engine_context, self.mValueKeep);
            component.* = typed_copy.*;
        }
        /// The value at `source` moved into `arena`: a plain copy, and the value at `source` is no longer owned by anyone
        pub fn MoveStaged(arena: std.mem.Allocator, source: *const anyopaque) !*anyopaque {
            const source_component: *const component_type = @ptrCast(@alignCast(source));
            const moved = try arena.create(component_type);
            moved.* = source_component.*;
            return moved;
        }
        /// Erased like CommitCopy, for Transaction.CopyFns.mDiscard through ComponentArray
        pub fn DeinitStaged(erased: *anyopaque, engine_context: *EngineContext, staged: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(erased));
            const staged_component: *component_type = @ptrCast(@alignCast(staged));
            staged_component.Deinit(engine_context, self.mValueKeep);
        }
    };
}
