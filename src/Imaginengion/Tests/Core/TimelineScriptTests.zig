//! A world's Timeline (Core/Timeline.zig) over scripts' variables and data files' values, which are in DLLs rather than in
//! components: changed by hooks run as a batch, by event handlers, by the engine, on objects made and
//! deleted meanwhile, and across a new build. The script and the data file are exported in-process, so nothing is compiled.
//! Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const WorldHash = @import("../../Core/WorldHash.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const ScriptComponent = EntityComponents.ScriptComponent;
const DataComponent = EntityComponents.DataComponent;
const OnGameTickScript = EntityComponents.OnGameTickScript;
const GameEventScript = @import("../../ECSComponents/Shared/ScriptTags.zig").GameEventScript;
const UntypedScriptTag = @import("../../ECSComponents/Shared/ScriptTags.zig").UntypedScriptTag;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");
const ObjectFile = @import("../../Scripts/ObjectFile.zig").ObjectFile;
const GameEvents = @import("../../Scripts/GameEvents.zig");
const Snapshot = @import("TimelineTests.zig").Snapshot;

/// Stats.zig, a data file
const Stats = struct {
    Health: i32 = 100,
};
const StatsInfo = ScriptExport.DataExports(Stats, "Stats", &.{}).info;

/// Poked.zig, a game event
const Poked = struct {
    pub const Phase: GameEvents.GamePhase = .AfterUpdate;
    mTarget: Entity = .uninit,
};

/// Walker.zig, a script on an entity
const Walker = struct {
    mSteps: u32 = 0,
    mPokes: u32 = 0,
    /// what it follows, the last one that was poked
    mTarget: Entity = .uninit,
    /// what it is told to do: fail once it has changed everything
    mFails: bool = false,
    /// or to do what loading a file does to the world's scripts, once it has changed some of it
    mRelinks: bool = false,
    /// one that is never saved
    _Hidden: u32 = 7,
    Level: ObjectFile(Scene) = .uninit,

    pub fn OnGameTick(self: *Walker, engine_context: *EngineContext, owner: Entity) !ScriptABI.ScriptResult {
        self.mSteps += 1;
        if (self.mRelinks) {
            //as ObjectFile.Get: not in a batch, the hook runs again on its own
            if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
            try owner.GetWorld().RelinkRefs(engine_context);
        }
        self._Hidden *%= 31;
        self.Level.mObject = owner.GetComponent(EntityComponents.EntitySceneComponent).?.mScene;
        if (owner.GetDataMut(Stats)) |stats| stats.Health -= 1;
        return if (self.mFails) .Failed else .Continue;
    }

    pub fn OnPoked(self: *Walker, _: *EngineContext, _: Entity, event: *const Poked) !ScriptABI.ScriptResult {
        self.mPokes += 1;
        self.mTarget = event.mTarget;
        return .Continue;
    }
};
const WalkerExports = ScriptExport.Exports(Walker, "Walker", &.{});

/// Walker.zig, changed and built again: it has other variables and hooks, and hears no game events
const NextWalker = struct {
    mJumps: u32 = 5,
    mSteps: u32 = 0,

    pub fn OnGameTick(self: *NextWalker, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        self.mSteps += 1;
        return .Continue;
    }

    pub fn OnLateGameTick(_: *NextWalker, _: *EngineContext, _: Entity) !ScriptABI.ScriptResult {
        return .Continue;
    }
};
const NextWalkerExports = ScriptExport.Exports(NextWalker, "Walker", &.{});

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mWorld: *WorldManager,
    mScene: Scene = undefined,
    mScript: AssetHandle = .uninit,
    mStats: AssetHandle = .uninit,

    fn Init() !TestWorld {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context.Keep(), .{ .concurrent_limit = .nothing, .async_limit = .nothing });
        try engine_context.mAssetManager.Init(engine_context);
        const world = &engine_context.mGameWorld;
        try world.Init(engine_context);
        var self = TestWorld{ .mEngineContext = engine_context, .mWorld = world };
        self.mScript = try self.NewAsset("scripts/Walker.zig", Assets.ScriptAsset{ ._Info = &WalkerExports.info });
        self.mStats = try self.NewAsset("Stats.zig", Assets.DataAsset{ .mBuild = .{ ._Info = &StatsInfo, ._Kind = .Data } });
        self.mScene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    /// An asset as if it had been built and loaded, one reference on it
    fn NewAsset(self: TestWorld, rel_path: []const u8, asset: anytype) !AssetHandle {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        const asset_id = try asset_manager.mECSManager.CreateEntity();
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
        var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
        try file_meta_data.mRelPath.appendSlice(engine_context.Keep(), rel_path);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, asset);
        return .{ .mID = asset_id, .mManager = asset_manager };
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mWorld.Deinit(engine_context);
        self.mScript.ReleaseAsset();
        self.mStats.ReleaseAsset();
        engine_context.mSerializer.Deinit(keep_allocator);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
    }

    /// An entity with the script on it and the data file's values
    fn NewWalker(self: TestWorld) !Entity {
        const engine_context = self.mEngineContext;
        const entity = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        self.mStats.RetainAsset();
        const data = try entity.AddComponent(engine_context, DataComponent{ .mFile = self.mStats });
        try data.PostParse(engine_context, entity);
        self.mScript.RetainAsset();
        _ = try entity.AddScript(engine_context, self.mScript);
        return entity;
    }

    fn Tick(self: TestWorld) !void {
        _ = try ScriptsProcessor.RunScript(Entity, OnGameTickScript, .Game, self.mEngineContext, .{});
    }

    fn Begin(self: TestWorld) void {
        self.mWorld.mTimeline.Begin(self.mEngineContext);
    }

    fn End(self: TestWorld) !void {
        try self.mWorld.ProcessDeletes(self.mEngineContext);
        try self.mWorld.mTimeline.End(self.mEngineContext);
    }

    fn Back(self: TestWorld) bool {
        return self.mWorld.mTimeline.Back(self.mEngineContext);
    }

    fn Forward(self: TestWorld) bool {
        return self.mWorld.mTimeline.Forward(self.mEngineContext);
    }

    fn RefsOf(self: TestWorld, handle: AssetHandle) usize {
        return @intCast(self.mEngineContext.mAssetManager.mECSManager.GetComponent(Assets.AssetMetaData, handle.mID).?.mRefs);
    }
};

fn ScriptOn(entity: Entity) Entity {
    var scripts = entity.GetIterator(.Script);
    return scripts.next().?;
}

fn VariablesOf(entity: Entity) *Walker {
    return @ptrCast(@alignCast(ScriptValues.InstanceOf(ScriptOn(entity).GetComponent(ScriptComponent).?).?.mData));
}

test "what hooks change of their variables and data goes back and forward, and nothing of one that fails" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const walker = try world.NewWalker();
    const failing = try world.NewWalker();
    VariablesOf(failing).mFails = true;
    try world.mWorld.mTimeline.Start(engine_context);
    //the engine holds on to where a script's variables are
    const variables = VariablesOf(walker);

    for (0..3) |_| {
        world.Begin();
        try world.Tick();
        _ = try world.mWorld.Dispatch(engine_context, Poked{ .mTarget = failing });
        try world.End();
    }
    try std.testing.expectEqual(@as(u32, 0), VariablesOf(failing).mSteps);
    try std.testing.expectEqual(@as(i32, 100), failing.GetData(Stats).?.Health);
    const hidden = [_]u32{ 7, 7 * 31, 7 * 31 * 31, 7 * 31 * 31 * 31 };
    for (0..2) |_| {
        var step: u32 = 3;
        while (true) : (step -= 1) {
            try std.testing.expectEqual(variables, VariablesOf(walker));
            try std.testing.expectEqual(step, variables.mSteps);
            try std.testing.expectEqual(step, variables.mPokes);
            try std.testing.expectEqual(hidden[step], variables._Hidden);
            try std.testing.expectEqual(step > 0, variables.mTarget.IsActive());
            try std.testing.expectEqual(step > 0, variables.Level.mObject.IsActive());
            try std.testing.expectEqual(100 - @as(i32, @intCast(step)), walker.GetData(Stats).?.Health);
            if (!world.Back()) break;
        }
        try std.testing.expectEqual(@as(u32, 0), step);
        while (world.Forward()) step += 1;
        try std.testing.expectEqual(@as(u32, 3), step);
    }
}

test "what a hook changed of its variables before it loaded a file goes back too" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const walker = try world.NewWalker();
    const failing = try world.NewWalker();
    for ([_]Entity{ walker, failing }) |entity| {
        //only a script with a link is looked at when a file is loaded
        VariablesOf(entity).mTarget = walker;
        try ScriptValues.SyncLinks(ScriptOn(entity));
        VariablesOf(entity).mRelinks = true;
    }
    VariablesOf(failing).mFails = true;
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);

    for (0..3) |_| {
        world.Begin();
        try world.Tick();
        try world.End();
    }
    //the script child, and its object for the data: nothing of the one that failed
    try std.testing.expectEqual(@as(usize, 2), timeline.ChangedIn(0));
    try std.testing.expectEqual(@as(u32, 0), VariablesOf(failing).mSteps);
    const hidden = [_]u32{ 7, 7 * 31, 7 * 31 * 31, 7 * 31 * 31 * 31 };
    var step: u32 = 3;
    while (true) : (step -= 1) {
        try std.testing.expectEqual(step, VariablesOf(walker).mSteps);
        try std.testing.expectEqual(hidden[step], VariablesOf(walker)._Hidden);
        if (!world.Back()) break;
    }
    try std.testing.expectEqual(@as(u32, 0), step);
    while (world.Forward()) step += 1;
    try std.testing.expectEqual(@as(u32, 3), step);
    try std.testing.expectEqual(@as(u32, 3), VariablesOf(walker).mSteps);
}

test "a script on a deleted object comes back with its variables, and runs on from there" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const walker = try world.NewWalker();
    try world.mWorld.mTimeline.Start(engine_context);
    world.Begin();
    try world.Tick();
    try world.End();

    //it runs once more and is then deleted, in one entry
    world.Begin();
    try world.Tick();
    try walker.Delete(engine_context);
    try world.End();
    try std.testing.expect(!walker.IsActive());

    try std.testing.expect(world.Back());
    try std.testing.expect(walker.IsActive());
    try std.testing.expectEqual(@as(u32, 1), VariablesOf(walker).mSteps);
    try std.testing.expectEqual(@as(i32, 99), walker.GetData(Stats).?.Health);

    //off another way from there
    world.Begin();
    try world.Tick();
    try world.End();
    try std.testing.expectEqual(@as(u32, 2), VariablesOf(walker).mSteps);
    try std.testing.expect(world.Back() and world.Back());
    try std.testing.expectEqual(@as(u32, 0), VariablesOf(walker).mSteps);
}

test "a variable the engine sets goes back too, and a script that changed nothing isn't kept" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const walker = try world.NewWalker();
    const other = try world.NewWalker();
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);

    world.Begin();
    try ScriptValues.Set(ScriptOn(walker), "mSteps", @as(u32, 40));
    try ScriptValues.Set(ScriptOn(walker), "mTarget", other);
    try ScriptValues.Set(ScriptOn(other), "mSteps", @as(u32, 0));
    walker.GetDataMut(Stats).?.Health = 3;
    try world.End();
    //the script child, and its object for the data
    try std.testing.expectEqual(@as(usize, 2), timeline.ChangedIn(0));
    try std.testing.expect(world.Back());
    try std.testing.expectEqual(@as(u32, 0), VariablesOf(walker).mSteps);
    try std.testing.expect(!VariablesOf(walker).mTarget.IsActive());
    try std.testing.expectEqual(@as(i32, 100), walker.GetData(Stats).?.Health);
    try std.testing.expect(world.Forward());
    try std.testing.expectEqual(@as(u32, 40), VariablesOf(walker).mSteps);
    try std.testing.expectEqual(other.mID, VariablesOf(walker).mTarget.mID);
    try std.testing.expectEqual(@as(i32, 3), walker.GetData(Stats).?.Health);
}

test "a world is compared by its scripts' hidden variables and the objects their file variables loaded too" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const variables = VariablesOf(try world.NewWalker());
    const hidden = try HashNamed(world, arena.allocator(), "_Hidden");
    const loaded = try HashNamed(world, arena.allocator(), "Level's loaded object");

    variables._Hidden += 1;
    variables.Level.mObject = world.mScene;
    try std.testing.expect(hidden != try HashNamed(world, arena.allocator(), "_Hidden"));
    try std.testing.expect(loaded != try HashNamed(world, arena.allocator(), "Level's loaded object"));
    variables._Hidden -= 1;
    variables.Level.mObject = .uninit;
    try std.testing.expectEqual(hidden, try HashNamed(world, arena.allocator(), "_Hidden"));
    try std.testing.expectEqual(loaded, try HashNamed(world, arena.allocator(), "Level's loaded object"));
}

fn HashNamed(world: TestWorld, arena: std.mem.Allocator, field: []const u8) !u64 {
    for (try WorldHash.Gather(arena, world.mWorld)) |entry| {
        if (std.mem.eql(u8, entry.mField, field)) return entry.mHash;
    }
    return error.NotCompared;
}

/// Walker.zig is swapped for its next build, as its file changing does (AManager.Reload), and the scripts caught up with it
fn BuildAgain(world: TestWorld) !void {
    const engine_context = world.mEngineContext;
    const assets = &engine_context.mAssetManager.mECSManager;
    try assets.GetComponentMut(Assets.ScriptAsset, world.mScript.mID).?.SwapIn(engine_context, &NextWalkerExports.info);
    _ = try assets.AddComponentSync(engine_context, world.mScript.mID, Assets.LoadEndedComponent{});
    try ScriptsProcessor.SyncScripts(engine_context, &.{world.mWorld});
    try assets.RemoveComponentSync(engine_context, world.mScript.mID, ComponentInd(Assets.LoadEndedComponent));
}

fn ComponentInd(comptime component_type: type) usize {
    return @FieldType(@import("../../ECSManagers/AManager.zig"), "mECSManager").ComponentInd(component_type);
}

fn NextVariablesOf(entity: Entity) *NextWalker {
    return @ptrCast(@alignCast(VariablesOf(entity)));
}

fn ExpectSetUpForNext(entity: Entity) !void {
    const script = ScriptOn(entity);
    try std.testing.expect(script.HasComponent(OnGameTickScript) and script.HasComponent(EntityComponents.OnLateGameTickScript));
    try std.testing.expect(!script.HasComponent(GameEventScript) and !script.HasComponent(UntypedScriptTag));
}

test "an edited world goes back over what was done before a script was built again, and forward past it" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const walker = try world.NewWalker();
    const gone = try world.NewWalker();
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);

    //0: a variable set, 1: an object deleted, 2: one made, then gone back over
    world.Begin();
    try ScriptValues.Set(ScriptOn(walker), "mSteps", @as(u32, 40));
    try ScriptValues.Set(ScriptOn(walker), "mPokes", @as(u32, 9));
    try world.End();
    world.Begin();
    try ScriptValues.Set(ScriptOn(gone), "mSteps", @as(u32, 6));
    try gone.Delete(engine_context);
    try world.End();
    world.Begin();
    const made = try world.NewWalker();
    try ScriptValues.Set(ScriptOn(made), "mSteps", @as(u32, 3));
    try world.End();
    try std.testing.expect(world.Back());

    try std.testing.expect(ScriptOn(walker).HasComponent(GameEventScript));
    try BuildAgain(world);
    try std.testing.expectEqual(@as(usize, 3), timeline.mCount);
    try ExpectSetUpForNext(walker);
    //1: a variable the new build brought
    try SetJumps(world, walker);

    for (0..2) |_| {
        try std.testing.expectEqual(@as(u32, 8), NextVariablesOf(walker).mJumps);
        try std.testing.expect(world.Back());
        try std.testing.expectEqual(@as(u32, 5), NextVariablesOf(walker).mJumps);
        try std.testing.expectEqual(@as(u32, 40), NextVariablesOf(walker).mSteps);
        try std.testing.expect(!gone.IsActive());
        try std.testing.expect(world.Back());
        try ExpectSetUpForNext(gone);
        try std.testing.expectEqual(@as(u32, 0), NextVariablesOf(gone).mSteps);
        try std.testing.expect(world.Back());
        try std.testing.expectEqual(@as(u32, 0), NextVariablesOf(walker).mSteps);
        try std.testing.expect(!world.Back());
        while (world.Forward()) {}
        try std.testing.expect(!gone.IsActive());
    }
}

fn SetJumps(world: TestWorld, walker: Entity) !void {
    world.Begin();
    try ScriptValues.Set(ScriptOn(walker), "mJumps", @as(u32, 8));
    try world.End();
}

test "what was made and gone back over before a script was built again comes back set up for the new build" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);
    world.Begin();
    const made = try world.NewWalker();
    try ScriptValues.Set(ScriptOn(made), "mSteps", @as(u32, 3));
    try world.End();
    try std.testing.expect(world.Back());
    try BuildAgain(world);
    try std.testing.expect(world.Forward());
    try ExpectSetUpForNext(made);
    try std.testing.expectEqual(@as(u32, 3), NextVariablesOf(made).mSteps);
}

test "a game being played doesn't go back over what it did before a script was built again" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    world.mWorld.mPlayed = true;
    const walker = try world.NewWalker();
    try world.mWorld.mTimeline.Start(engine_context);
    world.Begin();
    try world.Tick();
    try world.End();
    try BuildAgain(world);
    try std.testing.expect(!world.Back() and !world.Forward());
    try std.testing.expectEqual(@as(u32, 1), NextVariablesOf(walker).mSteps);
}

test "a script and a data file that hadn't been built when they were gone back over are set up as they come back" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const assets = &engine_context.mAssetManager.mECSManager;
    const id = world.mScript.mID;
    const data_id = world.mStats.mID;
    const asset = assets.GetComponent(Assets.ScriptAsset, id).?.*;
    const data_asset = assets.GetComponent(Assets.DataAsset, data_id).?.*;
    try assets.RemoveComponentSync(engine_context, id, ComponentInd(Assets.ScriptAsset));
    try assets.RemoveComponentSync(engine_context, data_id, ComponentInd(Assets.DataAsset));
    for ([_]AssetHandle.Type{ id, data_id }) |failed| _ = try assets.AddComponentSync(engine_context, failed, Assets.LoadFailedComponent{ .mKinds = ~@as(u64, 0) });
    try world.mWorld.mTimeline.Start(engine_context);
    world.Begin();
    const made = try world.NewWalker();
    try world.End();
    try std.testing.expect(ScriptOn(made).HasComponent(UntypedScriptTag) and made.GetData(Stats) == null);
    try std.testing.expect(world.Back());

    for ([_]AssetHandle.Type{ id, data_id }) |failed| try assets.RemoveComponentSync(engine_context, failed, ComponentInd(Assets.LoadFailedComponent));
    _ = try assets.AddComponentSync(engine_context, id, asset);
    _ = try assets.AddComponentSync(engine_context, data_id, data_asset);
    try std.testing.expect(world.Forward());
    try std.testing.expect(ScriptOn(made).HasComponent(OnGameTickScript) and !ScriptOn(made).HasComponent(UntypedScriptTag));
    try std.testing.expectEqual(@as(u32, 7), VariablesOf(made)._Hidden);
    try std.testing.expectEqual(@as(i32, 100), made.GetData(Stats).?.Health);
}

test "a script built again keeps what is in the graveyard good, and dropping it gives everything back" {
    var world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const walker = try world.NewWalker();
    const gone = try world.NewWalker();
    const script_refs = world.RefsOf(world.mScript);
    const data_refs = world.RefsOf(world.mStats);
    const timeline = &world.mWorld.mTimeline;
    try timeline.Start(engine_context);
    for (0..3) |_| {
        world.Begin();
        try world.Tick();
        try world.End();
    }
    world.Begin();
    try gone.Delete(engine_context);
    try world.End();

    const asset = world.mEngineContext.mAssetManager.GetLoadedAsset(Assets.ScriptAsset, world.mScript.mID).?;
    try asset.SwapIn(engine_context, &NextWalkerExports.info);
    //what SyncScripts does for a game being played
    timeline.DropAll(engine_context);
    try std.testing.expect(!world.Back() and !world.Forward());
    const variables: *NextWalker = @ptrCast(@alignCast(VariablesOf(walker)));
    try std.testing.expectEqual(@as(u32, 3), variables.mSteps);
    try std.testing.expectEqual(@as(u32, 5), variables.mJumps);
    //one of each was on the deleted object
    try std.testing.expectEqual(script_refs - 1, world.RefsOf(world.mScript));
    try std.testing.expectEqual(data_refs - 2, world.RefsOf(world.mStats));

    world.Begin();
    try world.Tick();
    try world.End();
    try std.testing.expect(world.Back());
    try std.testing.expectEqual(@as(u32, 3), @as(*NextWalker, @ptrCast(@alignCast(VariablesOf(walker)))).mSteps);
}

test "at random, scripts run, poked, set, made and deleted, the world is always what it was there" {
    for ([_]u64{ 0x5C, 1, 2 }) |seed| {
        var world = try TestWorld.Init();
        defer world.Deinit();
        const engine_context = world.mEngineContext;
        for (0..4) |_| _ = try world.NewWalker();
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const timeline = &world.mWorld.mTimeline;
        try timeline.Start(engine_context);

        const State = struct { mWorld: Snapshot, mHidden: u64 };
        const StateOf = struct {
            fn Of(allocator: std.mem.Allocator, in: *WorldManager) !State {
                var hidden = std.hash.Wyhash.init(0);
                for ((try in.GetEntityGroup(allocator, .{ .Component = DataComponent })).items) |id| hidden.update(std.mem.asBytes(&VariablesOf(in.GetEntity(id))._Hidden));
                return .{ .mWorld = try .Of(allocator, in), .mHidden = hidden.final() };
            }
        }.Of;
        var worlds: std.ArrayList(State) = .empty;
        try worlds.append(arena.allocator(), try StateOf(arena.allocator(), world.mWorld));
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        for (0..300) |_| {
            switch (random.uintLessThan(u32, 10)) {
                0...3 => {
                    worlds.shrinkRetainingCapacity(timeline.mDone + 1);
                    world.Begin();
                    for (0..random.uintLessThan(usize, 4)) |_| {
                        const walkers = (try world.mWorld.GetEntityGroup(engine_context.Scratch(), .{ .Component = DataComponent })).items;
                        const any = if (walkers.len > 0) world.mWorld.GetEntity(walkers[random.uintLessThan(usize, walkers.len)]) else null;
                        switch (random.uintLessThan(u32, 8)) {
                            0, 1, 2 => try world.Tick(),
                            3 => if (any) |walker| {
                                _ = try world.mWorld.Dispatch(engine_context, Poked{ .mTarget = walker });
                            },
                            4 => if (any) |walker| try ScriptValues.Set(ScriptOn(walker), "mFails", random.boolean()),
                            5 => if (any) |walker| {
                                walker.GetDataMut(Stats).?.Health = random.int(i16);
                            },
                            6 => if (walkers.len < 9) {
                                _ = try world.NewWalker();
                            },
                            else => if (any) |walker| try walker.Delete(engine_context),
                        }
                    }
                    try world.End();
                    try worlds.append(arena.allocator(), try StateOf(arena.allocator(), world.mWorld));
                },
                4...6 => _ = world.Back(),
                else => _ = world.Forward(),
            }
            const expected = worlds.items[timeline.mDone];
            try expected.mWorld.ExpectNow(arena.allocator(), world.mWorld);
            try std.testing.expectEqual(expected.mHidden, (try StateOf(arena.allocator(), world.mWorld)).mHidden);
            _ = engine_context._Internal.ScratchArena.reset(.retain_capacity);
        }
    }
}
