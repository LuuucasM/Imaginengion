const std = @import("std");
const IM = @import("IM");
//this script: what each hook's Run takes as self
const Script = @This();

//Variables: shown in the Scripts panel and saved, one set per player the script is on. Each needs a default
//mMoveSpeed: f32 = 10.0,
//a link to an action port (an ActionComponent) and the function it runs when the port fires: Pause below
//mPause: IM.ActionLink(IM.Player, .Pause) = .{},
//one whose name starts with _ is the script's own, set while the game runs: not shown or saved
//_mSpawned: IM.Entity = .uninit,

//Hooks: take the // off any you want. Return .Continue to let the next script have its turn, .Handled to stop it here, .Failed when what it was for couldn't happen. An error (try) is logged and hands back .Error. After .Failed or .Error, what the hook changed is dropped

//every frame, before the physics step
//owner.GameStep() is how long the frame was in game time, in seconds (0 while the game is paused): move gameplay by it
//owner.Random(engine_context) gives random numbers: .float(f32) from 0 to 1, .intRangeAtMost(i32, 1, 6)
//owner.IsKeyHeld(.W), .IsMouseHeld(.BUTTON_LEFT) and .MouseMoved() read the keys and mouse; for keys the player can pick, use an action port
pub fn OnUpdate(self: *Script, engine_context: *IM.EngineContext, owner: IM.Player) !IM.ScriptResult {
    _ = .{ self, engine_context, owner };
    return .Continue;
}

//every frame, after the physics step and the animations
//pub fn OnLateUpdate(self: *Script, engine_context: *IM.EngineContext, owner: IM.Player) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner };
//    return .Continue;
//}

//an action link's function (mPause above): when its port fires, for the player whose input it was (.uninit for a push
//from code). .Handled keeps a press from the ports after this one
//pub fn Pause(self: *Script, engine_context: *IM.EngineContext, owner: IM.Player, player: IM.Player) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, player };
//    return .Continue;
//}

//Game events: import one by its file name, send it with owner.GetWorld().Emit(engine_context, ScoreEvent{}), and handle
//it with a function of any name whose last parameter is it
//const ScoreEvent = @import("ScoreEvent");
//pub fn OnScore(self: *Script, engine_context: *IM.EngineContext, owner: IM.Player, event: *const ScoreEvent) !IM.ScriptResult {
//    _ = .{ self, engine_context, owner, event };
//    return .Continue;
//}
