const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const builtin = @import("builtin");
const AssetsList = @import("../AComponents.zig").AssetsList;
const Texture2D = @This();
const EngineContext = @import("../../Core/EngineContext.zig");
const Tracy = @import("../../Core/Tracy.zig");

const JsonUtils = @import("../../Serializer/JsonUtils.zig");

const MathTypes = @import("../../Math/MathTypes.zig");
const Vec4 = MathTypes.Vec4;
const Vec2 = MathTypes.Vec2;

/// How a surface reads its texture between texels. Carried to the marcher in SurfShadingData.Filter
pub const Filter = enum(u32) {
    /// blended across texels (bilinear): photos, painted art, anything not drawn texel by texel
    Smooth = 0,
    /// each texel a solid block at any size, only its last screen pixel blended into the next (SDFFunctions.PixelUV):
    /// pixel art
    Pixel = 1,
};

pub const TexOptions = struct {
    mTilingFactor: f32,
    mTextureUV0: Vec2(f32),
    mTextureUV1: Vec2(f32),
    //tints the texture. Its alpha below 1 makes the surface see-through; the texture's own see-through pixels are read
    //off it when it loads (Alpha)
    mColor: Vec4(f32),
    mFilter: Filter = .Smooth,

    pub const default: TexOptions = .{
        .mTilingFactor = 1.0,
        .mTextureUV0 = .{ .x = 0, .y = 0 },
        .mTextureUV1 = .{ .x = 1, .y = 1 },
        .mColor = .{ .x = 1.0, .y = 1.0, .z = 1.0, .w = 1.0 },
    };

    pub fn UIRender(self: *TexOptions, ui: *Inspector.Builder) !void {
        try ui.Color(&self.mColor, "Color", .{});
        try ui.Float(&self.mTilingFactor, "Tiling", .{ .Speed = 0.1 });
        try ui.Enum(Filter, &self.mFilter, "Filter", .{});
        //the part of the texture shown (mTextureUV0/1) is edited in the Edit UVs window (EditorPanels/UVEditorPanel.zig)
    }

    const Json = JsonUtils.JsonFields(TexOptions, .{
        .Color = "mColor",
        .TilingFactor = "mTilingFactor",
        .TextureUV0 = "mTextureUV0",
        .TextureUV1 = "mTextureUV1",
        .Filter = "mFilter",
    });
    pub const jsonStringify = Json.jsonStringify;
    pub const jsonParse = Json.jsonParse;
};

pub const TextureFormat = enum(u4) {
    None = 0,
    RGBA8,
    BGRA8,
    RGBA16F,
    RGBA32F,
    RG32F,
    RED_INTEGER,
    DEPTH32F,
    DEPTH24STENCIL8,
};

/// What a texture's alpha holds, read off its pixels once when it loads, so the renderer knows what a surface painted
/// with it lets through without ever reading the texture (Renderer2D.ShapeData.SeeThroughFlags)
pub const Alpha = struct {
    /// some pixels fully clear: holes, which a quad's hit test passes over (a cutout)
    HasHoles: bool = false,
    /// some pixels part see-through, neither clear nor solid: blended with what is behind them
    HasPartial: bool = false,

    /// Every pixel solid
    pub const solid: Alpha = .{};

    /// What the alpha of `rgba`, 4 bytes a pixel, holds
    pub fn Scan(rgba: []const u8) Alpha {
        const zone = Tracy.ZoneInit("Texture2D.Alpha.Scan", @src());
        defer zone.Deinit();

        //16 pixels at a time while they are all solid, the usual case and a big font atlas's: their color bytes are
        //set to 255 too, so the whole run is 255 only when every alpha is
        const RUN = 64;
        const color_bytes: @Vector(RUN, u8) = comptime blk: {
            var bytes: [RUN]u8 = undefined;
            for (&bytes, 0..) |*b, i| b.* = if (i % 4 == 3) 0 else 255;
            break :blk bytes;
        };
        var start: usize = 0;
        while (start + RUN <= rgba.len) : (start += RUN) {
            const run: @Vector(RUN, u8) = rgba[start..][0..RUN].*;
            if (@reduce(.And, run | color_bytes) != 255) break;
        }

        var alpha: Alpha = .{};
        var i: usize = start + 3;
        while (i < rgba.len) : (i += 4) {
            switch (rgba[i]) {
                0 => alpha.HasHoles = true,
                255 => {},
                else => alpha.HasPartial = true,
            }
            if (alpha.HasHoles and alpha.HasPartial) break;
        }
        return alpha;
    }
};

/// Gives every clear pixel (alpha 0) next to one that isn't the color of its neighbours that aren't, weighted by their
/// alpha, so a blended read at the edge of a texture's holes mixes in the edge's own color instead of whatever the clear
/// pixels hold, usually black: the dark fringe round a sprite. Alpha is left alone, so the holes stay where they are.
/// One pass is enough: a bilinear read only ever mixes a pixel with the ones right next to it. `rgba` is 4 bytes a
/// pixel, `width` by `height`. For a texture loaded from a file, not generated data, whose bytes mean something else
pub fn BleedAlpha(rgba: []u8, width: usize, height: usize) void {
    const zone = Tracy.ZoneInit("Texture2D.BleedAlpha", @src());
    defer zone.Deinit();
    std.debug.assert(rgba.len >= width * height * 4);

    for (0..height) |y| {
        for (0..width) |x| {
            const at = (y * width + x) * 4;
            if (rgba[at + 3] != 0) continue;

            var sum = [3]u32{ 0, 0, 0 };
            var weight: u32 = 0;
            const y_lo = if (y > 0) y - 1 else 0;
            const y_hi = @min(y + 1, height - 1);
            const x_lo = if (x > 0) x - 1 else 0;
            const x_hi = @min(x + 1, width - 1);
            for (y_lo..y_hi + 1) |ny| {
                for (x_lo..x_hi + 1) |nx| {
                    //clear neighbours, this one included, add nothing: their color is the one being replaced, or one this
                    //pass gave them, which only ever comes from pixels that aren't clear
                    const from = (ny * width + nx) * 4;
                    const alpha: u32 = rgba[from + 3];
                    if (alpha == 0) continue;
                    for (0..3) |c| sum[c] += @as(u32, rgba[from + c]) * alpha;
                    weight += alpha;
                }
            }
            if (weight == 0) continue;
            for (0..3) |c| rgba[at + c] = @intCast((sum[c] + weight / 2) / weight);
        }
    }
}

pub const GenDescriptor = struct {
    width: usize,
    height: usize,
    texture_format: TextureFormat,
    data: ?*anyopaque,
};

const Impl = switch (builtin.os.tag) {
    .windows => @import("Texture2Ds/SDLGPUTexture2D.zig"),
    else => @compileError("No texture backend for this OS"),
};

pub const Name: []const u8 = "Texture2D";

_Impl: Impl = .{},

pub fn Init(self: *Texture2D, engine_context: *EngineContext, abs_path: []const u8, rel_path: []const u8, asset_file: std.Io.File) !void {
    try self._Impl.Init(engine_context, abs_path, rel_path, asset_file);
}
pub fn InitGen(self: *Texture2D, engine_context: *EngineContext, descriptor: GenDescriptor) !void {
    try self._Impl.InitGen(engine_context, descriptor);
}
pub fn Deinit(self: *Texture2D, engine_context: *EngineContext, _: std.mem.Allocator) void {
    self._Impl.Deinit(engine_context);
}
pub fn GetWidth(self: Texture2D) usize {
    return self._Impl.GetWidth();
}
pub fn GetHeight(self: Texture2D) usize {
    return self._Impl.GetHeight();
}
/// What the texture's alpha holds (Alpha), read when it loaded
pub fn GetAlpha(self: Texture2D) Alpha {
    return self._Impl.GetAlpha();
}
pub fn GetTextureHandle(self: Texture2D) u32 {
    return self._Impl.GetTextureHandle();
}
pub fn GetTexture(self: Texture2D) *anyopaque {
    return self._Impl.GetTexture();
}
pub fn GetSampler(self: Texture2D) *anyopaque {
    return self._Impl.GetSampler();
}
pub fn UpdateDataPath(self: *Texture2D, path: []const u8) !void {
    try self._Impl.UpdateDataPath(path);
}
pub fn UpdateDataGen(self: *Texture2D, engine_context: *EngineContext, descriptor: GenDescriptor) !void {
    try self._Impl.UpdateDataGen(engine_context, descriptor);
}
