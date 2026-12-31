//! An entity's UI components in the Components panel (EditorPanels/ComponentsPanel.zig, built from ComponentList.zig): shown
//! among its own with the rows their UIRender asks for, added from the Add menu's UI submenu, which gives the entity its UI
//! element, and the element gone with the last of them; and their own rows (optional limits, the popup presets, an entity's
//! name, a scroll edit laying the entity out again). Edits are made the way the widgets make them. No window needed. Run
//! with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");
const BindingSystem = @import("../../UI/BindingSystem.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIElement = @import("../../ECSObjects/UIElement.zig");
const UIManager = @import("../../UI/UIManager.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const ComponentsPanel = @import("../../EditorPanels/ComponentsPanel.zig");
const SelectedObject = @import("../../Programs/EditorProgram.zig").SelectedObject;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TextComponent = EntityComponents.TextComponent;
const AttribComponent = EntityComponents.AttribComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const MaskComponent = EntityComponents.MaskComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const UIElementComponent = EntityComponents.UIElementComponent;
const SelectedTag = EntityComponents.SelectedTag;
const DisabledTag = EntityComponents.DisabledTag;
const LayoutDirtyTag = EntityComponents.LayoutDirtyTag;
const UIComponents = @import("../../ECSComponents/UIComponents.zig");

const TestPanel = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,
    mPanel: ComponentsPanel = .{},

    fn Init() !*TestPanel {
        const self = try std.heap.page_allocator.create(TestPanel);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        //the shell's tab page
        const page = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
        self.mPanel = try ComponentsPanel.Build(engine_context, page);
        return self;
    }

    fn Deinit(self: *TestPanel) void {
        const engine_context = self.mEngineContext;
        self.mPanel.Deinit(engine_context.ProgramKeep());
        engine_context.mEditorWorld.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// An entity with a UI element, and the element
    fn ElementEntity(self: *TestPanel) !struct { Entity, UIElement } {
        const entity = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        _ = try entity.AddComponent(self.mEngineContext, UIElementComponent{});
        return .{ entity, UIManager.ElementOf(entity).? };
    }

    fn Update(self: *TestPanel, entity: Entity) !void {
        try self.mPanel.Update(self.mEngineContext, SelectedObject{ .entity = entity });
    }

    /// The rows under a component's header
    fn Rows(self: *TestPanel, comptime component_type: type, out: []Entity) usize {
        return Children(self.mPanel.mEntityList.mSections[IndexOf(component_type)].?, out);
    }

    fn Shows(self: *TestPanel, comptime component_type: type) bool {
        return self.mPanel.mEntityList.mSections[IndexOf(component_type)] != null;
    }

    /// The menu item that does `action`, null if there is none
    fn ItemFor(self: *TestPanel, action: ComponentsPanel.Action) ?Entity {
        for (self.mPanel.mEntityList.mItems.items) |entry| {
            if (std.meta.eql(self.mPanel.ActionOf(entry.Item), action)) return entry.Item;
        }
        return null;
    }

    /// The edit the widgets make: the frame's UI events handed out
    fn ProcessUIEvents(self: *TestPanel) !void {
        try self.mEngineContext.mEditorWorld.mUIManager.ProcessUIEvents(self.mEngineContext, .{});
    }
};

fn Children(entity: Entity, out: []Entity) usize {
    var count: usize = 0;
    var children = entity.GetIterator(.Child);
    while (children.next()) |child| : (count += 1) {
        if (count < out.len) out[count] = child;
    }
    return count;
}

/// What comes after a row's label
fn Part(row: Entity, index: usize) Entity {
    var parts: [4]Entity = undefined;
    _ = Children(row, &parts);
    return parts[index];
}

fn IndexOf(comptime component_type: type) usize {
    return comptime blk: {
        for (ComponentsPanel.ENTITY_COMPONENTS, 0..) |listed, i| {
            if (listed == component_type) break :blk i;
        }
        unreachable;
    };
}

test "UI components are shown among the entity's own, and added from the UI submenu" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    const entity = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try test_panel.Update(entity);
    try std.testing.expect(test_panel.Shows(EntityComponents.NameComponent) and !test_panel.Shows(UIComponents.StyleComponent));

    //together in the Add menu's last submenu
    const add_style = ComponentsPanel.Action{ .Add = IndexOf(UIComponents.StyleComponent) };
    var groups: [8]Entity = undefined;
    const ui_menu = WidgetActions.PopupOf(groups[Children(panel.mEntityList.mAddMenu.?, &groups) - 1]).?;
    inline for (UIComponents.SerializeList) |component_type| {
        try std.testing.expect(test_panel.ItemFor(.{ .Add = IndexOf(component_type) }).?.GetParent().?.Eq(ui_menu));
    }

    //the entity gets its UI element with the first
    try panel.Run(engine_context, add_style);
    const element = UIManager.ElementOf(entity).?;
    try test_panel.Update(entity);
    //the style's theme file and its name
    var rows: [8]Entity = undefined;
    try std.testing.expectEqual(2, test_panel.Rows(UIComponents.StyleComponent, &rows));
    try std.testing.expect(test_panel.ItemFor(add_style) == null);

    //adding a scroll gives the entity the mask it needs and a shape to mask with, shown too, on the same element
    try panel.Run(engine_context, .{ .Add = IndexOf(UIComponents.ScrollComponent) });
    try std.testing.expectEqual(element.mID, UIManager.ElementOf(entity).?.mID);
    try test_panel.Update(entity);
    try std.testing.expect(test_panel.Shows(UIComponents.ScrollComponent) and test_panel.Shows(MaskComponent) and test_panel.Shows(ShapeComponent));

    //nothing changed: not built again
    const root = panel.mEntityList.mRoot.?;
    try test_panel.Update(entity);
    try std.testing.expectEqual(root.mID, panel.mEntityList.mRoot.?.mID);
}

test "deleting a UI component leaves the others, and the UI element goes with the last" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const entity, const element = try test_panel.ElementEntity();
    _ = try element.AddComponent(engine_context, UIComponents.StyleComponent{});
    _ = try element.AddComponent(engine_context, UIComponents.SelectionGroupComponent{});
    try test_panel.Update(entity);
    //no UIRender: an empty header, still there to delete
    var rows: [8]Entity = undefined;
    try std.testing.expectEqual(0, test_panel.Rows(UIComponents.SelectionGroupComponent, &rows));

    const delete_style = test_panel.mPanel.ActionOf(test_panel.ItemFor(.{ .Delete = IndexOf(UIComponents.StyleComponent) }).?).?;
    try test_panel.mPanel.Run(engine_context, delete_style);
    try test_panel.Update(entity);
    try std.testing.expect(!test_panel.Shows(UIComponents.StyleComponent) and test_panel.Shows(UIComponents.SelectionGroupComponent));
    try std.testing.expect(entity.HasComponent(UIElementComponent));

    try test_panel.mPanel.Run(engine_context, .{ .Delete = IndexOf(UIComponents.SelectionGroupComponent) });
    try test_panel.Update(entity);
    try std.testing.expect(!test_panel.Shows(UIComponents.SelectionGroupComponent));
    try std.testing.expect(!entity.HasComponent(UIElementComponent));
}

test "a limit is ticked on with the number usable, its decimals a byte, and its edits written" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const entity, const element = try test_panel.ElementEntity();
    _ = try element.AddComponent(engine_context, UIComponents.NumberFieldComponent{});
    try test_panel.Update(entity);

    //Speed, Min, Max, Decimals, Resets To. Min is its label, the checkbox, and the number, greyed out with no limit
    var rows: [8]Entity = undefined;
    try std.testing.expectEqual(@as(usize, 5), test_panel.Rows(UIComponents.NumberFieldComponent, &rows));
    try std.testing.expect(Part(rows[1], 2).HasComponent(DisabledTag));

    const box = Part(Part(rows[1], 1), 0);
    _ = try box.AddComponent(engine_context, SelectedTag{});
    try engine_context.mEditorWorld.mUIManager.SendToChain(engine_context, box, .ValueChanged);
    try test_panel.ProcessUIEvents();
    try std.testing.expectEqual(@as(?f32, 0), element.GetComponent(UIComponents.NumberFieldComponent).?.mMin);

    //built again for it: the number is usable now, and its edits are the limit
    try test_panel.Update(entity);
    try std.testing.expectEqual(@as(usize, 5), test_panel.Rows(UIComponents.NumberFieldComponent, &rows));
    const min = Part(rows[1], 2);
    try std.testing.expect(!min.HasComponent(DisabledTag));
    min.GetComponentMut(AttribComponent).?.mData.SetFromFloat(-5);
    try engine_context.mEditorWorld.mUIManager.SendToChain(engine_context, min, .ValueChanged);
    try test_panel.ProcessUIEvents();
    try std.testing.expectEqual(@as(?f32, -5), element.GetComponent(UIComponents.NumberFieldComponent).?.mMin);

    const decimals = Part(rows[3], 1);
    decimals.GetComponentMut(AttribComponent).?.mData.SetFromFloat(300);
    try engine_context.mEditorWorld.mUIManager.SendToChain(engine_context, decimals, .ValueChanged);
    try test_panel.ProcessUIEvents();
    try std.testing.expectEqual(@as(u8, 255), element.GetComponent(UIComponents.NumberFieldComponent).?.mDecimals);
}

test "the popup's placement shows as a preset, Custom when none, and picking one sets the anchor and pivot" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const entity, const element = try test_panel.ElementEntity();
    _ = try element.AddComponent(engine_context, UIComponents.PopupComponent{});
    try test_panel.Update(entity);

    var rows: [8]Entity = undefined;
    try std.testing.expectEqual(@as(usize, 4), test_panel.Rows(UIComponents.PopupComponent, &rows));
    const dropdown = Part(rows[0], 1);
    try std.testing.expectEqualStrings("Below", UIManager.LabelOf(dropdown).?.GetComponent(TextComponent).?.mText.items);

    //moved off every preset by code: shown as Custom
    element.GetComponentMut(UIComponents.PopupComponent).?.mPlacement.Anchor.x = 0.5;
    try engine_context.mSystems.RunSystem(BindingSystem.Update, engine_context, .{&engine_context.mEditorWorld.mUIManager.mBindingSystem});
    try std.testing.expectEqualStrings("Custom", UIManager.LabelOf(dropdown).?.GetComponent(TextComponent).?.mText.items);

    //Right, picked from the list
    try WidgetActions.TogglePopup(engine_context, dropdown);
    var choices = WidgetActions.PopupOf(dropdown).?.GetIterator(.Child);
    _ = choices.next().?;
    try WidgetActions.Choose(engine_context, choices.next().?);
    try test_panel.ProcessUIEvents();
    const placement = element.GetComponent(UIComponents.PopupComponent).?.mPlacement;
    try std.testing.expect(placement.Anchor.x == 1 and placement.Anchor.y == 1 and placement.Pivot.x == -1 and placement.Pivot.y == 1);
}

test "a popup ref shows its popup's name, and a scroll edit lays the entity out again" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const entity, const element = try test_panel.ElementEntity();
    const menu = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try menu.SetName(engine_context, "Menu");
    _ = try element.AddComponent(engine_context, UIComponents.ScrollComponent{});
    _ = try element.AddComponent(engine_context, UIComponents.PopupRefComponent{ .mPopup = menu });
    try test_panel.Update(entity);

    var rows: [8]Entity = undefined;
    _ = test_panel.Rows(UIComponents.PopupRefComponent, &rows);
    const name = Part(rows[0], 1);
    try std.testing.expectEqualStrings("Menu", UIManager.LabelOf(name).?.GetComponent(TextComponent).?.mText.items);
    element.GetComponentMut(UIComponents.PopupRefComponent).?.mPopup = .uninit;
    try engine_context.mSystems.RunSystem(BindingSystem.Update, engine_context, .{&engine_context.mEditorWorld.mUIManager.mBindingSystem});
    try std.testing.expectEqualStrings("None", UIManager.LabelOf(name).?.GetComponent(TextComponent).?.mText.items);

    try entity.ClearLayoutDirty(engine_context);
    _ = test_panel.Rows(UIComponents.ScrollComponent, &rows);
    const wheel_step = Part(rows[1], 1);
    wheel_step.GetComponentMut(AttribComponent).?.mData.SetFromFloat(20);
    try engine_context.mEditorWorld.mUIManager.SendToChain(engine_context, wheel_step, .ValueChanged);
    try test_panel.ProcessUIEvents();
    try std.testing.expectEqual(@as(f32, 20), element.GetComponent(UIComponents.ScrollComponent).?.mWheelStep);
    try std.testing.expect(entity.HasComponent(LayoutDirtyTag));
}
