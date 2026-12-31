//! Styles: what a UI element's StyleComponent names, out of its theme file or the editor's theme (ThemeAsset.zig), written into its
//! entity's quad and text. Part of the UIManager. Only the elements marked with StyleDirtyTag are restyled, when
//! something their style depends on changes (UIManager.MarkStyleDirty), and every one of them when the theme is new
//! or read again: a frame where the pointer moves onto a button restyles that button, not the whole UI. So a color
//! written into a styled entity by something else stays until its state next changes. The colors follow the state the entity is in, read from
//! its tags, highest first: disabled (it or anything it is inside has DisabledTag), pressed, hovered, focused, selected,
//! and otherwise normal. A state the style has no color for takes the normal one.
//! While a drag source it takes is carried, a styled drop target also shows the border of its theme's "DropTarget" style:
//! the Normal color, or the Hovered one while the source is held over it.
//! A styled quad or text with no texture of its own is filled plain, with a white texture, so its color is the theme's
//! alone: left with none, the renderer would fill it with the engine's default texture. Whatever a style leaves out is
//! left as the entity has it.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const ThemeAsset = @import("../ECSComponents/Asset/ThemeAsset.zig");
const Texture2D = @import("../ECSComponents/Asset/Texture2D.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Vec4 = @import("../Math/MathTypes.zig").Vec4;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const PressedTag = EntityComponents.PressedTag;
const HoveredTag = EntityComponents.HoveredTag;
const FocusedTag = EntityComponents.FocusedTag;
const SelectedTag = EntityComponents.SelectedTag;
const DropHoverTag = EntityComponents.DropHoverTag;
const DropReadyTag = EntityComponents.DropReadyTag;
const DropTargetComponent = EntityComponents.DropTargetComponent;
const StyleComponent = @import("../ECSComponents/UIComponents.zig").StyleComponent;
const StyleDirtyTag = @import("../ECSComponents/UIComponents.zig").StyleDirtyTag;
const DisabledTag = EntityComponents.DisabledTag;
const GameLayerTag = EntityComponents.GameLayerTag;
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const UIManager = @import("UIManager.zig");

const StyleSystem = @This();

/// The state an entity is in, as far as its colors go
pub const State = enum { Normal, Hovered, Pressed, Focused, Selected, Disabled };

/// The tags an entity's look is read from (StateOf, ApplyDropBorder): adding or removing one has it styled again.
/// DisabledTag has everything inside it styled again too
pub const StateTags = [_]type{ PressedTag, HoveredTag, FocusedTag, SelectedTag, DisabledTag, DropHoverTag, DropReadyTag };

/// The style in a theme that says what a drop target's border looks like during a drag. A theme without one shows none
const DROP_TARGET_STYLE = "DropTarget";

/// Whether `component_type` is one of StateTags
pub fn IsStateTag(comptime component_type: type) bool {
    inline for (StateTags) |tag| {
        if (component_type == tag) return true;
    }
    return false;
}

pub const empty: StyleSystem = .{};

/// The style names already warned about as missing from the theme, so a typo is logged once and not every frame
mWarned: std.StringHashMapUnmanaged(void) = .empty,
/// The theme files styles were taken from, besides the editor's, since everything was last styled: when one of them is
/// read again after its file changed, everything is styled again (ThemesReread)
mThemesUsed: std.ArrayList(AssetHandle.Type) = .empty,

pub fn Deinit(self: *StyleSystem, keep_allocator: std.mem.Allocator) void {
    self.ClearWarnings(keep_allocator);
    self.mWarned.deinit(keep_allocator);
    self.mThemesUsed.deinit(keep_allocator);
}

/// Whether a theme file a style was taken from is no longer read in, because its file changed (or it is gone): its
/// styles have to be taken again
pub fn ThemesReread(self: *const StyleSystem, engine_context: *EngineContext) bool {
    for (self.mThemesUsed.items) |theme_id| {
        if (!engine_context.mAssetManager.IsLoaded(ThemeAsset, theme_id)) return true;
    }
    return false;
}

/// Forgets which missing styles were warned about, e.g. once another theme is current
pub fn ClearWarnings(self: *StyleSystem, keep_allocator: std.mem.Allocator) void {
    var iter = self.mWarned.keyIterator();
    while (iter.next()) |key| keep_allocator.free(key.*);
    self.mWarned.clearRetainingCapacity();
}

/// Once a frame, before layout (a font changing changes sizes): every styled element marked dirty has
/// its entity take its style out of its theme file, or out of `theme` (the editor's) with `over` laid over it if it names
/// none, and is no longer marked. `restyle_all` for every styled element instead, for a theme that is new or was just read again
pub const Update = struct {
    pub const Name = "StyleUpdate";

    pub fn Run(engine_context: *EngineContext, self: *StyleSystem, theme: *const ThemeAsset, over: ?*const ThemeAsset, plain_texture: AssetHandle, restyle_all: bool) !void {
        const ui_manager = self.UI();
        var elements = if (restyle_all)
            try ui_manager.Elements(engine_context.Scratch(), StyleComponent)
        else
            try ui_manager.Elements(engine_context.Scratch(), StyleDirtyTag);
        //every styled element is about to say which theme it takes its style from
        if (restyle_all) self.mThemesUsed.clearRetainingCapacity();
        //one no entity has taken yet is skipped, and stays marked until one does
        while (elements.Next()) |owned| {
            const element = owned.Element;
            const entity = owned.Owner;
            try element.SetTag(engine_context, StyleDirtyTag, false);

            const style_component = element.GetComponent(StyleComponent) orelse continue;
            const name = style_component.mStyle.items;
            //none picked yet
            if (name.len == 0) continue;
            const own_theme = try self.ThemeOf(engine_context, style_component.*);
            const style_theme = own_theme orelse theme;
            const style_over = if (own_theme == null) over else null;
            const style = LookUp(style_theme, style_over, name) orelse {
                try self.WarnMissing(ui_manager.Keep(), name);
                continue;
            };
            try Apply(engine_context, entity, style, plain_texture);
            ApplyDropBorder(entity, style, LookUp(style_theme, style_over, DROP_TARGET_STYLE));
            //by the end of this pass, so next frame it is no longer styled
            if (style_component.mOnce) try element.RemoveComponent(engine_context, StyleComponent);
        }
    }
};

/// The style called `name` out of `theme`, with the one out of `over` laid over it. Null if neither has one
fn LookUp(theme: *const ThemeAsset, over: ?*const ThemeAsset, name: []const u8) ?ThemeAsset.Style {
    const under = theme.GetStyle(name);
    const top = (if (over) |over_theme| over_theme.GetStyle(name) else null) orelse return if (under) |style| style.* else null;
    return if (under) |style| top.Over(style.*) else top.*;
}

/// The UI this is part of
fn UI(self: *StyleSystem) *UIManager {
    return @fieldParentPtr("mStyleSystem", self);
}

/// The theme file a style names, read in if it isn't yet and remembered as used. Null for a style that names none,
/// which takes the editor's theme, or one that can't be read
fn ThemeOf(self: *StyleSystem, engine_context: *EngineContext, style: StyleComponent) !?*const ThemeAsset {
    if (!style.mTheme.IsIDValid()) return null;
    const theme = style.mTheme.GetAsset(engine_context, ThemeAsset, .Now) catch return null;
    if (std.mem.indexOfScalar(AssetHandle.Type, self.mThemesUsed.items, style.mTheme.mID) == null) {
        try self.mThemesUsed.append(self.UI().Keep(), style.mTheme.mID);
    }
    return theme;
}

/// Gives a surface with no texture of its own the plain one, sampled only at its middle, so the edges of the texture
/// manager's slot it is in never blend in
pub fn FillPlain(texture: *AssetHandle, tex_options: *Texture2D.TexOptions, plain_texture: AssetHandle) void {
    if (texture.IsIDValid() or !plain_texture.IsIDValid()) return;
    plain_texture.RetainAsset();
    texture.* = plain_texture;
    tex_options.mTextureUV0 = .{ .x = 0.5, .y = 0.5 };
    tex_options.mTextureUV1 = .{ .x = 0.5, .y = 0.5 };
}

/// The state `entity` is in, from its tags
pub fn StateOf(entity: Entity) State {
    if (PointerSystem.IsDisabled(entity)) return .Disabled;
    if (entity.HasComponent(PressedTag)) return .Pressed;
    if (entity.HasComponent(HoveredTag)) return .Hovered;
    if (entity.HasComponent(FocusedTag)) return .Focused;
    if (entity.HasComponent(SelectedTag)) return .Selected;
    return .Normal;
}

/// Writes `style`, for the state `entity` is in, into its surface, and its shape or text. A surface with no texture of
/// its own is given `plain_texture` (a white one) to fill with, unless that is uninit. A shape's surface takes the
/// background and border colors, a text's the text color
pub fn Apply(engine_context: *EngineContext, entity: Entity, style: ThemeAsset.Style, plain_texture: AssetHandle) !void {
    const state = StateOf(entity);
    //the style's sizes are in overlay units
    const unit = ThemeUnit(entity);
    const surface = entity.GetComponentMut(SurfaceComponent);
    if (surface) |surf| FillPlain(&surf.mTexture, &surf.mTexOptions, plain_texture);

    if (entity.GetComponentMut(ShapeComponent)) |shape| {
        if (surface) |surf| {
            if (ColorFor(style.Background, state)) |color| surf.mTexOptions.mColor = color;
            if (ColorFor(style.Border, state)) |color| surf.mBorderColor = color;
            if (style.BorderWidth) |width| surf.mBorderWidth = width * unit;
        }
        if (style.CornerRadius) |size| {
            const radius = size * unit;
            if (shape.GetQuadMut()) |quad| quad.CornerRadii = .{ .x = radius, .y = radius, .z = radius, .w = radius };
        }
    }

    if (entity.GetComponentMut(TextComponent)) |text| {
        if (surface) |surf| {
            if (ColorFor(style.Text, state)) |color| surf.mTexOptions.mColor = color;
        }
        //a different font or size is a different size of text, which layout has to fit again
        var resized = false;
        if (style.Font.IsIDValid() and text.mTextAssetHandle.mID != style.Font.mID) {
            text.mTextAssetHandle.ReleaseAsset();
            text.mTextAssetHandle = style.Font;
            text.mTextAssetHandle.RetainAsset();
            resized = true;
        }
        if (style.FontSize) |theme_size| {
            const size = theme_size * unit;
            if (text.mFontSize != size) {
                text.mFontSize = size;
                resized = true;
            }
        }
        if (resized) try entity.MarkLayoutDirty(engine_context);
    }
}

/// A drop target's border while what is carried can be dropped on it, `target_style`'s, and its own style's again once it
/// can't
fn ApplyDropBorder(entity: Entity, style: ThemeAsset.Style, target_style: ?ThemeAsset.Style) void {
    if (!entity.HasComponent(DropTargetComponent)) return;
    const drop_style = target_style orelse return;
    const surface = entity.GetComponentMut(SurfaceComponent) orelse return;
    const unit = ThemeUnit(entity);
    if (!entity.HasComponent(DropReadyTag)) {
        surface.mBorderWidth = (style.BorderWidth orelse 0) * unit;
        return;
    }
    const hover_color = if (entity.HasComponent(DropHoverTag)) drop_style.Border.Hovered else null;
    if (hover_color orelse drop_style.Border.Normal) |color| surface.mBorderColor = color;
    surface.mBorderWidth = (drop_style.BorderWidth orelse 0) * unit;
}

/// How many of `entity`'s own units one of a theme's sizes is: ThemeAsset.GAME_LAYER_UNIT in a game scene, in world
/// units, ThemeAsset.GAME_OVERLAY_UNIT in an overlay that scales with the screen (a game's), and one in an overlay of
/// constant pixel size (the editor's), whose units are the theme's
pub fn ThemeUnit(entity: Entity) f32 {
    if (entity.HasComponent(GameLayerTag)) return ThemeAsset.GAME_LAYER_UNIT;
    return switch (entity.mManager.mOverlayScaleMode) {
        .ScaleWithScreen => ThemeAsset.GAME_OVERLAY_UNIT,
        .ConstantPixelSize => 1,
    };
}

/// The color for `state`, the normal one if it has none, or null if it hasn't that either
pub fn ColorFor(colors: ThemeAsset.StateColors, state: State) ?Vec4(f32) {
    const for_state = switch (state) {
        .Normal => colors.Normal,
        .Hovered => colors.Hovered,
        .Pressed => colors.Pressed,
        .Focused => colors.Focused,
        .Selected => colors.Selected,
        .Disabled => colors.Disabled,
    };
    return for_state orelse colors.Normal;
}

fn WarnMissing(self: *StyleSystem, keep_allocator: std.mem.Allocator, name: []const u8) !void {
    if (self.mWarned.contains(name)) return;
    std.log.warn("No style called '{s}' in its theme", .{name});
    try self.mWarned.put(keep_allocator, try keep_allocator.dupe(u8, name), {});
}
