//! The flip tool: Open PNG... shows a texture to drag on (a rectangle picker) as big as the window has room for. The
//! list beside it has a section per animation: its name to type, then its frames, whose corner, size and time shown can
//! be typed or dragged. Each drag on the texture adds a frame to the current animation (the last one clicked in, or
//! made with New animation), whose frames are the ones outlined, and a new frame starts with the time of the one
//! before it. A preview above the list plays the current animation, looping, which Pause holds on the frame it is on.
//! Save .flip... writes every animation to
//! one file.
//! Builds its UI under the entity it is on the first frame, and hears its buttons' clicks and the picker's picks
//! because they are all inside that entity. The list is the animations: its names and numbers are what is saved, so
//! there is nothing else to keep in step
const std = @import("std");
const IM = @import("IM");
const Entity = IM.Entity;
const Widgets = IM.Widgets;
const WidgetActions = IM.WidgetActions;
const UIManager = IM.UIManager;
const RectPicker = IM.RectPicker;
const SpriteAnimAsset = IM.SpriteAnimAsset;
const EntityComponents = IM.EntityComponents;
const LayoutComponent = EntityComponents.LayoutComponent;
const LayoutItemComponent = EntityComponents.LayoutItemComponent;
const AttribComponent = EntityComponents.AttribComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const TextComponent = EntityComponents.TextComponent;
const NumberFieldComponent = IM.UIComponents.NumberFieldComponent;
const LayoutSizing = @FieldType(LayoutItemComponent, "mWidth");
const Vec2 = IM.Vec2;
const Script = @This();

/// How long the first frame shows, in milliseconds. Each one after starts with the time of the one before it
const FIRST_FRAME_MS: u32 = 100;
/// Room around the window's edges and between its parts, in the overlay's units (1080 to the window's height)
const MARGIN: f32 = 30;
/// How much of the window's width the list takes
const LIST_SHARE: f32 = 0.4;
/// The most room the preview's frame is drawn in: as big as fits, keeping its shape
const PREVIEW_ROOM = Vec2(f32){ .x = 300, .y = 300 };
/// A frame's corner and size, dragged a pixel at a time
const PIXEL_FIELD = NumberFieldComponent{ .mSpeed = 1, .mDecimals = 0 };
const SIZE_FIELD = NumberFieldComponent{ .mSpeed = 1, .mMin = 1, .mDecimals = 0 };
/// A frame's time shown, in milliseconds: at least 1, or it would never show
const MS_FIELD = NumberFieldComponent{ .mSpeed = 1, .mMin = 1, .mDecimals = 0 };
/// An animation section's parts: its header first, then its frame rows
const SECTION_HEADER = 0;
/// A header's parts, in order
const HEADER_NAME = 0;
const HEADER_DELETE = 1;
/// A frame row's parts, in order
const ROW_NUMBER = 0;
const ROW_CORNER = 1;
const ROW_SIZE = 2;
const ROW_MS = 3;
const ROW_DELETE = 4;

//what it built, found again by these. None of it is saved: it is built again each run
Root: Entity = .uninit,
OpenButton: Entity = .uninit,
NewButton: Entity = .uninit,
SaveButton: Entity = .uninit,
Message: Entity = .uninit,
/// where the picker goes, which layout sizes to the room left
Area: Entity = .uninit,
Picker: Entity = .uninit,
/// the animations: a section each, in order
List: Entity = .uninit,
/// the section new frames go in, whose frames are outlined
Current: Entity = .uninit,
/// the open texture's size in pixels, and the room the picker was built for
TextureSize: Vec2(f32) = .{ .x = 0, .y = 0 },
BuiltRoom: Vec2(f32) = .{ .x = 0, .y = 0 },
/// the frame the drag going on is picking, and whether the next pick is a new drag's first
DragRow: Entity = .uninit,
NewDrag: bool = false,
/// how many animations have been made, for the next one's name
Made: u32 = 0,
/// the texture showing the current animation's frame, what it is in, and how far into the animation it is, in seconds
Preview: Entity = .uninit,
PreviewBox: Entity = .uninit,
PreviewTime: f32 = 0,
/// the button pausing and playing it, and whether it is held on its frame
PauseButton: Entity = .uninit,
PreviewPaused: bool = false,

//every frame: the UI built on the first, then the picker kept as big as its room and showing the current frames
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
    if (self.Current.IsActive()) {
        var rows = FrameRows(self.Current);
        while (rows.next()) |row| try rects.append(engine_context.Scratch(), RowRect(row));
    }
    try RectPicker.ShowRects(engine_context, self.Picker, rects.items);
    try self.PlayPreview(engine_context);
    return .Continue;
}

//pointer (mouse) events on it or its children: its buttons' clicks, a click in a section, and a drag starting on the
//picker
pub fn OnPointerEvent(self: *Script, engine_context: *IM.EngineContext, owner: Entity, event: *const IM.PointerEvent) !IM.ScriptResult {
    switch (event.*) {
        //each event reaches what it happened to and everything it is inside: only the first, the target's own, is acted on
        .PointerPressed => |pressed| if (pressed.mButton == .BUTTON_LEFT and self.Picker.IsActive() and pressed.mTarget.IsInside(self.Picker)) {
            self.NewDrag = true;
        },
        .PointerClicked => |click| if (click.mButton == .BUTTON_LEFT and !owner.Eq(click.mTarget)) {
            const target = click.mTarget;
            if (target.IsInside(self.OpenButton)) return try Done(self.Open(engine_context));
            if (target.IsInside(self.NewButton)) return try Done(self.NewAnimation(engine_context));
            if (target.IsInside(self.SaveButton)) return try Done(self.Save(engine_context));
            if (target.IsInside(self.PauseButton)) return try Done(self.TogglePause(engine_context));
            var sections = self.List.GetIterator(.Child);
            while (sections.next()) |section| {
                if (!target.IsInside(section)) continue;
                if (target.IsInside(Part(Part(section, SECTION_HEADER), HEADER_DELETE))) return try Done(self.DeleteSection(engine_context, section));
                var rows = FrameRows(section);
                while (rows.next()) |row| {
                    if (target.IsInside(Part(row, ROW_DELETE))) return try Done(self.DeleteRow(engine_context, section, row));
                }
                //anywhere else in it: its name, a number, a gap
                return try Done(self.MakeCurrent(engine_context, section));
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
            //a drag's first pick is a new frame of the current animation, the rest of it move that frame
            if (self.NewDrag or !self.DragRow.IsActive()) {
                self.NewDrag = false;
                if (!self.Current.IsActive()) try self.NewAnimation(engine_context);
                self.DragRow = try self.AddRow(engine_context, self.Current, rect);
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
fn Done(result: anyerror!void) !IM.ScriptResult {
    try result;
    return .Handled;
}

/// The window: the buttons and the message line along the top, the texture to drag on and the list under them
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
    self.NewButton = try Widgets.Button(engine_context, .{ .Entity = top }, "New animation");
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
    const preview_bar = try Widgets.Row(engine_context, .{ .Entity = side });
    _ = try Widgets.Label(engine_context, .{ .Entity = preview_bar }, "Preview: the current animation, looping");
    self.PauseButton = try Widgets.Button(engine_context, .{ .Entity = preview_bar }, "Pause");
    //as tall as the biggest frame drawn, so the list under it stays put as frames of other shapes play
    self.PreviewBox = try Widgets.Column(engine_context, .{ .Entity = side });
    self.PreviewBox.GetComponentMut(LayoutComponent).?.mMainAlign = .Center;
    self.PreviewBox.GetComponentMut(LayoutComponent).?.mCrossAlign = .Center;
    self.PreviewBox.GetComponentMut(LayoutItemComponent).?.mHeight = .{ .Fixed = PREVIEW_ROOM.y };
    _ = try Widgets.Label(engine_context, .{ .Entity = side }, "Each frame: corner and size in pixels from the top left, then milliseconds shown");
    self.List = try Widgets.ScrollArea(engine_context, .{ .Entity = side });
    self.List.GetComponentMut(LayoutComponent).?.mGap = MARGIN;
}

/// The room the area has for the picker, inside its edges
fn Room(self: *Script) Vec2(f32) {
    const size = self.Area.GetComponent(LayoutItemComponent).?.mComputedSize;
    return .{ .x = size.x - MARGIN, .y = size.y - MARGIN };
}

/// Asks for a PNG and shows it to drag on, in place of the one shown before, with one empty animation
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
    if (self.Preview.IsActive()) try self.Preview.Delete(engine_context);
    self.Preview = try Widgets.Image(engine_context, .{ .Entity = self.PreviewBox }, texture, PREVIEW_ROOM);
    self.Preview.GetComponentMut(SurfaceComponent).?.mTexOptions.mIsTransparent = true;
    self.Preview.GetComponentMut(SurfaceComponent).?.mShouldRender = false;
    try self.PreviewBox.MarkLayoutDirty(engine_context);

    //the old texture's animations mean nothing on this one
    var sections = self.List.GetIterator(.Child);
    var old_sections: std.ArrayList(Entity) = .empty;
    while (sections.next()) |section| try old_sections.append(scratch_allocator, section);
    for (old_sections.items) |section| try section.Delete(engine_context);
    self.Current = .uninit;
    self.DragRow = .uninit;
    self.Made = 0;
    try self.NewAnimation(engine_context);

    const line = try std.fmt.allocPrint(scratch_allocator, "{s}, {d} x {d} pixels: drag on it to add frames", .{ std.fs.path.basename(path), size.x, size.y });
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

/// A new animation at the end of the list, with no frames, which new frames now go in
fn NewAnimation(self: *Script, engine_context: *IM.EngineContext) !void {
    self.Made += 1;
    var buffer: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&buffer, "Animation {d}", .{self.Made});

    const section = try Widgets.Column(engine_context, .{ .Entity = self.List });
    section.GetComponentMut(LayoutComponent).?.mGap = MARGIN / 3;
    const header = try Widgets.Row(engine_context, .{ .Entity = section });
    header.GetComponentMut(LayoutItemComponent).?.mWidth = .{ .Fill = 1 };
    _ = try Widgets.TextField(engine_context, .{ .Entity = header }, name);
    _ = try Widgets.Button(engine_context, .{ .Entity = header }, "Delete animation");
    try self.List.MarkLayoutDirty(engine_context);
    try self.MakeCurrent(engine_context, section);
}

/// New frames go in `section` from now on, and its frames are the ones outlined
fn MakeCurrent(self: *Script, engine_context: *IM.EngineContext, section: Entity) !void {
    if (!section.Eq(self.Current)) {
        self.DragRow = .uninit;
        self.PreviewTime = 0;
    }
    self.Current = section;
    const line = try std.fmt.allocPrint(engine_context.Scratch(), "Adding frames to \"{s}\": drag on the texture", .{SectionName(section)});
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

fn DeleteSection(self: *Script, engine_context: *IM.EngineContext, section: Entity) !void {
    const was_current = section.Eq(self.Current);
    try section.Delete(engine_context);
    try self.List.MarkLayoutDirty(engine_context);
    if (!was_current) return;
    //the last one left takes over, if there is one
    self.Current = .uninit;
    self.DragRow = .uninit;
    var last: ?Entity = null;
    var sections = self.List.GetIterator(.Child);
    while (sections.next()) |other| {
        if (!other.Eq(section)) last = other;
    }
    if (last) |other| try self.MakeCurrent(engine_context, other) else try WidgetActions.ShowLine(engine_context, self.Message, "No animations: New animation, or drag on the texture, makes one");
}

/// Asks where to save, and writes every animation, its frames in order. Nothing is written while one has no name, the
/// same name as another, or no frames
fn Save(self: *Script, engine_context: *IM.EngineContext) !void {
    const scratch_allocator = engine_context.Scratch();
    var anims: std.ArrayList(SpriteAnimAsset.FileAnim) = .empty;
    var sections = self.List.GetIterator(.Child);
    while (sections.next()) |section| {
        const name = SectionName(section);
        const problem: ?[]const u8 = if (name.len == 0)
            "An animation has no name"
        else if (name.len > IM.EntityComponents.SpriteAnimComponent.MAX_NAME_LEN)
            try std.fmt.allocPrint(scratch_allocator, "\"{s}\" is too long a name: at most {d} characters", .{ name, IM.EntityComponents.SpriteAnimComponent.MAX_NAME_LEN })
        else for (anims.items) |before| {
            if (std.mem.eql(u8, before.Name, name)) break try std.fmt.allocPrint(scratch_allocator, "Two animations are called \"{s}\"", .{name});
        } else null;
        if (problem) |line| return try WidgetActions.ShowLine(engine_context, self.Message, line);

        var rects: std.ArrayList([4]f32) = .empty;
        var ends: std.ArrayList(u32) = .empty;
        var end: u32 = 0;
        var rows = FrameRows(section);
        while (rows.next()) |row| {
            const region = RectPicker.Region.FromPixels(RowRect(row), self.TextureSize);
            try rects.append(scratch_allocator, .{ region.UV0.x, region.UV0.y, region.UV1.x, region.UV1.y });
            //the file keeps when each frame ends: the times added up
            end += RowMs(row);
            try ends.append(scratch_allocator, end);
        }
        if (rects.items.len == 0) {
            const line = try std.fmt.allocPrint(scratch_allocator, "\"{s}\" has no frames: drag on the texture, or delete it", .{name});
            return try WidgetActions.ShowLine(engine_context, self.Message, line);
        }
        try anims.append(scratch_allocator, .{ .Name = try scratch_allocator.dupe(u8, name), .Rects = rects.items, .Ends = ends.items });
    }
    if (anims.items.len == 0) return try WidgetActions.ShowLine(engine_context, self.Message, "No animations yet: open a PNG and drag on it");

    const path = try engine_context.mFileDialogs.SaveFile(scratch_allocator, SpriteAnimAsset.FILE_EXTENSION, null);
    if (path.len == 0) return;
    const text = try SpriteAnimAsset.Write(scratch_allocator, anims.items);
    std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = path, .data = text }) catch |err| {
        const line = try std.fmt.allocPrint(scratch_allocator, "Couldn't save {s}: {s}", .{ path, @errorName(err) });
        return try WidgetActions.ShowLine(engine_context, self.Message, line);
    };
    const line = try std.fmt.allocPrint(scratch_allocator, "Saved {d} animations to {s}", .{ anims.items.len, std.fs.path.basename(path) });
    try WidgetActions.ShowLine(engine_context, self.Message, line);
}

/// Moves the preview on by the frame's time and shows the current animation's frame for it, drawn as big as fits in
/// PREVIEW_ROOM keeping its shape. Shows nothing while there is no animation with frames
fn PlayPreview(self: *Script, engine_context: *IM.EngineContext) !void {
    if (!self.Preview.IsActive()) return;
    const surface = self.Preview.GetComponentMut(SurfaceComponent).?;
    const length = if (self.Current.IsActive()) SectionLength(self.Current) else 0;
    surface.mShouldRender = length > 0;
    if (length == 0) return;

    //looping: kept within the animation's length, so it never grows big enough to lose its fraction. Paused, it stays
    //where it is, still showing that frame as it is edited
    const length_seconds = @as(f32, @floatFromInt(length)) / 1000;
    const step = if (self.PreviewPaused) 0 else engine_context.mDT;
    self.PreviewTime = @mod(self.PreviewTime + step, length_seconds);
    const time_ms: u32 = @intFromFloat(self.PreviewTime * 1000);
    //the first frame that hasn't ended yet, as the game's SpriteAnimAsset.FrameAt finds it
    var showing: Entity = .uninit;
    var end: u32 = 0;
    var rows = FrameRows(self.Current);
    while (rows.next()) |row| {
        showing = row;
        end += RowMs(row);
        if (time_ms < end) break;
    }

    const rect = RowRect(showing);
    const region = RectPicker.Region.FromPixels(rect, self.TextureSize);
    surface.mTexOptions.mTextureUV0 = region.UV0;
    surface.mTexOptions.mTextureUV1 = region.UV1;
    //a frame of another shape changes the preview's
    const size = RectPicker.FitSize(.{ .x = @max(1, rect.W), .y = @max(1, rect.H) }, PREVIEW_ROOM);
    const item = self.Preview.GetComponentMut(LayoutItemComponent).?;
    if (!std.meta.eql(item.mWidth, LayoutSizing{ .Fixed = size.x }) or !std.meta.eql(item.mHeight, LayoutSizing{ .Fixed = size.y })) {
        item.mWidth = .{ .Fixed = size.x };
        item.mHeight = .{ .Fixed = size.y };
        try self.PreviewBox.MarkLayoutDirty(engine_context);
    }
}

/// Holds the preview on the frame it is on, or plays it on from there
fn TogglePause(self: *Script, engine_context: *IM.EngineContext) !void {
    self.PreviewPaused = !self.PreviewPaused;
    const label = UIManager.LabelOf(self.PauseButton) orelse return;
    try WidgetActions.SetText(engine_context, label, if (self.PreviewPaused) "Play" else "Pause");
}

/// How long a section's animation is, in milliseconds: its frames' times added up
fn SectionLength(section: Entity) u32 {
    var length: u32 = 0;
    var rows = FrameRows(section);
    while (rows.next()) |row| length += RowMs(row);
    return length;
}

/// A row at the end of `section` for `rect`: its number, its corner, size and time shown to type into, and a Delete
/// button. Its time is the section's last row's, the first's FIRST_FRAME_MS
fn AddRow(self: *Script, engine_context: *IM.EngineContext, section: Entity, rect: RectPicker.PixelRect) !Entity {
    var ms = FIRST_FRAME_MS;
    var rows = FrameRows(section);
    while (rows.next()) |row| ms = RowMs(row);

    const row = try Widgets.Row(engine_context, .{ .Entity = section });
    row.GetComponentMut(LayoutItemComponent).?.mWidth = .{ .Fill = 1 };
    _ = try Widgets.Label(engine_context, .{ .Entity = row }, "");
    _ = try Widgets.NumberRow(engine_context, .{ .Entity = row }, &.{ rect.X, rect.Y }, PIXEL_FIELD);
    _ = try Widgets.NumberRow(engine_context, .{ .Entity = row }, &.{ rect.W, rect.H }, SIZE_FIELD);
    _ = try Widgets.NumberField(engine_context, .{ .Entity = row }, .{ .uint32 = ms }, MS_FIELD);
    _ = try Widgets.Button(engine_context, .{ .Entity = row }, "Delete");
    try Renumber(engine_context, section);
    try self.List.MarkLayoutDirty(engine_context);
    return row;
}

fn DeleteRow(self: *Script, engine_context: *IM.EngineContext, section: Entity, row: Entity) !void {
    if (row.Eq(self.DragRow)) self.DragRow = .uninit;
    try row.Delete(engine_context);
    try Renumber(engine_context, section);
    try self.List.MarkLayoutDirty(engine_context);
    try self.MakeCurrent(engine_context, section);
}

/// Each of `section`'s rows' numbers, from 1, after one is added or taken away
fn Renumber(engine_context: *IM.EngineContext, section: Entity) !void {
    var buffer: [16]u8 = undefined;
    var number: usize = 1;
    var rows = FrameRows(section);
    while (rows.next()) |row| : (number += 1) {
        try WidgetActions.SetText(engine_context, Part(row, ROW_NUMBER), try std.fmt.bufPrint(&buffer, "{d}", .{number}));
    }
}

/// The name typed into a section's header
fn SectionName(section: Entity) []const u8 {
    const field = Part(Part(section, SECTION_HEADER), HEADER_NAME);
    const label = UIManager.LabelOf(field) orelse return "";
    const text = label.GetComponent(TextComponent) orelse return "";
    return std.mem.trim(u8, text.mText.items, " ");
}

/// A section's frame rows, in order: its children after its header
fn FrameRows(section: Entity) @TypeOf(section.GetIterator(.Child)) {
    var rows = section.GetIterator(.Child);
    _ = rows.next();
    return rows;
}

/// A frame row's rectangle, from its numbers
fn RowRect(row: Entity) RectPicker.PixelRect {
    const corner = RowValues(Part(row, ROW_CORNER));
    const size = RowValues(Part(row, ROW_SIZE));
    return .{ .X = corner.x, .Y = corner.y, .W = size.x, .H = size.y };
}

/// How long a frame row's frame shows, in milliseconds: at least 1
fn RowMs(row: Entity) u32 {
    const attrib = Part(row, ROW_MS).GetComponent(AttribComponent) orelse return FIRST_FRAME_MS;
    return @max(1, @as(u32, @intFromFloat(@max(0, attrib.mData.AsFloat()))));
}

/// The `index`th child of `parent`
fn Part(parent: Entity, index: usize) Entity {
    var children = parent.GetIterator(.Child);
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
