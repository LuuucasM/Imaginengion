//! Which root a file's path is kept from (AManager.PathType): the project's, the engine's, or for a file outside both
//! (one a tool's user picked from anywhere), none, by its whole path (.Abs), which loads like any other.
//! Run with `zig build test-engine`.
const std = @import("std");
const builtin = @import("builtin");

const EngineContext = @import("../../Core/EngineContext.zig");
const AManager = @import("../../ECSManagers/AManager.zig");
const TestAssetManager = @import("../TestAssetManager.zig");
const SpriteAnimAsset = @import("../../ECSComponents/Asset/SpriteAnimAsset.zig");

const TestEngine = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,

    fn Init() !*TestEngine {
        const self = try std.heap.page_allocator.create(TestEngine);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mTmpDir = std.testing.tmpDir(.{}) };
        self.mEngineContext.* = .{};
        try TestAssetManager.Init(self.mEngineContext);
        return self;
    }

    fn Deinit(self: *TestEngine) void {
        const engine_context = self.mEngineContext;
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// Writes `contents` to `name` in the test's folder, and gives the file's whole path
    fn WriteFile(self: *TestEngine, name: []const u8, contents: []const u8) ![]const u8 {
        const engine_context = self.mEngineContext;
        try self.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = name, .data = contents });
        return try self.mTmpDir.dir.realPathFileAlloc(engine_context.Io(), name, engine_context.Scratch());
    }
};

const SEP = std.fs.path.sep_str;

test "a path is inside a folder only past a separator, and on Windows whatever its letters' case" {
    try std.testing.expect(AManager.IsInside("C:" ++ SEP ++ "Games" ++ SEP ++ "Pong" ++ SEP ++ "ball.png", "C:" ++ SEP ++ "Games"));
    try std.testing.expect(AManager.IsInside("C:/Games/ball.png", "C:/Games"));
    //a folder whose name starts the same isn't inside it, nor is the folder itself
    try std.testing.expect(!AManager.IsInside("C:/Games2/ball.png", "C:/Games"));
    try std.testing.expect(!AManager.IsInside("C:/Games", "C:/Games"));
    try std.testing.expect(!AManager.IsInside("C:/Games/ball.png", ""));
    try std.testing.expectEqual(builtin.os.tag == .windows, AManager.IsInside("c:/games/ball.png", "C:/Games"));
}

test "a file in the engine's folder is kept from it, one outside the engine and the project by its whole path" {
    const test_engine = try TestEngine.Init();
    defer test_engine.Deinit();
    const engine_context = test_engine.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    const scratch_allocator = engine_context.Scratch();
    const engine_folder = asset_manager.mCWDPath.items;

    const in_engine = try std.fs.path.join(scratch_allocator, &.{ engine_folder, "textures", "bird.png" });
    const engine_source = asset_manager.FileSourceOf(in_engine);
    try std.testing.expectEqual(AManager.PathType.Eng, engine_source.path_type);
    try std.testing.expectEqualStrings("textures" ++ SEP ++ "bird.png", engine_source.rel_path);

    //a folder next to the engine's whose name starts with it was read as the engine's, and cut short
    const beside_engine = try std.fmt.allocPrint(scratch_allocator, "{s}Art{s}bird.png", .{ engine_folder, SEP });
    const outside_source = asset_manager.FileSourceOf(beside_engine);
    try std.testing.expectEqual(AManager.PathType.Abs, outside_source.path_type);
    try std.testing.expectEqualStrings(beside_engine, outside_source.rel_path);
    try std.testing.expectEqualStrings(beside_engine, try asset_manager.GetAbsPath(scratch_allocator, outside_source.rel_path, .Abs));
}

test "an asset asked for by a file's whole path loads, is shared, and is saved by that path" {
    const test_engine = try TestEngine.Init();
    defer test_engine.Deinit();
    const engine_context = test_engine.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;

    const abs_path = try test_engine.WriteFile("bird.flip",
        \\{ "Animations": [ { "Name": "Flap", "Rects": [ [0, 0, 0.5, 1], [0.5, 0, 1, 1] ], "Ends": [ 100, 200 ] } ] }
    );
    const source: AManager.AssetSource = .{ .File = .{ .rel_path = abs_path, .path_type = .Abs } };

    var handle = try asset_manager.GetAssetHandle(engine_context, source);
    defer handle.ReleaseAsset();
    const file = try handle.GetAsset(engine_context, SpriteAnimAsset, .Now);
    try std.testing.expectEqual(@as(usize, 1), file.mAnims.len);
    try std.testing.expectEqualStrings("Flap", file.AnimName(0));
    try std.testing.expectEqual(@as(u32, 200), file.Length(0));

    //the same path again is the same asset
    var again = try asset_manager.GetAssetHandle(engine_context, source);
    defer again.ReleaseAsset();
    try std.testing.expectEqual(handle.mID, again.mID);

    //watched for changes like any file
    const stats = try asset_manager.OpenFileStats(engine_context, abs_path, .Abs);
    try std.testing.expect(stats.size > 0);

    const saved = try std.json.Stringify.valueAlloc(engine_context.Scratch(), handle, .{});
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, engine_context.Scratch(), saved, .{});
    try std.testing.expectEqualStrings("Abs", parsed.object.get("PathType").?.string);
    try std.testing.expectEqualStrings(abs_path, parsed.object.get("Path").?.string);
}
