//! The editor's menu bar, built out of the editor UI's menu widgets (Widgets.MenuBar, Menu, MenuItem, Submenu): File,
//! Project (the Project Settings panel, with the scene, player and game context the game starts from, the collision layers' names, and Export Game), Window and Editor (theme, play options, vsync, shader heatmap). Opening, closing and switching menus is the stock menu scripts'.
//! What an item does is the editor's: this keeps which item is which action (ActionOf), and the editor runs the action when the item is clicked. Every frame
//! Update puts the editor's state on the items: which panels are shown (check marks), what can't be done right now
//! (greyed out, DisabledTag, e.g. saving with nothing selected), and the players the play preview can follow, a list rebuilt when they change.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Player = @import("../ECSObjects/Player.zig");
const ObjectKind = @import("../Serializer/Serializer.zig").ObjectKind;
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const HeatMetric = @import("../Renderer/SDFRayMarcher.zig").HeatMetric;
const EditorShortcuts = @import("EditorShortcuts.zig");

const EditorMenuBar = @This();

/// The panels the Window menu shows and hides
pub const Panel = enum {
    AssetHandles,
    AudioBuses,
    Components,
    ContentBrowser,
    Scripts,
    Profiler,
    PickingDebug,
    UIElement,
    Viewport,

    fn Title(self: Panel) []const u8 {
        return switch (self) {
            .AssetHandles => "Asset Handles",
            .AudioBuses => "Audio Buses",
            .Components => "Components",
            .ContentBrowser => "Content Browser",
            .Scripts => "Scripts",
            .Profiler => "Profiler",
            .PickingDebug => "Picking Debug",
            .UIElement => "UI Element",
            .Viewport => "Viewport",
        };
    }
};

/// What clicking an item does
pub const Action = union(enum) {
    NewGameScene,
    NewOverlayScene,
    OpenScene,
    /// take back the newest change made in the editor (Undo/Histories.zig)
    Undo,
    /// make the newest change taken back again
    Redo,
    /// save the file the selected object is kept in over itself (asking for one the first time): a selected entity's
    /// scene, or the selected scene, player or game context
    Save,
    /// save the file the selected object is kept in, as Save does, to a file picked now
    SaveAs,
    /// save every scene, player and game context with changes not saved yet, each as Save does
    SaveAll,
    /// write the selected entity on its own, to an entity file picked now, leaving its scene as it is
    ExportEntity,
    NewProject,
    OpenProject,
    /// write the project file and its settings files (collision layer names, light channels, buses...), none of the
    /// scenes, players or game contexts
    SaveProjectSettings,
    /// show the Project Settings panel if it is hidden, hide it if it is shown
    ToggleProjectSettings,
    /// show the Collision Layer Names panel if it is hidden, hide it if it is shown
    ToggleCollisionLayers,
    /// show the Light Channel Names panel if it is hidden, hide it if it is shown
    ToggleLightChannels,
    /// build the game from the project's saved files into <folder>/<name>/, a folder picked now, see GameExport.zig
    ExportGame,
    Exit,
    /// show the panel if it is hidden, hide it if it is shown
    TogglePanel: Panel,
    PickTheme,
    PlayStop,
    /// pause the game being played if it is going, go on with it if it is paused (its Game clock, WorldClocks)
    TogglePause,
    /// the paused game a game step back, or forward (GameStepper)
    StepBack,
    StepForward,
    TogglePlayPreview,
    /// make the player the one the play preview follows, or stop following it if it already is
    FollowPlayer: Player,
    /// turn vsync off if it is on, on if it is off
    ToggleVSync,
    /// draw every pass as a heatmap of this count of each pixel's work, or the picture again for null
    SetHeatmap: ?HeatMetric,
    /// draw every collider as well, or stop drawing them
    ToggleShowColliders,
    ToggleShowCameraViews,
    /// outline the game's screen in the viewport, or stop outlining it
    ToggleShowGameScreen,
};

/// A Shader Heatmap item's text: what it counts, and the count shown fully red
fn HeatmapTitle(comptime metric: HeatMetric) []const u8 {
    const what = switch (metric) {
        .BVHNodes => "BVH nodes",
        .ShapeTests => "Shape tests",
        .AcceptChecks => "Accept checks",
        .Segments => "Ray segments",
        .MarchSteps => "March steps",
        .BytesLoaded => "Bytes loaded",
    };
    return comptime std.fmt.comptimePrint("{s} (red = {d})", .{ what, metric.RedAt() });
}

/// The editor's state the items show, for Update
pub const State = struct {
    /// whether each panel is shown
    Shown: std.EnumArray(Panel, bool),
    ProjectOpen: bool,
    /// whether the Collision Layer Names panel is shown
    CollisionLayersShown: bool = false,
    /// whether the Light Channel Names panel is shown
    LightChannelsShown: bool = false,
    /// whether the Project Settings panel is shown
    ProjectSettingsShown: bool = false,
    /// whether a game export is running: Export Game starts one only when none is
    Exporting: bool = false,
    /// the name of the step Undo would take back, and of the one Redo would make again: null greys the item out
    ToUndo: ?[]const u8 = null,
    ToRedo: ?[]const u8 = null,
    /// the kind of the selected object: Save and Save As... need one, Export Entity... an entity
    Selected: ?ObjectKind,
    /// whether a scene, player or game context has changes not saved yet: Save All needs one
    AnyModified: bool = false,
    /// whether Play/Stop can be used: stopping always, starting with a run player that can be drawn
    CanPlayStop: bool,
    /// how many files are still loading, which Play waits for before it starts
    NumLoading: usize = 0,
    /// whether a game is being played, so it can be paused
    Playing: bool = false,
    /// whether the game being played is paused
    Paused: bool = false,
    /// whether there is anything to step it back to, and forward to
    CanStepBack: bool = false,
    CanStepForward: bool = false,
    PlayPreview: bool,
    /// whether frames wait for the screen's refresh (Renderer.mPresentMode)
    VSync: bool,
    /// what the shader heatmap counts, null when the picture is drawn (Renderer.mHeatmap)
    Heatmap: ?HeatMetric = null,
    /// whether colliders are drawn (Renderer.mShowColliders)
    ShowColliders: bool = false,
    /// whether the project's cameras' views are drawn (Renderer.mShowCameraViews)
    ShowCameraViews: bool = false,
    /// whether the game's screen is outlined in the viewport (EditorProgram.mShowGameScreen)
    ShowGameScreen: bool = false,
    /// the players the play preview can follow, and the one it does
    Players: []const Player,
    Following: ?Player,
};

const ItemAction = struct {
    Item: Entity,
    Action: Action,
};

mActions: std.ArrayList(ItemAction) = .empty,
mPanelItems: std.EnumArray(Panel, Entity) = .initFill(.uninit),
mSaveProjectSettings: Entity = .uninit,
mSave: Entity = .uninit,
mSaveAs: Entity = .uninit,
mSaveAll: Entity = .uninit,
mExportEntity: Entity = .uninit,
mUndo: Entity = .uninit,
mRedo: Entity = .uninit,
mProjectSettings: Entity = .uninit,
mCollisionLayers: Entity = .uninit,
mLightChannels: Entity = .uninit,
mExportGame: Entity = .uninit,
mPlayStop: Entity = .uninit,
mPause: Entity = .uninit,
mStepBack: Entity = .uninit,
mStepForward: Entity = .uninit,
mPlayPreview: Entity = .uninit,
mVSync: Entity = .uninit,
/// The Shader Heatmap submenu's items: Off, and one per count it can show
mHeatmapOff: Entity = .uninit,
mHeatmapItems: std.EnumArray(HeatMetric, Entity) = .initFill(.uninit),
mShowColliders: Entity = .uninit,
mShowCameraViews: Entity = .uninit,
mShowGameScreen: Entity = .uninit,
/// The Player Camera submenu, and its items, one per player, in the order of the players
mPlayersMenu: Entity = .uninit,
mPlayerItems: std.ArrayList(ItemAction) = .empty,
/// Builds the menus into `bar` (a Widgets.MenuBar)
pub fn Build(engine_context: *EngineContext, bar: Entity) !EditorMenuBar {
    const zone = Tracy.ZoneInit("EditorMenuBar::Build", @src());
    defer zone.Deinit();
    var self: EditorMenuBar = .{};
    errdefer self.Deinit(engine_context.ProgramKeep());
    const item_options: Widgets.MenuItemOptions = .{};
    const check_options = Widgets.MenuItemOptions{ .Checkable = true };

    const file = try Widgets.Menu(engine_context, bar, "File");
    const new_scene = try Widgets.Submenu(engine_context, file, "New Scene");
    _ = try self.Add(engine_context, new_scene, "New Game Scene", item_options, .NewGameScene);
    _ = try self.Add(engine_context, new_scene, "New Overlay Scene", item_options, .NewOverlayScene);
    _ = try self.Add(engine_context, file, "Open Scene", item_options, .OpenScene);
    self.mSave = try self.Add(engine_context, file, "Save", .{ .Shortcut = EditorShortcuts.Text(.Save) }, .Save);
    self.mSaveAs = try self.Add(engine_context, file, "Save As...", .{ .Shortcut = EditorShortcuts.Text(.SaveAs) }, .SaveAs);
    self.mSaveAll = try self.Add(engine_context, file, "Save All", item_options, .SaveAll);
    self.mExportEntity = try self.Add(engine_context, file, "Export Entity...", item_options, .ExportEntity);
    _ = try Widgets.Separator(engine_context, .{ .Entity = file });
    _ = try self.Add(engine_context, file, "New Project", item_options, .NewProject);
    _ = try self.Add(engine_context, file, "Open Project", item_options, .OpenProject);
    self.mSaveProjectSettings = try self.Add(engine_context, file, "Save Project Settings", .{ .Shortcut = EditorShortcuts.Text(.SaveProjectSettings) }, .SaveProjectSettings);
    _ = try Widgets.Separator(engine_context, .{ .Entity = file });
    _ = try self.Add(engine_context, file, "Exit", item_options, .Exit);

    const edit = try Widgets.Menu(engine_context, bar, "Edit");
    self.mUndo = try self.Add(engine_context, edit, "Undo", .{ .Shortcut = EditorShortcuts.Text(.Undo) }, .Undo);
    self.mRedo = try self.Add(engine_context, edit, "Redo", .{ .Shortcut = EditorShortcuts.Text(.Redo) }, .Redo);

    const project = try Widgets.Menu(engine_context, bar, "Project");
    self.mProjectSettings = try self.Add(engine_context, project, "Project Settings", check_options, .ToggleProjectSettings);
    self.mCollisionLayers = try self.Add(engine_context, project, "Collision Layer Names", check_options, .ToggleCollisionLayers);
    self.mLightChannels = try self.Add(engine_context, project, "Light Channel Names", check_options, .ToggleLightChannels);
    _ = try Widgets.Separator(engine_context, .{ .Entity = project });
    self.mExportGame = try self.Add(engine_context, project, "Export Game...", item_options, .ExportGame);

    const window = try Widgets.Menu(engine_context, bar, "Window");
    for (std.enums.values(Panel)) |panel| {
        var options = check_options;
        if (panel == .Profiler) options.Shortcut = EditorShortcuts.Text(.ToggleProfiler);
        self.mPanelItems.set(panel, try self.Add(engine_context, window, panel.Title(), options, .{ .TogglePanel = panel }));
    }

    const editor = try Widgets.Menu(engine_context, bar, "Editor");
    _ = try self.Add(engine_context, editor, "UI Theme...", item_options, .PickTheme);
    const play_menu = try Widgets.Submenu(engine_context, editor, "Play Menu");
    self.mPlayStop = try self.Add(engine_context, play_menu, PLAY_STOP, .{ .Shortcut = EditorShortcuts.Text(.PlayStop) }, .PlayStop);
    //the same pause a game's own scripts set: what goes by the Unscaled clock (input, a pause menu) keeps going
    self.mPause = try self.Add(engine_context, play_menu, "Pause Game", .{ .Checkable = true, .Shortcut = EditorShortcuts.Text(.TogglePause) }, .TogglePause);
    self.mStepBack = try self.Add(engine_context, play_menu, "Step Back", .{ .Shortcut = EditorShortcuts.Text(.StepBack) }, .StepBack);
    self.mStepForward = try self.Add(engine_context, play_menu, "Step Forward", .{ .Shortcut = EditorShortcuts.Text(.StepForward) }, .StepForward);
    self.mPlayPreview = try self.Add(engine_context, editor, "Use Preview Panel", check_options, .TogglePlayPreview);
    self.mPlayersMenu = try Widgets.Submenu(engine_context, editor, "Player Camera");
    _ = try Widgets.Separator(engine_context, .{ .Entity = editor });
    self.mVSync = try self.Add(engine_context, editor, "VSync", check_options, .ToggleVSync);
    //a debug view: each pixel colored by how much work its ray did, from none up to red, over the picture dimmed. Its
    //shortcut steps through it from the keyboard
    const heatmap = try Widgets.Submenu(engine_context, editor, "Shader Heatmap (" ++ EditorShortcuts.Text(.NextHeatmap) ++ ")");
    self.mHeatmapOff = try self.Add(engine_context, heatmap, "Off", check_options, .{ .SetHeatmap = null });
    inline for (comptime std.enums.values(HeatMetric)) |metric| {
        self.mHeatmapItems.set(metric, try self.Add(engine_context, heatmap, HeatmapTitle(metric), check_options, .{ .SetHeatmap = metric }));
    }
    //a debug view: every collider drawn see-through with its edges marked, in every view the editor draws
    self.mShowColliders = try self.Add(engine_context, editor, "Show Colliders", .{ .Checkable = true, .Shortcut = EditorShortcuts.Text(.ToggleShowColliders) }, .ToggleShowColliders);
    //a debug view: what each of the project's cameras sees, see-through with its edges marked, while editing
    self.mShowCameraViews = try self.Add(engine_context, editor, "Show Camera Views", .{ .Checkable = true, .Shortcut = EditorShortcuts.Text(.ToggleShowCameraViews) }, .ToggleShowCameraViews);
    //where the game's screen is in the viewport, the HUD laid out for it: outlined in light grey
    self.mShowGameScreen = try self.Add(engine_context, editor, "Show Game Screen", .{ .Checkable = true, .Shortcut = EditorShortcuts.Text(.ToggleShowGameScreen) }, .ToggleShowGameScreen);
    return self;
}

pub fn Deinit(self: *EditorMenuBar, keep_allocator: std.mem.Allocator) void {
    self.mActions.deinit(keep_allocator);
    self.mPlayerItems.deinit(keep_allocator);
}

/// What clicking `item` does, null if it isn't one of the menu bar's items
pub fn ActionOf(self: *const EditorMenuBar, item: Entity) ?Action {
    for ([_][]const ItemAction{ self.mActions.items, self.mPlayerItems.items }) |actions| {
        for (actions) |entry| {
            if (entry.Item.mID == item.mID and entry.Item.mManager == item.mManager) return entry.Action;
        }
    }
    return null;
}

/// Puts the editor's state on the items: check marks, greyed out items, and the players to follow
pub fn Update(self: *EditorMenuBar, engine_context: *EngineContext, state: State) !void {
    const zone = Tracy.ZoneInit("EditorMenuBar::Update", @src());
    defer zone.Deinit();
    for (std.enums.values(Panel)) |panel| {
        try WidgetActions.SetChecked(engine_context, self.mPanelItems.get(panel), state.Shown.get(panel));
    }
    try WidgetActions.SetChecked(engine_context, self.mPlayPreview, state.PlayPreview);
    try WidgetActions.SetChecked(engine_context, self.mVSync, state.VSync);
    try WidgetActions.SetChecked(engine_context, self.mHeatmapOff, state.Heatmap == null);
    for (std.enums.values(HeatMetric)) |metric| {
        try WidgetActions.SetChecked(engine_context, self.mHeatmapItems.get(metric), state.Heatmap == metric);
    }
    try WidgetActions.SetChecked(engine_context, self.mShowColliders, state.ShowColliders);
    try WidgetActions.SetChecked(engine_context, self.mShowCameraViews, state.ShowCameraViews);
    try WidgetActions.SetChecked(engine_context, self.mShowGameScreen, state.ShowGameScreen);
    try WidgetActions.SetChecked(engine_context, self.mCollisionLayers, state.CollisionLayersShown);
    try WidgetActions.SetChecked(engine_context, self.mLightChannels, state.LightChannelsShown);
    try WidgetActions.SetChecked(engine_context, self.mProjectSettings, state.ProjectSettingsShown);
    //the names and entries are the project's, so with none open there is nowhere to keep them
    try WidgetActions.SetDisabled(engine_context, self.mCollisionLayers, !state.ProjectOpen);
    try WidgetActions.SetDisabled(engine_context, self.mLightChannels, !state.ProjectOpen);
    try WidgetActions.SetDisabled(engine_context, self.mProjectSettings, !state.ProjectOpen);
    try WidgetActions.SetDisabled(engine_context, self.mExportGame, !state.ProjectOpen or state.Exporting);
    try WidgetActions.SetDisabled(engine_context, self.mSave, state.Selected == null);
    try WidgetActions.SetDisabled(engine_context, self.mSaveAs, state.Selected == null);
    try WidgetActions.SetDisabled(engine_context, self.mSaveAll, !state.AnyModified);
    try WidgetActions.SetDisabled(engine_context, self.mExportEntity, state.Selected != .Entity);
    try WidgetActions.SetDisabled(engine_context, self.mSaveProjectSettings, !state.ProjectOpen);
    try WidgetActions.SetDisabled(engine_context, self.mPlayStop, !state.CanPlayStop);
    try SetItemText(engine_context, self.mPlayStop, if (state.NumLoading == 0 or state.Playing)
        PLAY_STOP
    else
        try std.fmt.allocPrint(engine_context.ProgramScratch(), PLAY_STOP ++ " ({d} still loading)", .{state.NumLoading}));
    try ShowStep(engine_context, self.mUndo, "Undo", state.ToUndo);
    try ShowStep(engine_context, self.mRedo, "Redo", state.ToRedo);
    try WidgetActions.SetDisabled(engine_context, self.mPause, !state.Playing);
    try WidgetActions.SetChecked(engine_context, self.mPause, state.Playing and state.Paused);
    try WidgetActions.SetDisabled(engine_context, self.mStepBack, !state.Playing or !state.Paused or !state.CanStepBack);
    try WidgetActions.SetDisabled(engine_context, self.mStepForward, !state.Playing or !state.Paused or !state.CanStepForward);

    try self.UpdatePlayers(engine_context, state.Players);
    for (self.mPlayerItems.items) |entry| {
        const following = if (state.Following) |player| player.mID == entry.Action.FollowPlayer.mID else false;
        try WidgetActions.SetChecked(engine_context, entry.Item, following);
    }
}

/// An Undo or Redo item says the step it would undo or redo ("Undo Rename Player"), and is greyed out with none
fn ShowStep(engine_context: *EngineContext, item: Entity, comptime verb: []const u8, step: ?[]const u8) !void {
    try WidgetActions.SetDisabled(engine_context, item, step == null);
    try SetItemText(engine_context, item, if (step) |name| try std.fmt.allocPrint(engine_context.ProgramScratch(), verb ++ " {s}", .{name}) else verb);
}

fn SetItemText(engine_context: *EngineContext, item: Entity, text: []const u8) !void {
    var children = item.GetIterator(.Child);
    const label = children.next() orelse return;
    try label.SetText(engine_context, text);
}

const PLAY_STOP = "Play/Stop";

/// The Player Camera items, made again whenever the players change
fn UpdatePlayers(self: *EditorMenuBar, engine_context: *EngineContext, players: []const Player) !void {
    if (self.SamePlayers(players)) return;
    for (self.mPlayerItems.items) |entry| try entry.Item.Delete(engine_context);
    self.mPlayerItems.clearRetainingCapacity();
    for (players) |player| {
        const item = try Widgets.MenuItem(engine_context, self.mPlayersMenu, player.GetName(), .{ .Checkable = true });
        try self.mPlayerItems.append(engine_context.ProgramKeep(), .{ .Item = item, .Action = .{ .FollowPlayer = player } });
    }
}

fn SamePlayers(self: *const EditorMenuBar, players: []const Player) bool {
    if (players.len != self.mPlayerItems.items.len) return false;
    for (players, self.mPlayerItems.items) |player, entry| {
        if (player.mID != entry.Action.FollowPlayer.mID or player.mManager != entry.Action.FollowPlayer.mManager) return false;
    }
    return true;
}

/// A menu item that does `action`
fn Add(self: *EditorMenuBar, engine_context: *EngineContext, menu: Entity, text: []const u8, options: Widgets.MenuItemOptions, action: Action) !Entity {
    const item = try Widgets.MenuItem(engine_context, menu, text, options);
    try self.mActions.append(engine_context.ProgramKeep(), .{ .Item = item, .Action = action });
    return item;
}
