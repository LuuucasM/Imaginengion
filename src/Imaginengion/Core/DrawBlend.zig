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
//! A tick run again for a press (Programs/TickRerun.zig) can leave things elsewhere than where the frames were on their way to.
//! They slide on from where they were last drawn (KeepDrawn before the tick is taken back, SlideFromDrawn before it is run
//! again), and are where it left them by the time they would have been anyway. What it left where it was goes on just as before.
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

/// Where an entity was last drawn, while the tick that has it going somewhere is taken back
const Drawn = struct {
    mEntity: Entity.Type,
    mPlacement: Placement,
};

/// What moves is drawn from where it was at mFrom (WorldClocks.DrawTime), in the middle of tick mTick, rather than from where it
/// was before the last game steps
const Slide = struct {
    mTick: u64,
    mFrom: f64,
};

pub const empty: DrawBlend = .{};

/// A game step is running (GameTick.GameStep)
mStepping: bool = false,
/// The entities with a drawn place now. Empty: every world transform is the game's
mExact: std.ArrayList(Exact) = .empty,
/// When the last frame was drawn (WorldClocks.DrawTime)
mDrawnAt: f64 = 0,
/// Null but from a tick being run again until the next with game steps
mSlide: ?Slide = null,
/// Between KeepDrawn and SlideFromDrawn: the slide to come, and where what was moving was drawn
mNextSlide: ?Slide = null,
mDrawn: std.ArrayList(Drawn) = .empty,

pub fn Deinit(self: *DrawBlend, keep_allocator: std.mem.Allocator) void {
    self.mExact.deinit(keep_allocator);
    self.mDrawn.deinit(keep_allocator);
    self.* = .empty;
}

/// Forgets the exact places without putting them back, for a world whose entities are going
pub fn Reset(self: *DrawBlend) void {
    self.mStepping = false;
    self.mExact.clearRetainingCapacity();
    self.mDrawnAt = 0;
    self.mSlide = null;
    self.mNextSlide = null;
    self.mDrawn.clearRetainingCapacity();
}

/// Everything is drawn where it is from here, not on its way from anywhere: the world went somewhere else at once
/// (Timeline). Restore first
pub fn StartOver(world: *WorldManager) void {
    std.debug.assert(world.mDrawBlend.mExact.items.len == 0);
    world.mDrawBlend.mSlide = null;
    KeepAllLast(world);
}

/// As a tick's first game step starts: what moves from here on is drawn moving from where it is now. In a tick run again
/// from where it was drawn, which it has been given already
pub fn BeforeSteps(world: *WorldManager) void {
    const self = &world.mDrawBlend;
    if (self.mSlide) |slide| {
        if (slide.mTick == world.mClocks.mTick) return;
    }
    self.mSlide = null;
    KeepAllLast(world);
}

fn KeepAllLast(world: *WorldManager) void {
    const zone = Tracy.ZoneInit("DrawBlend::KeepAllLast", @src());
    defer zone.Deinit();
    for (world.mEManager.mECSManager.GetComponentSliceMut(TransformComponent)) |*transform| transform._KeepLast();
}

/// Puts what is to be drawn in place of the world transforms of what the last game steps moved. After everything that
/// works out transforms, before the tree refit and the frame
pub fn Blend(engine_context: *EngineContext, world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("DrawBlend::Blend", @src());
    defer zone.Deinit();
    Restore(world);
    const self = &world.mDrawBlend;
    self.mDrawnAt = world.mClocks.DrawTime();
    const fraction = self.FractionAt(world, self.mDrawnAt);
    if (fraction >= 1) return;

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

/// How far what moves is from where it is drawn from to where it is, in a frame drawn at `time` (WorldClocks.DrawTime)
fn FractionAt(self: *const DrawBlend, world: *const WorldManager, time: f64) f32 {
    const slide = self.mSlide orelse return world.mClocks.DrawFractionAt(time);
    const length = world.mClocks.DrawnThereBy(slide.mTick) - slide.mFrom;
    return if (length <= 0) 1 else @floatCast(std.math.clamp((time - slide.mFrom) / length, 0, 1));
}

/// The newest tick is about to be taken back: keeps where everything on its way was drawn in the last frame
pub fn KeepDrawn(world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("DrawBlend::KeepDrawn", @src());
    defer zone.Deinit();
    Restore(world);
    const self = &world.mDrawBlend;
    self.mDrawn.clearRetainingCapacity();
    const drawn_at = @min(self.mDrawnAt, world.mClocks.DrawTime());
    const fraction = self.FractionAt(world, drawn_at);
    const entity_ids = try world.GetEntityGroup(world.Scratch(), .{ .Component = TransformComponent });
    for (entity_ids.items) |entity_id| {
        const transform = world.GetEntity(entity_id).GetComponent(TransformComponent) orelse continue;
        //the rest didn't move, or was put where it is at once, as it is again
        if (!transform._HasMoved()) continue;
        try self.mDrawn.append(world.Keep(), .{ .mEntity = entity_id, .mPlacement = transform._GetLast().Toward(transform._GetPlacement(), fraction) });
    }
    self.mNextSlide = .{ .mTick = world.mClocks.mTick, .mFrom = drawn_at };
}

/// Once the world is as it was before that tick, or with it done after all, and its transforms are worked out: what was
/// moving is drawn from where KeepDrawn found it. Nothing without a KeepDrawn before
pub fn SlideFromDrawn(world: *WorldManager) void {
    const self = &world.mDrawBlend;
    self.mSlide = self.mNextSlide orelse return;
    self.mNextSlide = null;
    for (self.mDrawn.items) |drawn| {
        //made in the tick taken back
        const entity = world.GetEntity(drawn.mEntity);
        if (!entity.IsActive()) continue;
        const transform = entity.GetComponentMut(TransformComponent) orelse continue;
        transform._DrawFrom(drawn.mPlacement);
    }
    self.mDrawn.clearRetainingCapacity();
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
