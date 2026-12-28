//! Asset script variables: IM.Texture and IM.Audio (Scripts/AssetVar.zig), saved by path and read back, turning down a
//! file of another kind, the reference on the file following the variable through Set, a duplicate and its owner going,
//! and PutIn handing the file to a component's asset field. The files are only named, never loaded (a texture would
//! need the GPU), so any bytes do. Set up as FileVariableTests does. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScriptComponent = EntityComponents.ScriptComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const AudioComponent = EntityComponents.AudioComponent;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const AssetVar = @import("../../Scripts/AssetVar.zig");

const EEventData = @import("../../Events/EManagerData.zig");
const ECSEventData = @import("../../Events/ECSEventData.zig");

/// A script with a picture and a sound
const Looks = struct {
    mIcon: AssetVar.Texture = .none,
    mPickup: AssetVar.Audio = .none,

    pub fn OnGameTick(_: *Looks, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const LooksExports = ScriptExport.Exports(Looks, "Looks", &.{});

/// Looks after an edit: mIcon kept, mPickup now a number
const LooksEdited = struct {
    mIcon: AssetVar.Texture = .none,
    mPickup: f32 = 0.5,

    pub fn OnGameTick(_: *LooksEdited, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const LooksEditedExports = ScriptExport.Exports(LooksEdited, "LooksEdited", &.{});

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,
    mLevel: Scene = undefined,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{
            .mEngineContext = try std.heap.page_allocator.create(EngineContext),
            .mTmpDir = std.testing.tmpDir(.{}),
        };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs and file reads/writes go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        //no Setup: its default assets need the GPU
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mAssetWorld.Init(engine_context);
        engine_context.mAssetEntityScene = try engine_context.mAssetWorld.NewScene(engine_context, .GameLayer, Scene.BlankConfig);
        try engine_context.mUIManager.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        try engine_context.mSimulateWorld.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mLevel = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        //everything that holds asset handles goes while the asset manager is still alive, as in EngineContext.DeInit
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mAssetWorld.clearAndFree(engine_context, .All);
        engine_context.mSerializer.Deinit(keep_allocator);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        engine_context.mAssetWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);

        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A path in this test's temporary folder, relative to the working directory like an engine asset path
    fn TmpPath(self: *TestWorld, file_name: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.mEngineContext.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ self.mTmpDir.sub_path, file_name });
    }

    /// Writes a file of a few bytes and returns a handle to it, which is the caller's reference
    fn AssetFile(self: *TestWorld, file_name: []const u8) !AssetHandle {
        const engine_context = self.mEngineContext;
        try self.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = file_name, .data = "not really a picture" });
        const rel_path = try self.TmpPath(file_name);
        return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = .Eng } });
    }

    fn Refs(self: *TestWorld, handle: AssetHandle) usize {
        return self.mEngineContext.mAssetManager.mECSManager.GetComponent(Assets.AssetMetaData, handle.mID).?.mRefs;
    }

    /// A loaded script asset running `info`, as if its DLL had handed it over. The handle is the caller's reference
    fn ScriptAssetFor(self: *TestWorld, info: *const ScriptABI.ScriptInfo) !AssetHandle {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        const keep_allocator = engine_context.Keep();
        const asset_id = try asset_manager.mECSManager.CreateEntity();
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
        var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
        _ = try file_meta_data.mRelPath.print(keep_allocator, "scripts/Looks.zig", .{});
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.ScriptAsset{ ._Info = info });
        return .{ .mID = asset_id, .mManager = asset_manager };
    }

    /// An entity in the level with a script running `handle` (which keeps a reference of its own), and the script child
    fn EntityWithScript(self: *TestWorld, handle: AssetHandle) !struct { Entity, Entity } {
        const engine_context = self.mEngineContext;
        const entity = try self.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
        handle.RetainAsset();
        const script = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle);
        return .{ entity, script };
    }

    /// EditorProgram.OnUpdate's end of frame for the game world
    fn EndFrame(self: *TestWorld) !void {
        const engine_context = self.mEngineContext;
        var callback_list: std.DoublyLinkedList = .{};
        try engine_context.mGameWorld.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mGameWorld.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);
    }
};

fn LooksOf(script: Entity) *Looks {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

fn FirstScript(object: Entity) Entity {
    var scripts = object.GetIterator(.Script);
    return scripts.next().?;
}

test "a texture and a sound are each their own kind of variable" {
    try std.testing.expectEqual(ScriptABI.FieldKind.Texture, comptime ScriptABI.FieldKind.Of(AssetVar.Texture).?);
    try std.testing.expectEqual(ScriptABI.FieldKind.Audio, comptime ScriptABI.FieldKind.Of(AssetVar.Audio).?);
    try std.testing.expectEqual(ScriptABI.FieldKind.Texture, LooksExports.info.Fields()[0].mKind);
    try std.testing.expectEqual(ScriptABI.FieldKind.Audio, LooksExports.info.Fields()[1].mKind);
}

test "asset variables are saved by path, left out when unset, and read back with a reference of their own" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const keep_allocator = engine_context.Keep();

    var script_asset = try world.ScriptAssetFor(&LooksExports.info);
    defer script_asset.ReleaseAsset();
    _, const script = try world.EntityWithScript(script_asset);
    var icon = try world.AssetFile("sword.png");
    defer icon.ReleaseAsset();
    try ScriptValues.Set(script, "mIcon", AssetVar.Texture{ .mFile = icon });

    var out: std.Io.Writer.Allocating = .init(keep_allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    const component = script.GetComponent(ScriptComponent).?;
    try ScriptValues.Write(component, ScriptValues.InstanceOf(component).?, &write_stream);

    const parsed = try std.json.parseFromSlice(std.json.Value, keep_allocator, out.written(), .{});
    defer parsed.deinit();
    const values = parsed.value.object;
    //the shape every asset reference is written in, which the export walk follows
    const saved_icon = values.get("mIcon").?.object.get("File").?.object;
    try std.testing.expectEqualStrings(icon.GetFileMetaData().mRelPath.items, saved_icon.get("Path").?.string);
    try std.testing.expectEqualStrings("Eng", saved_icon.get("PathType").?.string);
    try std.testing.expect(values.get("mPickup") == null);

    const refs = world.Refs(icon);
    _, const loaded = try world.EntityWithScript(script_asset);
    try ScriptValues.Read(engine_context, loaded, parsed.value);
    try std.testing.expectEqual(icon.mID, LooksOf(loaded).mIcon.mFile.mID);
    try std.testing.expectEqual(refs + 1, world.Refs(icon));
    try std.testing.expect(!LooksOf(loaded).mPickup.IsSet());
}

test "a file that isn't the variable's kind leaves it unset" {
    //the warning is expected; kept off the build runner's output (see TmplTests)
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const keep_allocator = engine_context.Keep();

    var script_asset = try world.ScriptAssetFor(&LooksExports.info);
    defer script_asset.ReleaseAsset();
    _, const script = try world.EntityWithScript(script_asset);
    var sound = try world.AssetFile("pickup.wav");
    defer sound.ReleaseAsset();
    const refs = world.Refs(sound);

    //a sound where the picture goes
    const json = try std.fmt.allocPrint(keep_allocator,
        \\{{"mIcon": {{"File": {{"Path": "{s}", "PathType": "Eng"}}}}}}
    , .{sound.GetFileMetaData().mRelPath.items});
    defer keep_allocator.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, keep_allocator, json, .{});
    defer parsed.deinit();
    try ScriptValues.Read(engine_context, script, parsed.value);

    try std.testing.expect(!LooksOf(script).mIcon.IsSet());
    try std.testing.expectEqual(refs, world.Refs(sound));
}

test "an asset variable's reference follows it through Set, a duplicate and its owner going" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var script_asset = try world.ScriptAssetFor(&LooksExports.info);
    defer script_asset.ReleaseAsset();
    const entity, const script = try world.EntityWithScript(script_asset);
    var sound = try world.AssetFile("pickup.wav");
    defer sound.ReleaseAsset();
    var other_sound = try world.AssetFile("other.mp3");
    defer other_sound.ReleaseAsset();

    //the caller keeps its reference and the variable has one of its own, the one it had given back
    try ScriptValues.Set(script, "mPickup", AssetVar.Audio{ .mFile = other_sound });
    try std.testing.expectEqual(@as(usize, 2), world.Refs(other_sound));
    try ScriptValues.Set(script, "mPickup", AssetVar.Audio{ .mFile = sound });
    try std.testing.expectEqual(@as(usize, 1), world.Refs(other_sound));
    try std.testing.expectEqual(@as(usize, 2), world.Refs(sound));

    const copy = try entity.Duplicate(engine_context);
    try std.testing.expectEqual(@as(usize, 3), world.Refs(sound));
    try std.testing.expectEqual(sound.mID, LooksOf(FirstScript(copy)).mPickup.mFile.mID);
    try copy.Delete(engine_context);
    try world.EndFrame();
    try std.testing.expectEqual(@as(usize, 2), world.Refs(sound));

    try entity.Delete(engine_context);
    try world.EndFrame();
    try std.testing.expectEqual(@as(usize, 1), world.Refs(sound));
}

test "a new build keeps an asset variable still in it with its reference, and gives back the reference of one that is not" {
    const world = try TestWorld.Init();
    defer world.Deinit();

    var icon = try world.AssetFile("sword.png");
    defer icon.ReleaseAsset();
    var sound = try world.AssetFile("pickup.wav");
    defer sound.ReleaseAsset();
    icon.RetainAsset();
    sound.RetainAsset();

    var old_value: Looks = .{ .mIcon = .{ .mFile = icon }, .mPickup = .{ .mFile = sound } };
    var new_value: LooksEdited = .{};
    ScriptValues.CarryOver(&LooksExports.info, @ptrCast(&old_value), &LooksEditedExports.info, @ptrCast(&new_value));
    defer new_value.mIcon.Release();
    ScriptValues.ReleaseDropped(&LooksExports.info, @ptrCast(&old_value), &LooksEditedExports.info);

    try std.testing.expectEqual(icon.mID, new_value.mIcon.mFile.mID);
    try std.testing.expectEqual(@as(usize, 2), world.Refs(icon));
    try std.testing.expectEqual(@as(f32, 0.5), new_value.mPickup);
    try std.testing.expectEqual(@as(usize, 1), world.Refs(sound));
}

test "PutIn hands the file to a component's asset field with a reference of its own, and an unset one empties it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var icon = try world.AssetFile("sword.png");
    defer icon.ReleaseAsset();
    var sound = try world.AssetFile("pickup.wav");
    defer sound.ReleaseAsset();
    icon.RetainAsset();
    sound.RetainAsset();
    var looks: Looks = .{ .mIcon = .{ .mFile = icon }, .mPickup = .{ .mFile = sound } };
    defer looks.mIcon.Release();
    defer looks.mPickup.Release();

    const quad = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    const surface = try quad.AddComponent(engine_context, SurfaceComponent{});
    looks.mIcon.PutIn(&surface.mTexture);
    try std.testing.expectEqual(icon.mID, surface.mTexture.mID);
    try std.testing.expectEqual(@as(usize, 3), world.Refs(icon));

    const speaker = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    const audio = try speaker.AddComponent(engine_context, AudioComponent{});
    looks.mPickup.PutIn(&audio.mAudioAsset);
    try std.testing.expectEqual(sound.mID, audio.mAudioAsset.mID);
    try std.testing.expectEqual(@as(usize, 3), world.Refs(sound));

    //putting the same file in again keeps one reference for the field
    looks.mIcon.PutIn(&surface.mTexture);
    try std.testing.expectEqual(@as(usize, 3), world.Refs(icon));

    const empty: AssetVar.Texture = .none;
    empty.PutIn(&surface.mTexture);
    try std.testing.expectEqual(AssetHandle.NullObject, surface.mTexture.mID);
    try std.testing.expectEqual(@as(usize, 2), world.Refs(icon));
}
