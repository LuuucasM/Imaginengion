const std = @import("std");
const builtin = @import("builtin");
const PushConstants = @import("IM").PushConstants;
const ShapeData = @import("IM").ShapeData;
const ShapeSurface = @import("IM").ShapeSurface;
const MaskData = @import("IM").MaskData;
const ProgramInstr = @import("IM").ProgramInstr;
const ProgramPart = @import("IM").ProgramPart;
const BVHNode = @import("IM").BVHNode;
const SurfShadingData = @import("IM").SurfShadingData;
const MedShadingData = @import("IM").MedShadingData;
const LightsUniform = @import("IM").LightsUniform;
const LightData = @import("IM").LightData;
const RayQueue = @import("IM").RayQueue;
const Vec2 = @import("IM").Vec2;
const Vec3 = @import("IM").Vec3;
const Vec4 = @import("IM").Vec4;
const Quat = @import("IM").Quat;
const TextureCoord = @import("IM").TextureCoord;
const Atlas = @import("IM").AtlasTextures;
const Bindless = @import("IM").BindlessTextures;

pub const Image2DArray = @SpirvType(
    .{ .image = .{
        .usage = .{ .sampled = f32 },
        .format = .rgba8unorm,
        .dim = .@"2d",
        .depth = .unknown,
        .access = .unknown,
        .arrayed = true,
        .multisampled = false,
    } },
);

//std.lang.Type.Spirv

pub const Image2D = @SpirvType(
    .{ .image = .{
        .usage = .{ .storage = f32 },
        .dim = .@"2d",
        .format = .rgba8unorm,
        .depth = .unknown,
        .access = .unknown,
        .arrayed = false,
        .multisampled = false,
    } },
);

pub const Sampler2DArray = @SpirvType(.{ .sampled_image = Image2DArray });

/// One texture of the bindless table (BindlessTextures), read with its sampler
pub const SampledImage2D = @SpirvType(
    .{ .image = .{
        .usage = .{ .sampled = f32 },
        .format = .rgba8unorm,
        .dim = .@"2d",
        .depth = .unknown,
        .access = .unknown,
        .arrayed = false,
        .multisampled = false,
    } },
);
pub const Sampler2D = @SpirvType(.{ .sampled_image = SampledImage2D });
const TextureTableArray = @SpirvType(.{ .runtime_array = Sampler2D });

const ShapesArray = @SpirvType(.{ .runtime_array = ShapeData });
pub const ShapesBuf = extern struct { ptr: ShapesArray };

const ShapeSurfacesArray = @SpirvType(.{ .runtime_array = ShapeSurface });
pub const ShapeSurfacesBuf = extern struct { ptr: ShapeSurfacesArray };

const MasksArray = @SpirvType(.{ .runtime_array = MaskData });
pub const MasksBuf = extern struct { ptr: MasksArray };

const ProgramInstrsArray = @SpirvType(.{ .runtime_array = ProgramInstr });
pub const ProgramInstrsBuf = extern struct { ptr: ProgramInstrsArray };

const ProgramPartsArray = @SpirvType(.{ .runtime_array = ProgramPart });
pub const ProgramPartsBuf = extern struct { ptr: ProgramPartsArray };

const BVHNodesArray = @SpirvType(.{ .runtime_array = BVHNode });
pub const BVHNodesBuf = extern struct { ptr: BVHNodesArray };

const SurfShadingArray = @SpirvType(.{ .runtime_array = SurfShadingData });
pub const SurfShadingBuf = extern struct { ptr: SurfShadingArray };

const MedShadingArray = @SpirvType(.{ .runtime_array = MedShadingData });
pub const MedShadingBuf = extern struct { ptr: MedShadingArray };

/// The texture atlas's array, for a backend with an atlas (TextureManager/AtlasSlots.zig): read only through
/// AtlasTextures, so a shader built for the bindless table doesn't have it
pub const TexturesArray = @extern(*addrspace(.constant) Sampler2DArray, .{ .name = "Textures", .decoration = .{ .descriptor = .{ .set = 0, .binding = 0 } } });
/// The Vulkan backend's bindless texture table (VulkanTextures): every texture and shown render target, by its id. A set
/// of its own after the other three (read-only, read-write, uniforms)
pub const TextureTable = @extern(*addrspace(.constant) TextureTableArray, .{ .name = "TextureTable", .decoration = .{ .descriptor = .{ .set = 3, .binding = 0 } } });

pub const SurfShadingSSBO = @extern(*addrspace(.storage_buffer) SurfShadingBuf, .{ .name = "SurfShadingSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 1 } } });
pub const MedShadingSSBO = @extern(*addrspace(.storage_buffer) MedShadingBuf, .{ .name = "MedShadingSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 2 } } });
pub const ShapesSSBO = @extern(*addrspace(.storage_buffer) ShapesBuf, .{ .name = "ShapesSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 3 } } });
pub const ShapeSurfacesSSBO = @extern(*addrspace(.storage_buffer) ShapeSurfacesBuf, .{ .name = "ShapeSurfacesSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 4 } } });
//the masks shapes are cut by (SDFProgram.MaskData), and the programs (SDFProgram) of the masks' shapes
pub const MasksSSBO = @extern(*addrspace(.storage_buffer) MasksBuf, .{ .name = "MasksSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 5 } } });
//the direct shapes' BVH (Core/BVH.zig), depth first
pub const BVHNodesSSBO = @extern(*addrspace(.storage_buffer) BVHNodesBuf, .{ .name = "BVHNodesSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 6 } } });
pub const ProgramInstrsSSBO = @extern(*addrspace(.storage_buffer) ProgramInstrsBuf, .{ .name = "ProgramInstrsSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 7 } } });
pub const ProgramPartsSSBO = @extern(*addrspace(.storage_buffer) ProgramPartsBuf, .{ .name = "ProgramPartsSSBO", .decoration = .{ .descriptor = .{ .set = 0, .binding = 8 } } });

pub const OutTexture = @extern(*addrspace(.constant) Image2D, .{ .name = "OutTexture", .decoration = .{ .descriptor = .{ .set = 1, .binding = 0 } } });

//the kernels' queue (RayQueue): the queued rays at the places A gave them, the places of the rays queued for the next
//B, the places of the rays the last B found a hit for, and every list's counter, which the CPU dispatches B and C from
const QueueEntriesArray = @SpirvType(.{ .runtime_array = RayQueue.Entry });
pub const QueueEntriesBuf = extern struct { ptr: QueueEntriesArray };
const PlacesArray = @SpirvType(.{ .runtime_array = u32 });
pub const PlacesBuf = extern struct { ptr: PlacesArray };
const CountersArray = @SpirvType(.{ .runtime_array = RayQueue.Counter });
pub const CountersBuf = extern struct { ptr: CountersArray };

pub const QueueEntriesSSBO = @extern(*addrspace(.storage_buffer) QueueEntriesBuf, .{ .name = "QueueEntriesSSBO", .decoration = .{ .descriptor = .{ .set = 1, .binding = 1 } } });
pub const QueuedSSBO = @extern(*addrspace(.storage_buffer) PlacesBuf, .{ .name = "QueuedSSBO", .decoration = .{ .descriptor = .{ .set = 1, .binding = 2 } } });
pub const HitsSSBO = @extern(*addrspace(.storage_buffer) PlacesBuf, .{ .name = "HitsSSBO", .decoration = .{ .descriptor = .{ .set = 1, .binding = 3 } } });
pub const CountersSSBO = @extern(*addrspace(.storage_buffer) CountersBuf, .{ .name = "CountersSSBO", .decoration = .{ .descriptor = .{ .set = 1, .binding = 4 } } });
/// the pixels A had no room to queue (RayQueue.OverflowCounter), as RayQueue.PackPixel packs them
pub const OverflowSSBO = @extern(*addrspace(.storage_buffer) PlacesBuf, .{ .name = "OverflowSSBO", .decoration = .{ .descriptor = .{ .set = 1, .binding = 5 } } });

pub const CameraUBO = @extern(*addrspace(.uniform) PushConstants, .{ .name = "CameraUBO", .decoration = .{ .descriptor = .{ .set = 2, .binding = 0 } } });
/// which counters this dispatch reads and adds to
pub const ListsUBO = @extern(*addrspace(.uniform) RayQueue.Lists, .{ .name = "ListsUBO", .decoration = .{ .descriptor = .{ .set = 2, .binding = 1 } } });
/// the pass's lights, the first CameraUBO.mLightCount of them
pub const LightsUBO = @extern(*addrspace(.uniform) LightsUniform, .{ .name = "LightsUBO", .decoration = .{ .descriptor = .{ .set = 2, .binding = 2 } } });

/// Where the marcher reads the pass's lights from (RayMarcher mLights): the uniform itself each time, since a pointer
/// to a uniform can't be kept in a variable the way a storage buffer's can
pub const PassLights = extern struct {
    pub fn Get(_: PassLights, index: u32) LightData {
        return LightsUBO.Lights[index];
    }
};

/// The texture atlas's texture accessor (SDFFunctions.TextureCoord), for a backend with an atlas: Locate finds a
/// texture's spot in the atlas (TextureManager/AtlasTextures.zig), Sample reads the atlas's texture array there. Holds
/// nothing, reading the bound texture array instead, like PassLights. No backend has an atlas now (Textures)
pub const AtlasTextures = extern struct {
    pub fn Locate(_: AtlasTextures, texture: u32, local_uv: Vec2(f32), width: u32, height: u32) TextureCoord {
        return Atlas.Locate(texture, local_uv, width, height);
    }

    pub fn Sample(_: AtlasTextures, coord: TextureCoord) Vec4(f32) {
        return .FromVector(imageSampleExplicitLod(TexturesArray, .{ coord.U, coord.V, @floatFromInt(coord.Texture) }, 0.0));
    }
};

/// The bindless texture table's texture accessor (SDFFunctions.TextureCoord) the marcher is handed, on the Vulkan
/// backend: Locate keeps the texture's own UV and its id (TextureManager/BindlessTextures.zig), Sample reads the table at
/// that id. Holds nothing, reading the bound table instead, like AtlasTextures
pub const BindlessTextures = extern struct {
    pub fn Locate(_: BindlessTextures, texture: u32, local_uv: Vec2(f32), width: u32, height: u32) TextureCoord {
        return Bindless.Locate(texture, local_uv, width, height);
    }

    pub fn Sample(_: BindlessTextures, coord: TextureCoord) Vec4(f32) {
        return .FromVector(SampleTable(coord.Texture, .{ coord.U, coord.V }));
    }
};

/// The texture accessor the kernels read textures through: the Vulkan backend's bindless table. A backend with an atlas
/// instead (TextureManager/AtlasSlots.zig) would have the shaders built for it a second time with AtlasTextures here
pub const Textures = BindlessTextures;

/// Texture `id` of the table at `uv`, its top level. Neighbouring pixels may read different textures, so the id, the
/// table entry it picks and the texture loaded from it are all marked NonUniform, as Vulkan asks of an index that
/// differs across a group of threads. Inline SPIR-V for the marks, like std.spirv.specConst
fn SampleTable(id: u32, uv: @Vector(2, f32)) @Vector(4, f32) {
    return asm volatile (
        \\%nu_id   = OpCopyObject %u32 %id
        \\           OpDecorate %nu_id NonUniform
        \\%ptr     = OpAccessChain %ptr_ty %table %nu_id
        \\           OpDecorate %ptr NonUniform
        \\%texture = OpLoad %SampledImage %ptr
        \\           OpDecorate %texture NonUniform
        \\%ret     = OpImageSampleExplicitLod %Result %texture %uv Lod %lod
        : [ret] "" (-> @Vector(4, f32)),
        : [u32] "t" (u32),
          [id] "" (id),
          [ptr_ty] "t" (*addrspace(.constant) Sampler2D),
          [table] "" (TextureTable),
          [SampledImage] "t" (Sampler2D),
          [Result] "t" (@Vector(4, f32)),
          [uv] "" (uv),
          [lod] "" (@as(f32, 0.0)),
    );
}

/// Adds `value` to the u32 at `ptr` in a storage buffer, as one step no other thread's add can come between, and gives
/// back what it held before
pub fn atomicAdd(ptr: *addrspace(.storage_buffer) u32, value: u32) u32 {
    return asm volatile (
        \\%ret = OpAtomicIAdd %U32 %ptr %scope %semantics %value
        : [ret] "" (-> u32),
        : [U32] "t" (u32),
          [ptr] "" (ptr),
          [scope] "" (@as(u32, @backingInt(std.spirv.Scope.device))),
          [semantics] "" (@as(u32, @bitCast(std.spirv.MemorySemantics.none))),
          [value] "" (value),
    );
}

/// Read a texel from an image without a sampler.
/// The type of `image` must be a pointer to a SPIR-V image.
pub fn imageRead(
    image: anytype,
    T: type,
    coordinate: ImageCoordinate(std.meta.Child(@TypeOf(image)), T),
) @Vector(4, ImageSampledType(std.meta.Child(@TypeOf(image)))) {
    switch (T) {
        u32, i32 => {},
        f32 => if (builtin.target.os.tag != .opencl) {
            @compileError("Floating point image coordinates only supported by OpenCL");
        },
        else => @compileError("Expected one of u32, i32 and f32 types. Found '" ++ @typeName(T) ++ "'"),
    }
    const Image = switch (@typeInfo(@TypeOf(image))) {
        .pointer => |pointer| pointer.child,
        else => @compileError("Expected a pointer to SPIR-V image type, found '" ++ @typeName(@TypeOf(image)) ++ "'"),
    };
    const image_info = switch (@typeInfo(Image)) {
        .spirv => |spirv| switch (spirv) {
            .image => |info| info,
            else => @compileError("Expected SPIR-V image type, found '" ++ @typeName(Image) ++ "'"),
        },
        else => @compileError("Expected SPIR-V image type, found '" ++ @typeName(Image) ++ "'"),
    };
    switch (image_info.usage) {
        .unknown, .storage => {},
        else => @compileError("SPIR-V image must have unknown or storage usage"),
    }
    const Result = @Vector(4, ImageSampledType(Image));
    return asm volatile (
        \\%loaded_image = OpLoad %Image %image
        \\%ret           = OpImageRead %Result %loaded_image %coordinate
        : [ret] "" (-> Result),
        : [Image] "t" (Image),
          [image] "" (image),
          [Result] "t" (Result),
          [coordinate] "" (coordinate),
    );
}

/// The type of `sampled_image` must be a pointer to a SPIR-V sampled image.
pub fn imageSampleExplicitLod(
    sampled_image: anytype,
    coordinate: ImageCoordinate(std.meta.Child(@TypeOf(sampled_image)), f32),
    lod: f32,
) @Vector(4, ImageSampledType(std.meta.Child(@TypeOf(sampled_image)))) {
    const SampledImage = switch (@typeInfo(@TypeOf(sampled_image))) {
        .pointer => |pointer| pointer.child,
        else => @compileError("Expected a pointer to SPIR-V sampled image type, found '" ++ @typeName(@TypeOf(sampled_image)) ++ "'"),
    };
    const Result = @Vector(4, ImageSampledType(SampledImage));

    const image_info = switch (@typeInfo(SampledImage)) {
        .spirv => |spirv| switch (spirv) {
            .sampled_image => |sampled_image_info| @typeInfo(sampled_image_info).spirv.image,
            else => @compileError("Expected SPIR-V sampled image type, found '" ++ @typeName(SampledImage) ++ "'"),
        },
        else => @compileError("Expected SPIR-V sampled image type, found '" ++ @typeName(SampledImage) ++ "'"),
    };

    if (image_info.multisampled)
        @compileError("Can not explicitly sample a sampled image that was multisampled");

    // TOOD: If buffer dim is added, throw a compile error if the dimension is a buffer.

    return asm volatile (
        \\%loaded_sampler = OpLoad %SampledImage %sampled_image
        \\%ret            = OpImageSampleExplicitLod %Result %loaded_sampler %coordinate Lod %lod
        : [ret] "" (-> Result),
        : [SampledImage] "t" (SampledImage),
          [sampled_image] "" (sampled_image),
          [Result] "t" (Result),
          [coordinate] "" (coordinate),
          [lod] "" (lod),
    );
}

fn ImageCoordinate(Image: type, Element: type) type {
    const image_info = switch (@typeInfo(Image)) {
        .spirv => |spirv| switch (spirv) {
            .sampled_image => |sampled_image| @typeInfo(sampled_image).spirv.image,
            .image => |image| image,
            else => @compileError("Expected SPIR-V image or sampled image type, found '" ++ @typeName(Image) ++ "'"),
        },
        else => @compileError("Expected SPIR-V image or sampled image type, found '" ++ @typeName(Image) ++ "'"),
    };
    const dim = switch (image_info.dim) {
        .@"1d" => 1 + @as(u8, @intFromBool(image_info.arrayed)),
        .@"2d" => 2 + @as(u8, @intFromBool(image_info.arrayed)),
        .@"3d", .cube => 3 + @as(u8, @intFromBool(image_info.arrayed)),
    };
    if (dim == 1) return Element else return @Vector(dim, Element);
}

/// The type of the components that result from sampling or reading from the given SPIR-V image or sampled image type.
fn ImageSampledType(Image: type) type {
    const image_info = switch (@typeInfo(Image)) {
        .spirv => |spirv| switch (spirv) {
            .sampled_image => |sampled_image| @typeInfo(sampled_image).spirv.image,
            .image => |image| image,
            else => @compileError("Expected SPIR-V image or sampled image type, found '" ++ @typeName(Image) ++ "'"),
        },
        else => @compileError("Expected SPIR-V image or sampled image type, found '" ++ @typeName(Image) ++ "'"),
    };
    return switch (image_info.usage) {
        inline else => |usage| usage,
    };
}
