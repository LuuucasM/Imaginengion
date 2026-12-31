//! Scrolling: the mouse wheel and scrollbars of the entities whose UI element scrolls (ScrollComponent). How far one is
//! scrolled is its element's ScrollStateComponent, which layout moves the entity's children by and keeps in range;
//! this only changes it and asks for another layout pass.
//!   - the wheel scrolls the nearest region under the pointer that scrolls that way, even one already at its end
//!   - a region whose children run past it shows a scrollbar thumb along that edge: a quad on a child entity, made
//!     and deleted here like the text caret (Check). Its length shows how much is in view, its place how far it is
//!     scrolled, and dragging it scrolls
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const EntityPointerEvent = @import("../Events/PointerEventData.zig").EntityEvent;
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const UIManager = @import("UIManager.zig");
const Layout = @import("Layout.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const ShapeGeometry = @import("../Renderer/ShapeGeometry.zig");
const Widgets = @import("Widgets.zig");
const TransformComponent = EntityComponents.TransformComponent;
const UIComponents = @import("../ECSComponents/UIComponents.zig");
const ScrollComponent = UIComponents.ScrollComponent;
const ScrollStateComponent = UIComponents.ScrollStateComponent;

const ScrollSystem = @This();

/// How thick a scrollbar is, in the region's units
pub const THUMB_THICKNESS: f32 = 8;
/// The shortest a thumb gets however much there is to scroll, so it can still be grabbed
pub const THUMB_MIN_LENGTH: f32 = 20;
/// How far in front of the region the thumb sits, so it is drawn over its children
const THUMB_DEPTH: f32 = 0.02;

pub const empty: ScrollSystem = .{};

/// The mouse wheel turned while the pointer is over what the pointer system has it over. Notches up (y) scroll up,
/// notches right (x) scroll right
pub const OnWheel = struct {
    pub const Name = "ScrollOnWheel";

    pub fn Run(engine_context: *EngineContext, _: *ScrollSystem, pointer: *const PointerSystem, notches_x: f32, notches_y: f32) !void {
        if (notches_y != 0) {
            if (NearestScrolling(pointer.mHovered.items, .Y)) |region| try ScrollBy(engine_context, region, .{ .x = 0, .y = -notches_y * Step(region) });
        }
        if (notches_x != 0) {
            if (NearestScrolling(pointer.mHovered.items, .X)) |region| try ScrollBy(engine_context, region, .{ .x = notches_x * Step(region), .y = 0 });
        }
    }
};

/// A frame's pointer events: a scrollbar thumb being dragged scrolls its region, as much as keeps the thumb under the
/// pointer
pub const OnPointerEvent = struct {
    pub const Name = "ScrollOnPointerEvent";

    pub fn Run(engine_context: *EngineContext, _: *ScrollSystem, event: EntityPointerEvent) !void {
        const drag = switch (event.mEvent) {
            .PointerDrag => |drag| drag,
            else => return,
        };
        //one event per entity in the chain: only the thumb's own
        if (event.mEntity.mID != drag.mTarget.mID or event.mEntity.mManager != drag.mTarget.mManager) return;
        if (drag.mButton != .BUTTON_LEFT) return;

        const thumb = drag.mTarget;
        if (!thumb.IsActive()) return;
        const region = thumb.GetParent() orelse return;
        const state = UIManager.GetUIComponent(region, ScrollStateComponent) orelse return;
        const axis: Layout.Axis = if (IsThumb(state.mThumbY, thumb)) .Y else if (IsThumb(state.mThumbX, thumb)) .X else return;

        //the drag is in the units the region is placed in, before its own scale
        const scale = if (region.GetComponent(TransformComponent)) |transform| transform.GetWorldScale() else Vec3(f32){ .x = 1, .y = 1, .z = 1 };
        const size = RegionSize(region) orelse return;
        const track = Layout.Get(size, axis);
        const content = Layout.Get(state.mContentSize, axis);
        const travel = track - ThumbLength(track, content);
        if (travel <= 0) return;
        //the thumb's whole travel is the whole scroll range
        const per_unit = (content - track) / travel;
        switch (axis) {
            //dragging the thumb down scrolls down, and down is -y
            .Y => try ScrollBy(engine_context, region, .{ .x = 0, .y = -drag.mDelta.y / scale.y * per_unit }),
            .X => try ScrollBy(engine_context, region, .{ .x = drag.mDelta.x / scale.x * per_unit, .y = 0 }),
        }
    }
};

/// Part of the UI's check (UIManager.Check): every region of `ui_manager`'s world gets a thumb for each way it scrolls, and
/// loses the ones for ways it no longer does. Whether it overflows or not, which goes by the window's size: one it doesn't
/// need yet is hidden (Update). A system run once over all of them
pub const Check = struct {
    pub const Name = "ScrollCheck";

    pub fn Run(engine_context: *EngineContext, ui_manager: *UIManager) !void {
        var regions = try ui_manager.Elements(engine_context.Scratch(), ScrollStateComponent);
        while (regions.Next()) |owned| {
            const scroll: Layout.Scroll = if (owned.Element.GetComponent(ScrollComponent)) |scroll| scroll.mScroll else .None;
            const state = owned.Element.GetComponentMut(ScrollStateComponent).?;
            try CheckThumb(engine_context, owned.Owner, &state.mThumbY, scroll.Along(.Y));
            try CheckThumb(engine_context, owned.Owner, &state.mThumbX, scroll.Along(.X));
        }
    }
};

/// `thumb_slot` (one of a region's thumbs) lives in the UIManager's ECS, so making the thumb entity in the region's world
/// never moves it, and its UI element waits for the end of the run
fn CheckThumb(engine_context: *EngineContext, region: Entity, thumb_slot: *?Entity, wanted: bool) !void {
    const thumb: ?Entity = if (thumb_slot.*) |thumb| (if (thumb.IsActive()) thumb else null) else null;
    if (!wanted) {
        if (thumb) |unwanted| try unwanted.Delete(engine_context);
        thumb_slot.* = null;
        return;
    }
    if (thumb != null) return;
    //its colors, including when it is hovered and dragged, are the theme's
    const made = try Widgets.PartQuad(engine_context, region, "Scrollbar", "Scrollbar");
    made.GetComponentMut(SurfaceComponent).?.mShouldRender = false;
    thumb_slot.* = made;
}

/// Once a frame, after layout and before world transforms: in `ui_manager`'s world, the thumb of every scrolling region
/// whose children run past it is shown along that edge, placed for how far it is scrolled, and the others are hidden. A
/// system run once over all of them:
///
///     try engine_context.mSystems.RunSystem(ScrollSystem.Update, engine_context, .{ui});
pub const Update = struct {
    pub const Name = "ScrollUpdate";

    pub fn Run(engine_context: *EngineContext, ui_manager: *UIManager) !void {
        var regions = try ui_manager.Elements(engine_context.Scratch(), ScrollStateComponent);
        while (regions.Next()) |owned| {
            const state = owned.Element.GetComponent(ScrollStateComponent).?.*;
            const size = RegionSize(owned.Owner) orelse Vec2(f32){ .x = 0, .y = 0 };
            try PlaceThumb(engine_context, state, state.mThumbY, .Y, size);
            try PlaceThumb(engine_context, state, state.mThumbX, .X, size);
        }
    }
};

/// Moves a region's scroll offset by `delta` and asks for it to be laid out again, which keeps it in range
pub fn ScrollBy(engine_context: *EngineContext, region: Entity, delta: Vec2(f32)) !void {
    const state = UIManager.GetUIComponentMut(region, ScrollStateComponent) orelse return;
    state.mOffset = state.mOffset.AddVec(delta);
    try region.MarkLayoutDirty(engine_context);
}

/// Scrolls the nearest region `entity` is in that scrolls up and down just enough to have it in view, going by where the
/// last layout put it. Nothing for one already in view, or in no such region
pub fn Reveal(engine_context: *EngineContext, entity: Entity) !void {
    const region = blk: {
        var above = entity.GetParent();
        while (above) |parent| : (above = parent.GetParent()) {
            const scroll = UIManager.GetUIComponent(parent, ScrollComponent) orelse continue;
            if (scroll.mScroll.Along(.Y)) break :blk parent;
        }
        return;
    };
    const room = (RegionSize(region) orelse return).y / 2;
    const half = (RegionSize(entity) orelse return).y / 2;
    const place = (entity.GetComponent(TransformComponent) orelse return).GetWorldPosition();
    const center = (region.GetComponent(TransformComponent) orelse return).GetWorldPosition();
    //up from the middle of the region
    const height = (PointerSystem.LocalVector(region, place.SubVec(center)) orelse return).y;
    const down = if (height + half > room) room - (height + half) else if (height - half < -room) -room - (height - half) else return;
    try ScrollBy(engine_context, region, .{ .x = 0, .y = down });
}

/// Shows one of a region's thumbs where it goes along a region `size` big, or hides it when nothing runs past that way
fn PlaceThumb(engine_context: *EngineContext, state: ScrollStateComponent, thumb_slot: ?Entity, axis: Layout.Axis, size: Vec2(f32)) !void {
    const thumb = thumb_slot orelse return;
    if (!thumb.IsActive()) return;
    const track = Layout.Get(size, axis);
    const content = Layout.Get(state.mContentSize, axis);
    const overflows = content > track + 0.001 and track > 0;
    thumb.GetComponentMut(SurfaceComponent).?.mShouldRender = overflows;
    if (!overflows) return;

    const length = ThumbLength(track, content);
    const scrolled = Layout.Get(state.mOffset, axis);
    //how far along its travel, from the start (the top, or the left)
    const along = (track - length) * std.math.clamp(scrolled / (content - track), 0, 1);

    const quad = ShapeGeometry.QuadOfMut(thumb).?;
    const radius = THUMB_THICKNESS / 2;
    quad.CornerRadii = .{ .x = radius, .y = radius, .z = radius, .w = radius };
    const translation: Vec3(f32) = switch (axis) {
        //down the right edge
        .Y => blk: {
            quad.Size = .{ .x = THUMB_THICKNESS, .y = length };
            break :blk .{ .x = size.x / 2 - THUMB_THICKNESS / 2, .y = size.y / 2 - length / 2 - along, .z = THUMB_DEPTH };
        },
        //along the bottom edge
        .X => blk: {
            quad.Size = .{ .x = length, .y = THUMB_THICKNESS };
            break :blk .{ .x = -size.x / 2 + length / 2 + along, .y = -size.y / 2 + THUMB_THICKNESS / 2, .z = THUMB_DEPTH };
        },
    };

    const current = thumb.GetComponent(TransformComponent).?.GetTranslation();
    if (current.x != translation.x or current.y != translation.y or current.z != translation.z) {
        try thumb.SetTranslation(engine_context, translation);
    }
}

/// As long as the part of the content in view is of all of it, along a track of `track`
fn ThumbLength(track: f32, content: f32) f32 {
    if (content <= 0) return track;
    return std.math.clamp(track * track / content, @min(THUMB_MIN_LENGTH, track), track);
}

/// The nearest region in `chain` (what the pointer is over, then each thing it is inside) that scrolls along `axis`
fn NearestScrolling(chain: []const Entity, axis: Layout.Axis) ?Entity {
    for (chain) |entity| {
        if (!entity.IsActive()) continue;
        const scroll = UIManager.GetUIComponent(entity, ScrollComponent) orelse continue;
        if (scroll.mScroll.Along(axis)) return entity;
    }
    return null;
}

/// The region's size in its own units: what layout gave it, or its quad's
fn RegionSize(region: Entity) ?Vec2(f32) {
    if (region.GetComponent(LayoutComponent)) |item| return item.mComputedSize;
    if (ShapeGeometry.QuadOf(region)) |quad| return quad.Size;
    return null;
}

fn Step(region: Entity) f32 {
    return UIManager.GetUIComponent(region, ScrollComponent).?.mWheelStep;
}

fn IsThumb(slot: ?Entity, entity: Entity) bool {
    const thumb = slot orelse return false;
    return thumb.mID == entity.mID;
}
