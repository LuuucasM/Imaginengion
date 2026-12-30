//! The tags on a script child that say which of its script's hooks run: one for each hook the script has (see
//! ScriptABI.Hook), given by ScriptsProcessor.SetUpScript from the script's DLL. A tag is what the engine queries for,
//! its Hook which of the script's functions it calls
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const ScriptHook = @import("../../Scripts/ScriptABI.zig").Hook;

//ENTITY SCRIPTS
pub const EntityOnGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "EntityOnGameTickScript";
    pub const Hook: ScriptHook = .OnGameTick;
    pub fn Deinit(_: *EntityOnGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once a game step after the physics step, its collision scripts and the animations, so it sees where everything
/// ended up: the place for what follows something else, like a camera. After the scenes' late game ticks
pub const EntityOnLateGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "EntityOnLateGameTickScript";
    pub const Hook: ScriptHook = .OnLateGameTick;
    pub fn Deinit(_: *EntityOnLateGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once a tick, whether or not the game is paused or slowed: for what has to keep moving then, like a menu or a
/// loading screen. After the tick's input and before its game step, and after the scenes' always ticks
pub const EntityOnAlwaysTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "EntityOnAlwaysTickScript";
    pub const Hook: ScriptHook = .OnAlwaysTick;
    pub fn Deinit(_: *EntityOnAlwaysTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once for the owner when it comes into the running game, before its first OnGameTick: when it is spawned (a
/// template's copy, an entity made from code), and for every entity already in the scenes when the game starts. See
/// ScriptsProcessor.RunSpawnHooks, which marks each script child it has run with SpawnedScript
pub const EntityOnSpawnScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "EntityOnSpawnScript";
    pub const Hook: ScriptHook = .OnSpawn;
    pub fn Deinit(_: *EntityOnSpawnScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// On a script child whose OnSpawn has run, so it never runs again: not even when its script is built again, which
/// gives it its hook tags anew. Never saved, so a scene loaded runs its entities' OnSpawn again. Not on anything in a
/// world no game runs in (the one being edited, templates), so a copy made from one (pressing Play, Spawn) has none
pub const SpawnedScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "SpawnedScript";
    pub fn Deinit(_: *SpawnedScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once when the owner's collider starts touching another one (see CollisionBeginEvent), whatever
/// it touched: the script itself checks what it hit.
/// Handed the entity it hit and the contact as the owner sees it
pub const OnCollisionBeginScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnCollisionBeginScript";
    pub const Hook: ScriptHook = .OnCollisionBegin;
    pub fn Deinit(_: *OnCollisionBeginScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once when the owner's collider stops touching another one (see CollisionEndEvent), the counterpart of
/// OnCollisionBeginScript: every collision that began ends once. Handed the same CollisionInfo, with a zero normal.
/// It still runs when the other entity was deleted, which ends the collision too, so check other.IsActive() before
/// reading anything off it. An owner that was deleted is not run at all
pub const OnCollisionEndScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnCollisionEndScript";
    pub const Hook: ScriptHook = .OnCollisionEnd;
    pub fn Deinit(_: *OnCollisionEndScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs from the middle of the physics step, before the solver acts on a solid contact of the owner's, every substep
/// the contact is there (see PreSolveEvent). Only for contacts where one of the two colliders has mPreSolveEvents on.
/// Set info.mEnabled to false to have the two pass through each other on this substep, e.g. a one way platform.
/// The step's contact lists are live while it runs: read the world and decide, never create, delete or move anything
pub const OnPreSolveScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnPreSolveScript";
    pub const Hook: ScriptHook = .OnPreSolve;
    pub fn Deinit(_: *OnPreSolveScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs for every pointer event sent to the owner (see Events/PointerEventData.zig): entered, exited, pressed,
/// released, clicked, dragged, dropped on. Only the owner's own events reach it, so it never checks who an event is
/// for; it checks which event it got. The pointer's events go to what it is over and then to each thing that is inside of, so a script on a
/// panel hears clicks on its rows too, and the event's mTarget is what was actually under the pointer. Returning
/// .Handled keeps a press, click, drag or drop from going on to the owner's parents (an enter or exit is each one's own)
pub const OnPointerEventScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnPointerEventScript";
    pub const Hook: ScriptHook = .OnPointerEvent;
    pub fn Deinit(_: *OnPointerEventScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// OnPointerEventScript for the UI's events (see Events/UIEventData.zig): a text input getting or losing the keyboard,
/// its text changing or being submitted, a popup opening or closing. Run right after the pointer's events
pub const OnUIEventScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnUIEventScript";
    pub const Hook: ScriptHook = .OnUIEvent;
    pub fn Deinit(_: *OnUIEventScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// On a script that has nothing to run: it does not load (it does not compile, say), or it is a script for another
/// kind of object. Given by ScriptsProcessor.SetUpScript, and taken off again once the script's file is changed and it
/// loads as a script for this object. For all four object types. Never saved
pub const UntypedScriptTag = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "UntypedScriptTag";
    pub fn Deinit(_: *UntypedScriptTag, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// On a script child whose script handles game events (any of its functions takes one, see Scripts/GameEvents.zig), so
/// ScriptsProcessor.ProcessGameEvents only looks at those. For all four object types, given by SetUpScript. Never saved
pub const GameEventScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "GameEventScript";
    pub fn Deinit(_: *GameEventScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// On a script child whose script has a timer link (Scripts/TimerLink.zig), so ScriptsProcessor.RunTimerLinks only looks
/// at those. For all four object types, given by SetUpScript. Never saved
pub const TimerLinkScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "TimerLinkScript";
    pub fn Deinit(_: *TimerLinkScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// On a script child whose script has an action link (Scripts/ActionLink.zig), so the action links run (ActionLinks)
/// only look at those. For all four object types, given by SetUpScript. Never saved
pub const ActionLinkScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "ActionLinkScript";
    pub fn Deinit(_: *ActionLinkScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

//SCENE SCRIPTS
/// Runs once when the scene is loaded while the game runs, and for every scene when the game starts
pub const OnSceneStartScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnSceneStartScript";
    pub const Hook: ScriptHook = .OnSceneStart;
    pub fn Deinit(_: *OnSceneStartScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once a game step for each scene, after the players' OnGameTick scripts and before the entities'
pub const SceneOnGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "SceneOnGameTickScript";
    pub const Hook: ScriptHook = .OnGameTick;
    pub fn Deinit(_: *SceneOnGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// EntityOnLateGameTickScript for a scene: after the players' late game ticks and before the entities'
pub const SceneOnLateGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "SceneOnLateGameTickScript";
    pub const Hook: ScriptHook = .OnLateGameTick;
    pub fn Deinit(_: *SceneOnLateGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// EntityOnAlwaysTickScript for a scene: after the players' always ticks and before the entities'
pub const SceneOnAlwaysTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "SceneOnAlwaysTickScript";
    pub const Hook: ScriptHook = .OnAlwaysTick;
    pub fn Deinit(_: *SceneOnAlwaysTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

//PLAYER SCRIPTS
/// Runs once a game step for each player, after the game context's OnGameTick scripts and before the scenes'
pub const PlayerOnGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "PlayerOnGameTickScript";
    pub const Hook: ScriptHook = .OnGameTick;
    pub fn Deinit(_: *PlayerOnGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// EntityOnLateGameTickScript for a player: after the game context's late game ticks and before the scenes'
pub const PlayerOnLateGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "PlayerOnLateGameTickScript";
    pub const Hook: ScriptHook = .OnLateGameTick;
    pub fn Deinit(_: *PlayerOnLateGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// EntityOnAlwaysTickScript for a player: after the game context's always ticks and before the scenes'
pub const PlayerOnAlwaysTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "PlayerOnAlwaysTickScript";
    pub const Hook: ScriptHook = .OnAlwaysTick;
    pub fn Deinit(_: *PlayerOnAlwaysTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

//GAME CONTEXT SCRIPTS
/// Runs once when the game starts (Play in the editor, launching a built game), before the scenes' OnSceneStart
/// scripts: the place to set up the game's rules
pub const OnGameStartScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "OnGameStartScript";
    pub const Hook: ScriptHook = .OnGameStart;
    pub fn Deinit(_: *OnGameStartScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// Runs once a game step for the game context, first of all the OnGameTick scripts
pub const GameContextOnGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "GameContextOnGameTickScript";
    pub const Hook: ScriptHook = .OnGameTick;
    pub fn Deinit(_: *GameContextOnGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// EntityOnLateGameTickScript for the game context, first of all the late game ticks
pub const GameContextOnLateGameTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "GameContextOnLateGameTickScript";
    pub const Hook: ScriptHook = .OnLateGameTick;
    pub fn Deinit(_: *GameContextOnLateGameTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};

/// EntityOnAlwaysTickScript for the game context, first of all the always ticks
pub const GameContextOnAlwaysTickScript = struct {
    pub const Editable: bool = false;
    pub const Name: []const u8 = "GameContextOnAlwaysTickScript";
    pub const Hook: ScriptHook = .OnAlwaysTick;
    pub fn Deinit(_: *GameContextOnAlwaysTickScript, _: *EngineContext, _: std.mem.Allocator) void {}
};
