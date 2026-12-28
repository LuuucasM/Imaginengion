const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const TransformSystem = @import("TransformSystem.zig");
const PhysicsStepSystem = @import("PhysicsStepSystem.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const CollisionManager = @import("CollisionManager.zig");

const EventData = @import("../Events/PhysicsEventData.zig");
pub const EventManagerT = @import("../Events/EventManager.zig").EventManager(EventData);

const Tracy = @import("../Core/Tracy.zig");

const PhysicsManager = @This();

/// What the steps have to report, e.g. the collisions that began. Nothing in here listens to it:
/// whoever steps the world processes it afterwards, see ProcessEvents
mEventManager: EventManagerT = .empty,

_CollisionManager: CollisionManager = .empty,

pub fn Init(self: *PhysicsManager, keep_allocator: std.mem.Allocator) !void {
    try self._CollisionManager.Init(keep_allocator);
}

pub fn Deinit(self: *PhysicsManager, keep_allocator: std.mem.Allocator) void {
    const zone = Tracy.ZoneInit("PhysicsManager::Deinit", @src());
    defer zone.Deinit();
    self._CollisionManager.Deinit(keep_allocator);
    self.mEventManager.Deinit(keep_allocator);
}

/// Points this manager's events at the engine-wide synchronous listener
pub fn SetSyncCallback(self: *PhysicsManager, ctx: anytype, comptime handler: anytype) void {
    self.mEventManager.SetSyncCallback(ctx, handler);
}

/// Hands the events queued in a category to the caller's listeners, then empties it
pub fn ProcessEvents(self: *PhysicsManager, comptime event_category: EventData.EventCategories, engine_context: *EngineContext, callback_list: *std.DoublyLinkedList) !void {
    try self.mEventManager.ProcessCategory(event_category, engine_context, callback_list.*);
    //this manager is always its world's mPhysicsManager
    const world: *WorldManager = @alignCast(@fieldParentPtr("mPhysicsManager", self));
    self.mEventManager.ClearCategory(world.Keep(), event_category, .ClearRetainingCapacity);
}

/// Drops everything carried from one step to the next: which pairs were touching,
/// and any events not processed yet. For when the owning world's entities are cleared out or replaced,
/// since their ids then mean different objects
pub fn Reset(self: *PhysicsManager, keep_allocator: std.mem.Allocator) void {
    self._CollisionManager.Reset(keep_allocator);
    self.mEventManager.EventsReset(keep_allocator, .ClearRetainingCapacity);
}

/// One fixed step, as long as the world's rates say (WorldClocks.Rates): the substeps, then the forces applied for the step
/// are let go of. Once a game step, after the scripts that push things (WorldManager.StepPhysics). world_manager is the
/// world that owns this PhysicsManager
pub fn Step(self: *PhysicsManager, engine_context: *EngineContext, world_manager: *WorldManager) !void {
    const zone = Tracy.ZoneInit("PhysicsManager::Step", @src());
    defer zone.Deinit();
    std.debug.assert(self == &world_manager.mPhysicsManager);
    //what the scripts moved or turned, so the step starts from it. A local constant force reads the rotation
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world_manager});
    try engine_context.mSystems.RunSystem(PhysicsStepSystem, engine_context, .{world_manager});
}
