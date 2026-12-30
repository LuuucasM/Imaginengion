//! The Add menu (EditorPanels/AddMenu.zig): which items it shows for what is selected, which of them are greyed out,
//! and the letters that pick them while it is open. No window needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AddMenu = @import("../../EditorPanels/AddMenu.zig");

const EComponents = @import("../../ECSComponents/EComponents.zig");
const DisabledTag = EComponents.DisabledTag;
const LayoutComponent = EComponents.LayoutComponent;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mRoot: Entity = .uninit,
    mScene: Scene = .uninit,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mRoot = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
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
};

fn IsShown(menu: AddMenu, item: AddMenu.Item) bool {
    return !menu.mItems.get(item).GetComponent(LayoutComponent).?.mCollapsed;
}

test "an entity gets New Child and New Action, a scene New Entity and New Action, each picked by its letter" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu = try AddMenu.Build(engine_context, world.mRoot);

    //opened with no pointer to place it at: the items are still set for the selection
    try menu.Open(engine_context, .{ .entity = world.mRoot }, null);
    try std.testing.expect(IsShown(menu, .NewChild));
    try std.testing.expect(IsShown(menu, .NewAction));
    try std.testing.expect(!IsShown(menu, .NewEntity));
    try std.testing.expect(!IsShown(menu, .NewControl));
    try std.testing.expectEqual(AddMenu.Item.NewChild, menu.KeyItem(.C).?);
    try std.testing.expectEqual(AddMenu.Item.NewAction, menu.KeyItem(.A).?);
    try std.testing.expectEqual(@as(?AddMenu.Item, null), menu.KeyItem(.N));

    try menu.Open(engine_context, .{ .scene_layer = world.mScene }, null);
    try std.testing.expect(IsShown(menu, .NewEntity));
    try std.testing.expect(!IsShown(menu, .NewChild));
    try std.testing.expectEqual(AddMenu.Item.NewEntity, menu.KeyItem(.N).?);

    //a scene that isn't in the scene stack can't have entities, but can have an action
    const sounds = try world.mScene.CreateChild(engine_context, .Entity, Scene.DefaultConfig);
    try menu.Open(engine_context, .{ .scene_layer = sounds }, world.mScene);
    try std.testing.expect(menu.mItems.get(.NewEntity).HasComponent(DisabledTag));
    try std.testing.expectEqual(@as(?AddMenu.Item, null), menu.KeyItem(.N));
    try std.testing.expectEqual(AddMenu.Item.NewAction, menu.KeyItem(.A).?);
}

test "with nothing selected New Entity goes in the scene last worked in, greyed out while there is none" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var menu = try AddMenu.Build(engine_context, world.mRoot);

    try menu.Open(engine_context, null, null);
    try std.testing.expect(IsShown(menu, .NewEntity));
    try std.testing.expect(!IsShown(menu, .NewAction));
    try std.testing.expect(menu.mItems.get(.NewEntity).HasComponent(DisabledTag));
    try std.testing.expectEqual(@as(?AddMenu.Item, null), menu.KeyItem(.N));

    try menu.Open(engine_context, null, world.mScene);
    try std.testing.expect(!menu.mItems.get(.NewEntity).HasComponent(DisabledTag));
    try std.testing.expectEqual(AddMenu.Item.NewEntity, menu.KeyItem(.N).?);
}
