//! The layout pass on real entities: finding the trees that are dirty, laying them out, and writing the results
//! back. No window or renderer needed, so mostly quads. The text tests use a stand-in font (TestWorld.InitWithFont),
//! and how text is measured is covered by TextLayoutTests. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const Layout = @import("../../UI/Layout.zig");
const Inspector = @import("../../UI/Inspector.zig");
const PhysicsManager = @import("../../Physics/PhysicsManager.zig");
const TransformSystem = @import("../../Physics/TransformSystem.zig");

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const LayoutDirtyTag = EntityComponents.LayoutDirtyTag;
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TransformComponent = EntityComponents.TransformComponent;
const TransformDirtyTag = EntityComponents.TransformDirtyTag;
const SceneComponent = @import("../../ECSComponents/SComponents.zig").SceneComponent;
const LayoutHiddenTag = EntityComponents.LayoutHiddenTag;
const UIElementComponent = EntityComponents.UIElementComponent;
const UIManager = @import("../../UI/UIManager.zig");
const ScrollComponent = @import("../../ECSComponents/UIComponents.zig").ScrollComponent;
const EntityChildComponent = @import("../../ECS/Components.zig").ChildComponent(Entity.Type);
const TextComponent = EntityComponents.TextComponent;
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const EngineFiles = @import("../../GameBuild/EngineFiles.zig");

const SEventData = @import("../../Events/SManagerData.zig");
const EEventData = @import("../../Events/EManagerData.zig");
const ECSEventData = @import("../../Events/ECSEventData.zig");

const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;

const eps: f32 = 0.001;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    /// set by InitWithFont: a font every letter of which is the same width
    mFont: ?AssetHandle = null,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        self.mEngineContext.* = .{};
        try self.mEngineContext.mEditorWorld.Init(self.mEngineContext);
        return self;
    }

    /// Init, with the asset manager and a stand-in font. The real fonts need the GPU, so the font is an asset whose load
    /// has failed, which hands back the default font, filled in here by hand: every letter 0.6 wide and 0.7 tall
    fn InitWithFont() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //file paths go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        //no Setup: its default assets need the GPU
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);

        const asset_manager = &engine_context.mAssetManager;
        const font = &asset_manager._internal.DefaultTextAsset;
        for (&font.mGlyphs) |*glyph| glyph.* = .{
            .mPlaneMin = .{ .x = 0, .y = 0.7 },
            .mPlaneMax = .{ .x = 0.6, .y = 0 },
            .mAdvance = 0.6,
            .mKernings = .init(engine_context.Keep()),
        };
        font.mHasGlyphs = true;
        font.mLineHeight = 1.2;
        font.mAscender = 0.9;
        font.mDescender = -0.2;

        //a font file that is there, as making a handle opens it, marked as failed so it is never read
        const handle = try asset_manager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = EngineFiles.DEFAULT_FONT, .path_type = .Eng } });
        try asset_manager.MarkLoadFailed(engine_context, @import("../../ECSComponents/AComponents.zig").TextAsset, handle.mID);
        self.mFont = handle;
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        //after the world: its texts let go of the font as they go
        if (self.mFont != null) {
            const keep_allocator = engine_context.Keep();
            const asset_manager = &engine_context.mAssetManager;
            for (&asset_manager._internal.DefaultTextAsset.mGlyphs) |*glyph| glyph.mKernings.deinit();
            //the asset manager, minus the default assets Setup never made and the working directory it does not own
            asset_manager.mECSManager.Deinit(engine_context);
            asset_manager.mUUIDToWorldID.deinit(keep_allocator);
            asset_manager.mEventManager.Deinit(keep_allocator);
            asset_manager.mCWDPath.deinit(keep_allocator);
        }
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// An overlay scene that has already been drawn on a 1920 x 1080 screen at one canvas unit per pixel
    fn DrawnOverlay(self: *TestWorld) !Scene {
        const engine_context = self.mEngineContext;
        const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        scene.GetComponentMut(SceneComponent).?.mLayoutArea = .{ .x = 1920, .y = 1080 };
        return scene;
    }

    fn Update(self: *TestWorld) !void {
        try self.mEngineContext.mSystems.RunSystem(LayoutSystem, self.mEngineContext, .{&self.mEngineContext.mEditorWorld});
    }

    /// EditorProgram.OnUpdate's end of frame for the editor world, where queued removals and deletes happen
    fn EndFrame(self: *TestWorld) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mEditorWorld;
        var callback_list: std.DoublyLinkedList = .{};
        try world.ProcessEvents(SEventData, .EndOfFrame, engine_context, &callback_list);
        try world.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
        try world.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);
    }
};

/// An entity in `scene`, under `parent` if there is one
fn New(engine_context: *EngineContext, scene: Scene, parent: ?Entity) !Entity {
    if (parent) |p| return try p.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    return try scene.CreateEntity(engine_context, Entity.DefaultConfig);
}

/// How an Element arranges its children: a column unless it says otherwise
const Container = struct {
    mDirection: Layout.Direction = .Column,
    mPadding: Layout.Padding = .{},
    mGap: f32 = 0,
    mMainAlign: Layout.MainAlign = .Start,
    mCrossAlign: Layout.CrossAlign = .Start,
    mColumns: Layout.Columns = .Auto,
};

/// A layout element with a quad for a background
fn Element(engine_context: *EngineContext, scene: Scene, parent: ?Entity, item: LayoutComponent, container: ?Container) !Entity {
    const entity = try New(engine_context, scene, parent);
    var layout = item;
    if (container) |settings| {
        layout.mArrange = .Of(settings.mDirection);
        layout.mPadding = settings.mPadding;
        layout.mGap = settings.mGap;
        layout.mMainAlign = settings.mMainAlign;
        layout.mCrossAlign = settings.mCrossAlign;
        layout.mColumns = settings.mColumns;
    }
    _ = try entity.AddComponent(engine_context, layout);
    _ = try entity.AddComponent(engine_context, ShapeComponent{});
    return entity;
}

fn Fixed(x: f32, y: f32) LayoutComponent {
    return .{ .mWidth = .{ .Fixed = x }, .mHeight = .{ .Fixed = y } };
}

fn ExpectXY(expected_x: f32, expected_y: f32, entity: Entity) !void {
    const translation = entity.GetComponent(TransformComponent).?.GetTranslation();
    try std.testing.expectApproxEqAbs(expected_x, translation.x, eps);
    try std.testing.expectApproxEqAbs(expected_y, translation.y, eps);
}

fn ExpectQuad(expected_x: f32, expected_y: f32, entity: Entity) !void {
    const size = entity.GetComponent(ShapeComponent).?.GetQuad().?.Size;
    try std.testing.expectApproxEqAbs(expected_x, size.x, eps);
    try std.testing.expectApproxEqAbs(expected_y, size.y, eps);
}

/// Pong's menu from the layout tests, as entities, plus a sparkle placed by hand
const PongMenu = struct {
    mMenu: Entity,
    mTitle: Entity,
    mPlay: Entity,
    mPlayLabel: Entity,
    mQuit: Entity,
    mSparkle: Entity,

    fn Build(engine_context: *EngineContext, scene: Scene) !PongMenu {
        const menu = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, .{
            .mDirection = .Column,
            .mPadding = .All(40),
            .mGap = 20,
            .mCrossAlign = .Center,
        });
        const button_item = LayoutComponent{ .mWidth = .{ .Fixed = 300 } };
        const button_layout = Container{ .mDirection = .Row, .mPadding = .All(12), .mMainAlign = .Center, .mCrossAlign = .Center };

        const title = try Element(engine_context, scene, menu, Fixed(200, 80), null);
        const play = try Element(engine_context, scene, menu, button_item, button_layout);
        const play_label = try Element(engine_context, scene, play, Fixed(60, 32), null);
        const quit = try Element(engine_context, scene, menu, button_item, button_layout);
        _ = try Element(engine_context, scene, quit, Fixed(60, 32), null);

        //no layout components: layout leaves it alone
        const sparkle = try New(engine_context, scene, menu);
        _ = try sparkle.AddComponent(engine_context, ShapeComponent.MakeQuad(.{ .Size = .{ .x = 7, .y = 7 } }));
        try sparkle.SetTranslation(engine_context, .{ .x = 150, .y = 100, .z = 3 });

        return .{ .mMenu = menu, .mTitle = title, .mPlay = play, .mPlayLabel = play_label, .mQuit = quit, .mSparkle = sparkle };
    }
};

test "a dirty tree is laid out: positions, backgrounds and computed sizes, from one tag anywhere in it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const ui = try PongMenu.Build(engine_context, try world.DrawnOverlay());
    //deep inside the tree, and the whole tree is done
    try ui.mPlayLabel.MarkLayoutDirty(engine_context);
    try world.Update();

    try ExpectXY(0, 0, ui.mMenu);
    try ExpectXY(0, 76, ui.mTitle);
    try ExpectXY(0, -12, ui.mPlay);
    try ExpectXY(0, -88, ui.mQuit);
    try ExpectXY(0, 0, ui.mPlayLabel);

    try ExpectQuad(380, 312, ui.mMenu);
    try ExpectQuad(300, 56, ui.mPlay);
    try ExpectQuad(60, 32, ui.mPlayLabel);
    try std.testing.expectEqual(@as(f32, 380), ui.mMenu.GetComponent(LayoutComponent).?.mComputedSize.x);

    //the sparkle has no layout components, so it stays where it was put, at the size it was given
    const sparkle_translation = ui.mSparkle.GetComponent(TransformComponent).?.GetTranslation();
    try std.testing.expectEqual(Vec3(f32){ .x = 150, .y = 100, .z = 3 }, sparkle_translation);
    try ExpectQuad(7, 7, ui.mSparkle);

    try std.testing.expectEqual(@as(usize, 0), engine_context.mEditorWorld.NumEntitiesWith(LayoutDirtyTag));
}

test "a pivoted quad in a layout keeps its middle in its room, its origin moved instead" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const ui = try PongMenu.Build(engine_context, try world.DrawnOverlay());
    //the 200 x 80 title on its bottom left corner
    ui.mTitle.GetComponentMut(ShapeComponent).?.GetQuadMut().?.Pivot = .{ .x = -1, .y = -1 };
    try ui.mMenu.MarkLayoutDirty(engine_context);
    try world.Update();

    //its middle where it was, (0, 76), so its origin is half its size down and left
    try ExpectXY(-100, 36, ui.mTitle);
    try ExpectXY(0, -12, ui.mPlay);
}

test "layout never moves anything in depth" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const ui = try PongMenu.Build(engine_context, try world.DrawnOverlay());
    try ui.mTitle.SetTranslation(engine_context, .{ .x = 999, .y = 999, .z = 0.5 });
    try ui.mMenu.MarkLayoutDirty(engine_context);
    try world.Update();

    try ExpectXY(0, 76, ui.mTitle);
    try std.testing.expectEqual(@as(f32, 0.5), ui.mTitle.GetComponent(TransformComponent).?.GetTranslation().z);
}

test "laying out a tree that hasn't changed doesn't dirty any transforms" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const ui = try PongMenu.Build(engine_context, try world.DrawnOverlay());
    try ui.mMenu.MarkLayoutDirty(engine_context);
    try world.Update();
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mEditorWorld});
    try std.testing.expectEqual(@as(usize, 0), engine_context.mEditorWorld.NumEntitiesWith(TransformDirtyTag));

    try ui.mQuit.MarkLayoutDirty(engine_context);
    try world.Update();
    try std.testing.expectEqual(@as(usize, 0), engine_context.mEditorWorld.NumEntitiesWith(TransformDirtyTag));
}

test "an overlay tree waits until its scene has been drawn" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    //pinned to the top right corner of the screen
    const corner = try Element(engine_context, scene, null, .{
        .mWidth = .{ .Fixed = 100 },
        .mHeight = .{ .Fixed = 50 },
        .mPlacement = .{ .Anchored = .{ .Anchor = .{ .x = 1, .y = 1 }, .Pivot = .{ .x = 1, .y = 1 } } },
    }, null);
    try corner.MarkLayoutDirty(engine_context);

    //no screen to fit into yet: nothing moves, and it stays dirty
    try world.Update();
    try ExpectXY(0, 0, corner);
    try std.testing.expect(corner.HasComponent(LayoutDirtyTag));

    scene.GetComponentMut(SceneComponent).?.mLayoutArea = .{ .x = 1000, .y = 600 };
    try world.Update();
    try ExpectXY(450, 275, corner);
    try std.testing.expect(!corner.HasComponent(LayoutDirtyTag));
}

test "a panel in the world is sized by layout but stays where it was put" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const panel = try Element(engine_context, scene, null, Fixed(400, 300), .{ .mPadding = .All(10) });
    try panel.SetTranslation(engine_context, .{ .x = 5, .y = 6, .z = 7 });
    const child = try Element(engine_context, scene, panel, Fixed(50, 20), null);
    try panel.MarkLayoutDirty(engine_context);
    try world.Update();

    try std.testing.expectEqual(Vec3(f32){ .x = 5, .y = 6, .z = 7 }, panel.GetComponent(TransformComponent).?.GetTranslation());
    try ExpectQuad(400, 300, panel);
    //at the top left of the inside, relative to the panel
    try ExpectXY(-165, 130, child);
}

test "a container at its defaults fits its children, and one under a hand-placed entity is a tree of its own" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    //a column with only its gap set, and a hand-placed entity in it
    const column = try New(engine_context, scene, null);
    _ = try column.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column, .mGap = 10 });
    _ = try column.AddComponent(engine_context, ShapeComponent{});
    _ = try Element(engine_context, scene, column, Fixed(40, 20), null);
    const holder = try New(engine_context, scene, column);
    try holder.SetTranslation(engine_context, .{ .x = 500, .y = 500, .z = 0 });
    //a row under the hand-placed holder: it isn't in the column's tree, it's the root of its own
    const row = try Element(engine_context, scene, holder, .{}, .{ .mDirection = .Row, .mGap = 5 });
    const a = try Element(engine_context, scene, row, Fixed(10, 10), null);
    const b = try Element(engine_context, scene, row, Fixed(10, 10), null);

    //adding the components tagged both trees
    try world.Update();
    //the holder takes no room in the column, which fits the one child it lays out
    try ExpectQuad(40, 20, column);
    try ExpectXY(500, 500, holder);
    try ExpectQuad(25, 10, row);
    try ExpectXY(-7.5, 0, a);
    try ExpectXY(7.5, 0, b);

    //a change in the row's tree lays out only the row's tree: the column's background, scribbled on, stays scribbled
    column.GetComponentMut(ShapeComponent).?.GetQuadMut().?.Size = .{ .x = 1, .y = 1 };
    row.GetComponentMut(LayoutComponent).?.mGap = 15;
    try b.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectQuad(35, 10, row);
    try ExpectQuad(1, 1, column);
}

test "an entity that is no longer in any layout just loses its tag" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const plain = try New(engine_context, scene, null);
    try plain.SetTranslation(engine_context, .{ .x = 3, .y = 4, .z = 0 });
    try plain.MarkLayoutDirty(engine_context);
    try world.Update();

    try std.testing.expect(!plain.HasComponent(LayoutDirtyTag));
    try ExpectXY(3, 4, plain);
}

test "Entity.SetText changes the text and marks it for layout, but not when it says that already" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const score = try New(engine_context, scene, null);
    _ = try score.AddComponent(engine_context, TextComponent{});
    try score.SetText(engine_context, "12");
    try std.testing.expectEqualStrings("12", score.GetComponent(TextComponent).?.mText.items);
    try std.testing.expect(score.HasComponent(LayoutDirtyTag));

    //laid out, then given the same text: nothing to lay out again
    try world.Update();
    try std.testing.expect(!score.HasComponent(LayoutDirtyTag));
    try score.SetText(engine_context, "12");
    try std.testing.expect(!score.HasComponent(LayoutDirtyTag));
    try score.SetText(engine_context, "13");
    try std.testing.expect(score.HasComponent(LayoutDirtyTag));

    //no text on it: nothing happens
    const plain = try New(engine_context, scene, null);
    try plain.SetText(engine_context, "nothing");
    try std.testing.expect(!plain.HasComponent(LayoutDirtyTag));
}

//---------------------------the screen an overlay fits---------------------------

const CameraView = @import("../../Renderer/Renderer.zig").CameraView;
const ShapeGeometry = @import("../../Renderer/ShapeGeometry.zig");
const OverlayCanvas = @import("../../Math/OverlayCanvas.zig");

/// A view drawing into a width x height target
fn ViewOf(width: f32, height: f32, display_scale: f32) CameraView {
    return .{
        .Pose = .{ .Position = .{ .x = 0, .y = 0, .z = 0 }, .Rotation = .{ .w = 1, .x = 0, .y = 0, .z = 0 } },
        .TanHalfFov = 0.57735,
        .TargetWidth = width,
        .TargetHeight = height,
        .FarDistance = 1000,
        .DisplayScale = display_scale,
    };
}

test "drawing an overlay records its screen, and only a changed screen lays it out again" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const game_world = &engine_context.mEditorWorld;

    game_world.mOverlayScaleMode = .ScaleWithScreen;
    const scene = try game_world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    //pinned to the top right corner, with a child that doesn't need its own tag
    const corner = try Element(engine_context, scene, null, .{
        .mWidth = .{ .Fixed = 100 },
        .mHeight = .{ .Fixed = 50 },
        .mPlacement = .{ .Anchored = .{ .Anchor = .{ .x = 1, .y = 1 }, .Pivot = .{ .x = 1, .y = 1 } } },
    }, .{});
    const inside = try Element(engine_context, scene, corner, Fixed(10, 10), null);
    const scenes = [_]Scene.Type{scene.mID};
    //adding their components asked for a layout; start from nothing asked for, to see what drawing asks for
    try corner.ClearLayoutDirty(engine_context);
    try inside.ClearLayoutDirty(engine_context);

    //scale with screen is 1080 units tall whatever the height, so a 1080p view is one unit per pixel
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, ViewOf(1920, 1080, 1) });
    try std.testing.expect(corner.HasComponent(LayoutDirtyTag));
    try std.testing.expect(!inside.HasComponent(LayoutDirtyTag));
    try world.Update();
    try ExpectXY(910, 515, corner);

    //the same shape at 720p is the same canvas, so nothing to redo
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, ViewOf(1280, 720, 1) });
    try std.testing.expect(!corner.HasComponent(LayoutDirtyTag));

    //narrower is a different canvas: the corner follows the new right edge
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, ViewOf(1000, 1080, 1) });
    try std.testing.expect(corner.HasComponent(LayoutDirtyTag));
    try world.Update();
    try ExpectXY(450, 515, corner);
}

test "a view standing in for the game's screen lays the HUD out for the game's screen, not its own shape" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const game_world = &engine_context.mEditorWorld;

    game_world.mOverlayScaleMode = .ScaleWithScreen;
    const scene = try game_world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const corner = try Element(engine_context, scene, null, .{
        .mWidth = .{ .Fixed = 100 },
        .mHeight = .{ .Fixed = 50 },
        .mPlacement = .{ .Anchored = .{ .Anchor = .{ .x = 1, .y = 1 }, .Pivot = .{ .x = 1, .y = 1 } } },
    }, .{});
    const scenes = [_]Scene.Type{scene.mID};

    //the editor camera's view, a tall panel, with a 16:9 screen in it: the same 1920 by 1080 the game's window has
    var tall = ViewOf(800, 1200, 1);
    tall.Screen = CameraView.ScreenIn(16.0 / 9.0, 800, 1200);
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, tall });
    try world.Update();
    try ExpectXY(910, 515, corner);

    //drawn the same: the screen's 1080 canvas units tall cover its 450 pixels of the panel's 1200, at the canvas's
    //distance
    const canvas = ShapeGeometry.WorldCanvas(game_world, tall);
    const panel_height = 2 * OverlayCanvas.CANVAS_DISTANCE * tall.TanHalfFov;
    try std.testing.expectApproxEqAbs(panel_height * 450.0 / 1200.0, canvas.Scale * 1080, eps);

    //and a wide panel's is the same screen
    var wide = ViewOf(3000, 900, 1);
    wide.Screen = CameraView.ScreenIn(16.0 / 9.0, 3000, 900);
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, wide });
    try std.testing.expect(!corner.HasComponent(LayoutDirtyTag));
}

test "a screen a rounding off from the one recorded is the same screen" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const game_world = &engine_context.mEditorWorld;

    game_world.mOverlayScaleMode = .ScaleWithScreen;
    const scene = try game_world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const corner = try Element(engine_context, scene, null, Fixed(10, 10), .{});
    const scenes = [_]Scene.Type{scene.mID};

    //the play preview's 1001 by 563, and the editor camera's frame of that shape in a bigger panel
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, ViewOf(1001, 563, 1) });
    try world.Update();
    var editor_view = ViewOf(1700, 1100, 1);
    editor_view.Screen = CameraView.ScreenIn(1001.0 / 563.0, 1700, 1100);
    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ game_world, &scenes, editor_view });
    try std.testing.expect(!corner.HasComponent(LayoutDirtyTag));
}

test "a constant pixel size world's overlays fit its size in pixels over the display scale, every one the same" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    engine_context.mEditorWorld.mOverlayScaleMode = .ConstantPixelSize;
    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const other = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const scenes = [_]Scene.Type{ scene.mID, other.mID };

    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ &engine_context.mEditorWorld, &scenes, ViewOf(1600, 900, 2) });
    for ([_]Scene{ scene, other }) |overlay| {
        const area = overlay.GetComponent(SceneComponent).?.mLayoutArea.?;
        try std.testing.expectApproxEqAbs(@as(f32, 800), area.x, eps);
        try std.testing.expectApproxEqAbs(@as(f32, 450), area.y, eps);
    }
}

test "a game scene among the overlays records nothing" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const level = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const scenes = [_]Scene.Type{level.mID};

    try engine_context.mSystems.RunSystem(LayoutSystem.RecordViewArea, engine_context, .{ &engine_context.mEditorWorld, &scenes, ViewOf(1600, 900, 1) });
    try std.testing.expect(level.GetComponent(SceneComponent).?.mLayoutArea == null);
}

//------------------------------what asks for a layout------------------------------

/// A column of three 10 tall children with gaps of 10, laid out once so nothing is left asking
const Stack = struct {
    mColumn: Entity,
    mA: Entity,
    mB: Entity,
    mC: Entity,

    fn Build(world: *TestWorld, scene: Scene) !Stack {
        const engine_context = world.mEngineContext;
        const column = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, .{ .mGap = 10 });
        const stack = Stack{
            .mColumn = column,
            .mA = try Element(engine_context, scene, column, Fixed(10, 10), null),
            .mB = try Element(engine_context, scene, column, Fixed(10, 10), null),
            .mC = try Element(engine_context, scene, column, Fixed(10, 10), null),
        };
        try world.Update();
        try std.testing.expectEqual(@as(usize, 0), engine_context.mEditorWorld.NumEntitiesWith(LayoutDirtyTag));
        return stack;
    }
};

test "adding an element to a container lays its tree out" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();
    const stack = try Stack.Build(world, scene);

    //no tag by hand: adding the component is what asks
    _ = try Element(engine_context, scene, stack.mColumn, Fixed(10, 10), null);
    try world.Update();

    try ExpectQuad(10, 70, stack.mColumn);
    try ExpectXY(0, 30, stack.mA);
}

test "a duplicate in a layout asks for its tree to be laid out" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const stack = try Stack.Build(world, try world.DrawnOverlay());

    const copy = try stack.mB.Duplicate(engine_context);
    try std.testing.expect(copy.HasComponent(LayoutDirtyTag));
}

test "removing an element's item closes its gap in the same frame's layout pass" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const stack = try Stack.Build(world, try world.DrawnOverlay());

    //it comes off right away, and asks for the column to be laid out without it
    try stack.mB.RemoveComponent(engine_context, LayoutComponent);
    try std.testing.expect(stack.mColumn.HasComponent(LayoutDirtyTag));
    try world.Update();
    try ExpectQuad(10, 30, stack.mColumn);
    try ExpectXY(0, -10, stack.mC);
}

test "deleting an element closes its gap" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const stack = try Stack.Build(world, try world.DrawnOverlay());

    try stack.mA.Delete(engine_context);
    try world.EndFrame();
    try world.Update();

    try ExpectQuad(10, 30, stack.mColumn);
    try ExpectXY(0, 10, stack.mB);
    try ExpectXY(0, -10, stack.mC);
}

test "a container that stops being one leaves its children as trees of their own" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const stack = try Stack.Build(world, try world.DrawnOverlay());

    //by its setting, the way the Components panel edits it
    stack.mColumn.GetComponentMut(LayoutComponent).?.mArrange = .None;
    _ = try Inspector.AfterEditFor(Entity, LayoutComponent)(engine_context, Inspector.ObjectRef.Of(stack.mColumn));
    for ([_]Entity{ stack.mA, stack.mB, stack.mC }) |child| {
        try std.testing.expect(child.HasComponent(LayoutDirtyTag));
    }

    //each a root now: sized, and left where it was
    try world.Update();
    try ExpectXY(0, 20, stack.mA);
    try std.testing.expectEqual(@as(usize, 0), engine_context.mEditorWorld.NumEntitiesWith(LayoutDirtyTag));

    //or by its component going
    const other = try Stack.Build(world, stack.mColumn.GetComponent(EntityComponents.EntitySceneComponent).?.mScene);
    try other.mColumn.RemoveComponent(engine_context, LayoutComponent);
    try world.EndFrame();
    for ([_]Entity{ other.mA, other.mB, other.mC }) |child| {
        try std.testing.expect(child.HasComponent(LayoutDirtyTag));
    }
    try world.Update();
    try ExpectXY(0, 20, other.mA);
}

test "a translation set by hand on something layout places is put back, keeping its depth" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const stack = try Stack.Build(world, try world.DrawnOverlay());

    try stack.mB.SetTranslation(engine_context, .{ .x = 300, .y = 300, .z = 0.7 });
    try std.testing.expect(stack.mB.HasComponent(LayoutDirtyTag));
    try world.Update();

    try ExpectXY(0, 0, stack.mB);
    try std.testing.expectEqual(@as(f32, 0.7), stack.mB.GetComponent(TransformComponent).?.GetTranslation().z);
    //and putting it back isn't taken for another hand-set translation
    try std.testing.expectEqual(@as(usize, 0), engine_context.mEditorWorld.NumEntitiesWith(LayoutDirtyTag));
}

test "moving something pinned moves it from its pin, by the amount moved, and it keeps that when the screen changes" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    var item = Fixed(100, 50);
    item.mPlacement = .{ .Anchored = .{ .Anchor = .{ .x = 1, .y = 1 }, .Pivot = .{ .x = 1, .y = 1 } } };
    const score = try Element(engine_context, scene, null, item, null);
    try world.Update();
    try ExpectXY(960 - 50, 540 - 25, score);

    try std.testing.expectEqual(Vec2(f32){ .x = 0, .y = 0 }, LayoutSystem.PinOffset(score).?);
    try LayoutSystem.MovePinned(score, engine_context, .{ .x = -30, .y = -20 }, 0.7);
    try world.Update();
    try ExpectXY(960 - 50 - 30, 540 - 25 - 20, score);
    try std.testing.expectEqual(@as(f32, 0.7), score.GetComponent(TransformComponent).?.GetTranslation().z);

    //as far from its corner on another screen
    scene.GetComponentMut(SceneComponent).?.mLayoutArea = .{ .x = 1000, .y = 1080 };
    try LayoutSystem.MarkSceneDirty(scene, engine_context);
    try world.Update();
    try ExpectXY(500 - 50 - 30, 540 - 25 - 20, score);
}

test "only what layout pins has an offset to move: not a stacked child, a root nothing pins, or one with no layout" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();
    const stack = try Stack.Build(world, scene);
    const pinned_child = try Element(engine_context, scene, stack.mColumn, .{ .mPlacement = .{ .Anchored = .{} } }, null);
    const free_root = try Element(engine_context, scene, null, Fixed(10, 10), .{});
    const plain = try New(engine_context, scene, null);

    try std.testing.expect(LayoutSystem.PinOffset(pinned_child) != null);
    try std.testing.expect(LayoutSystem.PinOffset(stack.mA) == null);
    try std.testing.expect(LayoutSystem.PinOffset(free_root) == null);
    try std.testing.expect(LayoutSystem.PinOffset(plain) == null);

    //a panel in the world is placed by its own transform, pinned or not
    const game = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const in_world = try Element(engine_context, game, null, .{ .mPlacement = .{ .Anchored = .{} } }, null);
    try std.testing.expect(LayoutSystem.PinOffset(in_world) == null);
}

test "a translation set by hand on something layout doesn't place stays" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    //placed by hand, and a root nothing anchors
    const plain = try New(engine_context, scene, null);
    const free_root = try Element(engine_context, scene, null, Fixed(10, 10), .{});
    try world.Update();

    try plain.SetTranslation(engine_context, .{ .x = 1, .y = 2, .z = 3 });
    try free_root.SetTranslation(engine_context, .{ .x = 4, .y = 5, .z = 6 });
    try std.testing.expect(!plain.HasComponent(LayoutDirtyTag));
    try std.testing.expect(!free_root.HasComponent(LayoutDirtyTag));
}

test "a collapsed element and everything under it are hidden, and shown again when expanded" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const column = try Element(engine_context, scene, null, .{}, .{});
    const shown = try Element(engine_context, scene, column, Fixed(10, 10), null);
    //a tree node: a header, and its contents folded away under it
    const node = try Element(engine_context, scene, column, .{ .mCollapsed = true }, .{});
    const by_hand = try New(engine_context, scene, node);
    const inner = try Element(engine_context, scene, node, .{ .mCollapsed = true }, .{});
    const inner_child = try Element(engine_context, scene, inner, Fixed(10, 10), null);
    try world.Update();

    try std.testing.expect(!shown.HasComponent(LayoutHiddenTag));
    for ([_]Entity{ node, by_hand, inner, inner_child }) |entity| {
        try std.testing.expect(entity.HasComponent(LayoutHiddenTag));
    }

    //expanding the outer one shows it, but the inner one is still collapsed itself
    node.GetComponentMut(LayoutComponent).?.mCollapsed = false;
    try node.MarkLayoutDirty(engine_context);
    try world.Update();
    try std.testing.expect(!node.HasComponent(LayoutHiddenTag));
    try std.testing.expect(!by_hand.HasComponent(LayoutHiddenTag));
    try std.testing.expect(inner.HasComponent(LayoutHiddenTag));
    try std.testing.expect(inner_child.HasComponent(LayoutHiddenTag));
}

//------------------------------leaving out what is folded------------------------------

/// A computed size layout never gives: still there after a pass means that pass didn't lay its element out
const UNTOUCHED = Vec2(f32){ .x = -7, .y = -7 };

fn Untouched(entity: Entity) void {
    entity.GetComponentMut(LayoutComponent).?.mComputedSize = UNTOUCHED;
}

fn ExpectUntouched(entity: Entity, untouched: bool) !void {
    const size = entity.GetComponent(LayoutComponent).?.mComputedSize;
    try std.testing.expectEqual(untouched, size.x == UNTOUCHED.x and size.y == UNTOUCHED.y);
}

test "a change under something collapsed lays nothing out, and what is added there is hidden as it comes" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const column = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, .{});
    const shown = try Element(engine_context, scene, column, Fixed(10, 10), null);
    const node = try Element(engine_context, scene, column, .{ .mCollapsed = true }, .{});
    const folded = try Element(engine_context, scene, node, Fixed(10, 10), null);
    try world.Update();
    Untouched(column);
    Untouched(shown);

    folded.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = 30 };
    try folded.MarkLayoutDirty(engine_context);
    const added = try Element(engine_context, scene, node, Fixed(20, 20), .{});
    const added_child = try Element(engine_context, scene, added, Fixed(5, 5), null);
    try world.Update();
    try ExpectUntouched(column, true);
    try ExpectUntouched(shown, true);
    for ([_]Entity{ folded, added, added_child }) |entity| {
        try std.testing.expect(entity.HasComponent(LayoutHiddenTag));
        try std.testing.expect(!entity.HasComponent(LayoutDirtyTag));
    }

    //unfolding lays it all out, with the change made while it was folded
    node.GetComponentMut(LayoutComponent).?.mCollapsed = false;
    try node.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectUntouched(column, false);
    try ExpectQuad(30, 10, folded);
    try ExpectQuad(20, 20, added);
    for ([_]Entity{ node, folded, added, added_child }) |entity| try std.testing.expect(!entity.HasComponent(LayoutHiddenTag));
}

/// Whether something from `entity` up is collapsed: what layout hides
fn UnderCollapsed(entity: Entity) bool {
    var current: ?Entity = entity;
    while (current) |e| {
        if (e.GetComponent(LayoutComponent)) |item| {
            if (item.mCollapsed) return true;
        }
        const child_component = e.GetComponent(EntityChildComponent) orelse break;
        current = Entity{ .mID = child_component.mParent, .mManager = e.mManager };
    }
    return false;
}

const Snapshot = struct { Translation: Vec3(f32), Quad: Vec2(f32), Computed: Vec2(f32) };

fn Snap(entity: Entity) Snapshot {
    return .{
        .Translation = entity.GetComponent(TransformComponent).?.GetTranslation(),
        .Quad = entity.GetComponent(ShapeComponent).?.GetQuad().?.Size,
        .Computed = entity.GetComponent(LayoutComponent).?.mComputedSize,
    };
}

fn RandomSizing(random: std.Random) Layout.Sizing {
    return switch (random.uintLessThan(u8, 4)) {
        0 => .{ .Fixed = @floatFromInt(random.intRangeAtMost(u8, 5, 60)) },
        1 => .Fit,
        2 => .{ .Fill = @floatFromInt(random.intRangeAtMost(u8, 1, 3)) },
        else => .{ .Percent = @as(f32, @floatFromInt(random.intRangeAtMost(u8, 1, 10))) / 10 },
    };
}

/// A random element under `parent`, and at random a subtree under it while `depth` lasts
fn RandomElement(random: std.Random, engine_context: *EngineContext, scene: Scene, parent: Entity, depth: u32, all: *std.ArrayList(Entity)) !void {
    var item = LayoutComponent{ .mWidth = RandomSizing(random), .mHeight = RandomSizing(random) };
    if (random.uintLessThan(u8, 7) == 0) item.mPlacement = .{ .Anchored = .{ .Anchor = .{ .x = 1, .y = -1 }, .Pivot = .{ .x = 1, .y = -1 } } };
    if (random.uintLessThan(u8, 6) == 0) item.mCollapsed = true;
    const container: ?Container = if (depth > 0 and random.boolean()) .{
        .mDirection = random.enumValue(Layout.Direction),
        .mPadding = .All(@floatFromInt(random.uintLessThan(u8, 6))),
        .mGap = @floatFromInt(random.uintLessThan(u8, 5)),
        .mMainAlign = random.enumValue(Layout.MainAlign),
        .mCrossAlign = random.enumValue(Layout.CrossAlign),
    } else null;
    const entity = try Element(engine_context, scene, parent, item, container);
    try all.append(std.testing.allocator, entity);
    if (container == null) return;
    if (random.uintLessThan(u8, 4) == 0) {
        _ = try entity.AddComponent(engine_context, UIElementComponent{});
        _ = try UIManager.ElementOf(entity).?.AddComponent(engine_context, ScrollComponent{ .mScroll = random.enumValue(Layout.Scroll) });
    }
    for (0..random.uintLessThan(u8, 4)) |_| try RandomElement(random, engine_context, scene, entity, depth - 1, all);
}

test "changes laid out as they come, folded ones left for later, end where laying out the whole tree puts them" {
    for (1..41) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        const world = try TestWorld.Init();
        defer world.Deinit();
        const engine_context = world.mEngineContext;
        const scene = try world.DrawnOverlay();

        var all: std.ArrayList(Entity) = .empty;
        defer all.deinit(std.testing.allocator);
        const root = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, .{ .mPadding = .All(3) });
        try all.append(std.testing.allocator, root);
        for (0..4) |_| try RandomElement(random, engine_context, scene, root, 3, &all);
        try world.Update();

        for (0..8) |_| {
            for (0..random.intRangeAtMost(u8, 1, 4)) |_| {
                const entity = all.items[random.uintLessThan(usize, all.items.len)];
                const item = entity.GetComponentMut(LayoutComponent).?;
                switch (random.uintLessThan(u8, 4)) {
                    0 => item.mWidth = RandomSizing(random),
                    1 => item.mHeight = .{ .Fixed = @floatFromInt(random.intRangeAtMost(u8, 5, 60)) },
                    2 => item.mCollapsed = !item.mCollapsed,
                    else => {
                        //a new element, if this is a container
                        if (LayoutSystem.IsContainer(entity)) try RandomElement(random, engine_context, scene, entity, 1, &all);
                        continue;
                    },
                }
                try entity.MarkLayoutDirty(engine_context);
            }
            try world.Update();

            const snapshots = try std.testing.allocator.alloc(Snapshot, all.items.len);
            defer std.testing.allocator.free(snapshots);
            for (all.items, snapshots) |entity, *snapshot| {
                snapshot.* = Snap(entity);
                try std.testing.expect(!entity.HasComponent(LayoutDirtyTag));
                try std.testing.expectEqual(UnderCollapsed(entity), entity.HasComponent(LayoutHiddenTag));
            }

            //the whole tree from its top
            try root.MarkLayoutDirty(engine_context);
            try world.Update();
            for (all.items, snapshots) |entity, snapshot| {
                if (entity.HasComponent(LayoutHiddenTag)) continue;
                const now = Snap(entity);
                try std.testing.expectApproxEqAbs(now.Translation.x, snapshot.Translation.x, eps);
                try std.testing.expectApproxEqAbs(now.Translation.y, snapshot.Translation.y, eps);
                try std.testing.expectApproxEqAbs(now.Quad.x, snapshot.Quad.x, eps);
                try std.testing.expectApproxEqAbs(now.Quad.y, snapshot.Quad.y, eps);
                try std.testing.expectApproxEqAbs(now.Computed.x, snapshot.Computed.x, eps);
                try std.testing.expectApproxEqAbs(now.Computed.y, snapshot.Computed.y, eps);
            }
        }
    }
}

//------------------------------measuring text------------------------------

/// A leaf that fits `text` in the world's stand-in font
fn Label(world: *TestWorld, scene: Scene, parent: ?Entity, text: []const u8) !Entity {
    const engine_context = world.mEngineContext;
    const label = try Element(engine_context, scene, parent, .{}, null);
    const font = world.mFont.?;
    //the text lets go of its own reference when it goes
    font.RetainAsset();
    const text_component = try label.AddComponent(engine_context, TextComponent{ .mTextAssetHandle = font, .mFontSize = 10 });
    try text_component.SetText(label.KeepFor(TextComponent), text);
    return label;
}

fn QuadWidth(entity: Entity) f32 {
    return entity.GetComponent(ShapeComponent).?.GetQuad().?.Size.x;
}

test "a text is measured again only when it is tagged itself, not when something else in its tree is" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const column = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, .{});
    const label = try Label(world, scene, column, "ab");
    try world.Update();
    const short_width = QuadWidth(label);
    try std.testing.expect(short_width > 0);

    //changed without tagging the text: the size it was measured at is kept, however often its tree is laid out
    try label.GetComponentMut(TextComponent).?.SetText(label.KeepFor(TextComponent), "abcd");
    try column.MarkLayoutDirty(engine_context);
    try world.Update();
    try std.testing.expectEqual(short_width, QuadWidth(label));

    //tagged as SetText asks: measured again
    try label.MarkLayoutDirty(engine_context);
    try world.Update();
    try std.testing.expect(QuadWidth(label) > short_width);
}

test "text under something collapsed isn't measured, and a change made while folded shows once it unfolds" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const column = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, .{});
    const node = try Element(engine_context, scene, column, .{ .mCollapsed = true }, .{});
    const label = try Label(world, scene, node, "ab");
    try world.Update();
    try std.testing.expect(label.GetComponent(LayoutComponent).?.mMeasuredText == null);

    //unfolded: measured
    node.GetComponentMut(LayoutComponent).?.mCollapsed = false;
    try node.MarkLayoutDirty(engine_context);
    try world.Update();
    const short_width = QuadWidth(label);
    try std.testing.expect(short_width > 0);

    //folded again, and its text changed while folded: the pass clears its tag without measuring it
    node.GetComponentMut(LayoutComponent).?.mCollapsed = true;
    try node.MarkLayoutDirty(engine_context);
    try world.Update();
    try label.GetComponentMut(TextComponent).?.SetText(label.KeepFor(TextComponent), "abcd");
    try label.MarkLayoutDirty(engine_context);
    try world.Update();
    try std.testing.expect(!label.HasComponent(LayoutDirtyTag));

    //unfolding tags only the node, and the label still fits its new text
    node.GetComponentMut(LayoutComponent).?.mCollapsed = false;
    try node.MarkLayoutDirty(engine_context);
    try world.Update();
    try std.testing.expect(QuadWidth(label) > short_width);
}

//------------------------------text sized by its box------------------------------

//the stand-in font's letters are 0.6 wide, and a line is 1.1 tall from ascender to descender, both at font size 1
const LETTER_WIDTH: f32 = 0.6;
const LINE_HEIGHT: f32 = 1.1;

/// A Label of `text` whose letters take their size from its box, sized by `item`
fn FitLabel(world: *TestWorld, scene: Scene, parent: ?Entity, text: []const u8, item: LayoutComponent) !Entity {
    const label = try Label(world, scene, parent, text);
    label.GetComponentMut(TextComponent).?.mSizeBy = .FitHeight;
    label.GetComponentMut(LayoutComponent).?.* = item;
    return label;
}

/// Its text runs `half_width` to each side of where it is
fn ExpectBounds(half_width: f32, entity: Entity) !void {
    const bounds = entity.GetComponent(TextComponent).?.mBounds;
    try std.testing.expectApproxEqAbs(half_width, bounds.x, eps);
    try std.testing.expectApproxEqAbs(half_width, bounds.y, eps);
}

fn ExpectFontSize(expected: f32, entity: Entity) !void {
    try std.testing.expectApproxEqAbs(expected, entity.GetComponent(TextComponent).?.mFontSize, eps);
}

test "a text sized by its box's height is as tall as its share of the screen, and follows the screen" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const score = try FitLabel(world, scene, null, "10", .{ .mHeight = .{ .Percent = 0.1 }, .mPlacement = .{ .Anchored = .{} } });
    try world.Update();
    try ExpectFontSize(108 / LINE_HEIGHT, score);
    //the width fits the letters at that size
    try ExpectQuad(2 * LETTER_WIDTH * 108 / LINE_HEIGHT, 108, score);

    //more letters: wider, never smaller
    try score.GetComponentMut(TextComponent).?.SetText(score.KeepFor(TextComponent), "1000");
    try score.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectFontSize(108 / LINE_HEIGHT, score);
    try ExpectQuad(4 * LETTER_WIDTH * 108 / LINE_HEIGHT, 108, score);

    //two lines share the height
    try score.GetComponentMut(TextComponent).?.SetText(score.KeepFor(TextComponent), "1\n2");
    try score.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectFontSize(108 / (LINE_HEIGHT + 1.2), score);

    //a screen half as tall
    scene.GetComponentMut(SceneComponent).?.mLayoutArea = .{ .x = 960, .y = 540 };
    try LayoutSystem.MarkSceneDirty(scene, engine_context);
    try world.Update();
    try ExpectFontSize(54 / (LINE_HEIGHT + 1.2), score);
}

test "a text sized by its box's height runs past the sides of a narrow box instead of wrapping" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const scene = try world.DrawnOverlay();

    const label = try FitLabel(world, scene, null, "abcdef", Fixed(20, 110));
    try world.Update();
    try ExpectFontSize(100, label);
    try ExpectQuad(20, 110, label);
    const bounds = label.GetComponent(TextComponent).?.mBounds;
    try std.testing.expectApproxEqAbs(6 * LETTER_WIDTH * 100, bounds.x + bounds.y, eps);
}

test "a text sized by its box's height pushes what comes after it along by its width" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const row = try Element(engine_context, scene, null, Fixed(1000, 110), .{ .mDirection = .Row });
    const label = try FitLabel(world, scene, row, "ab", .{ .mHeight = .{ .Fill = 1 } });
    const icon = try Element(engine_context, scene, row, Fixed(10, 10), null);
    try world.Update();
    try ExpectFontSize(100, label);
    try ExpectXY(-500 + 120 + 5, 50, icon);

    //laid out again for something else: nothing moves
    try row.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectFontSize(100, label);
    try ExpectXY(-500 + 120 + 5, 50, icon);
}

test "a text sized by its box's height keeps its font size when it has no box to fill" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    //a height that fits the text
    const overlay = try world.DrawnOverlay();
    const fits = try FitLabel(world, overlay, null, "ab", .{});
    //a share of nothing: a root in the world
    const game = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const in_world = try FitLabel(world, game, null, "ab", .{ .mHeight = .{ .Percent = 0.1 } });
    try world.Update();
    try ExpectFontSize(10, fits);
    try ExpectQuad(12, 11, fits);
    try ExpectFontSize(10, in_world);
}

test "picking Fit Height for a text in a box that fits it keeps the box's height, and the text its size" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const label = try Label(world, scene, null, "ab");
    try world.Update();
    const after_edit = Inspector.AfterEditFor(Entity, TextComponent);
    try std.testing.expect(!try after_edit(engine_context, Inspector.ObjectRef.Of(label)));
    label.GetComponentMut(TextComponent).?.mSizeBy = .FitHeight;
    try std.testing.expect(try after_edit(engine_context, Inspector.ObjectRef.Of(label)));
    try std.testing.expect(label.GetComponent(LayoutComponent).?.mHeight == .Fixed);
    try world.Update();
    try ExpectFontSize(10, label);
    try ExpectQuad(12, 11, label);
}

test "a text with no font is sized in the default font, which it is drawn in" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const label = try Element(engine_context, scene, null, .{ .mPlacement = .{ .Anchored = .{} } }, null);
    const text = try label.AddComponent(engine_context, TextComponent{ .mFontSize = 10 });
    try text.SetText(label.KeepFor(TextComponent), "abcd");
    try world.Update();
    try ExpectQuad(4 * LETTER_WIDTH * 10, LINE_HEIGHT * 10, label);
    try ExpectBounds(4 * LETTER_WIDTH * 10 / 2.0, label);

    //a share of the screen: the bounds follow its width, rather than staying as they were
    label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Percent = 0.5 };
    try label.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectQuad(960, LINE_HEIGHT * 10, label);
    try ExpectBounds(480, label);
}

test "a text with no font is laid out again once the default font has loaded" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    const editor_world = &engine_context.mEditorWorld;
    const scene = try world.DrawnOverlay();
    const no_font = try Element(engine_context, scene, null, .{}, null);
    _ = try no_font.AddComponent(engine_context, TextComponent{});
    try world.Update();
    try std.testing.expect(!no_font.HasComponent(LayoutDirtyTag));

    //a load that ended, but of some other font than the default
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, world.mFont.?.mID, @import("../../ECSComponents/AComponents.zig").LoadEndedComponent{});
    try LayoutSystem.MarkFontsLoaded(engine_context, editor_world);
    try std.testing.expect(!no_font.HasComponent(LayoutDirtyTag));

    asset_manager._internal.DefaultTextHandle = world.mFont.?;
    defer asset_manager._internal.DefaultTextHandle = null;
    try LayoutSystem.MarkFontsLoaded(engine_context, editor_world);
    try std.testing.expect(no_font.HasComponent(LayoutDirtyTag));
}

test "a text is laid out again once its font has loaded, and no other is" {
    const world = try TestWorld.InitWithFont();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();
    const label = try New(engine_context, scene, null);
    world.mFont.?.RetainAsset();
    _ = try label.AddComponent(engine_context, TextComponent{ .mTextAssetHandle = world.mFont.? });
    _ = try label.AddComponent(engine_context, LayoutComponent{});
    const quad = try New(engine_context, scene, null);
    _ = try quad.AddComponent(engine_context, Fixed(10, 10));
    try world.Update();
    try std.testing.expect(!label.HasComponent(LayoutDirtyTag));

    const editor_world = &engine_context.mEditorWorld;
    try LayoutSystem.MarkFontsLoaded(engine_context, editor_world);
    try std.testing.expect(!label.HasComponent(LayoutDirtyTag));
    _ = try engine_context.mAssetManager.mECSManager.AddComponentSync(engine_context, world.mFont.?.mID, @import("../../ECSComponents/AComponents.zig").LoadEndedComponent{});
    try LayoutSystem.MarkFontsLoaded(engine_context, editor_world);
    try std.testing.expect(label.HasComponent(LayoutDirtyTag) and !quad.HasComponent(LayoutDirtyTag));
}

//------------------------------adding layout in the editor------------------------------

const ComponentList = @import("../../EditorPanels/ComponentList.zig");

test "adding layout from the panel keeps a quad the size it is" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    //on a quad it starts fixed at the quad's size, where fitting would shrink it to nothing
    const panel = try New(engine_context, scene, null);
    _ = try panel.AddComponent(engine_context, ShapeComponent.MakeQuad(.{ .Size = .{ .x = 30, .y = 20 } }));
    try ComponentList.AddFromPanel(LayoutComponent, engine_context, panel);
    try world.Update();
    try ExpectQuad(30, 20, panel);

    //with no quad there's nothing to keep, so the defaults it has always had
    const bare = try New(engine_context, scene, null);
    try ComponentList.AddFromPanel(LayoutComponent, engine_context, bare);
    try std.testing.expectEqual(Layout.Sizing.Fit, bare.GetComponent(LayoutComponent).?.mWidth);
}

test "a shape or text added from a panel comes with a surface, so it shows up, and keeps the one it has" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    const shape = try New(engine_context, scene, null);
    try ComponentList.AddFromPanel(ShapeComponent, engine_context, shape);
    try std.testing.expect(shape.HasComponent(SurfaceComponent));

    const text = try New(engine_context, scene, null);
    _ = try text.AddComponent(engine_context, SurfaceComponent{ .mBorderWidth = 3 });
    try ComponentList.AddFromPanel(EntityComponents.TextComponent, engine_context, text);
    try std.testing.expectEqual(@as(f32, 3), text.GetComponent(SurfaceComponent).?.mBorderWidth);
}

test "a child laid out in a panel in the world is gathered for drawing where layout put it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const panel = try New(engine_context, scene, null);
    _ = try panel.AddComponent(engine_context, LayoutComponent{ .mWidth = .{ .Fixed = 200 }, .mHeight = .{ .Fixed = 200 }, .mArrange = .Column });
    const child = try New(engine_context, scene, panel);
    _ = try child.AddComponent(engine_context, LayoutComponent{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 } });
    _ = try child.AddComponent(engine_context, ShapeComponent{});
    _ = try child.AddComponent(engine_context, SurfaceComponent{});

    try world.Update();
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mEditorWorld});

    //the panel has no quad, so the child is all there is to draw: filling the panel, at its middle
    const shapes = try ShapeGeometry.GatherViewShapes(engine_context.Scratch(), &engine_context.mEditorWorld, ViewOf(1600, 900, 1), .{ .Overlays = &.{} }, ShapeGeometry.VISUALS_QUERY);
    try std.testing.expectEqual(@as(usize, 1), shapes.Shapes.items.len);
    try std.testing.expectEqual(child.mID, shapes.Shapes.items[0].Entity.mID);
    const box = ShapeGeometry.QuadBox(child.GetComponent(TransformComponent).?, child.GetComponent(ShapeComponent).?.GetQuad().?.*, 0, null);
    try std.testing.expectEqual(Vec3(f32){ .x = 0, .y = 0, .z = 0 }, box.Center);
    try std.testing.expectApproxEqAbs(@as(f32, 100), box.HalfExtents.x, eps);
    try std.testing.expectApproxEqAbs(@as(f32, 100), box.HalfExtents.y, eps);
}

test "a grid of entities: the content browser's icons wrapping in a panel" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try world.DrawnOverlay();

    //a 200 wide panel, with 60 x 70 icons 10 apart: three fit across
    const panel = try Element(engine_context, scene, null, .{ .mWidth = .{ .Fixed = 200 } }, .{ .mDirection = .Grid, .mGap = 10 });
    var icons: [4]Entity = undefined;
    for (&icons) |*icon| icon.* = try Element(engine_context, scene, panel, Fixed(60, 70), null);

    try world.Update();
    try ExpectQuad(200, 150, panel);
    try ExpectXY(-70, 40, icons[0]);
    try ExpectXY(70, 40, icons[2]);
    try ExpectXY(-70, -40, icons[3]);

    //a set count of two
    panel.GetComponentMut(LayoutComponent).?.mColumns = .{ .Count = 2 };
    try panel.MarkLayoutDirty(engine_context);
    try world.Update();
    try ExpectXY(-70, -40, icons[2]);
}
