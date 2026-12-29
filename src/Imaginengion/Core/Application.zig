//! Defines the central `Application` struct, which acts as the entry point for the engine.
//!
//! This module is responsible for initializing and managing all core engine systems,
//! including windowing, input, asset management, event routing, and the engine context.
//!
//! It encapsulates both the runtime and editor modes of the engine, coordinating setup and teardown,
//! and it provides the main execution loop that drives updates, event polling, and rendering.
//!
//! Typical usage involves constructing an `Application`, calling `Init`, and running the main loop
//! via the appropriate `Run` method for the editor or game.

const std = @import("std");
const builtin = @import("builtin");
const Window = @import("../Windows/Window.zig");
const Program = @import("../Programs/Program.zig");
const EngineContext = @import("EngineContext.zig");
const sdl = @import("CImports.zig").sdl;
const Tracy = @import("Tracy.zig");
const Profiler = @import("Profiler.zig");
const Allocators = @import("Allocators.zig");
const CAllocators = @import("CAllocators.zig");
const QuitAfter = @import("QuitAfter.zig");

const Application: type = @This();

mProgram: Program = .{},
mEngineContext: EngineContext = .{},
/// The top of the memory tree (Allocators.MemoryNode): the engine's node and the program's are under it, so its total is
/// all the memory the application holds
mMemory: Allocators.MemoryNode = .{ .mName = "Application" },
/// Drawing a number of frames and quitting, to check that it all runs: `--quit-after <frames>` (Core/QuitAfter.zig)
mQuitAfter: QuitAfter = .{},

/// What the exe's root file gives as its std_options.logFn: counts the errors, for mQuitAfter
pub const Log = QuitAfter.Log;

/// Initializes the engine application.
///
/// Parameters:
/// - `self`: A pointer to the `Application` instance to initialize.
/// - `keep_allocator`: Allocator used for setting up subsystems.
///
/// Returns:
/// - `!void` on failure to initialize any core system returns the error else returns nothing.
pub fn Init(self: *Application, init: std.process.Init.Minimal) !void {
    const zone = Tracy.ZoneInit("Application::Init", @src());
    defer zone.Deinit();
    //the C libraries' memory is counted from the start: their allocators can only be swapped before they take anything
    CAllocators.Hook();
    if (!sdl.SDL_Init(sdl.SDL_INIT_VIDEO)) {
        return error.SDLInitFail;
    }
    if (builtin.mode == .debug) {
        sdl.SDL_SetLogOutputFunction(SDLLogCallback, null);
        sdl.SDL_SetLogPriority(sdl.SDL_LOG_CATEGORY_GPU, sdl.SDL_LOG_PRIORITY_VERBOSE);
    }
    //the memory tree's top, first, so everything made from here on is under it
    self.mMemory.Init(&self.mEngineContext, "Application");
    self.mMemory.mSize = @sizeOf(Application);
    self.mEngineContext._Internal.Memory.Attach(&self.mMemory, @sizeOf(EngineContext), true);
    CAllocators.Attach(&self.mEngineContext._Internal.Memory);
    self.mProgram.mMemory.Init(&self.mEngineContext, "Program");
    self.mProgram.mMemory.Attach(&self.mMemory, @sizeOf(Program), true);
    self.mEngineContext._Internal.ProgramMemory = &self.mProgram.mMemory;
    try self.mEngineContext.Init(init.environ);
    self.mQuitAfter = try .Parse(try init.args.toSlice(self.mEngineContext.Scratch()));
    try self.mProgram.Init(&self.mEngineContext, init.args);
    try self.mEngineContext.mAssetManager.WaitForDefaults(&self.mEngineContext);
    self.mEngineContext.SetSyncCallbacks(&self.mProgram);
}

/// Shuts down the application and cleans up resources.
///
/// Parameters:
/// - `self`: A pointer to the `Application` instance.
///
/// Shutdown cannot fail, so nothing is returned.
pub fn Deinit(self: *Application) void {
    const zone = Tracy.ZoneInit("Application::Deinit", @src());
    defer zone.Deinit();
    self.mProgram.Deinit(&self.mEngineContext);
    self.mEngineContext.DeInit();
    sdl.SDL_Quit();
    CAllocators.Detach();
}

/// The exe's exit code, after Deinit: 0, unless it was asked to check and quit and something went wrong (QuitAfter)
pub fn ExitCode(self: *const Application) u8 {
    return self.mQuitAfter.ExitCode();
}

/// Starts the main loop of the engine.
///
/// Parameters:
/// - `self`: A pointer to the `Application` instance.
///
/// Returns:
/// - `!void` if an update loop iteration fails return the error else return nothing.
pub fn Run(self: *Application) !void {
    const first_zone = Tracy.ZoneInit("Main Loop", @src());
    const run_io = self.mEngineContext.Io();
    var t0: std.Io.Timestamp = .now(run_io, .awake);

    self.mEngineContext.mEngineStats.CollectFrameStart(&self.mEngineContext);
    try self.mProgram.OnUpdate(&self.mEngineContext);
    self.mEngineContext.mEngineStats.EmitPlots(&self.mEngineContext);
    self.mEngineContext.EndScratchPass();
    self.mEngineContext.mEngineStats.ResetStats();
    first_zone.Deinit();
    Profiler.gMain.EndLoop();
    Tracy.FrameMark();

    var t1: std.Io.Timestamp = .now(run_io, .awake);
    const first_duration = t0.durationTo(t1);

    const first_ns = first_duration.toNanoseconds();
    const first_seconds_f64 = @as(f64, @floatFromInt(first_ns)) / @as(f64, std.time.ns_per_s);
    self.mEngineContext.mDT = @floatCast(first_seconds_f64);
    self.mEngineContext.mEngineStats.CountLoop(self.mEngineContext.mDT);

    self.mQuitAfter.Start(t1.toNanoseconds());
    while (self.mEngineContext.mIsRunning) {
        defer Tracy.FrameMark();
        //deferred before the loop's zone, so it runs after the zone has ended and the whole pass is in this loop's times
        defer Profiler.gMain.EndLoop();
        const zone = Tracy.ZoneInit("Main Loop", @src());
        defer zone.Deinit();

        t0 = .now(run_io, .awake);

        self.mEngineContext.mEngineStats.CollectFrameStart(&self.mEngineContext);
        try self.mProgram.OnUpdate(&self.mEngineContext);
        self.mEngineContext.mEngineStats.EmitPlots(&self.mEngineContext);
        self.mEngineContext.EndScratchPass();
        self.mEngineContext.mEngineStats.ResetStats();

        t1 = .now(run_io, .awake);
        const duration = t0.durationTo(t1);
        const ns = duration.toNanoseconds();
        const seconds_f64 = @as(f64, @floatFromInt(ns)) / @as(f64, std.time.ns_per_s);
        self.mEngineContext.mDT = @floatCast(seconds_f64);
        self.mEngineContext.mEngineStats.CountLoop(self.mEngineContext.mDT);

        const engine_context = &self.mEngineContext;
        if (self.mQuitAfter.EndPass(engine_context.mScheduler.CanRun(.Render), engine_context.mAssetManager.NumLoading(), t1.toNanoseconds())) engine_context.mIsRunning = false;
    }
}

fn SDLLogCallback(_: ?*anyopaque, category: c_int, priority: sdl.SDL_LogPriority, message: [*c]const u8) callconv(.c) void {
    const category_str = switch (category) {
        sdl.SDL_LOG_CATEGORY_GPU => "GPU",
        sdl.SDL_LOG_CATEGORY_APPLICATION => "APPLICATION",
        sdl.SDL_LOG_CATEGORY_ERROR => "ERROR",
        sdl.SDL_LOG_CATEGORY_RENDER => "RENDER",
        else => "OTHER",
    };

    switch (priority) {
        sdl.SDL_LOG_PRIORITY_INFO => std.log.info("[SDL/{s}] {s}", .{ category_str, message }),
        sdl.SDL_LOG_PRIORITY_WARN => std.log.warn("[SDL/{s}] {s}", .{ category_str, message }),
        sdl.SDL_LOG_PRIORITY_ERROR => std.log.err("[SDL/{s}] {s}", .{ category_str, message }),
        sdl.SDL_LOG_PRIORITY_CRITICAL => std.log.err("[SDL/{s}] {s}", .{ category_str, message }),
        else => std.log.debug("[SDL/{s}] {s}", .{ category_str, message }),
    }
}
