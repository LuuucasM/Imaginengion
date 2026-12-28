//! The program a game runs on: the project's entries (Project.Entry) played in the game world, with no editor. Started
//! with the project file's path as its first argument, by the .bat the project's `zig build game` makes next to it.
//!
//! The frame is the editor's while it plays (EditorProgram.OnUpdate), on mGameWorld and without the editor's own UI
//! and panels. What the game starts as is up to its scripts: the entry scene is loaded and the entry player and game
//! mode are spawned, then the scenes' OnSceneStart scripts run, which set the game up (which entity the player
//! possesses, ...). The first player that possesses something with a viewpoint is drawn to the whole window.
const std = @import("std");
const BVHRefitSystem = @import("../Core/BVHRefitSystem.zig");

const EngineContext = @import("../Core/EngineContext.zig");
const Project = @import("../Core/Project.zig");
const Tracy = @import("../Core/Tracy.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const WorldBVH = @import("../Core/WorldBVH.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const Renderer = @import("../Renderer/Renderer.zig");
const ScreenFit = @import("../Renderer/ScreenFit.zig");
const Vec2 = @import("../Math/MathTypes.zig").Vec2;
const RayCast = @import("../Physics/RayCast.zig");
const PhysicsManager = @import("../Physics/PhysicsManager.zig");
const TransformSystem = @import("../Physics/TransformSystem.zig");
const SpriteAnimSystem = @import("../Animation/SpriteAnimSystem.zig");
const TimerSystem = @import("../Core/TimerSystem.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const LayoutSystem = @import("../UI/LayoutSystem.zig");
const UIManager = @import("../UI/UIManager.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const GameStats = @import("GameStats.zig");
const Profiler = @import("../Core/Profiler.zig");
const EventResult = @import("../Events/EventManager.zig").EventResult;

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const OnUpdateScript = EntityComponents.OnUpdateScript;
const OnSceneStartScript = @import("../ECSComponents/SComponents.zig").OnSceneStartScript;
const PossessComponent = @import("../ECSComponents/PComponents.zig").PossessComponent;
const PlayerOnUpdateScript = @import("../ECSComponents/PComponents.zig").OnUpdateScript;
const OnGameStartScript = @import("../ECSComponents/GCComponents.zig").OnGameStartScript;
const GameContextOnUpdateScript = @import("../ECSComponents/GCComponents.zig").OnUpdateScript;
const SceneOnUpdateScript = @import("../ECSComponents/SComponents.zig").OnUpdateScript;
const OnLateUpdateScript = EntityComponents.OnLateUpdateScript;
const PlayerOnLateUpdateScript = @import("../ECSComponents/PComponents.zig").OnLateUpdateScript;
const GameContextOnLateUpdateScript = @import("../ECSComponents/GCComponents.zig").OnLateUpdateScript;
const SceneOnLateUpdateScript = @import("../ECSComponents/SComponents.zig").OnLateUpdateScript;

const WindowEventData = @import("../Events/WindowEventData.zig");
const WindowEvent = WindowEventData.EventT;
const WorldEvent = @import("../Events/WorldEventData.zig").EventT;
const WorldEventData = @import("../Events/WorldEventData.zig");
const UIEvent = @import("../Events/UIEventData.zig").EventT;
const PointerEvent = @import("../Events/PointerEventData.zig").EventT;
const PhysicsEventData = @import("../Events/PhysicsEventData.zig");
const PhysicsEvent = PhysicsEventData.EventT;
const EditorEvent = @import("../Events/EditorEventData.zig").EventT;

const EEventData = @import("../Events/EManagerData.zig");
const GCEventData = @import("../Events/GCManagerData.zig");
const PEventData = @import("../Events/PManagerData.zig");
const SEventData = @import("../Events/SManagerData.zig");
const ECSEventData = @import("../Events/ECSEventData.zig");

const AManager = @import("../ECSManagers/AManager.zig");
const AssetsUsed = @import("../ECSManagers/AssetsUsed.zig");
const EManager = @import("../ECSManagers/EManager.zig");
const GCManager = @import("../ECSManagers/GCManager.zig");
const PManager = @import("../ECSManagers/PManager.zig");
const SManager = @import("../ECSManagers/SManager.zig");

const AManagerEvent = AManager.EventManagerT.EventType;
const AudioManagerEvent = @import("../AudioManager/AudioManager.zig").EventManagerT.EventType;
const EManagerEvent = EManager.EventManagerT.EventType;
const GCManagerEvent = GCManager.EventManagerT.EventType;
const PManagerEvent = PManager.EventManagerT.EventType;
const SManagerEvent = SManager.EventManagerT.EventType;
const ECSEvent = EManager.ECSManagerT.ECSEventManager.EventType;
const UIECSEvent = UIManager.ECSManagerT.ECSEventManager.EventType;

const GameProgram = @This();

/// Hands the pointer's and the UI's events to entities' event scripts
mEventScripts: ScriptsProcessor.EventScripts = .{},
/// The stats overlay, in a game built with -Dstats (GameStats)
mStats: if (GameStats.enabled) GameStats else void = if (GameStats.enabled) .{} else {},

/// Opens the project named by the first argument and starts its game
pub fn Init(self: *GameProgram, engine_context: *EngineContext, args: std.process.Args) !void {
    const zone = Tracy.ZoneInit("GameProgram::Init", @src());
    defer zone.Deinit();
    _ = self;

    const scratch_allocator = engine_context.Scratch();
    const arg_list = try args.toSlice(scratch_allocator);
    if (arg_list.len < 2) {
        std.log.err("No project to run: pass its project file, e.g. ImaginGame.exe MyGame/MyGame.imprj", .{});
        return error.NoProject;
    }
    const project_path = if (std.fs.path.isAbsolute(arg_list[1]))
        arg_list[1]
    else
        try std.fs.path.join(scratch_allocator, &.{ engine_context.mAssetManager.mCWDPath.items, arg_list[1] });

    try engine_context.mProject.Open(engine_context, project_path);
    SetUpWindow(engine_context);
    engine_context.mUIManager.LoadTheme(engine_context);
    if (GameStats.enabled) try GameStats.Start(engine_context);

    try StartGame(engine_context);
}

pub fn Deinit(self: *GameProgram, engine_context: *EngineContext) void {
    if (GameStats.enabled) self.mStats.Deinit(engine_context);
}

/// The window shows the project's name in its title bar and its icon, each only if the project has one: without, the
/// window keeps what it was made with. Neither stops the game if it fails, it is only logged
fn SetUpWindow(engine_context: *EngineContext) void {
    const project = &engine_context.mProject;
    const window = &engine_context.mAppWindow;

    const name = project.GetName();
    if (name.len > 0) window.SetTitle(engine_context.Scratch(), name) catch |err| {
        std.log.err("Could not set the window's title to {s}: {s}", .{ name, @errorName(err) });
    };

    const icon_path = project.GetWindowIcon();
    if (icon_path.len == 0) return;
    const icon = project.GetDirectory().readFileAlloc(engine_context.Io(), icon_path, engine_context.Scratch(), .unlimited) catch |err| {
        return std.log.err("Could not read the window icon {s}: {s}", .{ icon_path, @errorName(err) });
    };
    window.SetIcon(icon) catch |err| std.log.err("Could not set the window icon to {s}: {s}", .{ icon_path, @errorName(err) });
}

/// Loads the entry scene, player and game context, and runs the game context's then the scenes' start
/// scripts. The project is already open
pub fn StartGame(engine_context: *EngineContext) !void {
    const project = &engine_context.mProject;
    var missing = false;
    for (std.enums.values(Project.Entry)) |entry| {
        if (project.GetEntry(entry).len == 0) {
            std.log.err("The project has no entry {s}, set it in the editor under Project > Project Settings", .{@tagName(entry)});
            missing = true;
        }
    }
    if (missing) return error.NoProjectEntry;

    //all three are the files themselves, UUIDs and all, as in the editor's Play, so scripts can find them by UUID
    engine_context.mGameWorld.mPlayed = true;
    _ = try engine_context.mGameWorld.Load(Scene, engine_context, project.GetEntry(.Scene), .Prj);
    _ = try engine_context.mGameWorld.Load(Player, engine_context, project.GetEntry(.Player), .Prj);
    _ = try engine_context.mGameWorld.Load(GameContext, engine_context, project.GetEntry(.GameContext), .Prj);

    //all of what they use, so the game doesn't start with things missing
    try AssetsUsed.LoadNow(engine_context, &engine_context.mGameWorld, .{});

    //the game context's start scripts set up the game's rules first
    _ = try ScriptsProcessor.RunScript(GameContext, OnGameStartScript, .Game, engine_context, .{});
    //the program isn't listening yet while it starts (Application.Init), so loading the entry scene didn't start it
    //(SceneLoaded): it starts here, once the player and game context its scripts set up are in
    _ = try ScriptsProcessor.RunScript(Scene, OnSceneStartScript, .Game, engine_context, .{});
}

pub fn OnUpdate(self: *GameProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("GameProgram::OnUpdate", @src());
    defer zone.Deinit();

    var callback_list: std.DoublyLinkedList = .{};
    const keep_allocator = engine_context.Keep();
    const game_world = &engine_context.mGameWorld;

    //changes asked for last pass that can only be made between frames, before this pass takes its frame (BeginLoop)
    var frame_start_callback = EngineContext.WindowEventCallback{ .mCtx = self, .mCallbackFn = OnSystemEvent };
    callback_list.append(&frame_start_callback.mNode);
    try engine_context.mSystemEventManager.ProcessCategory(.FrameStart, engine_context, callback_list);
    engine_context.mSystemEventManager.ClearCategory(keep_allocator, .FrameStart, .ClearRetainingCapacity);
    callback_list.first = null;
    callback_list.last = null;

    //what of the timed work runs this pass, asked by each part where it runs
    engine_context.mScheduler.BeginLoop(engine_context, std.Io.Timestamp.now(engine_context.Io(), .awake).toNanoseconds(), &.{.Game});

    //----------------Start Build BVH------------------
    //before the inputs: picking (PointerSystem.Update) walks it. Right after last frame's commit, so what is in the
    //world can't change until the next one
    {
        const build_bvh_zone = Tracy.ZoneInit("Build BVH", @src());
        defer build_bvh_zone.Deinit();
        try game_world.BuildBVH(engine_context);
        engine_context.mEngineStats.GameWorldStats.mBVHStats.Collect(game_world.mBVH);
    }
    //------------------END Build BVH

    //-------------Inputs Begin------------------
    {
        const input_zone = Tracy.ZoneInit("Inputs Section", @src());
        defer input_zone.Deinit();

        try engine_context.mAppWindow.PollInputEvents(engine_context);

        //the action ports pressed last pass forget it, before this pass's presses
        try engine_context.mSystems.RunSystem(ActionInput.NewPass, engine_context, .{game_world});

        //where the mouse is and what it is over, before the presses and clicks below that land on it
        try engine_context.mPointerSystem.Update(engine_context, try PointerInput(engine_context));

        var window_event_callback = EngineContext.WindowEventCallback{ .mCtx = self, .mCallbackFn = OnSystemEvent };
        callback_list.append(&window_event_callback.mNode);
        try engine_context.mSystemEventManager.ProcessCategory(.InputEvent, engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        var pointer_event_callback = EngineContext.PointerEventCallback{ .mCtx = self, .mCallbackFn = OnPointerEvent };
        callback_list.append(&pointer_event_callback.mNode);
        self.mEventScripts.Reset();
        try engine_context.mPointerEventManager.ProcessCategory(.Pointer, engine_context, callback_list);
        engine_context.mPointerEventManager.ClearCategory(keep_allocator, .Pointer, .ClearRetainingCapacity);
        callback_list.first = null;
        callback_list.last = null;

        var ui_event_callback = EngineContext.UIEventCallback{ .mCtx = self, .mCallbackFn = OnUIEvent };
        callback_list.append(&ui_event_callback.mNode);
        self.mEventScripts.Reset();
        try engine_context.mUIManager.ProcessUIEvents(engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //the links of the action ports still held from an earlier pass, after this pass's presses
        try engine_context.mSystems.RunSystem(ActionInput.RunHeldLinks, engine_context, .{game_world});
    }
    //---------------Inputs End-------------------

    //-------------Game Logic Begin--------------
    //before the physics step, so what the scripts do with this frame's input is simulated this frame
    {
        const game_logic_zone = Tracy.ZoneInit("Game Logic Section", @src());
        defer game_logic_zone.Deinit();

        //the timers that ended this pass, and the script functions linked to them, before the OnUpdate scripts
        const ended_timers = try engine_context.mSystems.RunSystem(TimerSystem, engine_context, .{game_world});
        try ScriptsProcessor.RunTimerLinks(engine_context, game_world, ended_timers);
        //then the functions of the timers started from code that ended
        try ScriptsProcessor.RunCodeTimers(engine_context, game_world);

        //the game's rules first, then each player, each scene, and what is in them
        _ = try ScriptsProcessor.RunScript(GameContext, GameContextOnUpdateScript, .Game, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Player, PlayerOnUpdateScript, .Game, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Scene, SceneOnUpdateScript, .Game, engine_context, .{});
        //entities spawned since the last pass, every one on the first: OnSpawn before their first OnUpdate
        try ScriptsProcessor.RunSpawnHooks(engine_context, game_world);
        _ = try ScriptsProcessor.RunScript(Entity, OnUpdateScript, .Game, engine_context, .{});
        //the links of the action ports code pushed, the OnUpdate scripts' pushes among them
        try engine_context.mSystems.RunSystem(ActionInput.RunPushedLinks, engine_context, .{game_world});
        //before the step, so what reacts is simulated this frame too
        try ScriptsProcessor.ProcessGameEvents(engine_context, game_world, .AfterUpdate);
    }
    //-------------Game Logic End----------------

    //-------------Physics Begin-----------------
    {
        const physics_zone = Tracy.ZoneInit("Physics Section", @src());
        defer physics_zone.Deinit();
        try game_world.OnPhysicsUpdate(engine_context);

        //what the step queued. processed here and not inside the step, so whatever reacts is free to move or delete
        //what it hit, and before the animations and late updates so they see the result
        var physics_event_callback = PhysicsManager.EventManagerT.EventCallback{ .mCtx = self, .mCallbackFn = ScriptsProcessor.OnPhysicsEvent };
        callback_list.append(&physics_event_callback.mNode);
        try game_world.ProcessEvents(PhysicsEventData, .PostPhysics, engine_context, &callback_list);
        callback_list.first = null;
        callback_list.last = null;
        //the game events sent during the step and by what reacted to it
        try ScriptsProcessor.ProcessGameEvents(engine_context, game_world, .AfterPhysics);
    }
    //-------------Physics End-------------------

    //-------------Animation Begin--------------
    //after the scripts and collisions, which pick what plays
    {
        const animation_zone = Tracy.ZoneInit("Animation Section", @src());
        defer animation_zone.Deinit();
        try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{game_world});
    }
    //-------------Animation End----------------

    //-------------Late Update Begin--------------
    //everything is where physics and the animations left it: what follows something else (a camera) reads it here
    {
        const late_update_zone = Tracy.ZoneInit("Late Update Section", @src());
        defer late_update_zone.Deinit();
        _ = try ScriptsProcessor.RunScript(GameContext, GameContextOnLateUpdateScript, .Game, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Player, PlayerOnLateUpdateScript, .Game, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Scene, SceneOnLateUpdateScript, .Game, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Entity, OnLateUpdateScript, .Game, engine_context, .{});
    }
    //-------------Late Update End----------------

    //-------------Assets Update Begin---------------
    //what loaded in the background since the last pass, before the layout, rendering and sound that show it. A game's
    //files aren't watched for changes
    try engine_context.mAssetManager.FinishLoads(engine_context);
    //-------------End Assets Update ------------------

    //--------------Layout Update --------------
    {
        const layout_zone = Tracy.ZoneInit("Layout Update Section", @src());
        defer layout_zone.Deinit();
        try engine_context.mUIManager.UpdateBeforeLayout(engine_context);
        //the stats overlay's lines are set before they are laid out
        if (GameStats.enabled) try self.mStats.Update(engine_context, &Profiler.gMain);
        try LayoutSystem.MarkFontsLoaded(engine_context, game_world);
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{game_world});
        const ui_worlds = [_]*WorldManager{game_world};
        try engine_context.mUIManager.UpdateAfterLayout(engine_context, &ui_worlds);
    }
    //---------------End Layout Update ------------

    //--------------World Transform Update --------------
    {
        const world_transform_zone = Tracy.ZoneInit("World Transform Update Section", @src());
        defer world_transform_zone.Deinit();
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{game_world});
    }
    //---------------End World Transform Update ------------

    //----------------Start Refit BVH------------------
    //everything where it is drawn: moved by physics, scripts and layout since the build. What the render walks
    {
        const refit_bvh_zone = Tracy.ZoneInit("Refit BVH", @src());
        defer refit_bvh_zone.Deinit();
        try engine_context.mSystems.RunSystem(BVHRefitSystem, engine_context, .{ game_world, WorldBVH.ALL_ITEMS });
    }
    //------------------END Refit BVH

    //---------Render Begin-------------
    {
        const render_zone = Tracy.ZoneInit("Render Section", @src());
        defer render_zone.Deinit();
        if (engine_context.mRenderer.BeginFrame(engine_context)) {
            try RenderGame(engine_context);
            try engine_context.mRenderer.EndFrame(engine_context);
        }
    }
    //--------------Render End-------------------

    //--------------Audio Begin------------------
    {
        const audio_zone = Tracy.ZoneInit("Audio Section", @src());
        defer audio_zone.Deinit();
        try engine_context.mAudioManager.OnUpdate(engine_context);
    }
    //--------------Audio End--------------------

    //-----------------Start End of Frame-----------------
    {
        const end_frame_zone = Tracy.ZoneInit("End Frame Section", @src());
        defer end_frame_zone.Deinit();

        var system_event_callback = EngineContext.WindowEventCallback{ .mCtx = self, .mCallbackFn = OnSystemEvent };
        callback_list.append(&system_event_callback.mNode);
        try engine_context.mSystemEventManager.ProcessCategory(.WindowEvent, engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //what the world asked for, before the deletes
        var world_event_callback = EngineContext.WorldEventCallback{ .mCtx = self, .mCallbackFn = OnWorldEvent };
        callback_list.append(&world_event_callback.mNode);
        try game_world.ProcessEvents(WorldEventData, .EndOfFrame, engine_context, &callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //the managers' own events before the ECS's, scenes first since deleting one deletes its entities too
        try game_world.ProcessEvents(SEventData, .EndOfFrame, engine_context, &callback_list);
        try game_world.ProcessEvents(GCEventData, .EndOfFrame, engine_context, &callback_list);
        try game_world.ProcessEvents(PEventData, .EndOfFrame, engine_context, &callback_list);
        try game_world.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
        try game_world.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);

        try engine_context.mAssetManager.ProcessDestroyedAssets(engine_context);
        try engine_context.mAudioManager.ProcessDestroyedVoices(engine_context);

        //after the assets: a destroyed object asset deletes its object in here
        try engine_context.mAssetWorld.ProcessEvents(SEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(GCEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(PEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);

        //after the deletes, so an element whose entity went this frame goes with it
        try engine_context.mUIManager.EndFrame(engine_context);

        //FrameStart's events are kept for the start of the next pass
        engine_context.mSystemEventManager.ClearCategory(keep_allocator, .InputEvent, .ClearRetainingCapacity);
        engine_context.mSystemEventManager.ClearCategory(keep_allocator, .WindowEvent, .ClearRetainingCapacity);
    }
    //-----------------End End of Frame-------------------
}

/// The single synchronous entry point for every event type in the engine, see EditorProgram.OnEvent
pub fn OnEvent(_: *GameProgram, engine_context: *EngineContext, event: anytype) anyerror!EventResult {
    const T = @TypeOf(event.*);

    if (T == PhysicsEvent) {
        switch (event.*) {
            .StepBegin => |e| try ScriptsProcessor.RunPhysicsUpdateScripts(engine_context, e),
            .PreSolve => |e| try ScriptsProcessor.RunPreSolveScripts(engine_context, e),
            else => {},
        }
        return .Continue;
    } else if (T == WorldEvent) {
        switch (event.*) {
            //a scene loaded while the game runs, e.g. by a script, starts the way the entry scene did (StartGame)
            .SceneLoaded => |e| if (e.mWorld == &engine_context.mGameWorld) {
                _ = try ScriptsProcessor.RunOwnScripts(Scene, OnSceneStartScript, engine_context, e.mScene, .{});
            },
            else => {},
        }
        return .Continue;
    } else if (T == WindowEvent or T == EditorEvent or T == UIEvent or T == PointerEvent or
        T == UIECSEvent or T == AManagerEvent or T == AudioManagerEvent or T == EManagerEvent or T == GCManagerEvent or
        T == PManagerEvent or T == SManagerEvent or T == ECSEvent)
    {
        return .Continue;
    } else {
        @compileError("GameProgram.OnEvent has no arm for " ++ @typeName(T));
    }
}

fn OnSystemEvent(game_program: *anyopaque, engine_context: *EngineContext, event: *const WindowEvent) anyerror!EventResult {
    const self: *GameProgram = @ptrCast(@alignCast(game_program));
    switch (event.*) {
        .WindowClose => engine_context.mIsRunning = false,
        .PresentMode => |e| _ = engine_context.mRenderer.SetPresentMode(engine_context, e._Mode),
        .KeyboardPressed => |e| {
            //the stats overlay's key is never the game's
            if (GameStats.enabled and GameStats.IsToggle(engine_context, e._InputCode, e._Repeat)) {
                if (try ShownView(engine_context)) |view| try self.mStats.Toggle(engine_context, view.mPlayer);
                return .Continue;
            }
            try OnKeyboardPressed(engine_context, e);
        },
        .KeyboardReleased => |e| _ = try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ &engine_context.mGameWorld, ActionInput.Button{ .Key = e._InputCode }, false, ActionInput.Reach.All }),
        .MousePressed => |e| {
            try engine_context.mPointerSystem.OnPressed(engine_context, e._ButtonCode);
            //what the pointer is over decides whether the UI takes it
            const world = &engine_context.mGameWorld;
            _ = try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ world, ActionInput.Button{ .Mouse = e._ButtonCode }, true, ActionInput.ClickReach(&engine_context.mPointerSystem, world) });
        },
        .MouseReleased => |e| {
            try engine_context.mPointerSystem.OnReleased(engine_context, e._ButtonCode);
            _ = try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ &engine_context.mGameWorld, ActionInput.Button{ .Mouse = e._ButtonCode }, false, ActionInput.Reach.All });
        },
        .MouseClicked => |e| try engine_context.mPointerSystem.OnClicked(engine_context, e._ButtonCode, e._Clicks),
        else => {},
    }
    //and then the UI, which works from what the pointer system made of it
    try engine_context.mUIManager.OnInputEvent(engine_context, &engine_context.mPointerSystem, event.*);
    return .Continue;
}

/// The action ports first (ActionInput), then the UI. When the UI takes the key (a text input with the keyboard, the top
/// popup's Escape) it does at its own scene's turn: only the ports in the scenes above hear it, and a link of theirs
/// handing back .Handled keeps it from the UI too
fn OnKeyboardPressed(engine_context: *EngineContext, e: WindowEventData.KeyboardPressedEvent) !void {
    const ui_manager = &engine_context.mUIManager;
    const key_taker = try engine_context.mSystems.RunSystem(UIManager.FindKeyTaker, engine_context, .{ ui_manager, e._InputCode });
    //before the UI acts on the key (Enter ends a text field's edit). A key held down repeating is the same press
    var result: ScriptsProcessor.ScriptResult = .Continue;
    if (e._Repeat == 0) {
        const world = &engine_context.mGameWorld;
        result = try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ world, ActionInput.Button{ .Key = e._InputCode }, true, ActionInput.KeyReach(key_taker, world) });
    }
    if (key_taker) |taker| {
        if (result == .Continue) try ui_manager.OnKeyTaken(engine_context, taker, e);
    }
}

fn OnPointerEvent(game_program: *anyopaque, engine_context: *EngineContext, event: *const PointerEvent) anyerror!EventResult {
    const self: *GameProgram = @ptrCast(@alignCast(game_program));
    //e.g. a dragged scrollbar scrolls its region
    try engine_context.mUIManager.OnPointerEvent(engine_context, event.*);
    try self.mEventScripts.OnPointerEvent(engine_context, event.*);
    return .Continue;
}

fn OnUIEvent(game_program: *anyopaque, engine_context: *EngineContext, event: *const UIEvent) anyerror!EventResult {
    const self: *GameProgram = @ptrCast(@alignCast(game_program));
    switch (event.*) {
        .Entity => |e| try self.mEventScripts.OnUIEvent(engine_context, e),
        else => {},
    }
    return .Continue;
}

/// What the world asked for this frame, see WorldEventData. No else, so a new world event has to be given an arm here
fn OnWorldEvent(_: *anyopaque, engine_context: *EngineContext, event: *const WorldEvent) anyerror!EventResult {
    switch (event.*) {
        .Default => {},
        .QuitGame => engine_context.mIsRunning = false,
        //dispatched synchronously, never queued, see OnEvent
        .SceneLoaded => {},
    }
    return .Continue;
}

/// The view drawn to the window: the first player possessing something it can see through. Null until a script has
/// a player possess an entity with a viewpoint
fn ShownView(engine_context: *EngineContext) !?Player.RenderView {
    const game_world = &engine_context.mGameWorld;
    const player_ids = try game_world.GetPlayerGroup(game_world.Scratch(), .{ .Component = PossessComponent });
    for (player_ids.items) |player_id| {
        if (game_world.GetPlayer(player_id).GetRenderView()) |view| return view;
    }
    return null;
}

/// Where the mouse is and what it is over this frame. The shown view is centered in the window as big as fits
/// (RenderGame), so the window pixel is moved and scaled into the view's pixels; over a black bar it is off the view's
/// edge and over nothing, though a drag still follows it there
fn PointerInput(engine_context: *EngineContext) !PointerSystem.Input {
    const mouse = engine_context.mInputManager.GetMousePosition();
    var input = PointerSystem.Input{ .Pixel = mouse };
    const view = try ShownView(engine_context) orelse return input;

    const view_width: f32 = @floatFromInt(view.mView.mViewportWidth);
    const view_height: f32 = @floatFromInt(view.mView.mViewportHeight);
    const placed = ScreenFit.Place(view_width, view_height, @floatFromInt(engine_context.mAppWindow.GetWidth()), @floatFromInt(engine_context.mAppWindow.GetHeight()));
    const pixel = Vec2(f32){ .x = (mouse.x - placed.X) / placed.Scale, .y = (mouse.y - placed.Y) / placed.Scale };
    const pointer_view = PointerSystem.View{
        .Ray = Renderer.CameraView.PixelRay(view.mTransform, view.mView, pixel),
        .CameraView = Renderer.CameraView.FromViewpoint(view.mTransform, view.mView, engine_context.mAppWindow.GetDisplayScale()),
    };
    input.View = pointer_view;
    if (pixel.x < 0 or pixel.y < 0 or pixel.x > view_width or pixel.y > view_height) return input;
    const overlays = try view.mPlayer.GetOverlayScenes(view.mPlayer.mManager.Scratch());
    if (try RayCast.CastRay(engine_context, &engine_context.mGameWorld, pointer_view.Ray, pointer_view.CameraView, .{ .Overlays = overlays.items }, .{})) |hit| {
        input.Target = hit.Entity;
        input.Position = hit.Position;
    }
    return input;
}

/// Draws the shown view fitted to the window (engine_context.mScreenFit) and puts it in the window: the whole window, or
/// with black bars the game's screen shape centered in it
fn RenderGame(engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("GameProgram::RenderGame", @src());
    defer zone.Deinit();
    const view = try ShownView(engine_context) orelse return;

    const width = engine_context.mAppWindow.GetWidth();
    const height = engine_context.mAppWindow.GetHeight();
    //a minimized window has nothing to draw into
    if (width < 1 or height < 1) return;
    const fitted = engine_context.mScreenFit.Fit(width, height);
    view.mView.SetViewportSize(fitted.Width, fitted.Height, fitted.FovScale);
    try view.mScreen.mTarget.Resize(engine_context, engine_context.WorldTag(view.mPlayer.mManager), fitted.Width, fitted.Height);
    if (!view.mScreen.mTarget.IsCreated()) return;

    const overlays = try view.mPlayer.GetOverlayScenes(view.mPlayer.mManager.Scratch());
    try engine_context.mRenderer.RenderWorld(
        .Game,
        &engine_context.mGameWorld,
        .{ .Overlays = overlays.items },
        &engine_context.mEngineStats.GameWorldStats.mRenderStats,
        engine_context,
        Renderer.BuildPushConstants(view.mTransform, view.mView),
        Renderer.CameraView.FromViewpoint(view.mTransform, view.mView, engine_context.mAppWindow.GetDisplayScale()),
        &view.mScreen.mTarget,
        .OverlayGame,
    );
    engine_context.mRenderer.mBackend.Present(&view.mScreen.mTarget);
}
