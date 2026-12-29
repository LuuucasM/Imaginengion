//! Stepping a paused game back and forward (Programs/GameStepper.zig): over the ticks nothing moves in, back to the oldest
//! kept, forward again and no further than the newest, and going on from there. No window or GPU. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const GameStepper = @import("../../Programs/GameStepper.zig");
const PlayerInput = @import("../../Programs/PlayerInput.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const Snapshot = @import("../Core/TimelineTests.zig").Snapshot;

/// A ball thrown through a world with nothing in its way, stepped as the editor does it
const Game = struct {
    mEngineContext: *EngineContext,
    mWorld: *WorldManager,
    mStepper: GameStepper = .empty,
    mInput: TickInput = .empty,
    mScene: Scene = undefined,
    mBall: Entity = undefined,
    /// The game's own pause menu opens in the tick this is
    mPausesAt: u64 = 0,
    /// Something made at the start of the tick this is
    mMakesAt: u64 = 0,

    fn Init() !*Game {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        const world = &engine_context.mSimulateWorld;
        try world.Init(engine_context);
        world.mPlayed = true;
        world.mRandom.Start(5, &world.mClocks);
        const self = try std.heap.page_allocator.create(Game);
        self.* = .{ .mEngineContext = engine_context, .mWorld = world };
        self.mScene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mBall = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try self.mBall.AddComponent(engine_context, EntityComponents.RigidBodyComponent{});
        self.mBall.GetComponentMut(EntityComponents.RigidBodyComponent).?.SetVelocity(.{ .x = 60, .y = 0, .z = 0 });
        return self;
    }

    fn Deinit(self: *Game) void {
        const engine_context = self.mEngineContext;
        self.mStepper.Deinit(engine_context.Keep());
        self.mInput.Deinit(engine_context.Keep());
        self.mWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn HandOutInput(self: *Game, engine_context: *EngineContext, input: *const TickInput) !void {
        try PlayerInput.HandOut(engine_context, self.mWorld, self, input);
        if (self.mWorld.mClocks.mTick == self.mPausesAt) self.mWorld.mClocks.SetPaused(true);
        if (self.mWorld.mClocks.mTick == self.mMakesAt) _ = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    }

    pub fn IsPlaying(_: *const Game) bool {
        return true;
    }

    /// `count` ticks, which a held game has none of (EditorProgram.OnUpdate)
    fn Ticks(self: *Game, count: usize) !void {
        if (self.mStepper.mIsHeld) return;
        for (0..count) |_| {
            try GameTick.BuildTree(.Simulate, self.mEngineContext);
            try self.mStepper.BeforeTick(self.mEngineContext, self.mWorld);
            try GameTick.Tick(.Simulate, self.mEngineContext, self, &self.mInput);
            self.mInput.Clear();
            try self.mStepper.AfterTick(self.mEngineContext, self.mWorld);
        }
    }

    fn TogglePause(self: *Game) !void {
        try self.mStepper.TogglePause(self.mEngineContext, self.mWorld, &self.mInput);
    }

    fn Step(self: *Game, steps: i32) !void {
        self.mStepper.Ask(self.mWorld, steps);
        try self.mStepper.TakeSteps(.Simulate, self.mEngineContext);
    }

    fn X(self: *const Game) f32 {
        return self.mBall.GetComponent(TransformComponent).?.GetTranslation().x;
    }

    fn Steps(self: *const Game) u64 {
        return self.mWorld.mClocks.mGameStep;
    }
};

test "paused, each step back is one game step, over the ticks nothing moved in, and forward they come again" {
    const game = try Game.Init();
    defer game.Deinit();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var x: [11]f32 = undefined;
    x[0] = game.X();
    for (1..11) |i| {
        try game.Ticks(1);
        x[i] = game.X();
        try std.testing.expect(x[i] > x[i - 1]);
    }
    //running, there is nothing to step
    try game.Step(-1);
    try std.testing.expect(!game.mStepper.mIsHeld);
    try std.testing.expectEqual(x[10], game.X());

    try game.TogglePause();
    try game.Ticks(50);
    try std.testing.expectEqual(@as(u64, 10), game.Steps());
    const newest = try Snapshot.Of(arena.allocator(), game.mWorld);
    //nothing is ahead yet, and asking leaves the game's ticks going
    try game.Step(1);
    try std.testing.expect(!game.mStepper.mIsHeld and !game.mStepper.CanStepForward(game.mWorld));
    for (1..11) |i| {
        try game.Step(-1);
        try std.testing.expectEqual(x[10 - i], game.X());
        //no ticks go by meanwhile, which would drop what is ahead
        try game.Ticks(3);
    }
    //the oldest there is
    try std.testing.expect(!game.mStepper.CanStepBack(game.mWorld));
    try game.Step(-1);
    try std.testing.expectEqual(x[0], game.X());

    //several asked for in one pass, as a held key can
    try game.Step(4);
    try std.testing.expectEqual(x[4], game.X());
    try game.Step(6);
    try std.testing.expectEqual(x[10], game.X());
    //where it was, the paused ticks after it too, and no further however often it is asked
    try newest.ExpectNow(arena.allocator(), game.mWorld);
    try std.testing.expect(!game.mStepper.CanStepForward(game.mWorld));
    try game.Step(3);
    try newest.ExpectNow(arena.allocator(), game.mWorld);
    //drawn where it is, not on its way there
    try std.testing.expect(!game.mBall.GetComponent(TransformComponent).?._HasMoved());
    try game.Step(-1);
    try std.testing.expectEqual(x[9], game.X());
    try std.testing.expect(game.mStepper.CanStepForward(game.mWorld));
}

test "going on from where it was stepped back to plays out as it did, another way when something else is done" {
    const game = try Game.Init();
    defer game.Deinit();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    try game.Ticks(20);
    const twenty = try Snapshot.Of(arena.allocator(), game.mWorld);
    try game.TogglePause();
    try game.Ticks(5);
    try game.Step(-8);
    try std.testing.expectEqual(@as(u64, 12), game.Steps());
    try game.TogglePause();
    try std.testing.expect(!game.mStepper.IsPaused(game.mWorld));
    try game.Ticks(8);
    try twenty.ExpectNow(arena.allocator(), game.mWorld);
    //what was ahead is gone, and what it went over since is there
    try game.TogglePause();
    try game.Step(-1);
    try std.testing.expectEqual(@as(u64, 19), game.Steps());
}

test "a game its own menu paused is stepped too, and its menu goes on when it is let go of" {
    const game = try Game.Init();
    defer game.Deinit();
    game.mPausesAt = 6;
    try game.Ticks(10);
    try std.testing.expectEqual(@as(u64, 5), game.Steps());
    //back to before the menu, and to where it was with it open
    try game.Step(-1);
    try std.testing.expectEqual(@as(u64, 4), game.Steps());
    try std.testing.expect(!game.mWorld.mClocks.IsPaused());
    try game.Step(1);
    try std.testing.expectEqual(@as(u64, 5), game.Steps());
    try std.testing.expect(game.mWorld.mClocks.IsPaused());
    //its ticks go on, so its menu works, and it is still what paused it
    try game.TogglePause();
    try std.testing.expect(!game.mStepper.mIsHeld);
    try std.testing.expect(game.mWorld.mClocks.IsPaused());
    const tick = game.mWorld.mClocks.mTick;
    try game.Ticks(2);
    try std.testing.expectEqual(tick + 2, game.mWorld.mClocks.mTick);
    try game.TogglePause();
    try std.testing.expect(!game.mWorld.mClocks.IsPaused());
}

test "a key down where the game was stepped to, and not any more, is let go of as it goes on" {
    const game = try Game.Init();
    defer game.Deinit();
    const keep_allocator = game.mEngineContext.Keep();
    try game.Ticks(3);
    try game.mInput.mEntries.append(keep_allocator, .{ .Event = .{ .KeyboardPressed = .{ ._InputCode = .W, ._Repeat = 0 } } });
    try game.Ticks(3);
    try game.mInput.mEntries.append(keep_allocator, .{ .Event = .{ .KeyboardReleased = .{ ._InputCode = .W } } });
    try game.Ticks(3);
    try game.TogglePause();
    try game.Step(-4);
    try std.testing.expect(game.mWorld.mActionInput.IsHeld(.{ .Key = .W }));
    try game.TogglePause();
    try game.Ticks(1);
    try std.testing.expect(!game.mWorld.mActionInput.IsHeld(.{ .Key = .W }));
}

test "slow motion steps a whole game step, and what a step made goes and comes" {
    const game = try Game.Init();
    defer game.Deinit();
    const count = game.mWorld.mEManager.mECSManager.NumWithComponent(EntityComponents.NameComponent);
    //every fourth tick has a game step
    game.mWorld.mClocks.SetScale(0.25);
    game.mMakesAt = 20;
    try game.Ticks(20);
    const steps = game.Steps();
    try game.TogglePause();
    try game.Step(-1);
    try std.testing.expectEqual(steps - 1, game.Steps());
    try std.testing.expectEqual(count, game.mWorld.mEManager.mECSManager.NumWithComponent(EntityComponents.NameComponent));
    try game.Step(-1);
    try std.testing.expectEqual(steps - 2, game.Steps());
    try game.Step(2);
    try std.testing.expectEqual(steps, game.Steps());
    try std.testing.expectEqual(count + 1, game.mWorld.mEManager.mECSManager.NumWithComponent(EntityComponents.NameComponent));
}

test "the last game steps are kept, however long it was paused since" {
    const game = try Game.Init();
    defer game.Deinit();
    const timeline = &game.mWorld.mTimeline;
    try game.Ticks(GameStepper.KEPT_STEPS + 40);
    try std.testing.expectEqual(@as(usize, GameStepper.KEPT_STEPS), timeline.mDone);
    try game.TogglePause();
    try game.Ticks(500);
    try std.testing.expectEqual(@as(usize, GameStepper.KEPT_STEPS + 500), timeline.mDone);
    try game.Step(-GameStepper.KEPT_STEPS);
    try std.testing.expectEqual(@as(u64, 40), game.Steps());
    try std.testing.expect(!game.mStepper.CanStepBack(game.mWorld));
}

test "something made between two ticks leaves nothing before it to step back to" {
    const game = try Game.Init();
    defer game.Deinit();
    try game.Ticks(5);
    try game.TogglePause();
    _ = try game.mScene.CreateEntity(game.mEngineContext, Entity.DefaultConfig);
    try game.Step(-1);
    try std.testing.expectEqual(@as(u64, 5), game.Steps());
    //and from there on it can be again
    try game.TogglePause();
    try game.Ticks(3);
    try game.TogglePause();
    try game.Step(-9);
    try std.testing.expectEqual(@as(u64, 5), game.Steps());
}
