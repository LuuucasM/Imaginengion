const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;
const EngineContext = @import("../../Core/EngineContext.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const LightComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "LightComponent";

/// How many light channels there are. A light shines on its channels, and a surface (SurfaceComponent) is lit only by
/// the lights on a channel it listens to
pub const CHANNEL_COUNT = 8;
pub const Channels = std.StaticBitSet(CHANNEL_COUNT);

/// What a light is, which says how it reaches a surface
pub const Kind = enum(u32) {
    /// the same from every way onto everything on its channels: what keeps the side facing away from every other
    /// light from going black
    Ambient,
    /// from far away, all one way, like the sun: the way the entity faces (its -z), wherever it is
    Directional,
    /// from the entity's place out to Range, fading to nothing there
    Point,
};

/// A light, placed and turned by the entity's transform, in the same layer as its scene: a game scene's lights light
/// the game layer, an overlay scene's the overlay. It lights only surfaces that are lit at all (SurfaceComponent
/// mLitAmount) and listen to one of its channels. No shadows yet
mKind: Kind = .Point,
//alpha unused
mColor: Vec4(f32) = .{ .x = 1, .y = 1, .z = 1, .w = 1 },
//how strong: the color is multiplied by it
mIntensity: f32 = 1,
//a point light's reach, in its layer's units: full at the light, nothing from here out
mRange: f32 = 10,
mChannels: Channels = DEFAULT_CHANNELS,

/// Channel 0 only: what every new light shines on and every new surface listens to, so one light lights a game scene
/// with nothing set up
pub const DEFAULT_CHANNELS: Channels = blk: {
    var channels: Channels = .empty;
    channels.set(0);
    break :blk channels;
};

pub fn Deinit(_: *LightComponent, _: *EngineContext, _: std.mem.Allocator) void {}

pub fn UIRender(self: *LightComponent, ui: *Inspector.Builder) !void {
    //only a point light has a range
    try ui.Enum(Kind, &self.mKind, "Kind", .{ .Rebuilds = true });
    try ui.Color(&self.mColor, "Color", .{});
    try ui.Float(&self.mIntensity, "Intensity", .{ .Speed = 0.01, .Min = 0 });
    if (self.mKind == .Point) try ui.Float(&self.mRange, "Range", .{ .Speed = 0.05, .Min = 0 });
    try ui.Flags(&self.mChannels, "Channels", .{});
}

const Json = JsonUtils.JsonFields(LightComponent, .{
    .Kind = "mKind",
    .Color = "mColor",
    .Intensity = "mIntensity",
    .Range = "mRange",
    .Channels = "mChannels",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
