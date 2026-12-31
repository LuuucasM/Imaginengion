//! The UV editor, in the editor's own UI: a floating window for picking the part of a texture a SurfaceComponent shows
//! (its UV Min and UV Max) by dragging on the texture, a rectangle picker (Widgets.RectPicker), whose picks it writes to
//! the surface as they come.
//! Under it are UV Min and UV Max to type into, the only place they are (the Components panel leaves them to this
//! window), and the same part in pixels to type into: its corner and size, counted from the texture's top left the way
//! paint programs count them.
//! A surface with no texture is drawn with the default one, so that is the one shown and picked from.
//! One window, opened on an entity by its SurfaceComponent's Edit UVs (OpenUVEditorEvent). It stays on that entity
//! whatever is selected after, until it is opened on another. UVs count from the texture's bottom left, 0 to 1
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const UIManager = @import("../UI/UIManager.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const Inspector = @import("../UI/Inspector.zig");
const RectPicker = @import("../UI/RectPicker.zig");
const Region = RectPicker.Region;
const BindingSystem = @import("../UI/BindingSystem.zig");
const Histories = @import("../Undo/Histories.zig");
const UIEntityEvent = @import("../Events/UIEventData.zig").EntityEvent;
const Texture2D = @import("../ECSComponents/AComponents.zig").Texture2D;
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SurfaceComponent = EntityComponents.SurfaceComponent;
const NameComponent = EntityComponents.NameComponent;
const AttribComponent = EntityComponents.AttribComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const NumberFieldComponent = @import("../ECSComponents/UIComponents.zig").NumberFieldComponent;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;

const UVEditorPanel = @This();

/// Where the window opens, from the middle of the editor UI, and how big it is
const AT = Vec2(f32){ .x = -250, .y = 0 };
const SIZE = Vec2(f32){ .x = 520, .y = 620 };
/// The most room the texture is drawn in. It is drawn as big as fits, keeping its shape, so a small one is drawn bigger
const IMAGE_ROOM = Vec2(f32){ .x = 480, .y = 400 };

/// What the window shows for the entity's texture, built when it is opened on it or the texture changes
const Shown = struct {
    /// the entity and the texture it was built for
    Entity: Entity,
    Texture: AssetHandle.Type,
    /// everything under the message line, taken away as one
    Body: Entity,
    /// the texture to drag on (Widgets.RectPicker), and its size in pixels
    Picker: Entity,
    TextureSize: Vec2(f32),
    /// the part shown in pixels from the top left, to type into: two number rows, X and Y each
    Corner: Entity,
    Size: Entity,
};

mWindow: Entity = .uninit,
mContent: Entity = .uninit,
/// What is being edited, or why nothing is
mMessage: Entity = .uninit,
/// The entity whose surface it edits: the one it was last opened on
mEntity: Entity = .uninit,
mShown: ?Shown = null,

/// Builds the window, closed and empty, at the top of `scene`
pub fn Build(engine_context: *EngineContext, scene: Scene) !UVEditorPanel {
    const zone = Tracy.ZoneInit("UVEditorPanel::Build", @src());
    defer zone.Deinit();
    const window = try Widgets.FloatingWindow(engine_context, scene, "Edit UVs", SIZE, AT);
    const self = UVEditorPanel{
        .mWindow = window.Window,
        .mContent = window.Content,
        .mMessage = try Widgets.Label(engine_context, .{ .Entity = window.Content }, ""),
    };
    try WidgetActions.CloseWindow(engine_context, self.mWindow);
    return self;
}

pub fn IsOpen(self: UVEditorPanel) bool {
    return WidgetActions.IsWindowOpen(self.mWindow);
}

/// Opens the window in front of the others, on `entity`'s surface
pub fn Open(self: *UVEditorPanel, engine_context: *EngineContext, entity: Entity) !void {
    self.mEntity = entity;
    try WidgetActions.OpenWindow(engine_context, self.mWindow);
}

/// Once a frame, before layout, while it is open: the texture built again when the entity or its texture changed, then
/// the outline and the pixel rows showing the part shown now. Or the line saying why there is nothing to show
pub fn Update(self: *UVEditorPanel, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("UVEditorPanel::Update", @src());
    defer zone.Deinit();
    if (!self.IsOpen()) return;

    const texture = switch (TargetOf(self.mEntity)) {
        .Message => |message| {
            try self.Hide(engine_context);
            return try WidgetActions.ShowLine(engine_context, self.mMessage, message);
        },
        .Texture => |texture| texture,
    };
    if (self.mShown) |shown| {
        if (!shown.Entity.Eq(self.mEntity) or shown.Texture != texture.mID) try self.Hide(engine_context);
    }
    if (self.mShown == null) {
        const size = TextureSize(engine_context, texture) orelse {
            return try WidgetActions.ShowLine(engine_context, self.mMessage, "Its texture couldn't be loaded");
        };
        try self.Show(engine_context, texture, size);
    }
    try self.ShowRegion(engine_context);
}

/// Builds what the window shows for `texture`, `size` pixels, on the surface of the entity it is open on: what Update
/// does once it has the texture's size. A texture handle with no texture shows the default one, as the renderer does
pub fn Show(self: *UVEditorPanel, engine_context: *EngineContext, texture: AssetHandle, size: Vec2(f32)) !void {
    const zone = Tracy.ZoneInit("UVEditorPanel::Show", @src());
    defer zone.Deinit();
    const entity = self.mEntity;
    const file = if (texture.IsIDValid()) std.fs.path.basename(texture.GetFileMetaData().mRelPath.items) else "no texture, so the default one";
    const line = try std.fmt.allocPrint(engine_context.ProgramScratch(), "{s}: {s}, {d} x {d} pixels", .{ NameOf(entity), file, size.x, size.y });
    try WidgetActions.ShowLine(engine_context, self.mMessage, line);

    const body = try Widgets.Column(engine_context, .{ .Entity = self.mContent });
    const hint = try Widgets.Label(engine_context, .{ .Entity = body }, "Drag on the texture to pick the part shown");
    try UIManager.Style(engine_context, hint, "TextDim");
    const picker = try Widgets.RectPicker(engine_context, .{ .Entity = body }, texture, size, IMAGE_ROOM);

    //UV Min and UV Max to type into. Built from a copy of the surface, which the field offsets are measured from (see
    //Inspector.RenderComponent)
    const copy = try engine_context.Scratch().create(SurfaceComponent);
    copy.* = entity.GetComponent(SurfaceComponent).?.*;
    var ui = Inspector.ForComponent(engine_context, body, body, entity, SurfaceComponent);
    ui.MeasureFrom(copy);
    try ui.Vec2Field(&copy.mTexOptions.mTextureUV0, "UV Min", .{ .Speed = 0.01 });
    try ui.Vec2Field(&copy.mTexOptions.mTextureUV1, "UV Max", .{ .Speed = 0.01 });

    //the same in pixels, which ShowRegion keeps showing the part and OnUIEvent writes from. Dragged a pixel at a time
    const note = try Widgets.Label(engine_context, .{ .Entity = body }, "In pixels, from the texture's top left");
    try UIManager.Style(engine_context, note, "TextDim");
    const corner = try PixelRow(engine_context, body, "Corner", &.{ "X", "Y" }, .{ .mSpeed = 1, .mDecimals = 2 });
    const size_row = try PixelRow(engine_context, body, "Size", &.{ "W", "H" }, .{ .mSpeed = 1, .mMin = 0, .mDecimals = 2 });

    //clicking W or H takes the whole texture that way
    Widgets.SetResets(size_row, &.{ size.x, size.y });

    self.mShown = .{
        .Entity = entity,
        .Texture = texture.mID,
        .Body = body,
        .Picker = picker,
        .TextureSize = size,
        .Corner = corner,
        .Size = size_row,
    };
    try self.mContent.MarkLayoutDirty(engine_context);
}

/// One of the frame's UI events: what the picker picks, or a pixel number typed or dragged (both rows read together), is
/// written to the surface as UVs, turned over the way the surface already is, so a texture shown turned over stays
/// turned over. One undo step, a drag on the picker or a number merging into one
pub fn OnUIEvent(self: *UVEditorPanel, engine_context: *EngineContext, event: UIEntityEvent) !void {
    const zone = Tracy.ZoneInit("UVEditorPanel::OnUIEvent", @src());
    defer zone.Deinit();
    const shown = self.mShown orelse return;
    if (event.mEvent != .ValueChanged) return;
    //each one reaches what it is inside too: a number its row, the picker the window
    const rect = if (event.mEntity.Eq(shown.Picker))
        RectPicker.PickedOf(shown.Picker) orelse return
    else if (event.mEntity.Eq(shown.Corner) or event.mEntity.Eq(shown.Size)) blk: {
        const corner = RowValues(shown.Corner);
        const size = RowValues(shown.Size);
        break :blk RectPicker.PixelRect{ .X = corner.x, .Y = corner.y, .W = size.x, .H = size.y };
    } else return;
    if (!shown.Entity.IsActive()) return;
    Histories.RecordDrag(engine_context, shown.Entity, Histories.StepName(engine_context, "Edit UVs of", shown.Entity), SetRegion, .{ shown.Entity, rect, shown.TextureSize });
}

// the surface shows `rect` of its texture
fn SetRegion(entity: Entity, rect: RectPicker.PixelRect, texture_size: Vec2(f32)) void {
    const surface = entity.GetComponentMut(SurfaceComponent) orelse return;
    const region = Region.FromPixels(rect, texture_size).FlippedLike(.Of(surface.mTexOptions));
    surface.mTexOptions.mTextureUV0 = region.UV0;
    surface.mTexOptions.mTextureUV1 = region.UV1;
}

/// The outline and the pixel rows showing the part of the texture the surface shows now
fn ShowRegion(self: *UVEditorPanel, engine_context: *EngineContext) !void {
    const shown = self.mShown.?;
    const region = Region.Of(shown.Entity.GetComponent(SurfaceComponent).?.mTexOptions);
    const rect = region.ToPixels(shown.TextureSize);
    try RectPicker.ShowRects(engine_context, shown.Picker, &.{rect}, null);

    //a row being typed into or dragged is the user's until they are done with it
    if (!BindingSystem.IsBeingEdited(shown.Corner)) ShowRow(shown.Corner, .{ .x = rect.X, .y = rect.Y });
    if (!BindingSystem.IsBeingEdited(shown.Size)) ShowRow(shown.Size, .{ .x = rect.W, .y = rect.H });
}

/// A row as wide as the window with `label` and two number fields named `names`, with `settings`
fn PixelRow(engine_context: *EngineContext, parent: Entity, label: []const u8, names: []const []const u8, settings: NumberFieldComponent) !Entity {
    const row = try Widgets.Row(engine_context, .{ .Entity = parent });
    row.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    const shown_label = try Widgets.Label(engine_context, .{ .Entity = row }, label);
    shown_label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = Inspector.LABEL_WIDTH };
    return try Widgets.NumberRowNamed(engine_context, .{ .Entity = row }, &.{ 0, 0 }, names, settings);
}

/// A number row's two numbers, in order
fn RowValues(row: Entity) Vec2(f32) {
    var values = [2]f32{ 0, 0 };
    var index: usize = 0;
    var fields = row.GetIterator(.Child);
    while (fields.next()) |field| {
        const attrib = field.GetComponent(AttribComponent) orelse continue;
        if (index < 2) values[index] = attrib.mData.AsFloat(f32);
        index += 1;
    }
    return .{ .x = values[0], .y = values[1] };
}

/// Puts `values` on a number row without sending anything (the number field system shows them)
fn ShowRow(row: Entity, values: Vec2(f32)) void {
    var index: usize = 0;
    var fields = row.GetIterator(.Child);
    while (fields.next()) |field| {
        const attrib = field.GetComponentMut(AttribComponent) orelse continue;
        const value: f64 = if (index == 0) values.x else values.y;
        if (attrib.mData.AsFloat(f64) != value) attrib.mData.SetFromFloat(value);
        index += 1;
    }
}

/// Takes away what was shown for the last texture
fn Hide(self: *UVEditorPanel, engine_context: *EngineContext) !void {
    const shown = self.mShown orelse return;
    try Widgets.Remove(engine_context, shown.Body, &.{});
    self.mShown = null;
    try self.mContent.MarkLayoutDirty(engine_context);
}

/// The texture to show, or why there is none
const Target = union(enum) {
    Texture: AssetHandle,
    Message: []const u8,
};

fn TargetOf(entity: Entity) Target {
    if (!entity.IsActive()) return .{ .Message = "Nothing to edit. Open it with a SurfaceComponent's Edit UVs" };
    const surface = entity.GetComponent(SurfaceComponent) orelse return .{ .Message = "The entity has no SurfaceComponent now" };
    return .{ .Texture = surface.mTexture };
}

/// The texture's size in pixels, null if it can't be loaded. A handle with no texture is the default one's: a surface's
/// handle always has the asset manager to ask (Entity.AddComponent sets it)
fn TextureSize(engine_context: *EngineContext, texture: AssetHandle) ?Vec2(f32) {
    const asset = texture.GetAsset(engine_context, Texture2D, .Now) catch return null;
    const width = asset.GetWidth();
    const height = asset.GetHeight();
    if (width == 0 or height == 0) return null;
    return .{ .x = @floatFromInt(width), .y = @floatFromInt(height) };
}

fn NameOf(entity: Entity) []const u8 {
    const name = entity.GetComponent(NameComponent) orelse return "Entity";
    return name.mName.items;
}
