const std = @import("std");
pub const Type = u32;
pub const ECSManagerPlayer = @import("../Core/WorldManager.zig").ECSManagerPlayer;
pub const NullObject: Type = std.math.maxInt(Type);
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("Entity.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const PossessComponent = PlayerComponents.PossessComponent;
const OverlayComponent = PlayerComponents.OverlayComponent;
const Scene = @import("Scene.zig");
const PlayerNameComponent = PlayerComponents.NameComponent;
const UUIDComponent = PlayerComponents.UUIDComponent;
const PlayerSpeaker = PlayerComponents.SpeakerComponent;
const TextureFormat = @import("../ECSComponents/AComponents.zig").Texture2D.TextureFormat;
const ScreenComponent = PlayerComponents.ScreenComponent;
const WorldManager = @import("../Core/WorldManager.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const ViewComponent = EntityComponents.ViewComponent;
const TransformComponent = EntityComponents.TransformComponent;
const PlayerParentComponent = @import("../ECS/Components.zig").ParentComponent(Type);
const PlayerChildComponent = @import("../ECS/Components.zig").ChildComponent(Type);
const ChildType = @import("../ECS/ECSManager.zig").ChildType;
const PathType = @import("../ECSManagers/AManager.zig").PathType;
const Assets = @import("../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const AssetHandle = @import("AssetHandle.zig");
const ScriptComponent = PlayerComponents.ScriptComponent;
const Player = @This();
const ECSCore = @import("ECSObject.zig").Core;

const Core = ECSCore(Player);

pub const CreateConfig = struct {
    bAddNameComponent: bool,
    bAddUUIDComponent: bool,
    bAddPossessComponent: bool,
    bAddSpeakerComponent: bool,
    bAddScreenComponent: bool,
};

pub const DefaultConfig: CreateConfig = .{
    .bAddNameComponent = true,
    .bAddUUIDComponent = true,
    .bAddPossessComponent = false,
    .bAddSpeakerComponent = false,
    .bAddScreenComponent = false,
};

/// Nothing added, for objects whose components all come from somewhere else (e.g. a file)
pub const BlankConfig: CreateConfig = .{
    .bAddNameComponent = false,
    .bAddUUIDComponent = false,
    .bAddPossessComponent = false,
    .bAddSpeakerComponent = false,
    .bAddScreenComponent = false,
};

/// A script child (see Core.AddScript): no UUID, nothing looks one up and it is saved as its ScriptComponent alone
pub const ScriptConfig: CreateConfig = .{
    .bAddNameComponent = true,
    .bAddUUIDComponent = false,
    .bAddPossessComponent = false,
    .bAddSpeakerComponent = false,
    .bAddScreenComponent = false,
};

pub const uninit: Player = .{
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

pub const GetUUID = Core.GetUUID;

pub const GetWorld = Core.GetWorld;

pub const Duplicate = Core.Duplicate;

pub const Delete = Core.Delete;

pub const SetTmpl = Core.SetTmpl;
pub const NewTmplShell = Core.NewTmplShell;

pub const Fill = Core.Fill;


pub const MakeTmpl = Core.MakeTmpl;

/// Everything needed to draw what a player sees, resolved and checked in one place.
pub const RenderView = struct {
    mPlayer: Player,
    mScreen: *ScreenComponent,
    mView: *ViewComponent,
    mTransform: *const TransformComponent,
};

/// What the player looks through, drawn with its screen: null when it can't be drawn right now (no screen, nothing
/// viewed, or what it views is gone or has no camera). Asked again every time something draws, since the viewed entity
/// can be deleted or lose its camera after Possess. Viewing is only one of the player's links (PossessComponent): a
/// player that only controls or hears something, like Pong's second player, is never drawn
pub fn GetRenderView(self: Player) ?RenderView {
    if (!self.IsActive()) return null;
    const screen = self.GetComponentMut(ScreenComponent) orelse return null;
    const possess_component = self.GetComponent(PossessComponent) orelse return null;
    const viewed = possess_component.mView;
    if (!viewed.IsActive()) return null;

    //the camera may sit on a child of the viewed entity, so the transform comes from whichever entity holds it
    const camera_entity = viewed.GetViewEntity() orelse return null;

    return .{
        .mPlayer = self,
        .mScreen = screen,
        .mView = camera_entity.GetComponentMut(ViewComponent).?,
        .mTransform = camera_entity.GetComponent(TransformComponent) orelse return null,
    };
}

/// Links the player to `entity` for each of `links` (see PossessComponent), leaving its other links as they are:
///     player.Possess(bird, .{ .View = true, .Control = true, .Hear = true });
///     player.Possess(paddle, .{ .Control = true });
/// Only the player holds the links, so any number of players can possess one entity. Nothing is checked about the
/// entity: one with no camera is simply never drawn (GetRenderView)
pub fn Possess(self: Player, entity: Entity, links: PossessComponent.Links) void {
    const possess = self.GetComponentMut(PossessComponent) orelse {
        std.log.warn("Player {d} has no PossessComponent to possess entity {d} with", .{ self.mID, entity.mID });
        return;
    };
    if (links.View) possess.mView = entity;
    if (links.Control) possess.mControl = entity;
    if (links.Hear) possess.mHear = entity;
}

/// Lets go of what the player is linked to for each of `links`
pub fn Unpossess(self: Player, links: PossessComponent.Links) void {
    const possess = self.GetComponentMut(PossessComponent) orelse return;
    if (links.View) possess.mView = .uninit;
    if (links.Control) possess.mControl = .uninit;
    if (links.Hear) possess.mHear = .uninit;
}

/// Shows the overlay scene `scene` in this player's view, as a new child player holding an OverlayComponent
/// for it, which is returned: deleting that child hides the overlay again. It is named after the scene.
/// A player can hold an OverlayComponent itself too, this is for when it needs more than one.
pub fn AddOverlay(self: Player, engine_context: *EngineContext, scene: Scene) !Player {
    if (!scene.IsActive()) return error.InvalidScene;
    if (scene.GetLayer() != .OverlayLayer) return error.NotAnOverlayScene;

    const child = try self.CreateChild(engine_context, .Entity, .{
        .bAddNameComponent = false,
        .bAddUUIDComponent = true,
        .bAddPossessComponent = false,
        .bAddSpeakerComponent = false,
        .bAddScreenComponent = false,
    });
    errdefer child.Delete(engine_context) catch {};

    var name_component: PlayerNameComponent = .empty;
    const name = if (scene.HasComponent(PlayerNameComponent)) scene.GetName() else "Overlay";
    const keep_allocator = child.KeepFor(PlayerNameComponent);
    name_component.mName.appendSlice(keep_allocator, name) catch |err| {
        name_component.Deinit(engine_context, keep_allocator);
        return err;
    };
    //once added the child owns it, and deleting the child frees it
    _ = child.AddComponent(engine_context, name_component) catch |err| {
        name_component.Deinit(engine_context, keep_allocator);
        return err;
    };

    _ = try child.AddComponent(engine_context, OverlayComponent{ .mScene = scene });
    return child;
}

/// The overlay scenes this player sees: those of the OverlayComponents on it and on every player below it,
/// each once, in no particular order (overlays are ordered by depth, not by this list). Scenes that are gone
/// are left out. The editor camera sees every overlay scene instead, the same kind of list from
/// `world.GetSceneGroup(.{ .Component = OverlayLayerTag })`.
pub fn GetOverlayScenes(self: Player, scratch_allocator: std.mem.Allocator) !std.ArrayList(Scene.Type) {
    var scenes: std.ArrayList(Scene.Type) = .empty;
    try _CollectOverlayScenes(self, scratch_allocator, &scenes);
    return scenes;
}

fn _CollectOverlayScenes(player: Player, scratch_allocator: std.mem.Allocator, scenes: *std.ArrayList(Scene.Type)) anyerror!void {
    if (player.GetComponent(OverlayComponent)) |overlay| {
        if (overlay.GetScene()) |scene| {
            //two children showing the same scene would draw it twice. a player sees a handful of overlays,
            //so a scan beats a set
            if (std.mem.indexOfScalar(Scene.Type, scenes.items, scene.mID) == null) {
                try scenes.append(scratch_allocator, scene.mID);
            }
        }
    }

    var child_iter = player.GetIterator(.Child);
    while (child_iter.next()) |child| {
        try _CollectOverlayScenes(child, scratch_allocator, scenes);
    }
}

/// Adds a script child running the script `new_script_handle`, with its own variables and the tags for its hooks
/// (see Core.AddScript)
pub fn AddScript(self: Player, engine_context: *EngineContext, new_script_handle: AssetHandle) !void {
    _ = try Core.AddScript(self, engine_context, new_script_handle);
}

pub const AddComponentScript = Core.AddComponentScript;

//TODO: Move to PManager
//pub fn CreatePlayerConfig(self: *Player, engine_context: *EngineContext, config: NewPlayerConfig) !void {
//    if (config.bAddUUIDComponent) {
//        const io_source = std.Random.IoSource{ .io = engine_context.Io() };
//        const new_random = io_source.interface();
//        const new_uuid_component = try self.AddComponent(engine_context, UUIDComponent{ .ID = new_random.int(u64) });
//        try self.mWorldManager.AddUUID(engine_context.Keep(), new_uuid_component.ID, self.mEntityID);
//    }
//    if (config.bAddNameComponent) {
//        var new_name_component: PlayerNameComponent = .empty;
//        _ = try new_name_component.mName.print(engine_context.Keep(), "New Entity", .{});
//        _ = try self.AddComponent(engine_context, new_name_component);
//    }
//    if (config.bAddPossessComponent) {
//        _ = try self.AddComponent(engine_context, PossessComponent{});
//    }
//    if (config.bAddSpeakerComponent) {
//        _ = try self.AddComponent(engine_context, PlayerSpeaker{});
//    }
//    if (config.bAddScreenComponent) {
//        _ = try self.AddRenderTarget(engine_context);
//    }
//}

pub const CreateChild = Core.CreateChild;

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
