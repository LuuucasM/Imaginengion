const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const Player = @import("../../ECSObjects/Player.zig");

const DisplayComponent = @This();

pub const Editable: bool = false;
/// What this machine draws into, not something a Timeline goes back over
pub const InTimeline = false;
pub const Name: []const u8 = "DisplayComponent";

/// On an entity with a quad shape (ShapeComponent): the quad shows what a player's camera sees, the player's render target
/// (ScreenComponent), instead of its texture. The editor's viewport, a split screen view, a security camera's
/// monitor in a game. The quad's size sets the size the player renders at, so the view is never stretched
/// (Renderer/Viewports.zig). Not saved yet: the editor makes its viewports in code
/// The player whose view it shows
mPlayer: Player = .uninit,

pub fn Deinit(_: *DisplayComponent, _: *EngineContext, _: std.mem.Allocator) void {}
