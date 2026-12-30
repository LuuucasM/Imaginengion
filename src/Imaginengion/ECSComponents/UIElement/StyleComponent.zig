const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const Inspector = @import("../../UI/Inspector.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ThemeAsset = @import("../Asset/ThemeAsset.zig");

const StyleComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "StyleComponent";

/// On an entity's UI element (UIElementComponent): which style the entity looks like, by name, e.g. "Button", out of
/// its theme file, or the editor's theme for none. Optional: an entity without one keeps whatever is set on it. Every frame the style system writes the style's colors (for the state the entity is in: pressed,
/// hovered, focused, selected or none of those), border, corners and font into the entity's quad and text. While it has
/// a style, those are the style's: set them by hand and they are written over. See ThemeAsset.zig
mStyle: std.ArrayList(u8) = .empty,
/// The theme file (.imtheme) the style is looked up in. uninit for the editor's theme
mTheme: AssetHandle = .uninit,
/// Taken once and then taken off: the style's colors, corners and font become the entity's own, which nothing writes
/// over after. For UI made in a game, which keeps what is set on it (see UIManager.StyleOnce). Never saved, it is gone
/// by the next frame
mOnce: bool = false,

pub fn Deinit(self: *StyleComponent, _: *EngineContext, keep_allocator: std.mem.Allocator) void {
    self.mStyle.deinit(keep_allocator);
    self.mTheme.ReleaseAsset();
}

pub fn Clone(self: *const StyleComponent, _: *EngineContext, keep_allocator: std.mem.Allocator) !StyleComponent {
    //the copy releases its theme itself, so it needs its own reference
    self.mTheme.RetainAsset();
    return .{ .mStyle = try self.mStyle.clone(keep_allocator), .mTheme = self.mTheme, .mOnce = self.mOnce };
}

/// A style component for the style called `name`. `keep_allocator` is the Keep of the element it goes on
/// (UIElement.KeepFor(StyleComponent)), which frees the name
pub fn Init(keep_allocator: std.mem.Allocator, name: []const u8) !StyleComponent {
    var style = StyleComponent{};
    try style.mStyle.appendSlice(keep_allocator, name);
    return style;
}

/// The theme file, and a dropdown of the styles in it, or in the editor's theme for none
pub fn UIRender(self: *StyleComponent, ui: *Inspector.Builder) !void {
    try ui.Asset(&self.mTheme, "Theme", &.{".imtheme"}, .{ .Rebuilds = true });
    //read in for the dropdown. Why it can't be is logged
    if (self.mTheme.IsIDValid()) _ = self.mTheme.GetAsset(ui.mEngineContext, ThemeAsset, .Now) catch {};
    const theme = self.LoadedTheme();
    const styles: []const []const u8 = if (theme) |loaded| loaded.mStyles.keys() else &.{};

    const name = self.mStyle.items;
    if (self.mTheme.IsIDValid() and theme == null) {
        try ui.Note("The theme can't be read, see the log");
    } else if (self.mTheme.IsIDValid() and styles.len == 0) {
        try ui.Note("The theme has no styles yet. Double click it in the Content Browser to add one");
    } else if (theme != null and name.len > 0 and theme.?.GetStyle(name) == null) {
        try ui.Note(try std.fmt.allocPrint(ui.mEngineContext.ProgramScratch(), "\"{s}\" isn't a style in the theme", .{name}));
    }
    //the whole component, since which style is which depends on its theme
    try ui.Choice(self, "Style", styles, &STYLE_ACCESS, .{ .Rebuilds = true });
}

/// The style as its place among its theme's, read from the whole component. One the theme hasn't got, or none, is past
/// the end, which the dropdown shows as no choice
const STYLE_ACCESS = Inspector.Access{
    .Read = struct {
        fn Read(field: *anyopaque) Inspector.Value {
            const self: *const StyleComponent = @ptrCast(@alignCast(field));
            const none = std.math.maxInt(usize);
            const theme = self.LoadedTheme() orelse return .{ .Choice = none };
            return .{ .Choice = theme.mStyles.getIndex(self.mStyle.items) orelse none };
        }
    }.Read,
    .Write = struct {
        fn Write(_: *EngineContext, keep_allocator: std.mem.Allocator, field: *anyopaque, written: Inspector.Value) anyerror!void {
            const self: *StyleComponent = @ptrCast(@alignCast(field));
            const theme = self.LoadedTheme() orelse return;
            if (written.Choice >= theme.mStyles.count()) return;
            const name = theme.mStyles.keys()[written.Choice];
            try self.mStyle.ensureTotalCapacity(keep_allocator, name.len);
            self.mStyle.clearRetainingCapacity();
            self.mStyle.appendSliceAssumeCapacity(name);
        }
    }.Write,
};

/// The names of the styles there are to pick from as one number, 0 while its theme isn't read in: changes when one is
/// added, renamed or deleted, for a panel to know its dropdown is out of date
pub fn StylesHash(self: *const StyleComponent) u64 {
    const theme = self.LoadedTheme() orelse return 0;
    var hasher = std.hash.Wyhash.init(1);
    for (theme.mStyles.keys()) |name| {
        hasher.update(name);
        hasher.update(&.{0});
    }
    return hasher.final();
}

/// The theme the style is looked up in, null if it isn't read in. On an element, its handle has the asset manager even
/// with no theme set (ECSObject.AddComponent)
fn LoadedTheme(self: *const StyleComponent) ?*const ThemeAsset {
    const asset_manager = self.mTheme.mManager;
    const engine_context: *EngineContext = @alignCast(@fieldParentPtr("mAssetManager", asset_manager));
    const theme = if (self.mTheme.IsIDValid()) self.mTheme.mID else engine_context.mUITheme.mTheme.mID;
    return asset_manager.GetLoadedAsset(ThemeAsset, theme);
}

const Json = JsonUtils.JsonFields(StyleComponent, .{
    .Theme = "mTheme",
    .Style = "mStyle",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
