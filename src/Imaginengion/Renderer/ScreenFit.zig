//! How a game's cameras fit the window, whatever shape the window is. The game is made for one screen shape (16:9 to
//! start with), and everything inside that shape is always shown: a window of another shape never cuts any of it off.
//! What fills the rest of the window is the game's choice:
//!   - ShowMoreWorld: the camera takes in more of the world around the game's shape, above and below it in a narrower
//!     window, to the sides in a wider one. For games where seeing more is harmless, like a single player RPG on an
//!     ultrawide monitor
//!   - BlackBars: the picture is the game's shape, with black around it, so every window shows exactly the same. For
//!     games where seeing more would be an advantage
//! A camera's FOV is what it takes in from top to bottom when the window is exactly the game's shape.
//!
//! Only the game's own cameras fit: the editor's camera, and the views of templates, draw at whatever shape they are
//! given. Kept per project, in ProjectSettings/Screen.json (see Project.zig)
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");

const ScreenFit = @This();

/// What fills a window that isn't the game's shape
pub const ExtraSpace = enum {
    ShowMoreWorld,
    BlackBars,
};

/// The most a side of the game's shape is, so the shape stays a sensible ratio
pub const MAX_SIDE: u32 = 1000;

const DEFAULT_WIDTH: u32 = 16;
const DEFAULT_HEIGHT: u32 = 9;

/// The game's screen shape, as whole numbers: 16 by 9 is 16:9
mShapeWidth: u32 = DEFAULT_WIDTH,
mShapeHeight: u32 = DEFAULT_HEIGHT,
mExtraSpace: ExtraSpace = .ShowMoreWorld,
/// Goes up whenever a setting changes, so what shows the settings can tell it has to show them again
mVersion: u32 = 0,

/// A camera's view once fitted to what it is drawn into
pub const Fitted = struct {
    /// The size in pixels of the picture: all of what it is drawn into, or with BlackBars the part of it that is the
    /// game's shape
    Width: usize,
    Height: usize,
    /// How much wider than its FOV the camera looks, the tangent of half its FOV times this: 1 when the picture is
    /// the game's shape or wider, more when it is narrower, so the whole of the game's shape still fits across
    FovScale: f32,
};

/// The game's shape, width over height
pub fn Aspect(self: ScreenFit) f32 {
    return @as(f32, @floatFromInt(self.mShapeWidth)) / @as(f32, @floatFromInt(self.mShapeHeight));
}

/// A camera's view fitted to a target `width` by `height` pixels
pub fn Fit(self: ScreenFit, width: usize, height: usize) Fitted {
    if (width == 0 or height == 0) return .{ .Width = width, .Height = height, .FovScale = 1 };
    const shape = self.Aspect();
    const target = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(height));
    return switch (self.mExtraSpace) {
        //narrower than the game's shape: as wide as the shape's width, so more shows above and below
        .ShowMoreWorld => .{ .Width = width, .Height = height, .FovScale = @max(1, shape / target) },
        .BlackBars => blk: {
            const inner = InnerSize(shape, width, height);
            break :blk .{ .Width = inner[0], .Height = inner[1], .FovScale = 1 };
        },
    };
}

/// The biggest size of `aspect` (width over height) that fits in `width` by `height`, at least a pixel each way
pub fn InnerSize(aspect: f32, width: usize, height: usize) [2]usize {
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    if (w / h > aspect) {
        return .{ @max(1, @min(width, @as(usize, @intFromFloat(@round(h * aspect))))), height };
    }
    return .{ width, @max(1, @min(height, @as(usize, @intFromFloat(@round(w / aspect))))) };
}

/// Where a picture of `inner` size goes in an `outer` area to fill as much of it as it can at its own shape: centered,
/// scaled by Scale, from the area's top left corner by X and Y. In the area's own units
pub const Placement = struct {
    X: f32,
    Y: f32,
    Scale: f32,
};

pub fn Place(inner_width: f32, inner_height: f32, outer_width: f32, outer_height: f32) Placement {
    if (inner_width <= 0 or inner_height <= 0) return .{ .X = 0, .Y = 0, .Scale = 1 };
    const scale = @min(outer_width / inner_width, outer_height / inner_height);
    return .{
        .X = (outer_width - inner_width * scale) / 2,
        .Y = (outer_height - inner_height * scale) / 2,
        .Scale = scale,
    };
}

/// Where a picture goes in a window, in whole pixels
pub const WindowRect = struct {
    X: u32,
    Y: u32,
    Width: u32,
    Height: u32,
    /// it fills the window, so nothing around it needs clearing: a picture within a pixel of the window's shape
    /// (rounding, or the window mid resize) is stretched over all of it, rather than leaving a line of black at its edge
    Covers: bool,
};

/// Where a `width` by `height` picture goes in a `window_width` by `window_height` window: centered and as big as fits at
/// its own shape (Place), rounded to pixels and kept inside the window. What is around it is the black bars
pub fn InWindow(width: u32, height: u32, window_width: u32, window_height: u32) WindowRect {
    const placed = Place(@floatFromInt(width), @floatFromInt(height), @floatFromInt(window_width), @floatFromInt(window_height));
    const x: u32 = @min(window_width, @as(u32, @intFromFloat(@round(placed.X))));
    const y: u32 = @min(window_height, @as(u32, @intFromFloat(@round(placed.Y))));
    const w: u32 = @min(window_width - x, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(width)) * placed.Scale))));
    const h: u32 = @min(window_height - y, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(height)) * placed.Scale))));
    if (w + 1 >= window_width and h + 1 >= window_height) return .{ .X = 0, .Y = 0, .Width = window_width, .Height = window_height, .Covers = true };
    return .{ .X = x, .Y = y, .Width = w, .Height = h, .Covers = false };
}

/// Sets the game's shape. A side of 0 becomes 1, one over MAX_SIDE becomes MAX_SIDE
pub fn SetShape(self: *ScreenFit, width: u32, height: u32) void {
    const w = std.math.clamp(width, 1, MAX_SIDE);
    const h = std.math.clamp(height, 1, MAX_SIDE);
    if (w == self.mShapeWidth and h == self.mShapeHeight) return;
    self.mShapeWidth = w;
    self.mShapeHeight = h;
    self.mVersion +%= 1;
}

pub fn SetExtraSpace(self: *ScreenFit, extra_space: ExtraSpace) void {
    if (extra_space == self.mExtraSpace) return;
    self.mExtraSpace = extra_space;
    self.mVersion +%= 1;
}

//=========================================== PROJECT SETTINGS ===========================================

pub const ProjectSettingsName = "Screen";

const SettingsFile = struct {
    ShapeWidth: u32 = DEFAULT_WIDTH,
    ShapeHeight: u32 = DEFAULT_HEIGHT,
    ExtraSpace: ExtraSpace = .ShowMoreWorld,
};

pub fn SaveProjectSettings(self: *ScreenFit, _: *EngineContext, write_stream: *std.json.Stringify) !void {
    try write_stream.write(SettingsFile{ .ShapeWidth = self.mShapeWidth, .ShapeHeight = self.mShapeHeight, .ExtraSpace = self.mExtraSpace });
}

/// The settings in the file. What the file doesn't have is a new project's
pub fn LoadProjectSettings(self: *ScreenFit, engine_context: *EngineContext, scanner: *std.json.Scanner) !void {
    try self.ResetProjectSettings(engine_context);
    const settings = try std.json.innerParse(SettingsFile, engine_context.Scratch(), scanner, .{
        .allocate = .alloc_always,
        .max_value_len = std.json.default_max_value_len,
        .ignore_unknown_fields = true,
    });
    self.SetShape(settings.ShapeWidth, settings.ShapeHeight);
    self.SetExtraSpace(settings.ExtraSpace);
}

/// Back to a new project's: 16:9, showing more of the world
pub fn ResetProjectSettings(self: *ScreenFit, _: *EngineContext) !void {
    const version = self.mVersion;
    self.* = .{};
    self.mVersion = version +% 1;
}
//========================================= END PROJECT SETTINGS =========================================
