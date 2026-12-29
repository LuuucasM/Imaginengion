//! What two runs of a game are compared by (Core/WorldHash.zig): the same for two worlds that are the same, wherever things
//! are in memory and however the loop's passes fell, and different when something of the game's is. No window and no GPU.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldHash = @import("../../Core/WorldHash.zig");
const RunLog = @import("../../Core/RunLog.zig");
const DrawBlend = @import("../../Core/DrawBlend.zig");
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickRerun = @import("../../Programs/TickRerun.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ColliderComponent = EntityComponents.ColliderComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const ScenePhysicsComponent = @import("../../ECSComponents/SComponents.zig").PhysicsComponent;

const TICKS = 240;

/// A pile of boxes falling onto a floor, some thrown at each other: plenty of contacts whose order could matter
const Pile = struct {
    mEngineContext: *EngineContext,
    mInput: TickInput = .empty,
    mRerun: TickRerun = .empty,
    mBoxes: [12]Entity = undefined,
    /// the tick a box is pushed a hair, 0 for never
    mPushAt: u64 = 0,
    mLog: *RunLog,
    mComparing: bool,

    fn Init(log: *RunLog, comparing: bool) !*Pile {
        const self = try std.heap.page_allocator.create(Pile);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mLog = log, .mComparing = comparing };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try engine_context.mGameWorld.Init(engine_context);
        const no_uuid: Entity.CreateConfig = .{ .bAddUUID = false, .bAddName = true, .bAddTransform = true };
        const scene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, .{ .bAddSceneName = true, .bAddSceneUUID = false });
        _ = try scene.AddComponent(engine_context, ScenePhysicsComponent{});
        const floor = try scene.CreateEntity(engine_context, no_uuid);
        _ = try floor.AddComponent(engine_context, ColliderComponent{ .mShape = .Box, .mBoxSize = .{ .x = 50, .y = 1, .z = 50 }, .mCollisionFilter = Filter() });
        for (&self.mBoxes, 0..) |*box, i| {
            const n: f32 = @floatFromInt(i);
            box.* = try scene.CreateEntity(engine_context, no_uuid);
            _ = try box.AddComponent(engine_context, ColliderComponent{ .mShape = if (i % 3 == 0) .Sphere else .Box, .mCollisionFilter = Filter() });
            _ = try box.AddComponent(engine_context, RigidBodyComponent{});
            try box.SetTranslation(engine_context, .{ .x = @mod(n, 3) * 0.7, .y = 1.5 + n * 0.8, .z = 0 });
            box.GetComponentMut(RigidBodyComponent).?.SetVelocity(.{ .x = @mod(n, 5) - 2, .y = 0, .z = 0 });
        }
        return self;
    }

    fn Filter() @FieldType(ColliderComponent, "mCollisionFilter") {
        var filter: @FieldType(ColliderComponent, "mCollisionFilter") = .default;
        filter.CategoryMask.set(0);
        filter.RespondMask.set(0);
        return filter;
    }

    fn Deinit(self: *Pile) void {
        const engine_context = self.mEngineContext;
        self.mInput.Deinit(engine_context.Keep());
        self.mRerun.Deinit(engine_context.Keep());
        engine_context.mGameWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn HandOutInput(self: *Pile, _: *EngineContext, _: *const TickInput) !void {
        if (self.mPushAt == 0 or self.mEngineContext.mGameWorld.mClocks.mTick != self.mPushAt) return;
        self.mBoxes[5].GetComponentMut(RigidBodyComponent).?.AddVelocity(.{ .x = 0.0001, .y = 0, .z = 0 });
    }

    pub fn IsPlaying(self: *const Pile) bool {
        return self.mEngineContext.mGameWorld.mClocks.mTick < TICKS;
    }

    pub fn AfterTick(self: *Pile, engine_context: *EngineContext) !void {
        const world = &engine_context.mGameWorld;
        const entries = try WorldHash.Gather(engine_context.Scratch(), world);
        const tick: u32 = @intCast(world.mClocks.mTick);
        if (self.mComparing) try self.mLog.Compare(std.testing.allocator, tick, entries) else try self.mLog.Add(std.testing.allocator, tick, entries);
    }

    /// Plays it to the end in passes this long over and over, drawing each
    fn Play(self: *Pile, passes: []const f32) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mGameWorld;
        var pass: usize = 0;
        while (self.IsPlaying()) : (pass += 1) {
            engine_context.mDT = passes[pass % passes.len];
            engine_context.mScheduler.BeginLoop(engine_context, 0, &.{.Game});
            try GameTick.Run(.Game, engine_context, self, &self.mInput, &self.mRerun);
            try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
            try DrawBlend.Blend(engine_context, world);
        }
    }
};

/// The differences between two runs of the pile, the second at another frame rate with a box pushed in tick `push_at`
fn RunTwice(log: *RunLog, push_at: u64) !void {
    {
        const first = try Pile.Init(log, false);
        defer first.Deinit();
        try first.Play(&.{1.0 / 60.0});
        try std.testing.expect(first.mEngineContext.mGameWorld.mPhysicsManager._CollisionManager._TouchingLast.items.len > 5);
    }
    log.mStates.clearRetainingCapacity();
    const second = try Pile.Init(log, true);
    defer second.Deinit();
    second.mPushAt = push_at;
    try second.Play(&.{ 1.0 / 240.0, 1.0 / 100.0, 1.0 / 37.0 });
}

test "a pile of falling boxes comes out the same twice, after every tick, whatever the frame rate" {
    var log: RunLog = .empty;
    defer log.Deinit(std.testing.allocator);
    try RunTwice(&log, 0);
    for (log.Differences()) |difference| std.debug.print("tick {d}: {s}.{s}\n", .{ difference.mTick, difference.mComponent, difference.mField });
    try std.testing.expectEqual(@as(usize, 0), log.Differences().len);
}

test "the smallest push is found, in the tick it happened" {
    var log: RunLog = .empty;
    defer log.Deinit(std.testing.allocator);
    try RunTwice(&log, 100);
    const differences = log.Differences();
    try std.testing.expect(differences.len > 0);
    try std.testing.expectEqual(@as(u32, 100), differences[0].mTick);
    const found = for (differences) |difference| {
        if (difference.mTick == 100 and std.mem.eql(u8, difference.mComponent, "RigidBodyComponent") and std.mem.eql(u8, difference.mField, "_Velocity")) break true;
    } else false;
    try std.testing.expect(found);
}

test "a hash is by what is in a value, not where it is" {
    const allocator = std.testing.allocator;
    const Named = struct { mName: std.ArrayList(u8) = .empty, mSize: ?f32 = null };
    var one: Named = .{ .mSize = 2 };
    defer one.mName.deinit(allocator);
    var other: Named = .{ .mSize = 2 };
    defer other.mName.deinit(allocator);
    try one.mName.appendSlice(allocator, "Pipe");
    try other.mName.ensureTotalCapacity(allocator, 100);
    try other.mName.appendSlice(allocator, "Pipe");
    try std.testing.expectEqual(WorldHash.HashOf(&one), WorldHash.HashOf(&other));
    other.mSize = null;
    try std.testing.expect(WorldHash.HashOf(&one) != WorldHash.HashOf(&other));
    other.mSize = 2;
    other.mName.items[0] = 'p';
    try std.testing.expect(WorldHash.HashOf(&one) != WorldHash.HashOf(&other));
}
