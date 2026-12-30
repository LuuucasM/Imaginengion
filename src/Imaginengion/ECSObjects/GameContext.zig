const std = @import("std");
pub const Type = u32;
pub const NullObject: Type = std.math.maxInt(Type);

const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const GameContextParentComponent = @import("../ECS/Components.zig").ParentComponent(Type);
const GameContextChildComponent = @import("../ECS/Components.zig").ChildComponent(Type);
const ChildType = @import("../ECS/ECSManager.zig").ChildType;
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");
const UUIDComponent = GameContextComponents.UUIDComponent;
const NameComponent = GameContextComponents.NameComponent;
const ScriptComponent = GameContextComponents.ScriptComponent;
const PathType = @import("../ECSManagers/AManager.zig").PathType;
const ScriptAsset = @import("../ECSComponents/AComponents.zig").ScriptAsset;
const GameContext = @This();
const ECSCore = @import("ECSObject.zig").Core;
const AssetHandle = @import("AssetHandle.zig");

const Core = ECSCore(GameContext);

pub const CreateConfig = struct {
    bAddUUIDComponent: bool,
    bAddNameComponent: bool,
};

pub const DefaultConfig: CreateConfig = .{
    .bAddUUIDComponent = true,
    .bAddNameComponent = true,
};

/// Nothing added, for objects whose components all come from somewhere else (e.g. a file)
pub const BlankConfig: CreateConfig = .{
    .bAddUUIDComponent = false,
    .bAddNameComponent = false,
};

/// A script child (see Core.AddScript): no UUID, nothing looks one up and it is saved as its ScriptComponent alone
pub const ScriptConfig: CreateConfig = .{
    .bAddUUIDComponent = false,
    .bAddNameComponent = true,
};

pub const uninit: GameContext = .{
    .mID = NullObject,
    .mManager = undefined,
};

mID: Type,
mManager: *WorldManager,

pub const AddComponent = Core.AddComponent;

pub const RemoveComponent = Core.RemoveComponent;
pub const RemoveComponentSync = Core.RemoveComponentSync;

pub const GetComponent = Core.GetComponent;
pub const GetComponentMut = Core.GetComponentMut;
/// Its DataComponent's values as the data file's struct, null if it has none of that struct (see Core.GetData)
pub const GetData = Core.GetData;
pub const GetDataMut = Core.GetDataMut;

pub const HasComponent = Core.HasComponent;
pub const KeepFor = Core.KeepFor;

pub const GetName = Core.GetName;
pub const SetName = Core.SetName;

pub const PlayAudio = Core.PlayAudio;
pub const StopAudio = Core.StopAudio;
pub const GameStep = Core.GameStep;
pub const AlwaysStep = Core.AlwaysStep;
pub const IsKeyHeld = Core.IsKeyHeld;
pub const IsMouseHeld = Core.IsMouseHeld;
pub const MouseMoved = Core.MouseMoved;
pub const MouseScrolled = Core.MouseScrolled;
pub const Random = Core.Random;
pub const SeedRandom = Core.SeedRandom;
pub const After = Core.After;
pub const Every = Core.Every;

pub const Duplicate = Core.Duplicate;

pub const GetUUID = Core.GetUUID;

pub const GetWorld = Core.GetWorld;

pub const Delete = Core.Delete;

pub const SetTmpl = Core.SetTmpl;
pub const NewTmplShell = Core.NewTmplShell;

pub const Fill = Core.Fill;


pub const MakeTmpl = Core.MakeTmpl;

pub const GetIterator = Core.GetIterator;

pub const IsActive = Core.IsActive;

pub const IsIDValid = Core.IsIDValid;
pub const Eq = Core.Eq;
pub const MoveBefore = Core.MoveBefore;
pub const SetParent = Core.SetParent;
pub const GetParent = Core.GetParent;
pub const GetMainObject = Core.GetMainObject;
pub const PushAction = Core.PushAction;

pub const Invalidate = Core.Invalidate;

pub const CreateChild = Core.CreateChild;

/// Adds a script child running the script `new_script_handle`, with its own variables and the tags for its hooks
/// (see Core.AddScript)
pub fn AddScript(self: GameContext, engine_context: *EngineContext, new_script_handle: AssetHandle) !void {
    _ = try Core.AddScript(self, engine_context, new_script_handle);
}

pub const AddComponentScript = Core.AddComponentScript;

//TODO: move to GCManager
//pub fn CreateGameContextConfig(self: *GameContext, engine_context: *EngineContext, config: NewGameContextConfig) !void {
//    if (config.bAddUUIDComponent) {
//        const io_source = std.Random.IoSource{ .io = engine_context.Io() };
//        const new_random = io_source.interface();
//        const new_uuid_component = try self.AddComponent(engine_context, UUIDComponent{ .ID = new_random.int(u64) });
//        try self.mWorldManager.AddUUID(engine_context.Keep(), new_uuid_component.ID, self.mEntityID);
//    }
//    if (config.bAddNameComponent) {
//        var new_name_component: NameComponent = .empty;
//        _ = try new_name_component.mName.print(engine_context.Keep(), "New Entity", .{});
//        _ = try self.AddComponent(engine_context, new_name_component);
//    }
//}
