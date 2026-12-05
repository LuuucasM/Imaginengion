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

const PushConstants = @import("IM").PushConstants;
//kept a constant rather than picked per pass: a ray that hits nothing ends on nothing, so the shader compiler folds that
//case away for every pixel. The game's background goes under at the end instead (FLAG_GAME_BACKGROUND)
const background: Vec4(f32) = .FromArray(PushConstants.OVERLAY_BACKGROUND);

const OverlayRayMarcher = RayMarcherFn(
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
fn FirstSegment(marcher: *OverlayRayMarcher) void {
    const global = spirv.global_invocation_id;
    if (@as(f32, @floatFromInt(global[0])) >= CameraUBO.mViewportWidth or @as(f32, @floatFromInt(global[1])) >= CameraUBO.mViewportHeight) return;

    const ray = RayFor(global[0], global[1]);

    if (shader_variant.heatmap) {
        const overlay_color = marcher.Trace(ray, SDFShared.imageSampleExplicitLod, TexturesArray);
        //the heatmap draws how much work this pixel's ray did over a dimmed copy of the picture
        const final_color = @import("IM").HeatOver(@import("IM").HeatColor(marcher.mCounters.OfIndex(CameraUBO.mHeatMetric), CameraUBO.mHeatRedAt), Picture(overlay_color));
        std.spirv.imageWrite(OutTexture, u32, .{ global[0], global[1] }, final_color.ToVector());
    } else {
        //a queued ray's pixel is written by the kernel that finishes it
        const overlay_color = SDFKernels.TraceFirst(marcher, ray, RayQueue.PackPixel(global[0], global[1])) orelse return;
        std.spirv.imageWrite(OutTexture, u32, .{ global[0], global[1] }, Picture(overlay_color).ToVector());
    }
}

/// The pixel's picture from the overlay's color: when the game layer has nothing in it this render its pass is
/// skipped, and its background goes under here instead
fn Picture(overlay_color: Vec4(f32)) Vec4(f32) {
    if (CameraUBO.mFlags & PushConstants.FLAG_GAME_BACKGROUND == 0) return overlay_color;
    return @import("IM").Over(overlay_color, .FromArray(PushConstants.GAME_BACKGROUND));
}

/// A queued ray's color, written to its pixel
fn Finished(pixel: u32, color: Vec4(f32)) void {
    std.spirv.imageWrite(OutTexture, u32, .{ RayQueue.PixelX(pixel), RayQueue.PixelY(pixel) }, Picture(color).ToVector());
}

/// The camera's ray through the center of pixel (x, y)
fn RayFor(x: u32, y: u32) CameraRay.Ray {
    //CameraRay takes continuous pixel coordinates
    const pixel = Vec2(f32){ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 };
    const ray_params = CameraRay.RayParams{ .Scale = .FromVector(CameraUBO.mRayScale), .Offset = .FromVector(CameraUBO.mRayOffset) };
    return CameraRay.MakeRay(.{ .Position = .FromVector(CameraUBO.mPosition), .Rotation = .FromVector(CameraUBO.mRotation) }, ray_params, pixel);
}

/// The marcher over this pass's shapes, built in place
inline fn NewMarcher() OverlayRayMarcher {
    return OverlayRayMarcher{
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
