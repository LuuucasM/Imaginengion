//! The flip tool: Open PNG... shows a texture to drag on (a rectangle picker) as big as the window has room for, each
//! drag on it adds a frame to the list beside it, whose corner and size can be typed or dragged, and Save .flip...
//! writes the frames as one animation, each shown FRAME_MS. Builds its UI under the entity it is on the first frame,
//! and hears its buttons' clicks and the picker's picks because they are all inside that entity.
//! The frames list is the frames: each row's numbers are what is saved, so there is nothing else to keep in step
const std = @import("std");
const IM = @import("IM");
const Entity = IM.Entity;
const Widgets = IM.Widgets;
const WidgetActions = IM.WidgetActions;
const RectPicker = IM.RectPicker;
const SpriteAnimAsset = IM.SpriteAnimAsset;
const EntityComponents = IM.EntityComponents;
const LayoutComponent = EntityComponents.LayoutComponent;
const LayoutItemComponent = EntityComponents.LayoutItemComponent;
const AttribComponent = EntityComponents.AttribComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const NumberFieldComponent = IM.UIComponents.NumberFieldComponent;
const Vec2 = IM.Vec2;
const Script = @This();

/// How long each frame shows, in milliseconds
const FRAME_MS: u32 = 100;
/// Room around the window's edges and between its parts, in the overlay's units (1080 to the window's height)
const MARGIN: f32 = 30;
/// How much of the window's width the frames list takes
const LIST_SHARE: f32 = 0.4;
/// A frame's corner and size, dragged a pixel at a time
const PIXEL_FIELD = NumberFieldComponent{ .mSpeed = 1, .mDecimals = 0 };
const SIZE_FIELD = NumberFieldComponent{ .mSpeed = 1, .mMin = 1, .mDecimals = 0 };
/// A frame row's parts, in order
const ROW_NUMBER = 0;
const ROW_CORNER = 1;
const ROW_SIZE = 2;
const ROW_DELETE = 3;

//what it built, found again by these. None of it is saved: it is built again each run
Root: Entity = .uninit,
OpenButton: Entity = .uninit,
SaveButton: Entity = .uninit,
Message: Entity = .uninit,
/// where the picker goes, which layout sizes to the room left
Area: Entity = .uninit,
Picker: Entity = .uninit,
/// the frames: a row each, in order
List: Entity = .uninit,
/// the open texture's size in pixels, and the room the picker was built for
TextureSize: Vec2(f32) = .{ .x = 0, .y = 0 },
BuiltRoom: Vec2(f32) = .{ .x = 0, .y = 0 },
/// the frame the drag going on is picking, and whether the next pick is a new drag's first
DragRow: Entity = .uninit,
NewDrag: bool = false,

//every frame: the UI built on the first, then the picker kept as big as its room and showing every frame
pub fn OnUpdate(self: *Script, engine_context: *IM.EngineContext, owner: Entity) !IM.ScriptResult {
    if (!self.Root.IsActive()) {
        try self.Build(engine_context, owner);
        return .Continue;
    }
    if (!self.Picker.IsActive()) return .Continue;

    //the room layout gave the area, which changes with the window
    const room = self.Room();
    if (room.x > 1 and room.y > 1 and (@abs(room.x - self.BuiltRoom.x) > 1 or @abs(room.y - self.BuiltRoom.y) > 1)) {
        const texture = self.Picker.GetComponent(SurfaceComponent).?.mTexture;
        //the new one takes its own hold on the texture before the old one lets go of it
        const old = self.Picker;
        self.Picker = try Widgets.RectPicker(engine_context, .{ .Entity = self.Area }, texture, self.TextureSize, room);
        try old.Delete(engine_context);
        self.BuiltRoom = room;
        try self.Area.MarkLayoutDirty(engine_context);
    }

    var rects: std.ArrayList(RectPicker.PixelRect) = .empty;
    var rows = self.List.GetIterator(.Child);
    while (rows.next()) |row| try rects.append(engine_context.Scratch(), RowRect(row));
    try RectPicker.ShowRects(engine_context, self.Picker, rects.items);
    return .Continue;
}

//pointer (mouse) events on it or its children: its buttons' clicks, and a drag starting on the picker
pub fn OnPointerEvent(self: *Script, engine_context: *IM.EngineContext, owner: Entity, event: *const IM.PointerEvent) !IM.ScriptResult {
    switch (event.*) {
        //each event reaches what it happened to and everything it is inside: only the first, the target's own, is acted on
        .PointerPressed => |pressed| if (pressed.mButton == .BUTTON_LEFT and self.Picker.IsActive() and pressed.mTarget.IsInside(self.Picker)) {
            self.NewDrag = true;
        },
        .PointerClicked => |click| if (click.mButton == .BUTTON_LEFT and !owner.Eq(click.mTarget)) {
            if (click.mTarget.IsInside(self.OpenButton)) return try self.Done(self.Open(engine_context));
            if (click.mTarget.IsInside(self.SaveButton)) return try self.Done(self.Save(engine_context));
            var rows = self.List.GetIterator(.Child);
            while (rows.next()) |row| {
                if (click.mTarget.IsInside(Part(row, ROW_DELETE))) return try self.Done(self.DeleteRow(engine_context, row));
            }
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
            //a drag's first pick is a new frame, the rest of it move that frame
            if (self.NewDrag or !self.DragRow.IsActive()) {
                self.NewDrag = false;
                self.DragRow = try self.AddRow(engine_context, rect);
            } else {
                SetRow(Part(self.DragRow, ROW_CORNER), .{ .x = rect.X, .y = rect.Y });
                SetRow(Part(self.DragRow, ROW_SIZE), .{ .x = rect.W, .y = rect.H });
            }
            return .Handled;
        },
        else => {},
    }
    return .Continue;
}

/// A click acted on: no one else needs it
fn Done(_: *Script, result: anyerror!void) !IM.ScriptResult {
    try result;
    return .Handled;
}

/// The window: the buttons and the message line along the top, the texture to drag on and the frames list under them
fn Build(self: *Script, engine_context: *IM.EngineContext, owner: Entity) !void {
    //the whole window, whatever its size
    self.Root = try Widgets.Column(engine_context, .{ .Entity = owner });
    self.Root.GetComponentMut(LayoutComponent).?.mPadding = .All(MARGIN);
    self.Root.GetComponentMut(LayoutComponent).?.mGap = MARGIN;
    self.Root.GetComponentMut(LayoutItemComponent).?.* = .{
        .mWidth = .{ .Percent = 1 },
        .mHeight = .{ .Percent = 1 },
        .mPlacement = .{ .Anchored = .{} },
    };

    const top = try Widgets.Row(engine_context, .{ .Entity = self.Root });
    self.OpenButton = try Widgets.Button(engine_context, .{ .Entity = top }, "Open PNG...");
    self.SaveButton = try Widgets.Button(engine_context, .{ .Entity = top }, "Save .flip...");
    self.Message = try Widgets.Label(engine_context, .{ .Entity = top }, "Open a PNG, then drag on it to add frames");

    //the rest of the height, the texture taking what the list leaves
    const body = try Widgets.Row(engine_context, .{ .Entity = self.Root });
    body.GetComponentMut(LayoutComponent).?.mGap = MARGIN;
    body.GetComponentMut(LayoutComponent).?.mCrossAlign = .Start;
    body.GetComponentMut(LayoutItemComponent).?.* = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 } };

    self.Area = try Widgets.Column(engine_context, .{ .Entity = body });
    self.Area.GetComponentMut(LayoutComponent).?.mMainAlign = .Center;
    self.Area.GetComponentMut(LayoutComponent).?.mCrossAlign = .Center;
    self.Area.GetComponentMut(LayoutItemComponent).?.* = .{ .mWidth = .{ .Fill = 1 }, .mHeight = .{ .Fill = 1 } };

    const side = try Widgets.Column(engine_context, .{ .Entity = body });
    side.GetComponentMut(LayoutComponent).?.mGap = MARGIN / 2;
    side.GetComponentMut(LayoutItemComponent).?.* = .{ .mWidth = .{ .Percent = LIST_SHARE }, .mHeight = .{ .Fill = 1 } };
    _ = try Widgets.Label(engine_context, .{ .Entity = side }, "Frames: corner, then size, in pixels from the top left");
    self.List = try Widgets.ScrollArea(engine_context, .{ .Entity = side });
}

/// The room the area has for the picker, inside its edges
fn Room(self: *Script) Vec2(f32) {
    const size = self.Area.GetComponent(LayoutItemComponent).?.mComputedSize;
    return .{ .x = size.x - MARGIN, .y = size.y - MARGIN };
}

/// Asks for a PNG and shows it to drag on, in place of the one shown before, with no frames yet
fn Open(self: *Script, engine_context: *IM.EngineContext) !void {
    const scratch_allocator = engine_context.Scratch();
    const path = try engine_context.mFileDialogs.OpenFile(scratch_allocator, ".png");
    if (path.len == 0) return;
    const size = PngSize(engine_context, path) catch |err| {
        const line = try std.fmt.allocPrint(scratch_allocator, "{s} can't be read as a PNG: {s}", .{ std.fs.path.basename(path), @errorName(err) });
        return try WidgetActions.ShowLine(engine_context, self.Message, line);
    };

    const assets = &engine_context.mAssetManager;
    var texture = try assets.GetAssetHandle(engine_context, .{ .File = assets.FileSourceOf(path) });
    //the picker takes its own hold on it
    defer texture.ReleaseAsset();
    if (self.Picker.IsActive()) try self.Picker.Delete(engine_context);
    //until layout has sized the area, a room it will be built again for
    const room = self.Room();
    self.BuiltRoom = if (room.x > 1 and room.y > 1) room else .{ .x = 600, .y = 400 };
    self.Picker = try Widgets.RectPicker(engine_context, .{ .Entity = self.Area }, texture, size, self.BuiltRoom);
    self.TextureSize = size;
    try self.Area.MarkLayoutDirty(engine_context);

    var rows = self.List.GetIterator(.Child);
    var old_rows: std.ArrayList(Entity) = .empty;
    while (rows.next()) |row| try old_rows.append(scratch_allocator, row);
    for (old_rows.items) |row| try row.Delete(engine_context);
    self.DragRow = .uninit;
    try self.List.MarkLayoutDirty(engine_context);

    const line = try std.fmt.allocPrint(scratch_allocator, "{s}, {d} x {d} pixels: drag on it to add frames", .{ std.fs.path.basename(path), size.x, size.y });
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

/// Asks where to save, and writes every frame, in order, as one animation
fn Save(self: *Script, engine_context: *IM.EngineContext) !void {
    const scratch_allocator = engine_context.Scratch();
    var rects: std.ArrayList([4]f32) = .empty;
    var ends: std.ArrayList(u32) = .empty;
    var rows = self.List.GetIterator(.Child);
    while (rows.next()) |row| {
        const region = RectPicker.Region.FromPixels(RowRect(row), self.TextureSize);
        try rects.append(scratch_allocator, .{ region.UV0.x, region.UV0.y, region.UV1.x, region.UV1.y });
        try ends.append(scratch_allocator, FRAME_MS * @as(u32, @intCast(ends.items.len + 1)));
    }
    if (rects.items.len == 0) return try WidgetActions.ShowLine(engine_context, self.Message, "No frames yet: open a PNG and drag on it");

    const path = try engine_context.mFileDialogs.SaveFile(scratch_allocator, SpriteAnimAsset.FILE_EXTENSION, null);
    if (path.len == 0) return;
    const anims = [_]SpriteAnimAsset.FileAnim{.{ .Name = "Frames", .Rects = rects.items, .Ends = ends.items }};
    const text = try SpriteAnimAsset.Write(scratch_allocator, &anims);
    std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = path, .data = text }) catch |err| {
        const line = try std.fmt.allocPrint(scratch_allocator, "Couldn't save {s}: {s}", .{ path, @errorName(err) });
        return try WidgetActions.ShowLine(engine_context, self.Message, line);
    };
    const line = try std.fmt.allocPrint(scratch_allocator, "Saved {d} frames to {s}", .{ rects.items.len, std.fs.path.basename(path) });
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

/// A row at the end of the list for `rect`: its number, its corner and size to type into, and a Delete button
fn AddRow(self: *Script, engine_context: *IM.EngineContext, rect: RectPicker.PixelRect) !Entity {
    const row = try Widgets.Row(engine_context, .{ .Entity = self.List });
    row.GetComponentMut(LayoutItemComponent).?.mWidth = .{ .Fill = 1 };
    _ = try Widgets.Label(engine_context, .{ .Entity = row }, "");
    _ = try Widgets.NumberRow(engine_context, .{ .Entity = row }, &.{ rect.X, rect.Y }, PIXEL_FIELD);
    _ = try Widgets.NumberRow(engine_context, .{ .Entity = row }, &.{ rect.W, rect.H }, SIZE_FIELD);
    _ = try Widgets.Button(engine_context, .{ .Entity = row }, "Delete");
    try self.Renumber(engine_context);
    try self.List.MarkLayoutDirty(engine_context);
    return row;
}

fn DeleteRow(self: *Script, engine_context: *IM.EngineContext, row: Entity) !void {
    if (row.Eq(self.DragRow)) self.DragRow = .uninit;
    try row.Delete(engine_context);
    try self.Renumber(engine_context);
    try self.List.MarkLayoutDirty(engine_context);
}

/// Each row's number, from 1, after one is added or taken away
fn Renumber(self: *Script, engine_context: *IM.EngineContext) !void {
    var buffer: [16]u8 = undefined;
    var number: usize = 1;
    var rows = self.List.GetIterator(.Child);
    while (rows.next()) |row| : (number += 1) {
        try WidgetActions.SetText(engine_context, Part(row, ROW_NUMBER), try std.fmt.bufPrint(&buffer, "{d}", .{number}));
    }
}

/// A frame row's rectangle, from its numbers
fn RowRect(row: Entity) RectPicker.PixelRect {
    const corner = RowValues(Part(row, ROW_CORNER));
    const size = RowValues(Part(row, ROW_SIZE));
    return .{ .X = corner.x, .Y = corner.y, .W = size.x, .H = size.y };
}

/// The `index`th child of `row`
fn Part(row: Entity, index: usize) Entity {
    var children = row.GetIterator(.Child);
    var i: usize = 0;
    while (children.next()) |child| : (i += 1) {
        if (i == index) return child;
    }
    return .uninit;
}

/// A number row's two numbers, in order
fn RowValues(numbers: Entity) Vec2(f32) {
    var values = [2]f32{ 0, 0 };
    var index: usize = 0;
    var fields = numbers.GetIterator(.Child);
    while (fields.next()) |field| {
        const attrib = field.GetComponent(AttribComponent) orelse continue;
        if (index < 2) values[index] = @floatCast(attrib.mData.AsFloat());
        index += 1;
    }
    return .{ .x = values[0], .y = values[1] };
}

/// Puts `values` on a number row, which the number fields then show
fn SetRow(numbers: Entity, values: Vec2(f32)) void {
    var index: usize = 0;
    var fields = numbers.GetIterator(.Child);
    while (fields.next()) |field| {
        const attrib = field.GetComponentMut(AttribComponent) orelse continue;
        const value: f64 = if (index == 0) values.x else values.y;
        if (attrib.mData.AsFloat() != value) attrib.mData.SetFromFloat(value);
        index += 1;
    }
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
