//! The theme editor, in the editor's own UI: a floating window for a theme file (.imtheme), opened by double clicking the
//! file in the Content Browser (OpenThemeEvent). Its styles are listed on the left, and the picked one's options are on the
//! right: its name, then each color, size and font with a tick for whether the style has it. One left unticked leaves the
//! entity as it is. Add Style adds one with nothing ticked, and a style's right-click menu duplicates or deletes it.
//! The window edits a copy of the theme (mTheme), and every edit is put into the loaded one straight away, so whatever is
//! styled by it shows it. Only Save writes the file. Closing the window without saving has the file read again, which puts
//! the theme back.
//! One window, for one theme at a time: another opens in its place, but not over edits that aren't saved
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ThemeAsset = @import("../ECSComponents/AComponents.zig").ThemeAsset;
const UIManager = @import("../UI/UIManager.zig");
const State = @import("../UI/StyleSystem.zig").State;
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const PointerDroppedEvent = @import("../Events/PointerEventData.zig").PointerDroppedEvent;
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const AttribComponent = EntityComponents.AttribComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const SelectedTag = EntityComponents.SelectedTag;
const TextComponent = EntityComponents.TextComponent;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec4 = MathTypes.Vec4;

const ThemeEditorPanel = @This();

/// Where the window opens, from the middle of the editor UI, and how big it is
const AT = Vec2(f32){ .x = -200, .y = 40 };
const SIZE = Vec2(f32){ .x = 660, .y = 640 };
/// How wide the list of styles is, and an option's name
const LIST_WIDTH: f32 = 160;
const NAME_WIDTH: f32 = 120;

/// A color ticked with no Normal color to start from is this: too loud to be taken for one that was picked
pub const UNPICKED_COLOR = Vec4(f32){ .x = 0.6, .y = 0, .z = 1, .w = 1 };
/// What a new style is called until it is named, with a number after it if there is one already
const NEW_NAME = "NewStyle";
const NO_STYLES = "No styles yet. Add one, then type its name into a StyleComponent's Style";
/// Said under the sizes: a theme's are the editor's, and grow with where they are used (StyleSystem.ThemeUnit)
const SIZES_NOTE = std.fmt.comptimePrint("In a game's overlay sizes are {d} times as big: a font size of 16 is {d} there", .{ ThemeAsset.GAME_OVERLAY_UNIT, 16 * ThemeAsset.GAME_OVERLAY_UNIT });

/// The parts of an element a style colors, and its sizes: the fields of ThemeAsset.Style
const Part = enum { Background, Border, Text };
const Size = enum { CornerRadius, BorderWidth, FontSize };

/// The options as they are shown, a folding section for each part
const Section = struct { Part: Part, Size: Size, SizeName: []const u8, HasFont: bool = false };
const SECTIONS = [_]Section{
    .{ .Part = .Background, .Size = .CornerRadius, .SizeName = "Corner Radius" },
    .{ .Part = .Border, .Size = .BorderWidth, .SizeName = "Width" },
    .{ .Part = .Text, .Size = .FontSize, .SizeName = "Font Size", .HasFont = true },
};

pub const Option = union(enum) {
    Color: struct { Part: Part, State: State },
    Size: Size,
};

/// A widget of the options: an option's tick (its checkbox's box), or its value (a color or number field)
pub const Control = struct {
    Entity: Entity,
    Option: Option,
    Is: enum { Tick, Value },
};

mWindow: Entity = .uninit,
mTitle: Entity = .uninit,
mContent: Entity = .uninit,
mAdd: Entity = .uninit,
mSave: Entity = .uninit,
/// Why there is nothing to show, or what couldn't be done
mMessage: Entity = .uninit,
/// The list's and the options' panes, side by side, and what was last built in each
mListPane: Entity = .uninit,
mOptionsPane: Entity = .uninit,
mList: ?Entity = null,
mOptions: ?Entity = null,
/// The styles' rows in the list, in the theme's order, and the menu right clicking one opens, for the one it was opened on
mRows: std.ArrayList(Entity) = .empty,
mRowMenu: Entity = .uninit,
mDuplicate: Entity = .uninit,
mDelete: Entity = .uninit,
mMenuStyle: usize = 0,

/// The style the options were built for: what they write to. Null while there are none
mShownStyle: ?usize = null,
/// The name's text field's text, which TextSubmitted is sent from
mName: Entity = .uninit,
mFont: Entity = .uninit,
mClearFont: Entity = .uninit,
mControls: std.ArrayList(Control) = .empty,
/// The sections' contents, and which are unfolded, kept from one build to the next
mSections: [SECTIONS.len]Entity = @splat(.uninit),
mUnfolded: [SECTIONS.len]bool = @splat(true),

/// The theme file being edited, uninit for none, and where it is: a project opened since changes what its path means
mFile: AssetHandle = .uninit,
mAbsPath: std.ArrayList(u8) = .empty,
/// The theme as edited, and as text what the file has (ThemeAsset.ToJson)
mTheme: ThemeAsset = .{},
mSavedText: std.ArrayList(u8) = .empty,
mModified: bool = false,
mPicked: usize = 0,
/// What has to be built again, in the next Update: an edit comes from a widget that would go
mListStale: bool = false,
mOptionsStale: bool = false,
/// The name gets the keyboard once the options are built: a style was just added
mNamesNew: bool = false,

/// Builds the window, closed and empty, at the top of `scene`
pub fn Build(engine_context: *EngineContext, scene: Scene) !ThemeEditorPanel {
    const zone = Tracy.ZoneInit("ThemeEditorPanel::Build", @src());
    defer zone.Deinit();
    const window = try Widgets.FloatingWindow(engine_context, scene, "Theme", SIZE, AT);
    var self = ThemeEditorPanel{ .mWindow = window.Window, .mTitle = window.TitleBar, .mContent = window.Content };

    const buttons = try Widgets.Row(engine_context, .{ .Entity = window.Content });
    self.mAdd = try Widgets.Button(engine_context, .{ .Entity = buttons }, "Add Style");
    self.mSave = try Widgets.Button(engine_context, .{ .Entity = buttons }, "Save");
    self.mMessage = try Widgets.Label(engine_context, .{ .Entity = window.Content }, "");

    const panes = try Widgets.Row(engine_context, .{ .Entity = window.Content });
    const panes_layout = panes.GetComponentMut(LayoutComponent).?;
    panes_layout.mWidth = .{ .Fill = 1 };
    panes_layout.mCrossAlign = .Start;
    self.mListPane = try Widgets.Column(engine_context, .{ .Entity = panes });
    self.mListPane.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = LIST_WIDTH };
    self.mOptionsPane = try Widgets.Column(engine_context, .{ .Entity = panes });

    self.mRowMenu = try Widgets.NewContextMenu(engine_context, window.Window);
    self.mDuplicate = try Widgets.MenuItem(engine_context, self.mRowMenu, "Duplicate", .{});
    self.mDelete = try Widgets.MenuItem(engine_context, self.mRowMenu, "Delete", .{});

    try WidgetActions.CloseWindow(engine_context, self.mWindow);
    return self;
}

/// Edits not saved are lost, as when the window is closed
pub fn Deinit(self: *ThemeEditorPanel, engine_context: *EngineContext) void {
    const keep_allocator = engine_context.ProgramKeep();
    self.LetGo(engine_context);
    self.mRows.deinit(keep_allocator);
    self.mControls.deinit(keep_allocator);
    self.mAbsPath.deinit(keep_allocator);
    self.mSavedText.deinit(keep_allocator);
}

pub fn IsOpen(self: ThemeEditorPanel) bool {
    return WidgetActions.IsWindowOpen(self.mWindow);
}

/// Opens the window in front of the others on the theme `file`, taking over the caller's reference on the handle. Not
/// over another theme's edits that aren't saved, which `notice` (SaveNotice) says
pub fn Open(self: *ThemeEditorPanel, engine_context: *EngineContext, file: AssetHandle, notice: anytype) !void {
    var handle = file;
    //closed this frame, and not seen to yet
    if (self.mFile.IsIDValid() and !self.IsOpen()) try self.Close(engine_context, notice);

    if (self.mFile.IsIDValid() and (self.mFile.mID == handle.mID or self.mModified)) {
        const same = self.mFile.mID == handle.mID;
        handle.ReleaseAsset();
        try WidgetActions.OpenWindow(engine_context, self.mWindow);
        if (!same) try notice.Show(engine_context, "Save or close {s} first", .{self.Name()});
        return;
    }
    const asset = handle.GetAsset(engine_context, ThemeAsset, .Now) catch {
        //why is logged already
        try notice.Show(engine_context, "Couldn't read {s}, see the log", .{NameOf(handle)});
        return handle.ReleaseAsset();
    };

    self.LetGo(engine_context);
    self.mFile = handle;
    errdefer self.LetGo(engine_context);
    const keep_allocator = engine_context.ProgramKeep();
    const file_data = handle.GetFileMetaData();
    self.mAbsPath.clearRetainingCapacity();
    try self.mAbsPath.appendSlice(keep_allocator, try engine_context.mAssetManager.GetAbsPath(engine_context.ProgramScratch(), file_data.mRelPath.items, file_data.mPathType));
    try self.Take(engine_context, asset);
    self.mPicked = 0;
    try WidgetActions.OpenWindow(engine_context, self.mWindow);
}

/// Once a frame, before the style pass, while a theme is open: a closed window lets go of it, a file changed on disk is
/// caught up with, and what an edit made stale is built again. `notice` says when edits were thrown away, or kept over the
/// file's (SaveNotice)
pub fn Update(self: *ThemeEditorPanel, engine_context: *EngineContext, notice: anytype) !void {
    const zone = Tracy.ZoneInit("ThemeEditorPanel::Update", @src());
    defer zone.Deinit();
    if (!self.mFile.IsIDValid()) return;
    if (!self.IsOpen()) return try self.Close(engine_context, notice);

    if (engine_context.mAssetManager.FileChanged(self.mFile.mID)) try self.CatchUp(engine_context, notice);
    if (self.mListStale) try self.BuildList(engine_context);
    if (self.mOptionsStale) try self.BuildOptions(engine_context);

    const title = try std.fmt.allocPrint(engine_context.ProgramScratch(), "{s}{s}", .{ self.Name(), if (self.mModified) " *" else "" });
    try WidgetActions.SetText(engine_context, self.mTitle, title);
    try WidgetActions.SetDisabled(engine_context, self.mSave, !self.mModified);
}

/// The theme's name, its file's
pub fn Name(self: *const ThemeEditorPanel) []const u8 {
    return NameOf(self.mFile);
}

fn NameOf(file: AssetHandle) []const u8 {
    return std.fs.path.stem(file.GetFileMetaData().mRelPath.items);
}

pub fn IsSaveButton(self: *const ThemeEditorPanel, entity: Entity) bool {
    return self.mFile.IsIDValid() and self.mSave.Eq(entity);
}

/// Writes the theme to its file
pub fn Save(self: *ThemeEditorPanel, engine_context: *EngineContext) !void {
    const text = try self.mTheme.ToJson(engine_context.ProgramScratch());
    try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = self.mAbsPath.items, .data = text });
    try self.SetSaved(engine_context, text);
    self.mModified = false;
}

fn SetSaved(self: *ThemeEditorPanel, engine_context: *EngineContext, text: []const u8) !void {
    self.mSavedText.clearRetainingCapacity();
    try self.mSavedText.appendSlice(engine_context.ProgramKeep(), text);
}

//------------------------------clicks, drops and edits------------------------------

/// A left click on `entity`: a style picked, or one of the window's buttons or menu items, other than Save, which is the
/// editor's to run (IsSaveButton)
pub fn OnLeftClick(self: *ThemeEditorPanel, engine_context: *EngineContext, entity: Entity) !void {
    if (!self.mFile.IsIDValid()) return;
    if (entity.Eq(self.mAdd)) return try self.Add(engine_context, NEW_NAME, .{});
    if (entity.Eq(self.mDuplicate)) {
        if (self.mMenuStyle >= self.mTheme.mStyles.count()) return;
        return try self.Add(engine_context, self.mTheme.mStyles.keys()[self.mMenuStyle], self.mTheme.mStyles.values()[self.mMenuStyle]);
    }
    if (entity.Eq(self.mDelete)) {
        if (self.mMenuStyle >= self.mTheme.mStyles.count()) return;
        self.mTheme.RemoveStyle(engine_context.ProgramKeep(), self.mMenuStyle);
        if (self.mPicked > self.mMenuStyle or self.mPicked == self.mTheme.mStyles.count()) self.mPicked -|= 1;
        return try self.StylesChanged(engine_context);
    }
    if (self.mShownStyle != null and entity.Eq(self.mClearFont)) return try self.SetFont(engine_context, .uninit);
    for (self.mRows.items, 0..) |row, i| {
        if (!row.Eq(entity)) continue;
        self.mPicked = i;
        self.mOptionsStale = true;
        return;
    }
}

/// A right click on `entity`: on a style's row, its menu is about to open
pub fn OnRightClick(self: *ThemeEditorPanel, entity: Entity) void {
    for (self.mRows.items, 0..) |row, i| {
        if (row.Eq(entity)) self.mMenuStyle = i;
    }
}

/// A font from the Content Browser dropped on the font's box
pub fn OnDrop(self: *ThemeEditorPanel, engine_context: *EngineContext, on: Entity, dropped: PointerDroppedEvent) !void {
    if (self.mShownStyle == null or !on.Eq(self.mFont)) return;
    const file_ref = dropped.mSource.GetComponent(FileRefComponent) orelse return;
    var font = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = file_ref.mRelPath.items, .path_type = file_ref.mPathType } });
    //the style takes a reference of its own
    defer font.ReleaseAsset();
    try self.SetFont(engine_context, font);
}

/// One of the frame's UI events: an option ticked or its value changed, or the name kept
pub fn OnUIEvent(self: *ThemeEditorPanel, engine_context: *EngineContext, event: EntityUIEvent) !void {
    const index = self.mShownStyle orelse return;
    switch (event.mEvent) {
        //one event per entity in the chain: the field's own
        .TextSubmitted => |submitted| if (event.mEntity.Eq(self.mName) and submitted.mTarget.Eq(self.mName)) try self.Rename(engine_context, index),
        .ValueChanged => for (self.mControls.items) |control| {
            if (!control.Entity.Eq(event.mEntity)) continue;
            const style = &self.mTheme.mStyles.values()[index];
            switch (control.Is) {
                .Tick => {
                    SetTicked(style, control.Option, control.Entity.HasComponent(SelectedTag));
                    self.mOptionsStale = true;
                },
                .Value => switch (control.Option) {
                    .Color => |color| ColorOf(style, color.Part, color.State).* = WidgetActions.ColorOf(control.Entity),
                    .Size => |size| SizeOf(style, size).* = control.Entity.GetComponent(AttribComponent).?.mData.AsFloat(f32),
                },
            }
            return try self.Edited(engine_context);
        },
        else => {},
    }
}

/// Whether a style has an option. One it is given starts as something to see: a color as the Normal one, which it was
/// showing already
fn SetTicked(style: *ThemeAsset.Style, option: Option, ticked: bool) void {
    switch (option) {
        .Color => |color| {
            const start = ColorOf(style, color.Part, .Normal).* orelse UNPICKED_COLOR;
            ColorOf(style, color.Part, color.State).* = if (ticked) start else null;
        },
        .Size => |size| SizeOf(style, size).* = if (ticked) @as(f32, switch (size) {
            .CornerRadius => 4,
            .BorderWidth => 1,
            .FontSize => Widgets.TEXT_SIZE,
        }) else null,
    }
}

fn ColorOf(style: *ThemeAsset.Style, part: Part, state: State) *?Vec4(f32) {
    const colors = switch (part) {
        inline else => |p| &@field(style, @tagName(p)),
    };
    return switch (state) {
        inline else => |s| &@field(colors, @tagName(s)),
    };
}

fn SizeOf(style: *ThemeAsset.Style, size: Size) *?f32 {
    return switch (size) {
        inline else => |s| &@field(style, @tagName(s)),
    };
}

fn SetFont(self: *ThemeEditorPanel, engine_context: *EngineContext, font: AssetHandle) !void {
    const style = &self.mTheme.mStyles.values()[self.mShownStyle.?];
    font.RetainAsset();
    style.Font.ReleaseAsset();
    style.Font = font;
    self.mOptionsStale = true;
    try self.Edited(engine_context);
}

/// A new style after the others, called `name`, or that with a number if there is one, and picked, for its name to be typed
fn Add(self: *ThemeEditorPanel, engine_context: *EngineContext, name: []const u8, style: ThemeAsset.Style) !void {
    var free_name = name;
    var number: usize = 2;
    while (self.mTheme.mStyles.contains(free_name)) : (number += 1) {
        free_name = try std.fmt.allocPrint(engine_context.ProgramScratch(), "{s}{d}", .{ name, number });
    }
    try self.mTheme.AddStyle(engine_context.ProgramKeep(), free_name, style);
    self.mPicked = self.mTheme.mStyles.count() - 1;
    self.mNamesNew = true;
    try self.StylesChanged(engine_context);
}

/// The name typed, kept if it is one and no other style has it: two of a name couldn't be told apart in the file
fn Rename(self: *ThemeEditorPanel, engine_context: *EngineContext, index: usize) !void {
    const old_name = self.mTheme.mStyles.keys()[index];
    const name = std.mem.trim(u8, self.mName.GetComponent(TextComponent).?.mText.items, " \t");
    if (name.len > 0 and !std.mem.eql(u8, name, old_name)) {
        if (self.mTheme.mStyles.contains(name)) {
            const message = try std.fmt.allocPrint(engine_context.ProgramScratch(), "There is already a style called {s}", .{name});
            try WidgetActions.ShowLine(engine_context, self.mMessage, message);
        } else {
            try self.mTheme.RenameStyle(engine_context.ProgramKeep(), index, name);
            self.mListStale = true;
            try self.Edited(engine_context);
        }
    }
    //what was typed may not be what was kept
    try WidgetActions.SetText(engine_context, self.mName, self.mTheme.mStyles.keys()[index]);
}

/// A style was added or deleted: the options shown may not be the same style's any more, so they write to none until they
/// are built again
fn StylesChanged(self: *ThemeEditorPanel, engine_context: *EngineContext) !void {
    self.mShownStyle = null;
    self.mListStale = true;
    self.mOptionsStale = true;
    try self.Edited(engine_context);
}

fn Edited(self: *ThemeEditorPanel, engine_context: *EngineContext) !void {
    self.mModified = !std.mem.eql(u8, try self.mTheme.ToJson(engine_context.ProgramScratch()), self.mSavedText.items);
    try WidgetActions.ShowLine(engine_context, self.mMessage, if (self.mTheme.mStyles.count() == 0) NO_STYLES else "");
    try self.Apply(engine_context);
}

//------------------------------the loaded theme------------------------------

/// Puts the theme as edited into the loaded one, and has everything styled by it take its style again
fn Apply(self: *ThemeEditorPanel, engine_context: *EngineContext) !void {
    const asset = self.mFile.GetAsset(engine_context, ThemeAsset, .Now) catch return;
    const keep_allocator = engine_context.mAssetManager.KeepFor(ThemeAsset);
    const copy = try self.mTheme.Clone(engine_context, keep_allocator);
    asset.Deinit(engine_context, keep_allocator);
    asset.* = copy;
    for (engine_context.Worlds()) |world| try world.mUIManager.MarkThemeDirty(engine_context, self.mFile.mID);
}

/// The loaded theme becomes the one edited, with nothing to save
fn Take(self: *ThemeEditorPanel, engine_context: *EngineContext, asset: *const ThemeAsset) !void {
    const keep_allocator = engine_context.ProgramKeep();
    const copy = try asset.Clone(engine_context, keep_allocator);
    self.mTheme.Deinit(engine_context, keep_allocator);
    self.mTheme = copy;
    try self.SetSaved(engine_context, try copy.ToJson(engine_context.ProgramScratch()));
    self.mModified = false;
    self.mShownStyle = null;
    self.mListStale = true;
    self.mOptionsStale = true;
    try WidgetActions.ShowLine(engine_context, self.mMessage, if (copy.mStyles.count() == 0) NO_STYLES else "");
}

/// The file changed on disk, so the theme was let go of and is read again: by a Save here, which has edits made since put
/// back in, or by something else, whose changes are shown, unless there are edits here to lose
fn CatchUp(self: *ThemeEditorPanel, engine_context: *EngineContext, notice: anytype) !void {
    //one that can't be read (why is logged) is left to be fixed, or saved over
    const asset = self.mFile.GetAsset(engine_context, ThemeAsset, .Now) catch return;
    const text = try asset.ToJson(engine_context.ProgramScratch());
    const by_us = std.mem.eql(u8, text, self.mSavedText.items);
    if (!self.mModified) {
        if (by_us) return;
        try self.Take(engine_context, asset);
        self.mPicked = @min(self.mPicked, self.mTheme.mStyles.count() -| 1);
        return;
    }
    if (!by_us) {
        try self.SetSaved(engine_context, text);
        try notice.Show(engine_context, "{s} changed on disk, Save writes over that", .{self.Name()});
    }
    try self.Edited(engine_context);
}

/// The window's X was clicked: edits not saved are thrown away
fn Close(self: *ThemeEditorPanel, engine_context: *EngineContext, notice: anytype) !void {
    if (self.mModified) {
        try notice.Show(engine_context, "Closed {s} without saving", .{self.Name()});
        //as if the file had changed: the theme is read from it again, and everything styled by it is styled again
        try engine_context.mAssetManager.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .FileUpdate = .{ .mAssetID = self.mFile.mID } });
    }
    self.LetGo(engine_context);
}

fn LetGo(self: *ThemeEditorPanel, engine_context: *EngineContext) void {
    self.mFile.ReleaseAsset();
    self.mFile = .uninit;
    self.mTheme.Deinit(engine_context, engine_context.ProgramKeep());
    self.mTheme = .{};
    self.mModified = false;
    self.mShownStyle = null;
    self.mNamesNew = false;
}

//------------------------------building------------------------------

fn BuildList(self: *ThemeEditorPanel, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("ThemeEditorPanel::BuildList", @src());
    defer zone.Deinit();
    self.mListStale = false;
    self.mRows.clearRetainingCapacity();
    if (self.mList) |old| try TakeAway(engine_context, old, &.{self.mRowMenu});
    const list = try Widgets.Column(engine_context, .{ .Entity = self.mListPane });
    self.mList = list;
    for (self.mTheme.mStyles.keys(), 0..) |name, i| {
        const row = try Widgets.SelectableRow(engine_context, .{ .Entity = list }, name);
        try Widgets.ShareContextMenu(engine_context, row, self.mRowMenu);
        if (i == self.mPicked) try row.SetTag(engine_context, SelectedTag, true);
        try self.mRows.append(engine_context.ProgramKeep(), row);
    }
    try self.mContent.MarkLayoutDirty(engine_context);
}

fn BuildOptions(self: *ThemeEditorPanel, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("ThemeEditorPanel::BuildOptions", @src());
    defer zone.Deinit();
    self.mOptionsStale = false;
    self.mShownStyle = null;
    self.mControls.clearRetainingCapacity();
    if (self.mOptions) |old| {
        for (self.mSections, &self.mUnfolded) |content, *unfolded| unfolded.* = !content.GetComponent(LayoutComponent).?.mCollapsed;
        try TakeAway(engine_context, old, &.{});
        self.mOptions = null;
    }
    try self.mContent.MarkLayoutDirty(engine_context);
    if (self.mPicked >= self.mTheme.mStyles.count()) return;

    const style = &self.mTheme.mStyles.values()[self.mPicked];
    const options = try Widgets.Column(engine_context, .{ .Entity = self.mOptionsPane });
    self.mOptions = options;
    const name_row = try NamedRow(engine_context, options, "Name");
    self.mName = UIManager.LabelOf(try Widgets.TextField(engine_context, .{ .Entity = name_row }, self.mTheme.mStyles.keys()[self.mPicked])).?;

    for (SECTIONS, &self.mSections, self.mUnfolded) |section, *content, unfolded| {
        content.* = (try Widgets.CollapsingHeader(engine_context, .{ .Entity = options }, @tagName(section.Part), unfolded)).Content.?;
        const has_normal = ColorOf(style, section.Part, .Normal).* != null;
        for (std.enums.values(State)) |state| {
            const option = Option{ .Color = .{ .Part = section.Part, .State = state } };
            const color = ColorOf(style, section.Part, state).*;
            const row = try self.TickRow(engine_context, content.*, @tagName(state), option, color != null);
            if (color) |set| {
                try self.AddControl(engine_context, try Widgets.ColorField(engine_context, .{ .Entity = row }, set), option, .Value);
            } else try Dim(engine_context, row, if (has_normal) "same as Normal" else "left as it is");
        }
        if (section.HasFont) {
            const row = try NamedRow(engine_context, content.*, "Font");
            const file = if (style.Font.IsIDValid()) std.fs.path.basename(style.Font.GetFileMetaData().mRelPath.items) else "left as it is";
            self.mFont = try Widgets.DropBox(engine_context, .{ .Entity = row }, file, EntityComponents.DropTargetComponent.Files(&.{ ".ttf", ".otf" }));
            self.mClearFont = try Widgets.Button(engine_context, .{ .Entity = row }, "Clear");
        }
        const option = Option{ .Size = section.Size };
        const size = SizeOf(style, section.Size).*;
        const row = try self.TickRow(engine_context, content.*, section.SizeName, option, size != null);
        if (size) |set| {
            const field = try Widgets.NumberField(engine_context, .{ .Entity = row }, .{ .float32 = set }, .{ .mSpeed = 0.25, .mMin = 0, .mDecimals = 2 });
            try self.AddControl(engine_context, field, option, .Value);
        } else try Dim(engine_context, row, "left as it is");
    }
    try Dim(engine_context, options, SIZES_NOTE);
    self.mShownStyle = self.mPicked;

    if (!self.mNamesNew) return;
    self.mNamesNew = false;
    //emptied, so typing replaces it. Escape, or keeping it empty, puts it back
    const focus = &UIManager.Of(self.mName).mFocusSystem;
    if (!try focus.Focus(engine_context, self.mName)) return;
    try WidgetActions.SetText(engine_context, self.mName, "");
    focus.mCaret = 0;
}

/// A row starting with a checkbox named `name`, ticked if the style has `option`
fn TickRow(self: *ThemeEditorPanel, engine_context: *EngineContext, parent: Entity, name: []const u8, option: Option, ticked: bool) !Entity {
    const row = try FullRow(engine_context, parent);
    const checkbox = try Widgets.Checkbox(engine_context, .{ .Entity = row }, name);
    checkbox.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = NAME_WIDTH };
    const box = Widgets.CheckboxBox(checkbox);
    try box.SetTag(engine_context, SelectedTag, ticked);
    try self.AddControl(engine_context, box, option, .Tick);
    return row;
}

fn AddControl(self: *ThemeEditorPanel, engine_context: *EngineContext, entity: Entity, option: Option, is: @FieldType(Control, "Is")) !void {
    try self.mControls.append(engine_context.ProgramKeep(), .{ .Entity = entity, .Option = option, .Is = is });
}

fn NamedRow(engine_context: *EngineContext, parent: Entity, name: []const u8) !Entity {
    const row = try FullRow(engine_context, parent);
    const label = try Widgets.Label(engine_context, .{ .Entity = row }, name);
    label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = NAME_WIDTH };
    return row;
}

/// A row as wide as `parent`
fn FullRow(engine_context: *EngineContext, parent: Entity) !Entity {
    const row = try Widgets.Row(engine_context, .{ .Entity = parent });
    row.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    return row;
}

fn Dim(engine_context: *EngineContext, parent: Entity, text: []const u8) !void {
    try UIManager.Style(engine_context, try Widgets.Label(engine_context, .{ .Entity = parent }, text), "TextDim");
}

/// Deletes what was built before. That only happens at the end of the frame, so it is hidden until then
fn TakeAway(engine_context: *EngineContext, old: Entity, keep: []const Entity) !void {
    old.GetComponentMut(LayoutComponent).?.mCollapsed = true;
    try Widgets.Remove(engine_context, old, keep);
}
