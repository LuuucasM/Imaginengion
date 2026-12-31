//! The inspector (UI/Inspector.zig) and the binding system (UI/BindingSystem.zig) on real components: each kind of field
//! shown on its widget and written back from it, conversions and OnChange, a struct with no UIRender showing nothing,
//! the after-edit dirty tags, a field that asks for the inspector to be built again, and a binding still finding its
//! field after the component has moved in memory. Edits are made the way the widgets make them: a value on the widget and
//! its event. No window needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");
const BindingSystem = @import("../../UI/BindingSystem.zig");
const KeyboardPressedEvent = @import("../../Events/WindowEventData.zig").KeyboardPressedEvent;
const FocusSystem = @import("../../UI/FocusSystem.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIManager = @import("../../UI/UIManager.zig");
const Inspector = @import("../../UI/Inspector.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const EventScripts = @import("../../Scripts/ScriptsProcessor.zig").EventScripts;
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ShapeComponent = EntityComponents.ShapeComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const Layout = @import("../../UI/Layout.zig");
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const TransformComponent = EntityComponents.TransformComponent;
const TransformDirtyTag = EntityComponents.TransformDirtyTag;
const AttribComponent = EntityComponents.AttribComponent;
const SelectedTag = EntityComponents.SelectedTag;
const NumberFieldComponent = @import("../../ECSComponents/UIComponents.zig").NumberFieldComponent;


const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,
    /// what the rows go in, and what is built again
    mPanel: Entity = .uninit,
    mObject: Entity = .uninit,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mPanel = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        self.mObject = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn Builder(self: *TestWorld, comptime component_type: type) Inspector.Builder {
        return Inspector.ForComponent(self.mEngineContext, self.mPanel, self.mPanel, self.mObject, component_type);
    }

    /// The bindings put their fields on their widgets, as they do once a frame
    fn ShowFields(self: *TestWorld) !void {
        try self.mEngineContext.mSystems.RunSystem(BindingSystem.Update, self.mEngineContext, .{&self.mEngineContext.mEditorWorld.mUIManager.mBindingSystem});
    }

    /// The frame's UI events handed out, which is when edits are written
    fn ProcessUIEvents(self: *TestWorld) !void {
        try self.mEngineContext.mEditorWorld.mUIManager.ProcessUIEvents(self.mEngineContext, .{});
    }

    /// The widget of the `index`th row: what comes after its label
    fn Widget(self: *TestWorld, index: usize) Entity {
        var rows = self.mPanel.GetIterator(.Child);
        var row = rows.next().?;
        for (0..index) |_| row = rows.next().?;
        var parts = row.GetIterator(.Child);
        _ = parts.next().?; //the label
        return parts.next().?;
    }

    fn RowCount(self: *TestWorld) usize {
        var count: usize = 0;
        var rows = self.mPanel.GetIterator(.Child);
        while (rows.next()) |_| count += 1;
        return count;
    }
};

fn FirstChild(entity: Entity) Entity {
    var children = entity.GetIterator(.Child);
    return children.next().?;
}

/// An edit to a number field: its value, and the ValueChanged it sends
fn EditNumber(world: *TestWorld, field: Entity, value: f64) !void {
    field.GetComponentMut(AttribComponent).?.mData.SetFromFloat(value);
    try world.mEngineContext.mEditorWorld.mUIManager.SendToChain(world.mEngineContext, field, .ValueChanged);
    try world.ProcessUIEvents();
}

var gChanges: usize = 0;
fn CountChange(_: *anyopaque) void {
    gChanges += 1;
}

fn Double(value: f64) f64 {
    return value * 2;
}
fn Half(value: f64) f64 {
    return value / 2;
}

test "numbers, vectors, bools and colors show their fields and write edits back, through conversions" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const surface = try world.mObject.AddComponent(engine_context, SurfaceComponent{ .mBorderWidth = 2 });
    const shape = try world.mObject.AddComponent(engine_context, ShapeComponent.MakeQuad(.{ .Size = .{ .x = 3, .y = 4 } }));
    //two components' fields as rows of the same panel, in the order they are built
    var ui = world.Builder(SurfaceComponent);
    try ui.Float(&surface.mBorderWidth, "Border Width", .{ .Convert = .{ .ToShown = Double, .FromShown = Half }, .OnChange = CountChange });
    var shape_ui = world.Builder(ShapeComponent);
    try shape_ui.Vec2Field(&shape.GetQuadMut().?.Size, "Size", .{});
    try ui.Bool(&surface.mShouldRender, "Should Render?", .{});
    try ui.Color(&surface.mBorderColor, "Border Color", .{});

    //shown as built, converted
    const border = world.Widget(0);
    try std.testing.expectEqual(@as(f32, 4), border.GetComponent(AttribComponent).?.mData.float32);
    //written back converted, with the field's OnChange after
    gChanges = 0;
    try EditNumber(world, border, 10);
    try std.testing.expectEqual(@as(f32, 5), world.mObject.GetComponent(SurfaceComponent).?.mBorderWidth);
    try std.testing.expectEqual(@as(usize, 1), gChanges);

    //a field changed by code: its widget catches up
    world.mObject.GetComponentMut(ShapeComponent).?.GetQuadMut().?.Size.y = 9;
    try world.ShowFields();
    var size_numbers = world.Widget(1).GetIterator(.Child);
    _ = size_numbers.next(); //the X box
    _ = size_numbers.next(); //x
    _ = size_numbers.next(); //the Y box
    const size_y = size_numbers.next().?;
    try std.testing.expectEqual(@as(f32, 9), size_y.GetComponent(AttribComponent).?.mData.float32);
    try EditNumber(world, size_y, 7);
    try std.testing.expectEqual(@as(f32, 7), world.mObject.GetComponent(ShapeComponent).?.GetQuad().?.Size.y);

    //a bool is a checkbox's box
    const box = FirstChild(world.Widget(2));
    try std.testing.expect(box.HasComponent(SelectedTag));
    try WidgetActions.Toggle(engine_context, box, .uninit);
    try world.ProcessUIEvents();
    try std.testing.expect(!world.mObject.GetComponent(SurfaceComponent).?.mShouldRender);
    //and its name, which is the row's label rather than the checkbox's own, checks it too
    const bool_label = UIManager.LabelOf(world.Widget(2).GetParent().?).?;
    try std.testing.expectEqualStrings("Should Render?", bool_label.GetComponent(TextComponent).?.mText.items);
    var scripts: EventScripts = .{};
    try scripts.OnPointerEvent(engine_context, .{ .mEntity = bool_label, .mEvent = .{ .PointerClicked = .{ .mButton = .BUTTON_LEFT, .mClicks = 1, .mPosition = .{ .x = 0, .y = 0, .z = 0 }, .mTarget = bool_label } } });
    try world.ProcessUIEvents();
    try std.testing.expect(world.mObject.GetComponent(SurfaceComponent).?.mShouldRender);

    //a color is a color field
    const color = world.Widget(3);
    try WidgetActions.SetColor(engine_context, color, .{ .x = 0.5, .y = 0.25, .z = 1, .w = 1 });
    try world.ProcessUIEvents();
    try std.testing.expectEqual(@as(f32, 0.25), world.mObject.GetComponent(SurfaceComponent).?.mBorderColor.y);
    world.mObject.GetComponentMut(SurfaceComponent).?.mBorderColor = .{ .x = 0, .y = 0, .z = 0, .w = 1 };
    try world.ShowFields();
    try std.testing.expectEqual(@as(f32, 0), WidgetActions.ColorOf(color).x);
}

/// What the numbers of a vector's row reset to
fn ResetsOf(number_row: Entity, out: []f32) []f32 {
    var count: usize = 0;
    var parts = number_row.GetIterator(.Child);
    while (parts.next()) |part| {
        const settings = UIManager.GetUIComponent(part, NumberFieldComponent) orelse continue;
        out[count] = settings.mReset;
        count += 1;
    }
    return out[0..count];
}

test "a vector's numbers reset to what a new component starts with, and a union case's to what the case does" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var resets: [4]f32 = undefined;

    //each from a copy, as RenderComponent builds them: the widgets are in the same ECS, so making them can move the component
    world.mObject.GetComponentMut(TransformComponent).?._Scale = .{ .x = 4, .y = 5, .z = 6 };
    var transform_copy = world.mObject.GetComponent(TransformComponent).?.*;
    const transform = &transform_copy;
    var transform_ui = world.Builder(TransformComponent);
    transform_ui.MeasureFrom(transform);
    try transform_ui.Vec3Field(&transform._Scale, "Scale", .{});
    try transform_ui.Vec3Field(&transform._Translation, "Translation", .{});
    //shown converted, so reset converted
    try transform_ui.Vec3Field(&transform._Scale, "Double Scale", .{ .Convert = .{ .ToShown = Double, .FromShown = Half } });
    try std.testing.expectEqualSlices(f32, &.{ 1, 1, 1 }, ResetsOf(world.Widget(0), &resets));
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0 }, ResetsOf(world.Widget(1), &resets));
    try std.testing.expectEqualSlices(f32, &.{ 2, 2, 2 }, ResetsOf(world.Widget(2), &resets));

    //clicked: written into the component
    const scale_box = FirstChild(world.Widget(0));
    var scripts: EventScripts = .{};
    try scripts.OnPointerEvent(engine_context, .{ .mEntity = scale_box, .mEvent = .{ .PointerClicked = .{ .mButton = .BUTTON_LEFT, .mClicks = 1, .mPosition = .{ .x = 0, .y = 0, .z = 0 }, .mTarget = scale_box } } });
    try world.ProcessUIEvents();
    const scale = world.mObject.GetComponent(TransformComponent).?._Scale;
    try std.testing.expectEqual(@as(f32, 1), scale.x);
    try std.testing.expectEqual(@as(f32, 5), scale.y);

    //a union's case: Shape, then the quad's Size
    var shape = (try world.mObject.AddComponent(engine_context, ShapeComponent.MakeQuad(.{ .Size = .{ .x = 30, .y = 40 } }))).*;
    var shape_ui = world.Builder(ShapeComponent);
    shape_ui.MeasureFrom(&shape);
    try shape_ui.Union(&shape.mKind, "Shape", .{});
    try std.testing.expectEqualSlices(f32, &.{ 1, 1 }, ResetsOf(world.Widget(4), &resets));
    //a case the component doesn't start as
    var item = (try world.mObject.AddComponent(engine_context, LayoutComponent{ .mPlacement = .{ .Anchored = .{ .Offset = .{ .x = 8, .y = 9 } } } })).*;
    const before = world.RowCount();
    var layout_ui = world.Builder(LayoutComponent);
    layout_ui.MeasureFrom(&item);
    try layout_ui.Union(&item.mPlacement, "Placement", .{});
    //Placement, Pin To, then Anchor, Pivot and Offset
    for (2..5) |row| try std.testing.expectEqualSlices(f32, &.{ 0, 0 }, ResetsOf(world.Widget(before + row), &resets));
}

test "an enum is a dropdown, text a text field, and a struct with no UIRender shows nothing" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const collider = try world.mObject.AddComponent(engine_context, ColliderComponent{ .mShape = .Sphere });
    var ui = world.Builder(ColliderComponent);
    try ui.Enum(ColliderComponent.Shapes, &collider.mShape, "Shape", .{ .Rebuilds = true });
    //no UIRender on it: no rows
    try ui.Struct(&collider.mBoxSize, "Box Size");
    try std.testing.expectEqual(@as(usize, 1), world.RowCount());

    const dropdown = world.Widget(0);
    try std.testing.expectEqualStrings("Sphere", UIManager.LabelOf(dropdown).?.GetComponent(TextComponent).?.mText.items);
    //picked from its list: written, and the inspector asked to be built again, once
    const box_index = std.mem.indexOfScalar(ColliderComponent.Shapes, std.enums.values(ColliderComponent.Shapes), .Box).?;
    try WidgetActions.TogglePopup(engine_context, dropdown);
    var rows = WidgetActions.PopupOf(dropdown).?.GetIterator(.Child);
    var row = rows.next().?;
    for (0..box_index) |_| row = rows.next().?;
    try WidgetActions.Choose(engine_context, row);
    try world.ProcessUIEvents();
    try std.testing.expectEqual(ColliderComponent.Shapes.Box, world.mObject.GetComponent(ColliderComponent).?.mShape);
    try std.testing.expect(engine_context.mEditorWorld.mUIManager.mBindingSystem.TakeRebuild(world.mPanel));
    try std.testing.expect(!engine_context.mEditorWorld.mUIManager.mBindingSystem.TakeRebuild(world.mPanel));

    //set by code: shown without anyone hearing about it
    world.mObject.GetComponentMut(ColliderComponent).?.mShape = .Sphere;
    try world.ShowFields();
    try std.testing.expectEqualStrings("Sphere", UIManager.LabelOf(dropdown).?.GetComponent(TextComponent).?.mText.items);
    try std.testing.expect(!engine_context.mEditorWorld.mUIManager.mBindingSystem.TakeRebuild(world.mPanel));

    //text
    const text = try world.mObject.AddComponent(engine_context, TextComponent{});
    try text.SetText(world.mObject.KeepFor(TextComponent), "Hello");
    var text_ui = world.Builder(TextComponent);
    try text_ui.Text(&text.mText, "Text", .{});
    const typed = UIManager.LabelOf(world.Widget(1)).?;
    try std.testing.expectEqualStrings("Hello", typed.GetComponent(TextComponent).?.mText.items);
    const focus = &engine_context.mEditorWorld.mUIManager.mFocusSystem;
    _ = try focus.Focus(engine_context, typed);
    try engine_context.mSystems.RunSystem(FocusSystem.OnTextTyped, engine_context, .{ focus, "!" });
    try engine_context.mSystems.RunSystem(FocusSystem.OnKeyPressed, engine_context, .{ focus, KeyboardPressedEvent{ ._InputCode = .RETURN, ._Repeat = 0 } });
    try world.ProcessUIEvents();
    try std.testing.expectEqualStrings("Hello!", world.mObject.GetComponent(TextComponent).?.mText.items);
}

test "a binding finds its field after the component has moved, and an edit sets the component's dirty tags" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const transform = world.mObject.GetComponentMut(TransformComponent).?;
    var ui = world.Builder(TransformComponent);
    try ui.Vec3Field(&transform._Translation, "Translation", .{});

    //enough new entities that the transforms' storage grows and moves
    for (0..200) |_| _ = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try world.mObject.SetTranslation(engine_context, .{ .x = 6, .y = 0, .z = 0 });
    if (world.mObject.HasComponent(TransformDirtyTag)) try world.mObject.RemoveComponentSync(engine_context, TransformDirtyTag);
    try world.ShowFields();
    var numbers = world.Widget(0).GetIterator(.Child);
    _ = numbers.next(); //the X box
    const x = numbers.next().?;
    try std.testing.expectEqual(@as(f32, 6), x.GetComponent(AttribComponent).?.mData.float32);

    try EditNumber(world, x, 8);
    try std.testing.expectEqual(@as(f32, 8), world.mObject.GetComponent(TransformComponent).?.GetTranslation().x);
    try std.testing.expect(world.mObject.HasComponent(TransformDirtyTag));
}

test "a field let go of after a drag builds the inspector again, not while it is still dragged" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    //a text made to fit its box's height while the box fits the text: its height is made Fixed, which other rows show
    _ = try world.mObject.AddComponent(engine_context, EntityComponents.TextComponent{ .mSizeBy = .FitHeight });
    _ = try world.mObject.AddComponent(engine_context, LayoutComponent{ .mComputedSize = .{ .x = 40, .y = 20 } });
    var ui = world.Builder(EntityComponents.TextComponent);
    try ui.Float(&world.mObject.GetComponentMut(EntityComponents.TextComponent).?.mFontSize, "Font Size", .{});
    try world.ShowFields();
    const number = world.Widget(0);

    try EditNumber(world, number, 12);
    try std.testing.expectEqual(Layout.Sizing{ .Fixed = 20 }, world.mObject.GetComponent(LayoutComponent).?.mHeight);
    const ui_manager = &engine_context.mEditorWorld.mUIManager;
    ui_manager.mNumberFieldSystem.mDragged = number;
    try std.testing.expect(!ui_manager.TakeRebuild(world.mPanel));
    ui_manager.mNumberFieldSystem.mDragged = null;
    try std.testing.expect(ui_manager.TakeRebuild(world.mPanel));
}

test "fields read and write each type as a value" {
    var whole: i32 = -3;
    const int_access = Inspector.AccessFor(i32);
    try std.testing.expectEqual(@as(f64, -3), int_access.Read(&whole).Number);
    try int_access.Write(undefined, undefined, &whole, .{ .Number = 4.6 });
    try std.testing.expectEqual(@as(i32, 5), whole);

    var count: u32 = 2;
    try Inspector.AccessFor(u32).Write(undefined, undefined, &count, .{ .Number = -10 });
    try std.testing.expectEqual(@as(u32, 0), count);
}
