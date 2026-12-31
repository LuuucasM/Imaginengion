//! OnSceneStart for a scene loaded while the game runs (ScriptsProcessor.RunSceneStarts): run for it and for the scenes
//! under it, as when a game starts, and for no other. The script is exported in-process, so nothing is compiled. Run with
//! `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const GameProgram = @import("../../Programs/GameProgram.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const OnSceneStartScript = @import("../../ECSComponents/SComponents.zig").OnSceneStartScript;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");

//the scenes started, in order: kept outside the script's variables, which a failed hook's transaction could put back
var started: [8]Scene.Type = undefined;
var num_started: usize = 0;

const Starter = struct {
    pub fn OnSceneStart(_: *Starter, _: *EngineContext, owner: Scene) !ScriptABI.ScriptResult {
        started[num_started] = owner.mID;
        num_started += 1;
        return .Continue;
    }
};
const StarterExports = ScriptExport.Exports(Starter, "Starter", &.{});

test "a scene loaded while the game runs starts with the scenes under it, in the order a game starts them" {
    num_started = 0;
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
        .concurrent_limit = .nothing,
        .async_limit = .nothing,
    });
    defer _ = engine_context._Internal.KeepHeap.deinit();
    const keep_allocator = engine_context.Keep();
    const asset_manager = &engine_context.mAssetManager;
    try asset_manager.Init(engine_context);
    defer {
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
    }
    defer engine_context.mSerializer.Deinit(keep_allocator);
    const world = &engine_context.mGameWorld;
    try world.Init(engine_context);
    //the scripts give their variables back to the asset first
    defer world.Deinit(engine_context);

    //the script's asset, as if its DLL had handed it over
    const asset_id = try asset_manager.mECSManager.CreateEntity();
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
    var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
    try file_meta_data.mRelPath.appendSlice(keep_allocator, "scripts/Starter.zig");
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.ScriptAsset{ ._Info = &StarterExports.info });
    const script = AssetHandle{ .mID = asset_id, .mManager = asset_manager };

    //one that was there already, then the one just loaded: a scene on top of it, one on top of that, and a part of it that
    //isn't in the stack
    const other = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const loaded = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const hud = try loaded.CreateStackedChild(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const popup = try hud.CreateStackedChild(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const part = try loaded.CreateChild(engine_context, .Entity, Scene.DefaultConfig);
    for ([_]Scene{ other, loaded, hud, popup, part }) |scene| {
        script.RetainAsset();
        try scene.AddScript(engine_context, script);
    }

    //as WorldManager.Load says it
    var program: GameProgram = .{};
    world.SetSyncCallback(&program, GameProgram.OnEvent);
    _ = try world.mEventManager.Dispatch(engine_context, .{ .SceneLoaded = .{ .mWorld = world, .mScene = loaded } });
    try std.testing.expectEqual(@as(usize, 4), num_started);
    try std.testing.expectEqual(null, std.mem.indexOfScalar(Scene.Type, started[0..4], other.mID));
    const on_load = started;

    //a game starting runs them the same way round, with the other scene's among them
    num_started = 0;
    _ = try ScriptsProcessor.RunScript(Scene, OnSceneStartScript, .Game, engine_context, .{});
    try std.testing.expectEqual(@as(usize, 5), num_started);
    var i: usize = 0;
    for (started[0..5]) |id| {
        if (id == other.mID) continue;
        try std.testing.expectEqual(id, on_load[i]);
        i += 1;
    }
    try std.testing.expectEqual(popup.mID, on_load[0]);
}
