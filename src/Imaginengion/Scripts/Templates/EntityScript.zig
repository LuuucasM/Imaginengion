const std = @import("std");
const IM = @import("IM");
//this script: what each hook's Run takes as self
const Script = @This();

//Variables: shown in the Scripts panel and saved, one set per entity the script is on. Each needs a default
//mSpeed: f32 = 5.0,
//mTarget: IM.Entity = .uninit,
//a link to an action port (an ActionComponent) and the function it runs when the port fires: Jump below
//mJump: IM.ActionLink(IM.Entity, .Jump) = .{},
//one whose name starts with _ is the script's own, set while the game runs: not shown or saved
//_mSpawned: IM.Entity = .uninit,

//Hooks: take the // off any you want. Return .Continue to let the next script have its turn, .Handled to stop it here, .Failed when what it was for couldn't happen. An error (try) is logged and hands back .Error. After .Failed or .Error, what the hook changed is dropped

//once, when it comes into the running game (spawned, or in the scene when the game starts), before its first OnGameTick
//pub fn OnSpawn(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner };
//    return .Continue;
//}

//every game step, 60 times a second of game time, before the physics: not while the game is paused
//owner.GameStep() is how long a game step is, in seconds, always the same: move gameplay by it
//owner.Random(engine_context) gives random numbers: .float(f32) from 0 to 1, .intRangeAtMost(i32, 1, 6)
//owner.IsKeyHeld(.W), .IsMouseHeld(.BUTTON_LEFT) and .MouseMoved() read the keys and mouse; for keys the player can pick, use an action port
pub fn OnGameTick(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity) !IM.ScriptResult {
    _ = .{ self, engine_context, owner };
    return .Continue;
}

//every game step, after the physics and the animations: follow something here, like a camera
//pub fn OnLateGameTick(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner };
//    return .Continue;
//}

//60 times a second, also while the game is paused or in slow motion: only for what has to keep moving then, like a
//menu, a fade or a loading screen. Anything of the game itself goes in OnGameTick, or pausing won't stop it
//owner.AlwaysStep() is how long it is between two of them, in seconds. For presses use an action link or a pointer event
//pub fn OnAlwaysTick(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner };
//    return .Continue;
//}

//an action link's function (mJump above): when its port fires, for the player whose input it was (.uninit for a push
//from code). .Handled keeps a press from the ports after this one
//pub fn Jump(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, player: IM.Player) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, player };
//    return .Continue;
//}

//when it starts and stops touching other
//pub fn OnCollisionBegin(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, other: IM.Entity, info: *const IM.CollisionInfo) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, other, info };
//    return .Continue;
//}
//pub fn OnCollisionEnd(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, other: IM.Entity, info: *const IM.CollisionInfo) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, other, info };
//    return .Continue;
//}

//before the solver acts on a contact (needs "Pre-Solve Events" on a collider): set info.mEnabled = false to pass through
//pub fn OnPreSolve(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, other: IM.Entity, info: *IM.PreSolveInfo) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, other, info };
//    return .Continue;
//}

//pointer (mouse) events on it or its children: enter, exit, press, click, drag, drop
//pub fn OnPointerEvent(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, event: *const IM.PointerEvent) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, event };
//    return .Continue;
//}

//UI events on it or its children: focus, text changed or submitted, popups, values changed
//pub fn OnUIEvent(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, event: *const IM.UIEvent) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, event };
//    return .Continue;
//}

//Game events: import one by its file name, send it with owner.GetWorld().Emit(engine_context, ScoreEvent{}), and handle
//it with a function of any name whose last parameter is it
//const ScoreEvent = @import("ScoreEvent");
//pub fn OnScore(self: *Script, engine_context: *IM.EngineContext, owner: IM.Entity, event: *const ScoreEvent) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, event };
//    return .Continue;
//}
