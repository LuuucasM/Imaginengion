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
/// The channels' names, kept per project in ProjectSettings/LightChannels.json (EngineContext.mLightChannels) and
/// renamed in the Light Channel Names panel
pub const ChannelNames = @import("../../Core/LayerNames.zig").LayerNames(CHANNEL_COUNT, "LightChannels");

/// A set of light channels as checkboxes, each named by its channel's name
pub fn ChannelFlags(ui: *Inspector.Builder, channels: *Channels, label: []const u8) !void {
    const names = ui.mEngineContext.mLightChannels.AllNames();
    try ui.Flags(channels, label, .{ .Names = &names });
}

/// What a light is, which says how it reaches a surface
pub const Kind = enum(u32) {
    /// the same from every way onto everything on its channels: what keeps the side facing away from every other
    /// light from going black
    Ambient,
    /// from far away, all one way, like the sun: the way the entity faces (its -z), wherever it is
    Directional,
    /// from the entity's place, out in every way, dimming with the square of the distance (in world units, in either
    /// layer), so a brighter one reaches further
    Point,
};

/// A light, placed and turned by the entity's transform, in the same layer as its scene: a game scene's lights light
/// the game layer, an overlay scene's the overlay. It lights only surfaces that are lit at all (SurfaceComponent
/// mLitAmount) and listen to one of its channels. No shadows yet
mKind: Kind = .Point,
//alpha unused
mColor: Vec4(f32) = .{ .x = 1, .y = 1, .z = 1, .w = 1 },
//how strong: the color is multiplied by it. A point light's is its brightness one world unit away
mIntensity: f32 = 1,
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
    try ui.Enum(Kind, &self.mKind, "Kind", .{});
    try ui.Color(&self.mColor, "Color", .{});
    try ui.Float(&self.mIntensity, "Intensity", .{ .Speed = 0.01, .Min = 0 });
    try ChannelFlags(ui, &self.mChannels, "Channels");
}

const Json = JsonUtils.JsonFields(LightComponent, .{
    .Kind = "mKind",
    .Color = "mColor",
    .Intensity = "mIntensity",
    .Channels = "mChannels",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
