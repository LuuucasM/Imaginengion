const std = @import("std");

const ECSManager = @import("../ECS/ECSManager.zig").ECSManager;
const EventManager = @import("../Events/EventManager.zig");
const EventResult = EventManager.EventResult;
const EventData = @import("../Events/GCManagerData.zig");
const ECSEventData = @import("../Events/ECSEventData.zig");

const GameContext = @import("../ECSObjects/GameContext.zig");
const GCComponents = @import("../ECSComponents/GCComponents.zig");
const NameComponent = GCComponents.NameComponent;
const UUIDComponent = GCComponents.UUIDComponent;
const GCComponentsList = GCComponents.ComponentsList;
const ECSCore = @import("Manager.zig").Core;
const UUIDMap = @import("Manager.zig").UUIDMap;

const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");

pub const ECSManagerT = ECSManager(GameContext.Type, &GCComponentsList, "GameContextECS");
pub const EventManagerT = EventManager.EventManager(EventData);

const GCManager = @This();

const Core = ECSCore(GCManager);

pub const empty: GCManager = .{
    .mECSManager = .empty,
    .mEventManager = .empty,
    .mUUIDToWorldID = .empty,
};

mECSManager: ECSManagerT,
mEventManager: EventManagerT,

mUUIDToWorldID: UUIDMap(GameContext.Type),

pub const CreateGameContext = Core.CreateObj;

pub const DeleteGameContext = Core.DeleteObj;

pub const AddComponent = Core.AddComponent;

pub const AddUUID = Core.AddUUID;

pub const clearAndFree = Core.clearAndFree;

pub const Deinit = Core.Deinit;

pub const GetComponent = Core.GetComponent;
pub const GetComponentMut = Core.GetComponentMut;

pub const RemoveComponent = Core.RemoveComponent;
pub const RemoveComponentSync = Core.RemoveComponentSync;

pub const GetGroup = Core.GetGroup;

pub const GetWorldID = Core.GetWorldID;

pub const HasComponent = Core.HasComponent;

pub const Init = Core.Init;

pub const SetSyncCallback = Core.SetSyncCallback;

pub const CreateChild = Core.CreateChild;

pub const IsActiveObj = Core.IsActiveObj;

pub const RemoveUUID = Core.RemoveUUID;

pub const SaveObject = Core.SaveObject;

pub const SaveObjectAs = Core.SaveObjectAs;

pub const LoadGameContext = Core.LoadObject;

pub const Copy = Core.Copy;

pub fn ProcessEvents(self: *GCManager, comptime event_data: type, comptime event_category: event_data.EventCategories, engine_context: *EngineContext, callback_list: *std.DoublyLinkedList) !void {
    if (event_data == EventData) {
        var callback = EventManagerT.EventCallback{
            .mCtx = self,
            .mCallbackFn = struct {
                fn thunk(ctx: *anyopaque, ec: *EngineContext, event: *const event_data.EventT) anyerror!EventResult {
                    return @as(*GCManager, @ptrCast(@alignCast(ctx))).OnManagerEvents(ec, event.*);
                }
            }.thunk,
        };
        //the list belongs to the caller, so ours comes off again on the way out
        callback_list.append(&callback.mNode);
        defer callback_list.remove(&callback.mNode);
        try self.mEventManager.ProcessCategory(event_category, engine_context, callback_list.*);
        self.mEventManager.ClearCategory(self.mECSManager.Keep(), event_category, .ClearRetainingCapacity);
    } else if (event_data == ECSEventData) {
        try self.mECSManager.ProcessEvents(engine_context);
    } else {
        std.log.err("GCManager.ProcessEvents does not currently handle processing events of type {s}", .{@typeName(event_data)});
    }
}

pub fn ProcessConfig(self: GCManager, engine_context: *EngineContext, gamecontext_id: GameContext.Type, config: GameContext.CreateConfig) !void {
    if (config.bAddUUIDComponent) {
        _ = try self.mECSManager.AddComponentSync(engine_context, gamecontext_id, GCComponents.UUIDComponent.empty);
    }
    if (config.bAddNameComponent) {
        const name_component = try self.mECSManager.AddComponentSync(engine_context, gamecontext_id, GCComponents.NameComponent.empty);
        name_component.mName.appendSlice(self.mECSManager.KeepFor(NameComponent), "New Game Context");
    }
}

pub fn OnManagerEvents(_: *GCManager, _: *EngineContext, event: EventData.EventT) anyerror!EventResult {
    switch (event) {
        .Default => unreachable,
    }
    return .Continue;
}

pub fn ApplyConfig(self: *GCManager, engine_context: *EngineContext, gamecontext_id: GameContext.Type, config: GameContext.CreateConfig) !void {
    if (config.bAddNameComponent) {
        var name_component: NameComponent = .empty;
        try name_component.mName.appendSlice(self.mECSManager.KeepFor(NameComponent), "New Game Context");
        _ = try self.AddComponent(engine_context, gamecontext_id, name_component);
    }
    if (config.bAddUUIDComponent) {
        const world: *WorldManager = @fieldParentPtr("mGCManager", self);
        const uuid = world.NewUUID(engine_context);
        _ = try self.AddComponent(engine_context, gamecontext_id, UUIDComponent{ .ID = uuid });
        try self.AddUUID(self.mECSManager.Keep(), uuid, gamecontext_id);
    }
}
