//! The Components panel in the editor's own UI (EditorPanels/ComponentsPanel.zig): the lines saying what is selected
//! and why there is nothing to list, a header per component for each kind of object, built again when the selection
//! or its components change, Add and Delete through the menus, a long Add menu in groups, and the rows it adds that need the object: a rigid
//! body's type, a scene's layer, an audio component's Preview and Stop, and Edit Template only with a template. The
//! UI components it shows are UIComponentsPanelTests'. No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const UIManager = @import("../../UI/UIManager.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const ComponentsPanel = @import("../../EditorPanels/ComponentsPanel.zig");
const ComponentList = @import("../../EditorPanels/ComponentList.zig");
const SelectedObject = @import("../../Programs/EditorProgram.zig").SelectedObject;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TextComponent = EntityComponents.TextComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const DynamicBodyTag = EntityComponents.DynamicBodyTag;
const AudioComponent = EntityComponents.AudioComponent;
const TmplRefComponent = EntityComponents.TmplRefComponent;

const TestPanel = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,
    mGameScene: Scene = undefined,
    mPanel: ComponentsPanel = .{},

    fn Init() !*TestPanel {
        const self = try std.heap.page_allocator.create(TestPanel);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        //an audio component's bus list
        try engine_context.mAudioManager.InitMixer(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mGameScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        //the shell's tab page
        const page = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
        self.mPanel = try ComponentsPanel.Build(engine_context, page);
        return self;
    }

    fn Deinit(self: *TestPanel) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mPanel.Deinit(keep_allocator);
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mAudioManager.DeinitMixer(engine_context);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn Update(self: *TestPanel, selected: ?SelectedObject) !void {
        try self.mPanel.Update(self.mEngineContext, selected);
    }

    /// The list of headers the selected object was built with
    fn Root(self: *TestPanel) Entity {
        return switch (self.mPanel.mBuiltFor.?) {
            .entity => self.mPanel.mEntityList.mRoot.?,
            .scene_layer => self.mPanel.mSceneList.mRoot.?,
            .player => self.mPanel.mPlayerList.mRoot.?,
            .gamecontext => self.mPanel.mGameContextList.mRoot.?,
        };
    }

    /// The headers' names, in order
    fn Headers(self: *TestPanel, out: [][]const u8) usize {
        var count: usize = 0;
        var parts = self.Root().GetIterator(.Child);
        var is_header = true;
        while (parts.next()) |part| : (is_header = !is_header) {
            if (!is_header) continue;
            if (count < out.len) out[count] = UIManager.LabelOf(part).?.GetComponent(TextComponent).?.mText.items;
            count += 1;
        }
        return count;
    }

    fn Contains(self: *TestPanel, name: []const u8) bool {
        var names: [32][]const u8 = undefined;
        for (names[0..self.Headers(&names)]) |header| {
            if (std.mem.eql(u8, header, name)) return true;
        }
        return false;
    }

    /// The action of the first of the panel's buttons that does `tag`
    fn ButtonFor(self: *TestPanel, tag: std.meta.Tag(ComponentsPanel.Action)) ?Entity {
        for (self.mPanel.mButtons.items) |entry| {
            if (entry.Action == tag) return entry.Button;
        }
        return null;
    }
};

fn TextOf(line: Entity) []const u8 {
    return line.GetComponent(TextComponent).?.mText.items;
}

test "the lines say what is selected, and each kind of object gets a header per component" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;

    try test_panel.Update(null);
    try std.testing.expectEqualStrings("Select an object to see its components", TextOf(panel.mMessage));

    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try entity.SetName(engine_context, "Hero");
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expectEqualStrings("Hero", TextOf(panel.mTitle));
    try std.testing.expect(panel.mMessage.GetComponent(LayoutComponent).?.mCollapsed);
    try std.testing.expect(test_panel.Contains("TransformComponent"));
    try std.testing.expect(test_panel.Contains("NameComponent"));

    //a scene and a player, each with its own list
    try test_panel.Update(.{ .scene_layer = test_panel.mGameScene });
    try std.testing.expect(test_panel.Contains("SceneComponent"));
    try std.testing.expect(!test_panel.Contains("TransformComponent"));
    const player = try engine_context.mGameWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    try test_panel.Update(.{ .player = player });
    try std.testing.expect(test_panel.mPanel.mBuiltFor.? == .player);
    try std.testing.expect(test_panel.Contains("NameComponent"));
}

test "an object's name and UUID can't be taken off it, which the editor can't do without" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try test_panel.Update(.{ .entity = entity });
    var deletes: usize = 0;
    for (test_panel.mPanel.mEntityList.mItems.items) |entry| {
        if (entry.Action != .Delete) continue;
        deletes += 1;
        inline for (EntityComponents.ComponentPanelList, 0..) |component_type, i| {
            const is_kept = component_type == EntityComponents.NameComponent or component_type == EntityComponents.UUIDComponent;
            if (is_kept) try std.testing.expect(entry.Action.Delete != i);
        }
    }
    try std.testing.expect(deletes > 0);
}

test "a cleared asset field still has the asset manager, which it is drawn through" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const surface = try entity.AddComponent(engine_context, EntityComponents.SurfaceComponent{});
    const cleared = @import("../../UI/Inspector.zig").Value{ .Asset = .{ .mID = AssetHandle.NullObject, .mManager = @ptrFromInt(@alignOf(@TypeOf(engine_context.mAssetManager)) * 64) } };
    try @import("../../UI/Inspector.zig").AccessFor(AssetHandle).Write(engine_context, engine_context.Keep(), &surface.mTexture, cleared);
    try std.testing.expectEqual(&engine_context.mAssetManager, surface.mTexture.mManager);
}

test "Add and Delete through the menus, built again when the components change" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try test_panel.Update(.{ .entity = entity });
    const root = test_panel.Root();

    //an Add item for the collider, from the panel's own menu
    var add_collider: ?ComponentsPanel.Action = null;
    const collider_index = comptime blk: {
        for (EntityComponents.ComponentPanelList, 0..) |component_type, i| {
            if (component_type == EntityComponents.ColliderComponent) break :blk i;
        }
        unreachable;
    };
    for (panel.mEntityList.mItems.items) |entry| {
        if (entry.Action == .Add and entry.Action.Add == collider_index) add_collider = panel.ActionOf(entry.Item);
    }
    try panel.Run(engine_context, add_collider.?);
    try std.testing.expect(entity.HasComponent(EntityComponents.ColliderComponent));
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expect(test_panel.Root().mID != root.mID);
    try std.testing.expect(test_panel.Contains("ColliderComponent"));

    //its header's Delete
    var delete_collider: ?ComponentsPanel.Action = null;
    for (panel.mEntityList.mItems.items) |entry| {
        if (entry.Action == .Delete and entry.Action.Delete == collider_index) delete_collider = panel.ActionOf(entry.Item);
    }
    try std.testing.expect(delete_collider != null);
}

test "a long Add menu has a submenu for each group, a short one lists what is in it" {
    @setEvalBranchQuota(20_000);
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;

    //an entity can be given far more components than a menu should list
    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try test_panel.Update(.{ .entity = entity });
    var groups: usize = 0;
    var rows = panel.mEntityList.mAddMenu.?.GetIterator(.Child);
    while (rows.next()) |row| : (groups += 1) {
        const group: ComponentList.Group = @enumFromInt(groups);
        try std.testing.expectEqualStrings(@tagName(group), TextOf(UIManager.LabelOf(row).?));
        //each with its own components, few enough to list
        const submenu = WidgetActions.PopupOf(row).?;
        var items: usize = 0;
        for (panel.mEntityList.mItems.items) |entry| {
            if (!entry.Item.GetParent().?.Eq(submenu)) continue;
            items += 1;
            inline for (ComponentsPanel.ENTITY_COMPONENTS, 0..) |component_type, i| {
                if (entry.Action.Add == i) try std.testing.expectEqual(group, comptime ComponentList.Group.Of(component_type));
            }
        }
        try std.testing.expect(items > 0 and items <= ComponentList.ADD_MENU_ROWS);
        try std.testing.expect(submenu.GetComponent(LayoutComponent).?.mHeight == .Fit);
    }
    try std.testing.expectEqual(std.enums.values(ComponentList.Group).len, groups);

    //a scene only a few
    try test_panel.Update(.{ .scene_layer = test_panel.mGameScene });
    const short_menu = panel.mSceneList.mAddMenu.?;
    for (panel.mSceneList.mItems.items) |entry| {
        if (entry.Action == .Add) try std.testing.expect(entry.Item.GetParent().?.Eq(short_menu));
    }
}

/// Whether the entity list's header for `component_type` is open, null if the entity hasn't it
fn IsOpen(panel: *ComponentsPanel, comptime component_type: type) ?bool {
    const index = comptime blk: {
        for (EntityComponents.ComponentPanelList, 0..) |listed, i| {
            if (listed == component_type) break :blk i;
        }
        unreachable;
    };
    const content = panel.mEntityList.mSections[index] orelse return null;
    return !content.GetComponent(LayoutComponent).?.mCollapsed;
}

test "headers start folded, and one opened stays open while the same object is built again" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const other = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);

    try test_panel.Update(.{ .entity = entity });
    try std.testing.expectEqual(false, IsOpen(panel, EntityComponents.TransformComponent).?);
    try std.testing.expectEqual(false, IsOpen(panel, EntityComponents.NameComponent).?);

    //opened by hand, then a component added: the list is built again, the open one stays open, the new one is folded
    const transform_index = comptime blk: {
        for (EntityComponents.ComponentPanelList, 0..) |listed, i| {
            if (listed == EntityComponents.TransformComponent) break :blk i;
        }
        unreachable;
    };
    panel.mEntityList.mSections[transform_index].?.GetComponentMut(LayoutComponent).?.mCollapsed = false;
    try std.testing.expect(IsOpen(panel, EntityComponents.TransformComponent).?);
    _ = try entity.AddComponent(engine_context, EntityComponents.ColliderComponent{});
    const root = test_panel.Root();
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expect(test_panel.Root().mID != root.mID);
    try std.testing.expectEqual(true, IsOpen(panel, EntityComponents.TransformComponent).?);
    try std.testing.expectEqual(false, IsOpen(panel, EntityComponents.ColliderComponent).?);

    //another object picked: everything folded again, and back to the first, still folded
    try test_panel.Update(.{ .entity = other });
    try std.testing.expectEqual(false, IsOpen(panel, EntityComponents.TransformComponent).?);
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expectEqual(false, IsOpen(panel, EntityComponents.TransformComponent).?);
}

test "an entity is built again when its parent becomes a container, which then places it" {
    const world = try TestPanel.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const parent = try world.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const child = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try child.AddComponent(engine_context, LayoutComponent{});
    try world.Update(.{ .entity = child });
    const built = world.Root();
    try world.Update(.{ .entity = child });
    try std.testing.expect(world.Root().Eq(built));

    _ = try parent.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    try world.Update(.{ .entity = child });
    try std.testing.expect(!world.Root().Eq(built));
}

test "a rigid body's type is picked under it, a scene shows its layer, and audio has Preview and Stop" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    const entity = try test_panel.mGameScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, RigidBodyComponent{});
    _ = try entity.AddComponent(engine_context, AudioComponent{});
    try test_panel.Update(.{ .entity = entity });

    const dropdown = panel.mBodyType.?;
    const dynamic_index = comptime blk: {
        for (Entity.BodyTypeTags, 0..) |tag_type, i| {
            if (tag_type == DynamicBodyTag) break :blk i;
        }
        unreachable;
    };
    try WidgetActions.TogglePopup(engine_context, dropdown);
    var choices = WidgetActions.PopupOf(dropdown).?.GetIterator(.Child);
    var choice = choices.next().?;
    for (0..dynamic_index) |_| choice = choices.next().?;
    try WidgetActions.Choose(engine_context, choice);
    try engine_context.mEditorWorld.mUIManager.ProcessUIEvents(engine_context, .{});
    //the editor hands the panel the frame's UI events
    try panel.OnUIEvent(engine_context, .{ .mEntity = dropdown, .mEvent = .{ .ValueChanged = .{ .mTarget = dropdown } } });
    try std.testing.expect(entity.HasComponent(DynamicBodyTag));

    try std.testing.expect(test_panel.ButtonFor(.Preview) != null);
    try std.testing.expectEqual(ComponentsPanel.Action.Stop, panel.ActionOf(test_panel.ButtonFor(.Stop).?).?);
    //no template, no Edit Template
    try std.testing.expect(test_panel.ButtonFor(.EditTemplate) == null);

    try test_panel.Update(.{ .scene_layer = test_panel.mGameScene });
    var found_layer = false;
    var parts = test_panel.Root().GetIterator(.Child);
    while (parts.next()) |part| {
        var rows = part.GetIterator(.Child);
        while (rows.next()) |row| {
            if (row.GetComponent(TextComponent)) |text| {
                if (std.mem.eql(u8, text.mText.items, "Layer: GameLayer")) found_layer = true;
            }
        }
    }
    try std.testing.expect(found_layer);
}

test "a scene that isn't in the scene stack can be given every component the panel offers" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    const sounds = try test_panel.mGameScene.CreateChild(engine_context, .Entity, Scene.DefaultConfig);
    try test_panel.Update(.{ .scene_layer = sounds });

    //the list is built again after each, with one item less
    var added: usize = 0;
    while (true) : (added += 1) {
        const add = for (panel.mSceneList.mItems.items) |entry| {
            if (entry.Action == .Add) break panel.ActionOf(entry.Item).?;
        } else break;
        try panel.Run(engine_context, add);
        try test_panel.Update(.{ .scene_layer = sounds });
    }
    try std.testing.expect(added > 0);
    try std.testing.expect(sounds.HasComponent(AudioComponent));
    try std.testing.expect(test_panel.Contains("SceneComponent"));
    try std.testing.expect(!sounds.IsInStack());
}
