const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const Vec2 = @import("../../Math/MathTypes.zig").Vec2;
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const Layout = @import("../../UI/Layout.zig");

const LayoutComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "LayoutComponent";

/// Makes an entity something layout sizes and places, and can have it arrange its children too. A parent that arranges
/// its children (mArrange) stacks it (Flow) or pins it to a point of itself (Anchored). Under any other parent, or none,
/// it is the root of a layout tree, sized and anchored against the screen in an overlay scene. Layout owns a flow item's
/// translation; rotation and scale stay the transform's own. Sizes are in the tree's units (canvas units in an overlay
/// scene).
mWidth: Layout.Sizing = .Fit,
mHeight: Layout.Sizing = .Fit,
mPlacement: Layout.Placement = .Flow,
/// takes no room at all, and neither does anything under it
mCollapsed: bool = false,

/// Whether it is a container, and how it then arranges its children that have a LayoutComponent: in a row, a column or
/// a grid. Children without one are left wherever their own transform puts them. The settings after it are only used by
/// a container, and kept while it isn't one
mArrange: Layout.Arrange = .None,
mPadding: Layout.Padding = .{},
/// between each pair of children along the direction. In a grid, between its columns and between its rows
mGap: f32 = 0,
mMainAlign: Layout.MainAlign = .Start,
mCrossAlign: Layout.CrossAlign = .Start,
/// only used by a grid
mColumns: Layout.Columns = .Auto,

/// The size layout last gave it. Worked out, never saved or edited: shown in the editor to see what layout did
mComputedSize: Vec2(f32) = .{ .x = 0, .y = 0 },
/// Whether its width or height is Fit with nothing inside that gives it one, which made it 0 when it was last laid out.
/// Worked out, never saved or edited: the editor says so under the setting
mFitsNothing: struct { X: bool = false, Y: bool = false } = .{},
/// A leaf's text as layout last measured it, so a tree laid out again only measures the texts that changed. Worked
/// out, never saved or edited. Null until it is measured, or when it has no text to measure
mMeasuredText: ?MeasuredText = null,

/// The room a leaf's text takes on one line (or several, where it has line breaks), and the middle of that room
/// relative to where the text is placed
pub const MeasuredText = struct {
    Size: Vec2(f32),
    Center: Vec2(f32),
    /// measured at font size 1 rather than the text's own, for a text whose font size layout works out from its box
    /// (TextComponent.SizeBy.FitHeight)
    Unit: bool = false,

    /// The room it takes at `factor` times the font size it was measured at
    pub fn Scaled(self: MeasuredText, factor: f32) MeasuredText {
        return .{ .Size = self.Size.MulScalar(factor), .Center = self.Center.MulScalar(factor), .Unit = self.Unit };
    }
};

pub fn Deinit(_: *LayoutComponent, _: *EngineContext, _: std.mem.Allocator) void {}

/// Whether it arranges its children
pub fn IsContainer(self: LayoutComponent) bool {
    return self.mArrange != .None;
}

/// Takes the size layout gave it
pub fn SetComputedSize(self: *LayoutComponent, size: Vec2(f32)) void {
    self.mComputedSize = size;
    //a collapsed one is 0 because it takes no room, whatever is inside it
    self.mFitsNothing = .{
        .X = !self.mCollapsed and self.mWidth == .Fit and size.x == 0,
        .Y = !self.mCollapsed and self.mHeight == .Fit and size.y == 0,
    };
}

/// What the layout algorithm needs of it, as a node with no content or links yet: the layout pass adds those from the
/// entity's other components and its place in the tree
pub fn ToNode(self: LayoutComponent) Layout.Node {
    return .{
        .Width = self.mWidth,
        .Height = self.mHeight,
        .Placement = self.mPlacement,
        .Collapsed = self.mCollapsed,
        .Container = if (self.mArrange.Direction()) |direction| .{
            .Direction = direction,
            .Padding = self.mPadding,
            .Gap = self.mGap,
            .MainAlign = self.mMainAlign,
            .CrossAlign = self.mCrossAlign,
            .Columns = self.mColumns,
        } else null,
    };
}

pub fn UIRender(self: *LayoutComponent, ui: *Inspector.Builder) !void {
    try ui.Union(&self.mWidth, "Width", .{ .Number = .{ .Speed = 0.5, .Min = 0 } });
    try ui.LiveNote(self, WidthNote);
    try ui.Union(&self.mHeight, "Height", .{ .Number = .{ .Speed = 0.5, .Min = 0 } });
    try ui.LiveNote(self, HeightNote);
    try ui.Union(&self.mPlacement, "Placement", .{});
    try ui.Bool(&self.mCollapsed, "Collapsed", .{});
    try ui.Readout(&self.mComputedSize, "Computed Size", ShowSize);

    try ui.Enum(Layout.Arrange, &self.mArrange, "Arrange Children", .{ .Rebuilds = true });
    //a grid has columns, a row or column has alignments
    switch (self.mArrange) {
        .None => return,
        .Row, .Column => {
            try ui.Enum(Layout.MainAlign, &self.mMainAlign, "Main Align", .{});
            try ui.Enum(Layout.CrossAlign, &self.mCrossAlign, "Cross Align", .{});
        },
        .Grid => try ui.Union(&self.mColumns, "Columns", .{ .Number = .{ .Speed = 0.1, .Min = 1, .Decimals = 0 } }),
    }
    try ui.Float(&self.mGap, "Gap", .{ .Speed = 0.5, .Min = 0 });
    try ui.Struct(&self.mPadding, "Padding");
}

fn WidthNote(self: *const LayoutComponent) []const u8 {
    return if (self.mFitsNothing.X) "nothing inside gives it a width: it is 0 wide" else "";
}

fn HeightNote(self: *const LayoutComponent) []const u8 {
    return if (self.mFitsNothing.Y) "nothing inside gives it a height: it is 0 tall" else "";
}

fn ShowSize(size: Vec2(f32), buffer: []u8) []const u8 {
    return std.fmt.bufPrint(buffer, "{d:.2} x {d:.2}", .{ size.x, size.y }) catch "?";
}

//what layout works out (computed size, fits nothing, measured text) is left out: it is worked out again when the tree is laid out
const Json = JsonUtils.JsonFields(LayoutComponent, .{
    .Width = "mWidth",
    .Height = "mHeight",
    .Placement = "mPlacement",
    .Collapsed = "mCollapsed",
    .Arrange = "mArrange",
    .Padding = "mPadding",
    .Gap = "mGap",
    .MainAlign = "mMainAlign",
    .CrossAlign = "mCrossAlign",
    .Columns = "mColumns",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
