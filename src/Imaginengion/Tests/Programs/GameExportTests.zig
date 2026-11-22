//! Project > Export Game (Programs/GameExport.zig): `zig build game` started in the project's folder without waiting for
//! it, and how it went read once it has exited. The project's build.zig here is a tiny stand in, not the editor's, so no
//! game is really built. Spawns zig, so takes a few seconds. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const GameExport = @import("../../Programs/GameExport.zig");

/// A game step that does nothing, so it succeeds without printing anything
const BUILD_FILE =
    \\const std = @import("std");
    \\pub fn build(b: *std.Build) void {
    \\    _ = b.step("game", "does nothing");
    \\}
    \\
;
/// No game step at all, so `zig build game` fails (printing why to the test's stderr)
const FAILING_BUILD_FILE =
    \\const std = @import("std");
    \\pub fn build(b: *std.Build) void {
    \\    _ = b;
    \\}
    \\
;

const TestEngine = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,

    fn Init() !*TestEngine {
        const self = try std.heap.page_allocator.create(TestEngine);
        self.* = .{
            .mEngineContext = try std.heap.page_allocator.create(EngineContext),
            .mTmpDir = std.testing.tmpDir(.{}),
        };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context.mEnviron = std.testing.environ;
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        //the audio settings are one of the project's settings owners
        try engine_context.mAudioManager.InitMixer(engine_context);
        return self;
    }

    fn Deinit(self: *TestEngine) void {
        const engine_context = self.mEngineContext;
        engine_context.mAudioManager.DeinitMixer(engine_context);
        engine_context.mProject.Deinit(engine_context);
        engine_context.mSerializer.Deinit(engine_context.Keep());
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A project in this test's temporary folder, with BUILD_FILE as its build.zig
    fn NewProject(self: *TestEngine) !void {
        const engine_context = self.mEngineContext;
        const io = engine_context.Io();
        const abs_path = try self.mTmpDir.dir.realPathFileAlloc(io, ".", engine_context.Scratch());
        try engine_context.mProject.New(engine_context, abs_path);
        try self.mTmpDir.dir.writeFile(io, .{ .sub_path = "build.zig", .data = BUILD_FILE });
    }
};

/// Polls `game_export` until its build has exited, giving up after a minute
fn WaitForOutcome(game_export: *GameExport, engine_context: *EngineContext) !GameExport.Outcome {
    for (0..3000) |_| {
        if (game_export.Poll(engine_context)) |outcome| return outcome;
        try std.testing.io.sleep(.fromMilliseconds(20), .awake);
    }
    return error.TimedOut;
}

test "an export runs zig build game in the project's folder, says it exported into zig-out/<name> once it exits, and can run again" {
    const engine = try TestEngine.Init();
    defer engine.Deinit();
    const engine_context = engine.mEngineContext;
    try engine.NewProject();
    const project = &engine_context.mProject;

    var game_export: GameExport = .{};
    defer game_export.Deinit(engine_context.ProgramKeep());
    try std.testing.expect(!game_export.IsRunning());
    try game_export.Start(engine_context, project);
    try std.testing.expect(game_export.IsRunning());

    try std.testing.expectEqual(@as(GameExport.Outcome, .Exported), try WaitForOutcome(&game_export, engine_context));
    try std.testing.expect(!game_export.IsRunning());
    //and once it is read, nothing more to say
    try std.testing.expect(game_export.Poll(engine_context) == null);

    const file_name = project.mFileName.items;
    const game_name = file_name[0 .. file_name.len - std.fs.path.extension(file_name).len];
    const expected = try std.fs.path.join(engine_context.Scratch(), &.{ project.GetPath(), "zig-out", game_name });
    try std.testing.expectEqualStrings(expected, game_export.mOutPath.items);

    //the next one starts after it
    try game_export.Start(engine_context, project);
    try std.testing.expectEqual(@as(GameExport.Outcome, .Exported), try WaitForOutcome(&game_export, engine_context));
    try std.testing.expectEqualStrings(expected, game_export.mOutPath.items);
}

test "an export whose build fails hands back zig's exit code" {
    const engine = try TestEngine.Init();
    defer engine.Deinit();
    const engine_context = engine.mEngineContext;
    try engine.NewProject();
    try engine.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = "build.zig", .data = FAILING_BUILD_FILE });

    var game_export: GameExport = .{};
    defer game_export.Deinit(engine_context.ProgramKeep());
    try game_export.Start(engine_context, &engine_context.mProject);
    //exited by itself, with an error code
    const outcome = try WaitForOutcome(&game_export, engine_context);
    try std.testing.expect(outcome == .Failed);
    try std.testing.expect(outcome.Failed.? != 0);
    try std.testing.expect(!game_export.IsRunning());
}
