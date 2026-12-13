//! WorldManager.Random, each world's random numbers for gameplay: seeded from the OS when first asked for, the same
//! numbers again from the same seed, and seeded anew in a copy (pressing Play) or a cleared world.
//! No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");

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
    world.SeedRandom(1234);
    Draw(world.Random(engine_context), &first);
    //seeded from an object: the same world's generator
    entity.SeedRandom(1234);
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

test "unseeded it is seeded from the OS, and a copy or a cleared world is seeded anew" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const world = &engine_context.mGameWorld;
    const copy = &engine_context.mSimulateWorld;

    try std.testing.expect(world.mRandom == null);
    _ = world.Random(engine_context).int(u64);
    try std.testing.expect(world.mRandom != null);

    //a copy doesn't carry on where this one had got to
    world.SeedRandom(99);
    try world.Copy(engine_context, copy);
    try std.testing.expect(copy.mRandom == null);
    var from_world: [8]u64 = undefined;
    var from_copy: [8]u64 = undefined;
    Draw(world.Random(engine_context), &from_world);
    Draw(copy.Random(engine_context), &from_copy);
    try std.testing.expect(!std.mem.eql(u64, &from_world, &from_copy));

    world.clearAndFree(engine_context, .All);
    try std.testing.expect(world.mRandom == null);
}
