//! The UV editor window (EditorPanels/UVEditorPanel.zig), the first user of the rectangle picker (RectPickerTests): the
//! line saying why there is nothing to show, a surface with no texture shown as the default one, the texture shown
//! with its outline and pixel rows following the surface's UVs, a left drag on it or pixels typed in writing them with a
//! flip kept, and the Components
//! panel's Edit UVs under every entity's surface sending the window's open event. The texture is never loaded, since
//! there is no GPU: the tests hand the window its size (UVEditorPanel.Show). Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UVEditorPanel = @import("../../EditorPanels/UVEditorPanel.zig");
const ComponentsPanel = @import("../../EditorPanels/ComponentsPanel.zig");
const UIManager = @import("../../UI/UIManager.zig");
const UIEvent = @import("../../Events/UIEventData.zig").EventT;
const EventResult = @import("../../Events/EventManager.zig").EventResult;
const MouseCodes = @import("../../Inputs/InputEnums.zig").MouseCodes;
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const SurfaceComponent = EntityComponents.SurfaceComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const TextComponent = EntityComponents.TextComponent;
const TransformComponent = EntityComponents.TransformComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const AttribComponent = EntityComponents.AttribComponent;
const RectPickerComponent = @import("../../ECSComponents/UIComponents.zig").RectPickerComponent;
const NumberFieldComponent = @import("../../ECSComponents/UIComponents.zig").NumberFieldComponent;

const WHITE = "src/Imaginengion/EngineAssets/textures/White.png";
/// The size the tests say the texture is, and the size it is drawn at in the window: 64 x 32 fit into 480 x 400
const TEXTURE_SIZE = Vec2(f32){ .x = 64, .y = 32 };
const IMAGE_SIZE = Vec2(f32){ .x = 480, .y = 240 };

const TestWorld = struct {
    mEngineContext: *EngineContext,
    /// where the windows are built: a game layer scene, so a press's spot is on the image with no view to put it
    /// through (PointerSystem.LocalPoint)
    mUIScene: Scene = undefined,
    mLevel: Scene = undefined,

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
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        self.mUIScene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mLevel = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        engine_context.mEditorEventManager.Deinit(keep_allocator);
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// An entity in the level named `name` with a surface painted with the white texture, which is never loaded
    fn Textured(self: *TestWorld, name: []const u8) !Entity {
        const engine_context = self.mEngineContext;
        const entity = try self.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
        try entity.SetName(engine_context, name);
        const texture = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = WHITE, .path_type = .Eng } });
        _ = try entity.AddComponent(engine_context, SurfaceComponent{ .mTexture = texture });
        return entity;
    }
};

fn TextOf(line: Entity) []const u8 {
    return line.GetComponent(TextComponent).?.mText.items;
}

fn ExpectVec2(expected: Vec2(f32), actual: Vec2(f32)) !void {
    try std.testing.expectApproxEqAbs(expected.x, actual.x, 1e-4);
    try std.testing.expectApproxEqAbs(expected.y, actual.y, 1e-4);
}

/// Where pixel spot `pixel` (from the top left) is on the drawn texture, in the image's own space
fn LocalOf(pixel: Vec2(f32)) Vec2(f32) {
    return .{
        .x = (pixel.x / TEXTURE_SIZE.x - 0.5) * IMAGE_SIZE.x,
        .y = (0.5 - pixel.y / TEXTURE_SIZE.y) * IMAGE_SIZE.y,
    };
}

/// The left button down on the window's texture at pixel spot `from` (from the top left) and dragged to `to`, the way
/// the pointer system sends it to the UI, then the UI's events handed to the panel the way the editor does
fn DragOn(engine_context: *EngineContext, panel: *UVEditorPanel, button: MouseCodes, from: Vec2(f32), to: Vec2(f32)) !void {
    const image = panel.mShown.?.Picker;
    const start = LocalOf(from);
    const moved = LocalOf(to).SubVec(start);
    const total = Vec3(f32){ .x = moved.x, .y = moved.y, .z = 0 };
    const ui = &engine_context.mEditorWorld.mUIManager;
    try ui.OnPointerEvent(engine_context, .{ .mEntity = image, .mEvent = .{ .PointerPressed = .{ .mButton = button, .mPosition = .{ .x = start.x, .y = start.y, .z = 0 }, .mTarget = image } } });
    try ui.OnPointerEvent(engine_context, .{ .mEntity = image, .mEvent = .{ .PointerDrag = .{ .mButton = button, .mDelta = total, .mTotal = total, .mTarget = image } } });
    try ui.OnPointerEvent(engine_context, .{ .mEntity = image, .mEvent = .{ .PointerReleased = .{ .mButton = button, .mPosition = .{ .x = 0, .y = 0, .z = 0 }, .mTarget = image } } });

    const Forward = struct {
        fn OnEvent(listener: *UVEditorPanel, context: *EngineContext, event: *const UIEvent) !EventResult {
            switch (event.*) {
                .Entity => |e| try listener.OnUIEvent(context, e),
                else => {},
            }
            return .Continue;
        }
    };
    var callback = UIManager.EventManagerT.MakeCallback(UVEditorPanel, Forward.OnEvent, panel);
    var callback_list: std.DoublyLinkedList = .{};
    callback_list.append(&callback.mNode);
    try ui.ProcessUIEvents(engine_context, callback_list);
}

/// A pixel row's two numbers, in order
fn RowFields(row: Entity) [2]Entity {
    var fields: [2]Entity = undefined;
    var index: usize = 0;
    var children = row.GetIterator(.Child);
    while (children.next()) |child| {
        if (!child.HasComponent(AttribComponent)) continue;
        fields[index] = child;
        index += 1;
    }
    return fields;
}

/// The corner and size rows' numbers: X, Y, W, H
fn PixelsOf(panel: *const UVEditorPanel) [4]f32 {
    var values: [4]f32 = undefined;
    const rows = [_]Entity{ panel.mShown.?.Corner, panel.mShown.?.Size };
    for (rows, 0..) |row, r| {
        for (RowFields(row), 0..) |field, i| values[r * 2 + i] = field.GetComponent(AttribComponent).?.mData.AsFloat(f32);
    }
    return values;
}

fn ExpectPixels(expected: [4]f32, panel: *const UVEditorPanel) !void {
    const actual = PixelsOf(panel);
    for (expected, actual) |e, a| try std.testing.expectApproxEqAbs(e, a, 1e-4);
}

/// `value` typed into one of a pixel row's numbers (0 X, 1 Y), with the ValueChanged it sends to it and its row
fn TypeInto(engine_context: *EngineContext, panel: *UVEditorPanel, row: Entity, index: usize, value: f32) !void {
    const field = RowFields(row)[index];
    field.GetComponentMut(AttribComponent).?.mData.SetFromFloat(value);
    for ([_]Entity{ field, row }) |to| try panel.OnUIEvent(engine_context, .{ .mEntity = to, .mEvent = .{ .ValueChanged = .{ .mTarget = field } } });
}

/// The outline over the part shown: the picker's only one
fn OutlineOf(panel: *const UVEditorPanel) Entity {
    var outlines = panel.mShown.?.Picker.GetIterator(.Child);
    return outlines.next().?;
}

test "the line says why there is nothing to show" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var panel = try UVEditorPanel.Build(engine_context, world.mUIScene);
    try std.testing.expect(!panel.IsOpen());

    try panel.Open(engine_context, .uninit);
    try std.testing.expect(panel.IsOpen());
    try panel.Update(engine_context);
    try std.testing.expectEqualStrings("Nothing to edit. Open it with a SurfaceComponent's Edit UVs", TextOf(panel.mMessage));

    const entity = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    try panel.Open(engine_context, entity);
    try panel.Update(engine_context);
    try std.testing.expectEqualStrings("The entity has no SurfaceComponent now", TextOf(panel.mMessage));

    //no texture is still the default texture, which the editor reads in at start. The test's engine never did, so
    //here it has no size and can't be shown
    try entity.SetName(engine_context, "Plain");
    const surface = try entity.AddComponent(engine_context, SurfaceComponent{});
    try panel.Update(engine_context);
    try std.testing.expectEqualStrings("Its texture couldn't be loaded", TextOf(panel.mMessage));
    try std.testing.expect(panel.mShown == null);
    //given a size, it is shown, said to be the default one
    try panel.Show(engine_context, surface.mTexture, .{ .x = 64, .y = 64 });
    try std.testing.expectEqualStrings("Plain: no texture, so the default one, 64 x 64 pixels", TextOf(panel.mMessage));
    try panel.Update(engine_context);
    try ExpectPixels(.{ 0, 0, 64, 64 }, &panel);
}

test "the texture is shown with an outline on the part shown, and a left drag on it writes the UVs, keeping a flip" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var panel = try UVEditorPanel.Build(engine_context, world.mUIScene);
    const entity = try world.Textured("Hero");
    const surface = entity.GetComponentMut(SurfaceComponent).?;

    try panel.Open(engine_context, entity);
    try panel.Show(engine_context, surface.mTexture, TEXTURE_SIZE);
    try panel.Update(engine_context);
    try std.testing.expectEqualStrings("Hero: White.png, 64 x 32 pixels", TextOf(panel.mMessage));
    try ExpectVec2(IMAGE_SIZE, UIManager.GetUIComponent(panel.mShown.?.Picker, RectPickerComponent).?.mImageSize);
    //the whole texture, to start with
    try ExpectVec2(IMAGE_SIZE, OutlineOf(&panel).GetComponent(ShapeComponent).?.GetQuad().?.Size);
    try ExpectPixels(.{ 0, 0, 64, 32 }, &panel);

    //from pixel (3, 30) to pixel (10, 26): 26 down from the top of a 32 tall texture is 6 up from its bottom
    try DragOn(engine_context, &panel, .BUTTON_LEFT, .{ .x = 3.5, .y = 30.5 }, .{ .x = 10.5, .y = 26.5 });
    try ExpectVec2(.{ .x = 3.0 / 64.0, .y = 1.0 / 32.0 }, surface.mTexOptions.mTextureUV0);
    try ExpectVec2(.{ .x = 11.0 / 64.0, .y = 6.0 / 32.0 }, surface.mTexOptions.mTextureUV1);

    //the outline and the pixel rows follow the next frame
    try panel.Update(engine_context);
    const outline = OutlineOf(&panel);
    try ExpectVec2(.{ .x = 60, .y = 37.5 }, outline.GetComponent(ShapeComponent).?.GetQuad().?.Size);
    const outline_at = outline.GetComponent(TransformComponent).?.GetTranslation();
    try ExpectVec2(.{ .x = -187.5, .y = -93.75 }, .{ .x = outline_at.x, .y = outline_at.y });
    try ExpectPixels(.{ 3, 26, 8, 5 }, &panel);

    //the right button picks nothing
    try DragOn(engine_context, &panel, .BUTTON_RIGHT, .{ .x = 0.5, .y = 0.5 }, .{ .x = 60.5, .y = 20.5 });
    try ExpectVec2(.{ .x = 3.0 / 64.0, .y = 1.0 / 32.0 }, surface.mTexOptions.mTextureUV0);

    //a surface shown turned over across stays turned over across
    surface.mTexOptions.mTextureUV0.x = 1;
    surface.mTexOptions.mTextureUV1.x = 0;
    try DragOn(engine_context, &panel, .BUTTON_LEFT, .{ .x = 3.5, .y = 30.5 }, .{ .x = 10.5, .y = 26.5 });
    try ExpectVec2(.{ .x = 11.0 / 64.0, .y = 1.0 / 32.0 }, surface.mTexOptions.mTextureUV0);
    try ExpectVec2(.{ .x = 3.0 / 64.0, .y = 6.0 / 32.0 }, surface.mTexOptions.mTextureUV1);

    //pixels typed in: the 8 x 5 part's corner moved to (16, 8), so 8 + 5 down from the top is 19 up from the bottom.
    //The surface is still turned over across, and stays so
    try panel.Update(engine_context);
    try TypeInto(engine_context, &panel, panel.mShown.?.Corner, 0, 16);
    try TypeInto(engine_context, &panel, panel.mShown.?.Corner, 1, 8);
    try ExpectVec2(.{ .x = 24.0 / 64.0, .y = 19.0 / 32.0 }, surface.mTexOptions.mTextureUV0);
    try ExpectVec2(.{ .x = 16.0 / 64.0, .y = 24.0 / 32.0 }, surface.mTexOptions.mTextureUV1);
    //then, not turned over, its size to 32 x 16
    std.mem.swap(f32, &surface.mTexOptions.mTextureUV0.x, &surface.mTexOptions.mTextureUV1.x);
    try panel.Update(engine_context);
    try TypeInto(engine_context, &panel, panel.mShown.?.Size, 0, 32);
    try TypeInto(engine_context, &panel, panel.mShown.?.Size, 1, 16);
    try ExpectVec2(.{ .x = 16.0 / 64.0, .y = 8.0 / 32.0 }, surface.mTexOptions.mTextureUV0);
    try ExpectVec2(.{ .x = 48.0 / 64.0, .y = 24.0 / 32.0 }, surface.mTexOptions.mTextureUV1);
    try panel.Update(engine_context);
    try ExpectPixels(.{ 16, 8, 32, 16 }, &panel);
    //clicking W or H would take the whole texture that way, and X or Y its edge
    for ([_]Entity{ panel.mShown.?.Corner, panel.mShown.?.Size }, [_][2]f32{ .{ 0, 0 }, .{ 64, 32 } }) |row, resets| {
        for (RowFields(row), resets) |field, reset| try std.testing.expectEqual(reset, UIManager.GetUIComponent(field, NumberFieldComponent).?.mReset);
    }
    //a UV typed in needn't land on a whole pixel, and the rows show it as it is
    surface.mTexOptions.mTextureUV0.x = 0.5 / 64.0;
    try panel.Update(engine_context);
    try ExpectPixels(.{ 0.5, 8, 47.5, 16 }, &panel);

    //opened on an entity with nothing to show: what was shown is taken away
    const plain = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    try panel.Open(engine_context, plain);
    try panel.Update(engine_context);
    try std.testing.expect(panel.mShown == null);
    try std.testing.expectEqualStrings("The entity has no SurfaceComponent now", TextOf(panel.mMessage));
}

fn ButtonFor(panel: *const ComponentsPanel, tag: std.meta.Tag(ComponentsPanel.Action)) ?Entity {
    for (panel.mButtons.items) |entry| {
        if (entry.Action == tag) return entry.Button;
    }
    return null;
}

test "Edit UVs is under every entity's surface, with no texture too, and sends the window's open event" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const page = try world.mUIScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    var panel = try ComponentsPanel.Build(engine_context, page);
    defer panel.Deinit(engine_context.ProgramKeep());

    //no surface, no Edit UVs
    const bare = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    try panel.Update(engine_context, .{ .entity = bare });
    try std.testing.expect(ButtonFor(&panel, .EditUVs) == null);

    //a surface with no texture is drawn with the default one, whose part it shows can be picked too
    const entity = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try entity.AddComponent(engine_context, SurfaceComponent{});
    try panel.Update(engine_context, .{ .entity = entity });
    const button = ButtonFor(&panel, .EditUVs).?;
    try panel.Run(engine_context, panel.ActionOf(button).?);
    const events = engine_context.mEditorEventManager.mEventsArray.get(.EndOfFrame).items;
    try std.testing.expectEqual(@as(usize, 1), events.len);
    try std.testing.expect(events[0].OpenUVEditorEvent.mEntity.Eq(entity));
}
