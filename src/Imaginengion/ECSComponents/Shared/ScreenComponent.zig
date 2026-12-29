const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const Backend = @import("../../Renderer/Backend.zig");
const GPUCounts = @import("../../Core/GPUCounts.zig");

const ScreenComponent = @This();

pub const Editable = false;
/// What this machine draws into, not something a Timeline goes back over
pub const InTimeline = false;
pub const Name: []const u8 = "ScreenComponent";

/// What the player's view is drawn into. Its GPU image is made by the renderer, never by making the component (loading,
/// cloning, a new player): the first fit of the target to the size it is drawn at (SetViewportSize,
/// Viewports.FitPlayerToQuad) creates it, and what draws or shows the target checks IsCreated first. So a script, which
/// carries its own copy of the engine code it calls and none of the GPU's, can load scenes and make players
mTarget: Backend.Target = .empty,

pub fn Deinit(self: *ScreenComponent, engine_context: *EngineContext, _: std.mem.Allocator) void {
    self.mTarget.Deinit(engine_context);
}

/// The GPU image is owned, so a copy can't share it: a plain value copy would share it, and whichever copy is deinit
/// first frees it out from under the other. The copy starts with none, see mTarget
pub fn Clone(_: *const ScreenComponent, _: *EngineContext, _: std.mem.Allocator) !ScreenComponent {
    return .{};
}

/// `owner` is the world of the player it is on (EngineContext.WorldTag), who its GPU image is for
pub fn SetViewportSize(self: *ScreenComponent, engine_context: *EngineContext, owner: GPUCounts.Owner, width: usize, height: usize) !void {
    try self.mTarget.Resize(engine_context, owner, width, height);
}

//nothing to save, the render target is recreated on load
pub fn jsonStringify(_: *const ScreenComponent, jw: anytype) !void {
    try jw.beginObject();
    try jw.endObject();
}

pub fn jsonParse(_: std.mem.Allocator, reader: anytype, _: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!ScreenComponent {
    try reader.skipValue();
    return .{};
}
