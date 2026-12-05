const std = @import("std");
const SDFShared = @import("SDFSharedData.zig");
const spirv = std.spirv;

const Vec2 = @import("IM").Vec2;
const Vec3 = @import("IM").Vec3;
const Vec4 = @import("IM").Vec4;
const CameraRay = @import("IM").CameraRay;

const RayMarcherFn = @import("IM").RayMarcher;

const CameraUBO = SDFShared.CameraUBO;
const ShapesSSBO = SDFShared.ShapesSSBO;
const ShapeSurfacesSSBO = SDFShared.ShapeSurfacesSSBO;
const BVHNodesSSBO = SDFShared.BVHNodesSSBO;
const MasksSSBO = SDFShared.MasksSSBO;
const ProgramInstrsSSBO = SDFShared.ProgramInstrsSSBO;
const ProgramPartsSSBO = SDFShared.ProgramPartsSSBO;
const SurfShadingSSBO = SDFShared.SurfShadingSSBO;
const MedShadingSSBO = SDFShared.MedShadingSSBO;
const OutTexture = SDFShared.OutTexture;
const TexturesArray = SDFShared.TexturesArray;

const imageRead = SDFShared.imageRead;

const PushConstants = @import("IM").PushConstants;
const background: Vec4(f32) = .FromArray(PushConstants.GAME_BACKGROUND);

const GameRayMarcher = RayMarcherFn(
    @TypeOf(&ShapesSSBO.ptr),
    @TypeOf(&ShapeSurfacesSSBO.ptr),
    @TypeOf(&BVHNodesSSBO.ptr),
    @TypeOf(&MasksSSBO.ptr),
    @TypeOf(&ProgramInstrsSSBO.ptr),
    @TypeOf(&ProgramPartsSSBO.ptr),
    @TypeOf(&SurfShadingSSBO.ptr),
    @TypeOf(&MedShadingSSBO.ptr),
    SDFShared.PassLights,
    @TypeOf(TexturesArray),
    .BVH,
    //this compile's variant (build_shaders.zig): the CPU runs the lean one for a pass with no merges and no marched
    //shapes, and the heatmap one while the editor shows the shader heatmap
    if (shader_variant.lean) .lean else if (shader_variant.heatmap) .heatmap else .full,
);

const shader_variant = @import("shader_variant");
const SDFKernels = @import("SDFKernels.zig");
const RayQueue = @import("IM").RayQueue;

/// A makes a ray per pixel; B, C and the overflow kernel run one thread per queued ray, hit or pixel (SDFKernels)
const group_size: std.lang.CallingConvention.SpirvKernelOptions = if (shader_variant.kernel == 'A')
    .{ .x = 8, .y = 8, .z = 1 }
else
    .{ .x = RayQueue.GROUP_SIZE, .y = 1, .z = 1 };

export fn main() callconv(.{ .spirv_kernel = group_size }) void {
    var marcher = NewMarcher();
    switch (shader_variant.kernel) {
        'B' => SDFKernels.FindNext(&marcher, Finished),
        'C' => SDFKernels.ColorNext(&marcher, Finished),
        'O' => SDFKernels.TraceOverflow(&marcher, RayFor, Finished),
        else => FirstSegment(&marcher),
    }
}

/// Kernel A, or the whole trace for the heatmap, which isn't split
fn FirstSegment(marcher: *GameRayMarcher) void {
    const global = spirv.global_invocation_id;
    if (@as(f32, @floatFromInt(global[0])) >= CameraUBO.mViewportWidth or @as(f32, @floatFromInt(global[1])) >= CameraUBO.mViewportHeight) return;

    //what the overlay pass drew here, which this goes under. The heatmap shows this layer's own cost everywhere instead
    const sample = Above(global[0], global[1]);
    if (sample.w >= 0.999) return;

    const ray = RayFor(global[0], global[1]);

    if (shader_variant.heatmap) {
        const march_color = marcher.Trace(ray, SDFShared.imageSampleExplicitLod, TexturesArray);
        //the heatmap draws how much work this pixel's ray did over a dimmed copy of the picture
        const picture = @import("IM").Over(sample, march_color);
        const final_color = @import("IM").HeatOver(@import("IM").HeatColor(marcher.mCounters.OfIndex(CameraUBO.mHeatMetric), CameraUBO.mHeatRedAt), picture);
        std.spirv.imageWrite(OutTexture, u32, .{ global[0], global[1] }, final_color.ToVector());
    } else {
        //a queued ray's pixel is written by the kernel that finishes it
        const march_color = SDFKernels.TraceFirst(marcher, ray, RayQueue.PackPixel(global[0], global[1])) orelse return;
        std.spirv.imageWrite(OutTexture, u32, .{ global[0], global[1] }, @import("IM").Over(sample, march_color).ToVector());
    }
}

/// What the overlay pass drew at the pixel, which this layer goes under. Without an overlay pass this render the texture
/// holds nothing of this frame, so there is nothing above
fn Above(x: u32, y: u32) Vec4(f32) {
    if (shader_variant.heatmap or CameraUBO.mFlags & PushConstants.FLAG_UNDER_OVERLAY == 0) return .{ .x = 0, .y = 0, .z = 0, .w = 0 };
    return .FromVector(imageRead(OutTexture, u32, .{ x, y }));
}

/// A queued ray's color, under the overlay, written to its pixel, which A left as the overlay drew it
fn Finished(pixel: u32, color: Vec4(f32)) void {
    const x = RayQueue.PixelX(pixel);
    const y = RayQueue.PixelY(pixel);
    std.spirv.imageWrite(OutTexture, u32, .{ x, y }, @import("IM").Over(Above(x, y), color).ToVector());
}

/// The camera's ray through the center of pixel (x, y)
fn RayFor(x: u32, y: u32) CameraRay.Ray {
    //CameraRay takes continuous pixel coordinates
    const pixel = Vec2(f32){ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 };
    const ray_params = CameraRay.RayParams{ .Scale = .FromVector(CameraUBO.mRayScale), .Offset = .FromVector(CameraUBO.mRayOffset) };
    return CameraRay.MakeRay(.{ .Position = .FromVector(CameraUBO.mPosition), .Rotation = .FromVector(CameraUBO.mRotation) }, ray_params, pixel);
}

/// The marcher over this pass's shapes, built in place
inline fn NewMarcher() GameRayMarcher {
    return GameRayMarcher{
        .mDefaultColor = background,
        .mShapes = &ShapesSSBO.ptr,
        .mShapeSurfaces = &ShapeSurfacesSSBO.ptr,
        .mShapesCount = CameraUBO.mShapesCount,
        .mDirectCount = CameraUBO.mDirectCount,
        .mBVHNodes = &BVHNodesSSBO.ptr,
        .mMasks = &MasksSSBO.ptr,
        .mInstrs = &ProgramInstrsSSBO.ptr,
        .mParts = &ProgramPartsSSBO.ptr,
        .mSurfShading = &SurfShadingSSBO.ptr,
        .mMedShading = &MedShadingSSBO.ptr,
        .mLights = .{},
        .mLightCount = CameraUBO.mLightCount,
        .mPerspectiveFar = CameraUBO.mPerspectiveFar,
        .mMediumScale = CameraUBO.mMediumScale,
        .mCameraPosition = .FromVector(CameraUBO.mPosition),
        .mPixelSpread = @abs(Vec2(f32).FromVector(CameraUBO.mRayScale).y),
    };
}
