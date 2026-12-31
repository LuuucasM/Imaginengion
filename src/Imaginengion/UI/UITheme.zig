//! The theme styled UI takes its looks from when it names no theme file of its own (StyleSystem), and the white texture it is
//! filled with. Files, so there is one of each for every world: what is UI and in a world is that world's UIManager's.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const EngineFiles = @import("../GameBuild/EngineFiles.zig");
const Tracy = @import("../Core/Tracy.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ThemeAsset = @import("../ECSComponents/AComponents.zig").ThemeAsset;
const Texture2D = @import("../ECSComponents/AComponents.zig").Texture2D;

const UITheme = @This();

/// The editor's theme until another is picked
pub const DEFAULT_THEME_PATH = EngineFiles.DEFAULT_THEME;
/// What styled quads and text with no texture of their own fill with (see StyleSystem): plain white, so their color is
/// the theme's alone
pub const PLAIN_TEXTURE_PATH = EngineFiles.PLAIN_TEXTURE;

pub const empty: UITheme = .{};

/// The current theme. uninit until something asks for it, and then the engine's default if no other has been picked
/// (Editor > UI Theme..., for the session)
mTheme: AssetHandle = .uninit,
/// A theme laid over the current one for the editor's own UI, never a game's: a style it has takes the place of the
/// current theme's, and what it leaves out stays. uninit for none (the editor has one while a game plays)
mOver: AssetHandle = .uninit,
/// The white texture styled shapes fill with (PLAIN_TEXTURE_PATH), loaded the first time it is needed
mPlainTexture: AssetHandle = .uninit,

pub fn Deinit(self: *UITheme) void {
    self.mTheme.ReleaseAsset();
    self.mOver.ReleaseAsset();
    self.mPlainTexture.ReleaseAsset();
    self.* = .empty;
}

/// Makes `theme` the current theme, taking over the reference the handle holds. uninit goes back to the engine's
/// default
pub fn Set(self: *UITheme, theme: AssetHandle) void {
    self.mTheme.ReleaseAsset();
    self.mTheme = theme;
}

/// Lays `theme` over the current theme, taking over the reference the handle holds. uninit takes away the one there is
pub fn SetOver(self: *UITheme, theme: AssetHandle) void {
    self.mOver.ReleaseAsset();
    self.mOver = theme;
}

/// Reads the current theme (and so its fonts, see ThemeAsset) and the plain texture now, for a program to call while it
/// starts: left to the first frame that needs them, that frame waits on reading them
pub fn Load(self: *UITheme, engine_context: *EngineContext) void {
    const zone = Tracy.ZoneInit("UITheme::Load", @src());
    defer zone.Deinit();
    if (self.Current(engine_context)) |theme| {
        const fonts = theme.*;
        fonts.WaitForFonts(engine_context);
    }
    const plain_texture = self.PlainTexture(engine_context);
    if (plain_texture.IsIDValid()) _ = plain_texture.GetAsset(engine_context, Texture2D, .Now) catch |err| {
        std.log.err("The plain UI texture could not be read: {s}", .{@errorName(err)});
    };
}

/// Whether the current theme is read in: not before the first time, nor once its file changed until Current reads it again
pub fn IsLoaded(self: *const UITheme, engine_context: *EngineContext) bool {
    return self.mTheme.IsIDValid() and engine_context.mAssetManager.IsLoaded(ThemeAsset, self.mTheme.mID);
}

/// The current theme, loading the engine's default the first time if no other was set. Null if it can't be read, and
/// then nothing is styled
pub fn Current(self: *UITheme, engine_context: *EngineContext) ?*ThemeAsset {
    if (!self.mTheme.IsIDValid()) {
        self.mTheme = engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = DEFAULT_THEME_PATH, .path_type = .Eng } }) catch |err| {
            std.log.err("The default theme could not be found: {s}", .{@errorName(err)});
            return null;
        };
    }
    return self.mTheme.GetAsset(engine_context, ThemeAsset, .Now) catch null;
}

/// Whether the theme laid over the current one is read in, as IsLoaded
pub fn IsOverLoaded(self: *const UITheme, engine_context: *EngineContext) bool {
    return self.mOver.IsIDValid() and engine_context.mAssetManager.IsLoaded(ThemeAsset, self.mOver.mID);
}

/// The theme laid over the current one, read in if it isn't. Null if there is none, or it can't be read
pub fn CurrentOver(self: *UITheme, engine_context: *EngineContext) ?*ThemeAsset {
    if (!self.mOver.IsIDValid()) return null;
    return self.mOver.GetAsset(engine_context, ThemeAsset, .Now) catch null;
}

/// The white texture styled shapes fill with, loaded the first time. uninit if it can't be found, and then they are left
/// with the engine's default texture
pub fn PlainTexture(self: *UITheme, engine_context: *EngineContext) AssetHandle {
    if (!self.mPlainTexture.IsIDValid()) {
        self.mPlainTexture = engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = PLAIN_TEXTURE_PATH, .path_type = .Eng } }) catch |err| {
            std.log.err("The plain UI texture could not be found: {s}", .{@errorName(err)});
            return .uninit;
        };
    }
    return self.mPlainTexture;
}
