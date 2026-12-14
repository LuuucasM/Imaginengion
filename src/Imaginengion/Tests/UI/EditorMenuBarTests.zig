//! The editor's menu bar (Programs/EditorMenuBar.zig): which item does what, and the editor's state on its items: check
//! marks, greyed out items, and the list of players to follow. No window needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const Widgets = @import("../../UI/Widgets.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const EditorMenuBar = @import("../../Programs/EditorMenuBar.zig");
const HeatMetric = @import("../../Renderer/SDFRayMarcher.zig").HeatMetric;
const ObjectKind = @import("../../Serializer/Serializer.zig").ObjectKind;

const DisabledTag = @import("../../ECSComponents/EComponents.zig").DisabledTag;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mBar: Entity = .uninit,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try engine_context.mUIManager.Init(engine_context);
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        const root = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        self.mBar = try Widgets.MenuBar(engine_context, .{ .Entity = root });
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }
};

fn State(players: []const Player, following: ?Player) EditorMenuBar.State {
    var shown = std.EnumArray(EditorMenuBar.Panel, bool).initFill(true);
    shown.set(.Profiler, false);
    return .{ .Shown = shown, .ProjectOpen = false, .Selected = null, .CanPlayStop = true, .PlayPreview = false, .VSync = true, .Players = players, .Following = following };
}

test "each item has its action, and the editor's state shows as check marks and greyed out items" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu_bar = try EditorMenuBar.Build(engine_context, world.mBar);
    defer menu_bar.Deinit(engine_context.ProgramKeep());

    try std.testing.expectEqual(EditorMenuBar.Action.SaveProjectSettings, menu_bar.ActionOf(menu_bar.mSaveProjectSettings).?);
    try std.testing.expectEqual(EditorMenuBar.Action.ToggleProjectSettings, menu_bar.ActionOf(menu_bar.mProjectSettings).?);
    try std.testing.expectEqual(EditorMenuBar.Panel.Profiler, menu_bar.ActionOf(menu_bar.mPanelItems.get(.Profiler)).?.TogglePanel);
    //a menu itself is no item
    try std.testing.expect(menu_bar.ActionOf(world.mBar) == null);

    try menu_bar.Update(engine_context, State(&.{}, null));
    try std.testing.expect(WidgetActions.IsChecked(menu_bar.mPanelItems.get(.Components)));
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mPanelItems.get(.Profiler)));
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mPlayPreview));
    //no project to save
    try std.testing.expect(menu_bar.mSaveProjectSettings.HasComponent(DisabledTag));
    try std.testing.expect(menu_bar.mProjectSettings.HasComponent(DisabledTag));
    try std.testing.expect(!menu_bar.mPlayStop.HasComponent(DisabledTag));
}

test "Save and Save As... need something selected, Export Entity... an entity" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu_bar = try EditorMenuBar.Build(engine_context, world.mBar);
    defer menu_bar.Deinit(engine_context.ProgramKeep());

    try std.testing.expectEqual(EditorMenuBar.Action.Save, menu_bar.ActionOf(menu_bar.mSave).?);
    try std.testing.expectEqual(EditorMenuBar.Action.SaveAs, menu_bar.ActionOf(menu_bar.mSaveAs).?);
    try std.testing.expectEqual(EditorMenuBar.Action.ExportEntity, menu_bar.ActionOf(menu_bar.mExportEntity).?);

    //nothing selected: all greyed out
    var state = State(&.{}, null);
    try menu_bar.Update(engine_context, state);
    for ([_]Entity{ menu_bar.mSave, menu_bar.mSaveAs, menu_bar.mExportEntity }) |item| try std.testing.expect(item.HasComponent(DisabledTag));

    //any kind selected can be saved, only an entity exported
    for (std.enums.values(ObjectKind)) |selected| {
        state.Selected = selected;
        try menu_bar.Update(engine_context, state);
        try std.testing.expect(!menu_bar.mSave.HasComponent(DisabledTag));
        try std.testing.expect(!menu_bar.mSaveAs.HasComponent(DisabledTag));
        try std.testing.expectEqual(selected != .Entity, menu_bar.mExportEntity.HasComponent(DisabledTag));
    }
}

test "Export Game needs an open project, and is greyed out while an export runs" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu_bar = try EditorMenuBar.Build(engine_context, world.mBar);
    defer menu_bar.Deinit(engine_context.ProgramKeep());

    try std.testing.expectEqual(EditorMenuBar.Action.ExportGame, menu_bar.ActionOf(menu_bar.mExportGame).?);

    var state = State(&.{}, null);
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(menu_bar.mExportGame.HasComponent(DisabledTag));

    state.ProjectOpen = true;
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(!menu_bar.mExportGame.HasComponent(DisabledTag));

    state.Exporting = true;
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(menu_bar.mExportGame.HasComponent(DisabledTag));
}

test "the VSync item toggles vsync, and is checked while it is on" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu_bar = try EditorMenuBar.Build(engine_context, world.mBar);
    defer menu_bar.Deinit(engine_context.ProgramKeep());

    try std.testing.expectEqual(EditorMenuBar.Action.ToggleVSync, menu_bar.ActionOf(menu_bar.mVSync).?);

    var state = State(&.{}, null);
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(WidgetActions.IsChecked(menu_bar.mVSync));
    state.VSync = false;
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mVSync));
}

test "the Shader Heatmap items pick what it counts, Off draws the picture again, and only the one shown is checked" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu_bar = try EditorMenuBar.Build(engine_context, world.mBar);
    defer menu_bar.Deinit(engine_context.ProgramKeep());

    try std.testing.expectEqual(@as(?HeatMetric, null), menu_bar.ActionOf(menu_bar.mHeatmapOff).?.SetHeatmap);
    try std.testing.expectEqual(@as(?HeatMetric, .AcceptChecks), menu_bar.ActionOf(menu_bar.mHeatmapItems.get(.AcceptChecks)).?.SetHeatmap);

    var state = State(&.{}, null);
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(WidgetActions.IsChecked(menu_bar.mHeatmapOff));
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mHeatmapItems.get(.BVHNodes)));

    state.Heatmap = .BVHNodes;
    try menu_bar.Update(engine_context, state);
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mHeatmapOff));
    try std.testing.expect(WidgetActions.IsChecked(menu_bar.mHeatmapItems.get(.BVHNodes)));
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mHeatmapItems.get(.ShapeTests)));
}

test "the players to follow are listed, checked when followed, and listed again when they change" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu_bar = try EditorMenuBar.Build(engine_context, world.mBar);
    defer menu_bar.Deinit(engine_context.ProgramKeep());

    const alice = try engine_context.mEditorWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    const bob = try engine_context.mEditorWorld.CreatePlayer(engine_context, Player.DefaultConfig);

    try menu_bar.Update(engine_context, State(&.{ alice, bob }, bob));
    try std.testing.expectEqual(@as(usize, 2), menu_bar.mPlayerItems.items.len);
    const bob_item = menu_bar.mPlayerItems.items[1].Item;
    try std.testing.expectEqual(bob.mID, menu_bar.ActionOf(bob_item).?.FollowPlayer.mID);
    try std.testing.expect(WidgetActions.IsChecked(bob_item));
    try std.testing.expect(!WidgetActions.IsChecked(menu_bar.mPlayerItems.items[0].Item));

    //the same players: the same items
    try menu_bar.Update(engine_context, State(&.{ alice, bob }, null));
    try std.testing.expectEqual(bob_item.mID, menu_bar.mPlayerItems.items[1].Item.mID);
    try std.testing.expect(!WidgetActions.IsChecked(bob_item));

    //one gone: listed again
    try menu_bar.Update(engine_context, State(&.{alice}, null));
    try std.testing.expectEqual(@as(usize, 1), menu_bar.mPlayerItems.items.len);
    try std.testing.expect(menu_bar.ActionOf(bob_item) == null);
}
