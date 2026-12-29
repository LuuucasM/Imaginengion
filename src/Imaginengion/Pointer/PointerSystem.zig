//! What the pointer (the mouse) is over, holding down and dragging, turned into things entities can react to:
//!   - states, as tags: HoveredTag while the pointer is over an entity, PressedTag while a button that went down
//!     on it is still held. Anything can check them, or query everything that has one
//!   - moments, as events through the world's pointer event manager (Events/PointerEventData.zig): enter, exit, pressed,
//!     released, clicked, and a drag's start, moves and end
//!   - drag and drop: a drag that starts on a drag source (DragSourceComponent) can be let go over a drop target
//!     (DropTargetComponent) that takes it. What a source carries is its own components, and a target takes it if
//!     it has one the target lists, of the file type or object kind the target asks for. Every target that takes it
//!     has DropReadyTag while it's carried, the one it's held over has DropHoverTag too, and that one gets
//!     PointerDropped on the drop
//!
//! All of it goes to the entity under the pointer and to everything it is inside: its parent, and so on up (its
//! chain). The pointer over a button's label is over the button, and inside the panel the button is in. A disabled
//! entity (DisabledTag) and everything inside it are left out of the chain: the pointer over a greyed out menu item
//! is over the menu, and nothing else.
//!
//! Every world has one of its own, for what the pointer does to that world's entities. While it is over another world's (the
//! editor's own UI around a game), it is over nothing here, and a button going down there goes down on nothing here.
//!
//! It doesn't find what is under the pointer itself: whoever owns the views (the editor, a game's window) casts
//! the ray and hands over the entity it hit, so this works the same for an overlay and for the world.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const MouseCodes = @import("../Inputs/InputEnums.zig").MouseCodes;
const CLICK_DRAG_THRESHOLD = @import("../Inputs/Input.zig").CLICK_DRAG_THRESHOLD;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Ray = @import("../Math/CameraRay.zig").Ray;
const CameraView = @import("../Renderer/Renderer.zig").CameraView;
const ShapeGeometry = @import("../Renderer/ShapeGeometry.zig");
const PointerEvent = @import("../Events/PointerEventData.zig").PointerEvent;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const HoveredTag = EntityComponents.HoveredTag;
const PressedTag = EntityComponents.PressedTag;
const DropHoverTag = EntityComponents.DropHoverTag;
const DropReadyTag = EntityComponents.DropReadyTag;
const DisabledTag = EntityComponents.DisabledTag;
const DragSourceComponent = EntityComponents.DragSourceComponent;
const DropTargetComponent = EntityComponents.DropTargetComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const ObjectRefComponent = EntityComponents.ObjectRefComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const TransformComponent = EntityComponents.TransformComponent;

const PointerSystem = @This();

const Chain = std.ArrayList(Entity);
const ZERO = Vec3(f32){ .x = 0, .y = 0, .z = 0 };

/// What the pointer system is told once a frame
pub const Input = struct {
    /// the entity under the pointer, null if it is over nothing
    Target: ?Entity = null,
    /// where the pointer's ray met the target, in the world
    Position: Vec3(f32) = ZERO,
    /// the mouse in window pixels, which is what tells a drag from a click
    Pixel: Vec2(f32) = .{ .x = 0, .y = 0 },
    /// the view the pointer is cast through, which a drag follows the pointer across. Null when there is none:
    /// a drag then waits where it is until there is one again
    View: ?View = null,
    /// Shift is held, which a drag of a number field goes finer with
    Shift: bool = false,
};

/// The pointer's ray, and the camera of the view it is cast through
pub const View = struct {
    Ray: Ray,
    CameraView: CameraView,
};

/// A mouse button that is down, and what it went down on
const Held = struct {
    /// what it went down on: the entity under the pointer first, then each thing it is inside
    mChain: Chain = .empty,
    mPressPixel: Vec2(f32) = .{ .x = 0, .y = 0 },
    /// where the pointer's ray met that entity, in the world
    mGrabPosition: Vec3(f32) = ZERO,
    /// the pointer has moved far enough from where the button went down that this is a drag, not a click
    mIsDragging: bool = false,
    /// where the pointer was on the drag plane when the button went down, and as of the last drag event, in the
    /// grabbed entity's own units (see DragPoint). Null until there has been a view to work it out through
    mStartPoint: ?Vec3(f32) = null,
    mLastPoint: ?Vec3(f32) = null,
    /// for a drag of the left button that started on a drag source: the nearest one it went down on
    mSource: ?Entity = null,
};

/// The button drag and drop uses: other buttons still drag, they just carry nothing
const DROP_BUTTON: MouseCodes = .BUTTON_LEFT;

pub const empty: PointerSystem = .{};

/// What the pointer is over, the entity itself first and then each thing it is inside. Kept as a list rather than
/// worked out from the first entity again, so the rest still hear the pointer leave if that entity is deleted
mHovered: Chain = .empty,
/// What the last Update was told, which is what a press lands on
mInput: Input = .{},
mHeld: std.EnumArray(MouseCodes, Held) = .initFill(.{}),
/// What each button was on when it last came up, for the click that may follow the release
mReleased: std.EnumArray(MouseCodes, Chain) = .initFill(.empty),
/// Whether each button's last release ended a drag, which is never a click as well
mWasDragged: std.EnumArray(MouseCodes, bool) = .initFill(false),
/// The drop target with DropHoverTag: what the held drag source would be dropped on if let go now
mDropTarget: ?Entity = null,
/// The drop targets with DropReadyTag: everywhere the held drag source could be dropped
mDropReady: Chain = .empty,

pub fn Deinit(self: *PointerSystem, keep_allocator: std.mem.Allocator) void {
    self.mHovered.deinit(keep_allocator);
    self.mDropReady.deinit(keep_allocator);
    for (&self.mHeld.values) |*held| held.mChain.deinit(keep_allocator);
    for (&self.mReleased.values) |*chain| chain.deinit(keep_allocator);
    self.* = .empty;
}

/// Forgets everything without touching an entity, for when the world they are in is about to be thrown away
pub fn Reset(self: *PointerSystem) void {
    self.mHovered.clearRetainingCapacity();
    for (&self.mHeld.values) |*held| {
        held.mChain.clearRetainingCapacity();
        held.mIsDragging = false;
    }
    for (&self.mReleased.values) |*chain| chain.clearRetainingCapacity();
    self.mDropTarget = null;
    self.mDropReady.clearRetainingCapacity();
}

/// What the left button is carrying: the drag source of the drag in progress, null if there is none
pub fn Carrying(self: *const PointerSystem) ?Entity {
    const held = self.mHeld.get(DROP_BUTTON);
    if (!held.mIsDragging) return null;
    const source = held.mSource orelse return null;
    return if (source.IsActive()) source else null;
}

/// Whether any mouse button is down on something
pub fn IsHolding(self: *const PointerSystem) bool {
    for (self.mHeld.values) |held| {
        if (held.mChain.items.len > 0) return true;
    }
    return false;
}

/// Once a frame: where the pointer is and what is under it. Checked every frame rather than only when the mouse
/// moves, since what is under a still mouse can move, appear or go away
pub fn Update(self: *PointerSystem, engine_context: *EngineContext, input: Input) !void {
    const zone = Tracy.ZoneInit("PointerSystem::Update", @src());
    defer zone.Deinit();
    self.mInput = input;
    try self.UpdateHover(engine_context);
    for (std.enums.values(MouseCodes)) |button| try self.UpdateDrag(engine_context, button);
    try self.UpdateDropTarget(engine_context);
}

/// Moves DropHoverTag to whatever the drag source would be dropped on now, and DropReadyTag to everything it could be
fn UpdateDropTarget(self: *PointerSystem, engine_context: *EngineContext) !void {
    const carrying = self.Carrying();
    const new_target: ?Entity = if (carrying) |source| FindDropTarget(self.mHovered.items, source) else null;
    try self.SetDropTarget(engine_context, new_target);
    try self.SetDropReady(engine_context, carrying);
}

/// Moves DropReadyTag to every enabled drop target in `carrying`'s world that takes it, off all of them for null.
/// Worked out again each frame of a drag, since an inspector can be built again with new fields during one
fn SetDropReady(self: *PointerSystem, engine_context: *EngineContext, carrying: ?Entity) !void {
    if (carrying == null and self.mDropReady.items.len == 0) return;
    const zone = Tracy.ZoneInit("PointerSystem::SetDropReady", @src());
    defer zone.Deinit();

    var ready: Chain = .empty;
    if (carrying) |source| {
        const scratch_allocator = engine_context.Scratch();
        const targets = try source.mManager.mEManager.GetGroup(scratch_allocator, .{ .Component = DropTargetComponent });
        for (targets.items) |target_id| {
            const target = Entity{ .mID = target_id, .mManager = source.mManager };
            if (target.Eq(source) or IsDisabled(target)) continue;
            if (Takes(target.GetComponent(DropTargetComponent).?.*, source)) try ready.append(scratch_allocator, target);
        }
    }

    for (self.mDropReady.items) |entity| {
        if (!entity.IsActive() or Contains(ready.items, entity)) continue;
        try entity.SetTag(engine_context, DropReadyTag, false);
    }
    for (ready.items) |entity| {
        try entity.SetTag(engine_context, DropReadyTag, true);
    }
    try Assign(&self.mDropReady, self.World().Keep(), ready.items);
}

fn SetDropTarget(self: *PointerSystem, engine_context: *EngineContext, new_target: ?Entity) !void {
    if (self.mDropTarget) |old| {
        if (new_target != null and old.Eq(new_target.?)) return;
        if (old.IsActive()) try old.SetTag(engine_context, DropHoverTag, false);
    }
    self.mDropTarget = new_target;
    if (new_target) |target| {
        try target.SetTag(engine_context, DropHoverTag, true);
    }
}

/// The nearest drop target in `chain` (what the pointer is over, then each thing it is inside) that takes `source`.
/// A source isn't dropped on itself
fn FindDropTarget(chain: []const Entity, source: Entity) ?Entity {
    for (chain) |entity| {
        if (!entity.IsActive() or entity.Eq(source)) continue;
        const drop_target = entity.GetComponent(DropTargetComponent) orelse continue;
        if (Takes(drop_target.*, source)) return entity;
    }
    return null;
}

/// Whether the source has any of the components the target takes, and a file or object it carries is of the type the
/// target asks for
pub fn Takes(drop_target: DropTargetComponent, source: Entity) bool {
    if (!HasAccepted(drop_target, source)) return false;
    if (drop_target.mExtensions.len > 0) {
        if (source.GetComponent(FileRefComponent)) |file_ref| {
            if (!HasExtension(drop_target.mExtensions, file_ref.mRelPath.items)) return false;
        }
    }
    if (drop_target.mObjectKind) |kind| {
        if (source.GetComponent(ObjectRefComponent)) |object_ref| {
            if (std.meta.activeTag(object_ref.mObject) != kind) return false;
        }
    }
    return true;
}

fn HasAccepted(drop_target: DropTargetComponent, source: Entity) bool {
    const ecs = &source.mManager.mEManager.mECSManager;
    for (drop_target.mAccepts) |component_ind| {
        if (ecs.HasComponentInd(component_ind, source.mID)) return true;
    }
    return false;
}

fn HasExtension(extensions: []const []const u8, path: []const u8) bool {
    const extension = std.fs.path.extension(path);
    for (extensions) |accepted| {
        if (std.ascii.eqlIgnoreCase(extension, accepted)) return true;
    }
    return false;
}

fn UpdateHover(self: *PointerSystem, engine_context: *EngineContext) !void {
    const new_chain = try EnabledChainOf(engine_context.Scratch(), self.mInput.Target);

    //left: in the old chain and not the new one. The ones that are gone altogether have nothing left to tell
    for (self.mHovered.items) |entity| {
        if (!entity.IsActive() or Contains(new_chain.items, entity)) continue;
        try entity.SetTag(engine_context, HoveredTag, false);
        try Send(engine_context, entity, .{ .PointerExit = .{} });
    }
    //entered: in the new chain and not the old one
    for (new_chain.items) |entity| {
        if (Contains(self.mHovered.items, entity)) continue;
        try entity.SetTag(engine_context, HoveredTag, true);
        try Send(engine_context, entity, .{ .PointerEnter = .{} });
    }

    try Assign(&self.mHovered, self.World().Keep(), new_chain.items);
}

/// A held button becomes a drag once the mouse is CLICK_DRAG_THRESHOLD from where it went down, the same distance
/// the input manager stops calling a release a click at. From then on what it holds hears how the pointer moves
fn UpdateDrag(self: *PointerSystem, engine_context: *EngineContext, button: MouseCodes) !void {
    const held = self.mHeld.getPtr(button);
    const target = if (held.mChain.items.len > 0) held.mChain.items[0] else return;

    if (!held.mIsDragging) {
        if (self.mInput.Pixel.Distance(held.mPressPixel) < CLICK_DRAG_THRESHOLD) return;
        held.mIsDragging = true;
        //picked up: the nearest drag source it went down on
        if (button == DROP_BUTTON) {
            for (held.mChain.items) |entity| {
                if (entity.IsActive() and entity.HasComponent(DragSourceComponent)) {
                    held.mSource = entity;
                    break;
                }
            }
        }
        for (held.mChain.items) |entity| {
            if (!entity.IsActive()) continue;
            try Send(engine_context, entity, .{ .PointerDragStart = .{ .mButton = button, .mTarget = target } });
        }
    }

    const point = DragPoint(held.*, self.mInput) orelse return;
    //no view yet when the button went down: the drag is measured from the first point there is
    const start = held.mStartPoint orelse point;
    const last = held.mLastPoint orelse point;
    held.mStartPoint = start;
    held.mLastPoint = point;

    const delta = point.SubVec(last);
    if (delta.x == 0 and delta.y == 0 and delta.z == 0) return;
    for (held.mChain.items) |entity| {
        if (!entity.IsActive()) continue;
        try Send(engine_context, entity, .{ .PointerDrag = .{
            .mButton = button,
            .mDelta = delta,
            .mTotal = point.SubVec(start),
            .mTarget = target,
        } });
    }
}

/// Where the pointer is on the plane a drag is measured across, in the units the grabbed entity is placed in, so
/// something dragged can add a drag's delta to its own translation and stay under the pointer:
///   - an overlay entity: the point on its scene's canvas, in canvas units
///   - a world entity: the point on the plane facing the camera through where it was grabbed, in world units
fn DragPoint(held: Held, input: Input) ?Vec3(f32) {
    const view = input.View orelse return null;
    const target = held.mChain.items[0];
    if (!target.IsActive()) return null;

    switch (target.GetLayer()) {
        .OverlayLayer => return ShapeGeometry.WorldCanvas(target.mManager, view.CameraView).RayToCanvasPoint(view.Ray),
        .GameLayer => {
            const normal = (Vec3(f32){ .x = 0, .y = 0, .z = 1 }).QuatRotate(view.CameraView.Pose.Rotation);
            const facing = view.Ray.Dir.Dot(normal);
            if (facing == 0) return null;
            const t = held.mGrabPosition.SubVec(view.Ray.Origin).Dot(normal) / facing;
            if (t < 0) return null;
            return view.Ray.Origin.AddVec(view.Ray.Dir.MulScalar(t));
        },
    }
}

/// `point`, a spot in the world (like Input.Position), in `entity`'s own space: before its scale, the space its
/// children and its text are laid out in. An overlay entity's is put on its canvas through `view` first, so it is null
/// with no view. Null too for an entity scaled to nothing
pub fn LocalPoint(entity: Entity, point: Vec3(f32), view: ?View) ?Vec2(f32) {
    const transform = entity.GetComponent(TransformComponent) orelse return null;
    var placed = point;
    if (entity.GetLayer() == .OverlayLayer) {
        const through = view orelse return null;
        placed = ShapeGeometry.WorldCanvas(entity.mManager, through.CameraView).ToCanvasPoint(point);
    }
    return LocalVector(entity, placed.SubVec(transform.GetWorldPosition()));
}

/// `moved`, a distance in the units `entity` is placed in (a drag's, see PointerDragEvent), in its own space: turned
/// back by its rotation and taken out of its scale. Null for an entity scaled to nothing
pub fn LocalVector(entity: Entity, moved: Vec3(f32)) ?Vec2(f32) {
    const transform = entity.GetComponent(TransformComponent) orelse return null;
    const scale = transform.GetWorldScale();
    if (scale.x == 0 or scale.y == 0) return null;
    const local = moved.InvQuatRotate(transform.GetWorldRotation());
    return .{ .x = local.x / scale.x, .y = local.y / scale.y };
}

/// A mouse button went down: on whatever the pointer is over as of the last Update
pub fn OnPressed(self: *PointerSystem, engine_context: *EngineContext, button: MouseCodes) !void {
    const zone = Tracy.ZoneInit("PointerSystem::OnPressed", @src());
    defer zone.Deinit();
    const held = self.mHeld.getPtr(button);
    try Assign(&held.mChain, self.World().Keep(), self.mHovered.items);
    held.mPressPixel = self.mInput.Pixel;
    held.mGrabPosition = self.mInput.Position;
    held.mIsDragging = false;
    held.mStartPoint = null;
    held.mLastPoint = null;
    held.mSource = null;

    const target = if (held.mChain.items.len > 0) held.mChain.items[0] else return;
    //where a drag would be measured from
    held.mStartPoint = DragPoint(held.*, self.mInput);
    held.mLastPoint = held.mStartPoint;

    for (held.mChain.items) |entity| {
        if (!entity.IsActive()) continue;
        try entity.SetTag(engine_context, PressedTag, true);
        try Send(engine_context, entity, .{ .PointerPressed = .{ .mButton = button, .mPosition = self.mInput.Position, .mTarget = target } });
    }
}

/// A mouse button came up: whatever it went down on is let go, wherever the pointer is now, and its drag ends
pub fn OnReleased(self: *PointerSystem, engine_context: *EngineContext, button: MouseCodes) !void {
    const zone = Tracy.ZoneInit("PointerSystem::OnReleased", @src());
    defer zone.Deinit();
    const held = self.mHeld.getPtr(button);
    //kept for the click that follows a release in place
    try Assign(self.mReleased.getPtr(button), self.World().Keep(), held.mChain.items);
    const released = self.mReleased.get(button).items;
    const was_dragging = held.mIsDragging;
    const total = if (held.mStartPoint != null and held.mLastPoint != null) held.mLastPoint.?.SubVec(held.mStartPoint.?) else ZERO;
    self.mWasDragged.set(button, was_dragging);

    //let go over something that takes what it carries: dropped there
    if (button == DROP_BUTTON) {
        if (self.Carrying()) |source| {
            if (self.mDropTarget) |drop_target| {
                if (drop_target.IsActive()) try Send(engine_context, drop_target, .{ .PointerDropped = .{ .mSource = source, .mPosition = self.mInput.Position } });
            }
        }
        try self.SetDropTarget(engine_context, null);
        try self.SetDropReady(engine_context, null);
        held.mSource = null;
    }

    held.mChain.clearRetainingCapacity();
    held.mIsDragging = false;

    const target = if (released.len > 0) released[0] else return;
    for (released) |entity| {
        if (!entity.IsActive()) continue;
        //another button may still be holding it
        if (!self.IsHeld(entity)) try entity.SetTag(engine_context, PressedTag, false);
        if (was_dragging) try Send(engine_context, entity, .{ .PointerDragEnd = .{ .mButton = button, .mTotal = total, .mTarget = target } });
        try Send(engine_context, entity, .{ .PointerReleased = .{ .mButton = button, .mPosition = self.mInput.Position, .mTarget = target } });
    }
}

/// The release just before this was a click (the input manager's: the button came up where it went down). It
/// clicks what was under the pointer both when the button went down and now: pressing on a button's label and
/// letting go on its background clicks the button, which was under both, but not the label. A release that ended
/// a drag clicks nothing, even if the pointer came back to where it started
pub fn OnClicked(self: *PointerSystem, engine_context: *EngineContext, button: MouseCodes, clicks: u8) !void {
    const zone = Tracy.ZoneInit("PointerSystem::OnClicked", @src());
    defer zone.Deinit();
    const released = self.mReleased.getPtr(button);
    defer released.clearRetainingCapacity();
    if (self.mWasDragged.get(button)) return;

    const target = if (self.mHovered.items.len > 0) self.mHovered.items[0] else return;
    for (released.items) |entity| {
        if (!entity.IsActive() or !Contains(self.mHovered.items, entity)) continue;
        try Send(engine_context, entity, .{ .PointerClicked = .{
            .mButton = button,
            .mClicks = clicks,
            .mPosition = self.mInput.Position,
            .mTarget = target,
        } });
    }
}

/// Whether any button that is down went down on `entity`
fn IsHeld(self: *const PointerSystem, entity: Entity) bool {
    for (self.mHeld.values) |held| {
        if (Contains(held.mChain.items, entity)) return true;
    }
    return false;
}

/// `entity` and then each thing it is inside, up to the top of its hierarchy. Empty for null
pub fn ChainOf(scratch_allocator: std.mem.Allocator, entity: ?Entity) !Chain {
    var chain: Chain = .empty;
    var current = entity orelse return chain;
    if (!current.IsActive()) return chain;
    while (true) {
        try chain.append(scratch_allocator, current);
        current = current.GetParent() orelse break;
    }
    return chain;
}

/// ChainOf, starting from the first entity that isn't disabled or inside a disabled one: what the pointer is over when
/// `entity` is under it
pub fn EnabledChainOf(scratch_allocator: std.mem.Allocator, entity: ?Entity) !Chain {
    var chain = try ChainOf(scratch_allocator, entity);
    //everything up to the outermost disabled entity goes, that one included
    var outermost: ?usize = null;
    for (chain.items, 0..) |link, i| {
        if (link.HasComponent(DisabledTag)) outermost = i;
    }
    if (outermost) |index| try chain.replaceRange(scratch_allocator, 0, index + 1, &.{});
    return chain;
}

/// Whether `entity` is disabled (DisabledTag), or inside an entity that is
pub fn IsDisabled(entity: Entity) bool {
    var current = entity;
    while (true) {
        if (current.HasComponent(DisabledTag)) return true;
        current = current.GetParent() orelse return false;
    }
}

/// Whether `entity` is in `chain`
pub fn Contains(chain: []const Entity, entity: Entity) bool {
    for (chain) |other| {
        if (other.Eq(entity)) return true;
    }
    return false;
}

fn Assign(chain: *Chain, keep_allocator: std.mem.Allocator, entities: []const Entity) !void {
    chain.clearRetainingCapacity();
    try chain.appendSlice(keep_allocator, entities);
}

fn Send(_: *EngineContext, entity: Entity, event: PointerEvent) !void {
    try entity.mManager.mPointerEventManager.Insert(entity.mManager.Keep(), .Pointer, .{ .mEntity = entity, .mEvent = event });
}

/// The world this is the pointer of
fn World(self: *PointerSystem) *WorldManager {
    return @fieldParentPtr("mPointerSystem", self);
}
