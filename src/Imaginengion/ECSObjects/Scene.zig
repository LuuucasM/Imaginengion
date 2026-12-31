const std = @import("std");
const WorldManager = @import("../Core/WorldManager.zig");

const ECSManagerScenes = WorldManager.ECSManagerScenes;
const ECSManagerEntities = WorldManager.ECSManagerEntities;
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneUUIDComponent = SceneComponents.UUIDComponent;
const SceneScriptComponent = SceneComponents.ScriptComponent;
const SceneComponent = SceneComponents.SceneComponent;
const StackPosComponent = SceneComponents.StackPosComponent;
const SceneNameComponent = SceneComponents.NameComponent;
const TagComponents = @import("../ECSComponents/Shared/TagComponents.zig");
pub const LayerType = TagComponents.LayerType;
const GameLayerTag = TagComponents.GameLayerTag;
const OverlayLayerTag = TagComponents.OverlayLayerTag;
const EntityUUIDComponent = EntityComponents.UUIDComponent;
const EntityNameComponent = EntityComponents.NameComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const TransformComponent = EntityComponents.TransformComponent;
const EntityScriptComponent = EntityComponents.ScriptComponent;
const Entity = @import("Entity.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const ChildType = @import("../ECS/ECSManager.zig").ChildType;
const SceneParentComponent = @import("../ECS/Components.zig").ParentComponent(Type);
const SceneChildComponent = @import("../ECS/Components.zig").ChildComponent(Type);
const PathType = @import("../ECSManagers/AManager.zig").PathType;
const Assets = @import("../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const OnSceneStartScript = SceneComponents.OnSceneStartScript;
const SceneOnGameTick = SceneComponents.OnGameTickScript;
const NewEntityConfig = Entity.CreateConfig;
const ECSCore = @import("ECSObject.zig").Core;
const AssetHandle = @import("AssetHandle.zig");

const Core = ECSCore(Scene);

pub const CreateConfig = struct {
    bAddSceneUUID: bool,
    bAddSceneName: bool,
};

pub const DefaultConfig: CreateConfig = .{
    .bAddSceneName = true,
    .bAddSceneUUID = true,
};

/// Nothing added, for objects whose components all come from somewhere else (e.g. a file)
pub const BlankConfig: CreateConfig = .{
    .bAddSceneName = false,
    .bAddSceneUUID = false,
};

/// A script child (see Core.AddScript): no UUID, nothing looks one up and it is saved as its ScriptComponent alone
pub const ScriptConfig: CreateConfig = .{
    .bAddSceneName = true,
    .bAddSceneUUID = false,
};

pub const Type = u32;
pub const NullObject: Type = std.math.maxInt(Type);
const Scene = @This();

pub const uninit: Scene = .{
    .mID = NullObject,
    .mManager = undefined,
};

mID: Type,
mManager: *WorldManager,

//===================for the scenes==============================================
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

pub const GetUUID = Core.GetUUID;

pub const GetWorld = Core.GetWorld;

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

pub const Delete = Core.Delete;

pub const SetTmpl = Core.SetTmpl;
pub const NewTmplShell = Core.NewTmplShell;

pub const Fill = Core.Fill;


pub const MakeTmpl = Core.MakeTmpl;

pub const Duplicate = Core.Duplicate;

/// A child that isn't in the scene stack: it only holds more components for this scene, and can't have entities
pub const CreateChild = Core.CreateChild;

/// A child in the scene stack, on top of the scenes in its layer: a regular scene, entities and all, that goes when this
/// one does. Its layer needn't be this scene's
pub fn CreateStackedChild(self: Scene, engine_context: *EngineContext, layer_type: LayerType, config: CreateConfig) !Scene {
    return try self.mManager.mSManager.CreateStackedChild(engine_context, self.mID, layer_type, config);
}

pub const GetIterator = Core.GetIterator;

pub fn GetSceneComponent(self: Scene) SceneComponent {
    return self.mManager.mSManager.GetSceneComponent(self.mID);
}

//TODO: move to SManager
//pub fn CreateSceneConfig(self: *Scene, engine_context: *EngineContext, config: NewSceneConfig) !void {
//    if (config.bAddSceneUUID) {
//        const io_source = std.Random.IoSource{ .io = engine_context.Io() };
//        const new_random = io_source.interface();
//        const uuid_component = SceneUUIDComponent{ .ID = new_random.int(u64) };
//        _ = try self.AddComponent(engine_context, uuid_component);
//        try self.mManager.AddUUID(engine_context.Keep(), uuid_component.ID, self.mID);
//    }
//    if (config.bAddSceneName) {
//        var scene_name_component: SceneNameComponent = .empty;
//        _ = try scene_name_component.mName.print(engine_context.Keep(), "New Scene", .{});
//
//        _ = try self.AddComponent(engine_context, scene_name_component);
//    }
//}

/// Adds a script child running the script `new_script_handle`, with its own variables and the tags for its hooks
/// (see Core.AddScript)
pub fn AddScript(self: Scene, engine_context: *EngineContext, new_script_handle: AssetHandle) !void {
    _ = try Core.AddScript(self, engine_context, new_script_handle);
}

pub const AddComponentScript = Core.AddComponentScript;

pub const IsActive = Core.IsActive;
pub const Invalidate = Core.Invalidate;

/// Whether it is in the scene stack, so has a layer and can have entities. A child scene made with CreateChild isn't: it
/// only holds more components for its parent (a second sound, an action port)
pub fn IsInStack(self: Scene) bool {
    return self.HasComponent(StackPosComponent);
}

/// The layer this scene is drawn in, from its layer tag. Every scene in the stack has one: it is added
/// with the SceneComponent (SManager.CreateScene) or read from the scene's file or template
pub fn GetLayer(self: Scene) LayerType {
    if (self.HasComponent(OverlayLayerTag)) return .OverlayLayer;
    std.debug.assert(self.HasComponent(GameLayerTag));
    return .GameLayer;
}
pub const IsIDValid = Core.IsIDValid;
pub const Eq = Core.Eq;
pub const MoveBefore = Core.MoveBefore;
pub const SetParent = Core.SetParent;
pub const GetParent = Core.GetParent;
pub const IsInside = Core.IsInside;
pub const GetMainObject = Core.GetMainObject;
pub const PushAction = Core.PushAction;
//===================END for the scenes==============================================

//======================for the entities in the scenes=====================================

/// A new top level entity of this scene. error.SceneNotInStack for a scene that can't have any (IsInStack)
pub fn CreateEntity(self: Scene, engine_context: *EngineContext, new_entity_config: NewEntityConfig) !Entity {
    if (!self.IsInStack()) return error.SceneNotInStack;
    var new_entity = try self.mManager.mEManager.CreateEntity(engine_context, new_entity_config);
    _ = try new_entity.AddComponent(engine_context, EntitySceneComponent{ .mScene = self });
    //an entity is in its scene's layer, see GameLayerTag
    switch (self.GetLayer()) {
        .GameLayer => _ = try new_entity.AddComponent(engine_context, GameLayerTag{}),
        .OverlayLayer => _ = try new_entity.AddComponent(engine_context, OverlayLayerTag{}),
    }
    return new_entity;
}

/// Loads an entity file as a new top level entity of this scene. Blank, every component comes from the file
pub fn LoadEntity(self: Scene, engine_context: *EngineContext, rel_path: []const u8, path_type: PathType) !Entity {
    const new_entity = try self.CreateEntity(engine_context, Entity.BlankConfig);
    try engine_context.mSerializer.DeserializeECSObj(engine_context, new_entity, rel_path, path_type, .Text);
    return new_entity;
}

/// The entity with UUID `uuid` if the world has one loaded (in any scene, not only this one), otherwise the file at
/// `rel_path` loaded into this scene as LoadEntity does. See WorldManager.LoadOrGet
pub fn LoadOrGetEntity(self: Scene, engine_context: *EngineContext, uuid: u64, rel_path: []const u8, path_type: PathType) !Entity {
    if (self.GetWorld().GetObjectByUUID(Entity, uuid)) |entity| return entity;
    const entity = try self.LoadEntity(engine_context, rel_path, path_type);
    if (entity.GetUUID() != uuid) {
        std.log.warn("LoadOrGetEntity: {s} has UUID {d}, not {d}, so it is loaded again each call", .{ rel_path, entity.GetUUID(), uuid });
    }
    return entity;
}

/// A new top level entity that is a copy of the template `tmpl` (a handle to an EntityAsset), with a transform of
/// its own for where it goes. It has no UUID and takes the template's name. See Core.Fill
pub fn Spawn(self: Scene, engine_context: *EngineContext, tmpl: AssetHandle) !Entity {
    const entity = try self.CreateEntity(engine_context, .{ .bAddUUID = false, .bAddName = false, .bAddTransform = true });
    errdefer entity.Delete(engine_context) catch {};
    try entity.SetTmpl(engine_context, tmpl);
    return entity;
}

pub fn GetEntity(self: Scene, entity_id: Entity.Type) Entity {
    return Entity{ .mID = entity_id, .mManager = self.mManager };
}

pub fn GetEntityGroup(self: Scene, scratch_allocator: std.mem.Allocator, comptime query: GroupQuery) !std.ArrayList(Entity.Type) {
    var entity_list = try self.mManager.mEManager.GetGroup(scratch_allocator, query);
    self.FilterEntityByScene(&entity_list);
    return entity_list;
}

fn FilterEntityByScene(self: Scene, entity_result_list: *std.ArrayList(Entity.Type)) void {
    if (entity_result_list.items.len == 0) return;

    var end_index: usize = entity_result_list.items.len;
    var i: usize = 0;

    while (i < end_index) {
        const entity = self.GetEntity(entity_result_list.items[i]);
        //a script child has none: it isn't in a scene itself, its owner is
        const scene_component = entity.GetComponent(EntitySceneComponent);

        if (scene_component == null or scene_component.?.mScene.mID != self.mID) {
            entity_result_list.items[i] = entity_result_list.items[end_index - 1];
            end_index -= 1;
        } else {
            i += 1;
        }
    }

    //scratch memory, thrown away with the list, so its capacity is kept
    entity_result_list.items.len = end_index;
}
//======================for the entities in the scenes=====================================
