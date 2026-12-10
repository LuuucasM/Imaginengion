const std = @import("std");
const MakeEngineLib = @import("MakeEngineLib.zig").MakeEngineLib;

/// Every shader is compiled once per variant (SDFRayMarcher.Features), each embedded under its own name: the plain one
/// does everything, the Lean one only direct shapes and their masks, for passes with no merges and no marched shapes,
/// and the Heatmap one everything, counted, for the editor's shader heatmap. The plain and Lean ones are also compiled as
/// each kernel of a split pass (RayQueue): A, the plain name, then FindNext (B) and ColorNext (C). The heatmap's pass
/// isn't split, so it's only an A. Name, lean, heatmap, kernel
const variants = .{
    .{ "", false, false, 'A' },
    .{ "Lean", true, false, 'A' },
    .{ "Heatmap", false, true, 'A' },
    .{ "FindNext", false, false, 'B' },
    .{ "LeanFindNext", true, false, 'B' },
    .{ "ColorNext", false, false, 'C' },
    .{ "LeanColorNext", true, false, 'C' },
    .{ "Overflow", false, false, 'O' },
    .{ "LeanOverflow", true, false, 'O' },
};

const shaders = .{
    .{ "SDFComputeGame", "src/Imaginengion/EngineAssets/shaders/SDFComputeGame.zig", "compute_game" },
    .{ "SDFComputeOverlay", "src/Imaginengion/EngineAssets/shaders/SDFComputeOverlay.zig", "compute_overlay" },
};

/// Small shaders compiled once each, with no variants: name, path, the step that builds only it
const single_shaders = .{
    //the editor's move handles, painted over the editor camera's image (Renderer/TransformHandles.zig)
    .{ "TransformHandles", "src/Imaginengion/EngineAssets/shaders/TransformHandles.zig", "transform_handles" },
};

/// `render_build_options` says the backend the shaders are built for: they read textures its way (SDFSharedData.Textures)
pub fn BuildShader(b: *std.Build, module: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, engine_module_eng: *std.Build.Module, render_build_options: *std.Build.Step.Options) void {
    const shaders_step = b.step("shaders", "Build all SPIR-V shaders");

    const base_module = b.createModule(.{
        .root_source_file = b.path("src/Imaginengion/EngineAssets/shaders/SDFSharedData.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "IM", .module = module },
        },
    });
    //the kernels take SDFSharedData.zig by its path too, so their own modules need the options as well
    const render_options_module = render_build_options.createModule();
    base_module.addImport("render_build_options", render_options_module);

    inline for (shaders) |s| {
        const single_step = b.step(s[2], "Build " ++ s[0] ++ " only");

        inline for (variants) |v| {
            const name = s[0] ++ v[0];

            //which variant this compile is, read by the shader's main as @import("shader_variant")
            const variant_options = b.addOptions();
            variant_options.addOption(bool, "lean", v[1]);
            variant_options.addOption(bool, "heatmap", v[2]);
            variant_options.addOption(u8, "kernel", v[3]);

            const obj = b.addExecutable(.{
                .name = name,
                .root_module = b.createModule(.{
                    .root_source_file = b.path(s[1]),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{
                        .{ .name = "SDFSharedData", .module = base_module },
                        .{ .name = "IM", .module = module },
                        .{ .name = "shader_variant", .module = variant_options.createModule() },
                        .{ .name = "render_build_options", .module = render_options_module },
                    },
                }),
                //release modes would otherwise pick LLVM, which has no Vulkan compute entry points (spirv_kernel)
                .use_llvm = false,
            });

            engine_module_eng.addAnonymousImport(name, .{ .root_source_file = obj.getEmittedBin() });

            const install = b.addInstallFile(
                obj.getEmittedBin(),
                "../src/Imaginengion/EngineAssets/shaders/" ++ name ++ ".spv",
            );
            shaders_step.dependOn(&install.step);
            single_step.dependOn(&install.step);
        }
    }

    inline for (single_shaders) |s| {
        const single_step = b.step(s[2], "Build " ++ s[0] ++ " only");
        const obj = b.addExecutable(.{
            .name = s[0],
            .root_module = b.createModule(.{
                .root_source_file = b.path(s[1]),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "SDFSharedData", .module = base_module },
                    .{ .name = "IM", .module = module },
                    .{ .name = "render_build_options", .module = render_options_module },
                },
            }),
            .use_llvm = false,
        });
        engine_module_eng.addAnonymousImport(s[0], .{ .root_source_file = obj.getEmittedBin() });
        const install = b.addInstallFile(obj.getEmittedBin(), "../src/Imaginengion/EngineAssets/shaders/" ++ s[0] ++ ".spv");
        shaders_step.dependOn(&install.step);
        single_step.dependOn(&install.step);
    }
}
