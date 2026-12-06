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

pub const TexOptions = struct {
    mTilingFactor: f32,
    mTextureUV0: Vec2(f32),
    mTextureUV1: Vec2(f32),
    //tints the texture. Its alpha below 1 makes the surface see-through; the texture's own see-through pixels are read
    //off it when it loads (Alpha)
    mColor: Vec4(f32),

    pub const default: TexOptions = .{
        .mTilingFactor = 1.0,
        .mTextureUV0 = .{ .x = 0, .y = 0 },
        .mTextureUV1 = .{ .x = 1, .y = 1 },
        .mColor = .{ .x = 1.0, .y = 1.0, .z = 1.0, .w = 1.0 },
    };

    pub fn UIRender(self: *TexOptions, ui: *Inspector.Builder) !void {
        try ui.Color(&self.mColor, "Color", .{});
        try ui.Float(&self.mTilingFactor, "Tiling", .{ .Speed = 0.1 });
        //the part of the texture shown (mTextureUV0/1) is edited in the Edit UVs window (EditorPanels/UVEditorPanel.zig)
    }

    const Json = JsonUtils.JsonFields(TexOptions, .{
        .Color = "mColor",
        .TilingFactor = "mTilingFactor",
        .TextureUV0 = "mTextureUV0",
        .TextureUV1 = "mTextureUV1",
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

pub const GenDescriptor = struct {
    width: usize,
    height: usize,
    texture_format: TextureFormat,
    data: ?*anyopaque,
};

const Impl = switch (builtin.os.tag) {
    .windows => @import("Texture2Ds/SDLGPUTexture2D.zig"),
    else => @import("Texture2Ds/UnsupportedTexture2D.zig"),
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
