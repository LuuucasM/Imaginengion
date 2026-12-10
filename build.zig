const std = @import("std");
const builtin = @import("builtin");
const MakeEngineLib = @import("MakeEngineLib.zig").MakeEngineLib;
const build_shaders = @import("build_shaders.zig");
const build_script = @import("build_script.zig");

/// For a game project's build.zig, which has the engine as a dependency
pub const ProjectBuild = build_script.ProjectBuild;

/// Which renderer backend an engine build holds (src/Imaginengion/Renderer/Backend.zig switches on it). The target's
/// (DefaultRenderBackend) unless -Drender-backend says otherwise
pub const RenderBackend = enum {
    /// SDL's GPU API (Renderer/backends/sdlgpu/)
    sdlgpu,
    /// Vulkan itself (Renderer/backends/vulkan/), being built (.claude/notes/vulkan-backend-plan.md): it draws
    /// everything SDL_GPU's does, and becomes Windows' backend once it is checked
    vulkan,
};

/// The backend a target gets when no -Drender-backend is given: null for a target with no backend yet
pub fn DefaultRenderBackend(os: std.Target.Os.Tag) ?RenderBackend {
    return switch (os) {
        .windows => .sdlgpu,
        else => null,
    };
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    //the renderer backend this build holds: decided here from the target, before anything is built for it, so engine
    //code never picks one by OS
    const render_backend = b.option(RenderBackend, "render-backend", "Which renderer backend the engine holds (default: the target's)") orelse
        DefaultRenderBackend(target.result.os.tag) orelse
        std.process.fatal("no renderer backend for {s} yet: pass -Drender-backend=<backend>", .{@tagName(target.result.os.tag)});

    const spirv_target = b.resolveTargetQuery(.{
        .cpu_arch = .spirv32,
        .os_tag = .vulkan,
        .cpu_model = .{ .explicit = &std.Target.spirv.cpu.vulkan_v1_2 },
        //the Vulkan backend's shaders read the bindless texture table. Only theirs: a shader built with these features
        //declares them whether it uses them or not, and the device then has to have them turned on
        .cpu_features_add = switch (render_backend) {
            .sdlgpu => std.Target.spirv.featureSet(&.{.variable_pointers}),
            .vulkan => std.Target.spirv.featureSet(&.{
                .variable_pointers,
                .runtime_descriptor_array,
                .shader_non_uniform,
                .sampled_image_array_non_uniform_indexing,
            }),
        },
    });

    //==============================ENGINE MODULE===========================================================
    const engine_module_eng = MakeEngineLib(b, target, optimize, .Full);
    const engine_module_script = MakeEngineLib(b, target, optimize, .Script);
    //shaders follow the build: debug for a debug build, fast for any release one. The driver compiles both to the same
    //GPU code (traced 2026-11-22), fast just makes the .spv and the exe smaller
    const shader_optimize = b.option(std.builtin.OptimizeMode, "shader-optimize", "optimize mode for the SPIR-V shaders (default: debug for debug builds, fast otherwise)") orelse
        @as(std.builtin.OptimizeMode, if (optimize == .debug) .debug else .fast);
    const engine_module_shader = MakeEngineLib(b, spirv_target, shader_optimize, .Shader);
    //=================================END ENGINE MODULE============================================================

    //==================================OPTIONS============================================================
    const enable_tracy = b.option(bool, "enable-tracy", "Enable tracy") orelse false;
    const tracy_callstack = b.option(u32, "tracy-callstack", "Call stack depth captured with each Tracy memory event, 0 = off") orelse 0;
    const enable_nsight = b.option(bool, "enable-nsight", "Enable nsight") orelse false;
    const no_bin = b.option(bool, "no-bin", "skip emitting binary") orelse false;
    const test_build = b.option(bool, "test-build", "run depends on tests") orelse false;
    const compute_type = b.option(bool, "compute-type", "false == overlay compute, true == game compute") orelse false;

    var debug_build_options = b.addOptions();
    debug_build_options.addOption(bool, "enable_tracy", enable_tracy);
    debug_build_options.addOption(u32, "tracy_callstack", tracy_callstack);
    debug_build_options.addOption(bool, "enable_nsight", enable_nsight);

    engine_module_eng.addOptions("debug_build_options", debug_build_options);
    engine_module_script.addOptions("debug_build_options", debug_build_options);

    var render_build_options = b.addOptions();
    render_build_options.addOption(RenderBackend, "render_backend", render_backend);
    engine_module_eng.addOptions("render_build_options", render_build_options);
    engine_module_script.addOptions("render_build_options", render_build_options);

    //a game packaged to send to someone, who has no zig or engine source: its scripts are compiled into its exe (the
    //project's build gives the engine the table of them, build_script.AddScripts), and its fonts' atlases are made ahead
    //of time and shipped instead of the fonts. Only the exe is packaged: the script module is never in one, and only
    //checks scripts
    const packaged_game = b.option(bool, "packaged-game", "build the engine for a game's exe: scripts compiled in, font atlases instead of fonts") orelse false;
    //the editor (and the engine's tests) have the stock scripts compiled in instead. Not the script module: a script DLL
    //finds them through engine_context, so it doesn't carry its own copy of each
    if (!packaged_game) build_script.AddStockScripts(b, engine_module_eng, target, optimize);
    var game_build_options = b.addOptions();
    game_build_options.addOption(bool, "packaged_game", packaged_game);
    //a game's stats window (Programs/GameStats.zig), shown with Ctrl+Shift+F12: `zig build game -Dstats` in the project
    const stats = b.option(bool, "stats", "build a game's stats window in, shown with Ctrl+Shift+F12") orelse false;
    game_build_options.addOption(bool, "stats", stats);
    //the project a -Dstats game was built from, which it writes the engine's measured baseline into (GameMemory)
    game_build_options.addOption([]const u8, "stats_project", b.option([]const u8, "stats_project", "the project a -Dstats game was built from") orelse "");
    //a game's hard memory limits, its target platform's budgets (Core/MemoryLimits.zig), which a project's build reads
    //from its Platforms.json. None for the editor
    game_build_options.addOption([]const u8, "budget_platform", b.option([]const u8, "budget_platform", "the platform whose memory budgets a game is held to") orelse "");
    game_build_options.addOption(u32, "budget_cpu_mb", b.option(u32, "budget_cpu_mb", "a game's CPU memory limit in MB, 0 for none") orelse 0);
    game_build_options.addOption(u32, "budget_video_mb", b.option(u32, "budget_video_mb", "a game's video memory limit in MB, 0 for none") orelse 0);
    game_build_options.addOption(u32, "budget_scratch_mb", b.option(u32, "budget_scratch_mb", "a game's GPU scratch size in MB, never grown, 0 for none") orelse 0);
    engine_module_eng.addOptions("game_build_options", game_build_options);
    var script_build_options = b.addOptions();
    script_build_options.addOption(bool, "packaged_game", false);
    script_build_options.addOption(bool, "stats", false);
    script_build_options.addOption([]const u8, "stats_project", "");
    script_build_options.addOption([]const u8, "budget_platform", "");
    script_build_options.addOption(u32, "budget_cpu_mb", 0);
    script_build_options.addOption(u32, "budget_video_mb", 0);
    script_build_options.addOption(u32, "budget_scratch_mb", 0);
    engine_module_script.addOptions("game_build_options", script_build_options);

    var compute_build_options = b.addOptions();
    compute_build_options.addOption(bool, "compute_type", compute_type);
    engine_module_shader.addOptions("compute_build_options", compute_build_options);
    //=======================================END OPTIONS========================================================

    //=========================================SHADER STEP=========================================
    build_shaders.BuildShader(b, engine_module_shader, spirv_target, shader_optimize, engine_module_eng, render_build_options);
    //=========================================END SHADER STEP=====================================

    //=========================================SCRIPT STEP=========================================
    build_script.BuildScript(b, engine_module_script, target, optimize);
    //=========================================END SCRIPT STEP=====================================

    //=========================================EDITOR STEP=========================================
    const editor_exe = b.addExecutable(.{
        .name = "ImaginEditor",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("src/Editor.zig"),
            .imports = &.{
                .{ .name = "IM", .module = engine_module_eng },
            },
        }),
    });

    //zig build editor: only builds it. -Dno-bin only compiles it, to check it builds without writing the exe
    const editor_install = b.addInstallArtifact(editor_exe, .{});
    const editor_step = b.step("editor", "Build the editor");
    if (no_bin) {
        editor_step.dependOn(&editor_exe.step);
        b.getInstallStep().dependOn(&editor_exe.step);
    } else {
        editor_step.dependOn(&editor_install.step);
        b.getInstallStep().dependOn(&editor_install.step);
    }

    //zig build runeditor: builds it and runs it
    const editor_run_cmd = b.addRunArtifact(editor_exe);
    editor_run_cmd.step.dependOn(&editor_install.step);
    const editor_run_step = b.step("runeditor", "Build and run the editor");
    editor_run_step.dependOn(&editor_run_cmd.step);
    //=========================================END EDITOR STEP=====================================

    //=========================================TEST STEP=========================================
    //Tests that need the whole engine module, because they use EngineContext (see Imaginengion.zig's
    //test block). Kept off `test` while the engine itself does not build, so `zig build test` stays usable.
    //This has to stay above any other step that reaches engine files by relative path: ZLS gives a file the imports of
    //the first module to reach it, and only this one has SDL3 and the other C modules
    const engine_test_step = b.step("test-engine", "Test Engine internals (needs the engine to compile)");

    const engine_tests = b.addTest(.{ .root_module = engine_module_eng });
    const run_engine_tests = b.addRunArtifact(engine_tests);

    engine_test_step.dependOn(&run_engine_tests.step);

    const test_step = b.step("test", "Test Engine");

    //All test files live in src/Imaginengion/Tests/, mirroring the folder they cover. Standalone ones
    //(no engine needed) are indexed by UnitTests.zig, which has to sit at the source root so the tests
    //can @import("../...") into the engine sources. New standalone test files go in UnitTests.zig, not here.
    const unit_tests = b.addTest(.{ .root_module = b.createModule(.{
        .target = target,
        .optimize = .Debug,
        .root_source_file = b.path("src/Imaginengion/UnitTests.zig"),
    }) });
    //Standalone tests link no Tracy library, so their zones always compile to nothing
    var unit_test_options = b.addOptions();
    unit_test_options.addOption(bool, "enable_tracy", false);
    unit_test_options.addOption(u32, "tracy_callstack", 0);
    unit_test_options.addOption(bool, "enable_nsight", false);
    unit_tests.root_module.addOptions("debug_build_options", unit_test_options);
    const run_unit_tests = b.addRunArtifact(unit_tests);

    test_step.dependOn(&run_unit_tests.step);

    if (test_build) {
        editor_run_step.dependOn(test_step);
    }
    //=========================================END TEST STEP==================================================
}
