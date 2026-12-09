//! Where a texture is read in the texture atlas (TextureManager/AtlasTextures.zig): the atlas's half of the texture
//! accessor the marcher reads textures through. CPU only. Run with `zig build test-engine`.
const std = @import("std");

const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const AtlasHandle = @import("../../TextureManager/AtlasHandle.zig");
const AtlasTextures = @import("../../TextureManager/AtlasTextures.zig");

const eps: f32 = 0.00001;

/// The 0 to 1 spot along a side `size` texels long that is `texels` in from its first texel's center
fn TexelSpot(texels: f32, size: f32) f32 {
    return (texels + 0.5) / size;
}

test "Place is the texture's spot in its slot's layer, inside the slot's padding" {
    const handle = AtlasHandle.Make(3, 2, 1, 0);
    const size: f32 = @floatFromInt(AtlasHandle.ATLAS_SIZE);
    const corner = AtlasTextures.Place(handle, .{ .x = 0, .y = 0 }, 8, 4);
    try std.testing.expectEqual(3, corner.Texture);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(2 * AtlasHandle.CELL + AtlasHandle.PADDING)) / size, corner.U, eps);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(1 * AtlasHandle.CELL + AtlasHandle.PADDING)) / size, corner.V, eps);
    //the far corner is the texture's size further on
    const far = AtlasTextures.Place(handle, .{ .x = 1, .y = 1 }, 8, 4);
    try std.testing.expectApproxEqAbs(corner.U + 8 / size, far.U, eps);
    try std.testing.expectApproxEqAbs(corner.V + 4 / size, far.V, eps);
}

test "Locate keeps a read on the texture's own texels, off the padding round its slot" {
    const handle = AtlasHandle.Make(0, 0, 1, 1);
    const corner = AtlasTextures.Locate(handle, .{ .x = 0, .y = 1 }, 8, 4);
    const kept = AtlasTextures.Place(handle, .{ .x = TexelSpot(0, 8), .y = TexelSpot(3, 4) }, 8, 4);
    try std.testing.expectApproxEqAbs(kept.U, corner.U, eps);
    try std.testing.expectApproxEqAbs(kept.V, corner.V, eps);
    //inside the outer texels' centers nothing moves
    const middle = AtlasTextures.Locate(handle, .{ .x = 0.4, .y = 0.6 }, 8, 4);
    const plain = AtlasTextures.Place(handle, .{ .x = 0.4, .y = 0.6 }, 8, 4);
    try std.testing.expectApproxEqAbs(plain.U, middle.U, eps);
    try std.testing.expectApproxEqAbs(plain.V, middle.V, eps);
    try std.testing.expectEqual(plain.Texture, middle.Texture);
}
