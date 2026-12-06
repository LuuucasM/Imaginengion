//! The sprite animation pass: moves every SpriteAnimComponent's clock on and sets its entity's SurfaceComponent's UVs
//! to the frame showing. After the scripts, which pick what plays, and before drawing:
//!     try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{ world, world.mClocks.StepSeconds(.Game) });
//! It goes by the world's Game clock (WorldClocks), not the loop's real time, so pausing or slowing the game does the same
//! to the animations
//! A dt of 0 only shows each one's frame where its clock is: the editor does that for the world being edited, so an
//! animation picked shows its first frame rather than the whole texture
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Tracy = @import("../Core/Tracy.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SpriteAnimComponent = EntityComponents.SpriteAnimComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const SpriteAnimAsset = @import("../ECSComponents/Asset/SpriteAnimAsset.zig");

pub const Name = "SpriteAnim";

pub fn Run(engine_context: *EngineContext, world: *WorldManager, dt: f32) !void {
    const zone = Tracy.ZoneInit("SpriteAnimSystem::Run", @src());
    defer zone.Deinit();

    const animated = try world.GetEntityGroup(engine_context.Scratch(), .{ .Component = SpriteAnimComponent });
    for (animated.items) |entity_id| {
        const entity = world.GetEntity(entity_id);
        const anim_component = entity.GetComponentMut(SpriteAnimComponent) orelse continue;
        if (!anim_component.mFile.IsIDValid()) continue;
        const file = try anim_component.mFile.GetAsset(engine_context, SpriteAnimAsset);
        //an animation the file hasn't (renamed, or a file that couldn't be read: the empty default)
        const anim_index = anim_component.AnimIndexIn(file) orelse continue;

        //the clock counts seconds, the animation milliseconds
        anim_component.mClock.Advance(dt, @as(f32, @floatFromInt(file.Length(anim_index))) / 1000);

        const surface = entity.GetComponentMut(SurfaceComponent) orelse continue;
        Paint(surface, file, file.FrameAt(anim_index, TimeMs(anim_component.mClock.mTime)));
    }
}

/// `seconds` in whole milliseconds, the frame it is in
pub fn TimeMs(seconds: f32) u32 {
    return @intFromFloat(@max(0, seconds * 1000));
}

/// Sets `surface`'s UVs to frame `frame_index` of `file`
pub fn Paint(surface: *SurfaceComponent, file: *const SpriteAnimAsset, frame_index: usize) void {
    surface.mTexOptions.mTextureUV0 = file.mFrames.items(.mUV0)[frame_index];
    surface.mTexOptions.mTextureUV1 = file.mFrames.items(.mUV1)[frame_index];
}
