//! The flip tool, first version: Open PNG... shows a texture to drag on (a rectangle picker), the drag picks one
//! frame, and Save .flip... writes it as a one-frame animation. Builds its UI under the entity it is on the first
//! frame, and hears its buttons' clicks and the picker's picks because they are all inside that entity
const std = @import("std");
const IM = @import("IM");
const Entity = IM.Entity;
const Widgets = IM.Widgets;
const WidgetActions = IM.WidgetActions;
const RectPicker = IM.RectPicker;
const SpriteAnimAsset = IM.SpriteAnimAsset;
const Vec2 = IM.Vec2;
const Script = @This();

/// The most room the texture is drawn in: drawn as big as fits, keeping its shape
const PICKER_ROOM = Vec2(f32){ .x = 600, .y = 400 };
/// How long the one frame shows, in milliseconds
const FRAME_MS: u32 = 100;

//what it built, found again by these. None of it is saved: it is built again each run
Column: Entity = .uninit,
OpenButton: Entity = .uninit,
SaveButton: Entity = .uninit,
Message: Entity = .uninit,
Picker: Entity = .uninit,
/// the open texture's size in pixels
TextureSize: Vec2(f32) = .{ .x = 0, .y = 0 },

//every frame: the UI built on the first
pub fn OnUpdate(self: *Script, engine_context: *IM.EngineContext, owner: Entity) !IM.ScriptResult {
    if (self.Column.IsActive()) return .Continue;
    self.Column = try Widgets.Column(engine_context, .{ .Entity = owner });
    const buttons = try Widgets.Row(engine_context, .{ .Entity = self.Column });
    self.OpenButton = try Widgets.Button(engine_context, .{ .Entity = buttons }, "Open PNG...");
    self.SaveButton = try Widgets.Button(engine_context, .{ .Entity = buttons }, "Save .flip...");
    self.Message = try Widgets.Label(engine_context, .{ .Entity = self.Column }, "Open a PNG, then drag on it to pick a frame");
    return .Continue;
}

//pointer (mouse) events on it or its children: its buttons' clicks
pub fn OnPointerEvent(self: *Script, engine_context: *IM.EngineContext, owner: Entity, event: *const IM.PointerEvent) !IM.ScriptResult {
    //each click reaches the button and everything it is inside: only the button's own is acted on
    switch (event.*) {
        .PointerClicked => |click| if (click.mButton == .BUTTON_LEFT and !owner.Eq(click.mTarget)) {
            if (click.mTarget.IsInside(self.OpenButton)) try self.Open(engine_context);
            if (click.mTarget.IsInside(self.SaveButton)) try self.Save(engine_context);
            return .Handled;
        },
        else => {},
    }
    return .Continue;
}

//UI events on it or its children: the picker's picks
pub fn OnUIEvent(self: *Script, engine_context: *IM.EngineContext, owner: Entity, event: *const IM.UIEvent) !IM.ScriptResult {
    _ = owner;
    switch (event.*) {
        .ValueChanged => |changed| if (self.Picker.IsActive() and changed.mTarget.Eq(self.Picker)) {
            const rect = RectPicker.PickedOf(self.Picker) orelse return .Continue;
            try RectPicker.ShowRects(engine_context, self.Picker, &.{rect});
            const line = try std.fmt.allocPrint(engine_context.Scratch(), "Frame: {d}, {d}, {d} x {d} pixels from the top left", .{ rect.X, rect.Y, rect.W, rect.H });
            try WidgetActions.ShowLine(engine_context, self.Message, line);
        },
        else => {},
    }
    return .Continue;
}

/// Asks for a PNG and shows it to drag on, in place of the one shown before
fn Open(self: *Script, engine_context: *IM.EngineContext) !void {
    const scratch_allocator = engine_context.Scratch();
    const path = try engine_context.mFileDialogs.OpenFile(scratch_allocator, ".png");
    if (path.len == 0) return;
    const size = PngSize(engine_context, path) catch |err| {
        const line = try std.fmt.allocPrint(scratch_allocator, "{s} can't be read as a PNG: {s}", .{ std.fs.path.basename(path), @errorName(err) });
        return try WidgetActions.ShowLine(engine_context, self.Message, line);
    };

    const assets = &engine_context.mAssetManager;
    const texture = try assets.GetAssetHandle(engine_context, .{ .File = assets.FileSourceOf(path) });
    if (self.Picker.IsActive()) try self.Picker.Delete(engine_context);
    self.Picker = try Widgets.RectPicker(engine_context, .{ .Entity = self.Column }, texture, size, PICKER_ROOM);
    self.TextureSize = size;
    try self.Column.MarkLayoutDirty(engine_context);

    const line = try std.fmt.allocPrint(scratch_allocator, "{s}, {d} x {d} pixels: drag on it to pick a frame", .{ std.fs.path.basename(path), size.x, size.y });
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

/// Asks where to save, and writes the frame picked as a one-frame animation
fn Save(self: *Script, engine_context: *IM.EngineContext) !void {
    const scratch_allocator = engine_context.Scratch();
    const rect = if (self.Picker.IsActive()) RectPicker.PickedOf(self.Picker) else null;
    if (rect == null or rect.?.W == 0) return try WidgetActions.ShowLine(engine_context, self.Message, "Pick a frame first: open a PNG and drag on it");

    const path = try engine_context.mFileDialogs.SaveFile(scratch_allocator, SpriteAnimAsset.FILE_EXTENSION, null);
    if (path.len == 0) return;
    const region = RectPicker.Region.FromPixels(rect.?, self.TextureSize);
    const anims = [_]SpriteAnimAsset.FileAnim{.{
        .Name = "Frame",
        .Rects = &.{.{ region.UV0.x, region.UV0.y, region.UV1.x, region.UV1.y }},
        .Ends = &.{FRAME_MS},
    }};
    const text = try SpriteAnimAsset.Write(scratch_allocator, &anims);
    std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = path, .data = text }) catch |err| {
        const line = try std.fmt.allocPrint(scratch_allocator, "Couldn't save {s}: {s}", .{ path, @errorName(err) });
        return try WidgetActions.ShowLine(engine_context, self.Message, line);
    };
    const line = try std.fmt.allocPrint(scratch_allocator, "Saved {s}", .{std.fs.path.basename(path)});
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

/// The size of the PNG at `path`, from its header, without loading it
fn PngSize(engine_context: *IM.EngineContext, path: []const u8) !Vec2(f32) {
    const contents = try std.Io.Dir.cwd().readFileAlloc(engine_context.Io(), path, engine_context.Scratch(), .limited(256 << 20));
    const signature = "\x89PNG\r\n\x1a\n";
    //the signature, then the IHDR chunk: its length, "IHDR", the width and the height
    if (contents.len < 24 or !std.mem.eql(u8, contents[0..8], signature) or !std.mem.eql(u8, contents[12..16], "IHDR")) return error.NotAPng;
    const width = std.mem.readInt(u32, contents[16..20], .big);
    const height = std.mem.readInt(u32, contents[20..24], .big);
    if (width == 0 or height == 0) return error.NotAPng;
    return .{ .x = @floatFromInt(width), .y = @floatFromInt(height) };
}
