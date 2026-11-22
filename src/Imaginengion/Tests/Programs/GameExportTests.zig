//! Project > Export Game... (Programs/GameExport.zig): `zig build game` started in the project's folder, putting the game
//! in a picked folder, without waiting for it, how it went read once it has exited, and which folders the game may go in.
//! The project's build.zig here is a tiny stand in, not the editor's, so no game is really built. Spawns zig, so takes a
//! few seconds. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const GameExport = @import("../../Programs/GameExport.zig");

/// A game step that only installs game.txt, so it succeeds without printing anything and shows where the game went
const BUILD_FILE =
    \\const std = @import("std");
    \\pub fn build(b: *std.Build) void {
    \\    const file = b.addWriteFiles().add("game.txt", "a game");
    \\    b.step("game", "installs game.txt").dependOn(&b.addInstallFileWithDir(file, .{ .custom = "test_game" }, "game.txt").step);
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
    /// The temporary folder, absolute. The project is in its test_game/, so the game's name is test_game
    mRoot: []const u8 = "",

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

    /// A project in the temporary folder's test_game/, with BUILD_FILE as its build.zig
    fn NewProject(self: *TestEngine) !void {
        const engine_context = self.mEngineContext;
        const io = engine_context.Io();
        try self.mTmpDir.dir.createDirPath(io, "test_game");
        self.mRoot = try self.mTmpDir.dir.realPathFileAlloc(io, ".", engine_context.Scratch());
        try engine_context.mProject.New(engine_context, try self.Path(&.{"test_game"}));
        try self.WriteFile("test_game/build.zig", BUILD_FILE);
    }

    /// `parts` joined onto the temporary folder
    fn Path(self: *TestEngine, parts: []const []const u8) ![]const u8 {
        var all: std.ArrayList([]const u8) = .empty;
        try all.append(self.mEngineContext.Scratch(), self.mRoot);
        try all.appendSlice(self.mEngineContext.Scratch(), parts);
        return try std.fs.path.resolveAlloc(self.mEngineContext.Scratch(), all.items);
    }

    fn WriteFile(self: *TestEngine, sub_path: []const u8, data: []const u8) !void {
        try self.mTmpDir.dir.writeFile(self.mEngineContext.Io(), .{ .sub_path = sub_path, .data = data });
    }

    /// Why CheckFolder says the game can't go in the temporary folder's `sub_folder`, or null when it can
    fn Check(self: *TestEngine, sub_folder: []const []const u8) !?[]const u8 {
        const engine_context = self.mEngineContext;
        return try GameExport.CheckFolder(engine_context.Scratch(), engine_context.Io(), &engine_context.mProject, try self.Path(sub_folder));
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

test "an export runs zig build game in the project's folder, says it exported into <folder>/<name> once it exits, and can run again" {
    const engine = try TestEngine.Init();
    defer engine.Deinit();
    const engine_context = engine.mEngineContext;
    try engine.NewProject();
    const project = &engine_context.mProject;
    const folder = try engine.Path(&.{"exports"});

    var game_export: GameExport = .{};
    defer game_export.Deinit(engine_context.ProgramKeep());
    try std.testing.expect(!game_export.IsRunning());
    try game_export.Start(engine_context, project, folder);
    try std.testing.expect(game_export.IsRunning());

    try std.testing.expectEqual(@as(GameExport.Outcome, .Exported), try WaitForOutcome(&game_export, engine_context));
    try std.testing.expect(!game_export.IsRunning());
    //and once it is read, nothing more to say
    try std.testing.expect(game_export.Poll(engine_context) == null);

    //in the picked folder, not the project's zig-out
    const expected = try engine.Path(&.{ "exports", "test_game" });
    try std.testing.expectEqualStrings(expected, game_export.mOutPath.items);
    try std.testing.expectEqualStrings(folder, game_export.mFolder.items);
    try engine.mTmpDir.dir.access(engine_context.Io(), "exports/test_game/game.txt", .{});
    try std.testing.expectError(error.FileNotFound, engine.mTmpDir.dir.access(engine_context.Io(), "test_game/zig-out", .{}));

    //the next one starts after it, into the same folder again
    try game_export.Start(engine_context, project, game_export.mFolder.items);
    try std.testing.expectEqual(@as(GameExport.Outcome, .Exported), try WaitForOutcome(&game_export, engine_context));
    try std.testing.expectEqualStrings(expected, game_export.mOutPath.items);
    try std.testing.expectEqualStrings(folder, game_export.mFolder.items);
}

test "an export whose build fails hands back zig's exit code" {
    const engine = try TestEngine.Init();
    defer engine.Deinit();
    const engine_context = engine.mEngineContext;
    try engine.NewProject();
    try engine.WriteFile("test_game/build.zig", FAILING_BUILD_FILE);

    var game_export: GameExport = .{};
    defer game_export.Deinit(engine_context.ProgramKeep());
    try game_export.Start(engine_context, &engine_context.mProject, try engine.Path(&.{"exports"}));
    //exited by itself, with an error code
    const outcome = try WaitForOutcome(&game_export, engine_context);
    try std.testing.expect(outcome == .Failed);
    try std.testing.expect(outcome.Failed.? != 0);
    try std.testing.expect(!game_export.IsRunning());
}

test "the game can't go where the build would delete the project or other files" {
    const engine = try TestEngine.Init();
    defer engine.Deinit();
    const engine_context = engine.mEngineContext;
    try engine.NewProject();
    const io = engine_context.Io();

    //a folder that isn't there yet, or one that will be made
    try std.testing.expect(try engine.Check(&.{"exports"}) == null);
    try std.testing.expect(try engine.Check(&.{ "exports", "new" }) == null);
    //the project's zig-out, where zig build game puts it on its own
    try std.testing.expect(try engine.Check(&.{ "test_game", "zig-out" }) == null);

    //the one holding the project, which is named after the game, so the game's folder would be the project's
    try std.testing.expect(try engine.Check(&.{}) != null);
    try std.testing.expect(try engine.Check(&.{ "test_game", ".." }) != null);
    //inside the project, anywhere else
    try std.testing.expect(try engine.Check(&.{"test_game"}) != null);
    try std.testing.expect(try engine.Check(&.{ "test_game", "assets" }) != null);

    //a game folder already there: fine empty or an earlier export, not with other files in it
    try engine.mTmpDir.dir.createDirPath(io, "elsewhere/test_game");
    try std.testing.expect(try engine.Check(&.{"elsewhere"}) == null);
    try engine.WriteFile("elsewhere/test_game/photo.png", "");
    try std.testing.expect(try engine.Check(&.{"elsewhere"}) != null);
    try engine.WriteFile("elsewhere/test_game/ImaginGame.exe", "");
    try std.testing.expect(try engine.Check(&.{"elsewhere"}) == null);
}
