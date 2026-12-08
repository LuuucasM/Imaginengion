//! A script variable that listens to an action port: a link to an object with an ActionComponent, and the function of
//! this script that runs when that port fires, named in the code:
//!     mJump: IM.ActionLink(Entity, .Jump) = .{},
//!     pub fn Jump(self: *Bird, engine_context: *EngineContext, owner: Entity, player: Player) !ScriptResult { ... }
//! When it runs is the port's Fires On (ActionInput): Pressed on the press, at the port's turn in the walk down the
//! ports, where .Handled keeps the press from the ports after it; While Held the same on the press, then once each later
//! pass while it is held; Released when it comes up. `player` is the player whose input it was, .uninit for a push from
//! code (Core.PushAction). The port itself isn't handed in: read it through Get(), since the function adding components
//! can move it.
//! The function is checked when the script is built (ScriptExport: a script with no function of that name, or one with
//! other parameters, doesn't build) and called directly, never looked up by name. Which port is set in the editor, by
//! dropping its object on the variable, or by code like any object variable.
//!
//! Kept and saved exactly like an object variable (ScriptValues), as the UUID of the object it points at.
const ActionComponent = @import("../ECSComponents/Shared/ActionComponent.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");

/// What the function to run is named by: `.Jump`
pub const HandlerName = @TypeOf(.enum_literal);

/// `obj_t` is the kind of object the port is on (see CheckObjectType), `handler` the script's function run when it fires
pub fn ActionLink(comptime obj_t: type, comptime handler: HandlerName) type {
    CheckObjectType(obj_t);
    return struct {
        const Self = @This();

        /// The kind of object the port is on
        pub const Object = obj_t;
        /// The script's function run when the port fires, and its name
        pub const handler_literal = handler;
        pub const handler_name: []const u8 = @tagName(handler);

        /// The object whose port it listens to
        mObject: obj_t = .uninit,

        /// The port it listens to, for asking it how it is (IsHeld, HeldFor). Null when it points at nothing, at something
        /// gone, or at an object with no port
        pub fn Get(self: Self) ?*ActionComponent {
            if (self.mObject.mID == obj_t.NullObject or !self.mObject.IsActive()) return null;
            return self.mObject.GetComponentMut(ActionComponent);
        }
    };
}

/// The kinds of object an action link can point at: the four an ActionComponent goes on. IM.Entity, IM.SceneLayer,
/// IM.Player or IM.GameContext; anything else doesn't build
fn CheckObjectType(comptime obj_t: type) void {
    switch (obj_t) {
        Entity, Scene, Player, GameContext => {},
        else => @compileError("IM.ActionLink(" ++ @typeName(obj_t) ++ ", ...): a port is on an IM.Entity, IM.SceneLayer, IM.Player or IM.GameContext, so the link points at one of those"),
    }
}

/// Whether T is an ActionLink
pub fn IsActionLink(comptime T: type) bool {
    if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "Object") or !@hasDecl(T, "handler_literal")) return false;
    return T == ActionLink(T.Object, T.handler_literal);
}
