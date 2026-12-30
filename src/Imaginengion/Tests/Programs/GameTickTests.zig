//! What a played world does each pass (Programs/GameTick.zig), the same for a built game's world and the editor's Play:
//! the order a tick and a game step run things in, how many of each a pass has, and what doesn't depend on how long a
//! pass is. No window or renderer needed, and no DLL is built: the script here is
//! exported in-process (ScriptExport.Exports) and put straight onto an asset. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Timer = @import("../../Core/Timer.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickRerun = @import("../../Programs/TickRerun.zig");
const DrawBlend = @import("../../Core/DrawBlend.zig");
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScenePhysicsComponent = @import("../../ECSComponents/SComponents.zig").PhysicsComponent;
const ScriptComponent = EntityComponents.ScriptComponent;
const ActionComponent = EntityComponents.ActionComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const TransformComponent = EntityComponents.TransformComponent;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");

const Ran = enum { Input, Fuse, AlwaysTick, GameTick, LateGameTick };

/// What ran, in order. One script and one program write to it, never at once
var gRan: [64]Ran = undefined;
var gRanCount: usize = 0;
/// Whether OnAlwaysTick is noted: the tests of the rest are clearer without
var gNotesAlways: bool = false;

fn Note(ran: Ran) void {
    gRan[gRanCount] = ran;
    gRanCount += 1;
}

fn ExpectRan(expected: []const Ran) !void {
    try std.testing.expectEqualSlices(Ran, expected, gRan[0..gRanCount]);
    gRanCount = 0;
}

/// Notes each of its hooks as it runs, and what it could read
const Recorder = struct {
    /// how many times it saw its object's port pressed
    mPresses: u32 = 0,
    /// how far down its object was before physics, and after
    mBefore: f32 = 0,
    mAfter: f32 = 0,
    mWantsLock: bool = false,
    /// OnAlwaysTick: how many there were, the time they say went by, and whether OnSpawn had run before the first
    mAlways: u32 = 0,
    mAlwaysSeconds: f32 = 0,
    mSpawned: bool = false,
    mSpawnedFirst: bool = false,

    pub fn OnGameTick(self: *Recorder, engine_context: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        Note(.GameTick);
        if (owner.GetComponent(ActionComponent).?.mStarted) self.mPresses += 1;
        self.mBefore = HeightOf(owner);
        if (self.mWantsLock) engine_context.mInputManager.RequestRelativeMouse();
        return .Continue;
    }

    pub fn OnLateGameTick(self: *Recorder, _: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        Note(.LateGameTick);
        self.mAfter = HeightOf(owner);
        return .Continue;
    }

    pub fn OnAlwaysTick(self: *Recorder, _: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        if (gNotesAlways) Note(.AlwaysTick);
        if (self.mAlways == 0) self.mSpawnedFirst = self.mSpawned;
        self.mAlways += 1;
        self.mAlwaysSeconds += owner.AlwaysStep();
        return .Continue;
    }

    pub fn OnSpawn(self: *Recorder, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        self.mSpawned = true;
        return .Continue;
    }

    pub fn Fuse(_: *Recorder, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        Note(.Fuse);
        return .Continue;
    }
};
const RecorderExports = ScriptExport.Exports(Recorder, "Recorder", &.{});

fn HeightOf(entity: Entity) f32 {
    return entity.GetComponent(TransformComponent).?.GetTranslation().y;
}

/// A world of `world_type` with one falling body in it, which has a port and a Recorder. It stands in for the program too
fn TestGame(comptime world_type: EngineContext.WorldType) type {
    return struct {
        const Self = @This();
        mEngineContext: *EngineContext,
        mInput: TickInput = .empty,
        mRerun: TickRerun = .empty,
        mHandle: AssetHandle = .uninit,
        mBody: Entity = .uninit,
        mRecorder: *Recorder = undefined,
        /// what the input does: presses the port, pauses the game or goes on with it, stops it
        mPress: bool = false,
        mPause: ?bool = null,
        mStop: bool = false,
        mTreeItems: usize = 0,

        fn Init() !*Self {
            const self = try std.heap.page_allocator.create(Self);
            self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
            const engine_context = self.mEngineContext;
            engine_context.* = .{};
            const keep_allocator = engine_context.Keep();
            engine_context._Internal.ThreadPool = std.Io.Threaded.init(keep_allocator, .{ .concurrent_limit = .nothing, .async_limit = .nothing });
            const asset_manager = &engine_context.mAssetManager;
            try asset_manager.Init(engine_context);
            const world = self.World();
            try world.Init(engine_context);

            //a loaded script asset, as if its DLL had handed it over
            const asset_id = try asset_manager.mECSManager.CreateEntity();
            _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
            var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
            _ = try file_meta_data.mRelPath.print(keep_allocator, "scripts/Recorder.zig", .{});
            _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
            _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.ScriptAsset{ ._Info = &RecorderExports.info });
            self.mHandle = .{ .mID = asset_id, .mManager = asset_manager };

            const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
            _ = try scene.AddComponent(engine_context, ScenePhysicsComponent{});
            self.mBody = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
            _ = try self.mBody.AddComponent(engine_context, ColliderComponent{});
            _ = try self.mBody.AddComponent(engine_context, RigidBodyComponent{});
            _ = try self.mBody.AddComponent(engine_context, ActionComponent{});
            self.mHandle.RetainAsset();
            const script = try ECSObject.Core(Entity).AddScript(self.mBody, engine_context, self.mHandle);
            self.mRecorder = @ptrCast(@alignCast(ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?.mData));
            gRanCount = 0;
            return self;
        }

        fn Deinit(self: *Self) void {
            const engine_context = self.mEngineContext;
            const keep_allocator = engine_context.Keep();
            self.mInput.Deinit(keep_allocator);
            self.mRerun.Deinit(keep_allocator);
            self.World().Deinit(engine_context);
            self.mHandle.ReleaseAsset();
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

        fn World(self: *Self) *WorldManager {
            return self.mEngineContext.World(world_type);
        }

        pub fn HandOutInput(self: *Self, engine_context: *EngineContext, _: *const TickInput) !void {
            Note(.Input);
            self.mTreeItems = self.World().mBVH.Tree(.GameLayer).mItems.items.len;
            if (self.mPress) {
                try self.mBody.PushAction(engine_context, true);
                try self.mBody.PushAction(engine_context, false);
                self.mPress = false;
            }
            if (self.mPause) |pause| self.World().mClocks.SetPaused(pause);
        }

        pub fn IsPlaying(self: *const Self) bool {
            return !self.mStop;
        }

        /// A pass of the loop coming `seconds` after the last one
        fn Pass(self: *Self, seconds: f32) !void {
            const engine_context = self.mEngineContext;
            engine_context.mDT = seconds;
            engine_context.mScheduler.BeginLoop(engine_context, 0, &.{world_type});
            try GameTick.Run(world_type, engine_context, self, &self.mInput, &self.mRerun);
            //up to where its frame is drawn, which must change nothing for the game
            try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{self.World()});
            try DrawBlend.Blend(engine_context, self.World());
        }
    };
}

/// A pass exactly a tick long, and a little over so rounding can't tip it under
const TICK: f32 = 1.0 / 60.0 + 0.00001;

fn ExpectOrder(comptime world_type: EngineContext.WorldType) !void {
    const game = try TestGame(world_type).Init();
    defer game.Deinit();
    _ = try game.mBody.After(game.mEngineContext, game.mRecorder, Timer.Seconds(0.001), .Fuse, .{});

    try game.Pass(TICK);
    try ExpectRan(&.{ .Input, .Fuse, .GameTick, .LateGameTick });
    //the tree had what is in the world, and physics came between the two hooks
    try std.testing.expectEqual(@as(usize, 1), game.mTreeItems);
    try std.testing.expect(game.mRecorder.mAfter < game.mRecorder.mBefore);

    //a pass too short for a tick runs nothing, and a long one several
    try game.Pass(0.001);
    try ExpectRan(&.{});
    try game.Pass(2 * TICK);
    try ExpectRan(&.{ .Input, .GameTick, .LateGameTick, .Input, .GameTick, .LateGameTick });
}

test "a built game's world: its input, then timers, OnGameTick, physics and OnLateGameTick, in each tick" {
    try ExpectOrder(.Game);
}

test "the editor's played world runs in the same order" {
    try ExpectOrder(.Simulate);
}

test "paused, the input and Always timers go on and the game doesn't, and a press then isn't kept for after" {
    const game = try TestGame(.Game).Init();
    defer game.Deinit();
    game.mPause = true;
    _ = try game.mBody.After(game.mEngineContext, game.mRecorder, Timer.Seconds(0.001), .Fuse, .{ .Clock = .Always });
    game.mPress = true;
    try game.Pass(TICK);
    try ExpectRan(&.{ .Input, .Fuse });
    const height = HeightOf(game.mBody);
    try game.Pass(TICK);
    try ExpectRan(&.{.Input});
    try std.testing.expectEqual(height, HeightOf(game.mBody));

    //going on takes effect in the tick of the press that does it
    game.mPause = false;
    try game.Pass(TICK);
    try ExpectRan(&.{ .Input, .GameTick, .LateGameTick });
    try std.testing.expectEqual(@as(u32, 0), game.mRecorder.mPresses);
}

test "OnAlwaysTick runs once every tick, before the game steps, however fast the game goes and while it is paused" {
    const game = try TestGame(.Game).Init();
    defer game.Deinit();
    gNotesAlways = true;
    defer gNotesAlways = false;
    const recorder = game.mRecorder;
    _ = try game.mBody.After(game.mEngineContext, recorder, Timer.Seconds(0.001), .Fuse, .{ .Clock = .Always });

    game.mPause = true;
    try game.Pass(TICK);
    try ExpectRan(&.{ .Input, .Fuse, .AlwaysTick });
    try std.testing.expect(recorder.mSpawnedFirst);
    game.mPause = false;
    try game.Pass(TICK);
    try ExpectRan(&.{ .Input, .AlwaysTick, .GameTick, .LateGameTick });
    game.World().mClocks.SetScale(0.5);
    try game.Pass(2 * TICK);
    try ExpectRan(&.{ .Input, .AlwaysTick, .Input, .AlwaysTick, .GameTick, .LateGameTick });
    game.World().mClocks.SetScale(2);
    try game.Pass(TICK);
    try ExpectRan(&.{ .Input, .AlwaysTick, .GameTick, .LateGameTick, .GameTick, .LateGameTick });
    try std.testing.expectEqual(@as(u32, 5), recorder.mAlways);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0 / 60.0), recorder.mAlwaysSeconds, 0.0001);
}

test "a press is read by exactly one OnGameTick, however often they come" {
    for ([_]f32{ 0.25, 1, 3 }) |scale| {
        const game = try TestGame(.Game).Init();
        defer game.Deinit();
        game.World().mClocks.SetScale(scale);
        game.mPress = true;
        for (0..8) |_| try game.Pass(TICK);
        gRanCount = 0;
        try std.testing.expectEqual(@as(u32, 1), game.mRecorder.mPresses);
    }
}

test "how long the passes are, or the game's speed, changes nothing about how a body falls" {
    const Fall = struct {
        /// Where the body is after 60 game steps, in passes `seconds` long at `scale`
        fn After(seconds: f32, scale: f32) !f32 {
            const game = try TestGame(.Game).Init();
            defer game.Deinit();
            game.World().mClocks.SetScale(scale);
            while (game.World().mClocks.mGameStep < 60) {
                try game.Pass(seconds);
                gRanCount = 0;
            }
            try std.testing.expectEqual(@as(u64, 60), game.World().mClocks.mGameStep);
            return HeightOf(game.mBody);
        }
    };
    const expected = try Fall.After(TICK, 1);
    try std.testing.expect(expected < -4);
    //to the bit, not nearly
    try std.testing.expectEqual(expected, try Fall.After(0.0037, 1));
    try std.testing.expectEqual(expected, try Fall.After(0.0151, 1));
    try std.testing.expectEqual(expected, try Fall.After(TICK, 0.5));
    try std.testing.expectEqual(expected, try Fall.After(TICK, 0.3));
}

test "the game keeps the mouse locked between its game steps, until they run and don't ask" {
    const game = try TestGame(.Game).Init();
    defer game.Deinit();
    const action_input = &game.World().mActionInput;
    game.mRecorder.mWantsLock = true;
    try game.Pass(TICK);
    try std.testing.expect(action_input.mLocksMouse);
    //the ask itself is the program's to make to the window
    try std.testing.expect(!game.mEngineContext.mInputManager.mRelativeMouseRequested);
    try game.Pass(0.001);
    try std.testing.expect(action_input.mLocksMouse);
    //paused, for a pause menu's sake
    game.mPause = true;
    try game.Pass(TICK);
    try std.testing.expect(!action_input.mLocksMouse);
    gRanCount = 0;
}

test "input that stops the game is the last thing that runs" {
    const game = try TestGame(.Game).Init();
    defer game.Deinit();
    game.mStop = true;
    try game.Pass(3 * TICK);
    try ExpectRan(&.{.Input});
}
