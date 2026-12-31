//! The scene stack, in the editor's own UI: a drawer in the Scenes tab, under the tree of scenes (HierarchyPanel). Closed,
//! as it starts, it is a bar along the bottom of the tab. Clicking the bar opens it: the tree is hidden, so the bar goes to
//! the top and the stack fills the rest, and clicking it again puts it back.
//! Open, it lists the scenes of the world being worked on, or of the one being played, as they are in its stack, the top
//! first, which is the order they get events and run their scripts in: the overlay scenes, then the game ones. A child scene
//! is a row like any other, with its parent's name after its own, and one that isn't in the stack isn't listed
//! (Scene.IsInStack). Each row starts with the scene's color, as in the tree, and ends with its priority
//! (StackPosComponent). Clicking a row selects its scene, and the selected scene's row is highlighted however it was
//! selected. The rows are made again when the stack changes, and otherwise only their texts are.
//! Dragging a row moves its scene in the stack (WorldManager.MoveScene), as one undo step: while it is held over the list a
//! line shows between which rows it will land, always inside its layer, and none where it would stay in its place. This only
//! changes the order: what is a child of what is changed by dragging in the tree
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const UIManager = @import("../UI/UIManager.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const PointerDroppedEvent = @import("../Events/PointerEventData.zig").PointerDroppedEvent;
const Histories = @import("../Undo/Histories.zig");
const RowRename = @import("RowRename.zig");
const Vec3 = @import("../Math/MathTypes.zig").Vec3;
const HierarchyPanel = @import("HierarchyPanel.zig");
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const SelectedTag = EntityComponents.SelectedTag;
const ShapeComponent = EntityComponents.ShapeComponent;
const TransformComponent = EntityComponents.TransformComponent;
const DragSourceComponent = EntityComponents.DragSourceComponent;
const DropTargetComponent = EntityComponents.DropTargetComponent;
const ObjectRefComponent = EntityComponents.ObjectRefComponent;
const StackPosComponent = @import("../ECSComponents/SComponents.zig").StackPosComponent;

const SceneStackPanel = @This();

/// How thick the line where a dragged row will land is
const LINE_HEIGHT: f32 = 2;
/// How far in front of the list it is, so it is drawn over the rows
const LINE_DEPTH: f32 = Widgets.DEPTH_STEP * 6;

const Row = struct {
    Scene: Scene,
    Header: Entity,
    /// the parent's name, empty for a scene at the top
    Parent: Entity,
    Priority: Entity,
};

/// The tab's page it is built into, folded away while another tab is picked
mPage: Entity = .uninit,
/// The scenes' tree, hidden while it is open
mTreeArea: Entity = .uninit,
/// The bar, its arrow, and what clicking it folds
mBar: Entity = .uninit,
mArrow: Entity = .uninit,
mContent: Entity = .uninit,
mArea: Entity = .uninit,
/// The rows with their headings, null while none are built
mList: ?Entity = null,
/// The scenes in the stack as they were when the rows were made, the top first
mRows: std.ArrayList(Row) = .empty,
/// The line between two rows where a dragged one will land, only drawn while there is one. Made with the rows
mLine: Entity = .uninit,

/// Where a dragged row goes when it is let go
const Landing = struct {
    /// its scene's new place in the stack, 0 at the bottom
    Position: usize,
    /// the edge between the rows it will be between, up from the middle of the list
    LineY: f32,
};

/// Builds it, closed, at the bottom of `page`, under `tree_area`, which fills the rest of it
pub fn Build(engine_context: *EngineContext, page: Entity, tree_area: Entity) !SceneStackPanel {
    const zone = Tracy.ZoneInit("SceneStackPanel::Build", @src());
    defer zone.Deinit();
    const drawer = try Widgets.CollapsingHeader(engine_context, .{ .Entity = page }, "Scene Stack", false);
    //a bar that is seen as one, not a row of the tree over it
    try UIManager.Style(engine_context, drawer.Header, "Tab");
    const content = drawer.Content.?;
    content.GetComponentMut(LayoutComponent).?.mHeight = .{ .Fill = 1 };
    const area = try Widgets.ScrollArea(engine_context, .{ .Entity = content });
    _ = try area.AddComponent(engine_context, SurfaceComponent{});
    try UIManager.Style(engine_context, area, "Window");
    //the whole list, not each row: a row lands between two others, wherever over them it is let go
    _ = try area.AddComponent(engine_context, DropTargetComponent.Objects(.scene_layer));
    try AddNote(engine_context, area, "The top scene gets events first");
    return .{ .mPage = page, .mTreeArea = tree_area, .mBar = drawer.Header, .mArrow = drawer.Arrow, .mContent = content, .mArea = area };
}

pub fn Deinit(self: *SceneStackPanel, keep_allocator: std.mem.Allocator) void {
    self.mRows.deinit(keep_allocator);
}

/// Whether the stack is shown rather than the tree
pub fn IsOpen(self: *const SceneStackPanel) bool {
    return !self.mContent.GetComponent(LayoutComponent).?.mCollapsed;
}

/// Closes it if it is open, as clicking the bar does: the tree is back after the next Update
pub fn Close(self: *const SceneStackPanel, engine_context: *EngineContext) !void {
    if (self.IsOpen()) try WidgetActions.Fold(engine_context, self.mContent, self.mArrow);
}

/// The row of `scene` while it is open, to be renamed in. Null for one with no row here
pub fn RowOf(self: *const SceneStackPanel, scene: Scene) ?RowRename.Row {
    if (!self.IsOpen()) return null;
    for (self.mRows.items) |row| {
        if (row.Scene.Eq(scene)) return .{ .Header = row.Header, .Label = UIManager.LabelOf(row.Header).? };
    }
    return null;
}

/// Once a frame, before the scenes' tree is updated and before layout: the tree hidden while this is open, and then, with
/// the tab shown, the rows brought up to date with `world`'s stack
pub fn Update(self: *SceneStackPanel, engine_context: *EngineContext, world: *WorldManager, selected: ?SelectedObject) !void {
    const zone = Tracy.ZoneInit("SceneStackPanel::Update", @src());
    defer zone.Deinit();
    const is_open = self.IsOpen();
    const tree_item = self.mTreeArea.GetComponentMut(LayoutComponent).?;
    if (tree_item.mCollapsed != is_open) {
        tree_item.mCollapsed = is_open;
        try self.mTreeArea.MarkLayoutDirty(engine_context);
    }
    if (!is_open or self.mPage.GetComponent(LayoutComponent).?.mCollapsed) return;

    const stack = (try world.GetSceneStackIDs(engine_context.ProgramScratch())).items;
    if (!self.IsBuiltFor(world, stack)) try self.Rebuild(engine_context, world, stack);
    const target: ?Scene = if (selected) |object| (if (object == .scene_layer) object.scene_layer else null) else null;
    for (self.mRows.items) |row| {
        try WidgetActions.SetText(engine_context, row.Header, HierarchyPanel.SceneRowName(engine_context, row.Scene));
        const parent_text = if (row.Scene.GetParent()) |parent| try std.fmt.allocPrint(engine_context.ProgramScratch(), "in {s}", .{HierarchyPanel.ObjectName(parent)}) else "";
        try WidgetActions.SetText(engine_context, row.Parent, parent_text);
        const priority = row.Scene.GetComponent(StackPosComponent).?.mPriority;
        try WidgetActions.SetText(engine_context, row.Priority, try std.fmt.allocPrint(engine_context.ProgramScratch(), "{d}", .{priority}));

        if (target != null and target.?.Eq(row.Scene)) {
            try WidgetActions.Select(engine_context, row.Header);
        } else {
            try row.Header.SetTag(engine_context, SelectedTag, false);
        }
    }
    try self.ShowLine(engine_context);
}

/// A row let go over the list: its scene moved where the line was, in `world`. Nothing for a drop on anything else, or
/// when the stack has changed since the rows were made
pub fn OnDrop(self: *const SceneStackPanel, engine_context: *EngineContext, on: Entity, dropped: PointerDroppedEvent, world: *WorldManager) !void {
    if (!on.Eq(self.mArea)) return;
    const scratch_allocator = engine_context.Scratch();
    if (!self.IsBuiltFor(world, (try world.GetSceneStackIDs(scratch_allocator)).items)) return;
    const landing = self.LandingAt(dropped.mSource, dropped.mPosition) orelse return;
    const scene = self.SceneOf(dropped.mSource).?;
    const name = std.fmt.allocPrint(engine_context.ProgramScratch(), "Move {s} in the Stack", .{HierarchyPanel.ObjectName(scene)}) catch "Move Scene in the Stack";
    try Histories.Record(engine_context, scene, name, WorldManager.MoveScene, .{ world, scratch_allocator, scene, landing.Position });
}

// the line where the row held over the list would land, hidden while none is
fn ShowLine(self: *const SceneStackPanel, engine_context: *EngineContext) !void {
    const pointer = &self.mArea.mManager.mPointerSystem;
    const landing: ?Landing = blk: {
        const target = pointer.mDropTarget orelse break :blk null;
        if (!target.Eq(self.mArea)) break :blk null;
        break :blk self.LandingAt(pointer.Carrying() orelse break :blk null, pointer.mInput.Position);
    };
    const surface = self.mLine.GetComponentMut(SurfaceComponent).?;
    surface.mShouldRender = landing != null;
    const shown = landing orelse return;
    self.mLine.GetComponentMut(ShapeComponent).?.GetQuadMut().?.Size = .{ .x = SizeOf(self.mRows.items[0]).x, .y = LINE_HEIGHT };
    try self.mLine.SetTranslation(engine_context, Vec3(f32){ .x = 0, .y = shown.LineY, .z = LINE_DEPTH });
}

/// Where the row whose header is `source` lands if it is let go at `point` (in the world, as Input.Position is): between
/// the rows of its layer whose middles are over and under it, so past the last of them at that end. Null for something else
/// than a row, and where it would stay in its place
fn LandingAt(self: *const SceneStackPanel, source: Entity, point: Vec3(f32)) ?Landing {
    const rows = self.mRows.items;
    const from = for (rows, 0..) |row, i| {
        if (row.Header.Eq(source)) break i;
    } else return null;
    const list = self.mList orelse return null;
    const height = (PointerSystem.LocalPoint(list, point, list.mManager.mPointerSystem.mInput.View) orelse return null).y;

    //its layer's rows are next to each other
    const layer = rows[from].Scene.GetLayer();
    var first = from;
    while (first > 0 and rows[first - 1].Scene.GetLayer() == layer) first -= 1;
    var end = from + 1;
    while (end < rows.len and rows[end].Scene.GetLayer() == layer) end += 1;

    //the row it goes over, `end` for under them all
    var over = first;
    while (over < end and MiddleOf(list, rows[over]) > height) over += 1;
    if (over == from or over == from + 1) return null;
    const to = if (over > from) over - 1 else over;
    const line = if (over < end) MiddleOf(list, rows[over]) + SizeOf(rows[over]).y / 2 else MiddleOf(list, rows[end - 1]) - SizeOf(rows[end - 1]).y / 2;
    return .{ .Position = rows.len - 1 - to, .LineY = line };
}

// how far up from the middle of the list the row's is, as it was laid out last
fn MiddleOf(list: Entity, row: Row) f32 {
    const place = row.Header.GetComponent(TransformComponent).?.GetWorldPosition().SubVec(list.GetComponent(TransformComponent).?.GetWorldPosition());
    return PointerSystem.LocalVector(list, place).?.y;
}

fn SizeOf(row: Row) @FieldType(ShapeComponent.Quad, "Size") {
    return row.Header.GetComponent(ShapeComponent).?.GetQuad().?.Size;
}

/// The scene whose row `entity` is, which a left click on it selects. Null for anything else
pub fn SceneOf(self: *const SceneStackPanel, entity: Entity) ?Scene {
    for (self.mRows.items) |row| {
        if (row.Header.Eq(entity)) return row.Scene;
    }
    return null;
}

fn IsBuiltFor(self: *const SceneStackPanel, world: *WorldManager, stack: []const Scene.Type) bool {
    if (self.mList == null or self.mRows.items.len != stack.len) return false;
    for (self.mRows.items, stack) |row, id| {
        if (!row.Scene.Eq(world.GetScene(id))) return false;
    }
    return true;
}

// the old rows deleted, and one made for each scene of `stack` under its layer's heading. Update puts their texts in
fn Rebuild(self: *SceneStackPanel, engine_context: *EngineContext, world: *WorldManager, stack: []const Scene.Type) !void {
    const zone = Tracy.ZoneInit("SceneStackPanel::Rebuild", @src());
    defer zone.Deinit();
    if (self.mList) |list| try Widgets.Remove(engine_context, list, &.{});
    self.mList = null;
    self.mRows.clearRetainingCapacity();

    const list = try Widgets.Tree(engine_context, .{ .Entity = self.mArea });
    self.mList = list;
    var heading: ?Scene.LayerType = null;
    for (stack) |id| {
        const scene = world.GetScene(id);
        const layer = scene.GetLayer();
        if (heading != layer) {
            heading = layer;
            try AddNote(engine_context, list, if (layer == .OverlayLayer) "OVERLAY" else "GAME");
        }
        const node = try Widgets.TreeNode(engine_context, .{ .Entity = list }, "", .{ .Leaf = true, .Stripe = HierarchyPanel.SceneColor(scene) });
        //what dragging the row carries: the scene, which a reference field takes too
        _ = try node.Header.AddComponent(engine_context, DragSourceComponent{});
        _ = try node.Header.AddComponent(engine_context, ObjectRefComponent{ .mObject = .Of(scene) });
        const parent = try Widgets.Label(engine_context, .{ .Entity = node.Header }, "");
        try UIManager.Style(engine_context, parent, "TextDim");
        //pushes the priority to the right
        parent.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
        const priority = try Widgets.Label(engine_context, .{ .Entity = node.Header }, "");
        try self.mRows.append(engine_context.ProgramKeep(), .{ .Scene = scene, .Header = node.Header, .Parent = parent, .Priority = priority });
    }
    //not laid out: it has no layout component, as a scrollbar's thumb hasn't
    self.mLine = try Widgets.PartQuad(engine_context, list, "Drop Line", "DropLine");
    self.mLine.GetComponentMut(SurfaceComponent).?.mShouldRender = false;
    try self.mArea.MarkLayoutDirty(engine_context);
}

fn AddNote(engine_context: *EngineContext, parent: Entity, text: []const u8) !void {
    try UIManager.Style(engine_context, try Widgets.Label(engine_context, .{ .Entity = parent }, text), "TextDim");
}
