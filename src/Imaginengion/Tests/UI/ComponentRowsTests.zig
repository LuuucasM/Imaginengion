//! The rows each component's UIRender asks for (the Components panel's content): every component the panel lists for
//! each of the four object types builds its rows, and the ones that do more than show a field do it: a collider's
//! shape deciding its sizes, a viewpoint's FOV in degrees reprojecting, a layout item's size kinds starting at their
//! defaults, a pin setting anchor and pivot together, and an audio component's bus picked from the bus tree. Edits are
//! made the way the widgets make them. No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const Bus = @import("../../ECSObjects/Bus.zig");
const UIManager = @import("../../UI/UIManager.zig");
const BindingSystem = @import("../../UI/BindingSystem.zig");
const Inspector = @import("../../UI/Inspector.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const TextComponent = EntityComponents.TextComponent;
const AttribComponent = EntityComponents.AttribComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const ViewComponent = EntityComponents.ViewComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const AudioComponent = EntityComponents.AudioComponent;
const UIElementComponent = EntityComponents.UIElementComponent;


const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,
    mPanel: Entity = .uninit,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mUIManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        try engine_context.mAudioManager.InitMixer(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mPanel = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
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

    /// The rows of `object`'s component, under a fresh panel each time
    fn Render(self: *TestWorld, object: anytype, comptime component_type: type) !Entity {
        const panel = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        try Inspector.RenderComponent(self.mEngineContext, panel, panel, object, component_type, null);
        return panel;
    }

    fn ProcessUIEvents(self: *TestWorld) !void {
        try self.mEngineContext.mUIManager.ProcessUIEvents(self.mEngineContext, .{});
    }
};

/// The rows' labels, the first child of each
fn Labels(panel: Entity, out: [][]const u8) usize {
    var count: usize = 0;
    var rows = panel.GetIterator(.Child);
    while (rows.next()) |row| : (count += 1) {
        if (count >= out.len) continue;
        const label = UIManager.LabelOf(row) orelse {
            out[count] = "";
            continue;
        };
        out[count] = label.GetComponent(TextComponent).?.mText.items;
    }
    return count;
}

fn Part(panel: Entity, row_index: usize, part: usize) Entity {
    var rows = panel.GetIterator(.Child);
    var row = rows.next().?;
    for (0..row_index) |_| row = rows.next().?;
    var parts = row.GetIterator(.Child);
    var entity = parts.next().?;
    for (0..part) |_| entity = parts.next().?;
    return entity;
}

fn Pick(world: *TestWorld, dropdown: Entity, index: usize) !void {
    try WidgetActions.TogglePopup(world.mEngineContext, dropdown);
    var choices = WidgetActions.PopupOf(dropdown).?.GetIterator(.Child);
    var choice = choices.next().?;
    for (0..index) |_| choice = choices.next().?;
    try WidgetActions.Choose(world.mEngineContext, choice);
    try world.ProcessUIEvents();
}

/// Gives `object` every component in `list` it can be given at its defaults, and builds each one's rows
fn RenderAll(world: *TestWorld, object: anytype, comptime list: []const type) !void {
    inline for (list) |component_type| {
        if (!object.HasComponent(component_type)) _ = try object.AddComponent(world.mEngineContext, component_type{});
        _ = try world.Render(object, component_type);
    }
}

test "every component the Components panel lists builds its rows, for all four object types" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const game_scene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);

    //a UI element is made by the UI manager when its component is added, not at a default
    const entity_list = comptime blk: {
        var list: []const type = &.{};
        for (EntityComponents.ComponentPanelList) |component_type| {
            if (component_type != UIElementComponent) list = list ++ &[_]type{component_type};
        }
        break :blk list;
    };
    try RenderAll(world, try game_scene.CreateEntity(engine_context, Entity.DefaultConfig), entity_list);
    try RenderAll(world, game_scene, &@import("../../ECSComponents/SComponents.zig").ComponentsPanelList);
    try RenderAll(world, try engine_context.mGameWorld.CreatePlayer(engine_context, Player.DefaultConfig), &@import("../../ECSComponents/PComponents.zig").ComponentsPanelList);
    try RenderAll(world, try engine_context.mGameWorld.CreateGameContext(engine_context, GameContext.DefaultConfig), &@import("../../ECSComponents/GCComponents.zig").ComponentsPanelList);
}

test "a collider's shape decides its sizes, and a viewpoint's FOV is in degrees and reprojects" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, ColliderComponent{ .mShape = .Box });

    var labels: [8][]const u8 = undefined;
    _ = Labels(try world.Render(entity, ColliderComponent), &labels);
    try std.testing.expectEqualStrings("Box Size", labels[1]);
    entity.GetComponentMut(ColliderComponent).?.mShape = .Sphere;
    _ = Labels(try world.Render(entity, ColliderComponent), &labels);
    try std.testing.expectEqualStrings("Radius", labels[1]);

    _ = try entity.AddComponent(engine_context, ViewComponent{});
    const panel = try world.Render(entity, ViewComponent);
    const fov = Part(panel, 0, 1);
    fov.GetComponentMut(AttribComponent).?.mData.SetFromFloat(90);
    const projection_before = entity.GetComponent(ViewComponent).?.mProjection;
    try engine_context.mUIManager.SendToChain(engine_context, fov, .ValueChanged);
    try world.ProcessUIEvents();
    const viewpoint = entity.GetComponent(ViewComponent).?;
    try std.testing.expectApproxEqAbs(std.math.pi / 2.0, viewpoint.mPerspectiveFOVRad, 0.0001);
    try std.testing.expect(!std.meta.eql(projection_before, viewpoint.mProjection));
}

test "a layout item's size kinds start at their defaults, and a pin sets the anchor and the pivot together" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, LayoutComponent{ .mWidth = .Fit });
    var panel = try world.Render(entity, LayoutComponent);

    //Fixed picked for the width: it starts at 100
    try Pick(world, Part(panel, 0, 1), 0);
    try std.testing.expectEqual(@as(f32, 100), entity.GetComponent(LayoutComponent).?.mWidth.Fixed);

    //anchored and moved off its pin, then pinned to the top right: right on it, the old offset gone
    entity.GetComponentMut(LayoutComponent).?.mPlacement = .{ .Anchored = .{ .Offset = .{ .x = 50, .y = 0 } } };
    panel = try world.Render(entity, LayoutComponent);
    var labels: [16][]const u8 = undefined;
    const count = Labels(panel, &labels);
    var pin_row: usize = 0;
    for (labels[0..count], 0..) |label, i| {
        if (std.mem.eql(u8, label, "Pin To")) pin_row = i;
    }
    try std.testing.expect(pin_row > 0);
    try std.testing.expectEqualStrings("Center", UIManager.LabelOf(Part(panel, pin_row, 1)).?.GetComponent(TextComponent).?.mText.items);
    try Pick(world, Part(panel, pin_row, 1), 2);
    const anchoring = entity.GetComponent(LayoutComponent).?.mPlacement.Anchored;
    try std.testing.expect(anchoring.Anchor.x == 1 and anchoring.Anchor.y == 1 and anchoring.Pivot.x == 1 and anchoring.Pivot.y == 1);
    try std.testing.expect(anchoring.Offset.x == 0 and anchoring.Offset.y == 0);
}

/// Whether the row labelled `label` has a number that can be typed into, null with no such row
fn IsEditable(panel: Entity, label: []const u8) ?bool {
    var labels: [16][]const u8 = undefined;
    for (labels[0..Labels(panel, &labels)], 0..) |row_label, i| {
        if (!std.mem.eql(u8, row_label, label)) continue;
        return HasNumber(Part(panel, i, 1));
    }
    return null;
}

fn HasNumber(widget: Entity) bool {
    if (widget.HasComponent(EntityComponents.AttribComponent)) return true;
    var children = widget.GetIterator(.Child);
    while (children.next()) |child| {
        if (HasNumber(child)) return true;
    }
    return false;
}

fn HasRow(panel: Entity, label: []const u8) bool {
    var rows = panel.GetIterator(.Child);
    while (rows.next()) |row| {
        const text = (if (UIManager.LabelOf(row)) |shown| shown.GetComponent(TextComponent) else row.GetComponent(TextComponent)) orelse continue;
        if (std.mem.eql(u8, text.mText.items, label)) return true;
    }
    return false;
}

test "the numbers layout sets are shown without being editable, with where they come from, and the rest still are" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const TransformComponent = EntityComponents.TransformComponent;

    //placed and sized by hand
    const entity = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, TextComponent{});
    try std.testing.expectEqual(true, IsEditable(try world.Render(entity, TransformComponent), "Translation"));
    try std.testing.expectEqual(true, IsEditable(try world.Render(entity, TextComponent), "Bounds"));

    //sized by layout but not placed by it
    _ = try entity.AddComponent(engine_context, LayoutComponent{});
    try std.testing.expectEqual(true, IsEditable(try world.Render(entity, TransformComponent), "Translation"));
    var panel = try world.Render(entity, TextComponent);
    try std.testing.expectEqual(false, IsEditable(panel, "Bounds"));
    try std.testing.expect(HasRow(panel, LayoutSystem.Owned.From.Note(.Layout).?));

    //its quad's size too, its corners still by hand
    const ShapeComponent = EntityComponents.ShapeComponent;
    _ = try entity.AddComponent(engine_context, ShapeComponent{});
    panel = try world.Render(entity, ShapeComponent);
    try std.testing.expectEqual(false, IsEditable(panel, "Size"));
    try std.testing.expectEqual(true, IsEditable(panel, "Corner Radii"));

    //pinned: its depth is still its own
    entity.GetComponentMut(LayoutComponent).?.mPlacement = .{ .Anchored = .{} };
    panel = try world.Render(entity, TransformComponent);
    try std.testing.expectEqual(false, IsEditable(panel, "Translation"));
    try std.testing.expectEqual(true, IsEditable(panel, "Depth"));
    try std.testing.expectEqual(true, IsEditable(panel, "Scale"));
    try std.testing.expect(HasRow(panel, LayoutSystem.Owned.From.Note(.Layout).?));

    //stacked in a container
    const column = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try column.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    const child = try column.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try child.AddComponent(engine_context, LayoutComponent{});
    try std.testing.expect(HasRow(try world.Render(child, TransformComponent), LayoutSystem.Owned.From.Note(.Container).?));
    try std.testing.expectEqual(LayoutSystem.Owned{ .Size = .Layout }, LayoutSystem.OwnedOf(column));
}

/// The note in `panel` that says `text`, folded away or not
fn NoteSaying(panel: Entity, text: []const u8) ?Entity {
    var rows = panel.GetIterator(.Child);
    while (rows.next()) |row| {
        const shown = row.GetComponent(TextComponent) orelse continue;
        if (std.mem.eql(u8, shown.mText.items, text)) return row;
    }
    return null;
}

test "a width or height that fits nothing says so under it, and stops once something gives it one" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const WIDTH = "nothing inside gives it a width: it is 0 wide";
    const HEIGHT = "nothing inside gives it a height: it is 0 tall";
    const update = struct {
        fn Run(context: *EngineContext) !void {
            try context.mSystems.RunSystem(LayoutSystem, context, .{&context.mGameWorld});
            try context.mSystems.RunSystem(BindingSystem.Update, context, .{&context.mUIManager.mBindingSystem});
        }
    }.Run;

    //in the game's world, so only the box is laid out and not the panel, whose text needs a font from the GPU
    const game_scene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const box = try game_scene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try box.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    const panel = try world.Render(box, LayoutComponent);
    //not laid out yet, so there is nothing to say
    try std.testing.expect(NoteSaying(panel, WIDTH) == null);

    //the same rows show the notes, without being built again
    try update(engine_context);
    try std.testing.expect(!NoteSaying(panel, WIDTH).?.GetComponent(LayoutComponent).?.mCollapsed);
    try std.testing.expect(!NoteSaying(panel, HEIGHT).?.GetComponent(LayoutComponent).?.mCollapsed);

    //one that fills it still gives it no width, but its height is its own
    const child = try box.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try child.AddComponent(engine_context, LayoutComponent{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fixed = 20 } });
    try update(engine_context);
    try std.testing.expect(NoteSaying(panel, WIDTH) != null);
    try std.testing.expect(NoteSaying(panel, HEIGHT) == null);

    child.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = 30 };
    try child.MarkLayoutDirty(engine_context);
    try update(engine_context);
    try std.testing.expect(NoteSaying(panel, WIDTH) == null);
    //both lines are folded away
    var folded: usize = 0;
    var rows = panel.GetIterator(.Child);
    while (rows.next()) |row| {
        if (row.GetComponent(LayoutComponent).?.mCollapsed) folded += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), folded);

    //0 on purpose, or folded away, isn't fitting nothing
    box.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = 0 };
    child.GetComponentMut(LayoutComponent).?.* = .{ .mCollapsed = true };
    try child.MarkLayoutDirty(engine_context);
    try update(engine_context);
    try std.testing.expect(NoteSaying(panel, WIDTH) == null);
    try std.testing.expect(NoteSaying(panel, HEIGHT) != null);
    try std.testing.expect(!child.GetComponent(LayoutComponent).?.mFitsNothing.X);
}

test "an audio component's bus is picked from the buses, Master first and each before the ones under it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const master = engine_context.mAudioManager.GetMasterBus();
    const music = try master.CreateChild(engine_context, .Entity, Bus.DefaultConfig);
    try music.SetName(engine_context, "Music");
    const entity = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, AudioComponent{});
    const panel = try world.Render(entity, AudioComponent);

    var labels: [16][]const u8 = undefined;
    const count = Labels(panel, &labels);
    try std.testing.expectEqualStrings("Bus", labels[count - 1]);
    const dropdown = Part(panel, count - 1, 1);
    //no bus picked plays through Master
    try std.testing.expectEqualStrings("Master", UIManager.LabelOf(dropdown).?.GetComponent(TextComponent).?.mText.items);
    try Pick(world, dropdown, 1);
    try std.testing.expectEqual(music.mID, entity.GetComponent(AudioComponent).?.mBus.mID);
}
