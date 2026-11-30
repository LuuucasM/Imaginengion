//! A rectangle picker: an image of a texture that a left drag on picks a rectangle of, made by Widgets.RectPicker, in
//! the engine's UI, so the editor's (its UV editor) or a game's (a sprite tool made with the engine). Each change of what
//! is picked sends the picker and everything it is inside a ValueChanged, whose mTarget is the picker: PickedOf reads
//! what it picked. It keeps only the last pick: whoever built it stores what was picked wherever its rectangles live (a
//! SurfaceComponent's UVs, a sprite sheet's frames) and shows them on it again with ShowRects. The drag is the UI's
//! (UI/RectPickerSystem.zig) and what a picker knows its RectPickerComponent; the math is here.
//! Rectangles are in the texture's pixels from its top left (PixelRect), the way paint programs and sprite sheet exports
//! count them. A Region is a rectangle as UVs, 0 to 1 from the bottom left, the way a surface keeps one
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Widgets = @import("Widgets.zig");
const UIManager = @import("UIManager.zig");
const RectPickerComponent = @import("../ECSComponents/UIComponents.zig").RectPickerComponent;
const Texture2D = @import("../ECSComponents/AComponents.zig").Texture2D;
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SelectedTag = EntityComponents.SelectedTag;
const ShapeComponent = EntityComponents.ShapeComponent;
const TransformComponent = EntityComponents.TransformComponent;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;

/// A rectangle of a texture in its pixels, counted from its top left: X and Y its top left corner, W and H its size
pub const PixelRect = RectPickerComponent.PixelRect;

/// A rectangle of a texture as UVs, 0 to 1 from its bottom left: a surface's UV Min (UV0) and UV Max (UV1). Either can
/// be the bigger one across or up, which shows the texture turned over that way
pub const Region = struct {
    UV0: Vec2(f32),
    UV1: Vec2(f32),

    pub fn Of(options: Texture2D.TexOptions) Region {
        return .{ .UV0 = options.mTextureUV0, .UV1 = options.mTextureUV1 };
    }

    /// `rect` of a texture `texture_size` pixels, UV0 its bottom left corner and UV1 its top right
    pub fn FromPixels(rect: PixelRect, texture_size: Vec2(f32)) Region {
        return .{
            .UV0 = .{ .x = rect.X / texture_size.x, .y = 1 - (rect.Y + rect.H) / texture_size.y },
            .UV1 = .{ .x = (rect.X + rect.W) / texture_size.x, .y = 1 - rect.Y / texture_size.y },
        };
    }

    /// The rectangle of a texture `texture_size` pixels it covers, whichever way it is turned over
    pub fn ToPixels(self: Region, texture_size: Vec2(f32)) PixelRect {
        const left = @min(self.UV0.x, self.UV1.x) * texture_size.x;
        const right = @max(self.UV0.x, self.UV1.x) * texture_size.x;
        const bottom = @min(self.UV0.y, self.UV1.y) * texture_size.y;
        const top = @max(self.UV0.y, self.UV1.y) * texture_size.y;
        return .{ .X = left, .Y = texture_size.y - top, .W = right - left, .H = top - bottom };
    }

    /// The same rectangle turned over the way `like` is: across when like's UV0 is right of its UV1, up when above it
    pub fn FlippedLike(self: Region, like: Region) Region {
        var flipped = Region{
            .UV0 = .{ .x = @min(self.UV0.x, self.UV1.x), .y = @min(self.UV0.y, self.UV1.y) },
            .UV1 = .{ .x = @max(self.UV0.x, self.UV1.x), .y = @max(self.UV0.y, self.UV1.y) },
        };
        if (like.UV0.x > like.UV1.x) std.mem.swap(f32, &flipped.UV0.x, &flipped.UV1.x);
        if (like.UV0.y > like.UV1.y) std.mem.swap(f32, &flipped.UV0.y, &flipped.UV1.y);
        return flipped;
    }
};

/// What `picker` (a Widgets.RectPicker) last picked: the rectangle its last drag ended on, so far. Null for an entity
/// that isn't one
pub fn PickedOf(picker: Entity) ?PixelRect {
    const component = UIManager.GetUIComponent(picker, RectPickerComponent) orelse return null;
    return component.mPicked;
}

/// An outline over each of `rects` on `picker` (a Widgets.RectPicker), in order: one made for each it is short of, and
/// the spare ones deleted. The one at `picked_out`, if any, is picked out from the rest (SelectedTag: the "RectOutline"
/// style's Selected border), as a list's chosen rectangle is
pub fn ShowRects(engine_context: *EngineContext, picker: Entity, rects: []const PixelRect, picked_out: ?usize) !void {
    const zone = Tracy.ZoneInit("RectPicker::ShowRects", @src());
    defer zone.Deinit();
    const component = UIManager.GetUIComponent(picker, RectPickerComponent) orelse return;
    var outlines: std.ArrayList(Entity) = .empty;
    var children = picker.GetIterator(.Child);
    while (children.next()) |child| try outlines.append(picker.mManager.Scratch(), child);

    for (rects, 0..) |rect, i| {
        const outline = if (i < outlines.items.len) outlines.items[i] else try Widgets.PartQuad(engine_context, picker, "Rect Outline", "RectOutline");
        const place = OutlineRect(rect, component.mImageSize, component.mTextureSize);
        outline.GetComponentMut(ShapeComponent).?.GetQuadMut().?.Size = place.Size;
        const translation = Vec3(f32){ .x = place.Center.x, .y = place.Center.y, .z = Widgets.DEPTH_STEP };
        const current = outline.GetComponent(TransformComponent).?.GetTranslation();
        if (current.x != translation.x or current.y != translation.y or current.z != translation.z) {
            try outline.SetTranslation(engine_context, translation);
        }
        try outline.SetTag(engine_context, SelectedTag, picked_out == i);
    }
    if (outlines.items.len > rects.len) {
        for (outlines.items[rects.len..]) |spare| try spare.Delete(engine_context);
    }
}

/// `texture_size` made as big as fits in `room`, keeping its shape
pub fn FitSize(texture_size: Vec2(f32), room: Vec2(f32)) Vec2(f32) {
    return texture_size.MulScalar(@min(room.x / texture_size.x, room.y / texture_size.y));
}

/// A spot on the drawn texture, in the image's own space (its middle (0, 0), y up, `image_size` across), as a spot in
/// the texture's pixels from its top left, kept on the texture
pub fn PixelAt(local: Vec2(f32), image_size: Vec2(f32), texture_size: Vec2(f32)) Vec2(f32) {
    const across = std.math.clamp(local.x / image_size.x + 0.5, 0, 1);
    const down = std.math.clamp(0.5 - local.y / image_size.y, 0, 1);
    return .{ .x = across * texture_size.x, .y = down * texture_size.y };
}

/// The rectangle a drag from `start` to `end` (spots in pixels, see PixelAt) picks: every whole pixel either end is on
/// and the ones between, so even a drag inside one pixel picks that pixel
pub fn DragRect(start: Vec2(f32), end: Vec2(f32), texture_size: Vec2(f32)) PixelRect {
    const left = PixelOf(@min(start.x, end.x), texture_size.x);
    const right = PixelOf(@max(start.x, end.x), texture_size.x) + 1;
    const top = PixelOf(@min(start.y, end.y), texture_size.y);
    const bottom = PixelOf(@max(start.y, end.y), texture_size.y) + 1;
    return .{ .X = left, .Y = top, .W = right - left, .H = bottom - top };
}

/// Where the outline of `rect` goes on an image `image_size` across showing a texture `texture_size` pixels, in the
/// image's own space: its middle and its size. Kept on the image for a rectangle running off the texture
pub fn OutlineRect(rect: PixelRect, image_size: Vec2(f32), texture_size: Vec2(f32)) struct { Center: Vec2(f32), Size: Vec2(f32) } {
    const left = std.math.clamp(rect.X / texture_size.x, 0, 1);
    const right = std.math.clamp((rect.X + rect.W) / texture_size.x, 0, 1);
    const top = std.math.clamp(rect.Y / texture_size.y, 0, 1);
    const bottom = std.math.clamp((rect.Y + rect.H) / texture_size.y, 0, 1);
    return .{
        .Center = .{ .x = ((left + right) / 2 - 0.5) * image_size.x, .y = (0.5 - (top + bottom) / 2) * image_size.y },
        .Size = .{ .x = (right - left) * image_size.x, .y = (bottom - top) * image_size.y },
    };
}

/// The pixel a spot `pixels` across a texture is on, by its left (or top) edge: the last one for a spot on the far edge
fn PixelOf(spot: f32, pixels: f32) f32 {
    return std.math.clamp(@floor(spot), 0, pixels - 1);
}
