//! A world's Timeline (Core/Timeline.zig): values written in place and through hooks' transactions, ones that own memory and
//! ones that don't, and objects of every kind made, deleted, copied and moved, gone back and forward over any number of
//! times, the whole world compared with what it was (WorldHash), and the ids it gives out next. No window or GPU. Run with `zig build test-engine`.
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
const AudioComponent = EntityComponents.AudioComponent;
const UIElementComponent = EntityComponents.UIElementComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const LayoutDirtyTag = EntityComponents.LayoutDirtyTag;
const DisabledTag = EntityComponents.DisabledTag;
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const UIElement = @import("../../ECSObjects/UIElement.zig");
const PlayerNameComponent = @import("../../ECSComponents/PComponents.zig").NameComponent;
const StackPosComponent = @import("../../ECSComponents/SComponents.zig").StackPosComponent;
const CodeTimerComponent = @import("../../ECSComponents/CTComponents.zig").CodeTimerComponent;
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const UIManager = @import("../../UI/UIManager.zig");
const CodeTimers = @import("../../Core/CodeTimers.zig");
const InternalComponentArray = @import("../../ECS/InternalComponentArray.zig").InternalComponentArray;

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
    try world.mWorld.mTimeline.Start(engine_context);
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
    try timeline.Start(engine_context);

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
    try timeline.Start(engine_context);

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
    try timeline.Start(engine_context);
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
    try world.mWorld.mTimeline.Start(engine_context);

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
    const Edit = struct {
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
    if (random.boolean()) return try engine_context.mTransactions.RunTransaction(engine_context, Edit.Run, args, Always);
    try @call(.auto, Edit.Run, args);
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
    try timeline.Start(engine_context);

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

/// What the world is, for comparing: every value there is, and the next id each of its ECSs gives out
pub const Snapshot = struct {
    mEntries: []const WorldHash.Entry,
    mNextIDs: [6]u32,
    /// what the UI elements that scroll hold, by whose they are
    mElements: u64,

    pub fn Of(arena: std.mem.Allocator, world: *WorldManager) !Snapshot {
        var next_ids: [6]u32 = undefined;
        inline for (world.ECSs(), 0..) |ecs, i| {
            const slots = @as(*InternalComponentArray(u32, @TypeOf(ecs.*).SkipFieldComponent), @ptrCast(@alignCast(ecs.mComponentManager.ArrayOf(@TypeOf(ecs.*).SkipFieldComponent)))).mComponents;
            next_ids[i] = if (slots.mFreeCount > 0) slots.mDenseToSparse.unusedCapacitySlice()[0] else ecs.mNextID;
        }
        var elements = std.hash.Wyhash.init(0);
        var owned = try world.mUIManager.Elements(arena, UIComponents.ScrollComponent);
        while (owned.Next()) |element| {
            elements.update(std.mem.asBytes(&[_]u32{ element.Element.mID, element.Owner.mID }));
            elements.update(std.mem.asBytes(&element.Element.GetComponent(UIComponents.ScrollComponent).?.mWheelStep));
        }
        return .{ .mEntries = try WorldHash.Gather(arena, world), .mNextIDs = next_ids, .mElements = elements.final() };
    }

    pub fn ExpectNow(self: Snapshot, arena: std.mem.Allocator, world: *WorldManager) !void {
        const now = try Of(arena, world);
        try ExpectSame(self.mEntries, now.mEntries);
        try std.testing.expectEqual(self.mNextIDs, now.mNextIDs);
        try std.testing.expectEqual(self.mElements, now.mElements);
        //every UUID is looked up to the object that has it, and to none that is gone
        const managers = .{ &world.mEManager, &world.mGCManager, &world.mPManager, &world.mSManager };
        inline for (managers) |manager| {
            const with_uuid = try manager.mECSManager.GetGroup(arena, .{ .Component = EntityComponents.UUIDComponent });
            try std.testing.expectEqual(with_uuid.items.len, manager.mUUIDToWorldID.count());
            for (with_uuid.items) |id| {
                const uuid = manager.mECSManager.GetComponent(EntityComponents.UUIDComponent, id).?.ID;
                try std.testing.expectEqual(@as(?u32, id), manager.GetWorldID(uuid));
            }
        }
        try self.ExpectPlaces(arena, world);
    }

    /// The scene stack adds up
    fn ExpectPlaces(_: Snapshot, arena: std.mem.Allocator, world: *WorldManager) !void {
        //the scenes' places in the stack are 0 up to how many there are, game scenes first, by priority in each layer
        const stack = try world.mSManager.GetSceneStackIDs(arena);
        try std.testing.expectEqual(stack.items.len, world.mSManager.mNumofLayers);
        for (stack.items, 0..) |id, i| {
            const place = stack.items.len - 1 - i;
            try std.testing.expectEqual(place, world.GetScene(id).GetComponent(StackPosComponent).?.mPosition);
            try std.testing.expectEqual(place < world.mSManager.mGameLayerInsertIndex, world.GetScene(id).GetLayer() == .GameLayer);
            if (i == 0) continue;
            const over = world.GetScene(stack.items[i - 1]);
            if (over.GetLayer() != world.GetScene(id).GetLayer()) continue;
            try std.testing.expect(over.GetComponent(StackPosComponent).?.mPriority >= world.GetScene(id).GetComponent(StackPosComponent).?.mPriority);
        }
    }
};

pub const Change = enum {
    NewEntity,
    NewChild,
    Delete,
    Duplicate,
    SetParent,
    MoveBefore,
    AddText,
    RemoveText,
    AddUI,
    RemoveUI,
    AddAudio,
    Disable,
    SetText,
    NewScene,
    DeleteScene,
    MoveScene,
    NewPlayer,
    DeletePlayer,
    StartTimer,
    CancelTimer,
};

/// Does `change` to something `random` picks, or nothing when there is nothing to do it to
pub fn DoChange(engine_context: *EngineContext, world: *WorldManager, change: Change, random: std.Random) anyerror!void {
    const scratch_allocator = engine_context.Scratch();
    const scenes = try world.GetSceneGroup(scratch_allocator, .{ .Component = StackPosComponent });
    const entities = try world.GetEntityGroup(scratch_allocator, .{ .Component = TransformComponent });
    const players = try world.GetPlayerGroup(scratch_allocator, .{ .Component = PlayerNameComponent });
    const scene = world.GetScene(scenes.items[random.uintLessThan(usize, scenes.items.len)]);
    const is_crowded = entities.items.len > 40;
    const entity = if (entities.items.len > 0) world.GetEntity(entities.items[random.uintLessThan(usize, entities.items.len)]) else null;
    const other = if (entities.items.len > 0) world.GetEntity(entities.items[random.uintLessThan(usize, entities.items.len)]) else null;
    switch (change) {
        .NewEntity => if (!is_crowded) {
            _ = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        },
        .NewChild => if (!is_crowded) if (entity) |parent| {
            _ = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
        },
        .Delete => if (entity) |target| try target.Delete(engine_context),
        .Duplicate => if (!is_crowded) if (entity) |target| {
            _ = try target.Duplicate(engine_context);
        },
        .SetParent => if (entity) |target| target.SetParent(engine_context, if (random.uintLessThan(u32, 4) == 0) null else other) catch {},
        .MoveBefore => if (entity) |target| target.MoveBefore(engine_context, other) catch {},
        .AddText => if (entity) |target| if (!target.HasComponent(TextComponent)) {
            _ = try target.AddComponent(engine_context, TextComponent{});
            try SetText(target, LETTERS[0 .. 1 + random.uintLessThan(usize, 90)]);
        },
        .RemoveText => if (entity) |target| if (target.HasComponent(TextComponent)) try target.RemoveComponent(engine_context, TextComponent),
        .AddUI => if (entity) |target| if (!target.HasComponent(UIElementComponent)) {
            _ = try target.AddComponent(engine_context, UIElementComponent{});
            _ = try UIManager.ElementOf(target).?.AddComponent(engine_context, UIComponents.ScrollComponent{ .mWheelStep = random.float(f32) });
        },
        .RemoveUI => if (entity) |target| if (target.HasComponent(UIElementComponent)) try target.RemoveComponent(engine_context, UIElementComponent),
        .AddAudio => if (entity) |target| if (target.HasComponent(AudioComponent)) {
            try target.RemoveComponent(engine_context, AudioComponent);
        } else {
            _ = try target.AddComponent(engine_context, AudioComponent{ .mVolume = random.float(f32) });
        },
        .Disable => if (entity) |target| try target.SetTag(engine_context, DisabledTag, !target.HasComponent(DisabledTag)),
        .SetText => if (entity) |target| if (target.HasComponent(TextComponent)) try SetText(target, LETTERS[0..random.uintLessThan(usize, 90)]),
        .NewScene => if (scenes.items.len < 6) {
            _ = try world.NewScene(engine_context, if (random.boolean()) .GameLayer else .OverlayLayer, Scene.DefaultConfig);
        },
        .DeleteScene => if (scenes.items.len > 2) try scene.Delete(engine_context),
        .MoveScene => try world.mSManager.MoveScene(scratch_allocator, scene, random.uintLessThan(usize, scenes.items.len)),
        .NewPlayer => if (players.items.len < 5) {
            const player = try world.CreatePlayer(engine_context, Player.DefaultConfig);
            _ = try player.CreateChild(engine_context, .Entity, Player.DefaultConfig);
        },
        .DeletePlayer => if (players.items.len > 0) try world.GetPlayer(players.items[random.uintLessThan(usize, players.items.len)]).Delete(engine_context),
        .StartTimer => _ = try CodeTimers.Start(world, engine_context, .{ .mLength = 1 + random.uintLessThan(u16, 1000) }, null),
        .CancelTimer => {
            const timers = try world.mCodeTimers.mECSManager.GetGroup(scratch_allocator, .{ .Component = CodeTimerComponent });
            if (timers.items.len > 0) try world.mCodeTimers.mECSManager.DestroyEntity(engine_context, timers.items[random.uintLessThan(usize, timers.items.len)]);
        },
    }
}

test "at random, made, deleted, copied, moved and changed, the world and its ids are always what they were there" {
    var done = std.EnumArray(Change, usize).initFill(0);
    for ([_]u64{ 0x71AF, 1, 2, 3 }) |seed| try GoOverAtRandom(seed, &done);
    for (done.values) |count| try std.testing.expect(count > 10);
}

fn GoOverAtRandom(seed: u64, done: *std.EnumArray(Change, usize)) !void {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    for (0..8) |_| _ = try world.NewEntity();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);

    var worlds: std.ArrayList(Snapshot) = .empty;
    try worlds.append(arena.allocator(), try .Of(arena.allocator(), world.mWorld));
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    for (0..500) |_| {
        switch (random.uintLessThan(u32, 20)) {
            0...7 => {
                world.Begin();
                for (0..random.uintLessThan(usize, 6)) |_| {
                    const change = random.enumValue(Change);
                    done.getPtr(change).* += 1;
                    const args = .{ engine_context, world.mWorld, change, random };
                    switch (random.uintLessThan(u32, 6)) {
                        //as a hook does it, and as one that fails and is taken back
                        0, 1 => try engine_context.mTransactions.RunTransaction(engine_context, DoChange, args, Always),
                        2 => try engine_context.mTransactions.RunTransaction(engine_context, DoChange, args, Never),
                        else => try @call(.auto, DoChange, args),
                    }
                }
                //the UI elements of what went
                try world.mWorld.ProcessDeletes(engine_context);
                const past = timeline.mDone + 1;
                const is_kept = switch (random.uintLessThan(u32, 3)) {
                    0 => kept: {
                        try world.End();
                        break :kept true;
                    },
                    1 => try timeline.EndIfChanged(engine_context),
                    else => kept: {
                        try timeline.Cancel(engine_context);
                        break :kept false;
                    },
                };
                //one that isn't kept leaves the world as it was, and what was gone back over ahead of it
                if (is_kept) {
                    worlds.shrinkRetainingCapacity(past);
                    try worlds.append(arena.allocator(), try .Of(arena.allocator(), world.mWorld));
                }
                try std.testing.expectEqual(worlds.items.len, timeline.mCount + 1);
            },
            8...13 => _ = world.Back(),
            14...18 => _ = world.Forward(),
            else => {
                const before = timeline.mCount;
                timeline.DropOldest(engine_context, 1);
                for (timeline.mCount..before) |_| _ = worlds.orderedRemove(0);
            },
        }
        try worlds.items[timeline.mDone].ExpectNow(arena.allocator(), world.mWorld);
        _ = engine_context._Internal.ScratchArena.reset(.retain_capacity);
    }
}

test "a hook that makes or deletes a scene and fails leaves the scene stack as it was" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const overlay = try world.mWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const before = try Snapshot.Of(arena.allocator(), world.mWorld);

    const Hook = struct {
        fn Make(context: *EngineContext, in: *WorldManager) anyerror!void {
            _ = try in.NewScene(context, .GameLayer, Scene.DefaultConfig);
            _ = try in.NewScene(context, .OverlayLayer, Scene.DefaultConfig);
        }
        fn Delete(context: *EngineContext, scene: Scene) anyerror!void {
            try scene.Delete(context);
        }
    };
    try engine_context.mTransactions.RunTransaction(engine_context, Hook.Make, .{ engine_context, world.mWorld }, Never);
    try before.ExpectPlaces(arena.allocator(), world.mWorld);
    try engine_context.mTransactions.RunTransaction(engine_context, Hook.Delete, .{ engine_context, overlay }, Never);
    try before.ExpectPlaces(arena.allocator(), world.mWorld);
}

test "a deleted object comes back whole under its id, where it was, and goes again" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const parent = try world.NewEntity();
    const first = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    const middle = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    const last = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    const under = try middle.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try under.SetName(engine_context, "Under");
    _ = try middle.AddComponent(engine_context, UIElementComponent{});
    const element = UIManager.ElementOf(middle).?;
    try world.mWorld.mTimeline.Start(engine_context);

    world.Begin();
    try middle.Delete(engine_context);
    //its id is given out again, to another
    const another = try world.NewEntity();
    try world.mWorld.ProcessDeletes(engine_context);
    try world.End();
    try std.testing.expect(!middle.IsActive() and !under.IsActive() and !element.IsActive());

    for (0..2) |_| {
        try std.testing.expect(world.Back());
        try std.testing.expect(middle.IsActive() and under.IsActive() and element.IsActive() and !another.IsActive());
        try std.testing.expectEqualStrings("Under", under.GetName());
        try std.testing.expectEqual(middle.mID, element.GetOwner().mID);
        var children = parent.GetIterator(.Child);
        for ([_]Entity{ first, middle, last }) |child| try std.testing.expectEqual(child.mID, children.next().?.mID);
        try std.testing.expect(children.next() == null);

        try std.testing.expect(world.Forward());
        try std.testing.expect(!middle.IsActive() and !under.IsActive() and !element.IsActive() and another.IsActive());
    }
}

test "something made between two entries drops the ones there are, rather than giving ids out wrong" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    try world.mWorld.mTimeline.Start(engine_context);
    world.Begin();
    const made = try world.NewEntity();
    try world.End();

    _ = try world.NewEntity();
    try std.testing.expect(!world.Back());
    try std.testing.expect(made.IsActive());
    //and it goes on from there
    world.Begin();
    try made.Delete(engine_context);
    try world.End();
    try std.testing.expect(world.Back() and made.IsActive() and !world.Back());
}

test "an entry cancelled leaves the world as it was, ids and all, and what was gone back over still ahead" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const entity = try world.NewEntity();
    const other = try world.NewEntity();
    try SetText(entity, "0");
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);
    for ([_][]const u8{ "1", "2" }) |text| {
        world.Begin();
        try SetText(entity, text);
        _ = try world.NewEntity();
        try world.End();
    }
    try std.testing.expect(world.Back());
    const before = try Snapshot.Of(arena.allocator(), world.mWorld);

    world.Begin();
    try SetText(entity, "something else");
    try other.Delete(engine_context);
    _ = try (try world.NewEntity()).AddComponent(engine_context, UIElementComponent{});
    _ = try world.mWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    try world.mWorld.ProcessDeletes(engine_context);
    try timeline.Cancel(engine_context);
    try before.ExpectNow(arena.allocator(), world.mWorld);
    try std.testing.expect(other.IsActive());
    try std.testing.expectEqual(@as(usize, 2), timeline.mCount);
    try std.testing.expect(world.Forward());
    try std.testing.expectEqualStrings("2", TextOf(entity));
    try std.testing.expect(world.Back() and world.Back());
    try std.testing.expectEqualStrings("0", TextOf(entity));
}

test "an entry that changed nothing is only kept by End, whatever it asked to be worked out again or made and deleted" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const entity = try world.NewEntity();
    try entity.ClearTransformDirty(engine_context);
    try SetText(entity, "0");
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);
    world.Begin();
    try SetText(entity, "1");
    try std.testing.expect(try timeline.EndIfChanged(engine_context));
    try std.testing.expect(world.Back());
    try entity.ClearTransformDirty(engine_context);
    const before = try Snapshot.Of(arena.allocator(), world.mWorld);

    world.Begin();
    try SetText(entity, "0");
    try entity.MarkTransformDirty(engine_context);
    try (try world.NewEntity()).Delete(engine_context);
    try world.mWorld.ProcessDeletes(engine_context);
    try std.testing.expect(!try timeline.EndIfChanged(engine_context));
    try before.ExpectNow(arena.allocator(), world.mWorld);
    try std.testing.expect(world.Forward());
    try std.testing.expectEqualStrings("1", TextOf(entity));

    try std.testing.expect(world.Back());
    world.Begin();
    try world.End();
    try std.testing.expect(!world.Forward());

    //something made is a change, and so is something deleted
    world.Begin();
    const made = try world.mWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    try std.testing.expect(try timeline.EndIfChanged(engine_context));
    world.Begin();
    try made.Delete(engine_context);
    try std.testing.expect(try timeline.EndIfChanged(engine_context));
}

test "an entry dropped leaves the UI element that has its element's id by now alone" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    try world.mWorld.mTimeline.Start(engine_context);
    var elements: [2]u32 = undefined;
    for (&elements) |*id| {
        world.Begin();
        const made = try world.NewEntity();
        _ = try made.AddComponent(engine_context, UIElementComponent{});
        try world.End();
        try world.mWorld.ProcessDeletes(engine_context);
        const element = UIManager.ElementOf(made) orelse return error.TestElementGone;
        id.* = element.mID;
        if (id == &elements[0]) try std.testing.expect(world.Back());
    }
    try std.testing.expectEqual(elements[0], elements[1]);
}

test "where things are in the world is worked out again after going over an entry, also for what is inside them" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const parent = try world.NewEntity();
    const other = try world.NewEntity();
    try other.SetTranslation(engine_context, .{ .x = 100, .y = 0, .z = 0 });
    const child = try parent.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try child.SetTranslation(engine_context, .{ .x = 1, .y = 0, .z = 0 });
    try WorkOut(world);
    try world.mWorld.mTimeline.Start(engine_context);

    //worked out outside the entries, as the editor does
    world.Begin();
    try parent.SetTranslation(engine_context, .{ .x = 10, .y = 0, .z = 0 });
    try world.End();
    try WorkOut(world);
    try std.testing.expectEqual(@as(f32, 11), WorldX(child));
    world.Begin();
    try child.SetParent(engine_context, other);
    try world.End();
    try WorkOut(world);
    const under_other = WorldX(child);
    try std.testing.expect(under_other != 11);
    world.Begin();
    try other.Delete(engine_context);
    try world.End();
    try WorkOut(world);

    const places = [_]f32{ 1, 11, under_other };
    for (0..2) |_| {
        var i: usize = 3;
        while (i > 0) {
            i -= 1;
            try std.testing.expect(world.Back());
            try WorkOut(world);
            try std.testing.expectEqual(places[i], WorldX(child));
        }
        for (places[1..]) |place| {
            try std.testing.expect(world.Forward());
            try WorkOut(world);
            try std.testing.expectEqual(place, WorldX(child));
        }
        try std.testing.expect(world.Forward());
        try std.testing.expect(!child.IsActive());
    }
}

fn WorkOut(world: TestWorld) !void {
    try world.mEngineContext.mSystems.RunSystem(TransformSystem, world.mEngineContext, .{world.mWorld});
}

fn WorldX(entity: Entity) f32 {
    return entity.GetComponent(TransformComponent).?.GetWorldPosition().x;
}

test "layout and styles are asked for again after going over an entry, by what they depend on" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const box = try world.NewEntity();
    _ = try box.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    //one that is laid out in it, and one that isn't
    const item = try box.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try item.AddComponent(engine_context, LayoutComponent{});
    const plain = try box.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try plain.AddComponent(engine_context, UIElementComponent{});
    const element = UIManager.ElementOf(plain).?;
    _ = try element.AddComponent(engine_context, UIComponents.StyleComponent{});
    try world.mWorld.mTimeline.Start(engine_context);

    //the settings of the one it is laid out in go: it is laid out on its own
    try ClearDirty(world, &.{ box, item, plain }, element);
    world.Begin();
    try box.RemoveComponent(engine_context, LayoutComponent);
    try world.End();
    try std.testing.expect(world.Back());
    try ClearDirty(world, &.{ box, item, plain }, element);
    try std.testing.expect(world.Forward());
    try std.testing.expect(item.HasComponent(LayoutDirtyTag));
    try ClearDirty(world, &.{ box, item, plain }, element);
    try std.testing.expect(world.Back());
    try std.testing.expect(box.HasComponent(LayoutDirtyTag));

    //they come by hand, and going back takes them off again: what is in it is laid out on its own again too
    try box.RemoveComponent(engine_context, LayoutComponent);
    world.Begin();
    _ = try box.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    try world.End();
    try ClearDirty(world, &.{ box, item, plain }, element);
    try std.testing.expect(world.Back());
    try std.testing.expect(item.HasComponent(LayoutDirtyTag) and !plain.HasComponent(LayoutDirtyTag));
    try std.testing.expect(world.Forward());

    //how far an element of something laid out scrolls
    _ = try item.AddComponent(engine_context, UIElementComponent{});
    const scrolls = try UIManager.ElementOf(item).?.AddComponent(engine_context, UIComponents.ScrollComponent{});
    world.Begin();
    UIManager.ElementOf(item).?.GetComponentMut(UIComponents.ScrollComponent).?.mWheelStep = scrolls.mWheelStep + 1;
    try world.End();
    try ClearDirty(world, &.{ box, item, plain }, element);
    try std.testing.expect(world.Back());
    try std.testing.expect(item.HasComponent(LayoutDirtyTag) and !box.HasComponent(LayoutDirtyTag));

    //one made in it goes: what it was in closes up
    world.Begin();
    const made = try box.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try made.AddComponent(engine_context, LayoutComponent{});
    try world.End();
    try ClearDirty(world, &.{ box, item, plain }, element);
    try std.testing.expect(world.Back());
    try std.testing.expect(!made.IsActive() and box.HasComponent(LayoutDirtyTag));

    //only the element's style, which is no component of the entity's
    world.Begin();
    element.GetComponentMut(UIComponents.StyleComponent).?.mOnce = true;
    try world.End();
    try ClearDirty(world, &.{ box, item, plain }, element);
    try std.testing.expect(world.Back());
    try std.testing.expect(!element.GetComponent(UIComponents.StyleComponent).?.mOnce);
    try std.testing.expect(element.HasComponent(UIComponents.StyleDirtyTag));
}

fn ClearDirty(world: TestWorld, entities: []const Entity, element: UIElement) !void {
    for (entities) |entity| try entity.ClearLayoutDirty(world.mEngineContext);
    if (element.HasComponent(UIComponents.StyleDirtyTag)) try element.RemoveComponentSync(world.mEngineContext, UIComponents.StyleDirtyTag);
}

test "what is in the graveyard is given back when its entries are dropped" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);
    for (0..5) |_| {
        world.Begin();
        const entity = try world.NewEntity();
        try SetText(entity, &LETTERS);
        try world.End();
        world.Begin();
        try entity.Delete(engine_context);
        try world.End();
    }
    //made and deleted again over two entries: a grave in each
    const entity_graves = &timeline.mTracks[0].mGraves;
    try std.testing.expectEqual(@as(usize, 10), entity_graves.NumWithComponent(@TypeOf(entity_graves.*).SkipFieldComponent));
    timeline.DropOldest(engine_context, 10);
    inline for (&timeline.mTracks) |*track| try std.testing.expectEqual(@as(usize, 0), track.mGraves.NumWithComponent(@TypeOf(track.mGraves).SkipFieldComponent));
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
    try timeline.Start(engine_context);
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
    try timeline.Start(engine_context);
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
