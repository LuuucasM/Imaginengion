//! A script's variables (Scripts/ScriptValues.zig): saved by name and read back, an entity by its UUID; given their own
//! copy with their object (Play's world copy, Duplicate) and pointed at the right objects; and carried over to a new
//! build of the script by name. No DLL is built: the scripts here are exported in-process (ScriptExport.Exports) and
//! put straight onto an asset, the way a loaded script's DLL would be.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScriptComponent = EntityComponents.ScriptComponent;
const OnGameTickScript = EntityComponents.OnGameTickScript;
const OnCollisionBeginScript = EntityComponents.OnCollisionBeginScript;
const UntypedScriptTag = EntityComponents.UntypedScriptTag;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const CollisionInfo = @import("../../Physics/Collisions.zig").CollisionInfo;
const Vec3 = @import("../../Math/MathTypes.zig").Vec3;
const CollisionMask = @import("../../Physics/CollisionMask.zig");
const UIManager = @import("../../UI/UIManager.zig");
const NumberFieldComponent = @import("../../ECSComponents/UIComponents.zig").NumberFieldComponent;

/// A script that chases something, with one variable of most kinds
const Chaser = struct {
    mTarget: Entity = .uninit,
    mSpeed: f32 = 7.0,
    mMode: enum { Chase, Wait } = .Chase,
    mOffset: Vec3(f32) = .{ .x = 0, .y = 1, .z = 0 },

    pub fn OnGameTick(_: *Chaser, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const ChaserExports = ScriptExport.Exports(Chaser, "Chaser", &.{});

/// Chaser after an edit: mSpeed kept, mMode's values reordered with one added, mOffset made a f32 and mTarget gone, a
/// new variable, and a second hook
const ChaserEdited = struct {
    mMode: enum { Idle, Wait, Chase } = .Idle,
    mSpeed: f32 = 1.0,
    mOffset: f32 = 0.5,
    mJumps: u32 = 3,

    pub fn OnGameTick(_: *ChaserEdited, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
    pub fn OnCollisionBegin(_: *ChaserEdited, _: *EngineContext, _: Entity, _: Entity, _: *const CollisionInfo) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const ChaserEditedExports = ScriptExport.Exports(ChaserEdited, "ChaserEdited", &.{});

/// A scene script, to put on an entity by mistake
const SceneRule = struct {
    pub fn OnSceneStart(_: *SceneRule, _: *EngineContext, _: Scene) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const SceneRuleExports = ScriptExport.Exports(SceneRule, "SceneRule", &.{});

const TestWorlds = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = .uninit,

    fn Init() !*TestWorlds {
        const self = try std.heap.page_allocator.create(TestWorlds);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs are drawn from the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        try engine_context.mSimulateWorld.Init(engine_context);
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorlds) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        //the scripts give their variables back to the assets first
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mSerializer.Deinit(keep_allocator);

        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);

        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A loaded script asset running `info`, as if its DLL had handed it over. The handle is the caller's reference
    fn ScriptAssetFor(self: *TestWorlds, info: *const ScriptABI.ScriptInfo) !AssetHandle {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        const keep_allocator = engine_context.Keep();
        const asset_id = try asset_manager.mECSManager.CreateEntity();
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
        var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
        _ = try file_meta_data.mRelPath.print(keep_allocator, "scripts/Chaser.zig", .{});
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, ScriptAsset{ ._Info = info });
        return .{ .mID = asset_id, .mManager = asset_manager };
    }

    /// An entity with a script running `handle` (which keeps a reference of its own), and the script child
    fn EntityWithScript(self: *TestWorlds, handle: AssetHandle) !struct { Entity, Entity } {
        const engine_context = self.mEngineContext;
        const entity = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        handle.RetainAsset();
        const script = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle);
        return .{ entity, script };
    }
};

fn ChaserOf(script: Entity) *Chaser {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

test "a script gets its own variables and a tag for each of its hooks, or none for the wrong kind of object" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    _, const script = try worlds.EntityWithScript(handle);
    try std.testing.expect(script.HasComponent(OnGameTickScript));
    try std.testing.expect(!script.HasComponent(OnCollisionBeginScript));
    try std.testing.expectEqual(@as(f32, 7.0), ChaserOf(script).mSpeed);

    //a scene script on an entity has nothing to run
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var scene_handle = try worlds.ScriptAssetFor(&SceneRuleExports.info);
    defer scene_handle.ReleaseAsset();
    _, const wrong = try worlds.EntityWithScript(scene_handle);
    try std.testing.expect(wrong.HasComponent(UntypedScriptTag));
}

test "a script's vector resets to what the script starts it with" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    try engine_context.mEditorWorld.Init(engine_context);
    defer engine_context.mEditorWorld.Deinit(engine_context);
    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    _, const script = try worlds.EntityWithScript(handle);
    ChaserOf(script).mOffset = .{ .x = 7, .y = 8, .z = 9 };

    const ui_scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const panel = try ui_scene.CreateEntity(engine_context, Entity.DefaultConfig);
    try ScriptValues.BuildFields(engine_context, panel, panel, script);
    //mTarget, mSpeed, mMode, then mOffset: its label and its numbers
    var rows = panel.GetIterator(.Child);
    for (0..3) |_| _ = rows.next().?;
    var row_parts = rows.next().?.GetIterator(.Child);
    _ = row_parts.next().?;
    var parts = row_parts.next().?.GetIterator(.Child);
    var resets: [3]f32 = undefined;
    for (&resets) |*reset| {
        _ = parts.next().?; //its axis box
        reset.* = UIManager.GetUIComponent(parts.next().?, NumberFieldComponent).?.mReset;
    }
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 0 }, &resets);
}

test "engine code sets a script's variable by name, and a name or kind it hasn't is an error" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    try ScriptValues.Set(script, "mTarget", ball);
    try ScriptValues.Set(script, "mSpeed", @as(f32, 2.5));
    try std.testing.expectEqual(ball.mID, ChaserOf(script).mTarget.mID);
    try std.testing.expectEqual(@as(f32, 2.5), ChaserOf(script).mSpeed);

    try std.testing.expectError(error.NoSuchVariable, ScriptValues.Set(script, "mTargets", ball));
    try std.testing.expectError(error.NoSuchVariable, ScriptValues.Set(script, "mSpeed", @as(u32, 2)));

    //an enum by its value's name, without the script's enum type
    try ScriptValues.Set(script, "mMode", .Wait);
    try std.testing.expectEqual(.Wait, ChaserOf(script).mMode);
    try std.testing.expectError(error.NoSuchValue, ScriptValues.Set(script, "mMode", .Sleep));
    try std.testing.expectError(error.NoSuchVariable, ScriptValues.Set(script, "mSpeed", .Wait));
}

test "a script's variables are saved by name and read back, an entity once it is found by its UUID" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const keep_allocator = engine_context.Keep();

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    const chaser = ChaserOf(script);
    chaser.mTarget = ball;
    chaser.mSpeed = 3.5;
    chaser.mMode = .Wait;
    chaser.mOffset.z = 2;

    var out: std.Io.Writer.Allocating = .init(keep_allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    const component = script.GetComponent(ScriptComponent).?;
    try ScriptValues.Write(component, ScriptValues.InstanceOf(component).?, &write_stream);

    const parsed = try std.json.parseFromSlice(std.json.Value, keep_allocator, out.written(), .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("Wait", parsed.value.object.get("mMode").?.string);

    _, const loaded = try worlds.EntityWithScript(handle);
    try ScriptValues.Read(engine_context, loaded, parsed.value);
    //the entity is set once it is looked for
    try std.testing.expect(!ChaserOf(loaded).mTarget.IsActive());
    try ScriptValues.Relink(engine_context, &engine_context.mGameWorld);

    const read = ChaserOf(loaded);
    try std.testing.expectEqual(ball.mID, read.mTarget.mID);
    try std.testing.expectEqual(@as(f32, 3.5), read.mSpeed);
    try std.testing.expectEqual(.Wait, read.mMode);
    try std.testing.expectEqual(@as(f32, 2), read.mOffset.z);
}

/// Saves `script`'s variables and hands back what mTarget was saved as, null if it was left out
fn SavedTarget(script: Entity) !?u64 {
    const allocator = std.testing.allocator;
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    const component = script.GetComponent(ScriptComponent).?;
    try ScriptValues.Write(component, ScriptValues.InstanceOf(component).?, &write_stream);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, out.written(), .{});
    defer parsed.deinit();
    const target = parsed.value.object.get("mTarget") orelse return null;
    return switch (target) {
        .integer => |n| @intCast(n),
        .number_string => |text| try std.fmt.parseInt(u64, text, 10),
        else => error.NotAUUID,
    };
}

/// Reads mTarget back as if a file saved it pointing at `uuid`
fn ReadTarget(engine_context: *EngineContext, script: Entity, uuid: u64) !void {
    const allocator = std.testing.allocator;
    const json = try std.fmt.allocPrint(allocator, "{{\"mTarget\":{d}}}", .{uuid});
    defer allocator.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();
    try ScriptValues.Read(engine_context, script, parsed.value);
}

test "a variable whose object isn't loaded saves what it wants, however many times it is saved" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    _, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, 123456);

    try ScriptValues.Relink(engine_context, &engine_context.mGameWorld);
    try std.testing.expect(!ChaserOf(script).mTarget.IsActive());
    try std.testing.expectEqual(@as(?u64, 123456), try SavedTarget(script));
    //editing another variable changes nothing about it
    ChaserOf(script).mSpeed = 1;
    try ScriptValues.SyncLinks(script);
    try std.testing.expectEqual(@as(?u64, 123456), try SavedTarget(script));
}

test "saving an object keeps what its script is waiting for, and reading that file in links it" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const scratch_allocator = engine_context.Scratch();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(scratch_allocator, ".zig-cache/tmp/{s}/ball.imen", .{tmp.sub_path});

    //the ball's file exists, but it isn't loaded
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const uuid = ball.GetUUID();
    try TextSerializer.SerializeECSObject(engine_context, ball, path);
    try ball.Delete(engine_context);

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, uuid);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    try TextSerializer.WriteObject(&write_stream, scratch_allocator, entity);
    const saved = try std.fmt.allocPrint(scratch_allocator, "\"mTarget\":{d}", .{uuid});
    try std.testing.expect(std.mem.indexOf(u8, out.written(), saved) != null);

    const loaded = try worlds.mScene.CreateEntity(engine_context, Entity.BlankConfig);
    try TextSerializer.DeserializeECSObj(engine_context, loaded, path);
    try std.testing.expectEqual(loaded.mID, ChaserOf(script).mTarget.mID);
}

test "a variable keeps what it wants when its object goes away, and links to the next one with that UUID" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const game_world = &engine_context.mGameWorld;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const uuid = ball.GetUUID();
    _, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, uuid);
    try ScriptValues.Relink(engine_context, game_world);
    try std.testing.expectEqual(ball.mID, ChaserOf(script).mTarget.mID);

    try ball.Delete(engine_context);
    try std.testing.expect(!ChaserOf(script).mTarget.IsActive());
    try std.testing.expectEqual(@as(?u64, uuid), try SavedTarget(script));

    //the same object loaded again is a new entity with the same UUID
    const new_ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try game_world.mEManager.AddUUID(engine_context.Keep(), uuid, new_ball.mID);
    try ScriptValues.Relink(engine_context, game_world);
    try std.testing.expectEqual(new_ball.mID, ChaserOf(script).mTarget.mID);
}

test "relinking never replaces a live object or fills an emptied variable" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const game_world = &engine_context.mGameWorld;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const other = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, ball.GetUUID());

    //set by a script while it was still waiting
    ChaserOf(script).mTarget = other;
    try ScriptValues.Relink(engine_context, game_world);
    try std.testing.expectEqual(other.mID, ChaserOf(script).mTarget.mID);
    try std.testing.expectEqual(@as(?u64, other.GetUUID()), try SavedTarget(script));

    //emptied by a script: it stays empty and saves as empty, even though it remembers what it wanted
    ChaserOf(script).mTarget = .uninit;
    try ScriptValues.Relink(engine_context, game_world);
    try std.testing.expectEqual(Entity.NullObject, ChaserOf(script).mTarget.mID);
    try std.testing.expectEqual(@as(?u64, null), try SavedTarget(script));
}

test "an edit makes a variable want what it points at, and Clear makes it want nothing" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const game_world = &engine_context.mGameWorld;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const dropped = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const uuid = dropped.GetUUID();
    _, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, 123456);

    //a row dropped on it, and then that object closed: it waits for that one, not the one it was saved with
    ChaserOf(script).mTarget = dropped;
    try ScriptValues.SyncLinks(script);
    try dropped.Delete(engine_context);
    try std.testing.expectEqual(@as(?u64, uuid), try SavedTarget(script));

    //its Clear
    ChaserOf(script).mTarget = .uninit;
    try ScriptValues.SyncLinks(script);
    try std.testing.expectEqual(@as(?u64, null), script.GetComponent(ScriptComponent).?.GetLink("mTarget"));

    const new_ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try game_world.mEManager.AddUUID(engine_context.Keep(), uuid, new_ball.mID);
    try ScriptValues.Relink(engine_context, game_world);
    try std.testing.expectEqual(Entity.NullObject, ChaserOf(script).mTarget.mID);
}

test "a variable waiting in the world Play copies links in the copy, and the original keeps waiting" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const sim_world = &engine_context.mSimulateWorld;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    _, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, 123456);

    try engine_context.mGameWorld.Copy(engine_context, sim_world);
    const sim_script = sim_world.GetEntity(script.mID);
    try std.testing.expectEqual(sim_world, ChaserOf(sim_script).mTarget.mManager);

    const sim_scene: Scene = .{ .mID = worlds.mScene.mID, .mManager = sim_world };
    const loaded_in_play = try sim_scene.CreateEntity(engine_context, Entity.DefaultConfig);
    try sim_world.mEManager.AddUUID(engine_context.Keep(), 123456, loaded_in_play.mID);
    try ScriptValues.Relink(engine_context, sim_world);

    try std.testing.expectEqual(loaded_in_play.mID, ChaserOf(sim_script).mTarget.mID);
    try std.testing.expect(!ChaserOf(script).mTarget.IsActive());
    try std.testing.expectEqual(@as(?u64, 123456), try SavedTarget(script));
}

test "a duplicate of a script waits for the same object" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, 123456);

    const copy = try entity.Duplicate(engine_context);
    var copy_scripts = copy.GetIterator(.Script);
    try std.testing.expectEqual(@as(?u64, 123456), try SavedTarget(copy_scripts.next().?));
}

test "code setting a variable replaces what it wanted" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    try ReadTarget(engine_context, script, 123456);

    try ScriptValues.Set(script, "mTarget", ball);
    try std.testing.expectEqual(@as(?u64, null), script.GetComponent(ScriptComponent).?.GetLink("mTarget"));
}

test "Play's copy of the world gives each script its own variables, pointing into the copy" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const sim_world = &engine_context.mSimulateWorld;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const ball = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    ChaserOf(script).mTarget = ball;
    ChaserOf(script).mSpeed = 2;

    try engine_context.mGameWorld.Copy(engine_context, sim_world);

    const sim_chaser = ChaserOf(sim_world.GetEntity(script.mID));
    try std.testing.expect(sim_chaser != ChaserOf(script));
    try std.testing.expectEqual(@as(f32, 2), sim_chaser.mSpeed);
    try std.testing.expectEqual(ball.mID, sim_chaser.mTarget.mID);
    try std.testing.expectEqual(sim_world, sim_chaser.mTarget.mManager);

    //played with, the original is left as it was
    sim_chaser.mSpeed = 9;
    try std.testing.expectEqual(@as(f32, 2), ChaserOf(script).mSpeed);
}

test "a duplicate's script points at the duplicate's own child, and keeps pointing at anything outside it" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    var handle = try worlds.ScriptAssetFor(&ChaserExports.info);
    defer handle.ReleaseAsset();
    const entity, const script = try worlds.EntityWithScript(handle);
    const child = try entity.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    ChaserOf(script).mTarget = child;
    ChaserOf(script).mSpeed = 4;

    const copy = try entity.Duplicate(engine_context);
    var copy_scripts = copy.GetIterator(.Script);
    const copy_chaser = ChaserOf(copy_scripts.next().?);
    var copy_children = copy.GetIterator(.Child);
    const copy_child = copy_children.next().?;
    try std.testing.expectEqual(@as(f32, 4), copy_chaser.mSpeed);
    try std.testing.expectEqual(copy_child.mID, copy_chaser.mTarget.mID);

    //something outside what was copied stays the same thing
    const outside = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    ChaserOf(script).mTarget = outside;
    const second = try entity.Duplicate(engine_context);
    var second_scripts = second.GetIterator(.Script);
    try std.testing.expectEqual(outside.mID, ChaserOf(second_scripts.next().?).mTarget.mID);
}

test "a new build of a script keeps the variables still in it by name, an enum by its value's name" {
    var old_value: Chaser = .{ .mSpeed = 3, .mMode = .Wait, .mOffset = .{ .x = 1, .y = 2, .z = 3 } };
    var new_value: ChaserEdited = .{};
    ScriptValues.CarryOver(&ChaserExports.info, @ptrCast(&old_value), &ChaserEditedExports.info, @ptrCast(&new_value));

    try std.testing.expectEqual(@as(f32, 3), new_value.mSpeed);
    try std.testing.expectEqual(.Wait, new_value.mMode);
    //another kind now, so its default
    try std.testing.expectEqual(@as(f32, 0.5), new_value.mOffset);
    try std.testing.expectEqual(@as(u32, 3), new_value.mJumps);
}

const Team = enum { Red, Blue, Neutral };

/// A script with a bit set, an enum set and a set of collision layers
const Picker = struct {
    mLayers: std.StaticBitSet(8) = .empty,
    mTeams: std.EnumSet(Team) = .initOne(.Blue),
    mHits: CollisionMask = .empty,

    pub fn OnGameTick(_: *Picker, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const PickerExports = ScriptExport.Exports(Picker, "Picker", &.{});

/// Picker after an edit: fewer bits, and its enum's values reordered with Blue gone and Green added
const PickerEdited = struct {
    mLayers: std.StaticBitSet(4) = .empty,
    mTeams: std.EnumSet(enum { Neutral, Green, Red }) = .empty,
    mHits: CollisionMask = .initOne(0),

    pub fn OnGameTick(_: *PickerEdited, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const PickerEditedExports = ScriptExport.Exports(PickerEdited, "PickerEdited", &.{});

fn PickerOf(script: Entity) *Picker {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

test "a bit set is saved as its set bits' numbers and an enum set as their names, and read back" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const keep_allocator = engine_context.Keep();

    var handle = try worlds.ScriptAssetFor(&PickerExports.info);
    defer handle.ReleaseAsset();
    _, const script = try worlds.EntityWithScript(handle);
    const picker = PickerOf(script);
    picker.mLayers.set(1);
    picker.mLayers.set(5);
    picker.mTeams = .initMany(&.{ .Red, .Neutral });
    picker.mHits.set(4);

    var out: std.Io.Writer.Allocating = .init(keep_allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    const component = script.GetComponent(ScriptComponent).?;
    try ScriptValues.Write(component, ScriptValues.InstanceOf(component).?, &write_stream);
    //a collision layer by its number, which renaming it in the editor doesn't change
    try std.testing.expectEqualStrings("{\"mLayers\":[1,5],\"mTeams\":[\"Red\",\"Neutral\"],\"mHits\":[4]}", out.written());

    const parsed = try std.json.parseFromSlice(std.json.Value, keep_allocator, out.written(), .{});
    defer parsed.deinit();
    _, const loaded = try worlds.EntityWithScript(handle);
    try ScriptValues.Read(engine_context, loaded, parsed.value);
    const read = PickerOf(loaded);
    try std.testing.expectEqual(picker.mLayers.mask, read.mLayers.mask);
    try std.testing.expectEqual(picker.mHits.mBits.mask, read.mHits.mBits.mask);
    //Blue was the default, and the saved set doesn't have it
    try std.testing.expect(read.mTeams.contains(.Red) and read.mTeams.contains(.Neutral) and !read.mTeams.contains(.Blue));

    //a bit past the variable's and a name its enum hasn't are left out
    const odd = try std.json.parseFromSlice(std.json.Value, keep_allocator, "{\"mLayers\":[2,9],\"mTeams\":[\"Green\",\"Blue\"]}", .{});
    defer odd.deinit();
    try ScriptValues.Read(engine_context, loaded, odd.value);
    try std.testing.expectEqual(@as(u8, 0b100), read.mLayers.mask);
    try std.testing.expectEqual(@as(usize, 1), read.mTeams.count());
    try std.testing.expect(read.mTeams.contains(.Blue));
}

test "engine code sets a bit set, and an enum set by its values' names" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();

    var handle = try worlds.ScriptAssetFor(&PickerExports.info);
    defer handle.ReleaseAsset();
    _, const script = try worlds.EntityWithScript(handle);

    var layers: std.StaticBitSet(8) = .empty;
    layers.set(3);
    try ScriptValues.Set(script, "mLayers", layers);
    try std.testing.expectEqual(@as(u8, 0b1000), PickerOf(script).mLayers.mask);
    try ScriptValues.Set(script, "mHits", CollisionMask.initOne(7));
    try std.testing.expect(PickerOf(script).mHits.isSet(7) and PickerOf(script).mHits.count() == 1);
    //a bit set of another size is another kind of variable
    try std.testing.expectError(error.NoSuchVariable, ScriptValues.Set(script, "mLayers", std.StaticBitSet(4).empty));

    //an enum the engine has of its own, with the same names
    const EngineTeam = enum { Neutral, Red };
    try ScriptValues.Set(script, "mTeams", std.EnumSet(EngineTeam).initOne(.Neutral));
    try std.testing.expect(PickerOf(script).mTeams.contains(.Neutral) and !PickerOf(script).mTeams.contains(.Blue));

    //a name it hasn't changes nothing
    const Other = enum { Red, Purple };
    try std.testing.expectError(error.NoSuchValue, ScriptValues.Set(script, "mTeams", std.EnumSet(Other).initMany(&.{ .Red, .Purple })));
    try std.testing.expect(PickerOf(script).mTeams.contains(.Neutral) and !PickerOf(script).mTeams.contains(.Red));
}

test "a new build keeps a bit set's bits by number and an enum set's by name" {
    var old_value: Picker = .{};
    old_value.mLayers.set(1);
    old_value.mLayers.set(6);
    old_value.mTeams = .initMany(&.{ .Red, .Blue });
    old_value.mHits.set(9);
    var new_value: PickerEdited = .{};
    new_value.mTeams.insert(.Green);
    ScriptValues.CarryOver(&PickerExports.info, @ptrCast(&old_value), &PickerEditedExports.info, @ptrCast(&new_value));

    //bit 6 is past the new build's 4
    try std.testing.expectEqual(@as(u4, 0b10), new_value.mLayers.mask);
    try std.testing.expect(new_value.mHits.isSet(9) and new_value.mHits.count() == 1);
    //Blue is gone, Red kept wherever it is now, and Green wasn't in what was carried over
    try std.testing.expectEqual(@as(usize, 1), new_value.mTeams.count());
    try std.testing.expect(new_value.mTeams.contains(.Red));
}

/// A script with hidden variables (names starting with _) next to a shown one
const Spawner = struct {
    mSpeed: f32 = 1.0,
    _mSpawned: Entity = .uninit,
    _mCount: u32 = 0,

    pub fn OnGameTick(_: *Spawner, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};
const SpawnerExports = ScriptExport.Exports(Spawner, "Spawner", &.{});

fn SpawnerOf(script: Entity) *Spawner {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

test "a variable starting with _ is in the table but hidden, and isn't saved or read" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const keep_allocator = engine_context.Keep();

    const fields = SpawnerExports.info.Fields();
    try std.testing.expectEqual(@as(usize, 3), fields.len);
    try std.testing.expect(!fields[0].IsHidden());
    try std.testing.expect(fields[1].IsHidden() and fields[2].IsHidden());

    var handle = try worlds.ScriptAssetFor(&SpawnerExports.info);
    defer handle.ReleaseAsset();
    const pipe = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    SpawnerOf(script).mSpeed = 4;
    SpawnerOf(script)._mSpawned = pipe;
    SpawnerOf(script)._mCount = 3;

    var out: std.Io.Writer.Allocating = .init(keep_allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    const component = script.GetComponent(ScriptComponent).?;
    try ScriptValues.Write(component, ScriptValues.InstanceOf(component).?, &write_stream);
    const parsed = try std.json.parseFromSlice(std.json.Value, keep_allocator, out.written(), .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(usize, 1), parsed.value.object.count());
    try std.testing.expect(parsed.value.object.get("mSpeed") != null);

    //one in a file, from before it was hidden, is left alone
    const old = try std.json.parseFromSlice(std.json.Value, keep_allocator, "{\"mSpeed\": 2, \"_mCount\": 9}", .{});
    defer old.deinit();
    _, const loaded = try worlds.EntityWithScript(handle);
    try ScriptValues.Read(engine_context, loaded, old.value);
    try std.testing.expectEqual(@as(f32, 2), SpawnerOf(loaded).mSpeed);
    try std.testing.expectEqual(@as(u32, 0), SpawnerOf(loaded)._mCount);
}

test "a hidden variable is copied with Play's world copy and pointed into the copy, and kept by a new build" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const sim_world = &engine_context.mSimulateWorld;

    var handle = try worlds.ScriptAssetFor(&SpawnerExports.info);
    defer handle.ReleaseAsset();
    const pipe = try worlds.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _, const script = try worlds.EntityWithScript(handle);
    SpawnerOf(script)._mSpawned = pipe;
    SpawnerOf(script)._mCount = 3;

    try engine_context.mGameWorld.Copy(engine_context, sim_world);
    const sim_spawner = SpawnerOf(sim_world.GetEntity(script.mID));
    try std.testing.expectEqual(pipe.mID, sim_spawner._mSpawned.mID);
    try std.testing.expectEqual(sim_world, sim_spawner._mSpawned.mManager);
    try std.testing.expectEqual(@as(u32, 3), sim_spawner._mCount);

    var rebuilt: Spawner = .{};
    ScriptValues.CarryOver(&SpawnerExports.info, @ptrCast(SpawnerOf(script)), &SpawnerExports.info, @ptrCast(&rebuilt));
    try std.testing.expectEqual(@as(u32, 3), rebuilt._mCount);
    try std.testing.expectEqual(pipe.mID, rebuilt._mSpawned.mID);
}
