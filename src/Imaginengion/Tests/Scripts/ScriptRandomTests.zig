//! The random numbers scripts draw (WorldRandom.OfFunction): each function of each script has its own, the same on any
//! number of threads, when it is run again, whichever script runs first, and whatever was in the game before. No window or
//! renderer needed, and no DLL is built: the script here is exported in-process (ScriptExport.Exports) and put straight
//! onto an asset. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Timer = @import("../../Core/Timer.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScriptComponent = EntityComponents.ScriptComponent;
const TransformComponent = EntityComponents.TransformComponent;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const GameEvents = @import("../../Scripts/GameEvents.zig");

const allocator = std.testing.allocator;

/// How many times an OnGameTick has started, the ones dropped and run again included
var gRuns: std.atomic.Value(u32) = .init(0);
/// What every OnGameTick moves, so that they get in each other's way. Null for none
var gShared: ?Entity = null;

/// What a Ring makes a Drawer in and of, null for nothing
var gMakes: ?struct { Scene: Scene, Script: AssetHandle } = null;

/// Sent by a Ring in between its two numbers, when gAsks says so
const Asked = struct {
    pub const Phase: GameEvents.GamePhase = .AfterUpdate;
};
var gAsks: bool = false;

/// Keeps what each of its functions drew last
const Drawer = struct {
    _InTick: u32 = 0,
    _InLate: u32 = 0,
    /// what Ring drew the first time it ran and the second, and the own number of the script it put on what it made
    _Ring1: u32 = 0,
    _Ring2: u32 = 0,
    _RingCount: u32 = 0,
    _Made: u32 = 0,
    /// what it drew after sending Asked, and what its handler for that drew
    _AfterAsked: u32 = 0,
    _InAsked: u32 = 0,

    /// Run by timers started from code, one at a time in the order they were started
    pub fn Ring(self: *Drawer, engine_context: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        const random = owner.Random(engine_context);
        const number = random.int(u32);
        if (self._RingCount == 0) self._Ring1 = number else self._Ring2 = number;
        self._RingCount += 1;
        if (gAsks) _ = try owner.GetWorld().Dispatch(engine_context, Asked{});
        self._AfterAsked = random.int(u32);
        if (gMakes) |makes| {
            const made = try makes.Scene.CreateEntity(engine_context, .{ .bAddUUID = false, .bAddName = false, .bAddTransform = true });
            makes.Script.RetainAsset();
            const script = try ECSObject.Core(Entity).AddScript(made, engine_context, makes.Script);
            self._Made = @truncate(script.GetComponent(ScriptComponent).?.mNumber);
        }
        return .Continue;
    }

    pub fn OnAsked(self: *Drawer, engine_context: *EngineContext, owner: Entity, _: *const Asked) !ScriptABI.ScriptResult {
        self._InAsked = owner.Random(engine_context).int(u32);
        return .Continue;
    }

    pub fn OnGameTick(self: *Drawer, engine_context: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        _ = gRuns.fetchAdd(1, .monotonic);
        self._InTick = owner.Random(engine_context).int(u32);
        if (gShared) |shared| shared.GetComponentMut(TransformComponent).?._Scale.x += 1;
        return .Continue;
    }

    pub fn OnLateGameTick(self: *Drawer, engine_context: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        self._InLate = owner.Random(engine_context).int(u32);
        return .Continue;
    }
};
const DrawerExports = ScriptExport.Exports(Drawer, "Drawer", &.{});

/// A world being played, its hooks run on `workers` threads besides the test's own. It stands in for the program too
const Game = struct {
    mEngineContext: *EngineContext,
    mThreads: ?*std.Io.Threaded = null,
    mInput: TickInput = .empty,
    mScene: Scene = .uninit,
    mHandle: AssetHandle = .uninit,

    fn Init(workers: usize) !*Game {
        const self = try std.heap.page_allocator.create(Game);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context.Keep(), .{ .concurrent_limit = .nothing, .async_limit = .nothing });
        if (workers > 0) {
            const threads = try std.heap.page_allocator.create(std.Io.Threaded);
            threads.* = std.Io.Threaded.init(std.heap.page_allocator, .{ .async_limit = .nothing, .concurrent_limit = .limited(workers) });
            self.mThreads = threads;
            engine_context.mJobPool = .{ .mIo = threads.io(), .mWorkers = workers };
            engine_context._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
        }
        try engine_context.mAssetManager.Init(engine_context);
        const world = self.World();
        try world.Init(engine_context);
        world.mPlayed = true;
        world.mRandom.Start(1234, &world.mClocks);

        //any engine file will do: its asset has the script here, as if its DLL had handed it over
        self.mHandle = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = "src/Imaginengion/EngineAssets/scripts/UI/Toggle.zig", .path_type = .Eng } });
        _ = try engine_context.mAssetManager.mECSManager.AddComponentSync(engine_context, self.mHandle.mID, Assets.ScriptAsset{ ._Info = &DrawerExports.info });
        self.mScene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        gRuns.store(0, .monotonic);
        gShared = null;
        gMakes = null;
        return self;
    }

    fn Deinit(self: *Game) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mInput.Deinit(keep_allocator);
        self.World().Deinit(engine_context);
        self.mHandle.ReleaseAsset();
        engine_context.mSerializer.Deinit(keep_allocator);
        if (self.mThreads) |threads| {
            engine_context._Internal.JobQueue.Deinit(engine_context);
            engine_context.mJobPool = .{};
            threads.deinit();
            std.heap.page_allocator.destroy(threads);
            engine_context._Internal.ThreadScratchArenas.Deinit();
        }
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn World(self: *Game) *WorldManager {
        return &self.mEngineContext.mGameWorld;
    }

    /// An object made during play with no UUID, as a template's copy is, and a Drawer on it
    fn NewDrawer(self: *Game) !Entity {
        const entity = try self.mScene.CreateEntity(self.mEngineContext, .{ .bAddUUID = false, .bAddName = false, .bAddTransform = true });
        return try self.AddDrawer(entity);
    }

    fn AddDrawer(self: *Game, entity: Entity) !Entity {
        self.mHandle.RetainAsset();
        return try ECSObject.Core(Entity).AddScript(entity, self.mEngineContext, self.mHandle);
    }

    pub fn HandOutInput(_: *Game, _: *EngineContext, _: *const TickInput) !void {}

    pub fn IsPlaying(_: *const Game) bool {
        return true;
    }

    fn Tick(self: *Game) !void {
        try GameTick.Tick(.Game, self.mEngineContext, self, &self.mInput);
        self.mInput.Clear();
    }
};

fn DrawerOf(script: Entity) *Drawer {
    return @ptrCast(@alignCast(ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?.mData));
}

const DRAWERS = 24;
const TICKS = 5;
const Drawn = [TICKS][DRAWERS][2]u32;

fn PlayDrawers(workers: usize, in_each_others_way: bool) !Drawn {
    const game = try Game.Init(workers);
    defer game.Deinit();
    defer gShared = null;
    if (in_each_others_way) gShared = try game.mScene.CreateEntity(game.mEngineContext, Entity.DefaultConfig);
    var scripts: [DRAWERS]Entity = undefined;
    for (&scripts) |*script| script.* = try game.NewDrawer();
    var drawn: Drawn = undefined;
    for (&drawn) |*tick| {
        try game.Tick();
        for (scripts, tick) |script, *numbers| numbers.* = .{ DrawerOf(script)._InTick, DrawerOf(script)._InLate };
    }
    const runs = gRuns.load(.monotonic);
    if (in_each_others_way) try std.testing.expect(runs > DRAWERS * TICKS) else try std.testing.expectEqual(@as(u32, DRAWERS * TICKS), runs);
    return drawn;
}

test "each hook draws its own numbers, the same on one thread or many and when it is run again" {
    const alone = try PlayDrawers(0, false);
    //no two hooks, scripts or ticks have the same
    var all: [TICKS * DRAWERS * 2]u32 = @bitCast(alone);
    std.mem.sort(u32, &all, {}, std.sort.asc(u32));
    for (all[0 .. all.len - 1], all[1..]) |number, next| try std.testing.expect(number != next);

    try std.testing.expectEqual(alone, try PlayDrawers(7, false));
    try std.testing.expectEqual(alone, try PlayDrawers(0, true));
    try std.testing.expectEqual(alone, try PlayDrawers(7, true));
}

test "with the same seed set, an object made so long after it draws the same whatever was made before" {
    var drawn: [2][3]u32 = undefined;
    for (&drawn, 0..) |*numbers, i| {
        const game = try Game.Init(0);
        defer game.Deinit();
        //one game has been going for longer, with more in it, some of it gone again and leaving its ids to use again
        for (0..i * 9) |n| {
            const script = try game.NewDrawer();
            if (n % 2 == 0) try script.GetParent().?.Delete(game.mEngineContext);
            try game.Tick();
        }
        try game.World().SeedRandom(game.mEngineContext, 77);
        for (0..4) |_| try game.Tick();
        const script = try game.NewDrawer();
        for (numbers) |*number| {
            try game.Tick();
            number.* = DrawerOf(script)._InTick;
        }
    }
    try std.testing.expectEqual(drawn[0], drawn[1]);
}

test "a script from a file goes by its object's saved UUID and its place there, whatever the game" {
    const FILE_UUID: u64 = 0xABCDEF;
    var numbers: [2][2]u64 = undefined;
    for (&numbers, 0..) |*own, i| {
        const game = try Game.Init(0);
        defer game.Deinit();
        const engine_context = game.mEngineContext;
        game.World().mRandom.Start(i, &game.World().mClocks);
        for (0..i * 3) |_| _ = try game.NewDrawer();

        //the same script twice on one object
        const saved = try game.mScene.CreateEntity(engine_context, .{ .bAddUUID = false, .bAddName = true, .bAddTransform = true });
        _ = try saved.AddComponent(engine_context, EntityComponents.UUIDComponent{ .ID = FILE_UUID });
        _ = try game.AddDrawer(saved);
        _ = try game.AddDrawer(saved);
        var out: std.Io.Writer.Allocating = .init(allocator);
        defer out.deinit();
        var write_stream: std.json.Stringify = .{ .writer = &out.writer };
        try TextSerializer.WriteObject(&write_stream, engine_context.Scratch(), saved);

        var scanner = std.json.Scanner.initCompleteInput(allocator, out.written());
        defer scanner.deinit();
        const read = try game.mScene.CreateEntity(engine_context, Entity.BlankConfig);
        try TextSerializer.ReadObject(engine_context, &scanner, read);
        var scripts = read.GetIterator(.Script);
        for (own) |*number| number.* = scripts.next().?.GetComponent(ScriptComponent).?.mNumber;
        try std.testing.expect(scripts.next() == null);
    }
    try std.testing.expectEqual(numbers[0], numbers[1]);
    try std.testing.expect(numbers[0][0] != numbers[0][1]);
    try std.testing.expect(numbers[0][0] != 0);
}

/// Two objects of a level, whose scripts have numbers from its file, made in the order `reversed` says and with a timer each
/// that ends in the same step. What each drew, and the numbers of the scripts they put on what they made
fn RingTwo(reversed: bool) ![2]Drawer {
    const game = try Game.Init(0);
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    gMakes = .{ .Scene = game.mScene, .Script = game.mHandle };
    defer gMakes = null;
    var scripts: [2]Entity = undefined;
    for (0..2) |n| {
        const i = if (reversed) 1 - n else n;
        const entity = try game.mScene.CreateEntity(engine_context, .{ .bAddUUID = false, .bAddName = false, .bAddTransform = true });
        game.mHandle.RetainAsset();
        scripts[i] = try ECSObject.Core(Entity).AddNumberedScript(entity, engine_context, game.mHandle, 1000 + i);
        _ = try entity.After(engine_context, DrawerOf(scripts[i]), Timer.Seconds(0.001), .Ring, .{});
        //and the first of them has two that end at once
        if (i == 0) _ = try entity.After(engine_context, DrawerOf(scripts[i]), Timer.Seconds(0.001), .Ring, .{});
    }
    try game.Tick();
    return .{ DrawerOf(scripts[0]).*, DrawerOf(scripts[1]).* };
}

test "what runs one at a time draws the same whichever script is first, and so does what it makes" {
    const drawers = try RingTwo(false);
    const reversed = try RingTwo(true);
    for (drawers, reversed) |one, other| {
        try std.testing.expectEqual(one._Ring1, other._Ring1);
        try std.testing.expectEqual(one._Ring2, other._Ring2);
        try std.testing.expectEqual(one._Made, other._Made);
        try std.testing.expect(one._Made != 0);
    }
    //the function that ran twice drew something else the second time, and so did the other script
    try std.testing.expectEqual(@as(u32, 2), drawers[0]._RingCount);
    try std.testing.expectEqual(@as(u32, 1), drawers[1]._RingCount);
    try std.testing.expect(drawers[0]._Ring1 != drawers[0]._Ring2);
    try std.testing.expect(drawers[0]._Ring1 != drawers[1]._Ring1);
    try std.testing.expect(drawers[0]._Made != drawers[1]._Made);
}

test "a function's numbers go on after an event it sent, whatever the handlers drew" {
    const quiet = try RingTwo(false);
    gAsks = true;
    defer gAsks = false;
    const asking = try RingTwo(false);
    for (quiet, asking) |one, other| {
        try std.testing.expectEqual(one._AfterAsked, other._AfterAsked);
        try std.testing.expect(other._InAsked != 0);
        try std.testing.expect(other._InAsked != other._AfterAsked);
    }
}
