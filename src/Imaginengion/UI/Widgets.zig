//! Builders for the common widgets: each makes an entity tree out of the primitives (quads, text, layout, styles, and
//! for some a stock script) under a parent, and hands back its root. A widget isn't anything to the engine once it is
//! made: a button is a styled quad with a label, and what it does is whatever script is put on it.
//! Built in code for now, which is easy to test. Once these settle, saving one as a template file is a single call, and
//! templates can take over.
//! Every entity a builder makes inside another sits DEPTH_STEP in front of it. Layout never sets depth, and two shapes at
//! the same depth are the same distance from the camera, where the renderer keeps whichever it finds first: a button's
//! quad could hide behind the panel it is on, a label behind its button.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Player = @import("../ECSObjects/Player.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../ECSObjects/ECSObject.zig");
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const UIManager = @import("UIManager.zig");
const StyleSystem = @import("StyleSystem.zig");
const NumberFieldSystem = @import("NumberFieldSystem.zig");
const ScrollSystem = @import("ScrollSystem.zig");
const WidgetActions = @import("WidgetActions.zig");
const Layout = @import("Layout.zig");
const RectPickerMath = @import("RectPicker.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const AttribComponent = EntityComponents.AttribComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const UIComponents = @import("../ECSComponents/UIComponents.zig");
const NumberFieldComponent = UIComponents.NumberFieldComponent;
const TextInputComponent = UIComponents.TextInputComponent;
const PopupComponent = UIComponents.PopupComponent;
const PopupRefComponent = UIComponents.PopupRefComponent;
const SelectionGroupComponent = UIComponents.SelectionGroupComponent;
const RectPickerComponent = UIComponents.RectPickerComponent;
const FloatingWindowComponent = UIComponents.FloatingWindowComponent;
const UIElementComponent = EntityComponents.UIElementComponent;

/// What a widget is made under: an entity, or the top of a scene
pub const Parent = union(enum) {
    Entity: Entity,
    Scene: Scene,
};

/// The stock widget scripts (EngineAssets/scripts/UI/), each a hook calling one of WidgetActions
pub const StockScript = enum {
    Toggle,
    Select,
    OpenPopup,
    OpenContextMenu,
    ClosePopups,
    Choose,
    ColorField,
    Fold,
    FoldArrow,
    MenuItem,
    Submenu,
    MenuBarMenu,
    Divider,
    Tab,
    Window,
    WindowTitle,
    WindowResize,
    CloseWindow,
    ResetNumber,

    pub fn Path(self: StockScript) []const u8 {
        return switch (self) {
            inline else => |script| "src/Imaginengion/EngineAssets/scripts/UI/" ++ @tagName(script) ++ ".zig",
        };
    }
};

/// The font size widgets' text is made at
pub const TEXT_SIZE: f32 = 16;
/// The room between a button's or row's edge and what is in it
pub const PADDING: f32 = 6;
/// How far in front of its parent each entity a builder makes sits, in its parent's units (canvas units in an overlay).
/// Any step separates them; this one is far too small to see
pub const DEPTH_STEP: f32 = 0.01;
/// A checkbox's box
pub const CHECKBOX_SIZE: f32 = 16;
/// How far in from its box's edges a checkbox's check mark is (AddCheckMark)
pub const CHECK_INSET: f32 = 4;
/// How far in front of the rest of its scene a dropdown's list or a menu is, so it is drawn over what it hangs over:
/// in front of the floating windows too (WidgetActions.WINDOW_DEPTH), as many as a scene is likely to have. The overlay
/// is drawn in perspective, so something this far in front is drawn a little bigger, about 0.3%
pub const POPUP_DEPTH: f32 = 3;
/// How thick a split's divider is: thick enough to grab
pub const DIVIDER_SIZE: f32 = 8;
/// A floating window's title bar's height, and the size of its close button
pub const TITLE_SIZE: f32 = 22;
/// A floating window's resize grip, in its bottom right corner
pub const GRIP_SIZE: f32 = 12;
/// How far in front of its window the resize grip sits: in front of what the window holds, however many levels in
/// (DEPTH_STEP each) and of the content's scrollbar, which runs down the same corner, but under the step to the next
/// window (WidgetActions.WINDOW_DEPTH_STEP)
pub const GRIP_DEPTH: f32 = 0.15;

/// What Split makes
pub const SplitParts = struct {
    /// what goes in the split's parent
    Root: Entity,
    /// left or top
    First: Entity,
    Divider: Entity,
    /// right or bottom
    Second: Entity,
};

/// Which of a split's panes keeps its size as the split's parent changes size
pub const FixedPane = enum { First, Second };

/// What FloatingWindow makes
pub const WindowParts = struct {
    /// the whole window, at the top of its scene
    Window: Entity,
    TitleBar: Entity,
    /// where what is in the window goes
    Content: Entity,
    /// the bottom right corner's grip that dragging resizes the window by
    Grip: Entity,
};
/// A color field's swatch
pub const SWATCH_SIZE: f32 = 20;
/// A folding header's arrow box, and the room a leaf tree node leaves where one would be
pub const ARROW_SIZE: f32 = 16;
/// How far a tree node's children sit in from it
pub const INDENT: f32 = 16;
/// A tree node's colored stripe at the start of its header (TreeNodeOptions.Stripe)
pub const STRIPE_WIDTH: f32 = 4;
/// A checkable menu item's check box
pub const MENU_CHECK_SIZE: f32 = 10;
/// About how tall a menu row is: a line of text (a little more than its font size) and the row's padding. Only for
/// sizing a ScrollingMenu, so being a little off shows part of a row, which hints there is more
pub const MENU_ROW_HEIGHT: f32 = TEXT_SIZE * 1.25 + PADDING;
/// How many choices a dropdown's list shows at once: with more it scrolls
pub const DROPDOWN_ROWS: usize = 12;

/// What TreeNode and CollapsingHeader make
pub const Fold = struct {
    /// a tree node's whole tree, its header and content: what goes in its parent. The header for a collapsing header
    Node: Entity,
    /// the row that is clicked
    Header: Entity,
    /// where what it folds goes. Null for a leaf tree node, which folds nothing
    Content: ?Entity,
    /// the header's arrow, to fold it from code with WidgetActions.Fold. uninit for a leaf
    Arrow: Entity = .uninit,
    /// a tree node's colored stripe, null if it wasn't given one (TreeNodeOptions.Stripe)
    Stripe: ?Entity = null,
};

pub const TreeNodeOptions = struct {
    /// a node with nothing under it: no arrow and no content
    Leaf: bool = false,
    /// whether its content starts out shown
    Open: bool = false,
    /// a thin bar of this color at the start of the header, before the arrow, that no style touches: a mark of what
    /// the row belongs to
    Stripe: ?Vec4(f32) = null,
};

pub const MenuItemOptions = struct {
    /// a shortcut's name shown at the right, e.g. "Ctrl+S". Only shown: the shortcut itself is handled wherever keys are
    Shortcut: ?[]const u8 = null,
    /// a check box at the right, checked with WidgetActions.SetChecked
    Checkable: bool = false,
};

/// The room around a row's content: PADDING at its sides, half that above and below. Fields, buttons in a row, menu rows
const ROW_PADDING = Layout.Padding{ .Left = PADDING, .Right = PADDING, .Top = PADDING / 2, .Bottom = PADDING / 2 };
/// As wide as what it is in, and as tall as what it holds
const FILL_WIDTH = LayoutComponent{ .mWidth = .{ .Fill = 1 } };
/// As big as what it is in both ways
const FILL = LayoutComponent{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 } };

/// Exactly `width` by `height`
fn FixedSize(width: f32, height: f32) LayoutComponent {
    return .{ .mWidth = .{ .Fixed = width }, .mHeight = .{ .Fixed = height } };
}

/// What Box makes an entity out of
const Parts = struct {
    /// a quad shape painted with this surface: a background, a box, a bar. Null for none
    Quad: ?SurfaceComponent = null,
    Layout: LayoutComponent = .{},
    /// its style's name, null for none
    Style: ?[]const u8 = null,
};

/// A new entity under `parent` made of `parts`: what nearly every widget is built from
fn Box(engine_context: *EngineContext, parent: Parent, parts: Parts) !Entity {
    const entity = try NewEntity(engine_context, parent);
    if (parts.Quad) |surface| try AddQuad(engine_context, entity, .{}, surface);
    _ = try entity.AddComponent(engine_context, parts.Layout);
    if (parts.Style) |style| try UIManager.Style(engine_context, entity, style);
    return entity;
}

/// Gives `entity` a quad shape painted with `surface`: every widget's background, box and bar
pub fn AddQuad(engine_context: *EngineContext, entity: Entity, quad: ShapeComponent.Quad, surface: SurfaceComponent) !void {
    _ = try entity.AddComponent(engine_context, ShapeComponent.MakeQuad(quad));
    _ = try entity.AddComponent(engine_context, surface);
}

/// A quad on a new child of `parent`, named `name` and styled `style`: a part a system makes and deletes itself, like the
/// text caret or a scrollbar thumb
pub fn PartQuad(engine_context: *EngineContext, parent: Entity, name: []const u8, style: []const u8) !Entity {
    const part = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try part.SetName(engine_context, name);
    try AddQuad(engine_context, part, .{}, .{});
    try UIManager.Style(engine_context, part, style);
    return part;
}

/// A line of text, sized to fit it. Style "Text"
pub fn Label(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    const entity = try NewEntity(engine_context, parent);
    var text_component = TextComponent{ .mFontSize = TEXT_SIZE };
    try text_component.SetText(entity.KeepFor(TextComponent), text);
    _ = try entity.AddComponent(engine_context, text_component);
    _ = try entity.AddComponent(engine_context, SurfaceComponent{});
    _ = try entity.AddComponent(engine_context, LayoutComponent{});
    try UIManager.Style(engine_context, entity, "Text");
    return entity;
}

/// A column filling what it is in, with room around its edges, whose content scrolls with a scrollbar when it runs past
/// the bottom, cut off by a mask the shape of the area: a panel's or a window's content. The mask's shape has no
/// surface, so it isn't drawn, and layout keeps it the area's size
pub fn ScrollArea(engine_context: *EngineContext, parent: Parent) !Entity {
    const area = try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 }, .mArrange = .Column, .mPadding = .All(PADDING) } });
    _ = try area.AddComponent(engine_context, ShapeComponent{});
    _ = try area.AddComponent(engine_context, EntityComponents.MaskComponent{});
    _ = try area.AddComponent(engine_context, UIElementComponent{});
    _ = try UIManager.ElementOf(area).?.AddComponent(engine_context, UIComponents.ScrollComponent{ .mScroll = .Vertical });
    return area;
}

/// A box showing a line of text, as wide as what it is in, that what `drop_target` takes can be dropped on: a file from
/// the Content Browser (DropTargetComponent.Files), an object's row from a hierarchy panel (DropTargetComponent.Objects).
/// An asset or reference field. Style "Field"
pub fn DropBox(engine_context: *EngineContext, parent: Parent, text: []const u8, drop_target: EntityComponents.DropTargetComponent) !Entity {
    const box = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
        .Style = "Field",
    });
    _ = try box.AddComponent(engine_context, drop_target);
    _ = try Label(engine_context, .{ .Entity = box }, text);
    return box;
}

/// A field showing `text` that catches a key or mouse button when pressed (UI/InputCaptureSystem.zig): the input caught
/// is its InputCaptureComponent's mCaptured, and each one sends it and everything it is inside a ValueChanged. Takes
/// up the width it is given. Style "Field"
pub fn InputBox(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    const box = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
        .Style = "Field",
    });
    _ = try UIManager.ElementOf(box).?.AddComponent(engine_context, UIComponents.InputCaptureComponent{});
    _ = try Label(engine_context, .{ .Entity = box }, text);
    return box;
}

/// A quad filling what it is in that shows `player`'s view, its render target (DisplayComponent), instead of a texture:
/// a camera's view in a panel. Whoever renders the player sizes its view to the quad (Viewports.FitPlayerToQuad)
pub fn Viewport(engine_context: *EngineContext, parent: Parent, player: Player) !Entity {
    const quad = try Box(engine_context, parent, .{ .Quad = .{}, .Layout = FILL });
    _ = try quad.AddComponent(engine_context, EntityComponents.DisplayComponent{ .mPlayer = player });
    return quad;
}

/// A grid as wide as what it is in, putting as many of its children side by side as fit and wrapping onto new rows,
/// with `gap` between them both ways: e.g. Tiles
pub fn Grid(engine_context: *EngineContext, parent: Parent, gap: f32) !Entity {
    return try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Grid, .mGap = gap, .mColumns = .Auto } });
}

/// A square image with a line of text under it, in a box `width` wide that lights up when hovered (style "Header"):
/// a file in a file browser, an item in an inventory. It does nothing when clicked: what it does is up to whoever made it
pub fn Tile(engine_context: *EngineContext, parent: Parent, texture: AssetHandle, text: []const u8, width: f32) !Entity {
    const tile = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fixed = width }, .mArrange = .Column, .mPadding = .All(PADDING / 2), .mGap = PADDING / 2, .mCrossAlign = .Center },
        .Style = "Header",
    });
    const image_size = width - PADDING;
    _ = try Image(engine_context, .{ .Entity = tile }, texture, .{ .x = image_size, .y = image_size });
    _ = try Label(engine_context, .{ .Entity = tile }, text);
    return tile;
}

/// A row to put things in side by side, e.g. buttons, with a gap between them. As big as what is in it
pub fn Row(engine_context: *EngineContext, parent: Parent) !Entity {
    return try Box(engine_context, parent, .{ .Layout = .{ .mArrange = .Row, .mGap = PADDING, .mCrossAlign = .Center } });
}

/// A column to put things in one under the other, as wide as what it is in and as tall as what is in it
pub fn Column(engine_context: *EngineContext, parent: Parent) !Entity {
    return try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Column } });
}

/// A box with a background, `size` big, to put other widgets in one under the other with a gap between them: a menu
/// screen, a corner of a HUD. What doesn't fit runs over its edges. Style "Window"
pub fn Panel(engine_context: *EngineContext, parent: Parent, size: Vec2(f32)) !Entity {
    return try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fixed = size.x }, .mHeight = .{ .Fixed = size.y }, .mArrange = .Column, .mGap = PADDING, .mPadding = .All(PADDING) },
        .Style = "Window",
    });
}

/// Keeps a column of lines (made by Column) showing `lines`, in order: a label made for each one it is short of and the
/// spare ones deleted, and a label's text only set when it is different. A list that hasn't changed costs a comparison
pub fn SyncLines(engine_context: *EngineContext, column: Entity, lines: []const []const u8) !void {
    var labels: std.ArrayList(Entity) = .empty;
    var children = column.GetIterator(.Child);
    while (children.next()) |child| try labels.append(column.mManager.Scratch(), child);

    for (lines, 0..) |line, i| {
        if (i < labels.items.len) {
            try WidgetActions.SetText(engine_context, labels.items[i], line);
        } else {
            _ = try Label(engine_context, .{ .Entity = column }, line);
        }
    }
    if (labels.items.len > lines.len) {
        for (labels.items[lines.len..]) |spare| try spare.Delete(engine_context);
        try column.MarkLayoutDirty(engine_context);
    }
}

/// A thin line across whatever it is in. Style "Separator"
pub fn Separator(engine_context: *EngineContext, parent: Parent) !Entity {
    return try Box(engine_context, parent, .{ .Quad = .{}, .Layout = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fixed = 1 } }, .Style = "Separator" });
}

/// A texture shown at `size`. The image takes its own reference to the texture
pub fn Image(engine_context: *EngineContext, parent: Parent, texture: AssetHandle, size: Vec2(f32)) !Entity {
    texture.RetainAsset();
    return try Box(engine_context, parent, .{ .Quad = .{ .mTexture = texture }, .Layout = FixedSize(size.x, size.y) });
}

/// `texture`, `texture_size` pixels, drawn as big as fits in `room` keeping its shape, which a left drag on picks a
/// rectangle of (RectPickerSystem): each change of what is picked sends the picker and everything it is inside a
/// ValueChanged, read with RectPicker.PickedOf. No outlines yet: RectPicker.ShowRects puts them on it. Everything it
/// makes is inside the image it hands back, so deleting it takes it all away
pub fn RectPicker(engine_context: *EngineContext, parent: Parent, texture: AssetHandle, texture_size: Vec2(f32), room: Vec2(f32)) !Entity {
    const image_size = RectPickerMath.FitSize(texture_size, room);
    const image = try Image(engine_context, parent, texture, image_size);
    if (!image.HasComponent(UIElementComponent)) _ = try image.AddComponent(engine_context, UIElementComponent{});
    _ = try UIManager.ElementOf(image).?.AddComponent(engine_context, RectPickerComponent{ .mTextureSize = texture_size, .mImageSize = image_size });
    return image;
}

/// A quad that fits a label with room around it. Style "Button", so it lights up when hovered and pressed. It does
/// nothing when clicked: what it does is the OnPointerEventScript put on it
pub fn Button(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    const button = try ButtonFrame(engine_context, parent);
    _ = try Label(engine_context, .{ .Entity = button }, text);
    return button;
}

/// Button, with an image in it instead of a label
pub fn ImageButton(engine_context: *EngineContext, parent: Parent, texture: AssetHandle, size: Vec2(f32)) !Entity {
    const button = try ButtonFrame(engine_context, parent);
    _ = try Image(engine_context, .{ .Entity = button }, texture, size);
    return button;
}

/// A box and a label in a row. Clicking either checks or unchecks the box (the stock Toggle script, on the row): checked is
/// SelectedTag on the box, the row's first child, which the theme's "Checkbox" Selected color shows. Each click sends the
/// box and everything it is inside a ValueChanged
pub fn Checkbox(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    const row = try Row(engine_context, parent);
    const box = try Box(engine_context, .{ .Entity = row }, .{ .Quad = .{}, .Layout = FixedSize(CHECKBOX_SIZE, CHECKBOX_SIZE), .Style = "Checkbox" });
    try AddStockScriptWith(engine_context, row, .Toggle, .{ .mBox = box });
    _ = try Label(engine_context, .{ .Entity = row }, text);
    return row;
}

/// Has clicking `label`, a name beside `checkbox` rather than in it, check and uncheck it too
pub fn AddCheckboxLabel(engine_context: *EngineContext, checkbox: Entity, label: Entity) !void {
    try AddStockScriptWith(engine_context, label, .Toggle, .{ .mBox = CheckboxBox(checkbox) });
}

/// A checkbox's box (Checkbox): its first child, which is checked and unchecked
pub fn CheckboxBox(checkbox: Entity) Entity {
    var parts = checkbox.GetIterator(.Child);
    return parts.next().?;
}

/// A row of a list, as wide as the list, holding a label. Clicking it selects it and unselects its siblings (the stock
/// Select script), so only one row of a list is selected. Selected is SelectedTag, which the theme's "Header" Selected
/// color shows. Selecting it sends the row and everything it is inside a ValueChanged
pub fn SelectableRow(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    return SelectableRowWith(engine_context, parent, text, .Select);
}

/// A row looking like SelectableRow's, with no stock script: clicking it does nothing. For a list whose rows only have a
/// menu
pub fn PlainRow(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    return SelectableRowWith(engine_context, parent, text, null);
}

/// SelectableRow, with `script` as what clicking it does
fn SelectableRowWith(engine_context: *EngineContext, parent: Parent, text: []const u8, script: ?StockScript) !Entity {
    const row = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
        .Style = "Header",
    });
    if (script) |stock| try AddStockScript(engine_context, row, stock);
    _ = try Label(engine_context, .{ .Entity = row }, text);
    return row;
}

/// A field showing a number, `value`, which dragging it sideways changes and a double click lets the player type, with
/// `settings` for how (speed, limits, decimals). It takes up the width it is given. The value is the field's
/// AttribComponent, which the number field system keeps its text showing, and every change sends the field and
/// everything it is inside a ValueChanged. Style "Field", its text style "Text"
pub fn NumberField(engine_context: *EngineContext, parent: Parent, value: AttribComponent.ValueTypes, settings: NumberFieldComponent) !Entity {
    const field = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mPadding = ROW_PADDING, .mMainAlign = .Center, .mCrossAlign = .Center },
        .Style = "Field",
    });
    _ = try field.AddComponent(engine_context, AttribComponent{ .mData = value });
    _ = try UIManager.ElementOf(field).?.AddComponent(engine_context, settings);

    //showing its value from the start, rather than from the number field system's first frame
    var buffer: [64]u8 = undefined;
    const text = try Label(engine_context, .{ .Entity = field }, NumberFieldSystem.Format(&buffer, value, settings.mDecimals));
    _ = try UIManager.ElementOf(text).?.AddComponent(engine_context, TextInputComponent{ .mFocusOn = .DoubleClick });
    return field;
}

/// A line of text the player types into (a press on it starts typing), showing `text` to start with. Its text is a
/// child of it, which Enter or a press elsewhere sends TextSubmitted from. Takes up the width it is given. Style "Field",
/// its text style "Text"
pub fn TextField(engine_context: *EngineContext, parent: Parent, text: []const u8) !Entity {
    const field = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
        .Style = "Field",
    });
    const shown = try Label(engine_context, .{ .Entity = field }, text);
    _ = try UIManager.ElementOf(shown).?.AddComponent(engine_context, TextInputComponent{});
    return field;
}

/// 2 to 4 float number fields side by side, each after a box naming its axis (X, Y, Z, W, styles "AxisX" to "AxisW"):
/// a Vec2, Vec3 or Vec4. Its fields are its children with an AttribComponent, in order; a change to one sends the row
/// a ValueChanged whose mTarget is that field. Clicking an axis box resets its number (the stock ResetNumber script), to
/// `settings`' mReset or each its own (SetResets)
pub fn NumberRow(engine_context: *EngineContext, parent: Parent, values: []const f32, settings: NumberFieldComponent) !Entity {
    return try NumberRowNamed(engine_context, parent, values, &.{ "X", "Y", "Z", "W" }, settings);
}

/// NumberRow with `names` in its boxes in place of X, Y, Z, W, for numbers that aren't a position: a size's W and H.
/// One name for each value, or more. Each box keeps the style of its place ("AxisX" for the first, and so on)
pub fn NumberRowNamed(engine_context: *EngineContext, parent: Parent, values: []const f32, names: []const []const u8, settings: NumberFieldComponent) !Entity {
    std.debug.assert(values.len >= 2 and values.len <= 4);
    std.debug.assert(names.len >= values.len);
    const row = try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mGap = PADDING / 2, .mCrossAlign = .Center } });

    const styles = [_][]const u8{ "AxisX", "AxisY", "AxisZ", "AxisW" };
    for (values, 0..) |value, i| {
        const axis = try Box(engine_context, .{ .Entity = row }, .{
            .Quad = .{},
            .Layout = .{ .mArrange = .Row, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
            .Style = styles[i],
        });
        const letter = try Label(engine_context, .{ .Entity = axis }, names[i]);
        //the axis style has the bold font and the text color as well
        try UIManager.Style(engine_context, letter, styles[i]);

        const field = try NumberField(engine_context, .{ .Entity = row }, .{ .float32 = value }, settings);
        try AddStockScriptWith(engine_context, axis, .ResetNumber, .{ .mField = field });
    }
    return row;
}

/// What clicking each axis box of a NumberRow resets its number to, one for each of its numbers
pub fn SetResets(number_row: Entity, resets: []const f32) void {
    var index: usize = 0;
    var parts = number_row.GetIterator(.Child);
    while (parts.next()) |part| {
        const settings = UIManager.GetUIComponentMut(part, NumberFieldComponent) orelse continue;
        settings.mReset = resets[index];
        index += 1;
    }
}

/// A button showing the current choice that opens a list of `choices` below it: picking one (the stock Choose script)
/// shows it on the button, closes the list, and sends the button and everything it is inside a ValueChanged. Read the
/// choice with WidgetActions.ChosenIndex or Chosen. The list is a popup at the top of the button's scene (a popup is
/// never inside what opens it), a little in front of the rest; its rows are SelectableRows, the choice being the
/// selected one. The button has style "Field" and the stock OpenPopup script, the list style "Popup"
pub fn Dropdown(engine_context: *EngineContext, parent: Parent, choices: []const []const u8, chosen: ?usize) !Entity {
    const scene = SceneOf(parent);

    //the list: closed until the button opens it
    const list = try PopupList(engine_context, scene, PopupComponent{});
    for (choices, 0..) |choice, i| {
        const row = try SelectableRowWith(engine_context, .{ .Entity = list }, choice, .Choose);
        if (chosen == i) _ = try row.AddComponent(engine_context, EntityComponents.SelectedTag{});
    }
    if (choices.len > DROPDOWN_ROWS) try ScrollingMenu(engine_context, list, DROPDOWN_ROWS);

    //the button: the choice, and an arrow
    const button = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{
            .mWidth = .{ .Fill = 1 },
            .mArrange = .Row,
            .mGap = PADDING,
            .mPadding = .{ .Left = PADDING, .Right = PADDING / 2, .Top = PADDING / 2, .Bottom = PADDING / 2 },
            .mCrossAlign = .Center,
        },
        .Style = "Field",
    });
    const shown = try Label(engine_context, .{ .Entity = button }, if (chosen) |i| choices[i] else "");
    shown.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    //a letter for now: the font has no arrow glyph
    const arrow = try ButtonFrame(engine_context, .{ .Entity = button });
    arrow.GetComponentMut(LayoutComponent).?.mPadding = .{ .Left = PADDING / 2, .Right = PADDING / 2, .Top = 0, .Bottom = 0 };
    _ = try Label(engine_context, .{ .Entity = arrow }, "v");

    _ = try UIManager.ElementOf(button).?.AddComponent(engine_context, PopupRefComponent{ .mPopup = list });
    try AddStockScript(engine_context, button, .OpenPopup);
    return button;
}

/// Four number fields, red, green, blue and alpha (each 0 to 1), and a swatch showing the color they make. A change to
/// a channel recolors the swatch (the stock ColorField script) and sends the field and everything it is inside a
/// ValueChanged. Read the color with WidgetActions.ColorOf, set it with WidgetActions.SetColor. The swatch has style
/// "Swatch", which leaves its color alone
pub fn ColorField(engine_context: *EngineContext, parent: Parent, color: Vec4(f32)) !Entity {
    const row = try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mGap = PADDING / 2, .mCrossAlign = .Center } });

    const channel_settings = NumberFieldComponent{ .mSpeed = 0.005, .mMin = 0, .mMax = 1, .mDecimals = 3 };
    for ([_]f32{ color.x, color.y, color.z, color.w }) |channel| {
        _ = try NumberField(engine_context, .{ .Entity = row }, .{ .float32 = std.math.clamp(channel, 0, 1) }, channel_settings);
    }

    _ = try Box(engine_context, .{ .Entity = row }, .{ .Quad = .{}, .Layout = FixedSize(SWATCH_SIZE, SWATCH_SIZE), .Style = "Swatch" });
    WidgetActions.UpdateSwatch(row);

    try AddStockScript(engine_context, row, .ColorField);
    return row;
}

/// The root of a tree of TreeNodes: a column whose rows are selected one at a time across the whole tree (a selection
/// group). Put the top nodes under it
pub fn Tree(engine_context: *EngineContext, parent: Parent) !Entity {
    const tree = try Column(engine_context, parent);
    _ = try tree.AddComponent(engine_context, UIElementComponent{});
    _ = try UIManager.ElementOf(tree).?.AddComponent(engine_context, SelectionGroupComponent{});
    return tree;
}

/// A node of a tree, like a row of the scene hierarchy: a header row (an arrow and a label) that clicking selects (the
/// stock Select script, one at a time across the tree it is in, see Tree), and under it its content, indented, which
/// the arrow folds away and out again (the stock FoldArrow script). Put its child nodes in Content. A leaf has a gap
/// where the arrow would be, and no content. The header has style "Header", its arrow box "Arrow", and a stripe before
/// the arrow if it was given one
pub fn TreeNode(engine_context: *EngineContext, parent: Parent, text: []const u8, options: TreeNodeOptions) !Fold {
    const node = try Column(engine_context, parent);

    const parts = try FoldHeader(engine_context, .{ .Entity = node }, text, if (options.Leaf) null else options.Open, options.Stripe);
    const header = parts.Header;
    try AddStockScript(engine_context, header, .Select);
    if (options.Leaf) return .{ .Node = node, .Header = header, .Content = null, .Stripe = parts.Stripe };

    const content = try FoldContent(engine_context, .{ .Entity = node }, options.Open, INDENT);
    try AddStockScriptWith(engine_context, parts.Arrow, .FoldArrow, .{ .mContent = content });
    return .{ .Node = node, .Header = header, .Content = content, .Arrow = parts.Arrow, .Stripe = parts.Stripe };
}

/// A header row (an arrow and a label) that clicking anywhere folds the content under it away and out again (the stock
/// Fold script): a section of a panel, like a component in the components panel. The header and its content both go in
/// `parent`, the content right after the header, so Node is the header. Style "Header"
pub fn CollapsingHeader(engine_context: *EngineContext, parent: Parent, text: []const u8, open: bool) !Fold {
    const parts = try FoldHeader(engine_context, parent, text, open, null);
    const content = try FoldContent(engine_context, parent, open, 0);
    try AddStockScriptWith(engine_context, parts.Header, .Fold, .{ .mContent = content, .mArrow = parts.Arrow });
    return .{ .Node = parts.Header, .Header = parts.Header, .Content = content, .Arrow = parts.Arrow };
}

/// A row of menus along the top of a window. Put its menus in with Menu. Style "MenuBar"
pub fn MenuBar(engine_context: *EngineContext, parent: Parent) !Entity {
    return try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mPadding = .All(PADDING / 2) },
        .Style = "MenuBar",
    });
}

/// A menu of a menu bar: a button on the bar (style "Header") that opens the menu below it, and moving onto it while
/// another of the bar's menus is open switches to it (the stock MenuBarMenu script). Returns the menu, to put its items
/// in (MenuItem, Submenu, Separator)
pub fn Menu(engine_context: *EngineContext, bar: Entity, text: []const u8) !Entity {
    const button = try Box(engine_context, .{ .Entity = bar }, .{
        .Quad = .{},
        .Layout = .{ .mArrange = .Row, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
        .Style = "Header",
    });
    _ = try Label(engine_context, .{ .Entity = button }, text);

    const menu = try PopupList(engine_context, SceneOf(.{ .Entity = bar }), PopupComponent{});
    _ = try UIManager.ElementOf(button).?.AddComponent(engine_context, PopupRefComponent{ .mPopup = menu });
    try AddStockScript(engine_context, button, .MenuBarMenu);
    return menu;
}

/// An item of a menu: its text, then at the right the shortcut's name (style "Shortcut") and a check box (style
/// "MenuCheck") if asked for. Clicking it closes every menu (the stock MenuItem script); what it does is the script put
/// on it. Greyed out and left alone by the pointer with DisabledTag. Style "Header"
pub fn MenuItem(engine_context: *EngineContext, menu: Entity, text: []const u8, options: MenuItemOptions) !Entity {
    const item = try MenuRow(engine_context, menu, text);
    if (options.Shortcut) |shortcut| {
        const shown = try Label(engine_context, .{ .Entity = item }, shortcut);
        try UIManager.Style(engine_context, shown, "Shortcut");
    }
    if (options.Checkable) {
        _ = try Box(engine_context, .{ .Entity = item }, .{ .Quad = .{}, .Layout = FixedSize(MENU_CHECK_SIZE, MENU_CHECK_SIZE), .Style = "MenuCheck" });
    }
    try AddStockScript(engine_context, item, .MenuItem);
    return item;
}

/// A row of a menu that opens another menu beside it, ending in an arrow: moving onto it or clicking it opens it (the
/// stock Submenu script). Returns the submenu, to put its items in. Style "Header"
pub fn Submenu(engine_context: *EngineContext, menu: Entity, text: []const u8) !Entity {
    const row = try MenuRow(engine_context, menu, text);
    _ = try Label(engine_context, .{ .Entity = row }, WidgetActions.ARROW_FOLDED);
    //to the right of the row, top edges lined up
    const submenu = try PopupList(engine_context, SceneOf(.{ .Entity = menu }), PopupComponent{ .mPlacement = .{
        .Anchor = .{ .x = 1, .y = 1 },
        .Pivot = .{ .x = -1, .y = 1 },
    } });
    _ = try UIManager.ElementOf(row).?.AddComponent(engine_context, PopupRefComponent{ .mPopup = submenu });
    try AddStockScript(engine_context, row, .Submenu);
    return submenu;
}

/// A menu that right clicking `target` opens where the pointer is (the stock OpenContextMenu script, which keeps the
/// click, so a row's own menu wins over the panel's it is in). Returns the menu, to put its items in
pub fn ContextMenu(engine_context: *EngineContext, target: Entity) !Entity {
    const menu = try NewContextMenu(engine_context, target);
    try ShareContextMenu(engine_context, target, menu);
    return menu;
}

/// Makes a menu or a dropdown's list about `rows` rows tall, whatever is in it: what doesn't fit scrolls, with the mouse
/// wheel over it or the scrollbar down its right side (which it leaves room for), cut off at its edges by its own
/// background. For a list too long to show whole
pub fn ScrollingMenu(engine_context: *EngineContext, menu: Entity, rows: usize) !void {
    const half = PADDING / 2;
    menu.GetComponentMut(LayoutComponent).?.mHeight = .{ .Fixed = @as(f32, @floatFromInt(rows)) * MENU_ROW_HEIGHT + 2 * half };
    menu.GetComponentMut(LayoutComponent).?.mPadding.Right = half + ScrollSystem.THUMB_THICKNESS;
    if (!menu.HasComponent(EntityComponents.MaskComponent)) _ = try menu.AddComponent(engine_context, EntityComponents.MaskComponent{});
    _ = try UIManager.ElementOf(menu).?.AddComponent(engine_context, UIComponents.ScrollComponent{ .mScroll = .Vertical });
    try menu.MarkLayoutDirty(engine_context);
}

/// Deletes `entity` and everything in it, along with the popups the things in it open, which live at the top of the
/// scene rather than inside them (a dropdown's list, a right-click menu, and theirs in turn). A popup in `keep` stays:
/// a menu shared with things that aren't going (ShareContextMenu). The layout it was in is laid out again by the
/// delete itself (LayoutSystem.OnEntityDestroyed)
pub fn Remove(engine_context: *EngineContext, entity: Entity, keep: []const Entity) !void {
    if (!entity.IsActive()) return;
    var popups: std.ArrayList(Entity) = .empty;
    try PopupsIn(entity.mManager.Scratch(), entity, keep, &popups);
    try entity.Delete(engine_context);
    for (popups.items) |popup| try popup.Delete(engine_context);
}

/// The popups `entity` and everything in it open, and the ones those open, each once
fn PopupsIn(scratch_allocator: std.mem.Allocator, entity: Entity, keep: []const Entity, popups: *std.ArrayList(Entity)) !void {
    if (UIManager.GetUIComponent(entity, PopupRefComponent)) |popup_ref| {
        const popup = popup_ref.mPopup;
        const listed = for (keep) |kept| {
            if (kept.Eq(popup)) break true;
        } else for (popups.items) |found| {
            if (found.Eq(popup)) break true;
        } else false;
        if (!listed and popup.IsActive()) {
            try popups.append(scratch_allocator, popup);
            try PopupsIn(scratch_allocator, popup, keep, popups);
        }
    }
    var children = entity.GetIterator(.Child);
    while (children.next()) |child| try PopupsIn(scratch_allocator, child, keep, popups);
}

/// A right-click menu that nothing opens yet, at the top of `near`'s scene: ShareContextMenu makes things open it
pub fn NewContextMenu(engine_context: *EngineContext, near: Entity) !Entity {
    return try PopupList(engine_context, SceneOf(.{ .Entity = near }), PopupComponent{});
}

/// Right clicking `target` opens `menu`, a menu ContextMenu made for something else: one menu for many rows, whose
/// items act on whichever row was right clicked
pub fn ShareContextMenu(engine_context: *EngineContext, target: Entity, menu: Entity) !void {
    if (!target.HasComponent(UIElementComponent)) _ = try target.AddComponent(engine_context, UIElementComponent{});
    const element = UIManager.ElementOf(target).?;
    if (element.GetComponentMut(PopupRefComponent)) |popup_ref| {
        popup_ref.mPopup = menu;
    } else {
        _ = try element.AddComponent(engine_context, PopupRefComponent{ .mPopup = menu });
    }
    try AddStockScript(engine_context, target, .OpenContextMenu);
}

/// Two panes side by side (a Row) or one above the other (a Column), with a divider between them that dragging moves (the
/// stock Divider script). `fixed` keeps `size` along the split and the other pane takes the rest, so a side panel keeps
/// its width as the window grows. Neither pane has a background of its own. The divider has style "Divider". The split
/// fills what it is in
pub fn Split(engine_context: *EngineContext, parent: Parent, direction: Layout.Direction, fixed: FixedPane, size: f32) !SplitParts {
    std.debug.assert(direction != .Grid);
    const root = try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 }, .mArrange = .Of(direction) } });

    const fixed_size: Layout.Sizing = .{ .Fixed = @max(size, WidgetActions.MIN_PANE_SIZE) };
    const fill: Layout.Sizing = .{ .Fill = 1 };
    const first = try Pane(engine_context, root, direction, if (fixed == .First) fixed_size else fill);

    const thin: Layout.Sizing = .{ .Fixed = DIVIDER_SIZE };
    const divider = try Box(engine_context, .{ .Entity = root }, .{
        .Quad = .{},
        .Layout = if (direction == .Row) .{ .mWidth = thin, .mHeight = fill } else .{ .mWidth = fill, .mHeight = thin },
        .Style = "Divider",
    });
    try AddStockScript(engine_context, divider, .Divider);

    const second = try Pane(engine_context, root, direction, if (fixed == .Second) fixed_size else fill);
    return .{ .Root = root, .First = first, .Divider = divider, .Second = second };
}

/// A bar of tabs above the pages they show, one at a time. Add the tabs with AddTab. Fills what it is in. The bar has
/// style "TabBar"
pub fn Tabs(engine_context: *EngineContext, parent: Parent) !Entity {
    const tabs = try Box(engine_context, parent, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 }, .mArrange = .Column } });
    _ = try Box(engine_context, .{ .Entity = tabs }, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mGap = PADDING / 2, .mPadding = .{ .Left = PADDING / 2, .Right = PADDING / 2, .Top = PADDING / 2, .Bottom = 0 } },
        .Style = "TabBar",
    });
    //the pages
    _ = try Box(engine_context, .{ .Entity = tabs }, .{ .Layout = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 }, .mArrange = .Column } });
    return tabs;
}

/// A tab at the end of a tab bar (made by Tabs), and the page it shows, which is returned to put what it shows in.
/// Clicking the tab shows its page and hides the others (the stock Tab script); the first tab added starts out shown.
/// The tab has style "Tab". Its page fills the space under the bar
pub fn AddTab(engine_context: *EngineContext, tabs: Entity, title: []const u8) !Entity {
    var parts = tabs.GetIterator(.Child);
    const bar = parts.next().?;
    const pages = parts.next().?;
    var existing = bar.GetIterator(.Child);
    const first = existing.next() == null;

    const tab = try Box(engine_context, .{ .Entity = bar }, .{
        .Quad = .{},
        .Layout = .{ .mArrange = .Row, .mPadding = ROW_PADDING },
        .Style = "Tab",
    });
    _ = try Label(engine_context, .{ .Entity = tab }, title);
    if (first) _ = try tab.AddComponent(engine_context, EntityComponents.SelectedTag{});

    var page_layout = FILL;
    page_layout.mArrange = .Column;
    page_layout.mCollapsed = !first;
    const page = try Box(engine_context, .{ .Entity = pages }, .{ .Layout = page_layout });
    try AddStockScriptWith(engine_context, tab, .Tab, .{ .mPage = page });
    return page;
}

/// A window at the top of `scene` that floats over the rest of it: a title bar (style "Title") that dragging moves it
/// by (the stock WindowTitle script) with a close button that hides it (the stock CloseWindow script), and under it the
/// window's content, which scrolls when it runs past the bottom. Dragging the grip in its bottom right corner (style
/// "Grip", the stock WindowResize script) resizes it. Pressing anywhere on it brings it in front of the scene's other floating windows (the stock Window
/// script), and it starts in front of them. `size` is the whole window's, `at` where its center is from the scene's
/// center. Style "Window"
pub fn FloatingWindow(engine_context: *EngineContext, scene: Scene, title: []const u8, size: Vec2(f32), at: Vec2(f32)) !WindowParts {
    var window_layout = FixedSize(size.x, size.y);
    window_layout.mArrange = .Column;
    window_layout.mPlacement = .{ .Anchored = .{ .Offset = at } };
    const window = try Box(engine_context, .{ .Scene = scene }, .{ .Quad = .{}, .Layout = window_layout, .Style = "Window" });
    _ = try UIManager.ElementOf(window).?.AddComponent(engine_context, FloatingWindowComponent{});
    try AddStockScript(engine_context, window, .Window);

    const title_bar = try Box(engine_context, .{ .Entity = window }, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fixed = TITLE_SIZE }, .mArrange = .Row, .mPadding = .{ .Left = PADDING, .Right = 2, .Top = 2, .Bottom = 2 }, .mCrossAlign = .Center },
        .Style = "Title",
    });
    try AddStockScriptWith(engine_context, title_bar, .WindowTitle, .{ .mWindow = window });
    const shown_title = try Label(engine_context, .{ .Entity = title_bar }, title);
    shown_title.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    const close = try ButtonFrame(engine_context, .{ .Entity = title_bar });
    close.GetComponentMut(LayoutComponent).?.mPadding = .{ .Left = PADDING / 2, .Right = PADDING / 2, .Top = 0, .Bottom = 0 };
    _ = try Label(engine_context, .{ .Entity = close }, "x");
    try AddStockScriptWith(engine_context, close, .CloseWindow, .{ .mWindow = window });

    const content = try ScrollArea(engine_context, .{ .Entity = window });

    var grip_layout = FixedSize(GRIP_SIZE, GRIP_SIZE);
    const corner = Layout.Anchoring.PIN_POINTS[8]; //bottom right
    grip_layout.mPlacement = .{ .Anchored = .{ .Anchor = corner, .Pivot = corner } };
    const grip = try Box(engine_context, .{ .Entity = window }, .{ .Quad = .{}, .Layout = grip_layout, .Style = "Grip" });
    try grip.SetTranslation(engine_context, .{ .x = 0, .y = 0, .z = GRIP_DEPTH });
    try AddStockScriptWith(engine_context, grip, .WindowResize, .{ .mWindow = window });

    try WidgetActions.RaiseWindow(engine_context, window);
    return .{ .Window = window, .TitleBar = title_bar, .Content = content, .Grip = grip };
}

/// A mark inside a checkbox's box (the row's first child), shown only while it is checked (WidgetActions.Toggle): what
/// shows a checkbox is checked when nothing colors its box by its state, as a theme does. Style "CheckMark"
pub fn AddCheckMark(engine_context: *EngineContext, checkbox: Entity) !Entity {
    const box = CheckboxBox(checkbox);
    const layout = box.GetComponentMut(LayoutComponent).?;
    layout.mArrange = .Column;
    layout.mPadding = .All(CHECK_INSET);
    layout.mMainAlign = .Center;
    layout.mCrossAlign = .Center;
    try box.MarkLayoutDirty(engine_context);
    const size = CHECKBOX_SIZE - 2 * CHECK_INSET;
    var mark_layout = FixedSize(size, size);
    mark_layout.mCollapsed = !box.HasComponent(EntityComponents.SelectedTag);
    const mark = try Box(engine_context, .{ .Entity = box }, .{ .Quad = .{}, .Layout = mark_layout, .Style = "CheckMark" });
    if (StockScriptOf(checkbox, .Toggle)) |toggle| try ScriptValues.Set(toggle, "mMark", mark);
    return mark;
}

/// Multiplies every size in the widget `root` and everything under it by `factor`: where each sits, gaps and padding,
/// fixed sizes, quads and their corners and borders, and text. For a widget built in overlay units going into a game
/// scene, with StyleSystem.ThemeUnit as the factor, so its numbers are world units at a scale of 1
pub fn ScaleSizes(engine_context: *EngineContext, root: Entity, factor: f32) !void {
    if (root.GetComponent(EntityComponents.TransformComponent)) |transform| {
        try root.SetTranslation(engine_context, transform.GetTranslation().MulScalar(factor));
    }
    if (root.GetComponentMut(LayoutComponent)) |layout| {
        layout.mGap *= factor;
        layout.mPadding = .{
            .Left = layout.mPadding.Left * factor,
            .Right = layout.mPadding.Right * factor,
            .Top = layout.mPadding.Top * factor,
            .Bottom = layout.mPadding.Bottom * factor,
        };
        for ([_]*Layout.Sizing{ &layout.mWidth, &layout.mHeight }) |sizing| {
            if (sizing.* == .Fixed) sizing.* = .{ .Fixed = sizing.Fixed * factor };
        }
        if (layout.mPlacement == .Anchored) layout.mPlacement.Anchored.Offset = layout.mPlacement.Anchored.Offset.MulScalar(factor);
    }
    if (root.GetComponentMut(ShapeComponent)) |shape| {
        if (shape.GetQuadMut()) |quad| {
            quad.Size = quad.Size.MulScalar(factor);
            quad.CornerRadii = quad.CornerRadii.MulScalar(factor);
        }
    }
    if (root.GetComponentMut(SurfaceComponent)) |surface| surface.mBorderWidth *= factor;
    if (root.GetComponentMut(TextComponent)) |text| {
        text.mFontSize *= factor;
        text.mBounds = text.mBounds.MulScalar(factor);
    }
    var children = root.GetIterator(.Child);
    while (children.next()) |child| try ScaleSizes(engine_context, child, factor);
    try root.MarkLayoutDirty(engine_context);
}

/// Puts one of the stock scripts on `entity`
pub fn AddStockScript(engine_context: *EngineContext, entity: Entity, script: StockScript) !void {
    try AddStockScriptWith(engine_context, entity, script, .{});
}

/// AddStockScript, with the script's variables set from `values`, a struct of them by name: .{ .mContent = content }
pub fn AddStockScriptWith(engine_context: *EngineContext, entity: Entity, script: StockScript, values: anytype) !void {
    const handle = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = script.Path(), .path_type = .Eng } });
    //AddScript keeps the reference the handle came with
    const script_child = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle);
    inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |name| {
        try ScriptValues.Set(script_child, name, @field(values, name));
    }
}

/// The script child of `entity` running the stock script `script`, null if it has none
fn StockScriptOf(entity: Entity, script: StockScript) ?Entity {
    var scripts = entity.GetIterator(.Script);
    while (scripts.next()) |script_child| {
        const handle = script_child.GetComponent(EntityComponents.ScriptComponent).?.mScriptAssetHandle;
        if (handle.mID == AssetHandle.NullObject) continue;
        if (std.mem.eql(u8, handle.GetFileMetaData().mRelPath.items, script.Path())) return script_child;
    }
    return null;
}

/// A popup list at the top of `scene` (a popup is never inside what opens it), a little in front of the rest of it, and
/// closed until something opens it: a dropdown's list, a menu. Style "Popup"
fn PopupList(engine_context: *EngineContext, scene: Scene, placement: PopupComponent) !Entity {
    const list = try Box(engine_context, .{ .Scene = scene }, .{
        .Quad = .{},
        .Layout = .{ .mCollapsed = true, .mArrange = .Column, .mPadding = .All(PADDING / 2) },
        .Style = "Popup",
    });
    _ = try UIManager.ElementOf(list).?.AddComponent(engine_context, placement);
    try list.SetTranslation(engine_context, Vec3(f32){ .x = 0, .y = 0, .z = POPUP_DEPTH });
    return list;
}

/// A row of a menu as wide as the menu: its text, and room after it for what goes at the right. Style "Header"
fn MenuRow(engine_context: *EngineContext, menu: Entity, text: []const u8) !Entity {
    const row = try Box(engine_context, .{ .Entity = menu }, .{
        .Quad = .{},
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mArrange = .Row, .mGap = PADDING * 2, .mPadding = ROW_PADDING, .mCrossAlign = .Center },
        .Style = "Header",
    });
    const label = try Label(engine_context, .{ .Entity = row }, text);
    //pushes what comes after it to the right
    label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    return row;
}

/// A folding header row: a bar of `stripe`'s color if it has one, an arrow box showing whether it is `open` (null for
/// none, only a gap where it would be) and a label. Style "Header", the arrow box "Arrow", the stripe none, so its color
/// stays
fn FoldHeader(engine_context: *EngineContext, parent: Parent, text: []const u8, open: ?bool, stripe: ?Vec4(f32)) !struct { Header: Entity, Arrow: Entity, Stripe: ?Entity } {
    const header = try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{
            .mWidth = .{ .Fill = 1 },
            .mArrange = .Row,
            .mGap = PADDING / 2,
            .mPadding = .{ .Left = PADDING / 2, .Right = PADDING, .Top = PADDING / 4, .Bottom = PADDING / 4 },
            .mCrossAlign = .Center,
        },
        .Style = "Header",
    });

    var stripe_bar: ?Entity = null;
    if (stripe) |color| {
        //on the plain white texture, as a styled shape is, so it shows its color alone
        var surface = SurfaceComponent{};
        surface.mTexOptions.mColor = color;
        StyleSystem.FillPlain(&surface.mTexture, &surface.mTexOptions, engine_context.mUITheme.PlainTexture(engine_context));
        stripe_bar = try Box(engine_context, .{ .Entity = header }, .{ .Quad = surface, .Layout = FixedSize(STRIPE_WIDTH, ARROW_SIZE) });
    }
    const arrow_size = FixedSize(ARROW_SIZE, ARROW_SIZE);
    const arrow = if (open) |is_open| blk: {
        const box = try Box(engine_context, .{ .Entity = header }, .{
            .Quad = .{},
            .Layout = .{ .mWidth = arrow_size.mWidth, .mHeight = arrow_size.mHeight, .mArrange = .Row, .mMainAlign = .Center, .mCrossAlign = .Center },
            .Style = "Arrow",
        });
        _ = try Label(engine_context, .{ .Entity = box }, if (is_open) WidgetActions.ARROW_OPEN else WidgetActions.ARROW_FOLDED);
        break :blk box;
    } else try Box(engine_context, .{ .Entity = header }, .{ .Layout = arrow_size });
    _ = try Label(engine_context, .{ .Entity = header }, text);
    return .{ .Header = header, .Arrow = arrow, .Stripe = stripe_bar };
}

/// What a folding header folds: a column, indented by `indent`, shown if `open`
fn FoldContent(engine_context: *EngineContext, parent: Parent, open: bool, indent: f32) !Entity {
    return try Box(engine_context, parent, .{
        .Layout = .{ .mWidth = .{ .Fill = 1 }, .mCollapsed = !open, .mArrange = .Column, .mPadding = .{ .Left = indent } },
    });
}

/// The scene `parent` is in
fn SceneOf(parent: Parent) Scene {
    return switch (parent) {
        .Entity => |entity| entity.GetComponent(EntitySceneComponent).?.mScene,
        .Scene => |scene| scene,
    };
}

/// One pane of a split: `along` the split's direction, filling it across. No background
fn Pane(engine_context: *EngineContext, split: Entity, direction: Layout.Direction, along: Layout.Sizing) !Entity {
    const across: Layout.Sizing = .{ .Fill = 1 };
    return try Box(engine_context, .{ .Entity = split }, .{
        .Layout = .{
            .mWidth = if (direction == .Row) along else across,
            .mHeight = if (direction == .Row) across else along,
            .mArrange = .Column,
        },
    });
}

/// The container Button and ImageButton put their content in
fn ButtonFrame(engine_context: *EngineContext, parent: Parent) !Entity {
    return try Box(engine_context, parent, .{
        .Quad = .{},
        .Layout = .{ .mArrange = .Row, .mPadding = .All(PADDING), .mMainAlign = .Center, .mCrossAlign = .Center },
        .Style = "Button",
    });
}

/// A new entity under `parent`: inside an entity, DEPTH_STEP in front of it
fn NewEntity(engine_context: *EngineContext, parent: Parent) !Entity {
    switch (parent) {
        .Entity => |entity| {
            const child = try entity.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
            try child.SetTranslation(engine_context, Vec3(f32){ .x = 0, .y = 0, .z = DEPTH_STEP });
            return child;
        },
        .Scene => |scene| return try scene.CreateEntity(engine_context, Entity.DefaultConfig),
    }
}
