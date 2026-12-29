//! The Project Settings panel, in the editor's own UI: a floating window, opened from the Project menu, with the
//! project's own settings:
//!   - the game's name, which its window's title shows, in a text field kept when Enter is pressed or the field is
//!     left (its TextSubmitted, OnUIEvent)
//!   - the game window's icon, a PNG, with a Clear button to go back to none
//!   - a row per project entry (Project.Entry: the scene, player and game context the game starts from)
//!   - the game's screen (ScreenFit): the shape it is made for, as two whole numbers, and a dropdown for what fills a
//!     window of another shape, more of the world or black bars, each with a line saying what it does
//!   - the game's rates (TickRates): how many times a second it ticks, and the physics' substeps, as whole numbers, and a
//!     checkbox for presses showing at once
//!   - the target platforms (TargetPlatforms), a row each: a button making it the target the editor checks the game's
//!     memory against, its name, its CPU and video memory budgets in MB, and a Remove button; and an Add Platform button
//!   - the take-back combo (PlayKeyboard): the key that gets the keyboard back from a game played in the editor, in a
//!     "press a key" box, with a Default button for Shift + F1
//! A file setting shows its file, or "Not set" while it has none, in a box a file from the Content Browser can be
//! dropped on (OnDrop), and has a Browse... button that picks the file with a file dialog (ActionOf, Run). The fields
//! are given the project's settings again whenever they change (Project.mVersion, TargetPlatforms.mVersion), however
//! they were set. A budget that isn't a whole number of MB is shown as it was again
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Project = @import("../Core/Project.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const UIManager = @import("../UI/UIManager.zig");
const TargetPlatforms = @import("../Core/TargetPlatforms.zig");
const PlatformBudgets = @import("../GameBuild/PlatformBudgets.zig");
const ScreenFit = @import("../Renderer/ScreenFit.zig");
const TickRates = @import("../Core/TickRates.zig");
const PlayKeyboard = @import("../Inputs/PlayKeyboard.zig");
const ControlInput = @import("../Inputs/ControlInput.zig");
const InputCaptureComponent = @import("../ECSComponents/UIComponents.zig").InputCaptureComponent;
const PointerDroppedEvent = @import("../Events/PointerEventData.zig").PointerDroppedEvent;
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const TextComponent = EntityComponents.TextComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const SelectedTag = EntityComponents.SelectedTag;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;

const ProjectSettingsPanel = @This();

/// Where the window opens, from the middle of the editor UI, and how big it is
const AT = Vec2(f32){ .x = -250, .y = 100 };
const SIZE = Vec2(f32){ .x = 560, .y = 600 };
/// How wide a platform's budget fields are, and its target button
const BUDGET_WIDTH: f32 = 90;
const TARGET_WIDTH: f32 = 110;
/// How wide a row's setting name is
const NAME_WIDTH: f32 = 110;
/// How wide a side of the game's screen shape is
const SHAPE_WIDTH: f32 = 60;
/// How wide the game's rates' fields are
const RATE_WIDTH: f32 = 60;
/// The extra space dropdown's choices, in ScreenFit.ExtraSpace's order
const EXTRA_SPACE_CHOICES = [_][]const u8{ "Show more of the world", "Black bars" };
/// What a window of another shape shows with each choice, in the same order
const EXTRA_SPACE_HELP = [_][]const u8{
    "A window of another shape shows more of the world around your game. Good when seeing more doesn't matter, like an RPG on an ultrawide monitor.",
    "A window of another shape shows black around your game, so every window shows exactly the same. Good when seeing more would be an advantage, like a competitive game.",
};
/// What a box says while its file isn't set
const NOT_SET = "Not set";
/// The kind of file a window icon has to be
const ICON_EXTENSION = ".png";

/// What clicking a button does
pub const Action = union(enum) {
    /// pick the entry's file with a file dialog
    BrowseEntry: Project.Entry,
    /// pick the window icon with a file dialog
    BrowseIcon,
    /// take the window icon away
    ClearIcon,
    /// make a target platform, by its index, the one the editor checks against
    MakeTarget: usize,
    RemovePlatform: usize,
    AddPlatform,
    /// the take-back combo back to Shift + F1
    DefaultTakeBack,
};

/// A target platform's row and its parts' entities: the text fields' texts, which TextSubmitted is sent from
const PlatformRow = struct {
    Row: Entity = .uninit,
    Target: Entity = .uninit,
    Name: Entity = .uninit,
    CPU: Entity = .uninit,
    Video: Entity = .uninit,
    Scratch: Entity = .uninit,
    Remove: Entity = .uninit,
};

/// A file setting's row: the box showing its file, and its Browse... button
const FileRow = struct {
    Box: Entity = .uninit,
    Browse: Entity = .uninit,
};

mWindow: Entity = .uninit,
/// The name's text field's text, which TextSubmitted is sent from
mName: Entity = .uninit,
mIcon: FileRow = .{},
mClearIcon: Entity = .uninit,
mEntries: std.EnumArray(Project.Entry, FileRow) = .initFill(.{}),
/// The project's settings the fields were last given (Project.mVersion)
mShownVersion: ?u32 = null,
/// A row for each platform there can be, hidden while there is no platform for it
mPlatforms: [TargetPlatforms.MAX_PLATFORMS]PlatformRow = @splat(.{}),
mAddPlatform: Entity = .uninit,
/// The platforms the rows were last given (TargetPlatforms.mVersion)
mShownPlatforms: ?u32 = null,
/// The game's screen shape's two text fields' texts, which TextSubmitted is sent from
mShapeWidth: Entity = .uninit,
mShapeHeight: Entity = .uninit,
/// What fills a window of another shape, and the line saying what that does
mExtraSpace: Entity = .uninit,
mExtraSpaceHelp: Entity = .uninit,
/// The screen settings the fields were last given (ScreenFit.mVersion)
mShownScreen: ?u32 = null,
/// The game's rates' text fields' texts, which TextSubmitted is sent from
mTicksPerSecond: Entity = .uninit,
mSubSteps: Entity = .uninit,
/// The box of the Instant Presses checkbox
mInstantPresses: Entity = .uninit,
/// The rates the fields were last given (TickRates.mVersion)
mShownRates: ?u32 = null,
/// The take-back combo's "press a key" box (PlayKeyboard) and its Default button
mTakeBack: Entity = .uninit,
mTakeBackDefault: Entity = .uninit,

/// Builds the window, closed, at the top of `scene`
pub fn Build(engine_context: *EngineContext, scene: Scene) !ProjectSettingsPanel {
    const zone = Tracy.ZoneInit("ProjectSettingsPanel::Build", @src());
    defer zone.Deinit();
    const window = try Widgets.FloatingWindow(engine_context, scene, "Project Settings", SIZE, AT);
    var self = ProjectSettingsPanel{ .mWindow = window.Window };
    const content = window.Content;

    const name_row = try NamedRow(engine_context, content, "Name");
    self.mName = UIManager.LabelOf(try Widgets.TextField(engine_context, .{ .Entity = name_row }, "")).?;
    const icon_row = try NamedRow(engine_context, content, "Window Icon");
    self.mIcon = try AddFile(engine_context, icon_row, ICON_EXTENSION);
    self.mClearIcon = try Widgets.Button(engine_context, .{ .Entity = icon_row }, "Clear");

    _ = try Widgets.Separator(engine_context, .{ .Entity = content });
    _ = try Widgets.Label(engine_context, .{ .Entity = content }, "What the game starts from");
    inline for (comptime std.enums.values(Project.Entry)) |entry| {
        self.mEntries.set(entry, try AddFile(engine_context, try NamedRow(engine_context, content, EntryName(entry)), comptime std.mem.span(entry.FileExtension())));
    }

    _ = try Widgets.Separator(engine_context, .{ .Entity = content });
    _ = try Widgets.Label(engine_context, .{ .Entity = content }, "Screen: everything inside the game's screen shape always shows, whatever shape the player's window is");
    const shape_row = try NamedRow(engine_context, content, "Screen Shape");
    const shape_width = try Widgets.TextField(engine_context, .{ .Entity = shape_row }, "");
    shape_width.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = SHAPE_WIDTH };
    _ = try Widgets.Label(engine_context, .{ .Entity = shape_row }, ":");
    const shape_height = try Widgets.TextField(engine_context, .{ .Entity = shape_row }, "");
    shape_height.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = SHAPE_WIDTH };
    self.mShapeWidth = UIManager.LabelOf(shape_width).?;
    self.mShapeHeight = UIManager.LabelOf(shape_height).?;
    const extra_row = try NamedRow(engine_context, content, "Extra Space");
    self.mExtraSpace = try Widgets.Dropdown(engine_context, .{ .Entity = extra_row }, &EXTRA_SPACE_CHOICES, null);
    self.mExtraSpaceHelp = try Widgets.Label(engine_context, .{ .Entity = content }, "");

    _ = try Widgets.Separator(engine_context, .{ .Entity = content });
    _ = try Widgets.Label(engine_context, .{ .Entity = content }, "Rates: how often the physics steps, and how many substeps each step is split into. More is more precise and costs more. A game being played keeps the ones it started with");
    const ticks_row = try NamedRow(engine_context, content, "Ticks a Second");
    const ticks = try Widgets.TextField(engine_context, .{ .Entity = ticks_row }, "");
    ticks.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = RATE_WIDTH };
    self.mTicksPerSecond = UIManager.LabelOf(ticks).?;
    const sub_steps_row = try NamedRow(engine_context, content, "Substeps");
    const sub_steps = try Widgets.TextField(engine_context, .{ .Entity = sub_steps_row }, "");
    sub_steps.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = RATE_WIDTH };
    self.mSubSteps = UIManager.LabelOf(sub_steps).?;
    self.mInstantPresses = Widgets.CheckboxBox(try Widgets.Checkbox(engine_context, .{ .Entity = content }, "Instant Presses"));
    _ = try Widgets.Label(engine_context, .{ .Entity = content }, "A key or button pressed between two ticks shows at once: the newest tick is taken back and run again with it. Off, it waits for the next tick");

    _ = try Widgets.Separator(engine_context, .{ .Entity = content });
    _ = try Widgets.Label(engine_context, .{ .Entity = content }, "Target platforms: memory budgets in MB, the game's memory checked against the target's. CPU, video, and the GPU scratch part of video (per-frame data and uploads), which the game takes when it starts");
    for (&self.mPlatforms) |*platform| platform.* = try PlatformRowOf(engine_context, content);
    self.mAddPlatform = try Widgets.Button(engine_context, .{ .Entity = content }, "Add Platform");

    _ = try Widgets.Separator(engine_context, .{ .Entity = content });
    _ = try Widgets.Label(engine_context, .{ .Entity = content }, "Playing in the editor: clicking the game's view gives the game every key. This key gets the keyboard back");
    const take_back_row = try NamedRow(engine_context, content, "Take Back Keys");
    self.mTakeBack = try Widgets.InputBox(engine_context, .{ .Entity = take_back_row }, "");
    self.mTakeBackDefault = try Widgets.Button(engine_context, .{ .Entity = take_back_row }, "Default");

    try WidgetActions.CloseWindow(engine_context, self.mWindow);
    return self;
}

/// A row as wide as `parent` starting with a setting's name
fn NamedRow(engine_context: *EngineContext, parent: Entity, name: []const u8) !Entity {
    const row = try Widgets.Row(engine_context, .{ .Entity = parent });
    row.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    const label = try Widgets.Label(engine_context, .{ .Entity = row }, name);
    label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = NAME_WIDTH };
    return row;
}

/// A platform's row: its target button, its name, its budgets, its Remove
fn PlatformRowOf(engine_context: *EngineContext, parent: Entity) !PlatformRow {
    const row = try Widgets.Row(engine_context, .{ .Entity = parent });
    row.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
    const target = try Widgets.Button(engine_context, .{ .Entity = row }, "");
    target.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = TARGET_WIDTH };
    const name = try Widgets.TextField(engine_context, .{ .Entity = row }, "");
    const cpu = try Widgets.TextField(engine_context, .{ .Entity = row }, "");
    cpu.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = BUDGET_WIDTH };
    const video = try Widgets.TextField(engine_context, .{ .Entity = row }, "");
    video.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = BUDGET_WIDTH };
    const scratch = try Widgets.TextField(engine_context, .{ .Entity = row }, "");
    scratch.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = BUDGET_WIDTH };
    return .{
        .Row = row,
        .Target = target,
        .Name = UIManager.LabelOf(name).?,
        .CPU = UIManager.LabelOf(cpu).?,
        .Video = UIManager.LabelOf(video).?,
        .Scratch = UIManager.LabelOf(scratch).?,
        .Remove = try Widgets.Button(engine_context, .{ .Entity = row }, "Remove"),
    };
}

/// A file setting's box a file with `extension` can be dropped on and its Browse..., at the end of `row`
fn AddFile(engine_context: *EngineContext, row: Entity, comptime extension: []const u8) !FileRow {
    return .{
        .Box = try Widgets.DropBox(engine_context, .{ .Entity = row }, NOT_SET, EntityComponents.DropTargetComponent.Files(&.{extension})),
        .Browse = try Widgets.Button(engine_context, .{ .Entity = row }, "Browse..."),
    };
}

/// What the editor calls an entry
fn EntryName(entry: Project.Entry) []const u8 {
    return switch (entry) {
        .Scene => "Scene",
        .Player => "Player",
        .GameContext => "Game Context",
    };
}

pub fn IsOpen(self: ProjectSettingsPanel) bool {
    return WidgetActions.IsWindowOpen(self.mWindow);
}

/// Opens the window in front of the others, or closes it
pub fn Toggle(self: ProjectSettingsPanel, engine_context: *EngineContext) !void {
    try WidgetActions.ToggleWindow(engine_context, self.mWindow);
}

/// Once a frame, before layout, while it is open: the fields given the project's settings again if they have changed
pub fn Update(self: *ProjectSettingsPanel, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("ProjectSettingsPanel::Update", @src());
    defer zone.Deinit();
    if (!self.IsOpen()) return;
    try self.ShowPlatforms(engine_context);
    try self.ShowScreen(engine_context);
    try self.ShowRates(engine_context);
    try self.ShowTakeBack(engine_context);
    const project = &engine_context.mProject;
    if (self.mShownVersion == project.mVersion) return;
    try WidgetActions.SetText(engine_context, self.mName, project.GetName());
    try ShowFile(engine_context, self.mIcon.Box, project.GetWindowIcon());
    for (std.enums.values(Project.Entry)) |entry| try ShowFile(engine_context, self.mEntries.get(entry).Box, project.GetEntry(entry));
    self.mShownVersion = project.mVersion;
}

/// The platforms' rows given the platforms again if they have changed: a row shown for each platform, the rest hidden
fn ShowPlatforms(self: *ProjectSettingsPanel, engine_context: *EngineContext) !void {
    const platforms = &engine_context.mTargetPlatforms;
    if (self.mShownPlatforms == platforms.mVersion) return;
    var number: [16]u8 = undefined;
    for (self.mPlatforms, 0..) |row, index| {
        const shown = index < platforms.Count();
        try SetShown(engine_context, row.Row, shown);
        if (!shown) continue;
        const platform = platforms.Get(index);
        try WidgetActions.SetText(engine_context, UIManager.LabelOf(row.Target).?, if (index == platforms.mTarget) "Target" else "Make Target");
        try WidgetActions.SetText(engine_context, row.Name, platforms.GetName(index));
        try WidgetActions.SetText(engine_context, row.CPU, try std.fmt.bufPrint(&number, "{d}", .{platform.mCPUMemoryMB}));
        try WidgetActions.SetText(engine_context, row.Video, try std.fmt.bufPrint(&number, "{d}", .{platform.mVideoMemoryMB}));
        try WidgetActions.SetText(engine_context, row.Scratch, try std.fmt.bufPrint(&number, "{d}", .{platform.mScratchMB}));
    }
    self.mShownPlatforms = platforms.mVersion;
}

/// The screen fields given the game's screen settings again if they have changed
fn ShowScreen(self: *ProjectSettingsPanel, engine_context: *EngineContext) !void {
    const fit = &engine_context.mScreenFit;
    if (self.mShownScreen == fit.mVersion) return;
    var number: [16]u8 = undefined;
    try WidgetActions.SetText(engine_context, self.mShapeWidth, try std.fmt.bufPrint(&number, "{d}", .{fit.mShapeWidth}));
    try WidgetActions.SetText(engine_context, self.mShapeHeight, try std.fmt.bufPrint(&number, "{d}", .{fit.mShapeHeight}));
    const index = @intFromEnum(fit.mExtraSpace);
    try WidgetActions.ShowChosen(engine_context, self.mExtraSpace, index);
    try WidgetActions.SetText(engine_context, self.mExtraSpaceHelp, EXTRA_SPACE_HELP[index]);
    self.mShownScreen = fit.mVersion;
}

/// The rates' fields given the game's rates again if they have changed
fn ShowRates(self: *ProjectSettingsPanel, engine_context: *EngineContext) !void {
    const tick_rates = &engine_context.mTickRates;
    if (self.mShownRates == tick_rates.mVersion) return;
    var number: [16]u8 = undefined;
    try WidgetActions.SetText(engine_context, self.mTicksPerSecond, try std.fmt.bufPrint(&number, "{d}", .{tick_rates.mRates.mTicksPerSecond}));
    try WidgetActions.SetText(engine_context, self.mSubSteps, try std.fmt.bufPrint(&number, "{d}", .{tick_rates.mRates.mSubSteps}));
    try self.mInstantPresses.SetTag(engine_context, SelectedTag, tick_rates.mRates.mInstantPresses);
    self.mShownRates = tick_rates.mVersion;
}

/// The take-back box shows the combo, unless it is waiting for one: also after a wait that caught nothing (a click
/// elsewhere), which leaves it saying "Press a key..."
fn ShowTakeBack(self: *ProjectSettingsPanel, engine_context: *EngineContext) !void {
    if (UIManager.Of(self.mTakeBack).mInputCaptureSystem.Waiting()) |waiting| {
        if (waiting.Eq(self.mTakeBack)) return;
    }
    const label = UIManager.LabelOf(self.mTakeBack) orelse return;
    var buffer: [ControlInput.SHOWN_LEN]u8 = undefined;
    const shown = engine_context.mPlayKeyboard.mTakeBack.ShownText(&buffer);
    const text = label.GetComponent(TextComponent) orelse return;
    if (std.mem.eql(u8, text.mText.items, shown)) return;
    try WidgetActions.SetText(engine_context, label, shown);
}

/// Shows or hides a row, through its layout item
fn SetShown(engine_context: *EngineContext, entity: Entity, shown: bool) !void {
    const item = entity.GetComponentMut(LayoutComponent) orelse return;
    if (item.mCollapsed == !shown) return;
    item.mCollapsed = !shown;
    try entity.MarkLayoutDirty(engine_context);
}

fn ShowFile(engine_context: *EngineContext, box: Entity, path: []const u8) !void {
    try WidgetActions.SetText(engine_context, box, if (path.len > 0) path else NOT_SET);
}

/// What clicking `button` does, null if it isn't one of the panel's buttons
pub fn ActionOf(self: *const ProjectSettingsPanel, button: Entity) ?Action {
    if (self.mIcon.Browse.Eq(button)) return .BrowseIcon;
    if (self.mClearIcon.Eq(button)) return .ClearIcon;
    for (std.enums.values(Project.Entry)) |entry| {
        if (self.mEntries.get(entry).Browse.Eq(button)) return .{ .BrowseEntry = entry };
    }
    if (self.mAddPlatform.Eq(button)) return .AddPlatform;
    if (self.mTakeBackDefault.Eq(button)) return .DefaultTakeBack;
    for (self.mPlatforms, 0..) |row, index| {
        if (row.Target.Eq(button)) return .{ .MakeTarget = index };
        if (row.Remove.Eq(button)) return .{ .RemovePlatform = index };
    }
    return null;
}

/// Does what a button asked for: a Browse... sets its file to the one picked in a file dialog, if one is
pub fn Run(engine_context: *EngineContext, action: Action) !void {
    switch (action) {
        .BrowseEntry => |entry| {
            const abs_path = try engine_context.mFileDialogs.OpenFile(engine_context.ProgramScratch(), entry.FileExtension());
            if (abs_path.len > 0) try SetEntry(engine_context, entry, abs_path);
        },
        .BrowseIcon => {
            const abs_path = try engine_context.mFileDialogs.OpenFile(engine_context.ProgramScratch(), ICON_EXTENSION);
            if (abs_path.len > 0) try SetWindowIcon(engine_context, abs_path);
        },
        .ClearIcon => try SetWindowIcon(engine_context, ""),
        .MakeTarget => |index| engine_context.mTargetPlatforms.SetTarget(index),
        .RemovePlatform => |index| engine_context.mTargetPlatforms.Remove(index) catch |err| switch (err) {
            error.LastPlatform => std.log.warn("A project always has a target platform: the last one can't be removed", .{}),
        },
        .AddPlatform => engine_context.mTargetPlatforms.Add() catch |err| switch (err) {
            error.TooManyPlatforms => std.log.warn("A project has at most {d} target platforms", .{TargetPlatforms.MAX_PLATFORMS}),
            else => return err,
        },
        .DefaultTakeBack => engine_context.mPlayKeyboard.SetTakeBack(PlayKeyboard.DEFAULT_TAKE_BACK) catch unreachable,
    }
}

/// A drop on the panel: a file from the Content Browser on a file setting's box becomes that setting
pub fn OnDrop(self: *const ProjectSettingsPanel, engine_context: *EngineContext, on: Entity, dropped: PointerDroppedEvent) !void {
    const file_ref = dropped.mSource.GetComponent(FileRefComponent) orelse return;
    const rel_path = file_ref.mRelPath.items;
    if (self.mIcon.Box.Eq(on)) {
        if (file_ref.mPathType != .Prj) return std.log.warn("The window icon has to be a file inside the project folder, not {s}", .{rel_path});
        return try SetWindowIcon(engine_context, try engine_context.mProject.GetAbsPath(engine_context.ProgramScratch(), rel_path));
    }
    for (std.enums.values(Project.Entry)) |entry| {
        if (!self.mEntries.get(entry).Box.Eq(on)) continue;
        if (file_ref.mPathType != .Prj) return std.log.warn("The project's entry {s} has to be a file inside the project folder, not {s}", .{ EntryName(entry), rel_path });
        return try SetEntry(engine_context, entry, try engine_context.mProject.GetAbsPath(engine_context.ProgramScratch(), rel_path));
    }
}

/// One of the frame's UI events: the name field's text kept renames the game, a pick in the extra space dropdown sets it, and so
/// does a click on the Instant Presses checkbox
pub fn OnUIEvent(self: *ProjectSettingsPanel, engine_context: *EngineContext, event: EntityUIEvent) !void {
    const submitted = switch (event.mEvent) {
        .TextSubmitted => |e| e.mTarget,
        .ValueChanged => {
            //one event per entity in the chain: the take-back box's own, with what it caught
            if (event.mEntity.Eq(self.mTakeBack)) {
                const capture = UIManager.GetUIComponent(self.mTakeBack, InputCaptureComponent) orelse return;
                engine_context.mPlayKeyboard.SetTakeBack(capture.mCaptured) catch |err| switch (err) {
                    error.NotAKey => std.log.warn("The take-back combo has to be a key, maybe with modifier keys: the game's view takes mouse buttons as the game's clicks", .{}),
                };
                return;
            }
            if (event.mEntity.Eq(self.mInstantPresses)) {
                return engine_context.mTickRates.SetInstantPresses(self.mInstantPresses.HasComponent(SelectedTag));
            }
            //the dropdown's own
            if (!event.mEntity.Eq(self.mExtraSpace)) return;
            const index = WidgetActions.ChosenIndex(self.mExtraSpace) orelse return;
            engine_context.mScreenFit.SetExtraSpace(@enumFromInt(index));
            return;
        },
        else => return,
    };
    //one event per entity in the chain: the field's own
    if (!event.mEntity.Eq(submitted)) return;
    if (try self.SubmitPlatform(engine_context, submitted)) return;
    if (try self.SubmitShape(engine_context, submitted)) return;
    if (try self.SubmitRate(engine_context, submitted)) return;
    if (!submitted.Eq(self.mName)) return;
    const text = self.mName.GetComponent(TextComponent) orelse return;
    engine_context.mProject.SetName(engine_context, text.mText.items) catch |err| switch (err) {
        error.NoProjectOpen => std.log.warn("Open a project before naming it", .{}),
        else => return err,
    };
    //shown the project's name again: with no project open, nothing was kept
    self.mShownVersion = null;
}

/// A platform field's text kept: a name renames the platform, a budget is set if it's a whole number of MB. True if
/// `field` was one of them. What was typed may not be what was kept, so the rows are shown the platforms again
fn SubmitPlatform(self: *ProjectSettingsPanel, engine_context: *EngineContext, field: Entity) !bool {
    const platforms = &engine_context.mTargetPlatforms;
    for (self.mPlatforms[0..platforms.Count()], 0..) |row, index| {
        const text = (field.GetComponent(TextComponent) orelse return false).mText.items;
        if (field.Eq(row.Name)) {
            platforms.SetName(index, text);
        } else if (field.Eq(row.CPU) or field.Eq(row.Video) or field.Eq(row.Scratch)) {
            const mb = std.fmt.parseUnsigned(u32, std.mem.trim(u8, text, " \t"), 10) catch {
                std.log.warn("A budget is a whole number of MB, not {s}", .{text});
                self.mShownPlatforms = null;
                return true;
            };
            if (field.Eq(row.CPU)) {
                platforms.SetCPUMemoryMB(index, mb);
            } else if (field.Eq(row.Video)) {
                platforms.SetVideoMemoryMB(index, mb);
            } else {
                const kept = PlatformBudgets.ClampScratchMB(mb, platforms.Get(index).mVideoMemoryMB);
                if (kept != mb) std.log.warn("GPU scratch is at least {d} MB and part of the video budget, so it is {d} MB", .{ PlatformBudgets.MIN_SCRATCH_MB, kept });
                platforms.SetScratchMB(index, kept);
            }
        } else continue;
        self.mShownPlatforms = null;
        return true;
    }
    return false;
}

/// A screen shape field's text kept: the side set if it's a whole number. True if `field` was one of them. What was typed
/// may not be what was kept, so the fields are shown the settings again
fn SubmitShape(self: *ProjectSettingsPanel, engine_context: *EngineContext, field: Entity) !bool {
    if (!field.Eq(self.mShapeWidth) and !field.Eq(self.mShapeHeight)) return false;
    self.mShownScreen = null;
    const text = (field.GetComponent(TextComponent) orelse return true).mText.items;
    const side = std.fmt.parseUnsigned(u32, std.mem.trim(u8, text, " \t"), 10) catch {
        std.log.warn("A side of the screen shape is a whole number, like 16 and 9 for 16:9, not {s}", .{text});
        return true;
    };
    const fit = &engine_context.mScreenFit;
    if (field.Eq(self.mShapeWidth)) fit.SetShape(side, fit.mShapeHeight) else fit.SetShape(fit.mShapeWidth, side);
    return true;
}

/// A rate field's text kept: the rate set if it's a whole number. True if `field` was one of them. What was typed may not
/// be what was kept, so the fields are shown the rates again
fn SubmitRate(self: *ProjectSettingsPanel, engine_context: *EngineContext, field: Entity) !bool {
    if (!field.Eq(self.mTicksPerSecond) and !field.Eq(self.mSubSteps)) return false;
    self.mShownRates = null;
    const text = (field.GetComponent(TextComponent) orelse return true).mText.items;
    const rate = std.fmt.parseUnsigned(u32, std.mem.trim(u8, text, " \t"), 10) catch {
        std.log.warn("The ticks a second and the substeps are whole numbers, not {s}", .{text});
        return true;
    };
    const tick_rates = &engine_context.mTickRates;
    if (field.Eq(self.mTicksPerSecond)) {
        tick_rates.SetTicksPerSecond(rate);
        if (tick_rates.mRates.mTicksPerSecond != rate) std.log.warn("A game ticks {d} to {d} times a second, so it is {d}", .{ TickRates.MIN_TICKS_PER_SECOND, TickRates.MAX_TICKS_PER_SECOND, tick_rates.mRates.mTicksPerSecond });
    } else {
        tick_rates.SetSubSteps(rate);
        if (tick_rates.mRates.mSubSteps != rate) std.log.warn("A physics step has {d} to {d} substeps, so it is {d}", .{ TickRates.MIN_SUB_STEPS, TickRates.MAX_SUB_STEPS, tick_rates.mRates.mSubSteps });
    }
    return true;
}

/// Makes the file at abs_path the project's `entry`, or says why it can't be
fn SetEntry(engine_context: *EngineContext, entry: Project.Entry, abs_path: []const u8) !void {
    engine_context.mProject.SetEntry(engine_context, entry, abs_path) catch |err| switch (err) {
        error.NoProjectOpen => return std.log.warn("Open a project before setting its entries", .{}),
        error.NotInProject, error.WrongFileKind => return std.log.warn("The project's entry {s} has to be a {s} file inside the project folder, not {s}", .{ EntryName(entry), std.mem.span(entry.FileExtension()), abs_path }),
        else => return err,
    };
}

/// Makes the image at abs_path the game window's icon, or none for an empty abs_path, or says why it can't be
fn SetWindowIcon(engine_context: *EngineContext, abs_path: []const u8) !void {
    engine_context.mProject.SetWindowIcon(engine_context, abs_path) catch |err| switch (err) {
        error.NoProjectOpen => return std.log.warn("Open a project before setting its window icon", .{}),
        error.NotInProject, error.WrongFileKind => return std.log.warn("The window icon has to be a {s} file inside the project folder, not {s}", .{ ICON_EXTENSION, abs_path }),
        else => return err,
    };
}
