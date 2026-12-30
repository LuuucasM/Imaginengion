const std = @import("std");

const Scene = @import("../ECSObjects/Scene.zig");
const LayerType = @import("../ECSComponents/Scene/SceneComponent.zig").LayerType;
const PlatformUtils = @import("../PlatformUtils/PlatformUtils.zig");

const ECSManager = @import("../ECS/ECSManager.zig").ECSManager;
const EventManager = @import("../Events/EventManager.zig");
const EventResult = EventManager.EventResult;
const EventData = @import("../Events/SManagerData.zig");
const ECSEventData = @import("../Events/ECSEventData.zig");

const EngineContext = @import("../Core/EngineContext.zig");

const WorldManager = @import("../Core/WorldManager.zig");

const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const ECSCore = @import("Manager.zig").Core;
const UUIDMap = @import("Manager.zig").UUIDMap;

const SceneComponents = @import("../ECSComponents/SComponents.zig");
const SceneComponentsList = SceneComponents.ComponentsList;
const SceneComponent = SceneComponents.SceneComponent;
const UUIDComponent = SceneComponents.UUIDComponent;
const NameComponent = SceneComponents.NameComponent;
const SceneStackPos = SceneComponents.StackPosComponent;
//const SceneTransformComponent = SceneComponents.TransformComponent;
const SceneScriptComponent = SceneComponents.ScriptComponent;
const GameLayerTag = SceneComponents.GameLayerTag;
const OverlayLayerTag = SceneComponents.OverlayLayerTag;

const Entity = @import("../ECSObjects/Entity.zig");
const EComponents = @import("../ECSComponents/EComponents.zig");
const EntitySceneComponent = EComponents.EntitySceneComponent;
const EntityChildComponent = @import("../ECS/Components.zig").ChildComponent(Entity.Type);

pub const EventManagerT = EventManager.EventManager(EventData);

const Tracy = @import("../Core/Tracy.zig");

const NewSceneConfig = Scene.NewSceneConfig;

const SManager = @This();

const Core = ECSCore(SManager);

pub const ECSType = enum {
    Entities,
    Scenes,
    Players,
    GameContexts,
};

pub const ECSManagerT = ECSManager(Scene.Type, &SceneComponentsList, "SceneECS");

//scene stuff
pub const empty: SManager = .{
    .mECSManager = .empty,
    .mEventManager = .empty,
    .mGameLayerInsertIndex = 0,
    .mNumofLayers = 0,
    .mUUIDToWorldID = .empty,
};

mECSManager: ECSManagerT,
mEventManager: EventManagerT,

mUUIDToWorldID: UUIDMap(Scene.Type),

mGameLayerInsertIndex: usize,
mNumofLayers: usize,

pub const Init = Core.Init;

pub const SetSyncCallback = Core.SetSyncCallback;

pub const Deinit = Core.Deinit;

pub fn CreateScene(self: *SManager, engine_context: *EngineContext, layer_type: LayerType, config: Scene.CreateConfig) !Scene {
    const new_scene: Scene = try Core.CreateObj(self, engine_context, config);
    try self.PutInStack(engine_context, new_scene, layer_type);
    return new_scene;
}

/// A new scene under `parent_id` that is in the scene stack, so it can have entities like any other scene. CreateChild
/// makes one that isn't, which only holds more components for its parent
pub fn CreateStackedChild(self: *SManager, engine_context: *EngineContext, parent_id: Scene.Type, layer_type: LayerType, config: Scene.CreateConfig) !Scene {
    const new_scene: Scene = try Core.CreateChild(self, engine_context, parent_id, .Entity, config);
    try self.PutInStack(engine_context, new_scene, layer_type);
    return new_scene;
}

/// Gives a new scene its layer and its place in the stack
fn PutInStack(self: *SManager, engine_context: *EngineContext, new_scene: Scene, layer_type: LayerType) !void {
    _ = try new_scene.AddComponent(engine_context, SceneComponent{});
    //nothing else gives a new scene its layer, and the stack bookkeeping below reads it
    switch (layer_type) {
        .GameLayer => _ = try new_scene.AddComponent(engine_context, GameLayerTag{}),
        .OverlayLayer => _ = try new_scene.AddComponent(engine_context, OverlayLayerTag{}),
    }
    try self.InsertScene(engine_context, new_scene);
}

/// A scene with no components that is not in the scene stack yet, for scenes whose components all come from
/// a file: the file's layer tag slots it into the stack (GameLayerTag.PostParse)
pub fn CreateBlankScene(self: *SManager, engine_context: *EngineContext) !Scene {
    return try Core.CreateObj(self, engine_context, Scene.BlankConfig);
}

pub const DeleteScene = Core.DeleteObj;

pub const CreateChild = Core.CreateChild;

pub const AddComponent = Core.AddComponent;

pub const AddUUID = Core.AddUUID;

pub fn clearAndFree(self: *SManager, engine_context: *EngineContext) void {
    Core.clearAndFree(self, engine_context);
    self.mGameLayerInsertIndex = 0;
    self.mNumofLayers = 0;
    self.StackChanged();
}

/// The scene stack's order changed, which is the order game event handlers hear events in, see
/// WorldManager.mEventHandlersVersion
fn StackChanged(self: *SManager) void {
    const world: *WorldManager = @fieldParentPtr("mSManager", self);
    world.mEventHandlersVersion +%= 1;
}

pub const GetComponent = Core.GetComponent;
pub const GetComponentMut = Core.GetComponentMut;

pub const RemoveComponent = Core.RemoveComponent;
pub const RemoveComponentSync = Core.RemoveComponentSync;

pub const GetGroup = Core.GetGroup;

pub const GetWorldID = Core.GetWorldID;

pub const HasComponent = Core.HasComponent;

pub const IsActiveObj = Core.IsActiveObj;

pub const RemoveUUID = Core.RemoveUUID;

pub const SaveObject = Core.SaveObject;

pub const SaveObjectAs = Core.SaveObjectAs;

pub const LoadScene = Core.LoadObject;

pub fn Copy(self: *SManager, engine_context: *EngineContext, other: *SManager) !void {
    try Core.Copy(self, engine_context, other);
    other.mNumofLayers = self.mNumofLayers;
    other.mGameLayerInsertIndex = self.mGameLayerInsertIndex;
    other.StackChanged();
}

pub fn GetSceneComponent(self: *SManager, scene_id: Scene.Type) *SceneComponent {
    return self.mECSManager.GetComponent(SceneComponent, scene_id).?;
}

pub fn ProcessEvents(self: *SManager, comptime event_data: type, comptime event_category: event_data.EventCategories, engine_context: *EngineContext, callback_list: *std.DoublyLinkedList) !void {
    if (event_data == EventData) {
        var callback = EventManagerT.EventCallback{
            .mCtx = self,
            .mCallbackFn = struct {
                fn thunk(ctx: *anyopaque, ec: *EngineContext, event: *const event_data.EventT) anyerror!EventResult {
                    return @as(*SManager, @ptrCast(@alignCast(ctx))).OnManagerEvents(ec, event.*);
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
        std.log.err("SManager.ProcessEvents does not currently handle processing events of type {s}", .{@typeName(event_data)});
    }
}

/// Deletes a scene, from Scene.Delete through Core.DeleteObj: the entities and stack slots of it and every scene under
/// it, then the scene itself, which takes the scenes under it along. Each of those deletes waits if it has to (see
/// ECSManager.DestroyEntity), the stack slots are given up right away
pub fn DestroyScene(self: *SManager, engine_context: *EngineContext, scene: Scene) !void {
    try self.EmptyScene(engine_context, scene);
    try self.mECSManager.DestroyEntity(engine_context, scene.mID);
}

/// Deletes the entities of a scene and of every scene under it, and gives up their stack slots
fn EmptyScene(self: *SManager, engine_context: *EngineContext, scene: Scene) anyerror!void {
    var child_iter = scene.GetIterator(.Child);
    while (child_iter.next()) |child| try self.EmptyScene(engine_context, child);

    //the scene's entities are not its ECS children, they point at it through EntitySceneComponent.
    //only the top level ones are deleted here, the ECS takes everything below them along
    const EntitySceneQuery = GroupQuery{ .Component = EntitySceneComponent };
    const EntityChildQuery = GroupQuery{ .Component = EntityChildComponent };
    const root_entities = try scene.GetEntityGroup(engine_context.Scratch(), .{
        .Not = .{
            .mFirst = &EntitySceneQuery,
            .mSecond = &EntityChildQuery,
        },
    });
    for (root_entities.items) |entity_id| {
        try scene.GetEntity(entity_id).Delete(engine_context);
    }

    //while the scene still has its stack position to close the gap with
    try self.RemoveScene(engine_context.Scratch(), scene);
}

pub fn OnManagerEvents(_: *SManager, _: *EngineContext, event: EventData.EventT) anyerror!EventResult {
    switch (event) {
        .Default => unreachable,
    }
    return .Continue;
}

/// Moves the scene to `move_to_pos` in the stack, or as near as its layer goes, and gives it a priority that keeps it
/// there when it is saved and loaded (KeepPlace)
pub fn MoveScene(self: *SManager, scratch_allocator: std.mem.Allocator, scene_layer: Scene, move_to_pos: usize) !void {
    const layer = scene_layer.GetLayer();
    const stack_pos_component = scene_layer.GetComponentMut(SceneStackPos).?;
    const current_pos = stack_pos_component.mPosition;

    var new_pos: usize = 0;
    if (layer == .OverlayLayer and move_to_pos < self.mGameLayerInsertIndex) {
        new_pos = self.mGameLayerInsertIndex;
    } else if (layer == .GameLayer and move_to_pos >= self.mGameLayerInsertIndex) {
        new_pos = self.mGameLayerInsertIndex - 1;
    } else {
        new_pos = move_to_pos;
    }

    if (new_pos == current_pos) {
        return;
    } else if (new_pos < current_pos) {
        //we are moving the scene down in position so we need to move everything between new_pos and current_pos up 1 position
        const scene_stack_pos_list = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = SceneStackPos });

        for (scene_stack_pos_list.items) |list_scene_id| {
            const scene_stack_pos_component = self.mECSManager.GetComponentMut(SceneStackPos, list_scene_id).?;
            if (scene_stack_pos_component.mPosition >= new_pos and scene_stack_pos_component.mPosition < current_pos) {
                scene_stack_pos_component.mPosition += 1;
            }
        }
    } else {
        //we are moving the scene up in position so we need to move everything between current_pos and new_pos down 1 position
        const scene_stack_pos_list = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = SceneStackPos });

        for (scene_stack_pos_list.items) |list_scene_id| {
            const scene_stack_pos_component = self.mECSManager.GetComponentMut(SceneStackPos, list_scene_id).?;
            if (scene_stack_pos_component.mPosition > current_pos and scene_stack_pos_component.mPosition <= new_pos) {
                scene_stack_pos_component.mPosition -= 1;
            }
        }
    }

    stack_pos_component.mPosition = new_pos;
    try self.KeepPlace(scratch_allocator, new_pos);
    self.StackChanged();
}

/// Gives the scene just moved to `position` a priority between those of the scenes next to it in its layer. With none free
/// there the ones above go up, only as many as have to
fn KeepPlace(self: *SManager, scratch_allocator: std.mem.Allocator, position: usize) !void {
    const stack = (try self.GetSceneStackIDs(scratch_allocator)).items;
    const is_game = position < self.mGameLayerInsertIndex;
    const bottom = if (is_game) 0 else self.mGameLayerInsertIndex;
    const end = if (is_game) self.mGameLayerInsertIndex else self.mNumofLayers;

    const own = self.PriorityAt(stack, position);
    const below: ?i32 = if (position > bottom) self.PriorityAt(stack, position - 1) else null;
    const above: ?i32 = if (position + 1 < end) self.PriorityAt(stack, position + 1) else null;
    if ((below == null or below.? < own) and (above == null or own < above.?)) return;

    var last = if (below) |under| under +| 1 else above.? -| 1;
    self.SetPriorityAt(stack, position, last);
    for (position + 1..end) |over| {
        if (self.PriorityAt(stack, over) > last) break;
        last +|= 1;
        self.SetPriorityAt(stack, over, last);
    }
}

// of the scene at `position`, in `stack` as GetSceneStackIDs has it, the top first
fn PriorityAt(self: *SManager, stack: []const Scene.Type, position: usize) i32 {
    return self.mECSManager.GetComponent(SceneStackPos, stack[stack.len - 1 - position]).?.mPriority;
}

fn SetPriorityAt(self: *SManager, stack: []const Scene.Type, position: usize, priority: i32) void {
    self.mECSManager.GetComponentMut(SceneStackPos, stack[stack.len - 1 - position]).?.mPriority = priority;
}

/// Scenes ordered for display: highest stack position first, so the topmost layer
/// renders at the top of the list.
pub fn GetSceneStackIDs(self: *SManager, scratch_allocator: std.mem.Allocator) !std.ArrayList(Scene.Type) {
    const stack_pos_scenes = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = SceneStackPos });
    std.sort.insertion(Scene.Type, stack_pos_scenes.items, &self.mECSManager, SManager.SortScenesFunc);
    return stack_pos_scenes;
}

pub fn SortScenesFunc(ecs_manager_sc: *ECSManagerT, a: Scene.Type, b: Scene.Type) bool {
    const a_stack_pos_comp = ecs_manager_sc.GetComponent(SceneStackPos, a).?;
    const b_stack_pos_comp = ecs_manager_sc.GetComponent(SceneStackPos, b).?;

    return (b_stack_pos_comp.mPosition < a_stack_pos_comp.mPosition);
}

/// How many scenes are in the stack, as they were before a hook changed it, for one that fails: the places on the scenes
/// themselves are components, which its transaction puts back
const SavedStack = struct {
    mManager: *SManager,
    mGameLayerInsertIndex: usize,
    mNumofLayers: usize,

    fn PutBack(_: *EngineContext, self: *SavedStack) void {
        self.mManager.mGameLayerInsertIndex = self.mGameLayerInsertIndex;
        self.mManager.mNumofLayers = self.mNumofLayers;
        self.mManager.StackChanged();
    }
};

/// Before the stack is changed
fn KeepStackForDiscard(self: *SManager) !void {
    const transaction = self.mECSManager.OpenTransaction() orelse return;
    try transaction.OnDiscard(SavedStack{ .mManager = self, .mGameLayerInsertIndex = self.mGameLayerInsertIndex, .mNumofLayers = self.mNumofLayers }, SavedStack.PutBack);
}

/// Puts the scene in the stack: in its layer, on top of the scenes there with its priority or a lower one. Its priority is
/// the one it was saved with if it has its StackPosComponent already, from a file or what it is a copy of, otherwise 0
pub fn InsertScene(self: *SManager, engine_context: *EngineContext, scene_layer: Scene) !void {
    try self.KeepStackForDiscard();
    const is_game = scene_layer.GetLayer() == .GameLayer;
    const bottom = if (is_game) 0 else self.mGameLayerInsertIndex;
    const end = if (is_game) self.mGameLayerInsertIndex else self.mNumofLayers;
    const priority = if (scene_layer.GetComponent(SceneStackPos)) |saved| saved.mPriority else 0;

    //the scene itself can be among them, with no place of its own yet
    const others = (try self.mECSManager.GetGroup(engine_context.Scratch(), .{ .Component = SceneStackPos })).items;
    var position = bottom;
    for (others) |scene_id| {
        if (scene_id == scene_layer.mID) continue;
        const other = self.mECSManager.GetComponent(SceneStackPos, scene_id).?;
        if (other.mPosition >= bottom and other.mPosition < end and other.mPriority <= priority) position += 1;
    }
    for (others) |scene_id| {
        if (scene_id == scene_layer.mID) continue;
        if (self.mECSManager.GetComponent(SceneStackPos, scene_id).?.mPosition < position) continue;
        self.mECSManager.GetComponentMut(SceneStackPos, scene_id).?.mPosition += 1;
    }

    if (scene_layer.GetComponentMut(SceneStackPos)) |own| {
        own.mPosition = position;
    } else {
        _ = try scene_layer.AddComponent(engine_context, SceneStackPos{ .mPosition = position });
    }
    if (is_game) self.mGameLayerInsertIndex += 1;
    self.mNumofLayers += 1;
    self.StackChanged();
}

/// Closes the gap the scene leaves in the scene stack. Nothing for one that isn't in it: a child scene made with
/// CreateChild that never got a layer, or a script on a scene
fn RemoveScene(self: *SManager, scratch_allocator: std.mem.Allocator, scene_layer: Scene) !void {
    const destroy_stack_pos = scene_layer.GetComponent(SceneStackPos) orelse return;
    try self.KeepStackForDiscard();

    var stack_pos_group = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = SceneStackPos });
    defer stack_pos_group.deinit(scratch_allocator);

    for (stack_pos_group.items) |pos_scene_id| {
        const stack_pos = self.mECSManager.GetComponentMut(SceneStackPos, pos_scene_id).?;
        if (stack_pos.mPosition > destroy_stack_pos.mPosition) {
            stack_pos.mPosition -= 1;
        }
    }

    if (scene_layer.GetLayer() == .GameLayer) {
        self.mGameLayerInsertIndex -= 1;
    }
    self.mNumofLayers -= 1;
    self.StackChanged();
}

pub fn ApplyConfig(self: *SManager, engine_context: *EngineContext, player_id: Scene.Type, config: Scene.CreateConfig) !void {
    if (config.bAddSceneName) {
        var name_component: NameComponent = .empty;
        try name_component.mName.appendSlice(self.mECSManager.KeepFor(NameComponent), "New Scene");
        _ = try self.AddComponent(engine_context, player_id, name_component);
    }
    if (config.bAddSceneUUID) {
        const world: *WorldManager = @fieldParentPtr("mSManager", self);
        const uuid = world.NewUUID(engine_context);
        _ = try self.AddComponent(engine_context, player_id, UUIDComponent{ .ID = uuid });
        try self.AddUUID(self.mECSManager.Keep(), uuid, player_id);
    }
}
