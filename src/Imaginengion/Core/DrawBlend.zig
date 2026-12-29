//! Smooth motion for a played world, which only moves in its game steps (Programs/GameTick.zig) while frames are drawn as
//! fast as the machine can: each frame shows it between where the last steps left it and where it was before them, by how
//! much game time has passed since (WorldClocks.DrawFraction). So what is drawn is one step behind the game.
//!
//!   - BeforeSteps, as a tick's first game step starts: every transform keeps where it is (TransformComponent's Last*)
//!   - TransformSystem, in a step (mStepping): what moves leaves that alone, so it is drawn sliding from there. Outside
//!     one (layout, an edit) it moves it along, so it is drawn where it was put. So is what has just come into the world,
//!     and what jumped (Entity.TeleportTo) with everything under it
//!   - Blend, right before a frame's tree refit and drawing: the world transforms of what moved become the ones to draw
//!   - Restore: the game's exact ones go back
//!
//! The game never sees a drawn place: TransformSystem restores before it works anything out, and it runs before a tick
//! does (WorldManager.BuildBVH). Until then the drawn ones stay, so what the pointer is over is found in the picture the
//! player sees. Only places blend; a color, a text or a sprite's frame is always the newest.
const std = @import("std");
const Tracy = @import("Tracy.zig");
const EngineContext = @import("EngineContext.zig");
const WorldManager = @import("WorldManager.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const TransformComponent = @import("../ECSComponents/EComponents.zig").TransformComponent;
const Placement = TransformComponent.Placement;

const DrawBlend = @This();

/// What an entity's world transform really is, while the drawn one is in its place
const Exact = struct {
    mEntity: Entity.Type,
    mPlacement: Placement,
};

pub const empty: DrawBlend = .{};

/// A game step is running (GameTick.GameStep)
mStepping: bool = false,
/// The entities with a drawn place now. Empty: every world transform is the game's
mExact: std.ArrayList(Exact) = .empty,

pub fn Deinit(self: *DrawBlend, keep_allocator: std.mem.Allocator) void {
    self.mExact.deinit(keep_allocator);
    self.* = .empty;
}

/// Forgets the exact places without putting them back, for a world whose entities are going
pub fn Reset(self: *DrawBlend) void {
    self.mStepping = false;
    self.mExact.clearRetainingCapacity();
}

/// Everything is drawn where it is from here, not on its way from anywhere: the world went somewhere else at once
/// (Timeline). Restore first
pub fn StartOver(world: *WorldManager) void {
    std.debug.assert(world.mDrawBlend.mExact.items.len == 0);
    BeforeSteps(world);
}

/// As a tick's first game step starts: what moves from here on is drawn moving from where it is now
pub fn BeforeSteps(world: *WorldManager) void {
    const zone = Tracy.ZoneInit("DrawBlend::BeforeSteps", @src());
    defer zone.Deinit();
    for (world.mEManager.mECSManager.GetComponentSliceMut(TransformComponent)) |*transform| transform._KeepLast();
}

/// Puts what is to be drawn in place of the world transforms of what the last game steps moved. After everything that
/// works out transforms, before the tree refit and the frame
pub fn Blend(engine_context: *EngineContext, world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("DrawBlend::Blend", @src());
    defer zone.Deinit();
    Restore(world);
    const fraction = world.mClocks.DrawFraction();
    if (fraction >= 1) return;

    const self = &world.mDrawBlend;
    const entity_ids = try world.GetEntityGroup(engine_context.Scratch(), .{ .Component = TransformComponent });
    for (entity_ids.items) |entity_id| {
        const transform = world.GetEntity(entity_id).GetComponentMut(TransformComponent) orelse continue;
        if (!transform._HasMoved()) continue;
        const exact = transform._GetPlacement();
        try self.mExact.append(world.Keep(), .{ .mEntity = entity_id, .mPlacement = exact });
        transform._SetPlacement(transform._GetLast().Toward(exact, fraction));
    }
    zone.Value(self.mExact.items.len);
}

/// Puts the exact world transforms back. Nothing when they are there already
pub fn Restore(world: *WorldManager) void {
    const self = &world.mDrawBlend;
    if (self.mExact.items.len == 0) return;
    const zone = Tracy.ZoneInit("DrawBlend::Restore", @src());
    defer zone.Deinit();
    for (self.mExact.items) |exact| {
        //deleted since the frame
        const entity = world.GetEntity(exact.mEntity);
        if (!entity.IsActive()) continue;
        const transform = entity.GetComponentMut(TransformComponent) orelse continue;
        transform._SetPlacement(exact.mPlacement);
    }
    self.mExact.clearRetainingCapacity();
}
