const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const SpeakerComponent = @This();

pub const Editable: bool = false;
pub const Name: []const u8 = "SpeakerComponent";

//the player's end of hearing, as its ScreenComponent is of seeing: empty until 3D audio. It will hold the player's own
//mix (filled on the game thread, then added into the device's ring) and per-player settings and state like reverb
//tails, but never the ring the device thread reads from, since ECS storage can move under that thread's pointer.
//Where the player hears from is its PossessComponent's mHear


pub fn Deinit(_: *SpeakerComponent, _: *EngineContext, _: std.mem.Allocator) void {}

//nothing is saved yet
const Json = JsonUtils.JsonFields(SpeakerComponent, .{});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
