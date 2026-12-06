//! A script variable that listens to a timer: a link to an object with a TimerComponent, and the function of this script
//! that runs when that timer ends, named in the code:
//!     mSpawn: IM.TimerLink(Entity, .SpawnPipe) = .{},
//!     pub fn SpawnPipe(self: *PipeSpawner, engine_context: *EngineContext, owner: Entity) !ScriptResult { ... }
//! The function is checked when the script is built (ScriptExport: a script with no function of that name, or one with
//! other parameters, doesn't build) and called directly, never looked up by name. Which timer is set in the editor, by
//! dropping its object on the variable, or by code like any object variable. The timer knows nothing of it: the engine
//! compares what the link points at with the timers that ended (TimerSystem).
//!
//! Kept and saved exactly like an object variable (ScriptValues), as the UUID of the object it points at.
const TimerComponent = @import("../ECSComponents/Shared/TimerComponent.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");

/// What the function to run is named by: `.SpawnPipe`
pub const HandlerName = @TypeOf(.enum_literal);

/// `obj_t` is the kind of object the timer is on (see CheckObjectType), `handler` the script's function run when it ends
pub fn TimerLink(comptime obj_t: type, comptime handler: HandlerName) type {
    CheckObjectType(obj_t);
    return struct {
        const Self = @This();

        /// The kind of object the timer is on
        pub const Object = obj_t;
        /// The script's function run when the timer ends, and its name
        pub const handler_literal = handler;
        pub const handler_name: []const u8 = @tagName(handler);

        /// The object whose timer it listens to
        mObject: obj_t = .uninit,

        /// The timer it listens to, null when it points at nothing, at something gone, or at an object with no timer
        pub fn Get(self: Self) ?*TimerComponent {
            if (self.mObject.mID == obj_t.NullObject or !self.mObject.IsActive()) return null;
            return self.mObject.GetComponentMut(TimerComponent);
        }
    };
}

/// The kinds of object a timer link can point at: the four a TimerComponent goes on. IM.Entity, IM.SceneLayer, IM.Player
/// or IM.GameContext; anything else doesn't build
fn CheckObjectType(comptime obj_t: type) void {
    switch (obj_t) {
        Entity, Scene, Player, GameContext => {},
        else => @compileError("IM.TimerLink(" ++ @typeName(obj_t) ++ ", ...): a timer is on an IM.Entity, IM.SceneLayer, IM.Player or IM.GameContext, so the link points at one of those"),
    }
}

/// Whether T is a TimerLink
pub fn IsTimerLink(comptime T: type) bool {
    if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "Object") or !@hasDecl(T, "handler_literal")) return false;
    return T == TimerLink(T.Object, T.handler_literal);
}
