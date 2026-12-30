//! The scene stack drawer in the Scenes tab (EditorPanels/SceneStackPanel.zig): a bar at the bottom that goes to the top
//! when it is opened, with the scenes' tree hidden meanwhile, a row for each scene in the stack in its order, following
//! moves, renames and the selection, and a row dragged with the mouse landing where the line shows. No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIManager = @import("../../UI/UIManager.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const HierarchyPanel = @import("../../EditorPanels/HierarchyPanel.zig").HierarchyPanel;
const SceneStackPanel = @import("../../EditorPanels/SceneStackPanel.zig");
const SelectedObject = @import("../../Programs/EditorProgram.zig").SelectedObject;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const SelectedTag = EntityComponents.SelectedTag;
const TextComponent = EntityComponents.TextComponent;
const TransformComponent = EntityComponents.TransformComponent;
const SceneComponents = @import("../../ECSComponents/SComponents.zig");
const StackPosComponent = SceneComponents.StackPosComponent;

const SurfaceComponent = EntityComponents.SurfaceComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const PointerSystem = @import("../../Pointer/PointerSystem.zig");
const CameraRay = @import("../../Math/CameraRay.zig");
const ShapeGeometry = @import("../../Renderer/ShapeGeometry.zig");
const Histories = @import("../../Undo/Histories.zig");

const PAGE_HEIGHT: f32 = 600;

const TestTab = struct {
    mEngineContext: *EngineContext,
    mPage: Entity = .uninit,
    mTree: HierarchyPanel(Scene) = .{},
    mPanel: SceneStackPanel = .{},
    mHistories: Histories = .{},

    fn Init() !*TestTab {
        const self = try std.heap.page_allocator.create(TestTab);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        engine_context.mEditorWorld.mOverlayScaleMode = .ConstantPixelSize;
        try engine_context.mGameWorld.Init(engine_context);
        self.mHistories.Init(engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        const ui_scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        ui_scene.GetComponentMut(SceneComponents.SceneComponent).?.mLayoutArea = .{ .x = 1920, .y = 1080 };
        //the shell's tab page
        self.mPage = try ui_scene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try self.mPage.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column, .mWidth = .{ .Fixed = 300 }, .mHeight = .{ .Fixed = PAGE_HEIGHT } });
        self.mTree = try HierarchyPanel(Scene).Build(engine_context, self.mPage);
        self.mPanel = try SceneStackPanel.Build(engine_context, self.mPage, self.mTree.mArea);
        return self;
    }

    fn Deinit(self: *TestTab) void {
        const engine_context = self.mEngineContext;
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        self.mPanel.Deinit(engine_context.ProgramKeep());
        self.mTree.Deinit(engine_context.ProgramKeep());
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn World(self: *TestTab) *WorldManager {
        return &self.mEngineContext.mGameWorld;
    }

    /// As the editor does each frame, then layout and world transforms
    fn Frame(self: *TestTab, selected: ?SelectedObject) !void {
        const engine_context = self.mEngineContext;
        try self.mPanel.Update(engine_context, self.World(), selected);
        try self.mTree.Update(engine_context, self.World(), selected);
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{&engine_context.mEditorWorld});
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mEditorWorld});
    }

    /// The mouse over `target`, `height` up from the middle of the screen
    fn PointAt(self: *TestTab, target: Entity, height: f32) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mEditorWorld;
        const pose = CameraRay.Pose{ .Position = .{ .x = 0, .y = 0, .z = 0 }, .Rotation = .{ .w = 1, .x = 0, .y = 0, .z = 0 } };
        const fov: f32 = std.math.degreesToRadians(@as(f32, 60));
        const pixel = @FieldType(PointerSystem.Input, "Pixel"){ .x = 960, .y = 540 - height };
        const view = PointerSystem.View{
            .Ray = CameraRay.MakeRay(pose, CameraRay.ComputeRayParams(fov, 1920, 1080), pixel),
            .CameraView = .{ .Pose = pose, .TanHalfFov = @tan(fov / 2), .TargetWidth = 1920, .TargetHeight = 1080, .FarDistance = 1000, .DisplayScale = 1 },
        };
        const position = ShapeGeometry.WorldCanvas(world, view.CameraView).ToWorldPoint(.{ .x = 0, .y = height, .z = 0 });
        try world.mPointerSystem.Update(engine_context, .{ .Target = target, .Position = position, .Pixel = pixel, .View = view });
    }

    fn MiddleOf(self: *TestTab, row: usize) f32 {
        return self.mPanel.mRows.items[row].Header.GetComponent(TransformComponent).?.GetWorldPosition().y;
    }

    /// Picks row `from` up and holds it over row `over`, `off` up from its middle
    fn Drag(self: *TestTab, from: usize, over: usize, off: f32) !void {
        const rows = self.mPanel.mRows.items;
        const pointer = &self.mEngineContext.mEditorWorld.mPointerSystem;
        try self.PointAt(rows[from].Header, self.MiddleOf(from));
        try pointer.OnPressed(self.mEngineContext, .BUTTON_LEFT);
        //far enough to be a drag, and then where it is held
        try self.PointAt(rows[from].Header, self.MiddleOf(from) + 50);
        try self.PointAt(rows[over].Header, self.MiddleOf(over) + off);
        try self.Frame(null);
    }

    /// Lets go of it, and hands the panel the drop as the editor does
    fn Drop(self: *TestTab) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mEditorWorld;
        const queued = world.mPointerEventManager.mEventsArray.getPtr(.Pointer);
        queued.clearRetainingCapacity();
        try world.mPointerSystem.OnReleased(engine_context, .BUTTON_LEFT);
        for (queued.items) |event| {
            if (event.mEvent == .PointerDropped) try self.mPanel.OnDrop(engine_context, event.mEntity, event.mEvent.PointerDropped, self.World());
        }
        queued.clearRetainingCapacity();
        try self.Frame(null);
    }

    /// The line is drawn `off` up from the middle of `row`, or not at all for null
    fn ExpectLine(self: *TestTab, at: ?struct { usize, f32 }) !void {
        const line = self.mPanel.mLine;
        try std.testing.expectEqual(at != null, line.GetComponent(SurfaceComponent).?.mShouldRender);
        const row, const off = at orelse return;
        try std.testing.expectApproxEqAbs(self.MiddleOf(row) + off, line.GetComponent(TransformComponent).?.GetWorldPosition().y, 0.01);
    }

    fn Steps(self: *TestTab) usize {
        return self.mHistories.mMain.mSteps.items.len;
    }

    /// What clicking the bar does (the stock Fold script)
    fn ClickBar(self: *TestTab) !void {
        try WidgetActions.Fold(self.mEngineContext, self.mPanel.mContent, .uninit);
    }

    fn New(self: *TestTab, layer: Scene.LayerType, name: []const u8) !Scene {
        const scene = try self.World().NewScene(self.mEngineContext, layer, Scene.DefaultConfig);
        try scene.SetName(self.mEngineContext, name);
        return scene;
    }

    fn IsHidden(entity: Entity) bool {
        return entity.GetComponent(LayoutComponent).?.mCollapsed;
    }

    fn BarHeight(self: *TestTab) f32 {
        return self.mPanel.mBar.GetComponent(TransformComponent).?.GetTranslation().y;
    }

    /// Each row as its name, its parent's and its priority
    fn Expect(self: *TestTab, rows: []const [3][]const u8) !void {
        try std.testing.expectEqual(rows.len, self.mPanel.mRows.items.len);
        for (rows, self.mPanel.mRows.items) |expected, row| {
            for (expected, [_]Entity{ UIManager.LabelOf(row.Header).?, row.Parent, row.Priority }) |text, label| {
                try std.testing.expectEqualStrings(text, label.GetComponent(TextComponent).?.mText.items);
            }
        }
    }

    fn ExpectHighlighted(self: *TestTab, scene: ?Scene) !void {
        for (self.mPanel.mRows.items) |row| {
            try std.testing.expectEqual(scene != null and scene.?.Eq(row.Scene), row.Header.HasComponent(SelectedTag));
        }
    }
};

test "the bar is at the bottom under the tree, and at the top over the stack while it is open" {
    const tab = try TestTab.Init();
    defer tab.Deinit();
    _ = try tab.New(.GameLayer, "Level");

    //closed to start with: the tree is shown, and nothing is made for the stack
    try tab.Frame(null);
    try std.testing.expect(TestTab.IsHidden(tab.mPanel.mContent) and !TestTab.IsHidden(tab.mTree.mArea));
    try std.testing.expectEqual(@as(usize, 1), tab.mTree.mRows.items.len);
    try tab.Expect(&.{});
    try std.testing.expect(tab.BarHeight() < -PAGE_HEIGHT / 2 + 40);

    try tab.ClickBar();
    try tab.Frame(null);
    try std.testing.expect(!TestTab.IsHidden(tab.mPanel.mContent) and TestTab.IsHidden(tab.mTree.mArea));
    try tab.Expect(&.{.{ "Level", "", "0" }});
    try std.testing.expect(tab.BarHeight() > PAGE_HEIGHT / 2 - 40);

    //what changed meanwhile is in the tree as soon as it is back
    _ = try tab.New(.GameLayer, "Cave");
    try tab.ClickBar();
    try tab.Frame(null);
    try std.testing.expect(!TestTab.IsHidden(tab.mTree.mArea));
    try std.testing.expectEqual(@as(usize, 2), tab.mTree.mRows.items.len);
    try std.testing.expect(tab.BarHeight() < -PAGE_HEIGHT / 2 + 40);
}

test "a row for each scene in the stack in its order, following moves, renames, new scenes and deleted ones" {
    const tab = try TestTab.Init();
    defer tab.Deinit();
    const engine_context = tab.mEngineContext;
    const level = try tab.New(.GameLayer, "Level");
    const hud = try level.CreateStackedChild(engine_context, .OverlayLayer, Scene.DefaultConfig);
    try hud.SetName(engine_context, "HUD");
    //not in the stack, so not listed
    _ = try level.CreateChild(engine_context, .Entity, Scene.DefaultConfig);
    const pause = try tab.New(.OverlayLayer, "Pause");
    try tab.ClickBar();
    try tab.Frame(null);
    try tab.Expect(&.{ .{ "Pause", "", "0" }, .{ "HUD", "in Level", "0" }, .{ "Level", "", "0" } });
    //a heading for each layer, over its rows
    var list = tab.mPanel.mList.?.GetIterator(.Child);
    try std.testing.expectEqualStrings("OVERLAY", list.next().?.GetComponent(TextComponent).?.mText.items);
    for (0..2) |_| _ = list.next().?;
    try std.testing.expectEqualStrings("GAME", list.next().?.GetComponent(TextComponent).?.mText.items);

    const built = tab.mPanel.mList.?;
    try level.SetName(engine_context, "Cave");
    try tab.Frame(null);
    try tab.Expect(&.{ .{ "Pause", "", "0" }, .{ "HUD", "in Cave", "0" }, .{ "Cave", "", "0" } });
    try std.testing.expect(built.Eq(tab.mPanel.mList.?));

    try tab.World().MoveScene(engine_context.Scratch(), hud, pause.GetComponent(StackPosComponent).?.mPosition);
    try tab.Frame(null);
    try tab.Expect(&.{ .{ "HUD", "in Cave", "1" }, .{ "Pause", "", "0" }, .{ "Cave", "", "0" } });

    //its child goes with it
    try level.Delete(engine_context);
    try tab.Frame(null);
    try tab.Expect(&.{.{ "Pause", "", "0" }});
}

test "clicking a row picks its scene, and the selected scene's row is highlighted however it was selected" {
    const tab = try TestTab.Init();
    defer tab.Deinit();
    const level = try tab.New(.GameLayer, "Level");
    const pause = try tab.New(.OverlayLayer, "Pause");
    try tab.ClickBar();
    try tab.Frame(null);
    try tab.ExpectHighlighted(null);
    try std.testing.expect(tab.mPanel.SceneOf(tab.mPanel.mRows.items[0].Header).?.Eq(pause));
    try std.testing.expect(tab.mPanel.SceneOf(tab.mPanel.mBar) == null);

    try tab.Frame(.{ .scene_layer = level });
    try tab.ExpectHighlighted(level);
    try tab.Frame(.{ .scene_layer = pause });
    try tab.ExpectHighlighted(pause);
    //an entity in it isn't the scene
    try tab.Frame(.{ .entity = try level.CreateEntity(tab.mEngineContext, Entity.DefaultConfig) });
    try tab.ExpectHighlighted(null);

    //picked while the stack was closed: both show it
    try tab.ClickBar();
    try tab.Frame(.{ .scene_layer = level });
    for (tab.mTree.mRows.items) |row| try std.testing.expectEqual(row.Object.Eq(level), row.Header.HasComponent(SelectedTag));
    try tab.ClickBar();
    try tab.Frame(.{ .scene_layer = level });
    try tab.ExpectHighlighted(level);
}

test "a dragged row lands where the line shows between two others, as one undo step" {
    const tab = try TestTab.Init();
    defer tab.Deinit();
    const engine_context = tab.mEngineContext;
    _ = try tab.New(.GameLayer, "Level");
    _ = try tab.New(.OverlayLayer, "HUD");
    _ = try tab.New(.OverlayLayer, "Pause");
    _ = try tab.New(.OverlayLayer, "Dialog");
    try tab.ClickBar();
    try tab.Frame(null);
    const before = [_][3][]const u8{ .{ "Dialog", "", "0" }, .{ "Pause", "", "0" }, .{ "HUD", "", "0" }, .{ "Level", "", "0" } };
    try tab.Expect(&before);
    try tab.ExpectLine(null);
    const half = tab.mPanel.mRows.items[0].Header.GetComponent(ShapeComponent).?.GetQuad().?.Size.y / 2;
    try std.testing.expect(half > 4);

    //HUD held over the upper half of Pause goes over it, under Dialog, which goes up to make room: both have changes to save
    try tab.Drag(2, 1, 2);
    try tab.ExpectLine(.{ 1, half });
    try std.testing.expectEqual(@as(usize, 0), tab.Steps());
    try tab.Drop();
    try tab.Expect(&.{ .{ "Dialog *", "", "2" }, .{ "HUD *", "", "1" }, .{ "Pause", "", "0" }, .{ "Level", "", "0" } });
    try tab.ExpectLine(null);
    try std.testing.expectEqual(@as(usize, 1), tab.Steps());
    try std.testing.expectEqualStrings("Move HUD in the Stack", tab.mHistories.mMain.ToUndo().?.mName);

    _ = try Histories.Undo(engine_context, tab.mHistories.Main(engine_context));
    try tab.Frame(null);
    try tab.Expect(&before);
    _ = try Histories.Redo(engine_context, tab.mHistories.Main(engine_context));
    try tab.Frame(null);
    try tab.Expect(&.{ .{ "Dialog *", "", "2" }, .{ "HUD *", "", "1" }, .{ "Pause", "", "0" }, .{ "Level", "", "0" } });
}

test "a row stays in its layer, and one let go where it was, or somewhere else, isn't moved" {
    const tab = try TestTab.Init();
    defer tab.Deinit();
    _ = try tab.New(.GameLayer, "Level");
    _ = try tab.New(.OverlayLayer, "HUD");
    _ = try tab.New(.OverlayLayer, "Pause");
    try tab.ClickBar();
    try tab.Frame(null);
    const half = tab.mPanel.mRows.items[0].Header.GetComponent(ShapeComponent).?.GetQuad().?.Size.y / 2;

    //on itself, and over the next one's upper half, which it is already above
    for ([_]struct { usize, f32 }{ .{ 0, 1 }, .{ 1, 2 } }) |at| {
        try tab.Drag(0, at[0], at[1]);
        try tab.ExpectLine(null);
        try tab.Drop();
    }
    //the only game scene has nowhere to go
    try tab.Drag(2, 0, 2);
    try tab.ExpectLine(null);
    try tab.Drop();
    //let go outside the list
    try tab.Drag(1, 0, 2);
    try tab.ExpectLine(.{ 0, half });
    try tab.PointAt(tab.mPage, 0);
    try tab.Frame(null);
    try tab.ExpectLine(null);
    try tab.Drop();
    try tab.Expect(&.{ .{ "Pause", "", "0" }, .{ "HUD", "", "0" }, .{ "Level", "", "0" } });
    try std.testing.expectEqual(@as(usize, 0), tab.Steps());

    //an overlay held over the game scenes goes under the other overlays
    try tab.Drag(0, 2, -2);
    try tab.ExpectLine(.{ 1, -half });
    try tab.Drop();
    try tab.Expect(&.{ .{ "HUD", "", "0" }, .{ "Pause *", "", "-1" }, .{ "Level", "", "0" } });
}
