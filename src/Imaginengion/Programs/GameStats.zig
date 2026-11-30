//! The stats window of a game built with `zig build game -Dstats`: Ctrl+Shift+TOGGLE_KEY shows the editor's Profiler
//! window (EditorPanels/ProfilerPanel.zig) over the game, and hides it again. The same trees as in the editor: time by
//! zone, and memory from Application down to each component array, opened and folded by clicking their arrows. The
//! window's close button hides it too.
//! It is an overlay scene in the Game world, kept at the top of the scene stack so it draws over everything, and shown
//! through the shown player (Player.AddOverlay). So its rows count in the Game world's own numbers. Built without
//! -Dstats none of this is compiled in, and the profiler is never started.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const Profiler = @import("../Core/Profiler.zig");
const Tracy = @import("../Core/Tracy.zig");
const ScanCodes = @import("../Inputs/InputEnums.zig").ScanCodes;
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const ProfilerPanel = @import("../EditorPanels/ProfilerPanel.zig");
const TargetPlatforms = @import("../Core/TargetPlatforms.zig");
const GameMemory = @import("../Core/GameMemory.zig");
const SceneStackPos = @import("../ECSComponents/SComponents.zig").StackPosComponent;

const GameStats = @This();

/// Whether the game was built with -Dstats
pub const enabled = @import("game_build_options").stats;
/// Shown and hidden with Ctrl+Shift+TOGGLE_KEY, out of the way of any game's own keys
pub const TOGGLE_KEY: ScanCodes = .F12;

/// Made the first time it is shown
mScene: ?Scene = null,
mPanel: ProfilerPanel = .{},
/// The child player showing it (Player.AddOverlay), null while hidden. Deleting it hides it again
mShowing: ?Player = null,
/// Off to build it without compiling the stock scripts, in a test
/// Since the game's memory was last set against the target platform's budgets
mSinceBudgetCheck: f32 = 0,
/// The most the engine took beyond the game's parts over the run, written into the project at the end (Deinit)
mPeakBaseline: TargetPlatforms.Baseline = .{},

/// Starts the profiler, whose numbers it shows. Its memory is the program's, not the game's
pub fn Start(engine_context: *EngineContext) !void {
    try Profiler.gMain.Start(engine_context.ProgramKeep(), engine_context.Io());
}

pub fn Deinit(self: *GameStats, engine_context: *EngineContext) void {
    self.RecordBaseline(engine_context);
    self.mPanel.Deinit(engine_context.ProgramKeep());
    Profiler.gMain.Stop();
}

/// Whether a key press is Ctrl+Shift+TOGGLE_KEY: once a press, not again while it is held
pub fn IsToggle(engine_context: *EngineContext, key: ScanCodes, repeat: u8) bool {
    if (key != TOGGLE_KEY or repeat != 0) return false;
    const input = &engine_context.mInputManager;
    const ctrl = input.IsKeyPressedUnfiltered(.LCTRL) or input.IsKeyPressedUnfiltered(.RCTRL);
    const shift = input.IsKeyPressedUnfiltered(.LSHIFT) or input.IsKeyPressedUnfiltered(.RSHIFT);
    return ctrl and shift;
}

/// Shows it through `player`, the player whose view is on screen, or hides it
pub fn Toggle(self: *GameStats, engine_context: *EngineContext, player: Player) !void {
    if (self.mShowing != null) return self.Hide(engine_context);
    if (self.mScene == null) {
        const scene = try engine_context.mGameWorld.NewScene(engine_context, .OverlayLayer, .{ .bAddSceneName = true, .bAddSceneUUID = false });
        try scene.SetName(engine_context, "Stats");
        self.mScene = scene;
        self.mPanel = try ProfilerPanel.Build(engine_context, scene, .Game);
    }
    self.mShowing = try player.AddOverlay(engine_context, self.mScene.?);
    if (!self.mPanel.IsOpen()) try self.mPanel.Toggle(engine_context);
}

pub fn IsShown(self: GameStats) bool {
    const child = self.mShowing orelse return false;
    return child.IsActive() and self.mPanel.IsOpen();
}

/// Once a pass of the loop, before layout: keeps it on top, and refreshes the window's rows
pub fn Update(self: *GameStats, engine_context: *EngineContext, profiler: *const Profiler) !void {
    const zone = Tracy.ZoneInit("GameStats::Update", @src());
    defer zone.Deinit();
    //shown or not: going over a budget is worth a warning either way
    self.mSinceBudgetCheck += engine_context.mDT;
    if (self.mSinceBudgetCheck >= ProfilerPanel.REFRESH_SECONDS) {
        self.mSinceBudgetCheck = 0;
        const usage = TargetPlatforms.GameUsage(engine_context, try GameMemory.MeasureParts(engine_context, &engine_context.mGameWorld));
        engine_context.mTargetPlatforms.Check(usage);
        self.mPeakBaseline.CPU = @max(self.mPeakBaseline.CPU, usage.Baseline.?.CPU);
        self.mPeakBaseline.Video = @max(self.mPeakBaseline.Video, usage.Baseline.?.Video);
    }
    if (self.mShowing == null) return;
    //closed with its close button, or the player showing it went (a new one was made the shown one): hidden, and
    //Ctrl+Shift+TOGGLE_KEY shows it again
    if (!self.IsShown()) return self.Hide(engine_context);
    try self.KeepOnTop(engine_context);
    try self.mPanel.Update(engine_context, profiler);
}

/// The most the engine took beyond the game's parts this run, written into the project the game was built from
/// (GameMemory.BASELINE_FILE), for the editor to add to its count of the game's parts. Nothing if it never measured
fn RecordBaseline(self: *GameStats, engine_context: *EngineContext) void {
    const project = @import("game_build_options").stats_project;
    if (project.len == 0 or self.mPeakBaseline.CPU == 0) return;
    var date: [10]u8 = undefined;
    const baseline = GameMemory.Baseline{ .CPUBytes = self.mPeakBaseline.CPU, .VideoBytes = self.mPeakBaseline.Video, .Measured = GameMemory.Today(engine_context.Io(), &date) };
    WriteBaseline(engine_context, project, baseline) catch |err| {
        std.log.warn("The engine's baseline could not be written into {s}: {s}", .{ project, @errorName(err) });
        return;
    };
    std.log.info("The engine's baseline, {d} MB CPU and {d} MB video, is written into {s}", .{ baseline.CPUBytes / (1024 * 1024), baseline.VideoBytes / (1024 * 1024), project });
}

fn WriteBaseline(engine_context: *EngineContext, project: []const u8, baseline: GameMemory.Baseline) !void {
    var out: std.Io.Writer.Allocating = .init(engine_context.Scratch());
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer, .options = .{ .whitespace = .indent_2 } };
    try write_stream.write(baseline);
    var dir = try std.Io.Dir.cwd().openDir(engine_context.Io(), project, .{});
    defer dir.close(engine_context.Io());
    //a project may have no settings folder yet
    if (std.fs.path.dirname(GameMemory.BASELINE_FILE)) |folder| try dir.createDirPath(engine_context.Io(), folder);
    try dir.writeFile(engine_context.Io(), .{ .sub_path = GameMemory.BASELINE_FILE, .data = out.written() });
}

fn Hide(self: *GameStats, engine_context: *EngineContext) !void {
    const child = self.mShowing orelse return;
    self.mShowing = null;
    if (self.mPanel.IsOpen()) try WidgetActions.CloseWindow(engine_context, self.mPanel.mWindow);
    if (child.IsActive()) try child.Delete(engine_context);
}

// at the top of the scene stack, over any overlay the game has added since
fn KeepOnTop(self: *GameStats, engine_context: *EngineContext) !void {
    const scene = self.mScene orelse return;
    const world = &engine_context.mGameWorld;
    const top = world.mSManager.mNumofLayers - 1;
    const position = (scene.GetComponent(SceneStackPos) orelse return).mPosition;
    if (position != top) try world.MoveScene(world.Scratch(), scene, top);
}
