const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const PathType = @import("../../ECSManagers/AManager.zig").PathType;
const Vec4 = @import("../../Math/MathTypes.zig").Vec4;
const TextAsset = @import("TextAsset.zig");
const ThemeAsset = @This();

pub const Name: []const u8 = "ThemeAsset";

/// The colors one part of an element takes in each state its entity can be in (see StyleSystem). A state left null
/// takes the Normal color, and Normal left null leaves that part of the entity alone
pub const StateColors = struct {
    Normal: ?Vec4(f32) = null,
    Hovered: ?Vec4(f32) = null,
    Pressed: ?Vec4(f32) = null,
    Focused: ?Vec4(f32) = null,
    Selected: ?Vec4(f32) = null,
    Disabled: ?Vec4(f32) = null,
};

/// A theme's sizes (BorderWidth, CornerRadius, FontSize) are in overlay units, about a pixel each. In a game scene one
/// of them is this many world units, so text at a theme's usual 16 is one world unit tall (StyleSystem.ThemeUnit)
pub const GAME_LAYER_UNIT: f32 = 1.0 / 16.0;

/// In a game's overlay (one that scales with the screen, 1080 units tall) one of a theme's sizes is this many overlay
/// units, so text at a theme's usual 16 starts at 48, menu sized instead of editor sized (StyleSystem.ThemeUnit)
pub const GAME_OVERLAY_UNIT: f32 = 3.0;

/// How an element with this style (StyleComponent) looks. Everything is optional: whatever a style leaves out is left
/// as the entity has it
pub const Style = struct {
    /// the entity's quad
    Background: StateColors = .{},
    /// the band around the edge of the quad, BorderWidth wide
    Border: StateColors = .{},
    /// the entity's text
    Text: StateColors = .{},
    BorderWidth: ?f32 = null,
    /// every corner of the quad rounded by this much
    CornerRadius: ?f32 = null,
    /// the text's font. uninit leaves it as it is
    Font: AssetHandle = .uninit,
    FontSize: ?f32 = null,

    /// This style laid over `under`: what this one leaves out, down to a single state's color, is the other's. Holds no
    /// font of its own
    pub fn Over(self: Style, under: Style) Style {
        var style = self;
        const states = @typeInfo(StateColors).@"struct".field_names;
        inline for (.{ "Background", "Border", "Text" }) |part| {
            inline for (states) |state| {
                if (@field(@field(style, part), state) == null) @field(@field(style, part), state) = @field(@field(under, part), state);
            }
        }
        if (!style.Font.IsIDValid()) style.Font = under.Font;
        inline for (.{ "BorderWidth", "CornerRadius", "FontSize" }) |size| {
            if (@field(style, size) == null) @field(style, size) = @field(under, size);
        }
        return style;
    }
};

/// A theme file (.imtheme, JSON): a set of named styles that UI elements pick from by name. One theme is current at a
/// time (UIManager.SetTheme), and a theme file changed on disk is read again while the engine runs. E.g.
///     { "Styles": { "Button": { "Background": { "Normal": [0.25, 0.27, 0.36, 1], "Hovered": [0.38, 0.4, 0.54, 1] },
///                               "CornerRadius": 4,
///                               "Font": { "Path": "src/.../ChironGoRoundTC-Bold.ttf", "PathType": "Eng" } } } }
/// Colors are [r, g, b, a] from 0 to 1. A font's path is relative to the engine (Eng) or to the project (Prj)
mStyles: std.StringArrayHashMapUnmanaged(Style) = .empty,

//what the file holds, before its fonts are turned into asset handles
const FileColors = struct {
    Normal: ?[4]f32 = null,
    Hovered: ?[4]f32 = null,
    Pressed: ?[4]f32 = null,
    Focused: ?[4]f32 = null,
    Selected: ?[4]f32 = null,
    Disabled: ?[4]f32 = null,
};
const FileFont = struct {
    Path: []const u8,
    PathType: PathType = .Eng,
};
const FileStyle = struct {
    Background: FileColors = .{},
    Border: FileColors = .{},
    Text: FileColors = .{},
    BorderWidth: ?f32 = null,
    CornerRadius: ?f32 = null,
    Font: ?FileFont = null,
    FontSize: ?f32 = null,
};
const File = struct {
    Styles: std.json.ArrayHashMap(FileStyle) = .{},
};

pub fn Init(self: *ThemeAsset, engine_context: *EngineContext, _: []const u8, rel_path: []const u8, asset_file: std.Io.File) !void {
    var file_reader = asset_file.reader(engine_context.Io(), &.{});
    const contents = try file_reader.interface.allocRemaining(engine_context.Scratch(), .unlimited);
    //what it holds is its array's, which frees it
    const keep_allocator = engine_context.mAssetManager.KeepFor(ThemeAsset);
    self.FromJson(engine_context, keep_allocator, contents) catch |err| {
        std.log.err("Theme {s} could not be read: {s}", .{ rel_path, @errorName(err) });
        self.Deinit(engine_context, keep_allocator);
        return error.AssetInitFailed;
    };
    self.StartFonts(engine_context);
}

/// Starts loading every font the theme's styles use, so they are there soon after the theme. A text is drawn in the default
/// font until then
fn StartFonts(self: *ThemeAsset, engine_context: *EngineContext) void {
    for (self.mStyles.values()) |style| {
        if (!style.Font.IsIDValid()) continue;
        engine_context.mAssetManager.StartLoading(engine_context, TextAsset, style.Font.mID) catch |err| {
            std.log.err("A theme font could not be loaded: {s}", .{@errorName(err)});
        };
    }
}

/// Returns once the fonts are there, for a program that is starting. One that can't be read is logged and left to the text
/// drawing it
pub fn WaitForFonts(self: *const ThemeAsset, engine_context: *EngineContext) void {
    for (self.mStyles.values()) |style| {
        if (!style.Font.IsIDValid()) continue;
        _ = style.Font.GetAsset(engine_context, TextAsset, .Now) catch |err| {
            std.log.err("A theme font could not be read: {s}", .{@errorName(err)});
        };
    }
}

/// Reads a theme's styles from the text of a theme file, what they hold taken from `keep_allocator`: the one Deinit
/// is given
pub fn FromJson(self: *ThemeAsset, engine_context: *EngineContext, keep_allocator: std.mem.Allocator, contents: []const u8) !void {
    const file = try std.json.parseFromSliceLeaky(File, engine_context.Scratch(), contents, .{});

    var iter = file.Styles.map.iterator();
    while (iter.next()) |entry| {
        const file_style = entry.value_ptr.*;
        var style = Style{
            .Background = ToStateColors(file_style.Background),
            .Border = ToStateColors(file_style.Border),
            .Text = ToStateColors(file_style.Text),
            .BorderWidth = file_style.BorderWidth,
            .CornerRadius = file_style.CornerRadius,
            .FontSize = file_style.FontSize,
        };
        if (file_style.Font) |font| {
            style.Font = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = font.Path, .path_type = font.PathType } });
        }
        errdefer style.Font.ReleaseAsset();

        const name = try keep_allocator.dupe(u8, entry.key_ptr.*);
        errdefer keep_allocator.free(name);
        try self.mStyles.put(keep_allocator, name, style);
    }
}

pub fn Deinit(self: *ThemeAsset, _: *EngineContext, keep_allocator: std.mem.Allocator) void {
    var iter = self.mStyles.iterator();
    while (iter.next()) |entry| {
        entry.value_ptr.Font.ReleaseAsset();
        keep_allocator.free(entry.key_ptr.*);
    }
    self.mStyles.deinit(keep_allocator);
}

/// A copy that holds its fonts itself, for the theme window to edit (EditorPanels/ThemeEditorPanel.zig)
pub fn Clone(self: *const ThemeAsset, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) !ThemeAsset {
    var copy: ThemeAsset = .{};
    errdefer copy.Deinit(engine_context, keep_allocator);
    for (self.mStyles.keys(), self.mStyles.values()) |name, style| try copy.AddStyle(keep_allocator, name, style);
    return copy;
}

/// Adds a style after the others, holding its font itself. The theme can't have one called `name` already
pub fn AddStyle(self: *ThemeAsset, keep_allocator: std.mem.Allocator, name: []const u8, style: Style) !void {
    std.debug.assert(!self.mStyles.contains(name));
    const kept_name = try keep_allocator.dupe(u8, name);
    errdefer keep_allocator.free(kept_name);
    try self.mStyles.put(keep_allocator, kept_name, style);
    style.Font.RetainAsset();
}

/// Renames the style at `index`, which stays where it is among the others. No other can be called `name`
pub fn RenameStyle(self: *ThemeAsset, keep_allocator: std.mem.Allocator, index: usize, name: []const u8) !void {
    const old_name = self.mStyles.keys()[index];
    if (std.mem.eql(u8, old_name, name)) return;
    std.debug.assert(!self.mStyles.contains(name));
    self.mStyles.setKey(index, try keep_allocator.dupe(u8, name));
    keep_allocator.free(old_name);
}

pub fn RemoveStyle(self: *ThemeAsset, keep_allocator: std.mem.Allocator, index: usize) void {
    const name = self.mStyles.keys()[index];
    self.mStyles.values()[index].Font.ReleaseAsset();
    self.mStyles.orderedRemoveAt(index);
    keep_allocator.free(name);
}

/// The theme as the text of a theme file, what FromJson reads: each style with only the options it has set, a color to
/// a line
pub fn ToJson(self: *const ThemeAsset, allocator: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "{\n  \"Styles\": {");
    for (self.mStyles.keys(), self.mStyles.values(), 0..) |name, *style, i| {
        try out.print(allocator, "{s}\n    {f}: {{", .{ if (i > 0) "," else "", std.json.fmt(name, .{}) });
        var options: usize = 0;
        const fields = @typeInfo(Style).@"struct";
        inline for (fields.field_types, fields.field_names) |field_type, option| {
            const value = &@field(style, option);
            if (IsSet(value.*)) {
                try out.print(allocator, "{s}\n      \"{s}\": ", .{ if (options > 0) "," else "", option });
                options += 1;
                switch (field_type) {
                    StateColors => try WriteColors(&out, allocator, value),
                    AssetHandle => {
                        const file = value.GetFileMetaData();
                        try out.print(allocator, "{{ \"Path\": {f}, \"PathType\": \"{s}\" }}", .{ std.json.fmt(file.mRelPath.items, .{}), @tagName(file.mPathType) });
                    },
                    ?f32 => try out.print(allocator, "{d}", .{value.*.?}),
                    else => @compileError("Not a kind of style option that is written: " ++ @typeName(field_type)),
                }
            }
        }
        try out.appendSlice(allocator, if (options > 0) "\n    }" else "}");
    }
    try out.appendSlice(allocator, if (self.mStyles.count() > 0) "\n  }\n}\n" else "}\n}\n");
    return try out.toOwnedSlice(allocator);
}

fn WriteColors(out: *std.ArrayList(u8), allocator: std.mem.Allocator, colors: *const StateColors) !void {
    try out.append(allocator, '{');
    var states: usize = 0;
    inline for (@typeInfo(StateColors).@"struct".field_names) |state| {
        if (@field(colors, state)) |color| {
            try out.print(allocator, "{s}\n        \"{s}\": [{d}, {d}, {d}, {d}]", .{ if (states > 0) "," else "", state, color.x, color.y, color.z, color.w });
            states += 1;
        }
    }
    try out.appendSlice(allocator, "\n      }");
}

/// Whether a style's option says anything: an option left out leaves the entity as it is
fn IsSet(option: anytype) bool {
    switch (@TypeOf(option)) {
        AssetHandle => return option.IsIDValid(),
        StateColors => {
            inline for (@typeInfo(StateColors).@"struct".field_names) |state| {
                if (@field(option, state) != null) return true;
            }
            return false;
        },
        else => return option != null,
    }
}

/// The style called `name`, null if the theme has none by that name
pub fn GetStyle(self: *const ThemeAsset, name: []const u8) ?*const Style {
    return self.mStyles.getPtr(name);
}

fn ToStateColors(colors: FileColors) StateColors {
    return .{
        .Normal = ToColor(colors.Normal),
        .Hovered = ToColor(colors.Hovered),
        .Pressed = ToColor(colors.Pressed),
        .Focused = ToColor(colors.Focused),
        .Selected = ToColor(colors.Selected),
        .Disabled = ToColor(colors.Disabled),
    };
}

fn ToColor(color: ?[4]f32) ?Vec4(f32) {
    const c = color orelse return null;
    return .{ .x = c[0], .y = c[1], .z = c[2], .w = c[3] };
}
