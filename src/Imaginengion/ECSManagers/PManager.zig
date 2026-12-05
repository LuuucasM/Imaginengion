const std = @import("std");

const ECSManager = @import("../ECS/ECSManager.zig").ECSManager;
const EventManager = @import("../Events/EventManager.zig");
const EventResult = EventManager.EventResult;
const EventData = @import("../Events/PManagerData.zig");
const ECSEventData = @import("../Events/ECSEventData.zig");

const Player = @import("../ECSObjects/Player.zig");
const PComponents = @import("../ECSComponents/PComponents.zig");
const NameComponent = PComponents.NameComponent;
const UUIDComponent = PComponents.UUIDComponent;
const RenderComponent = PComponents.RenderTargetComponent;
const PossessComponent = PComponents.PossessComponent;
const PComponentsList = PComponents.ComponentsList;
const ECSCore = @import("Manager.zig").Core;
const UUIDMap = @import("Manager.zig").UUIDMap;

const EngineContext = @import("../Core/EngineContext.zig");

pub const ECSManagerT = ECSManager(Player.Type, &PComponentsList, "PlayerECS");
pub const EventManagerT = EventManager.EventManager(EventData);

const PManager = @This();

const Core = ECSCore(PManager);

pub const empty: PManager = .{
    .mECSManager = .empty,
    .mEventManager = .empty,
    .mUUIDToWorldID = .empty,
};

mECSManager: ECSManagerT,
mEventManager: EventManagerT,

mUUIDToWorldID: UUIDMap(Player.Type),

pub const CreatePlayer = Core.CreateObj;

pub const DeletePlayer = Core.DeleteObj;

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

pub const LoadPlayer = Core.LoadObject;

pub const Copy = Core.Copy;

pub fn ProcessEvents(self: *PManager, comptime event_data: type, comptime event_category: event_data.EventCategories, engine_context: *EngineContext, callback_list: *std.DoublyLinkedList) !void {
    if (event_data == EventData) {
        var callback = EventManagerT.EventCallback{
            .mCtx = self,
            .mCallbackFn = struct {
                fn thunk(ctx: *anyopaque, ec: *EngineContext, event: *const event_data.EventT) anyerror!EventResult {
                    return @as(*PManager, @ptrCast(@alignCast(ctx))).OnManagerEvents(ec, event.*);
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
        std.log.err("PManager.ProcessEvents does not currently handle processing events of type {s}", .{@typeName(event_data)});
    }
}

pub fn ProcessConfig(self: PManager, engine_context: *EngineContext, player_id: Player.Type, config: Player.CreateConfig) !void {
    if (config.bAddUUIDComponent) {
        _ = try self.mECSManager.AddComponentSync(engine_context, player_id, PComponents.UUIDComponent.empty);
    }
    if (config.bAddNameComponent) {
        const name_component = try self.mECSManager.AddComponentSync(engine_context, player_id, PComponents.NameComponent.empty);
        name_component.mName.appendSlice(self.mECSManager.KeepFor(NameComponent), "New Game Context");
    }
}

pub fn OnManagerEvents(_: *PManager, _: *EngineContext, event: EventData.EventT) anyerror!EventResult {
    switch (event) {
        .Default => unreachable,
    }
    return .Continue;
}

pub fn ApplyConfig(self: *PManager, engine_context: *EngineContext, player_id: Player.Type, config: Player.CreateConfig) !void {
    if (config.bAddNameComponent) {
        var name_component: NameComponent = .empty;
        try name_component.mName.appendSlice(self.mECSManager.KeepFor(NameComponent), "New Player");
        _ = try self.AddComponent(engine_context, player_id, name_component);
    }
    if (config.bAddUUIDComponent) {
        const io_source = std.Random.IoSource{ .io = engine_context.Io() };
        const new_random = io_source.interface();
        const new_uuid_component = try self.AddComponent(engine_context, player_id, UUIDComponent{ .ID = new_random.int(u64) });
        try self.AddUUID(self.mECSManager.Keep(), new_uuid_component.ID, player_id);
    }
    if (config.bAddRenderComponent) {
        //with no texture yet: the first fit to the size it is drawn at makes one
        _ = try self.AddComponent(engine_context, player_id, RenderComponent{});
    }
    if (config.bAddPossessComponent) {
        _ = try self.AddComponent(engine_context, player_id, PossessComponent{});
    }
}
