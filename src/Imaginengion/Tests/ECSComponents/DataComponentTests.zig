//! DataComponent (DataComponent plan step 3): values at its data file's defaults, saved by name and read back when the
//! object is loaded, a copy's values its own (a duplicate, Play's world copy), a file dropped on it giving it that
//! file's fields, and an edit undone and redone with the rest of a step. The data file's "build" is exported in-process
//! (ScriptExport.DataExports) and put on a real file's asset, so nothing is compiled. Set up as FileVariableTests and
//! the undo tests do. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const DataAsset = Assets.DataAsset;
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const DataComponent = EntityComponents.DataComponent;
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const AssetVar = @import("../../Scripts/AssetVar.zig");
const Tmpl = @import("../../Scripts/Tmpl.zig").Tmpl;
const ObjectFile = @import("../../Scripts/ObjectFile.zig").ObjectFile;
const Inspector = @import("../../UI/Inspector.zig");
const Histories = @import("../../Undo/Histories.zig");

/// ItemLooks.zig
const ItemLooksFile = struct {
    pub const ItemLooks = struct {
        Icon: AssetVar.Texture = .none,
        Holder: Entity = .uninit,
        Damage: f32 = 5,
    };
};
const ItemLooks = ItemLooksFile.ItemLooks;
const LooksInfo = ScriptExport.DataExports(ItemLooksFile, "ItemLooks", &.{}).info;

/// Stats.zig, another data file
const Stats = struct {
    Health: i32 = 10,
};
const StatsInfo = ScriptExport.DataExports(Stats, "Stats", &.{}).info;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,
    mHistories: Histories = .{},
    mLevel: Scene = undefined,
    /// where what is saved to a file goes, so a load never finds the original
    mSource: Scene = undefined,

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
        try engine_context.mTmplEditWorld.Init(engine_context);
        try self.mHistories.Init(engine_context, engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        self.mLevel = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mSource = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        //everything that holds asset handles goes while the asset manager is still alive, as in EngineContext.DeInit
        engine_context.mTmplEditWorld.Deinit(engine_context);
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

    /// A file of a few bytes and a handle to its asset, which is the caller's reference
    fn AssetFile(self: *TestWorld, file_name: []const u8) !AssetHandle {
        const engine_context = self.mEngineContext;
        try self.mTmpDir.dir.writeFile(engine_context.Io(), .{ .sub_path = file_name, .data = "//only named, never read" });
        return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = try self.TmpPath(file_name), .path_type = .Eng } });
    }

    /// A data file whose build is `info`, as if it had been built and loaded. The handle is the caller's reference
    fn DataFile(self: *TestWorld, file_name: []const u8, info: *const @import("../../Scripts/ScriptABI.zig").ScriptInfo) !AssetHandle {
        const engine_context = self.mEngineContext;
        const handle = try self.AssetFile(file_name);
        _ = try engine_context.mAssetManager.mECSManager.AddComponentSync(engine_context, handle.mID, DataAsset{ .mBuild = .{ ._Info = info, ._Kind = .Data } });
        return handle;
    }

    /// Saves `object` to a file and returns a handle to it, which is the caller's reference
    fn SaveFile(self: *TestWorld, object: anytype, file_name: []const u8) !AssetHandle {
        const engine_context = self.mEngineContext;
        const rel_path = try self.TmpPath(file_name);
        try TextSerializer.SerializeECSObject(engine_context, object, rel_path);
        return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = .Eng } });
    }

    fn Refs(self: *TestWorld, handle: AssetHandle) usize {
        return self.mEngineContext.mAssetManager.mECSManager.GetComponent(Assets.AssetMetaData, handle.mID).?.mRefs;
    }

    /// An entity in `scene` with a DataComponent for `file`, which keeps a reference of its own
    fn EntityWithDataIn(self: *TestWorld, scene: Scene, file: AssetHandle) !Entity {
        const engine_context = self.mEngineContext;
        const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        file.RetainAsset();
        const data = try entity.AddComponent(engine_context, DataComponent{ .mFile = file });
        try data.PostParse(engine_context, entity);
        return entity;
    }

    /// An entity in the level with a DataComponent for `file`
    fn EntityWithData(self: *TestWorld, file: AssetHandle) !Entity {
        return self.EntityWithDataIn(self.mLevel, file);
    }
};

fn LooksOf(object: Entity) *ItemLooks {
    return @ptrCast(@alignCast(object.GetComponent(DataComponent).?.Values().?.mData));
}

fn SetDamage(entity: Entity, damage: f32) !void {
    const data = entity.GetComponentMut(DataComponent).?;
    const looks: *ItemLooks = @ptrCast(@alignCast(data.Values().?.mData));
    looks.Damage = damage;
}

test "a DataComponent starts at its file's defaults, is saved by name, and read back when the object is loaded" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var file = try world.DataFile("ItemLooks.zig", &LooksInfo);
    defer file.ReleaseAsset();
    var icon = try world.AssetFile("sword.png");
    defer icon.ReleaseAsset();

    const sword = try world.EntityWithDataIn(world.mSource, file);
    try std.testing.expectEqual(@as(f32, 5), LooksOf(sword).Damage);
    try SetDamage(sword, 9);
    icon.RetainAsset();
    LooksOf(sword).Icon = .{ .mFile = icon };
    //something in the level it will be loaded into, which it wants by UUID
    const holder = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    LooksOf(sword).Holder = holder;

    var saved: ObjectFile(Entity) = .{ .mFile = try world.SaveFile(sword, "Sword.imen") };
    defer saved.Release();
    const loaded = try saved.Get(engine_context, world.mLevel);
    try std.testing.expectEqual(@as(f32, 9), LooksOf(loaded).Damage);
    try std.testing.expectEqual(icon.mID, LooksOf(loaded).Icon.mFile.mID);
    try std.testing.expectEqual(holder.GetUUID(), loaded.GetComponent(DataComponent).?.GetLink("Holder").?);
    try engine_context.mGameWorld.RelinkRefs(engine_context);
    try std.testing.expectEqual(holder.mID, LooksOf(loaded).Holder.mID);

    //a template's copy has the values, and no UUIDs to want anything by
    const tmpl: Tmpl(Entity) = .{ .mFile = saved.mFile };
    const copy = try tmpl.Spawn(engine_context, world.mLevel);
    try std.testing.expectEqual(@as(f32, 9), LooksOf(copy).Damage);
}

test "a duplicate's values are its own, and each holds its own reference on a file field" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var file = try world.DataFile("ItemLooks.zig", &LooksInfo);
    defer file.ReleaseAsset();
    var icon = try world.AssetFile("sword.png");
    defer icon.ReleaseAsset();

    const sword = try world.EntityWithData(file);
    icon.RetainAsset();
    LooksOf(sword).Icon = .{ .mFile = icon };
    try std.testing.expectEqual(@as(usize, 2), world.Refs(icon));

    const copy = try sword.Duplicate(engine_context);
    try std.testing.expectEqual(@as(usize, 3), world.Refs(icon));
    try SetDamage(copy, 1);
    try std.testing.expectEqual(@as(f32, 5), LooksOf(sword).Damage);
    try std.testing.expectEqual(@as(f32, 1), LooksOf(copy).Damage);

    //Play's copy of the world has values of its own too, pointing into the copy
    LooksOf(sword).Holder = copy;
    const sim_world = &engine_context.mSimulateWorld;
    try engine_context.mGameWorld.Copy(engine_context, sim_world);
    const sim_sword = sim_world.GetEntity(sword.mID);
    try std.testing.expect(LooksOf(sim_sword) != LooksOf(sword));
    try std.testing.expect(LooksOf(sim_sword).Holder.mManager == sim_world);
    try std.testing.expectEqual(@as(usize, 5), world.Refs(icon));
    sim_world.clearAndFree(engine_context, .All);
    try std.testing.expectEqual(@as(usize, 3), world.Refs(icon));
}

test "a file dropped on it gives it that file's fields at their defaults" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var looks_file = try world.DataFile("ItemLooks.zig", &LooksInfo);
    defer looks_file.ReleaseAsset();
    var stats_file = try world.DataFile("Stats.zig", &StatsInfo);
    defer stats_file.ReleaseAsset();

    const hero = try world.EntityWithData(looks_file);
    try SetDamage(hero, 9);
    //what a drop on the Data File row writes, then what runs after the edit
    const data = hero.GetComponentMut(DataComponent).?;
    stats_file.RetainAsset();
    data.mFile.ReleaseAsset();
    data.mFile = stats_file;
    try std.testing.expect(try Inspector.AfterEditFor(Entity, DataComponent)(engine_context, Inspector.ObjectRef.Of(hero)));

    const values = hero.GetComponent(DataComponent).?.Values().?;
    try std.testing.expect(values.mInfo == &StatsInfo);
    try std.testing.expectEqual(@as(i32, 10), @as(*Stats, @ptrCast(@alignCast(values.mData))).Health);
    //nothing more to do the next time
    try std.testing.expect(!try Inspector.AfterEditFor(Entity, DataComponent)(engine_context, Inspector.ObjectRef.Of(hero)));
}

test "an edit of its values is undone and redone with its step" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var file = try world.DataFile("ItemLooks.zig", &LooksInfo);
    defer file.ReleaseAsset();
    const sword = try world.EntityWithData(file);
    const uuid = sword.GetUUID();

    try Histories.Record(engine_context, sword, "Edit Data", SetDamage, .{ sword, 12 });
    try std.testing.expectEqual(@as(f32, 12), LooksOf(sword).Damage);

    try std.testing.expect(try Histories.Undo(engine_context, world.mHistories.Main(engine_context)));
    const undone = engine_context.mGameWorld.GetObjectByUUID(Entity, uuid).?;
    try std.testing.expectEqual(@as(f32, 5), LooksOf(undone).Damage);

    try std.testing.expect(try Histories.Redo(engine_context, world.mHistories.Main(engine_context)));
    const redone = engine_context.mGameWorld.GetObjectByUUID(Entity, uuid).?;
    try std.testing.expectEqual(@as(f32, 12), LooksOf(redone).Damage);
}

/// ItemLooks after an edit made since a script was built: the same name, the fields changed
const ItemLooksEditedFile = struct {
    pub const ItemLooks = struct {
        Damage: f32 = 5,
        Weight: u32 = 2,
    };
};
const EditedInfo = ScriptExport.DataExports(ItemLooksEditedFile, "ItemLooks", &.{}).info;

test "GetData hands back the values as the file's struct, and null for no DataComponent, another file's or a stale build" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var looks_file = try world.DataFile("ItemLooks.zig", &LooksInfo);
    defer looks_file.ReleaseAsset();
    var stats_file = try world.DataFile("Stats.zig", &StatsInfo);
    defer stats_file.ReleaseAsset();
    var edited_file = try world.DataFile("Edited.zig", &EditedInfo);
    defer edited_file.ReleaseAsset();

    const sword = try world.EntityWithData(looks_file);
    try std.testing.expectEqual(@as(f32, 5), sword.GetData(ItemLooks).?.Damage);
    sword.GetDataMut(ItemLooks).?.Damage = 7;
    try std.testing.expectEqual(@as(f32, 7), LooksOf(sword).Damage);
    //a struct written as the whole file is asked for as the file
    const hero = try world.EntityWithData(stats_file);
    try std.testing.expectEqual(@as(i32, 10), hero.GetData(Stats).?.Health);

    const plain = try world.mLevel.CreateEntity(engine_context, Entity.DefaultConfig);
    try std.testing.expect(plain.GetData(ItemLooks) == null);
    try std.testing.expect(hero.GetData(ItemLooks) == null);
    //the file changed since this struct was compiled: its build has other fields
    const stale = try world.EntityWithData(edited_file);
    try std.testing.expect(stale.GetData(ItemLooks) == null);
    try std.testing.expect(stale.GetData(ItemLooksEditedFile.ItemLooks) != null);

    //the layout is what is checked, not the name: the same fields in the same places agree
    try std.testing.expectEqual(ScriptExport.LayoutHash(ItemLooks), LooksInfo.mLayoutHash);
    try std.testing.expect(ScriptExport.LayoutHash(ItemLooks) != ScriptExport.LayoutHash(ItemLooksEditedFile.ItemLooks));
}

fn HitFor(entity: Entity, damage: f32, keep: bool) bool {
    entity.GetDataMut(ItemLooks).?.Damage = damage;
    return keep;
}

fn Keep(result: bool) bool {
    return result;
}

test "a change through GetDataMut in a transaction is kept with it, or dropped with it" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;

    var file = try world.DataFile("ItemLooks.zig", &LooksInfo);
    defer file.ReleaseAsset();
    const sword = try world.EntityWithData(file);

    _ = engine_context.mTransactions.RunTransaction(engine_context, HitFor, .{ sword, 1, false }, Keep);
    try std.testing.expectEqual(@as(f32, 5), sword.GetData(ItemLooks).?.Damage);
    _ = engine_context.mTransactions.RunTransaction(engine_context, HitFor, .{ sword, 3, true }, Keep);
    try std.testing.expectEqual(@as(f32, 3), sword.GetData(ItemLooks).?.Damage);
}
