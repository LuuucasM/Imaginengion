const std = @import("std");
const InternalComponentArray = @import("InternalComponentArray.zig").InternalComponentArray;
const LeaveHow = @import("InternalComponentArray.zig").LeaveHow;
const EngineContext = @import("../Core/EngineContext.zig");
const Transaction = @import("Transaction.zig");
const MemoryNode = @import("../Core/Allocators.zig").MemoryNode;

pub fn ComponentArray(entity_t: type) type {
    const VTab = struct {
        CopyInto: *const fn (*anyopaque, *EngineContext, *anyopaque) anyerror!void,
        DeinitComponents: *const fn (*anyopaque, *EngineContext) void,
        Deinit: *const fn (*anyopaque) void,
        StageDuplicate: *const fn (*anyopaque, *EngineContext, std.mem.Allocator, entity_t) anyerror!*anyopaque,
        HasComponent: *const fn (*anyopaque, entity_t) bool,
        RemoveComponent: *const fn (*anyopaque, *EngineContext, entity_t) void,
        clearAndFree: *const fn (*anyopaque) void,
        DestroyEntity: *const fn (*anyopaque, *EngineContext, entity_t) void,
        AddStaged: *const fn (*anyopaque, entity_t, *anyopaque) anyerror!void,
        DeinitStaged: *const fn (*anyopaque, *EngineContext, *anyopaque) void,
        CloneStaged: *const fn (*anyopaque, *EngineContext, std.mem.Allocator, *const anyopaque) anyerror!*anyopaque,
        CopyExactStaged: *const fn (*anyopaque, *EngineContext, std.mem.Allocator, *const anyopaque) anyerror!*anyopaque,
        CommitCopy: *const fn (*anyopaque, *EngineContext, u64, *anyopaque) void,
        MoveStaged: *const fn (std.mem.Allocator, *const anyopaque) anyerror!*anyopaque,
        MoveTo: *const fn (*anyopaque, *EngineContext, entity_t, *anyopaque, entity_t, LeaveHow) anyerror!void,
        SwapWith: *const fn (*anyopaque, entity_t, *anyopaque, entity_t) void,
    };
    return struct {
        const Self = @This();

        mPtr: *anyopaque,
        mVtable: *const VTab,
        /// zero sized: a tag, with no value to lose when one is added twice
        mIsTag: bool,

        pub fn Init(keep_allocator: std.mem.Allocator, comptime component_type: type) !Self {
            const internal_type = InternalComponentArray(entity_t, component_type);
            const impl = struct {
                fn CopyInto(ptr: *anyopaque, engine_context: *EngineContext, other_ptr: *anyopaque) anyerror!void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    const other = @as(*internal_type, @ptrCast(@alignCast(other_ptr)));
                    try self.CopyInto(engine_context, other);
                }
                fn DeinitComponents(ptr: *anyopaque, engine_context: *EngineContext) void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    self.DeinitComponents(engine_context);
                }
                fn Deinit(ptr: *anyopaque) void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    const array_keep = self.mArrayKeep;
                    self.Deinit();
                    self.mMemory.Detach();
                    array_keep.destroy(self);
                }
                fn StageDuplicate(ptr: *anyopaque, engine_context: *EngineContext, arena: std.mem.Allocator, original_entity_id: entity_t) anyerror!*anyopaque {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    return try self.StageDuplicate(engine_context, arena, original_entity_id);
                }
                fn HasComponent(ptr: *anyopaque, entityID: entity_t) bool {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    return self.HasComponent(entityID);
                }
                fn RemoveComponent(ptr: *anyopaque, engine_context: *EngineContext, entityID: entity_t) void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    self.RemoveComponent(engine_context, entityID);
                }
                fn clearAndFree(ptr: *anyopaque) void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    self.clearAndFree();
                }
                fn DestroyEntity(ptr: *anyopaque, engine_context: *EngineContext, entity_id: entity_t) void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    self.DestroyEntity(engine_context, entity_id);
                }
                fn AddStaged(ptr: *anyopaque, entity_id: entity_t, staged: *anyopaque) anyerror!void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    try self.AddStaged(entity_id, staged);
                }
                fn DeinitStaged(ptr: *anyopaque, engine_context: *EngineContext, staged: *anyopaque) void {
                    internal_type.DeinitStaged(ptr, engine_context, staged);
                }
                fn CopyExactStaged(ptr: *anyopaque, engine_context: *EngineContext, arena: std.mem.Allocator, source: *const anyopaque) anyerror!*anyopaque {
                    return try internal_type.CopyExactStaged(ptr, engine_context, arena, source);
                }
                fn MoveTo(ptr: *anyopaque, engine_context: *EngineContext, entity_id: entity_t, other: *anyopaque, other_id: entity_t, how: LeaveHow) anyerror!void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    try self.MoveTo(engine_context, entity_id, @ptrCast(@alignCast(other)), other_id, how);
                }
                fn SwapWith(ptr: *anyopaque, entity_id: entity_t, other: *anyopaque, other_id: entity_t) void {
                    const self = @as(*internal_type, @ptrCast(@alignCast(ptr)));
                    self.SwapWith(entity_id, @ptrCast(@alignCast(other)), other_id);
                }
                fn CloneStaged(ptr: *anyopaque, engine_context: *EngineContext, arena: std.mem.Allocator, source: *const anyopaque) anyerror!*anyopaque {
                    return try internal_type.CloneStaged(ptr, engine_context, arena, source);
                }
            };

            const new_component_array = try keep_allocator.create(internal_type);
            new_component_array.* = .{ .mKeep = keep_allocator, .mValueKeep = keep_allocator, .mArrayKeep = keep_allocator };
            //a node of its own under its ECS's, when the ECS has one: the array's struct is its ECS's memory, so the node's
            //size is nothing
            if (MemoryNode.FromAllocator(keep_allocator)) |parent| {
                new_component_array.mMemory.Init(parent.Context(), component_type.Name);
                new_component_array.mMemory.Attach(parent, 0, false);
                new_component_array.mKeep = new_component_array.mMemory.Keep();
                new_component_array.mValueKeep = new_component_array.mKeep;
            }

            return Self{
                .mPtr = new_component_array,
                .mIsTag = @sizeOf(component_type) == 0,
                .mVtable = &.{
                    .CopyInto = impl.CopyInto,
                    .DeinitComponents = impl.DeinitComponents,
                    .Deinit = impl.Deinit,
                    .StageDuplicate = impl.StageDuplicate,
                    .HasComponent = impl.HasComponent,
                    .RemoveComponent = impl.RemoveComponent,
                    .clearAndFree = impl.clearAndFree,
                    .DestroyEntity = impl.DestroyEntity,
                    .AddStaged = impl.AddStaged,
                    .DeinitStaged = impl.DeinitStaged,
                    .CloneStaged = impl.CloneStaged,
                    .CopyExactStaged = impl.CopyExactStaged,
                    .CommitCopy = internal_type.CommitCopy,
                    .MoveStaged = internal_type.MoveStaged,
                    .MoveTo = impl.MoveTo,
                    .SwapWith = impl.SwapWith,
                },
            };
        }

        /// `other` has to be the array at the same index of another ComponentManager, so that both
        /// hold the same component type behind their erased pointers.
        pub fn CopyInto(self: Self, engine_context: *EngineContext, other: Self) anyerror!void {
            try self.mVtable.CopyInto(self.mPtr, engine_context, other.mPtr);
        }
        /// Runs every component's Deinit, leaving the storage in place
        pub fn DeinitComponents(self: Self, engine_context: *EngineContext) void {
            self.mVtable.DeinitComponents(self.mPtr, engine_context);
        }
        /// Frees the storage and the array itself, DeinitComponents has to have run first
        pub fn Deinit(self: Self) void {
            self.mVtable.Deinit(self.mPtr);
        }
        /// A copy of the entity's component in `arena`, cloned if the type has a Clone
        pub fn StageDuplicate(self: Self, engine_context: *EngineContext, arena: std.mem.Allocator, original_entity_id: entity_t) anyerror!*anyopaque {
            return try self.mVtable.StageDuplicate(self.mPtr, engine_context, arena, original_entity_id);
        }
        pub fn RemoveComponent(self: Self, engine_context: *EngineContext, entityID: entity_t) void {
            self.mVtable.RemoveComponent(self.mPtr, engine_context, entityID);
        }
        /// Moves the entity's component onto `other_id` of `other`, the array of the same type in an ECS of the same kind
        pub fn MoveTo(self: Self, engine_context: *EngineContext, entity_id: entity_t, other: Self, other_id: entity_t, how: LeaveHow) anyerror!void {
            try self.mVtable.MoveTo(self.mPtr, engine_context, entity_id, other.mPtr, other_id, how);
        }
        /// Swaps the entity's component with `other_id`'s in `other`, as MoveTo's
        pub fn SwapWith(self: Self, entity_id: entity_t, other: Self, other_id: entity_t) void {
            self.mVtable.SwapWith(self.mPtr, entity_id, other.mPtr, other_id);
        }
        pub fn HasComponent(self: Self, entityID: entity_t) bool {
            return self.mVtable.HasComponent(self.mPtr, entityID);
        }
        /// Frees the storage, DeinitComponents has to have run first
        pub fn clearAndFree(self: Self) void {
            self.mVtable.clearAndFree(self.mPtr);
        }
        pub fn DestroyEntity(self: Self, engine_context: *EngineContext, entity_id: entity_t) void {
            self.mVtable.DestroyEntity(self.mPtr, engine_context, entity_id);
        }
        /// Copies a staged component (see ECSManager.AddComponent) onto the entity. `staged` has to point at a
        /// value of this array's component type.
        pub fn AddStaged(self: Self, entity_id: entity_t, staged: *anyopaque) anyerror!void {
            try self.mVtable.AddStaged(self.mPtr, entity_id, staged);
        }
        /// Deinitializes a staged component that will never be added. `staged` has to point at a value of this
        /// array's component type.
        pub fn DeinitStaged(self: Self, engine_context: *EngineContext, staged: *anyopaque) void {
            self.mVtable.DeinitStaged(self.mPtr, engine_context, staged);
        }
        /// The value at `source`, of this array's type, moved into `arena`: a plain copy that now owns what it owned
        pub fn MoveStaged(self: Self, arena: std.mem.Allocator, source: *const anyopaque) anyerror!*anyopaque {
            return try self.mVtable.MoveStaged(arena, source);
        }
        /// How a transaction copies this array's components in, puts them back and drops them (Transaction.Copy).
        /// Pointers into the engine's own code, made when the ECS was: a script DLL's copy of the ECS code goes through
        /// these rather than compiling every component type's Clone and Deinit itself
        pub fn CopyFns(self: Self) Transaction.CopyFns {
            return .{ .mClone = self.mVtable.CopyExactStaged, .mCommit = self.mVtable.CommitCopy, .mDiscard = self.mVtable.DeinitStaged };
        }
        /// A copy of a staged component in `arena`, cloned if the type has a Clone. `source` has to point at a value
        /// of this array's component type.
        pub fn CloneStaged(self: Self, engine_context: *EngineContext, arena: std.mem.Allocator, source: *const anyopaque) anyerror!*anyopaque {
            return try self.mVtable.CloneStaged(self.mPtr, engine_context, arena, source);
        }
    };
}
