//! What a world being played does, written once for a built game (GameProgram, on mGameWorld) and for the editor's Play
//! (EditorProgram, on mSimulateWorld). It goes by fixed ticks, not by passes of the loop: a pass runs the ones that are due
//! (Run), often none on a fast machine, and draws whatever they left.
//!   - A tick (Tick) is a fixed length of real time: the player's input, the ports, the UI, timers on the Always clock,
//!     OnAlwaysTick, and the deletes asked for. They keep coming while the game is paused or slowed, so a pause menu works
//!   - A game step (GameStep) is a fixed length of game time, inside a tick: timers, OnGameTick, physics, animation,
//!     OnLateGameTick. One a tick at normal speed, fewer in slow motion, more sped up, none while paused (WorldClocks)
//!
//! A press that comes with no tick due has the newest tick taken back and run again with it (TickRerun).
//!
//! What is this machine's own rather than the game's stays with the programs, once a pass: reading the window's events,
//! assets, layout, drawing, sound. A frame draws the game between two steps, so it moves smoothly (Core/DrawBlend.zig).
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const WorldType = EngineContext.WorldType;
const TimerSystem = @import("../Core/TimerSystem.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const TickInput = @import("../Inputs/TickInput.zig");
const TickRerun = @import("TickRerun.zig");
const DrawBlend = @import("../Core/DrawBlend.zig");
const PhysicsManager = @import("../Physics/PhysicsManager.zig");
const TransformSystem = @import("../Physics/TransformSystem.zig");
const PhysicsEventData = @import("../Events/PhysicsEventData.zig");
const SpriteAnimSystem = @import("../Animation/SpriteAnimSystem.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");

/// The world's tree of what takes up space, for physics and drawing. Right after the deletes, so what is in the world can't
/// change until the next ones. Once a pass (Run), and again between two ticks of one pass. After the input is gathered: what
/// the pointer is over is found in the last frame as it was drawn, this puts the exact places back (DrawBlend)
pub fn BuildTree(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Build BVH", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);
    try world.BuildBVH(engine_context);
    @field(engine_context.mEngineStats, @tagName(world_type) ++ "WorldStats").mBVHStats.Collect(world.mBVH);
}

/// Builds the world's tree and runs its ticks that are due this pass (Scheduler), or with none due the newest one again if
/// something was pressed (`rerun`). The first takes all of `input`; with nothing run it stays, for the next pass to add to.
/// `program` has HandOutInput (see Tick) and IsPlaying(): false once the input or a script has
/// ended the game, when nothing more of it runs. It can have BeforeTick(engine_context) and AfterTick(engine_context) too,
/// run around each, a rerun as well: a tick can only be run again if they keep an entry of the world's Timeline for it
pub fn Run(comptime world_type: WorldType, engine_context: *EngineContext, program: anytype, input: *TickInput, rerun: *TickRerun) !void {
    const zone = Tracy.ZoneInit("GameTick::Run(" ++ @tagName(world_type) ++ ")", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);
    const ticks = engine_context.mScheduler.HowMany(.Tick, world_type);
    //normally 0 or 1, and climbing means the game is falling behind real time
    Tracy.Plot("Game/Ticks Per Pass", .{ .color = 0xF44336 }, ticks);
    const is_rerun = ticks == 0 and try rerun.TakeBack(engine_context, world, input);
    Tracy.Plot("Game/Tick Reruns", .{ .color = 0xFF9800 }, @intFromBool(is_rerun));
    //it won't be taken back after all
    if (ticks == 0 and rerun.mTick == null) try rerun.Settle(engine_context, world);
    try BuildTree(world_type, engine_context);
    DrawBlend.SlideFromDrawn(world);
    for (0..if (is_rerun) 1 else ticks) |i| {
        if (i > 0) try BuildTree(world_type, engine_context);
        if (!is_rerun) {
            try rerun.Settle(engine_context, world);
            rerun.Take(world, input);
        }
        if (comptime @hasDecl(@TypeOf(program.*), "BeforeTick")) try program.BeforeTick(engine_context);
        {
            try TickRerun.Hold(engine_context, world);
            defer TickRerun.EndHold(engine_context, world);
            try Tick(world_type, engine_context, program, &rerun.mTaken);
        }
        if (!program.IsPlaying()) return try rerun.Settle(engine_context, world);
        if (comptime @hasDecl(@TypeOf(program.*), "AfterTick")) {
            try program.AfterTick(engine_context);
            if (!program.IsPlaying()) return;
        }
    }
}

/// One tick, with all of `input` in it: `program.HandOutInput(engine_context, input)` hands it out, what the
/// pointer is over, the presses, the clicks and what the UI makes of them, to the ports, the UI and the scripts they are
/// for. Nothing in here looks at the window, the mouse or the real clock as they are now, only at `input`
pub fn Tick(comptime world_type: WorldType, engine_context: *EngineContext, program: anytype, input: *const TickInput) !void {
    const zone = Tracy.ZoneInit("GameTick::Tick(" ++ @tagName(world_type) ++ ")", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);
    const clocks = &world.mClocks;
    const action_input = &world.mActionInput;
    clocks.BeginTick();
    world.mRandom.BeginTick(clocks);
    engine_context.mInputManager.mRelativeMouseRequested = false;

    //before this tick's presses
    try engine_context.mSystems.RunSystem(ActionInput.NewTick, engine_context, .{world});
    action_input.AddMouse(input.mMouse);
    try program.HandOutInput(engine_context, input);
    if (!program.IsPlaying()) return;
    //the links of the action ports still held from an earlier tick, after this tick's presses
    try engine_context.mSystems.RunSystem(ActionInput.RunHeldLinks, engine_context, .{world});
    //the timers on the Always clock: only that one has moved
    try RunTimers(engine_context, world);
    try RunAlwaysTickScripts(world_type, engine_context);

    var steps: u32 = 0;
    clocks.AddGameTime();
    while (clocks.NextStep()) : (steps += 1) {
        world.mRandom.BeginStep(clocks);
        if (steps == 0) DrawBlend.BeforeSteps(world);
        try GameStep(world_type, engine_context);
    }
    if (steps == 0) {
        //what the input and the timers set off is still seen to: a menu that opened, an event its button sent
        try ScriptsProcessor.RunSpawnHooks(engine_context, world, .All);
        try RunSentThings(engine_context, world);
        try ScriptsProcessor.ProcessGameEvents(engine_context, world, .AfterPhysics);
        //in slow motion a press waits for the OnGameTick that reads it. Paused, it isn't kept for when the game goes on
        if (clocks.IsPaused()) try engine_context.mSystems.RunSystem(ActionInput.Forget, engine_context, .{world});
    }

    //whether the game wants the mouse locked: asked for each time its scripts run, so it holds until they run and don't
    const asked = engine_context.mInputManager.mRelativeMouseRequested;
    if (asked or steps > 0 or clocks.IsPaused()) action_input.mLocksMouse = asked;
    engine_context.mInputManager.mRelativeMouseRequested = false;

    try world.ProcessDeletes(engine_context);
    //last, with everything there that is there after this tick: nothing of the UI's is made or deleted between ticks
    try world.mUIManager.Check(engine_context);
}

/// The timers that ended, on whichever clock moved last, and what is linked to them: the script functions listening to a
/// timer, then the functions of the timers started from code
fn RunTimers(engine_context: *EngineContext, world: *WorldManager) !void {
    const ended_timers = try engine_context.mSystems.RunSystem(TimerSystem, engine_context, .{world});
    try ScriptsProcessor.RunTimerLinks(engine_context, world, ended_timers);
    try ScriptsProcessor.RunCodeTimers(engine_context, world);
}

/// One game step, which the Game clock has just moved on by
fn GameStep(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("GameTick::GameStep(" ++ @tagName(world_type) ++ ")", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);
    world.mDrawBlend.mStepping = true;
    defer world.mDrawBlend.mStepping = false;

    {
        const game_logic_zone = Tracy.ZoneInit("Game Logic Section", @src());
        defer game_logic_zone.Deinit();
        try RunTimers(engine_context, world);
        //before physics, so what reacts is simulated this step too
        try RunGameTickScripts(world_type, engine_context);
    }
    {
        const physics_zone = Tracy.ZoneInit("Physics Section", @src());
        defer physics_zone.Deinit();
        try world.StepPhysics(engine_context);

        //what the step queued. processed here and not inside the step, so whatever reacts is free to move or delete
        //what it hit, and before the animations and late scripts so they see the result
        var callback_list: std.DoublyLinkedList = .{};
        var physics_event_callback = PhysicsManager.EventManagerT.EventCallback{ .mCtx = engine_context, .mCallbackFn = ScriptsProcessor.OnPhysicsEvent };
        callback_list.append(&physics_event_callback.mNode);
        try world.ProcessEvents(PhysicsEventData, .PostPhysics, engine_context, &callback_list);
        //the game events sent during the step and by what reacted to it
        try ScriptsProcessor.ProcessGameEvents(engine_context, world, .AfterPhysics);
    }
    {
        //after the scripts and collisions, which pick what plays
        const animation_zone = Tracy.ZoneInit("Animation Section", @src());
        defer animation_zone.Deinit();
        try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{world});
    }
    {
        const late_zone = Tracy.ZoneInit("Late Game Tick Section", @src());
        defer late_zone.Deinit();
        try RunLateGameTickScripts(world_type, engine_context);
    }
    //what the last of them moved, while that still counts as the step's: it is drawn moving there
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
    //the scripts have had their chance at what was pressed: a second step in this tick isn't a second press
    try engine_context.mSystems.RunSystem(ActionInput.Forget, engine_context, .{world});
}

/// The world's OnGameTick scripts, the links of the ports they and other code pushed, and the game events all of that sent.
/// The editor's own world has its scripts run with this too, once a pass, though it isn't a game: no timers, no physics
pub fn RunGameTickScripts(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const world = engine_context.World(world_type);
    //the game's rules first, then each player, each scene, and what is in them
    _ = try ScriptsProcessor.RunScript(GameContext, GameContextComponents.OnGameTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Player, PlayerComponents.OnGameTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Scene, SceneComponents.OnGameTickScript, world_type, engine_context, .{});
    //entities spawned since the last time, every one on the first: OnSpawn before their first OnGameTick
    try ScriptsProcessor.RunSpawnHooks(engine_context, world, .All);
    _ = try ScriptsProcessor.RunScript(Entity, EntityComponents.OnGameTickScript, world_type, engine_context, .{});
    try RunSentThings(engine_context, world);
}

/// The world's OnAlwaysTick scripts, whether or not a game step comes after, in the order of the OnGameTick ones. What they
/// push and send is seen to with the rest of the tick's: in its first game step, or after with none
fn RunAlwaysTickScripts(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Always Tick Section", @src());
    defer zone.Deinit();
    _ = try ScriptsProcessor.RunScript(GameContext, GameContextComponents.OnAlwaysTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Player, PlayerComponents.OnAlwaysTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Scene, SceneComponents.OnAlwaysTickScript, world_type, engine_context, .{});
    //only these scripts' OnSpawn: the others' waits for the game step, as in a world with none of these
    try ScriptsProcessor.RunSpawnHooks(engine_context, engine_context.World(world_type), .WithAlwaysTick);
    _ = try ScriptsProcessor.RunScript(Entity, EntityComponents.OnAlwaysTickScript, world_type, engine_context, .{});
}

/// The links of the ports code pushed, then the game events sent
fn RunSentThings(engine_context: *EngineContext, world: *WorldManager) !void {
    try engine_context.mSystems.RunSystem(ActionInput.RunPushedLinks, engine_context, .{world});
    try ScriptsProcessor.ProcessGameEvents(engine_context, world, .AfterUpdate);
}

/// The world's OnLateGameTick scripts. Everything is where physics and the animations left it: what follows something else
/// (a camera) reads it here
pub fn RunLateGameTickScripts(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    _ = try ScriptsProcessor.RunScript(GameContext, GameContextComponents.OnLateGameTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Player, PlayerComponents.OnLateGameTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Scene, SceneComponents.OnLateGameTickScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Entity, EntityComponents.OnLateGameTickScript, world_type, engine_context, .{});
}
