//! The rectangle picker (UI/RectPicker.zig): the pixel math (a spot on the drawn texture as a pixel from the
//! top left, a drag picking whole pixels, an outline's place on the image), rectangles in pixels and as UVs and back
//! with a flip kept, and the widget (Widgets.RectPicker): an outline per rectangle shown, reused as they move, and a left
//! drag on the image picking a rectangle, which the picker keeps and sends a ValueChanged for (UI/RectPickerSystem.zig).
//! The texture is never loaded, since there is no GPU: the picker is told its size. No window needed. Run with
//! `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIManager = @import("../../UI/UIManager.zig");
const Widgets = @import("../../UI/Widgets.zig");
const UIEvent = @import("../../Events/UIEventData.zig").EventT;
const EventResult = @import("../../Events/EventManager.zig").EventResult;
const PointerEvent = @import("../../Events/PointerEventData.zig").PointerEvent;
const RectPickerComponent = @import("../../ECSComponents/UIComponents.zig").RectPickerComponent;
const RectPicker = @import("../../UI/RectPicker.zig");
const PixelRect = RectPicker.PixelRect;
const Region = RectPicker.Region;
const MouseCodes = @import("../../Inputs/InputEnums.zig").MouseCodes;
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ShapeComponent = EntityComponents.ShapeComponent;
const TransformComponent = EntityComponents.TransformComponent;
const SelectedTag = EntityComponents.SelectedTag;

/// The size the tests say the texture is, and the size it is drawn at: 64 x 32 fit into 480 x 400
const TEXTURE_SIZE = Vec2(f32){ .x = 64, .y = 32 };
const ROOM = Vec2(f32){ .x = 480, .y = 400 };
const IMAGE_SIZE = Vec2(f32){ .x = 480, .y = 240 };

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

test "spots on the image are pixels from the top left, a drag picks whole pixels, and an outline sits on the image" {
    //drawn as big as fits, keeping its shape: a small texture is drawn bigger
    try ExpectVec2(IMAGE_SIZE, RectPicker.FitSize(TEXTURE_SIZE, ROOM));
    try ExpectVec2(.{ .x = 400, .y = 400 }, RectPicker.FitSize(.{ .x = 16, .y = 16 }, ROOM));

    //the image's top left is pixel (0, 0), its bottom right the texture's size, and a spot off the image is kept on it
    try ExpectVec2(.{ .x = 0, .y = 0 }, RectPicker.PixelAt(.{ .x = -240, .y = 120 }, IMAGE_SIZE, TEXTURE_SIZE));
    try ExpectVec2(TEXTURE_SIZE, RectPicker.PixelAt(.{ .x = 240, .y = -120 }, IMAGE_SIZE, TEXTURE_SIZE));
    try ExpectVec2(TEXTURE_SIZE, RectPicker.PixelAt(.{ .x = 900, .y = -900 }, IMAGE_SIZE, TEXTURE_SIZE));

    //every pixel either end is on, whichever way the drag went
    try std.testing.expectEqual(PixelRect{ .X = 3, .Y = 26, .W = 8, .H = 5 }, RectPicker.DragRect(.{ .x = 10.9, .y = 26.2 }, .{ .x = 3.2, .y = 30.7 }, TEXTURE_SIZE));
    //a drag inside one pixel picks it, and one on the far corner picks the last pixel
    try std.testing.expectEqual(PixelRect{ .X = 3, .Y = 3, .W = 1, .H = 1 }, RectPicker.DragRect(.{ .x = 3.5, .y = 3.5 }, .{ .x = 3.6, .y = 3.4 }, TEXTURE_SIZE));
    try std.testing.expectEqual(PixelRect{ .X = 63, .Y = 31, .W = 1, .H = 1 }, RectPicker.DragRect(TEXTURE_SIZE, TEXTURE_SIZE, TEXTURE_SIZE));

    //the top right quarter: right of the middle and above it
    const quarter = RectPicker.OutlineRect(.{ .X = 32, .Y = 0, .W = 32, .H = 16 }, IMAGE_SIZE, TEXTURE_SIZE);
    try ExpectVec2(.{ .x = 120, .y = 60 }, quarter.Center);
    try ExpectVec2(.{ .x = 240, .y = 120 }, quarter.Size);
    //one running off the texture is kept on the image
    const past = RectPicker.OutlineRect(.{ .X = 32, .Y = 0, .W = 96, .H = 16 }, IMAGE_SIZE, TEXTURE_SIZE);
    try ExpectVec2(quarter.Size, past.Size);
}

test "a rectangle in pixels as UVs from the bottom left and back, turned over like another" {
    //6 pixels down from the top of a 32 tall texture is 26 up from its bottom
    const rect = PixelRect{ .X = 3, .Y = 26, .W = 8, .H = 5 };
    const region = Region.FromPixels(rect, TEXTURE_SIZE);
    try ExpectVec2(.{ .x = 3.0 / 64.0, .y = 1.0 / 32.0 }, region.UV0);
    try ExpectVec2(.{ .x = 11.0 / 64.0, .y = 6.0 / 32.0 }, region.UV1);
    try std.testing.expectEqual(rect, region.ToPixels(TEXTURE_SIZE));

    //turned over across like a flipped surface, and covering the same pixels
    const flipped = region.FlippedLike(.{ .UV0 = .{ .x = 1, .y = 0 }, .UV1 = .{ .x = 0, .y = 1 } });
    try ExpectVec2(.{ .x = 11.0 / 64.0, .y = 1.0 / 32.0 }, flipped.UV0);
    try ExpectVec2(.{ .x = 3.0 / 64.0, .y = 6.0 / 32.0 }, flipped.UV1);
    try std.testing.expectEqual(rect, flipped.ToPixels(TEXTURE_SIZE));
    //and back the right way round like an unflipped one
    const unflipped = flipped.FlippedLike(Region.Of(.default));
    try ExpectVec2(region.UV0, unflipped.UV0);
    try ExpectVec2(region.UV1, unflipped.UV1);
}


const TestPicker = struct {
    mEngineContext: *EngineContext,
    /// what the picker is in, which hears its events too
    mParent: Entity = .uninit,
    mPicker: Entity = .uninit,

    const Change = struct { mTo: Entity, mTarget: Entity };

    /// A picker for a 64 x 32 texture, in a game layer scene, so a press's spot is on the image with no view to put it
    /// through (PointerSystem.LocalPoint)
    fn Init() !*TestPicker {
        const self = try std.heap.page_allocator.create(TestPicker);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try engine_context.mUIManager.Init(engine_context);
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        const scene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mParent = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        //no texture: the default one, which is never read in here
        self.mPicker = try Widgets.RectPicker(engine_context, .{ .Entity = self.mParent }, .uninit, TEXTURE_SIZE, ROOM);
        return self;
    }

    fn Deinit(self: *TestPicker) void {
        const engine_context = self.mEngineContext;
        engine_context.mPointerSystem.Deinit(engine_context.Keep());
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn Outlines(self: *TestPicker, out: []Entity) usize {
        var count: usize = 0;
        var children = self.mPicker.GetIterator(.Child);
        while (children.next()) |child| : (count += 1) {
            if (count < out.len) out[count] = child;
        }
        return count;
    }

    /// `event` on the picker, to it and what it is in, the way the pointer system sends it to the UI
    fn Send(self: *TestPicker, event: PointerEvent) !void {
        for ([_]Entity{ self.mPicker, self.mParent }) |entity| {
            try self.mEngineContext.mUIManager.OnPointerEvent(self.mEngineContext, .{ .mEntity = entity, .mEvent = event });
        }
    }

    fn Press(self: *TestPicker, button: MouseCodes, local: Vec2(f32)) !void {
        try self.Send(.{ .PointerPressed = .{ .mButton = button, .mPosition = .{ .x = local.x, .y = local.y, .z = 0 }, .mTarget = self.mPicker } });
    }

    fn Drag(self: *TestPicker, button: MouseCodes, moved: Vec2(f32)) !void {
        const total = MathTypes.Vec3(f32){ .x = moved.x, .y = moved.y, .z = 0 };
        try self.Send(.{ .PointerDrag = .{ .mButton = button, .mDelta = total, .mTotal = total, .mTarget = self.mPicker } });
    }

    fn Release(self: *TestPicker) !void {
        try self.Send(.{ .PointerReleased = .{ .mButton = .BUTTON_LEFT, .mPosition = .{ .x = 0, .y = 0, .z = 0 }, .mTarget = self.mPicker } });
    }

    /// The frame's UI events handed out, the way the editor does: which entities got a ValueChanged, and for what
    fn ValueChanges(self: *TestPicker) ![]const Change {
        const Collector = struct {
            mChanges: std.ArrayList(Change) = .empty,
            mAllocator: std.mem.Allocator,
            fn OnEvent(collector: *@This(), _: *EngineContext, event: *const UIEvent) !EventResult {
                switch (event.*) {
                    .Entity => |e| switch (e.mEvent) {
                        .ValueChanged => |changed| try collector.mChanges.append(collector.mAllocator, .{ .mTo = e.mEntity, .mTarget = changed.mTarget }),
                        else => {},
                    },
                    else => {},
                }
                return .Continue;
            }
        };
        var collector = Collector{ .mAllocator = self.mEngineContext.Scratch() };
        var callback = UIManager.EventManagerT.MakeCallback(Collector, Collector.OnEvent, &collector);
        var callback_list: std.DoublyLinkedList = .{};
        callback_list.append(&callback.mNode);
        try self.mEngineContext.mUIManager.ProcessUIEvents(self.mEngineContext, callback_list);
        return collector.mChanges.items;
    }
};

test "an outline per rectangle shown, kept as they move" {
    const test_picker = try TestPicker.Init();
    defer test_picker.Deinit();
    const engine_context = test_picker.mEngineContext;
    const picker = test_picker.mPicker;
    try ExpectVec2(IMAGE_SIZE, UIManager.GetUIComponent(picker, RectPickerComponent).?.mImageSize);

    //two rectangles, two outlines, each on its own
    try RectPicker.ShowRects(engine_context, picker, &.{ .{ .X = 32, .Y = 0, .W = 32, .H = 16 }, .{ .X = 0, .Y = 0, .W = 64, .H = 32 } }, null);
    var outlines: [4]Entity = undefined;
    try std.testing.expectEqual(@as(usize, 2), test_picker.Outlines(&outlines));
    try ExpectVec2(.{ .x = 240, .y = 120 }, outlines[0].GetComponent(ShapeComponent).?.GetQuad().?.Size);
    const at = outlines[0].GetComponent(TransformComponent).?.GetTranslation();
    try ExpectVec2(.{ .x = 120, .y = 60 }, .{ .x = at.x, .y = at.y });
    try ExpectVec2(IMAGE_SIZE, outlines[1].GetComponent(ShapeComponent).?.GetQuad().?.Size);
    //moved: the same outlines, placed again
    const first = outlines[0];
    try RectPicker.ShowRects(engine_context, picker, &.{ .{ .X = 0, .Y = 0, .W = 8, .H = 8 }, .{ .X = 0, .Y = 0, .W = 64, .H = 32 } }, null);
    try std.testing.expectEqual(@as(usize, 2), test_picker.Outlines(&outlines));
    try std.testing.expect(outlines[0].Eq(first));
    try ExpectVec2(.{ .x = 60, .y = 60 }, outlines[0].GetComponent(ShapeComponent).?.GetQuad().?.Size);
    try std.testing.expect(!outlines[0].HasComponent(SelectedTag) and !outlines[1].HasComponent(SelectedTag));
}

test "one outline picked out from the rest, and moved to another" {
    const test_picker = try TestPicker.Init();
    defer test_picker.Deinit();
    const engine_context = test_picker.mEngineContext;
    const picker = test_picker.mPicker;
    const rects = [_]PixelRect{ .{ .X = 0, .Y = 0, .W = 8, .H = 8 }, .{ .X = 8, .Y = 0, .W = 8, .H = 8 }, .{ .X = 16, .Y = 0, .W = 8, .H = 8 } };
    var outlines: [4]Entity = undefined;

    try RectPicker.ShowRects(engine_context, picker, &rects, 1);
    try std.testing.expectEqual(@as(usize, 3), test_picker.Outlines(&outlines));
    try std.testing.expect(!outlines[0].HasComponent(SelectedTag));
    try std.testing.expect(outlines[1].HasComponent(SelectedTag));
    try std.testing.expect(!outlines[2].HasComponent(SelectedTag));

    //another picked out: only it
    try RectPicker.ShowRects(engine_context, picker, &rects, 2);
    try std.testing.expect(!outlines[1].HasComponent(SelectedTag));
    try std.testing.expect(outlines[2].HasComponent(SelectedTag));
    //none, or one past the end: none
    try RectPicker.ShowRects(engine_context, picker, &rects, 7);
    for (outlines[0..3]) |outline| try std.testing.expect(!outline.HasComponent(SelectedTag));
}

test "a left drag picks a rectangle, which the picker keeps and sends it and what it is in a ValueChanged for" {
    const test_picker = try TestPicker.Init();
    defer test_picker.Deinit();
    const picker = test_picker.mPicker;
    try std.testing.expectEqual(PixelRect{ .X = 0, .Y = 0, .W = 0, .H = 0 }, RectPicker.PickedOf(picker).?);
    try std.testing.expect(RectPicker.PickedOf(test_picker.mParent) == null);

    //down on pixel (3, 30) and dragged to pixel (10, 26): the pixels between, nothing on the press itself
    const start = LocalOf(.{ .x = 3.5, .y = 30.5 });
    try test_picker.Press(.BUTTON_LEFT, start);
    try std.testing.expectEqual(@as(usize, 0), (try test_picker.ValueChanges()).len);
    try test_picker.Drag(.BUTTON_LEFT, LocalOf(.{ .x = 10.5, .y = 26.5 }).SubVec(start));
    try std.testing.expectEqual(PixelRect{ .X = 3, .Y = 26, .W = 8, .H = 5 }, RectPicker.PickedOf(picker).?);
    const changes = try test_picker.ValueChanges();
    try std.testing.expectEqual(@as(usize, 2), changes.len);
    try std.testing.expect(changes[0].mTo.Eq(picker) and changes[0].mTarget.Eq(picker));
    try std.testing.expect(changes[1].mTo.Eq(test_picker.mParent) and changes[1].mTarget.Eq(picker));

    //a move that picks the same pixels says nothing
    try test_picker.Drag(.BUTTON_LEFT, LocalOf(.{ .x = 10.9, .y = 26.1 }).SubVec(start));
    try std.testing.expectEqual(@as(usize, 0), (try test_picker.ValueChanges()).len);
    //but a new drag picking them again does: what they went to may have changed since
    try test_picker.Release();
    try test_picker.Press(.BUTTON_LEFT, start);
    try test_picker.Drag(.BUTTON_LEFT, LocalOf(.{ .x = 10.5, .y = 26.5 }).SubVec(start));
    try std.testing.expectEqual(@as(usize, 2), (try test_picker.ValueChanges()).len);

    //let go, a drag picks nothing until the left button goes down on the image again, and the right button drags nothing
    try test_picker.Release();
    try test_picker.Drag(.BUTTON_LEFT, .{ .x = 10, .y = 10 });
    try test_picker.Press(.BUTTON_RIGHT, start);
    try test_picker.Drag(.BUTTON_RIGHT, .{ .x = 10, .y = 10 });
    try std.testing.expectEqual(@as(usize, 0), (try test_picker.ValueChanges()).len);
    try std.testing.expectEqual(PixelRect{ .X = 3, .Y = 26, .W = 8, .H = 5 }, RectPicker.PickedOf(picker).?);
}
