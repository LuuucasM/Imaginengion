//! The tool's scene, an overlay: when it starts, the player looks through its camera and draws it over the window
const std = @import("std");
const IM = @import("IM");
const PlayerComponents = IM.PlayerComponents;
const Script = @This();

Camera: IM.Entity = .uninit,

//when the scene starts
pub fn OnSceneStart(self: *Script, engine_context: *IM.EngineContext, owner: IM.SceneLayer) !IM.ScriptResult {
    const player = MainPlayer(engine_context, owner.GetWorld()) orelse return .Error;
    if (self.Camera.IsActive()) player.Possess(self.Camera);
    const overlay = player.GetComponentMut(PlayerComponents.OverlayComponent) orelse return .Error;
    overlay.mScene = owner;
    return .Continue;
}

/// The player that possesses, the game's one
fn MainPlayer(engine_context: *IM.EngineContext, world: anytype) ?IM.Player {
    const ids = world.GetPlayerGroup(engine_context.Scratch(), .{ .Component = PlayerComponents.PossessComponent }) catch return null;
    if (ids.items.len == 0) return null;
    return .{ .mID = ids.items[0], .mManager = world };
}
