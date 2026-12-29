//! A world's Timeline (Core/Timeline.zig) over components' values: written in place and through hooks' transactions, ones that
//! own memory and ones that don't, gone back and forward over any number of times, the whole world compared with what it was
//! (WorldHash). No window or GPU. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const WorldHash = @import("../../Core/WorldHash.zig");
const ECSTimeline = @import("../../ECS/ECSTimeline.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Player = @import("../../ECSObjects/Player.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const NameComponent = EntityComponents.NameComponent;
const TextComponent = EntityComponents.TextComponent;
const TransformComponent = EntityComponents.TransformComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const ActionComponent = EntityComponents.ActionComponent;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mWorld: *WorldManager,
    mScene: Scene = undefined,

    fn Init() !TestWorld {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        //UUIDs go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        const world = &engine_context.mGameWorld;
        try world.Init(engine_context);
        var self = TestWorld{ .mEngineContext = engine_context, .mWorld = world };
        self.mScene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: TestWorld) void {
        self.mWorld.Deinit(self.mEngineContext);
        _ = self.mEngineContext._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(self.mEngineContext);
    }

    fn NewEntity(self: TestWorld) !Entity {
        const entity = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        _ = try entity.AddComponent(self.mEngineContext, TextComponent{});
        _ = try entity.AddComponent(self.mEngineContext, RigidBodyComponent{});
        return entity;
    }

    fn Begin(self: TestWorld) void {
        self.mWorld.mTimeline.Begin(self.mEngineContext);
    }

    fn End(self: TestWorld) !void {
        try self.mWorld.mTimeline.End(self.mEngineContext);
    }

    fn Back(self: TestWorld) bool {
        return self.mWorld.mTimeline.Back(self.mEngineContext);
    }

    fn Forward(self: TestWorld) bool {
        return self.mWorld.mTimeline.Forward(self.mEngineContext);
    }
};

fn SetText(entity: Entity, text: []const u8) !void {
    try entity.GetComponentMut(TextComponent).?.SetText(entity.KeepFor(TextComponent), text);
}

fn TextOf(entity: Entity) []const u8 {
    return entity.GetComponent(TextComponent).?.mText.items;
}

fn Always(_: anyerror!void) bool {
    return true;
}

fn Never(_: anyerror!void) bool {
    return false;
}

test "values go back and forward, one entry at a time, whether or not they own memory" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.NewEntity();
    try SetText(entity, "one");
    try world.mWorld.mTimeline.Start(engine_context, world.mWorld);
    try std.testing.expect(!world.Back());

    world.Begin();
    try SetText(entity, "two, a good deal longer than the one before it");
    try entity.SetTranslation(engine_context, .{ .x = 2, .y = 0, .z = 0 });
    //a second write in the same entry: what is kept is from before the first
    try SetText(entity, "still two");
    try world.End();
    world.Begin();
    try SetText(entity, "three");
    try world.End();

    try std.testing.expect(world.Back());
    try std.testing.expectEqualStrings("still two", TextOf(entity));
    try std.testing.expectEqual(@as(f32, 2), entity.GetComponent(TransformComponent).?.GetTranslation().x);
    try std.testing.expect(world.Back());
    try std.testing.expectEqualStrings("one", TextOf(entity));
    try std.testing.expectEqual(@as(f32, 0), entity.GetComponent(TransformComponent).?.GetTranslation().x);
    try std.testing.expect(!world.Back());

    try std.testing.expect(world.Forward());
    try std.testing.expectEqualStrings("still two", TextOf(entity));
    try std.testing.expect(world.Forward());
    try std.testing.expectEqualStrings("three", TextOf(entity));
    try std.testing.expect(!world.Forward());
}

test "what a hook changes is kept when its transaction is, and nothing when it is dropped" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.NewEntity();
    try SetText(entity, "before");
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context, world.mWorld);

    const Hook = struct {
        fn Run(_: *EngineContext, target: Entity, text: []const u8) anyerror!void {
            try SetText(target, text);
        }
    };
    world.Begin();
    try engine_context.mTransactions.RunTransaction(engine_context, Hook.Run, .{ engine_context, entity, "dropped" }, Never);
    try world.End();
    try std.testing.expectEqual(@as(usize, 0), timeline.ChangedIn(0));

    world.Begin();
    try engine_context.mTransactions.RunTransaction(engine_context, Hook.Run, .{ engine_context, entity, "after" }, Always);
    try engine_context.mTransactions.RunTransaction(engine_context, Hook.Run, .{ engine_context, entity, "after that" }, Always);
    try world.End();
    try std.testing.expectEqual(@as(usize, 1), timeline.ChangedIn(1));
    try std.testing.expect(world.Back());
    try std.testing.expectEqualStrings("before", TextOf(entity));
    try std.testing.expect(world.Forward());
    try std.testing.expectEqualStrings("after that", TextOf(entity));
}

test "what was only looked at to be changed, or changed back, isn't kept" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.NewEntity();
    try SetText(entity, "same");
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context, world.mWorld);

    world.Begin();
    _ = entity.GetComponentMut(RigidBodyComponent).?;
    try SetText(entity, "other");
    try SetText(entity, "same");
    try world.End();
    try std.testing.expectEqual(@as(usize, 0), timeline.ChangedIn(0));
    //and what changes between entries never is
    try SetText(entity, "between");
    try std.testing.expect(world.Back());
    try std.testing.expectEqualStrings("between", TextOf(entity));
}

test "a new entry drops the ones gone back over, and the oldest can be dropped" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.NewEntity();
    try SetText(entity, "0");
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context, world.mWorld);
    for ([_][]const u8{ "1", "2", "3" }) |text| {
        world.Begin();
        try SetText(entity, text);
        try world.End();
    }

    try std.testing.expect(world.Back() and world.Back());
    world.Begin();
    try SetText(entity, "another 2");
    try world.End();
    try std.testing.expect(!world.Forward());
    try std.testing.expectEqual(@as(usize, 2), timeline.mCount);

    timeline.DropOldest(engine_context, 1);
    try std.testing.expect(world.Back());
    try std.testing.expectEqualStrings("1", TextOf(entity));
    try std.testing.expect(!world.Back());
    //only those the world is past: the one ahead stays
    timeline.DropOldest(engine_context, 5);
    try std.testing.expect(world.Forward());
    try std.testing.expectEqualStrings("another 2", TextOf(entity));
}

test "a held port stays held in a hook's copy and in the old value, though not in a copy of its object" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.mWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    _ = try player.AddComponent(engine_context, ActionComponent{ .mOn = true, .mStartTime = 5 });
    try world.mWorld.mTimeline.Start(engine_context, world.mWorld);

    const Hook = struct {
        fn Run(_: *EngineContext, target: Player) anyerror!void {
            target.GetComponentMut(ActionComponent).?.mFiresOn = .Released;
        }
    };
    world.Begin();
    try engine_context.mTransactions.RunTransaction(engine_context, Hook.Run, .{ engine_context, player }, Always);
    try world.End();
    try std.testing.expect(player.GetComponent(ActionComponent).?.mOn);
    world.Begin();
    player.GetComponentMut(ActionComponent).?.mOn = false;
    try world.End();
    try std.testing.expect(world.Back());
    try std.testing.expect(player.GetComponent(ActionComponent).?.mOn);
    try std.testing.expectEqual(@as(i64, 5), player.GetComponent(ActionComponent).?.mStartTime);
    try std.testing.expect(!(try player.Duplicate(engine_context)).GetComponent(ActionComponent).?.mOn);
}

const LETTERS = blk: {
    var letters: [128]u8 = undefined;
    for (&letters, 0..) |*letter, i| letter.* = 'a' + i % 26;
    break :blk letters;
};

/// Changes something of one of `entities`, in place or as a hook would
fn ChangeOne(engine_context: *EngineContext, entities: []const Entity, random: std.Random) !void {
    const Change = struct {
        fn Run(context: *EngineContext, entity: Entity, which: u32, value: u32) anyerror!void {
            const number: f32 = @floatFromInt(value % 100);
            switch (which) {
                0 => try entity.SetTranslation(context, .{ .x = number, .y = -number, .z = 1 }),
                1 => entity.GetComponentMut(RigidBodyComponent).?.SetVelocity(.{ .x = number, .y = 1, .z = 0 }),
                //anything from nothing to long
                2 => try SetText(entity, LETTERS[value % 7 ..][0 .. value % 110]),
                else => try entity.SetName(context, LETTERS[value % 11 ..][0 .. 1 + value % 60]),
            }
        }
    };
    const args = .{ engine_context, entities[random.uintLessThan(usize, entities.len)], random.uintLessThan(u32, 4), random.int(u32) };
    if (random.boolean()) return try engine_context.mTransactions.RunTransaction(engine_context, Change.Run, args, Always);
    try @call(.auto, Change.Run, args);
}

test "at random, back, forward and off another way, the world is always what it was there" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var entities: [12]Entity = undefined;
    for (&entities) |*entity| entity.* = try world.NewEntity();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context, world.mWorld);

    //the world after each entry there is, the first before any of them
    var worlds: std.ArrayList([]const WorldHash.Entry) = .empty;
    try worlds.append(arena.allocator(), try WorldHash.Gather(arena.allocator(), world.mWorld));
    var prng = std.Random.DefaultPrng.init(0x71AE);
    const random = prng.random();
    var gone_back: usize = 0;
    for (0..600) |_| {
        switch (random.uintLessThan(u32, 20)) {
            0...6 => {
                worlds.shrinkRetainingCapacity(timeline.mDone + 1);
                world.Begin();
                for (0..random.uintLessThan(usize, 7)) |_| try ChangeOne(engine_context, &entities, random);
                try world.End();
                try worlds.append(arena.allocator(), try WorldHash.Gather(arena.allocator(), world.mWorld));
            },
            7...13 => gone_back += @intFromBool(world.Back()),
            14...18 => _ = world.Forward(),
            else => {
                const before = timeline.mCount;
                timeline.DropOldest(engine_context, 1);
                for (timeline.mCount..before) |_| _ = worlds.orderedRemove(0);
            },
        }
        try std.testing.expectEqual(timeline.mCount + 1, worlds.items.len);
        try ExpectSame(worlds.items[timeline.mDone], try WorldHash.Gather(arena.allocator(), world.mWorld));
    }
    try std.testing.expect(gone_back > 100);
}

fn ExpectSame(expected: []const WorldHash.Entry, found: []const WorldHash.Entry) !void {
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found) |a, b| {
        if (std.meta.eql(a.mKey, b.mKey) and a.mHash == b.mHash) continue;
        std.debug.print("{s} {d}: {s} {s} isn't what it was\n", .{ @tagName(a.mKey.mKind), a.mKey.mID, a.mComponent, a.mField });
        return error.TestExpectedSameWorld;
    }
}

test "stopping gives back everything the old values took, whichever way they were left" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const entity = try world.NewEntity();
    const long = "long enough to be an allocation of its own, and then some";
    try SetText(entity, long);
    const held = world.mWorld.mMemory.Totals().Held;

    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context, world.mWorld);
    for (0..10) |i| {
        world.Begin();
        try SetText(entity, long[i..]);
        try entity.SetName(engine_context, long[i..]);
        try world.End();
    }
    for (0..10) |_| try std.testing.expect(world.Back());
    for (0..4) |_| try std.testing.expect(world.Forward());
    for (0..4) |_| try std.testing.expect(world.Back());
    try std.testing.expectEqualStrings(long, TextOf(entity));
    try std.testing.expect(world.mWorld.mMemory.Totals().Held > held);
    timeline.Stop(engine_context);
    try std.testing.expectEqual(held, world.mWorld.mMemory.Totals().Held);
    //and it can be started again
    try timeline.Start(engine_context, world.mWorld);
    try std.testing.expect(!world.Back());
}

test "two values are the same by what is in them" {
    const Same = ECSTimeline.Same;
    const allocator = std.testing.allocator;
    var a = TextComponent{};
    defer a.mText.deinit(allocator);
    var b = TextComponent{};
    defer b.mText.deinit(allocator);
    try a.SetText(allocator, "text");
    try b.mText.ensureTotalCapacity(allocator, 100);
    try b.SetText(allocator, "text");
    try std.testing.expect(Same(&a, &b));
    try b.SetText(allocator, "test");
    try std.testing.expect(!Same(&a, &b));
    const nan = std.math.nan(f32);
    try std.testing.expect(Same(&[_]f32{ 1, nan }, &[_]f32{ 1, nan }));
    try std.testing.expect(!Same(&@as(?u32, 1), &@as(?u32, null)));
}
