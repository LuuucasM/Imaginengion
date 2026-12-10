//! How a texture is found in the bindless texture table (the Vulkan backend's VulkanTextures): the Locate half of the
//! table's texture accessor (SDFFunctions' TextureCoord). Its coord is the texture's own UV and its id, its place in the
//! table; the shaders' half samples that place (SDFSharedData.BindlessTextures). Nothing keeps the read inside the outer
//! texels the way the atlas does: the table's sampler clamps to the edge, so a blended read at a texture's edge only
//! takes in the edge texels, and no other texture is next to it. Built by the shaders too, so it needs only math.
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const TextureCoord = @import("../Math/SDFFunctions.zig").TextureCoord;

/// Where texture `texture`'s `local_uv` (0 to 1 across it) is read: there, in its own image. Its size doesn't matter
pub fn Locate(texture: u32, local_uv: Vec2(f32), _: u32, _: u32) TextureCoord {
    return .{ .U = local_uv.x, .V = local_uv.y, .Texture = texture };
}
