//! What a player is linked to in the world, three links set apart (Player.Possess):
//!     mView     what it looks through: an entity with a ViewComponent on it or on a convenience child
//!     mControl  what its input drives (the action ports under it, not built yet)
//!     mHear     where its ears are (3D audio, not built yet)
//! The links only go from the player to the entity, so any number of players can look through one camera. Two player
//! Pong: player 1 views the shared camera and controls paddle 1, player 2 only controls paddle 2.
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const PossessComponent = @This();

pub const Name: []const u8 = "PossessComponent";

/// Which of the links Player.Possess and Player.Unpossess set: `.{ .View = true, .Control = true }`
pub const Links = packed struct {
    View: bool = false,
    Control: bool = false,
    Hear: bool = false,

    pub const all: Links = .{ .View = true, .Control = true, .Hear = true };
};

/// What the player looks through
mView: Entity = .uninit,
/// What the player's input drives
mControl: Entity = .uninit,
/// Where the player hears from
mHear: Entity = .uninit,

pub fn Deinit(_: *PossessComponent, _: *EngineContext, _: std.mem.Allocator) void {}

/// A box for each link, which an entity's row dropped on points at that entity and Clear lets go of
pub fn UIRender(self: *PossessComponent, ui: *Inspector.Builder) !void {
    _ = try ui.Ref(&self.mView, "View", .{});
    _ = try ui.Ref(&self.mControl, "Control", .{});
    _ = try ui.Ref(&self.mHear, "Hear", .{});
}

//only that the player can possess is saved, what it possesses is decided at runtime
const Json = JsonUtils.JsonFields(PossessComponent, .{});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
