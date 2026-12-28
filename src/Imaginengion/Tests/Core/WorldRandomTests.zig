//! WorldManager.Random, each world's random numbers for gameplay (Core/WorldRandom.zig): the same numbers again from the same
//! seed, started over every tick and game step, whenever the seed was set and whatever was drawn or paused in between, and
//! another seed in a copy (pressing Play) or a cleared world.
//! No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickInput = @import("../../Inputs/TickInput.zig");

const TestWorlds = struct {
    mEngineContext: *EngineContext,

    fn Init() !*TestWorlds {
        const self = try std.heap.page_allocator.create(TestWorlds);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //the first seed is drawn from the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mGameWorld.Init(engine_context);
        try engine_context.mSimulateWorld.Init(engine_context);
        return self;
    }

    fn Deinit(self: *TestWorlds) void {
        const engine_context = self.mEngineContext;
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }
};

fn Draw(random: std.Random, out: []u64) void {
    for (out) |*number| number.* = random.int(u64);
}

test "the same seed gives the same numbers, from the world or from an object in it" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const world = &engine_context.mGameWorld;
    const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);

    var first: [8]u64 = undefined;
    var again: [8]u64 = undefined;
    try world.SeedRandom(engine_context, 1234);
    Draw(world.Random(engine_context), &first);
    //seeded from an object: the same world's generator
    try entity.SeedRandom(engine_context, 1234);
    Draw(entity.Random(engine_context), &again);
    try std.testing.expectEqualSlices(u64, &first, &again);

    //and it moves on: the next numbers aren't those again
    Draw(scene.Random(engine_context), &again);
    try std.testing.expect(!std.mem.eql(u64, &first, &again));

    //a float is from 0 to 1
    for (0..100) |_| {
        const number = entity.Random(engine_context).float(f32);
        try std.testing.expect(number >= 0 and number < 1);
    }
}

test "a game keeps the seed it started with, and a copy or a cleared world gets another" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const world = &engine_context.mGameWorld;
    const copy = &engine_context.mSimulateWorld;

    try std.testing.expect(world.mRandom.mStartSeed == null);
    world.StartRandom(engine_context);
    const seed = world.mRandom.mStartSeed.?;
    //neither starting again, drawing nor a seed of the game's own changes it
    world.StartRandom(engine_context);
    _ = world.Random(engine_context).int(u64);
    try world.SeedRandom(engine_context, 99);
    try std.testing.expectEqual(seed, world.mRandom.mStartSeed.?);
    try std.testing.expectEqual(@as(u64, 99), world.mRandom.mSeed);

    //a copy doesn't carry on where this one had got to
    try world.Copy(engine_context, copy);
    try std.testing.expect(copy.mRandom.mStartSeed == null);
    var from_world: [8]u64 = undefined;
    var from_copy: [8]u64 = undefined;
    Draw(world.Random(engine_context), &from_world);
    Draw(copy.Random(engine_context), &from_copy);
    try std.testing.expect(!std.mem.eql(u64, &from_world, &from_copy));
    try std.testing.expect(copy.mRandom.mStartSeed.? != seed);

    world.clearAndFree(engine_context, .All);
    try std.testing.expect(world.mRandom.mStartSeed == null);
}

/// Stands in for the program: runs ticks of the game world, drawing a number in each one's input and in its game step
const Game = struct {
    mEngineContext: *EngineContext,
    mInput: TickInput = .empty,
    /// how many more numbers than that each part draws, which nothing later may notice
    mExtra: usize = 0,
    mInInput: std.ArrayList(u64) = .empty,
    /// one for each tick that had a game step
    mInSteps: std.ArrayList(u64) = .empty,

    fn Deinit(self: *Game) void {
        self.mInput.Deinit(self.mEngineContext.Keep());
        self.mInInput.deinit(std.testing.allocator);
        self.mInSteps.deinit(std.testing.allocator);
    }

    fn Note(self: *Game, numbers: *std.ArrayList(u64)) !void {
        const random = self.mEngineContext.mGameWorld.Random(self.mEngineContext);
        try numbers.append(std.testing.allocator, random.int(u64));
        for (0..self.mExtra) |_| _ = random.int(u64);
    }

    pub fn HandOutInput(self: *Game, _: *EngineContext, _: *const TickInput) !void {
        try self.Note(&self.mInInput);
    }

    pub fn IsPlaying(_: *const Game) bool {
        return true;
    }

    fn Run(self: *Game, ticks: usize) !void {
        const clocks = &self.mEngineContext.mGameWorld.mClocks;
        for (0..ticks) |_| {
            const step = clocks.mGameStep;
            try GameTick.Tick(.Game, self.mEngineContext, self, &self.mInput);
            //the tick's last step has drawn nothing of its own, so these are its first
            if (clocks.mGameStep != step) try self.Note(&self.mInSteps);
        }
    }

    fn Forget(self: *Game) void {
        self.mInInput.clearRetainingCapacity();
        self.mInSteps.clearRetainingCapacity();
    }
};

test "a seed gives the same numbers whenever it is set, whatever was drawn, paused or slowed down since" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const world = &engine_context.mGameWorld;
    var game = Game{ .mEngineContext = engine_context };
    defer game.Deinit();

    try game.Run(3);
    try world.SeedRandom(engine_context, 77);
    game.Forget();
    try game.Run(12);
    var steps: [12]u64 = undefined;
    @memcpy(&steps, game.mInSteps.items);
    var inputs: [12]u64 = undefined;
    @memcpy(&inputs, game.mInInput.items);
    //no two of them are the same, a tick's input and its step included
    var all = steps ++ inputs;
    std.mem.sort(u64, &all, {}, std.sort.asc(u64));
    for (all[0 .. all.len - 1], all[1..]) |number, next| try std.testing.expect(number != next);

    //later in the game, with more drawn
    try game.Run(20);
    try world.SeedRandom(engine_context, 77);
    game.Forget();
    game.mExtra = 5;
    try game.Run(12);
    try std.testing.expectEqualSlices(u64, &steps, game.mInSteps.items);
    try std.testing.expectEqualSlices(u64, &inputs, game.mInInput.items);

    //paused for a while, then at a third of the speed: more ticks, the same steps
    try world.SeedRandom(engine_context, 77);
    game.Forget();
    try game.Run(4);
    world.mClocks.SetPaused(true);
    try game.Run(9);
    world.mClocks.SetPaused(false);
    world.mClocks.SetScale(1.0 / 3.0);
    while (game.mInSteps.items.len < 12) try game.Run(1);
    try std.testing.expect(game.mInInput.items.len > 30);
    try std.testing.expectEqualSlices(u64, &steps, game.mInSteps.items);

    //and another seed gives others
    world.mClocks.SetScale(1);
    try world.SeedRandom(engine_context, 78);
    game.Forget();
    try game.Run(12);
    for (steps, game.mInSteps.items) |number, other| try std.testing.expect(number != other);
}

test "a hook of a batch that sets the seed is run on its own" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const world = &engine_context.mGameWorld;
    world.StartRandom(engine_context);

    const Hook = struct {
        var gRefused: std.atomic.Value(u32) = .init(0);
        var gSet: u32 = 0;
        fn Run(context: *EngineContext, index: usize) bool {
            if (index != 2) return true;
            context.mGameWorld.SeedRandom(context, 1234) catch {
                _ = gRefused.fetchAdd(1, .monotonic);
                return false;
            };
            gSet += 1;
            return true;
        }
        fn Keep(kept: bool) bool {
            return kept;
        }
    };
    try engine_context.mTransactions.RunBatch(engine_context, 4, Hook.Run, .{engine_context}, Hook.Keep);
    try std.testing.expectEqual(@as(u32, 1), Hook.gRefused.load(.monotonic));
    try std.testing.expectEqual(@as(u32, 1), Hook.gSet);
    try std.testing.expectEqual(@as(u64, 1234), world.mRandom.mSeed);
}
