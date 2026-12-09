//! How a texture is found in the texture atlas: the Locate half of the atlas's texture accessor (SDFFunctions'
//! TextureCoord). Its coord is the UV in the atlas's texture array and the layer; the shaders' half reads the array
//! there (SDFSharedData.AtlasTextures). Built by the shaders too, so it needs only AtlasHandle and math.
const AtlasHandle = @import("AtlasHandle.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const SDFFunc = @import("../Math/SDFFunctions.zig");
const TextureCoord = SDFFunc.TextureCoord;

/// Where a texture's `local_uv` (0 to 1 across the texture) is read in the atlas. Kept to the centers of the
/// texture's outermost texels first, so a blended read at its edge never takes in the padding round its slot, which
/// nothing writes and a slot used before may still hold another texture's pixels in
pub fn Locate(texture_handle: u32, local_uv: Vec2(f32), tex_width: u32, tex_height: u32) TextureCoord {
    const inside = Vec2(f32){
        .x = SDFFunc.InsideTexels(local_uv.x, @floatFromInt(tex_width)),
        .y = SDFFunc.InsideTexels(local_uv.y, @floatFromInt(tex_height)),
    };
    return Place(texture_handle, inside, tex_width, tex_height);
}

/// Where in the atlas's texture array a texture's `local_uv` is, as it is: the UV in its layer, and the layer
pub fn Place(texture_handle: u32, local_uv: Vec2(f32), tex_width: u32, tex_height: u32) TextureCoord {
    const atlas_size: f32 = @floatFromInt(AtlasHandle.ATLAS_SIZE);
    const offset_u = @as(f32, @floatFromInt(AtlasHandle.PixelX(texture_handle))) / atlas_size;
    const offset_v = @as(f32, @floatFromInt(AtlasHandle.PixelY(texture_handle))) / atlas_size;

    const scale_x: f32 = @as(f32, @floatFromInt(tex_width)) / atlas_size;
    const scale_y: f32 = @as(f32, @floatFromInt(tex_height)) / atlas_size;

    return .{
        .U = offset_u + local_uv.x * scale_x,
        .V = offset_v + local_uv.y * scale_y,
        .Texture = AtlasHandle.Layer(texture_handle),
    };
}
