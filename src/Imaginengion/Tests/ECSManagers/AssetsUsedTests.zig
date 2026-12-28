//! Loading everything an object uses ahead of time (ECSManagers/AssetsUsed.zig): what is found, through children, scripts'
//! variables, data files and templates, how far it says it is, and that a file inside itself or used twice is no trouble.
//! The assets are sounds, which need no GPU. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const AudioAsset = Assets.AudioAsset;
const ScriptAsset = Assets.ScriptAsset;
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const AudioComponent = EntityComponents.AudioComponent;
const AssetsUsed = @import("../../ECSManagers/AssetsUsed.zig");
const Core = @import("../../ECSObjects/ECSObject.zig").Core;
const EngineFiles = @import("../../GameBuild/EngineFiles.zig");
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const Tmpl = @import("../../Scripts/Tmpl.zig").Tmpl;
const ObjectFile = @import("../../Scripts/ObjectFile.zig").ObjectFile;
const Audio = @import("../../Scripts/AssetVar.zig").Audio;
const Compiling = @import("../Scripts/Compiling.zig");
const TestWorld = @import("../Scripts/CompilingTests.zig").TestWorld;

/// A script naming a template, another scene and a sound
const Spawner = struct {
    mPipe: Tmpl(Entity) = .uninit,
    mLevel: ObjectFile(Scene) = .uninit,
    mHit: Audio = .none,

    pub fn OnGameTick(_: *Spawner, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const SPAWNER = &ScriptExport.Exports(Spawner, "Spawner", &.{}).info;

/// A sound of its own, and a handle to it, let go of by the caller
fn Sound(world: *TestWorld, name: []const u8) !AssetHandle {
    const io = std.testing.io;
    const engine_context = world.mEngineContext;
    const contents = try std.Io.Dir.cwd().readFileAlloc(io, EngineFiles.DEFAULT_SOUND, engine_context.Scratch(), .unlimited);
    try world.mTmpDir.dir.writeFile(io, .{ .sub_path = name, .data = contents });
    return try Handle(world, name);
}

fn Handle(world: *TestWorld, name: []const u8) !AssetHandle {
    const engine_context = world.mEngineContext;
    return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = try world.TmpPath(name), .path_type = .Eng } });
}

fn IsLoaded(world: *TestWorld, sound: AssetHandle) bool {
    return world.mEngineContext.mAssetManager.IsLoaded(AudioAsset, sound.mID);
}

fn GiveSound(world: *TestWorld, object: anytype, sound: AssetHandle) !void {
    sound.RetainAsset();
    _ = try object.AddComponent(world.mEngineContext, AudioComponent{ .mAudioAsset = sound });
}

/// A script asset running Spawner, as if it had been compiled, and a script child of `entity` running it
fn GiveSpawner(world: *TestWorld, entity: Entity) !Entity {
    const engine_context = world.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    if (!asset_manager.IsLoaded(ScriptAsset, world.mChaser.mID)) {
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, world.mChaser.mID, ScriptAsset{ ._Info = SPAWNER });
    }
    world.mChaser.RetainAsset();
    return try Core(Entity).AddScript(entity, engine_context, world.mChaser);
}

fn Save(world: *TestWorld, object: anytype, name: []const u8) !AssetHandle {
    try TextSerializer.SerializeECSObject(world.mEngineContext, object, try world.TmpPath(name));
    return try Handle(world, name);
}

test "what an object uses is found through its children, its scripts' variables and templates in templates, each file once" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var sounds: [5]AssetHandle = undefined;
    for (&sounds, [_][]const u8{ "own.mp3", "child.mp3", "pipe.mp3", "inner.mp3", "level.mp3" }) |*sound, name| sound.* = try Sound(world, name);
    defer for (&sounds) |*sound| sound.ReleaseAsset();
    const own, const child, const pipe, const inner, const level = sounds;

    const inner_source = try world.mSource.CreateEntity(engine_context, Entity.DefaultConfig);
    try GiveSound(world, inner_source, inner);
    var inner_file = try Save(world, inner_source, "Inner.imen");
    defer inner_file.ReleaseAsset();
    const pipe_source = try world.mSource.CreateEntity(engine_context, Entity.DefaultConfig);
    try GiveSound(world, pipe_source, pipe);
    _ = try (try pipe_source.CreateChild(engine_context, .Entity, Entity.DefaultConfig)).SetTmpl(engine_context, inner_file);
    var pipe_file = try Save(world, pipe_source, "Pipe.imen");
    defer pipe_file.ReleaseAsset();
    const level_source = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    try GiveSound(world, try level_source.CreateEntity(engine_context, Entity.DefaultConfig), level);
    var level_file = try Save(world, level_source, "Level.imsc");
    defer level_file.ReleaseAsset();

    const entity = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    try GiveSound(world, entity, own);
    try GiveSound(world, try entity.CreateChild(engine_context, .Entity, Entity.DefaultConfig), child);
    const script = try GiveSpawner(world, entity);
    try ScriptValues.Set(script, "mPipe", Tmpl(Entity){ .mFile = pipe_file });
    try ScriptValues.Set(script, "mLevel", ObjectFile(Scene){ .mFile = level_file });
    //a second time
    try ScriptValues.Set(script, "mHit", Audio{ .mFile = own });
    for (sounds) |sound| try std.testing.expect(!IsLoaded(world, sound));

    //with no threads, everything is there by the time it returns
    const progress = try AssetsUsed.Load(engine_context, entity, .{});
    try std.testing.expect(progress.IsDone());
    //four sounds, the script and two templates
    try std.testing.expectEqual(@as(usize, 7), progress.mTotal);
    for ([_]AssetHandle{ own, child, pipe, inner }) |sound| try std.testing.expect(IsLoaded(world, sound));
    //another scene is only followed when asked to, for all of them or that one
    try std.testing.expect(!IsLoaded(world, level));
    const variable = ObjectFile(Scene){ .mFile = level_file };
    try std.testing.expect((try variable.LoadAhead(engine_context)).IsDone());
    try std.testing.expect(IsLoaded(world, level));
    const all = try AssetsUsed.Load(engine_context, &engine_context.mGameWorld, .{ .mObjectFiles = true });
    try std.testing.expectEqual(@as(usize, 9), all.mTotal);
}

test "a template that makes more of itself is gone into once" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const source = try world.mSource.CreateEntity(engine_context, Entity.DefaultConfig);
    const script = try GiveSpawner(world, source);
    var file = try Save(world, source, "Splitter.imen");
    defer file.ReleaseAsset();
    try ScriptValues.Set(script, "mPipe", Tmpl(Entity){ .mFile = file });
    try TextSerializer.SerializeECSObject(engine_context, source, try world.TmpPath("Splitter.imen"));

    const progress = try (Tmpl(Entity){ .mFile = file }).LoadAhead(engine_context);
    try std.testing.expect(progress.IsDone());
    try std.testing.expectEqual(@as(usize, 2), progress.mTotal);
    try std.testing.expectError(error.NoFileSet, (Tmpl(Entity){}).LoadAhead(engine_context));
}

test "it says how far it is, what a script uses counted once it has compiled, and what can't be loaded doesn't hold it up" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    world.mCompiling = try Compiling.Begin(engine_context);
    var hit = try Sound(world, "hit.mp3");
    defer hit.ReleaseAsset();
    var broken = try Sound(world, "broken.mp3");
    defer broken.ReleaseAsset();
    try asset_manager.MarkLoadFailed(engine_context, AudioAsset, broken.mID);

    const entity = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    try GiveSound(world, entity, broken);
    world.mChaser.RetainAsset();
    const script = try Core(Entity).AddScript(entity, engine_context, world.mChaser);
    const saved = try std.fmt.allocPrint(engine_context.Scratch(), "{{\"mHit\":{{\"File\":{{\"Path\":\"{s}\",\"PathType\":\"Eng\"}}}}}}", .{try world.TmpPath("hit.mp3")});
    try ScriptValues.ReadOrWait(engine_context, script, try std.json.parseFromSliceLeaky(std.json.Value, engine_context.Scratch(), saved, .{}));

    //the one that can't be loaded, and the script, still compiling
    var progress = try AssetsUsed.Load(engine_context, entity, .{});
    try std.testing.expectEqual(AssetsUsed.Progress{ .mLoaded = 1, .mTotal = 2 }, progress);
    try std.testing.expectEqual(@as(f32, 0.5), progress.Fraction());
    try std.testing.expect(!asset_manager.IsLoading(AudioAsset, hit.mID));

    //compiled: the sound its variable names is started
    try world.mCompiling.?.Compiled(ScriptAsset, world.mChaser, SPAWNER);
    progress = try AssetsUsed.Load(engine_context, entity, .{});
    try std.testing.expectEqual(AssetsUsed.Progress{ .mLoaded = 2, .mTotal = 3 }, progress);
    try std.testing.expect(asset_manager.IsArriving(AudioAsset, hit.mID));

    _ = try hit.GetAsset(engine_context, AudioAsset, .Now);
    progress = try AssetsUsed.Load(engine_context, entity, .{});
    try std.testing.expect(progress.IsDone());
    try std.testing.expectEqual(@as(f32, 1), progress.Fraction());
    //nothing at all to load is done too
    try std.testing.expectEqual(@as(f32, 1), (AssetsUsed.Progress{}).Fraction());
}

test "loading all of a world now returns once its threads have all of it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const threads = try std.heap.page_allocator.create(std.Io.Threaded);
    threads.* = std.Io.Threaded.init(std.heap.page_allocator, .{ .async_limit = .nothing, .concurrent_limit = .limited(2) });
    engine_context.mJobPool = .{ .mIo = threads.io(), .mWorkers = 2 };
    engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
    defer {
        engine_context._Internal.JobQueue.Deinit(engine_context);
        engine_context.mJobPool = .{};
        threads.deinit();
        std.heap.page_allocator.destroy(threads);
        engine_context._Internal.ThreadScratchArenas.Deinit();
    }

    var sounds: [6]AssetHandle = undefined;
    for (&sounds, 0..) |*sound, i| {
        sound.* = try Sound(world, try std.fmt.allocPrint(engine_context.Scratch(), "{d}.mp3", .{i}));
        const entity = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
        try GiveSound(world, entity, sound.*);
    }
    defer for (&sounds) |*sound| sound.ReleaseAsset();
    const progress = try AssetsUsed.Load(engine_context, &engine_context.mGameWorld, .{});
    try std.testing.expectEqual(@as(usize, 6), progress.mTotal);
    try AssetsUsed.LoadNow(engine_context, &engine_context.mGameWorld, .{});
    for (sounds) |sound| try std.testing.expect(IsLoaded(world, sound));
    try std.testing.expectEqual(@as(usize, 0), engine_context.mAssetManager.NumLoading());
}
