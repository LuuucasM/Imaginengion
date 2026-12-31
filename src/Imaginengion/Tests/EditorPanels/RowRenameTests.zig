//! Renaming an object in its row (EditorPanels/RowRename.zig): the field in place of the name with the keyboard in it, the
//! nodes the row is under opened and the panel scrolled to it, what is typed kept as one undo step by Enter or a press
//! somewhere else, left as it was by Escape or nothing typed, in the scene stack's rows too, and the rename over when the
//! rows are built again. No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIManager = @import("../../UI/UIManager.zig");
const FocusSystem = @import("../../UI/FocusSystem.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const HierarchyPanel = @import("../../EditorPanels/HierarchyPanel.zig").HierarchyPanel;
const SceneStackPanel = @import("../../EditorPanels/SceneStackPanel.zig");
const RowRename = @import("../../EditorPanels/RowRename.zig");
const Histories = @import("../../Undo/Histories.zig");
const UIEvent = @import("../../Events/UIEventData.zig").EventT;
const EventResult = @import("../../Events/EventManager.zig").EventResult;
const ScanCodes = @import("../../Inputs/InputEnums.zig").ScanCodes;
const KeyboardPressedEvent = @import("../../Events/WindowEventData.zig").KeyboardPressedEvent;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const TextComponent = EntityComponents.TextComponent;
const TransformComponent = EntityComponents.TransformComponent;
const SceneComponent = @import("../../ECSComponents/SComponents.zig").SceneComponent;

/// An Entities tab and a Scenes tab side by side, 300 tall
const TestPanels = struct {
    mEngineContext: *EngineContext,
    mEntities: HierarchyPanel(Entity) = .{},
    mScenes: HierarchyPanel(Scene) = .{},
    mStack: SceneStackPanel = .{},
    mRename: RowRename = .{},
    mHistories: Histories = .{},
    mLevel: Scene = undefined,

    fn Init() !*TestPanels {
        const self = try std.heap.page_allocator.create(TestPanels);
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
        ui_scene.GetComponentMut(SceneComponent).?.mLayoutArea = .{ .x = 1920, .y = 1080 };
        self.mEntities = try HierarchyPanel(Entity).Build(engine_context, try Page(engine_context, ui_scene));
        const scenes_page = try Page(engine_context, ui_scene);
        self.mScenes = try HierarchyPanel(Scene).Build(engine_context, scenes_page);
        self.mStack = try SceneStackPanel.Build(engine_context, scenes_page, self.mScenes.mArea);
        self.mLevel = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        try self.mLevel.SetName(engine_context, "Level");
        return self;
    }

    fn Page(engine_context: *EngineContext, ui_scene: Scene) !Entity {
        const page = try ui_scene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column, .mWidth = .{ .Fixed = 300 }, .mHeight = .{ .Fixed = 300 } });
        return page;
    }

    fn Deinit(self: *TestPanels) void {
        const engine_context = self.mEngineContext;
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        self.mStack.Deinit(engine_context.ProgramKeep());
        self.mScenes.Deinit(engine_context.ProgramKeep());
        self.mEntities.Deinit(engine_context.ProgramKeep());
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// As the editor does each frame: the UI's events, the panels, layout and world transforms
    fn Frame(self: *TestPanels) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mEditorWorld;
        var callback = EngineContext.UIEventCallback{ .mCtx = self, .mCallbackFn = OnUIEvent };
        var callback_list: std.DoublyLinkedList = .{};
        callback_list.append(&callback.mNode);
        try world.mUIManager.ProcessUIEvents(engine_context, callback_list);

        try self.mStack.Update(engine_context, &engine_context.mGameWorld, null);
        try self.mScenes.Update(engine_context, &engine_context.mGameWorld, null);
        try self.mEntities.Update(engine_context, &engine_context.mGameWorld, null);
        try self.mRename.Update(engine_context);
        try world.mUIManager.Check(engine_context);
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{world});
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
    }

    fn OnUIEvent(ctx: *anyopaque, engine_context: *EngineContext, event: *const UIEvent) anyerror!EventResult {
        const self: *TestPanels = @ptrCast(@alignCast(ctx));
        switch (event.*) {
            .Entity => |e| try self.mRename.OnUIEvent(engine_context, e),
            else => {},
        }
        return .Continue;
    }

    fn NewEntity(self: *TestPanels, name: []const u8) !Entity {
        const entity = try self.mLevel.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        try entity.SetName(self.mEngineContext, name);
        return entity;
    }

    /// F2 with `entity` selected
    fn StartEntity(self: *TestPanels, entity: Entity) !RowRename.Row {
        const row = (try self.mEntities.OpenRow(self.mEngineContext, entity)).?;
        try self.mRename.Start(self.mEngineContext, .{ .entity = entity }, row);
        return row;
    }

    fn Type(self: *TestPanels, text: []const u8) !void {
        try self.mEngineContext.mSystems.RunSystem(FocusSystem.OnTextTyped, self.mEngineContext, .{ self.Focus(), text });
    }

    fn Key(self: *TestPanels, key: ScanCodes) !void {
        try self.mEngineContext.mSystems.RunSystem(FocusSystem.OnKeyPressed, self.mEngineContext, .{ self.Focus(), KeyboardPressedEvent{ ._InputCode = key, ._Repeat = 0 } });
    }

    fn Focus(self: *TestPanels) *FocusSystem {
        return &self.mEngineContext.mEditorWorld.mUIManager.mFocusSystem;
    }

    fn Steps(self: *TestPanels) usize {
        return self.mHistories.mMain.mSteps.items.len;
    }
};

fn IsHidden(entity: Entity) bool {
    return entity.GetComponent(LayoutComponent).?.mCollapsed;
}

fn TextOf(entity: Entity) []const u8 {
    return entity.GetComponent(TextComponent).?.mText.items;
}

test "a row under a folded node opens with an empty field in place of its name, and Enter keeps what was typed as one step" {
    const panels = try TestPanels.Init();
    defer panels.Deinit();
    const engine_context = panels.mEngineContext;
    const hero = try panels.NewEntity("Hero");
    const hand = try hero.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    const sword = try hand.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try sword.SetName(engine_context, "Sword");
    try panels.Frame();
    try std.testing.expect(IsHidden(panels.mEntities.mRows.items[0].Content.?));

    const row = try panels.StartEntity(sword);
    for (panels.mEntities.mRows.items[0..2]) |above| {
        try std.testing.expect(!IsHidden(above.Content.?));
        try std.testing.expectEqualStrings(WidgetActions.ARROW_OPEN, TextOf(UIManager.LabelOf(above.Arrow).?));
    }
    const editing = panels.mRename.mEditing.?;
    try std.testing.expect(IsHidden(row.Label));
    try std.testing.expect(editing.Field.GetParent().?.Eq(row.Header));
    try std.testing.expect(panels.Focus().Focused().?.Eq(editing.Text));
    try std.testing.expectEqualStrings("", TextOf(editing.Text));

    const steps = panels.Steps();
    try panels.Frame();
    try panels.Type(" Long Sword ");
    try panels.Frame();
    try std.testing.expectEqualStrings("Sword", sword.GetName());
    try panels.Key(.RETURN);
    try panels.Frame();
    try std.testing.expectEqualStrings("Long Sword", sword.GetName());
    try std.testing.expectEqualStrings("Long Sword", TextOf(row.Label));
    try std.testing.expect(!IsHidden(row.Label));
    try std.testing.expect(!editing.Field.IsActive());
    try std.testing.expect(panels.mRename.mEditing == null);
    try std.testing.expect(!engine_context.mInputManager.mKeyboardTaken);
    try std.testing.expectEqual(steps + 1, panels.Steps());

    try std.testing.expect(try Histories.Undo(engine_context, panels.mHistories.Main(engine_context)));
    try panels.Frame();
    try std.testing.expectEqualStrings("Sword", TextOf(row.Label));
}

test "Escape, nothing typed and the same name leave the name as it was, with no step" {
    const panels = try TestPanels.Init();
    defer panels.Deinit();
    const hero = try panels.NewEntity("Hero");
    try panels.Frame();
    const steps = panels.Steps();
    for ([_]struct { []const u8, ScanCodes }{ .{ "Knight", .ESCAPE }, .{ "", .RETURN }, .{ "  ", .RETURN }, .{ "Hero", .RETURN } }) |case| {
        const row = try panels.StartEntity(hero);
        try panels.Frame();
        try panels.Type(case[0]);
        try panels.Key(case[1]);
        try panels.Frame();
        try std.testing.expectEqualStrings("Hero", hero.GetName());
        try std.testing.expect(!IsHidden(row.Label));
        try std.testing.expect(panels.mRename.mEditing == null);
    }
    try std.testing.expectEqual(steps, panels.Steps());
}

test "in the scene stack the field goes where the name is, before the priority, and leaving it keeps the name" {
    const panels = try TestPanels.Init();
    defer panels.Deinit();
    const engine_context = panels.mEngineContext;
    try panels.Frame();
    //closed, the tree has the row
    try std.testing.expect(panels.mStack.RowOf(panels.mLevel) == null);
    try WidgetActions.Fold(engine_context, panels.mStack.mContent, panels.mStack.mArrow);
    try panels.Frame();

    const row = panels.mStack.RowOf(panels.mLevel).?;
    try panels.mRename.Start(engine_context, .{ .scene_layer = panels.mLevel }, row);
    var parts = row.Header.GetIterator(.Child);
    while (parts.next()) |part| {
        if (part.Eq(row.Label)) break;
    }
    try std.testing.expect(parts.next().?.Eq(panels.mRename.mEditing.?.Field));
    try std.testing.expect(parts.next().?.Eq(panels.mStack.mRows.items[0].Parent));

    try panels.Type("Cave");
    //what a press somewhere else does
    try panels.Focus().EndEdit(engine_context, .Submit);
    try panels.Frame();
    try std.testing.expectEqualStrings("Cave", panels.mLevel.GetName());
    try std.testing.expect(!IsHidden(row.Label));

    //closed from code, as for a scene that isn't in the stack: the tree is back
    try panels.mStack.Close(engine_context);
    try panels.Frame();
    try std.testing.expect(!panels.mStack.IsOpen());
    try std.testing.expect(panels.mScenes.IsOpen());
    try std.testing.expect((try panels.mScenes.OpenRow(engine_context, panels.mLevel)) != null);
}

test "a row out of sight is scrolled into view, down to it and back up" {
    const panels = try TestPanels.Init();
    defer panels.Deinit();
    var entities: [40]Entity = undefined;
    for (&entities) |*entity| entity.* = try panels.NewEntity("Tree");
    try panels.Frame();
    const area = panels.mEntities.mArea;
    for ([_]usize{ 39, 0, 20 }) |index| {
        const row = try panels.StartEntity(entities[index]);
        //laid out with the field in it, scrolled, and laid out where that puts it
        try panels.Frame();
        try panels.Frame();
        const room = area.GetComponent(LayoutComponent).?.mComputedSize.y / 2;
        const half = row.Header.GetComponent(LayoutComponent).?.mComputedSize.y / 2;
        try std.testing.expect(half > 0);
        const height = row.Header.GetComponent(TransformComponent).?.GetWorldPosition().y - area.GetComponent(TransformComponent).?.GetWorldPosition().y;
        try std.testing.expect(@abs(height) + half <= room + 0.01);
    }
}

test "the rows built again while renaming end it, and the keyboard is let go" {
    const panels = try TestPanels.Init();
    defer panels.Deinit();
    const hero = try panels.NewEntity("Hero");
    try panels.Frame();
    _ = try panels.StartEntity(hero);
    try panels.Type("Kni");
    _ = try panels.NewEntity("Goblin");
    try panels.Frame();
    try std.testing.expect(panels.mRename.mEditing == null);
    try std.testing.expect(panels.Focus().Focused() == null);
    try std.testing.expect(!panels.mEngineContext.mInputManager.mKeyboardTaken);
    try std.testing.expectEqualStrings("Hero", hero.GetName());
}
