const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;
const Assets = @import("../AComponents.zig");
const Texture2D = Assets.Texture2D;
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const Material = @import("../../Physics/Material.zig");
const LightComponent = @import("LightComponent.zig");
const SurfaceComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "SurfaceComponent";

/// What it holds, and what as (AssetsUsed)
pub const UsedAssets = .{.{ "mTexture", @import("../AComponents.zig").Texture2D }};

/// How an entity looks: what its ShapeComponent or its TextComponent is painted with. What is drawn and clicked is
/// everything with a surface. One per entity, so a shape and a text that look different are two entities
mShouldRender: bool = true,
mTexture: AssetHandle = .uninit,
mTexOptions: Texture2D.TexOptions = .default,
mMaterial: Material.SurfaceRenderMat = .default,
//a solid band of mBorderColor this wide around the shape's edge, inside it and following its rounded corners, in the
//same units as the shape's size. 0 for none. Text has no edge for it and ignores it
mBorderWidth: f32 = 0,
mBorderColor: Vec4(f32) = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
//how much the lights (LightComponent) change its color: 0 not at all, it is its own color whatever lights there are
//(UI, the default), 1 all the way, black where no light it listens to reaches. Between, a mix of the two. Its border
//is lit the same
mLitAmount: f32 = 0,
//the light channels it listens to: only a light on one of them lights it
mLightChannels: LightComponent.Channels = LightComponent.DEFAULT_CHANNELS,

pub fn Deinit(self: *SurfaceComponent, _: *EngineContext, _: std.mem.Allocator) void {
    self.mTexture.ReleaseAsset();
}

pub fn Clone(self: *const SurfaceComponent, _: *EngineContext, _: std.mem.Allocator) !SurfaceComponent {
    var new_component = self.*;

    // the copy releases the texture itself, so it needs its own reference
    new_component.mTexture.RetainAsset();

    return new_component;
}

pub fn UIRender(self: *SurfaceComponent, ui: *Inspector.Builder) !void {
    try ui.Bool(&self.mShouldRender, "Should Render", .{});
    try ui.Float(&self.mBorderWidth, "Border Width", .{ .Speed = 0.01, .Min = 0 });
    try ui.Color(&self.mBorderColor, "Border Color", .{});
    try ui.Float(&self.mLitAmount, "Lit Amount", .{ .Speed = 0.01, .Min = 0, .Max = 1 });
    try LightComponent.ChannelFlags(ui, &self.mLightChannels, "Light Channels");
    try ui.Struct(&self.mMaterial, "Material");
    try ui.Asset(&self.mTexture, "Texture", &.{ ".png", ".jpg", ".jpeg" }, .{ .Thumbnail = true });
    try ui.Fields(&self.mTexOptions);
}

const Json = JsonUtils.JsonFields(SurfaceComponent, .{
    .ShouldRender = "mShouldRender",
    .Texture = "mTexture",
    .TexOptions = "mTexOptions",
    .Material = "mMaterial",
    .BorderWidth = "mBorderWidth",
    .BorderColor = "mBorderColor",
    .LitAmount = "mLitAmount",
    .LightChannels = "mLightChannels",
});
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;
