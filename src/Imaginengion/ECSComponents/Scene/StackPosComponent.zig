const std = @import("std");
const StackPosComponent = @This();
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");

pub const Name: []const u8 = "StackPosComponent";

/// Where the scene goes among those of its layer: a higher one is nearer the top of the stack, so gets events and runs
/// scripts first. Of two with the same the one that came last is on top. Saved with the scene, so it goes in the same place
/// whatever else is loaded. Moving the scene sets it (SManager.MoveScene), on its own it moves nothing
mPriority: i32 = 0,

/// Its place in the stack now, 0 at the bottom, each scene with one of its own. Worked out from the layer, the priority and
/// what is loaded (SManager.InsertScene), never saved
mPosition: usize = std.math.maxInt(usize),

pub fn Deinit(_: *StackPosComponent, _: *EngineContext, _: std.mem.Allocator) void {}

/// Whether both are saved the same: another scene coming or going changes a place, but not what is in this one's file
pub fn SameSaved(self: *const StackPosComponent, other: *const StackPosComponent) bool {
    return self.mPriority == other.mPriority;
}

const Json = JsonUtils.JsonFields(StackPosComponent, .{ .Priority = "mPriority" });
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
