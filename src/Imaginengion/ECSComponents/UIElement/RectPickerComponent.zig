//! On an image's UI element (UIElementComponent), the one Widgets.RectPicker makes: a left drag on the image picks every
//! whole pixel of its texture from where the button went down to where the pointer is (UI/RectPickerSystem.zig). Each
//! change of what is picked sets mPicked and sends ValueChanged to the image and everything it is inside, so whoever
//! built it reads mPicked off the event's mTarget (RectPicker.PickedOf) and stores it wherever its rectangles live (a
//! surface's UVs, a sprite sheet's frames). Showing rectangles on it is RectPicker.ShowRects (UI/RectPicker.zig)
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const RectPickerComponent = @This();

pub const Editable: bool = false;
pub const Name: []const u8 = "RectPickerComponent";

/// A rectangle of a texture in its pixels, counted from its top left, the way paint programs and sprite sheet exports
/// count them: X and Y its top left corner, W and H its size
pub const PixelRect = struct {
    X: f32,
    Y: f32,
    W: f32,
    H: f32,
};

/// The texture's size in pixels, and the size the image draws it at
mTextureSize: Vec2(f32) = .{ .x = 1, .y = 1 },
mImageSize: Vec2(f32) = .{ .x = 1, .y = 1 },
/// What the last drag picked, nothing (0 by 0) until one has
mPicked: PixelRect = .{ .X = 0, .Y = 0, .W = 0, .H = 0 },

pub fn Deinit(_: *RectPickerComponent, _: *EngineContext, _: std.mem.Allocator) void {}
