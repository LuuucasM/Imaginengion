//! The stock widget behaviors (UI/WidgetActions.zig, which the stock scripts call) and the widget builders
//! (UI/Widgets.zig), on real entities. The stock scripts themselves are only hooks; they are checked by compiling them,
//! not here. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIEvent = @import("../../Events/UIEventData.zig").EventT;
const UIManager = @import("../../UI/UIManager.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const Widgets = @import("../../UI/Widgets.zig");
const Layout = @import("../../UI/Layout.zig");
const EventScripts = @import("../../Scripts/ScriptsProcessor.zig").EventScripts;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const SelectedTag = EntityComponents.SelectedTag;
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const UIElementComponent = EntityComponents.UIElementComponent;
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const PopupComponent = UIComponents.PopupComponent;
const PopupRefComponent = UIComponents.PopupRefComponent;
const StyleComponent = UIComponents.StyleComponent;
const NumberFieldComponent = UIComponents.NumberFieldComponent;
const TextInputComponent = UIComponents.TextInputComponent;
const AttribComponent = EntityComponents.AttribComponent;
const Vec4 = @import("../../Math/MathTypes.zig").Vec4;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,
    mList: Entity = .uninit,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mSimulateWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mList = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A left click on `target`, handed to the scripts of it and everything it is inside, as the editor hands it out
    fn Click(self: *TestWorld, target: Entity) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mEditorWorld;
        const queued = world.mPointerEventManager.mEventsArray.getPtr(.Pointer);
        queued.clearRetainingCapacity();
        try world.mPointerSystem.Update(engine_context, .{ .Target = target });
        try world.mPointerSystem.OnPressed(engine_context, .BUTTON_LEFT);
        try world.mPointerSystem.OnReleased(engine_context, .BUTTON_LEFT);
        try world.mPointerSystem.OnClicked(engine_context, .BUTTON_LEFT, 1);
        var scripts: EventScripts = .{};
        for (queued.items) |event| try scripts.OnPointerEvent(engine_context, event);
        queued.clearRetainingCapacity();
    }

    fn Child(self: *TestWorld) !Entity {
        return try self.mList.CreateChild(self.mEngineContext, .Entity, Entity.DefaultConfig);
    }

    /// The ValueChanged events sent since the last call: who each went to
    fn TakeValueChanged(self: *TestWorld) ![]Entity {
        const queued = self.mEngineContext.mEditorWorld.mUIManager.mEventManager.mEventsArray.getPtr(.UI);
        var to: std.ArrayList(Entity) = .empty;
        for (queued.items) |event| {
            const entity_event = switch (event) {
                .Entity => |e| e,
                else => continue,
            };
            switch (entity_event.mEvent) {
                .ValueChanged => try to.append(self.mEngineContext.Scratch(), entity_event.mEntity),
                else => {},
            }
        }
        queued.clearRetainingCapacity();
        return to.items;
    }

    /// A popup root, and an opener whose UI element names it
    fn PopupAndOpener(self: *TestWorld) !struct { Popup: Entity, Opener: Entity } {
        const engine_context = self.mEngineContext;
        const popup = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try popup.AddComponent(engine_context, UIElementComponent{});
        _ = try UIManager.ElementOf(popup).?.AddComponent(engine_context, PopupComponent{});
        _ = try popup.AddComponent(engine_context, LayoutComponent{});
        const opener = try self.Child();
        _ = try opener.AddComponent(engine_context, UIElementComponent{});
        _ = try UIManager.ElementOf(opener).?.AddComponent(engine_context, PopupRefComponent{ .mPopup = popup });
        return .{ .Popup = popup, .Opener = opener };
    }
};

fn ExpectTo(expected: []const Entity, actual: []const Entity) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try std.testing.expectEqual(e.mID, a.mID);
}

test "toggling checks and unchecks, and tells it and everything it is inside" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const box = try world.Child();

    try WidgetActions.Toggle(engine_context, box, .uninit);
    try std.testing.expect(box.HasComponent(SelectedTag));
    try ExpectTo(&.{ box, world.mList }, try world.TakeValueChanged());

    try WidgetActions.Toggle(engine_context, box, .uninit);
    try std.testing.expect(!box.HasComponent(SelectedTag));
    try ExpectTo(&.{ box, world.mList }, try world.TakeValueChanged());
}

test "selecting one row unselects its siblings, and selecting the selected one again changes nothing" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const a = try world.Child();
    const b = try world.Child();
    const c = try world.Child();

    try WidgetActions.Select(engine_context, a);
    _ = try world.TakeValueChanged();
    try WidgetActions.Select(engine_context, c);
    try std.testing.expect(!a.HasComponent(SelectedTag));
    try std.testing.expect(!b.HasComponent(SelectedTag));
    try std.testing.expect(c.HasComponent(SelectedTag));
    try ExpectTo(&.{ c, world.mList }, try world.TakeValueChanged());

    try WidgetActions.Select(engine_context, c);
    try std.testing.expectEqual(@as(usize, 0), (try world.TakeValueChanged()).len);
}

test "an opener opens the popup it names against itself and closes it again, and a menu item closes them all" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const popups = &engine_context.mEditorWorld.mUIManager.mPopupSystem;
    const pair = try world.PopupAndOpener();

    try WidgetActions.TogglePopup(engine_context, pair.Opener);
    try std.testing.expect(popups.IsOpen(pair.Popup));
    try std.testing.expectEqual(pair.Opener.mID, popups.OpenPopups()[0].mAt.Opener.mID);
    try WidgetActions.TogglePopup(engine_context, pair.Opener);
    try std.testing.expect(!popups.IsOpen(pair.Popup));

    //with nowhere for the pointer to be, a right-click menu opens against what was right clicked
    try std.testing.expect(try WidgetActions.OpenContextMenu(engine_context, pair.Opener));
    try std.testing.expect(popups.IsOpen(pair.Popup));
    try WidgetActions.ClosePopups(engine_context, pair.Opener);
    try std.testing.expect(!popups.IsOpen(pair.Popup));

    //nothing named: nothing happens
    const plain = try world.Child();
    try WidgetActions.TogglePopup(engine_context, plain);
    try std.testing.expectEqual(@as(usize, 0), popups.OpenPopups().len);
}

test "folding folds content away and out again, giving it a layout item if it has none, and with no content does nothing" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const content = try world.Child();

    try WidgetActions.Fold(engine_context, content, .uninit);
    try std.testing.expect(content.GetComponent(LayoutComponent).?.mCollapsed);
    try WidgetActions.Fold(engine_context, content, .uninit);
    try std.testing.expect(!content.GetComponent(LayoutComponent).?.mCollapsed);

    try WidgetActions.Fold(engine_context, .uninit, .uninit);
}

fn StyleOf(entity: Entity) []const u8 {
    return UIManager.GetUIComponent(entity, StyleComponent).?.mStyle.items;
}

fn FirstChild(entity: Entity) Entity {
    var children = entity.GetIterator(.Child);
    return children.next().?;
}

test "the builders make each widget out of quads, text, layout and styles" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const list: Widgets.Parent = .{ .Entity = world.mList };

    const button = try Widgets.Button(engine_context, list, "Play");
    try std.testing.expect(button.HasComponent(ShapeComponent));
    try std.testing.expectEqual(Layout.Arrange.Row, button.GetComponent(LayoutComponent).?.mArrange);
    try std.testing.expectEqualStrings("Button", StyleOf(button));
    const label = FirstChild(button);
    try std.testing.expectEqualStrings("Play", label.GetComponent(TextComponent).?.mText.items);
    try std.testing.expectEqualStrings("Text", StyleOf(label));
    //each a step in front of what it is in, so the renderer never has two at the same depth to choose between
    const TransformComponent = EntityComponents.TransformComponent;
    try std.testing.expectEqual(Widgets.DEPTH_STEP, label.GetComponent(TransformComponent).?.GetTranslation().z);
    try std.testing.expectEqual(Widgets.DEPTH_STEP, button.GetComponent(TransformComponent).?.GetTranslation().z);

    const checkbox = try Widgets.Checkbox(engine_context, list, "Fullscreen");
    const box = FirstChild(checkbox);
    try std.testing.expectEqualStrings("Checkbox", StyleOf(box));
    try std.testing.expectEqual(Widgets.CHECKBOX_SIZE, box.GetComponent(LayoutComponent).?.mWidth.Fixed);

    const row = try Widgets.SelectableRow(engine_context, list, "Goblin");
    try std.testing.expectEqualStrings("Header", StyleOf(row));
    try std.testing.expectEqual(@as(f32, 1), row.GetComponent(LayoutComponent).?.mWidth.Fill);

    const separator = try Widgets.Separator(engine_context, list);
    try std.testing.expectEqualStrings("Separator", StyleOf(separator));
    try std.testing.expectEqual(@as(f32, 1), separator.GetComponent(LayoutComponent).?.mHeight.Fixed);

    //and at the top of a scene, where it is where the scene's own depth is
    const top = try Widgets.Label(engine_context, .{ .Scene = world.mScene }, "Title");
    try std.testing.expect(!top.HasComponent(@import("../../ECS/Components.zig").ChildComponent(Entity.Type)));
    try std.testing.expectEqual(@as(f32, 0), top.GetComponent(TransformComponent).?.GetTranslation().z);
}

test "clicking a checkbox's box or its label checks and unchecks the box once, and so does a label beside it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const checkbox = try Widgets.Checkbox(engine_context, .{ .Entity = world.mList }, "Fullscreen");
    const box = Widgets.CheckboxBox(checkbox);
    const label = UIManager.LabelOf(checkbox).?;
    const mark = try Widgets.AddCheckMark(engine_context, checkbox);
    const name = try Widgets.Label(engine_context, .{ .Entity = world.mList }, "Name");
    try Widgets.AddCheckboxLabel(engine_context, checkbox, name);
    _ = try world.TakeValueChanged();

    var checked = false;
    for ([_]Entity{ label, label, box, mark, name, name }) |clicked| {
        try world.Click(clicked);
        checked = !checked;
        try std.testing.expectEqual(checked, box.HasComponent(SelectedTag));
        //the box says so, as when it is the one clicked
        const told = try world.TakeValueChanged();
        try std.testing.expectEqual(@as(usize, 3), told.len);
        try std.testing.expect(told[0].Eq(box));
    }

    //greyed out: neither does anything
    try WidgetActions.SetDisabled(engine_context, box, true);
    try world.Click(label);
    try world.Click(box);
    try std.testing.expect(!box.HasComponent(SelectedTag));
}

test "clicking an axis box puts its number back to what it resets to, within its limits, and only its own" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const row = try Widgets.NumberRow(engine_context, .{ .Entity = world.mList }, &.{ 5, 6, 7 }, .{ .mMin = 2 });
    Widgets.SetResets(row, &.{ 3, 1, 7 });
    const fields = try FieldsOf(row);
    defer std.testing.allocator.free(fields);
    var boxes: [3]Entity = undefined;
    var count: usize = 0;
    var parts = row.GetIterator(.Child);
    while (parts.next()) |part| {
        if (part.HasComponent(AttribComponent)) continue;
        boxes[count] = part;
        count += 1;
    }
    _ = try world.TakeValueChanged();

    //on the letter as well as the box around it
    try world.Click(UIManager.LabelOf(boxes[0]).?);
    for (fields, [_]f32{ 3, 6, 7 }) |field, value| try std.testing.expectEqual(value, field.GetComponent(AttribComponent).?.mData.float32);
    const told = try world.TakeValueChanged();
    try std.testing.expect(told[0].Eq(fields[0]));
    try std.testing.expect(told[1].Eq(row));

    //1 is under the lowest it goes, and 7 is what it is already
    try world.Click(boxes[1]);
    try std.testing.expectEqual(@as(f32, 2), fields[1].GetComponent(AttribComponent).?.mData.float32);
    _ = try world.TakeValueChanged();
    try world.Click(boxes[2]);
    try std.testing.expectEqual(@as(usize, 0), (try world.TakeValueChanged()).len);
}

test "clicking a checkbox's label shows and hides its check mark" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const checkbox = try Widgets.Checkbox(engine_context, .{ .Entity = world.mList }, "Fullscreen");
    const mark = try Widgets.AddCheckMark(engine_context, checkbox);
    try std.testing.expect(mark.GetComponent(LayoutComponent).?.mCollapsed);
    for ([_]bool{ false, true }) |hidden| {
        try world.Click(UIManager.LabelOf(checkbox).?);
        try std.testing.expectEqual(hidden, mark.GetComponent(LayoutComponent).?.mCollapsed);
    }
}

fn TextOf(entity: Entity) []const u8 {
    return UIManager.LabelOf(entity).?.GetComponent(TextComponent).?.mText.items;
}

/// The children of `entity` that have an AttribComponent: a row's or color field's number fields
fn FieldsOf(entity: Entity) ![]Entity {
    var fields: std.ArrayList(Entity) = .empty;
    var children = entity.GetIterator(.Child);
    while (children.next()) |child| {
        if (child.HasComponent(AttribComponent)) try fields.append(std.testing.allocator, child);
    }
    return fields.toOwnedSlice(std.testing.allocator);
}

test "a number field is a styled quad holding its value, with text typed into on a double click" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const field = try Widgets.NumberField(engine_context, .{ .Entity = world.mList }, .{ .float32 = 1.5 }, .{ .mDecimals = 2 });
    try std.testing.expectEqualStrings("Field", StyleOf(field));
    try std.testing.expectEqual(@as(f32, 1.5), field.GetComponent(AttribComponent).?.mData.float32);
    try std.testing.expectEqual(@as(u8, 2), UIManager.GetUIComponent(field, NumberFieldComponent).?.mDecimals);
    const text = FirstChild(field);
    try std.testing.expectEqualStrings("1.50", text.GetComponent(TextComponent).?.mText.items);
    try std.testing.expectEqual(TextInputComponent.FocusOn.DoubleClick, UIManager.GetUIComponent(text, TextInputComponent).?.mFocusOn);

    //a Vec3: an axis box before each of three float fields
    const row = try Widgets.NumberRow(engine_context, .{ .Entity = world.mList }, &.{ 1, 2, 3 }, .{});
    const fields = try FieldsOf(row);
    defer std.testing.allocator.free(fields);
    try std.testing.expectEqual(@as(usize, 3), fields.len);
    try std.testing.expectEqual(@as(f32, 3), fields[2].GetComponent(AttribComponent).?.mData.float32);
    try std.testing.expectEqualStrings("AxisX", StyleOf(FirstChild(row)));
    try std.testing.expectEqualStrings("X", TextOf(FirstChild(row)));

    //a size: its own names in the boxes, each box keeping its place's style
    const size = try Widgets.NumberRowNamed(engine_context, .{ .Entity = world.mList }, &.{ 16, 8 }, &.{ "W", "H" }, .{});
    var boxes = size.GetIterator(.Child);
    const width_box = boxes.next().?;
    _ = boxes.next();
    const height_box = boxes.next().?;
    try std.testing.expectEqualStrings("W", TextOf(width_box));
    try std.testing.expectEqualStrings("AxisX", StyleOf(width_box));
    try std.testing.expectEqualStrings("H", TextOf(height_box));
    try std.testing.expectEqualStrings("AxisY", StyleOf(height_box));
}

/// A dropdown, open: its list and rows
fn OpenDropdown(world: *TestWorld, choices: []const []const u8, chosen: ?usize) !struct { Button: Entity, List: Entity } {
    const engine_context = world.mEngineContext;
    const button = try Widgets.Dropdown(engine_context, .{ .Entity = world.mList }, choices, chosen);
    const list = WidgetActions.PopupOf(button).?;
    try WidgetActions.TogglePopup(engine_context, button);
    try std.testing.expect(engine_context.mEditorWorld.mUIManager.mPopupSystem.IsOpen(list));
    return .{ .Button = button, .List = list };
}

fn Row(list: Entity, index: usize) Entity {
    var rows = list.GetIterator(.Child);
    var row = rows.next().?;
    for (0..index) |_| row = rows.next().?;
    return row;
}

test "a dropdown shows its choice, and choosing a row shows it, closes the list and tells where the dropdown is" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const dropdown = try OpenDropdown(world, &.{ "Easy", "Normal", "Hard" }, 1);
    try std.testing.expectEqualStrings("Normal", TextOf(dropdown.Button));
    try std.testing.expectEqualStrings("Field", StyleOf(dropdown.Button));
    try std.testing.expectEqual(@as(?usize, 1), WidgetActions.ChosenIndex(dropdown.Button));
    //the list is the top of the scene, not inside the button
    try std.testing.expect(!dropdown.List.HasComponent(@import("../../ECS/Components.zig").ChildComponent(Entity.Type)));
    _ = try world.TakeValueChanged();

    try WidgetActions.Choose(engine_context, Row(dropdown.List, 2));
    try std.testing.expectEqualStrings("Hard", TextOf(dropdown.Button));
    try std.testing.expectEqual(@as(?usize, 2), WidgetActions.ChosenIndex(dropdown.Button));
    try std.testing.expect(!Row(dropdown.List, 1).HasComponent(SelectedTag));
    try std.testing.expect(!engine_context.mEditorWorld.mUIManager.mPopupSystem.IsOpen(dropdown.List));
    try ExpectTo(&.{ dropdown.Button, world.mList }, try world.TakeValueChanged());

    //choosing the choice again closes the list without a change
    try WidgetActions.TogglePopup(engine_context, dropdown.Button);
    try WidgetActions.Choose(engine_context, Row(dropdown.List, 2));
    try std.testing.expect(!engine_context.mEditorWorld.mUIManager.mPopupSystem.IsOpen(dropdown.List));
    try std.testing.expectEqual(@as(usize, 0), (try world.TakeValueChanged()).len);
}

test "a dropdown with nothing chosen shows nothing and has no choice" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const dropdown = try OpenDropdown(world, &.{ "A", "B" }, null);
    try std.testing.expectEqualStrings("", TextOf(dropdown.Button));
    try std.testing.expectEqual(@as(?usize, null), WidgetActions.ChosenIndex(dropdown.Button));
}

test "a color field's four channels make its color, which its swatch shows" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const color_field = try Widgets.ColorField(engine_context, .{ .Entity = world.mList }, .{ .x = 1, .y = 0.5, .z = 0.25, .w = 2 });

    const fields = try FieldsOf(color_field);
    defer std.testing.allocator.free(fields);
    try std.testing.expectEqual(@as(usize, 4), fields.len);
    //each channel is 0 to 1
    const color = WidgetActions.ColorOf(color_field);
    try std.testing.expectEqual(@as(f32, 0.5), color.y);
    try std.testing.expectEqual(@as(f32, 1), color.w);
    try std.testing.expectEqual(@as(?f32, 1), UIManager.GetUIComponent(fields[0], NumberFieldComponent).?.mMax);

    var children = color_field.GetIterator(.Child);
    var swatch = children.next().?;
    while (swatch.HasComponent(AttribComponent)) swatch = children.next().?;
    try std.testing.expectEqualStrings("Swatch", StyleOf(swatch));
    try std.testing.expectEqual(@as(f32, 0.25), swatch.GetComponent(SurfaceComponent).?.mTexOptions.mColor.z);

    //set from code: the channels within their limits, and the swatch with them
    _ = try world.TakeValueChanged();
    try WidgetActions.SetColor(engine_context, color_field, .{ .x = 0, .y = 0.5, .z = 1, .w = -1 });
    const set = WidgetActions.ColorOf(color_field);
    try std.testing.expectEqual(@as(f32, 0), set.x);
    try std.testing.expectEqual(@as(f32, 0), set.w);
    try std.testing.expectEqual(@as(f32, 1), swatch.GetComponent(SurfaceComponent).?.mTexOptions.mColor.z);
    //red, blue and alpha changed, each telling its field, the color field and the list
    try std.testing.expectEqual(@as(usize, 9), (try world.TakeValueChanged()).len);

    //a channel set straight on its field: the swatch catches up when the stock script calls UpdateSwatch
    fields[1].GetComponentMut(AttribComponent).?.mData = .{ .float32 = 0 };
    WidgetActions.UpdateSwatch(color_field);
    try std.testing.expectEqual(@as(f32, 0), swatch.GetComponent(SurfaceComponent).?.mTexOptions.mColor.y);
}

test "an opener in a copied world opens the copied world's popup" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const pair = try world.PopupAndOpener();

    try engine_context.mEditorWorld.Copy(engine_context, &engine_context.mSimulateWorld);
    const opener_copy = engine_context.mSimulateWorld.GetEntity(pair.Opener.mID);
    const popup = WidgetActions.PopupOf(opener_copy).?;
    try std.testing.expectEqual(pair.Popup.mID, popup.mID);
    try std.testing.expectEqual(@as(*@import("../../Core/WorldManager.zig"), &engine_context.mSimulateWorld), popup.mManager);
    //the original still opens its own
    try std.testing.expectEqual(&engine_context.mEditorWorld, WidgetActions.PopupOf(pair.Opener).?.mManager);
}
