//! TimerComponent (ECSComponents/Shared/TimerComponent.zig) on all four object types: it starts on its world's clock
//! when it comes into the world, saves only its settings, and TimerSystem lists it on the pass it ends. No window,
//! renderer or asset manager needed. Run with `zig build test-engine`.
const std = @import("std");
const TestClocks = @import("TestClocks.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Timer = @import("../../Core/Timer.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const TimerComponent = @import("../../ECSComponents/Shared/TimerComponent.zig");
const TimerSystem = @import("../../Core/TimerSystem.zig");

const S = std.time.ns_per_s;

/// An editor world with nothing started but what saving and loading need (see SerializerTests)
const TestWorld = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{
            .mEngineContext = try std.heap.page_allocator.create(EngineContext),
            .mTmpDir = std.testing.tmpDir(.{}),
        };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mEditorWorld.Init(engine_context);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn FilePath(self: *TestWorld, file_name: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.mEngineContext.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ self.mTmpDir.sub_path, file_name });
    }

    /// Runs the world's game for `seconds`, in passes no longer than its clocks take at once
    fn RunFor(self: *TestWorld, seconds: i64) void {
        const pass = TestClocks.QUARTER;
        for (0..@intCast(@divExact(seconds * S, pass))) |_| TestClocks.Advance(&self.mEngineContext.mEditorWorld.mClocks, pass);
    }

    /// A new object of type obj_t, made the way the editor makes one (`blank` for one to load a file into)
    fn New(self: *TestWorld, comptime obj_t: type, blank: bool) !obj_t {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mEditorWorld;
        return switch (obj_t) {
            Entity => blk: {
                const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
                break :blk try scene.CreateEntity(engine_context, if (blank) Entity.BlankConfig else Entity.DefaultConfig);
            },
            Scene => if (blank) try world.mSManager.CreateBlankScene(engine_context) else try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig),
            Player => try world.CreatePlayer(engine_context, if (blank) Player.BlankConfig else Player.DefaultConfig),
            GameContext => try world.CreateGameContext(engine_context, if (blank) GameContext.BlankConfig else GameContext.DefaultConfig),
            else => @compileError("not an object type"),
        };
    }
};

fn FileName(comptime obj_t: type) []const u8 {
    return switch (obj_t) {
        Entity => "timer.imen",
        Scene => "timer.imsc",
        Player => "timer.impl",
        GameContext => "timer.imgc",
        else => @compileError("not an object type"),
    };
}

test "a timer starts on its world's clock when added, and saves only its settings, on all four object types" {
    inline for (.{ Entity, Scene, Player, GameContext }) |obj_t| {
        const world = try TestWorld.Init();
        defer world.Deinit();
        const engine_context = world.mEngineContext;
        const clocks = &engine_context.mEditorWorld.mClocks;

        //added 5 s into the game: it starts there, not at 0
        world.RunFor(5);
        const object = try world.New(obj_t, false);
        _ = try object.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = Timer.Seconds(1.5), .mRepeat = true, .mClock = .Unscaled } });
        const timer = object.GetComponent(TimerComponent).?.mTimer;
        try std.testing.expectEqual(@as(i64, 0), timer.Elapsed(clocks.Now(.Unscaled)));

        const path = try world.FilePath(FileName(obj_t));
        try TextSerializer.SerializeECSObject(engine_context, object, path);

        //loaded 2 s later: its settings come back, and it starts from when it was loaded
        world.RunFor(2);
        const loaded = try world.New(obj_t, true);
        try TextSerializer.DeserializeECSObj(engine_context, loaded, path);
        const loaded_timer = loaded.GetComponent(TimerComponent).?.mTimer;
        try std.testing.expectEqual(Timer.Seconds(1.5), loaded_timer.mLength);
        try std.testing.expect(loaded_timer.mRepeat);
        try std.testing.expectEqual(Timer.Clock.Unscaled, loaded_timer.mClock);
        try std.testing.expectEqual(@as(i64, 0), loaded_timer.Elapsed(clocks.Now(.Unscaled)));

        //and goes on with the clock
        world.RunFor(1);
        try std.testing.expectEqual(@as(i64, S), loaded.GetComponent(TimerComponent).?.mTimer.Elapsed(clocks.Now(.Unscaled)));
    }
}

test "TimerSystem lists the objects whose timer ended this pass, by type" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const world_manager = &engine_context.mEditorWorld;

    const rules = try world.New(GameContext, false);
    _ = try rules.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = S } });
    const spawner = try world.New(Entity, false);
    _ = try spawner.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = S / 2, .mRepeat = true } });
    const level = try world.New(Scene, false);
    _ = try level.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = 2 * S } });
    //paused straight away: never ends
    const player = try world.New(Player, false);
    _ = try player.AddComponent(engine_context, TimerComponent{ .mTimer = .{ .mLength = S } });
    player.GetComponentMut(TimerComponent).?.mTimer.Pause(0);

    //two seconds in quarter-second passes: the spawner every other pass, the rules at 1 s, the level at 2 s
    for (1..9) |pass| {
        TestClocks.Advance(&world_manager.mClocks, TestClocks.QUARTER);
        var ended = try TimerSystem.Run(engine_context, world_manager);
        const spawner_ended = pass % 2 == 0;
        try std.testing.expectEqual(@as(usize, @intFromBool(spawner_ended)), ended.Of(Entity).items.len);
        if (spawner_ended) try std.testing.expectEqual(spawner.mID, ended.Of(Entity).items[0]);
        try std.testing.expectEqual(@as(usize, @intFromBool(pass == 4)), ended.Of(GameContext).items.len);
        try std.testing.expectEqual(@as(usize, @intFromBool(pass == 8)), ended.Of(Scene).items.len);
        try std.testing.expectEqual(@as(usize, 0), ended.Of(Player).items.len);
        try std.testing.expectEqual(pass % 2 == 1, ended.IsEmpty());
    }

    //the start of the next tick, before its game step: the Game clock stands still, so nothing ends
    world_manager.mClocks.BeginTick();
    var held = try TimerSystem.Run(engine_context, world_manager);
    try std.testing.expect(held.IsEmpty());
}
