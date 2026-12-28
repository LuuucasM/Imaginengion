//! The sprite animation pass: hands each SpriteAnimComponent's settings to its timer with its world's clock readings
//! (SpriteAnimComponent.Update) and sets its entity's SurfaceComponent's UVs to the frame showing. After the scripts,
//! which pick what plays, and before drawing:
//!     try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{world});
//! The timers go by the world's clocks (WorldClocks), not the loop's real time, so pausing or slowing the game does the
//! same to the animations. A world being edited has clocks that stand still, so there an animation picked shows its
//! first frame rather than the whole texture
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Tracy = @import("../Core/Tracy.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SpriteAnimComponent = EntityComponents.SpriteAnimComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const SpriteAnimAsset = @import("../ECSComponents/Asset/SpriteAnimAsset.zig");

pub const Name = "SpriteAnim";

pub fn Run(engine_context: *EngineContext, world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("SpriteAnimSystem::Run", @src());
    defer zone.Deinit();

    const animated = try world.GetEntityGroup(engine_context.Scratch(), .{ .Component = SpriteAnimComponent });
    for (animated.items) |entity_id| {
        const entity = world.GetEntity(entity_id);
        const anim_component = entity.GetComponentMut(SpriteAnimComponent) orelse continue;
        if (!anim_component.mFile.IsIDValid()) continue;
        const file = try anim_component.mFile.GetAsset(engine_context, SpriteAnimAsset, .WhenReady);
        //an animation the file hasn't (renamed, or a file that couldn't be read: the empty default)
        const anim_index = anim_component.AnimIndexIn(file) orelse continue;

        const time_ms = anim_component.Update(&world.mClocks, file.Length(anim_index));

        const surface = entity.GetComponentMut(SurfaceComponent) orelse continue;
        Paint(surface, file, file.FrameAt(anim_index, time_ms));
    }
}

/// Sets `surface`'s UVs to frame `frame_index` of `file`
pub fn Paint(surface: *SurfaceComponent, file: *const SpriteAnimAsset, frame_index: usize) void {
    surface.mTexOptions.mTextureUV0 = file.mFrames.items(.mUV0)[frame_index];
    surface.mTexOptions.mTextureUV1 = file.mFrames.items(.mUV1)[frame_index];
}
