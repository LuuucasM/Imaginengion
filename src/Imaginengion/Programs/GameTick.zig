//! What a world being played does each pass of the loop, written once for a built game (GameProgram, on mGameWorld) and
//! for the editor's Play (EditorProgram, on mSimulateWorld). In two parts:
//!   - Tick: its input. The ports, and what the player did (Inputs/TickInput.zig) handed out to its scripts
//!   - GameStep: its game. Timers, OnUpdate, physics, animation, late update
//! A program calls each once a pass, the step after the tick, and at the end of the pass handles what the game asked to
//! have deleted (WorldManager.ProcessDeletes). Both are to run by the scheduler's count instead, 0 or more times a pass
//! (.claude/notes/timeline-plan.md, build step 4).
//!
//! What is this machine's own rather than the game's stays with the programs: reading the window's events, assets,
//! layout, drawing, sound.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldType = EngineContext.WorldType;
const TimerSystem = @import("../Core/TimerSystem.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const TickInput = @import("../Inputs/TickInput.zig");
const PhysicsManager = @import("../Physics/PhysicsManager.zig");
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

/// The world's tree of what takes up space, which finding what the pointer is over walks: before the input is gathered.
/// Right after the last pass's deletes, so what is in the world can't change until the next ones
pub fn BuildTree(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Build BVH", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);
    try world.BuildBVH(engine_context);
    @field(engine_context.mEngineStats, @tagName(world_type) ++ "WorldStats").mBVHStats.Collect(world.mBVH);
}

/// The world's input. Takes all of `input`, leaving it empty: `program.HandOutInput(engine_context, input)` hands it out,
/// what the pointer is over, the presses, the clicks and what the UI makes of them, to the ports, the UI and the scripts
/// they are for. Nothing in here looks at the window or the mouse as they are now, only at `input`
pub fn Tick(comptime world_type: WorldType, engine_context: *EngineContext, program: anytype, input: *TickInput) !void {
    const zone = Tracy.ZoneInit("GameTick::Tick(" ++ @tagName(world_type) ++ ")", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);

    defer input.Clear();

    //the action ports pressed last tick forget it, before this tick's presses
    try engine_context.mSystems.RunSystem(ActionInput.NewPass, engine_context, .{world});
    world.mActionInput.mMouse = input.mMouse;
    try program.HandOutInput(engine_context, input);
    //the links of the action ports still held from an earlier tick, after this tick's presses
    try engine_context.mSystems.RunSystem(ActionInput.RunHeldLinks, engine_context, .{world});
}

/// The world's game moved on by its Game clock's step. After the tick, so what the scripts do with its input is
/// simulated in the same pass
pub fn GameStep(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("GameTick::GameStep(" ++ @tagName(world_type) ++ ")", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);

    {
        const game_logic_zone = Tracy.ZoneInit("Game Logic Section", @src());
        defer game_logic_zone.Deinit();

        //the timers that ended this step, and the script functions linked to them, before the OnUpdate scripts
        const ended_timers = try engine_context.mSystems.RunSystem(TimerSystem, engine_context, .{world});
        try ScriptsProcessor.RunTimerLinks(engine_context, world, ended_timers);
        //then the functions of the timers started from code that ended
        try ScriptsProcessor.RunCodeTimers(engine_context, world);

        //before physics, so what reacts is simulated this step too
        try RunUpdateScripts(world_type, engine_context);
    }
    {
        const physics_zone = Tracy.ZoneInit("Physics Section", @src());
        defer physics_zone.Deinit();
        try world.OnPhysicsUpdate(engine_context);

        //what the step queued. processed here and not inside the step, so whatever reacts is free to move or delete
        //what it hit, and before the animations and late updates so they see the result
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
        const late_update_zone = Tracy.ZoneInit("Late Update Section", @src());
        defer late_update_zone.Deinit();
        try RunLateUpdateScripts(world_type, engine_context);
    }
}

/// The world's OnUpdate scripts, the links of the ports they and other code pushed, and the game events all of that sent.
/// The editor's own world has its scripts run with this too, though it isn't a game: no timers, no physics
pub fn RunUpdateScripts(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    const world = engine_context.World(world_type);
    //the game's rules first, then each player, each scene, and what is in them
    _ = try ScriptsProcessor.RunScript(GameContext, GameContextComponents.OnUpdateScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Player, PlayerComponents.OnUpdateScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Scene, SceneComponents.OnUpdateScript, world_type, engine_context, .{});
    //entities spawned since the last time, every one on the first: OnSpawn before their first OnUpdate
    try ScriptsProcessor.RunSpawnHooks(engine_context, world);
    _ = try ScriptsProcessor.RunScript(Entity, EntityComponents.OnUpdateScript, world_type, engine_context, .{});
    //the links of the action ports code pushed, the OnUpdate scripts' pushes among them
    try engine_context.mSystems.RunSystem(ActionInput.RunPushedLinks, engine_context, .{world});
    try ScriptsProcessor.ProcessGameEvents(engine_context, world, .AfterUpdate);
}

/// The world's OnLateUpdate scripts. Everything is where physics and the animations left it: what follows something else
/// (a camera) reads it here
pub fn RunLateUpdateScripts(comptime world_type: WorldType, engine_context: *EngineContext) !void {
    _ = try ScriptsProcessor.RunScript(GameContext, GameContextComponents.OnLateUpdateScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Player, PlayerComponents.OnLateUpdateScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Scene, SceneComponents.OnLateUpdateScript, world_type, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Entity, EntityComponents.OnLateUpdateScript, world_type, engine_context, .{});
}
