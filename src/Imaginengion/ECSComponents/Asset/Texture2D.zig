const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const builtin = @import("builtin");
const AssetsList = @import("../AComponents.zig").AssetsList;
const Texture2D = @This();
const EngineContext = @import("../../Core/EngineContext.zig");
const Tracy = @import("../../Core/Tracy.zig");
const GPUCounts = @import("../../Core/GPUCounts.zig");
const LoadJob = @import("../../ECSManagers/LoadJob.zig");
const stb = @import("../../Core/CImports.zig").stb;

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

pub const Name: []const u8 = "Texture2D";

mWidth: usize = 0,
mHeight: usize = 0,
/// what the shaders find it by (Backend.TextureId), handed out by the renderer when its pixels went to the GPU
mTextureId: u32 = 0,
/// what its alpha holds (Alpha), read when it loaded
mAlpha: Alpha = .solid,

/// whether it is with the renderer, under mTextureId
mRegistered: bool = false,
/// its pixels, RGBA8, once they are read and until the renderer has them (Prepare to Finish)
mPixels: ?[*]u8 = null,

pub const StaysInUse = true;

/// Reads the image (any format stb reads), on any thread
pub fn Prepare(self: *Texture2D, load: *const LoadJob.Context) !void {
    try self.Decode(try load.ReadFile(), load.RelPath);
}

/// Hands its pixels to the renderer. A loaded texture is shared by every world: the engine's
pub fn Finish(self: *Texture2D, engine_context: *EngineContext, _: *const LoadJob.Context) !void {
    const zone = Tracy.ZoneInit("Texture2D::Finish", @src());
    defer zone.Deinit();
    defer self.FreePixels();
    try self.Register(engine_context, self.mPixels, self.mWidth, self.mHeight);
}

/// Its pixels out of an image file's `contents`, and what their alpha holds. Finish takes it from there
pub fn Decode(self: *Texture2D, contents: []const u8, rel_path: []const u8) !void {
    const zone = Tracy.ZoneInit("Texture2D::Decode", @src());
    defer zone.Deinit();
    zone.Text(rel_path);

    var width: c_int = 0;
    var height: c_int = 0;
    var channels: c_int = 0;
    //only for this thread: others can be reading images too
    stb.stbi_set_flip_vertically_on_load_thread(1);
    const data = stb.stbi_load_from_memory(contents.ptr, @intCast(contents.len), &width, &height, &channels, 4);
    if (data == null) {
        std.log.err("stbi_load_from_memory unable to correctly load the data for file {s}!", .{rel_path});
        return error.AssetInitFailed;
    }
    self.mPixels = data;
    self.mWidth = @intCast(width);
    self.mHeight = @intCast(height);
    self.mAlpha = ReadPixels(data, self.mWidth, self.mHeight);
    std.log.debug("Loaded file: {s} that is width: {d} height: {d}", .{ rel_path, width, height });
}

fn FreePixels(self: *Texture2D) void {
    if (self.mPixels) |pixels| stb.stbi_image_free(pixels);
    self.mPixels = null;
}

/// A texture made from `descriptor`'s pixels rather than loaded, the engine's
pub fn InitGen(self: *Texture2D, engine_context: *EngineContext, descriptor: GenDescriptor) !void {
    const zone = Tracy.ZoneInit("Texture2D::InitGen", @src());
    defer zone.Deinit();

    self.mAlpha = GenAlpha(descriptor);
    try self.Register(engine_context, descriptor.data, descriptor.width, descriptor.height);
}

pub fn Deinit(self: *Texture2D, engine_context: *EngineContext, _: std.mem.Allocator) void {
    self.FreePixels();
    if (self.mRegistered) engine_context.mRenderer.mBackend.UnregisterTexture(engine_context, self.mTextureId);
    self.mRegistered = false;
    self.mTextureId = 0;
}

pub fn GetWidth(self: Texture2D) usize {
    return self.mWidth;
}

pub fn GetHeight(self: Texture2D) usize {
    return self.mHeight;
}

/// What the texture's alpha holds (Alpha), read when it loaded
pub fn GetAlpha(self: Texture2D) Alpha {
    return self.mAlpha;
}

pub fn GetTextureHandle(self: Texture2D) u32 {
    return self.mTextureId;
}

/// Hands `width` by `height` RGBA8 pixels to the renderer (Backend.RegisterTexture) for the engine
fn Register(self: *Texture2D, engine_context: *EngineContext, pixels: ?*const anyopaque, width: usize, height: usize) !void {
    self.mTextureId = try engine_context.mRenderer.mBackend.RegisterTexture(engine_context, pixels, width, height, GPUCounts.ENGINE);
    self.mRegistered = true;
    self.mWidth = width;
    self.mHeight = height;
}

/// A made texture's alpha: read off its pixels when they are 8 bit RGBA, solid when there are none to read
fn GenAlpha(descriptor: GenDescriptor) Alpha {
    const pixels = descriptor.data orelse return .solid;
    if (descriptor.texture_format != .RGBA8) return .solid;
    return Alpha.Scan(@as([*]const u8, @ptrCast(pixels))[0 .. descriptor.width * descriptor.height * 4]);
}

/// What a texture loaded from a file holds in its alpha (Alpha.Scan), and where it has holes its clear pixels given
/// their neighbours' color (BleedAlpha) before it goes to the GPU. A font's MSDF atlas loads through here too: it is
/// written with 3 channels (TextAsset, -type msdf), so stb gives it alpha 255 and it is never bled. An atlas with a 4th
/// channel (mtsdf) would need keeping out, since bleeding would change its distances
fn ReadPixels(data: [*c]u8, width: usize, height: usize) Alpha {
    const pixels = data[0 .. width * height * 4];
    const alpha = Alpha.Scan(pixels);
    if (alpha.HasHoles) BleedAlpha(pixels, width, height);
    return alpha;
}
