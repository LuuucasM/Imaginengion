const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;
const Vec2 = MathTypes.Vec2;
const AssetsList = @import("../AComponents.zig");
const FileMetaData = AssetsList.FileMetaData;
const EngineContext = @import("../../Core/EngineContext.zig");
const TextComponent = @This();


pub const Editable: bool = true;
pub const Name: []const u8 = "TextComponent";

/// What it holds, and what as (AssetsUsed)
pub const UsedAssets = .{.{ "mTextAssetHandle", @import("../AComponents.zig").TextAsset }};

//what it is painted with, the texture and color, is the entity's SurfaceComponent: text with no surface isn't drawn
mText: std.ArrayList(u8) = .empty,
mTextAssetHandle: AssetHandle = .uninit,
mFontSize: f32 = 9,
mSizeBy: SizeBy = .FontSize,
mBounds: Vec2(f32) = .{ .x = 8, .y = 8 },

/// What decides how big the letters are
pub const SizeBy = enum {
    /// mFontSize, as it was set
    FontSize,
    /// the height of the box its LayoutComponent gives it: all its lines together fill that height, and it never
    /// wraps, so a text too long for its box runs past both sides. Layout works mFontSize out. With no box to fill (no
    /// LayoutComponent, or one whose height fits the text) mFontSize stays as it is
    FitHeight,
};

pub fn Deinit(self: *TextComponent, _: *EngineContext, keep_allocator: std.mem.Allocator) void {
    self.mTextAssetHandle.ReleaseAsset();
    self.mText.deinit(keep_allocator);
}

pub fn Clone(self: *const TextComponent, _: *EngineContext, keep_allocator: std.mem.Allocator) !TextComponent {
    var new_component = self.*;

    new_component.mText = try self.mText.clone(keep_allocator);

    // the copy releases it itself, so it needs its own reference
    new_component.mTextAssetHandle.RetainAsset();

    return new_component;
}

/// Replaces the text. Layout doesn't see the change on its own, so if the entity is in a layout the caller
/// marks it with entity.MarkLayoutDirty: this text's own entity, not another in its tree, because layout keeps each
/// text's measured size and only measures again the texts that are tagged themselves. The same goes for changing
/// the font or the font size. `keep_allocator` is the Keep of the entity it is on (Entity.Keep), which frees the text
pub fn SetText(self: *TextComponent, keep_allocator: std.mem.Allocator, text: []const u8) !void {
    self.mText.clearRetainingCapacity();
    try self.mText.appendSlice(keep_allocator, text);
}

pub fn UIRender(self: *TextComponent, ui: *Inspector.Builder) !void {
    try ui.Text(&self.mText, "Text", .{});
    try ui.Asset(&self.mTextAssetHandle, "Font", &.{ ".ttf", ".otf" }, .{});
    try ui.Enum(SizeBy, &self.mSizeBy, "Size By", .{ .Rebuilds = true });
    switch (self.mSizeBy) {
        .FontSize => try ui.Float(&self.mFontSize, "Font Size", .{ .Speed = 0.5, .Min = 1 }),
        //layout's to set
        .FitHeight => try ui.Readout(&self.mFontSize, "Font Size", ShowFontSize),
    }
    switch (ui.mOwned.TextBounds) {
        .Hand => {
            //the only way it gets a box
            if (self.mSizeBy == .FitHeight) try ui.Note("add a Layout: its height is what the text fits");
            try ui.Vec2Field(&self.mBounds, "Bounds", .{ .Speed = 0.1 });
        },
        else => |from| try ui.SetBy(&self.mBounds, "Bounds", from),
    }
}

fn ShowFontSize(font_size: f32, buffer: []u8) []const u8 {
    return std.fmt.bufPrint(buffer, "{d:.2}", .{font_size}) catch "?";
}

const Json = JsonUtils.JsonFields(TextComponent, .{
    .Text = "mText",
    .Font = "mTextAssetHandle",
    .FontSize = "mFontSize",
    .SizeBy = "mSizeBy",
    .Bounds = "mBounds",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
