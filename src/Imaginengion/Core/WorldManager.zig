const WorldManager = @This();

const std = @import("std");

const EngineContext = @import("EngineContext.zig");
const Tracy = @import("Tracy.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const LayerType = @import("../ECSComponents/Scene/SceneComponent.zig").LayerType;
const OverlayCanvas = @import("../Math/OverlayCanvas.zig");
const WorldBVH = @import("WorldBVH.zig");
const DrawBlend = @import("DrawBlend.zig");
const WorldClocks = @import("WorldClocks.zig");
const WorldRandom = @import("WorldRandom.zig");
const CodeTimers = @import("CodeTimers.zig");
const Timeline = @import("Timeline.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const MemoryNode = @import("Allocators.zig").MemoryNode;
const ESceneComponents = @import("../ECSComponents/SComponents.zig").EComponents;

const Entity = @import("../ECSObjects/Entity.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const Player = @import("../ECSObjects/Player.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const DataComponent = @import("../ECSComponents/Shared/DataComponent.zig");
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const SpawnPossComponent = @import("../ECSComponents/SComponents.zig").SpawnPossComponent;
const OverlayComponent = @import("../ECSComponents/PComponents.zig").OverlayComponent;
const UIElementComponent = @import("../ECSComponents/EComponents.zig").UIElementComponent;
const PopupRefComponent = @import("../ECSComponents/UIComponents.zig").PopupRefComponent;
const UIManager = @import("../UI/UIManager.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const PointerEventData = @import("../Events/PointerEventData.zig");
const GameEvents = @import("../Scripts/GameEvents.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const ScriptResult = @import("../Scripts/ScriptABI.zig").ScriptResult;
const PathType = @import("../ECSManagers/AManager.zig").PathType;
const Histories = @import("../Undo/Histories.zig");

const EManager = @import("../ECSManagers/EManager.zig");
const GCManager = @import("../ECSManagers/GCManager.zig");
const PManager = @import("../ECSManagers/PManager.zig");
const SManager = @import("../ECSManagers/SManager.zig");
const PhysicsManager = @import("../Physics/PhysicsManager.zig");
const TransformSystem = @import("../Physics/TransformSystem.zig");
const BVHBuildSystem = @import("BVHBuildSystem.zig");

const EEventData = @import("../Events/EManagerData.zig");
const GCEventData = @import("../Events/GCManagerData.zig");
const PEventData = @import("../Events/PManagerData.zig");
const SEventData = @import("../Events/SManagerData.zig");
const ECSEventData = @import("../Events/ECSEventData.zig");
const PhysicsEventData = @import("../Events/PhysicsEventData.zig");
const WorldEventData = @import("../Events/WorldEventData.zig");
pub const EventManagerT = @import("../Events/EventManager.zig").EventManager(WorldEventData);
pub const PointerEventManagerT = @import("../Events/EventManager.zig").EventManager(PointerEventData);

const ClearAndFreeOptions = enum {
    All,
    EManager,
    GCManager,
    PManager,
    SManager,
};

/// This world's node of the memory tree, under the engine's: its own Keep and Scratch (Keep, Scratch), so what it takes is
/// told apart from the engine's and other worlds', and its ECSs' nodes under it
mMemory: MemoryNode = .{},

/// Whether what is in it is a game being played, by a player or in the editor. Its scripts can't be left for later, so one
/// added to it that still has to compile is waited for
mPlayed: bool = false,

mEManager: EManager = .empty,
mGCManager: GCManager = .empty,
mPManager: PManager = .empty,
mSManager: SManager = .empty,

/// What physics carries from one step of this world to the next: leftover step time and which pairs
/// were touching. It is about this world's entities, so it lives and is cleared with them
mPhysicsManager: PhysicsManager = .{},

/// How much time this world's game has lived through (Core/WorldClocks.zig): what its timers, physics and animations go
/// by, not the real clock. Moved by the scheduler on the passes this world's game runs
mClocks: WorldClocks = .{},

/// The timers started from code in this world (IM.CodeTimer), in an ECS of their own. They go by its clocks, so they
/// live and are cleared with them
mCodeTimers: CodeTimers = .{},

/// This world's random numbers for gameplay (Random) and the seed they come from (Core/WorldRandom.zig). A world copied
/// (pressing Play) or cleared out has no seed again, so each play gets numbers of its own. Numbers drawn by a hook that
/// fails are not given back: the hook's transaction doesn't cover it
mRandom: WorldRandom = .{},

/// What this world asks the program to do about the whole world, like quitting the game (Events/WorldEventData.zig)
mEventManager: EventManagerT = .empty,

/// The game events sent in this world (Emit), waiting for their phase (see Scripts/GameEvents.zig)
mGameEventManager: GameEvents.GameEventManager = .empty,
/// Goes up whenever which scripts hear game events, or the order they hear them in, may have changed: a GameEventScript
/// tag going on or coming off, or a scene moving in the stack. A handler list built at one count (ScriptsProcessor
/// .ProcessGameEvents) is built again once it moves. A script deleted needs no count: it is skipped as gone
mEventHandlersVersion: u64 = 0,

/// How every overlay scene in this world turns its units into screen pixels: one for all of them, so they all share
/// the one screen space, and the renderer can hold all their shapes in one tree. Each view still places that space
/// on its own camera and resolution. Not saved yet: the editor sets its own world's, game worlds keep the default
mOverlayScaleMode: OverlayCanvas.OverlayScaleMode = .ScaleWithScreen,

/// The players' presses on this world's action ports: which buttons are down and which ports each press holds
/// (Inputs/ActionInput.zig). About this world's objects, so it lives and is cleared with them
mActionInput: ActionInput = .empty,

/// What the mouse is over and holding down in this world, as tags and events on its entities. Any entity, not just UI
mPointerSystem: PointerSystem = .empty,
/// What the pointer does to entities, sent by mPointerSystem (see Events/PointerEventData.zig)
mPointerEventManager: PointerEventManagerT = .empty,
/// This world's UI land: the UI-only side of its entities that have UI, and what the UI does (see UI/UIManager.zig)
mUIManager: UIManager = .empty,

/// What happened in this world, to go back and forward over. Off until something starts it (Core/Timeline.zig)
mTimeline: Timeline = .empty,

/// A tick of its game is running that may still be taken back, so quitting in it waits until it can't (Programs/TickRerun.zig)
mHoldsQuit: bool = false,
/// The newest tick asked to quit, and that waits
mQuitWaits: bool = false,

/// Everything in this world that takes up space, one tree per layer: built at the start of each frame (BuildBVH), refit
/// as things move. Names entities by id, so it goes with them
mBVH: WorldBVH = .{},
/// What moved, drawn on its way between two game steps
mDrawBlend: DrawBlend = .empty,

/// The world's trees over what it has now. Places what was made at the last commit first, since nothing has yet, where the
/// game has it rather than where the last frame drew it (DrawBlend)
pub fn BuildBVH(self: *WorldManager, engine_context: *EngineContext) !void {
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{self});
    try engine_context.mSystems.RunSystem(BVHBuildSystem, engine_context, .{ self, BVHBuildSystem.AssetFonts{ .mEngineContext = engine_context } });
}

/// How many screen pixels one unit of this world's screen space covers, on a target this tall
pub fn OverlayPixelsPerUnit(self: *const WorldManager, target_height: f32, display_scale: f32) f32 {
    return OverlayCanvas.PixelsPerUnit(self.mOverlayScaleMode, target_height, display_scale);
}

pub fn GetEntity(self: *WorldManager, entity_id: Entity.Type) Entity {
    return Entity{ .mID = entity_id, .mManager = self };
}

pub fn GetGameContext(self: *WorldManager, gamecontext_id: GameContext.Type) GameContext {
    return GameContext{ .mID = gamecontext_id, .mManager = self };
}

pub fn GetPlayer(self: *WorldManager, player_id: Player.Type) Player {
    return Player{ .mID = player_id, .mManager = self };
}

pub fn GetScene(self: *WorldManager, scene_id: Scene.Type) Scene {
    return Scene{ .mID = scene_id, .mManager = self };
}

/// Memory of this world's that lasts until it is freed: its ECSs and everything in them, its queues, its physics state.
/// The engine's Keep (EngineContext.Keep) is for what every world shares
pub fn Keep(self: *WorldManager) std.mem.Allocator {
    return self.mMemory.Keep();
}

/// Memory for work on this world during this pass of the loop only, emptied at its end. Never freed by hand
pub fn Scratch(self: *WorldManager) std.mem.Allocator {
    return self.mMemory.Scratch();
}

/// Sets up the world, and makes its ECSs (ECSs) known to the systems layer
pub fn Init(self: *WorldManager, engine_context: *EngineContext) !void {
    const tag = engine_context.WorldTag(self);
    self.mMemory.Init(engine_context, if (tag == 0) "World" else EngineContext.WorldName(tag));
    //inside the engine's context by value
    self.mMemory.Attach(&engine_context._Internal.Memory, @sizeOf(WorldManager), true);
    const keep_allocator = self.Keep();
    try self.mEManager.Init(keep_allocator);
    try self.mGCManager.Init(keep_allocator);
    try self.mPManager.Init(keep_allocator);
    try self.mSManager.Init(keep_allocator);
    try self.mPhysicsManager.Init(keep_allocator);
    try self.mCodeTimers.Init(keep_allocator);
    try self.mUIManager.Init(keep_allocator);

    const systems = &engine_context.mSystems;
    inline for (self.ECSs()) |ecs| {
        try systems.Register(keep_allocator, ecs);
        //templates load into the asset world on demand, in the middle of a run, and are read straight back. Nor is a
        //template loaded during a hook part of the hook's transaction: the hook failing mustn't undo the load
        if (self == &engine_context.mAssetWorld) {
            ecs.SetRunDepth(null);
        } else {
            engine_context.mTransactions.Register(ecs);
        }
    }
}

/// The world's ECSs: its four object types', its code timers' and its UI elements'
pub fn ECSs(self: *WorldManager) struct { *EManager.ECSManagerT, *GCManager.ECSManagerT, *PManager.ECSManagerT, *SManager.ECSManagerT, *CodeTimers.ECSManagerT, *UIManager.ECSManagerT } {
    return .{ &self.mEManager.mECSManager, &self.mGCManager.mECSManager, &self.mPManager.mECSManager, &self.mSManager.mECSManager, &self.mCodeTimers.mECSManager, &self.mUIManager.mECSManager };
}

/// One step of this world's physics, in each of its game steps
pub fn StepPhysics(self: *WorldManager, engine_context: *EngineContext) !void {
    try self.mPhysicsManager.Step(engine_context, self);
}

/// Points every event manager under this world at the engine-wide synchronous listener.
pub fn SetSyncCallback(self: *WorldManager, ctx: anytype, comptime handler: anytype) void {
    self.mEManager.SetSyncCallback(ctx, handler);
    self.mGCManager.SetSyncCallback(ctx, handler);
    self.mPManager.SetSyncCallback(ctx, handler);
    self.mSManager.SetSyncCallback(ctx, handler);
    self.mPhysicsManager.SetSyncCallback(ctx, handler);
    self.mPointerEventManager.SetSyncCallback(ctx, handler);
    self.mUIManager.SetSyncCallback(ctx, handler);
    self.mEventManager.SetSyncCallback(ctx, handler);
}

/// Links every reference in this world that is waiting for an object that is loaded now, see ECSObjects/ObjectLink.zig.
/// For after a file is read into it
pub fn RelinkRefs(self: *WorldManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("WorldManager::RelinkRefs", @src());
    defer zone.Deinit();

    try ScriptValues.Relink(engine_context, self);
    const scratch_allocator = self.Scratch();

    const scene_ids = try self.GetSceneGroup(scratch_allocator, .{ .Component = SpawnPossComponent });
    for (scene_ids.items) |scene_id| {
        const scene = Scene{ .mID = scene_id, .mManager = self };
        if (scene.GetComponentMut(SpawnPossComponent)) |spawn_poss| spawn_poss.Relink();
    }

    const player_ids = try self.GetPlayerGroup(scratch_allocator, .{ .Component = OverlayComponent });
    for (player_ids.items) |player_id| {
        const player = Player{ .mID = player_id, .mManager = self };
        if (player.GetComponentMut(OverlayComponent)) |overlay| overlay.Relink();
    }

    //a popup reference is on its entity's UI element, in the UIManager's ECS
    const entity_ids = try self.GetEntityGroup(scratch_allocator, .{ .Component = UIElementComponent });
    for (entity_ids.items) |entity_id| {
        if (UIManager.GetUIComponentMut(self.GetEntity(entity_id), PopupRefComponent)) |popup_ref| popup_ref.Relink();
    }
}

/// Asks to quit the game this world is playing, handled at the end of the frame (see WorldEventData.QuitGameEvent)
pub fn QuitGame(self: *WorldManager, engine_context: *EngineContext) !void {
    _ = engine_context;
    if (self.mHoldsQuit) {
        self.mQuitWaits = true;
        return;
    }
    try self.mEventManager.Insert(self.Keep(), .EndOfFrame, .{ .QuitGame = .{ .mWorld = self } });
}

/// The sounds that stop with the objects playing them stop
fn StopSounds(self: *WorldManager, engine_context: *EngineContext) void {
    engine_context.mAudioManager.StopVoicesIn(engine_context.Scratch(), self) catch |err| {
        std.log.err("A world's sounds could not be stopped with it: {s}", .{@errorName(err)});
    };
}

pub fn Deinit(self: *WorldManager, engine_context: *EngineContext) void {
    //it holds components of the ECSs'
    self.mTimeline.Stop(engine_context);
    self.StopSounds(engine_context);
    inline for (self.ECSs()) |ecs| {
        engine_context.mSystems.Unregister(engine_context.Keep(), ecs);
        if (self != &engine_context.mAssetWorld) engine_context.mTransactions.Unregister(engine_context.Keep(), ecs);
    }
    self.mEManager.Deinit(engine_context);
    self.mGCManager.Deinit(engine_context);
    self.mPManager.Deinit(engine_context);
    self.mSManager.Deinit(engine_context);
    self.mCodeTimers.Deinit(engine_context);
    //after the entities, whose UI elements ask it to be deleted as they go
    self.mUIManager.Deinit(engine_context);
    self.mPointerSystem.Deinit(self.Keep());
    self.mPointerEventManager.Deinit(self.Keep());
    self.mRandom.Deinit(self.Keep());
    self.mPhysicsManager.Deinit(self.Keep());
    self.mEventManager.Deinit(self.Keep());
    self.mGameEventManager.Deinit(self.Keep());
    self.mBVH.Deinit(self.Keep());
    self.mActionInput.Deinit(self.Keep());
    self.mDrawBlend.Deinit(self.Keep());
    self.mMemory.Detach();
}

/// Sends the game event `event` (an instance of an event file's struct, see Scripts/GameEvents.zig) in this world: every
/// script in it with a handler for it is handed it at the event's phase. Copied, so it can be a temporary
pub fn Emit(self: *WorldManager, engine_context: *EngineContext, event: anytype) !void {
    const T = @TypeOf(event);
    comptime GameEvents.Check(T);
    //sent from a hook, it waits for the hook to be kept: one that fails never sent it. The hook is kept straight after it
    //runs, so an event for the phase being handled still goes in this same pass
    if (engine_context.mTransactions.OpenTransaction()) |transaction| {
        try transaction.OnCommit(HeldEvent{
            .mWorld = self,
            .mPhase = GameEvents.PhaseOf(T),
            .mId = GameEvents.IdOf(T),
            .mBytes = try transaction.Dupe(std.mem.asBytes(&event)),
        }, HeldEvent.Send);
        return;
    }
    try self.mGameEventManager.Insert(self.Keep(), GameEvents.PhaseOf(T), GameEvents.IdOf(T), std.mem.asBytes(&event));
}

/// A game event sent inside a transaction, waiting for it to be kept (Emit)
const HeldEvent = struct {
    mWorld: *WorldManager,
    mPhase: GameEvents.GamePhase,
    mId: u64,
    mBytes: []const u8,

    fn Send(_: *EngineContext, self: *HeldEvent) void {
        self.mWorld.mGameEventManager.Insert(self.mWorld.Keep(), self.mPhase, self.mId, self.mBytes) catch |err| {
            std.log.err("A game event a kept transaction sent was lost: {s}", .{@errorName(err)});
        };
    }
};

/// Sends the game event `event` in this world right now, whatever its phase: every script in it with a handler for it
/// has run by the time this returns, and .Handled comes back if one kept it from the rest. Handlers run inside the
/// caller, so what they write is there straight after, but objects and components they add or remove still land when
/// the outermost system run ends. A handler dispatching the event that led to it recurses until the stack runs out
pub fn Dispatch(self: *WorldManager, engine_context: *EngineContext, event: anytype) !ScriptResult {
    const T = @TypeOf(event);
    comptime GameEvents.Check(T);
    return ScriptsProcessor.RunEventHandlers(engine_context, self, GameEvents.IdOf(T), &event);
}

/// This world's random numbers: `random.float(f32)` from 0 to 1, `random.intRangeAtMost(i32, 1, 6)` and the rest of
/// std.Random. Asked for each time it is needed, not kept: the numbers start over every tick and game step (WorldRandom).
/// A world no game was started in (the editor's) gets a seed here. A script's function has numbers of its own, the
/// same whatever other scripts draw and whichever runs first
pub fn Random(self: *WorldManager, engine_context: *EngineContext) std.Random {
    self.StartRandom(engine_context);
    if (OwnRandom(engine_context)) |own| return own.Random();
    return self.mRandom.mGenerator.random();
}

/// A number of its own for a script just put on an object in this world (ScriptComponent.mNumber), 0 where no game is
/// played
pub fn NumberScript(self: *WorldManager, engine_context: *EngineContext) u64 {
    if (!self.mPlayed) return 0;
    if (OwnRandom(engine_context)) |own| return own.NumberScript();
    return self.mRandom.NumberScript();
}

/// The random numbers of the script function running on this thread, null outside one
fn OwnRandom(engine_context: *EngineContext) ?*WorldRandom.OfFunction {
    const transaction = engine_context.mTransactions.OpenTransaction() orelse return null;
    return if (transaction.mOwnRandom) |*own| own else null;
}

/// Gives this world its seed, from the OS, unless it has one: as its game starts, before its first start script
pub fn StartRandom(self: *WorldManager, engine_context: *EngineContext) void {
    if (self.mRandom.mStartSeed != null) return;
    var seed: u64 = undefined;
    engine_context.Io().random(std.mem.asBytes(&seed));
    self.mRandom.Start(seed, &self.mClocks);
}

/// A UUID for a new object in this world. In a game being played it comes from the seed the game started with
/// (WorldRandom.NewUUID), so playing it again gives the object the same one. Anywhere else it is from the OS: what the
/// editor makes is saved, and must never have one that was given before
pub fn NewUUID(self: *WorldManager, engine_context: *EngineContext) u64 {
    if (self.mPlayed) {
        self.StartRandom(engine_context);
        return self.mRandom.NewUUID(&self.mClocks);
    }
    const io_source = std.Random.IoSource{ .io = engine_context.Io() };
    return io_source.interface().int(u64);
}

/// Has this world's random numbers come from `seed` from here on, for a level that is the same for everyone or a run to
/// play again: the same seed gives the same numbers so many game steps later, whenever it is set. Not for one of a
/// batch's hooks to do while the others run: it is run again on its own (error.RunSerially)
pub fn SeedRandom(self: *WorldManager, engine_context: *EngineContext, seed: u64) !void {
    if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
    self.StartRandom(engine_context);
    self.mRandom.SetSeed(seed, &self.mClocks);
    if (OwnRandom(engine_context)) |own| own.StartOver();
}

pub fn clearAndFree(self: *WorldManager, engine_context: *EngineContext, options: ClearAndFreeOptions) void {
    //what a run holds names the entities going
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    const zone = Tracy.ZoneInit("WorldManager::clearAndFree", @src());
    defer zone.Deinit();

    //what it would go back over goes. Whoever wants another for what comes next starts it again
    self.mTimeline.Stop(engine_context);
    //the ids of what is going are given out again
    self.StopSounds(engine_context);

    //the physics state names entities by id, so it goes whenever they do
    if (options == .All or options == .EManager) self.mPhysicsManager.Reset(self.Keep());
    //a world cleared out starts its game over
    if (options == .All) self.mClocks.Reset();
    if (options == .All) self.mQuitWaits = false;
    //and its timers from code, which go by those clocks
    if (options == .All) self.mCodeTimers.clearAndFree(engine_context);
    if (options == .All) self.mActionInput.Reset(self.Keep());
    //and its random numbers, from another seed
    if (options == .All) self.mRandom.Reset();
    //so does the tree
    if (options == .All or options == .EManager) self.mBVH.Clear();
    if (options == .All or options == .EManager) self.mDrawBlend.Reset();
    //asks about the world that is going. Safe from inside this world's own ProcessEvents: its loop sees the list empty
    if (options == .All) self.mEventManager.EventsReset(self.Keep(), .ClearAndFree);
    //game events too, which can name the entities going
    if (options == .All) self.mGameEventManager.ClearAndFree(self.Keep());

    switch (options) {
        .All => {
            self.mEManager.clearAndFree(engine_context);
            self.mGCManager.clearAndFree(engine_context);
            self.mPManager.clearAndFree(engine_context);
            self.mSManager.clearAndFree(engine_context);
        },
        .EManager => self.mEManager.clearAndFree(engine_context),
        .GCManager => self.mGCManager.clearAndFree(engine_context),
        .PManager => self.mPManager.clearAndFree(engine_context),
        .SManager => self.mSManager.clearAndFree(engine_context),
    }

    //what was open, typed into, hovered and held is about the entities that went, and their UI elements go with them
    if (options == .All or options == .EManager) {
        self.mUIManager.clearAndFree(engine_context);
        self.mPointerSystem.Reset();
        self.mPointerEventManager.EventsReset(self.Keep(), .ClearAndFree);
    }
}

pub fn Copy(self: *WorldManager, engine_context: *EngineContext, other_world: *WorldManager) !void {
    //what a run holds wouldn't be copied the way it lands
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    const zone = Tracy.ZoneInit("WorldManager::Copy", @src());
    defer zone.Deinit();
    try self.mEManager.Copy(engine_context, &other_world.mEManager);
    try self.mGCManager.Copy(engine_context, &other_world.mGCManager);
    try self.mPManager.Copy(engine_context, &other_world.mPManager);
    try self.mSManager.Copy(engine_context, &other_world.mSManager);

    //the ECS copies components by value, so every object handle in them still points at this world.
    //ids carry over, so only the manager has to change, and only once all four managers are across
    other_world.RetargetHandles();

    //every copied UIElementComponent still has to get a UI element of its own, in the copy's UI land
    try other_world.mUIManager.AdoptAll(engine_context);

    //its overlays measure the screen the same way
    other_world.mOverlayScaleMode = self.mOverlayScaleMode;

    //physics state is not copied: the copy starts its own stepping, so nothing in it has touched yet
    other_world.mPhysicsManager.Reset(other_world.Keep());
    //nor are game events waiting here: they were sent in this world, the copy starts with none
    other_world.mGameEventManager.ClearAndFree(other_world.Keep());
    //nor its time: the copy's game starts at 0 (pressing Play)
    other_world.mClocks.Reset();
    //nor its timers from code, which went by this world's clocks (the handles to them were emptied by RetargetHandles)
    other_world.mCodeTimers.clearAndFree(engine_context);
    //nor what is pressed: nothing in the copy has been
    other_world.mActionInput.Reset(other_world.Keep());
    other_world.mDrawBlend.Reset();
    //nor its seed: each play gets its own
    other_world.mRandom.Reset();
}

/// Points every object handle (Entity, GameContext, Player, Scene) held in this world's components at
/// this world. The same fields ECSObject's Core.AddComponent sets on a new component, for copies that
/// never go through it.
fn RetargetHandles(self: *WorldManager) void {
    self.RetargetECSHandles(&self.mEManager.mECSManager);
    self.RetargetECSHandles(&self.mGCManager.mECSManager);
    self.RetargetECSHandles(&self.mPManager.mECSManager);
    self.RetargetECSHandles(&self.mSManager.mECSManager);
}

/// RetargetHandles for every script's object variables and data file's object fields, which live in their DLL rather
/// than in a component
fn RetargetScriptHandles(self: *WorldManager, ecs_manager: anytype) void {
    for (ecs_manager.GetComponentSlice(ScriptComponent)) |*component| {
        if (ScriptValues.InstanceOf(component)) |instance| ScriptValues.Retarget(instance, self);
    }
    for (ecs_manager.GetComponentSlice(DataComponent)) |*component| {
        if (ScriptValues.InstanceOf(component)) |instance| ScriptValues.Retarget(instance, self);
    }
}

fn RetargetECSHandles(self: *WorldManager, ecs_manager: anytype) void {
    self.RetargetScriptHandles(ecs_manager);
    inline for (@TypeOf(ecs_manager.*).ComponentTypes) |component_type| {
        //most components hold no handles, and those are skipped at compile time
        if (comptime HoldsObjectHandle(component_type)) {
            const type_info = @typeInfo(component_type);
            for (ecs_manager.GetComponentSliceMut(component_type)) |*component| {
                inline for (type_info.@"struct".field_types, type_info.@"struct".field_names) |field_type, field_name| {
                    if (comptime IsObjectHandle(field_type)) {
                        @field(component, field_name).mManager = self;
                    }
                }
            }
        }
    }
}

fn HoldsObjectHandle(comptime component_type: type) bool {
    const type_info = @typeInfo(component_type);
    if (type_info != .@"struct") return false;
    for (type_info.@"struct".field_types) |field_type| {
        if (IsObjectHandle(field_type)) return true;
    }
    return false;
}

/// The objects whose mManager is a *WorldManager. An AssetHandle points at the engine's one asset
/// manager, which every world shares, so it is right in a copy as it is.
fn IsObjectHandle(comptime field_type: type) bool {
    return field_type == Entity or
        field_type == GameContext or
        field_type == Player or
        field_type == Scene;
}

pub fn ProcessEvents(self: *WorldManager, comptime event_data: type, comptime event_category: event_data.EventCategories, engine_context: *EngineContext, callback_list: *std.DoublyLinkedList) !void {
    if (event_data == EEventData) {
        try self.mEManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
    } else if (event_data == GCEventData) {
        try self.mGCManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
    } else if (event_data == PEventData) {
        try self.mPManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
    } else if (event_data == SEventData) {
        try self.mSManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
    } else if (event_data == PhysicsEventData) {
        try self.mPhysicsManager.ProcessEvents(event_category, engine_context, callback_list);
    } else if (event_data == WorldEventData) {
        try self.mEventManager.ProcessCategory(event_category, engine_context, callback_list.*);
        self.mEventManager.ClearCategory(self.Keep(), event_category, .ClearRetainingCapacity);
    } else if (event_data == ECSEventData) {
        try self.mEManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
        try self.mGCManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
        try self.mPManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
        try self.mSManager.ProcessEvents(event_data, event_category, engine_context, callback_list);
    } else {
        std.log.err("WorldManager.ProcessEvents does not currently handle processing events of type {s}", .{@typeName(event_data)});
    }
}

/// Handles the deletes asked for in this world: the managers' own events before the ECS's, since an object's Delete is
/// queued on its manager and handling it queues the ECS destroy. Scenes go first, since deleting one deletes its entities
/// too
pub fn ProcessDeletes(self: *WorldManager, engine_context: *EngineContext) !void {
    var callback_list: std.DoublyLinkedList = .{};
    try self.ProcessEvents(SEventData, .EndOfFrame, engine_context, &callback_list);
    try self.ProcessEvents(GCEventData, .EndOfFrame, engine_context, &callback_list);
    try self.ProcessEvents(PEventData, .EndOfFrame, engine_context, &callback_list);
    try self.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
    try self.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);
    //last, so the UI element of an entity that went here goes with it
    try self.mUIManager.ProcessDeletes(engine_context);
}

/// A new scene, player or game context with no components, for one whose components all come from somewhere else
/// (a file, a template). A scene is left out of the stack until a SceneComponent is added through PostParse.
/// Entities are made blank by the scene they go in (Scene.CreateEntity with Entity.BlankConfig)
pub fn CreateBlank(self: *WorldManager, comptime obj_t: type, engine_context: *EngineContext) !obj_t {
    if (obj_t == Scene) {
        return try self.mSManager.CreateBlankScene(engine_context);
    } else if (obj_t == Player) {
        return try self.CreatePlayer(engine_context, Player.BlankConfig);
    } else if (obj_t == GameContext) {
        return try self.CreateGameContext(engine_context, GameContext.BlankConfig);
    } else if (obj_t == Entity) {
        @compileError("an entity has to belong to a scene, create it with Scene.CreateEntity(Entity.BlankConfig)");
    } else {
        @compileError(std.fmt.comptimePrint("{s} is not an object type owned by the WorldManager", .{@typeName(obj_t)}));
    }
}

/// A new copy of the template `tmpl` (a handle to a SceneAsset, PlayerAsset or GCAsset, going by obj_t). It has no
/// UUID and takes the template's name. See Core.Fill. Entities are spawned by the scene they go in (Scene.Spawn)
pub fn Spawn(self: *WorldManager, comptime obj_t: type, engine_context: *EngineContext, tmpl: AssetHandle) !obj_t {
    if (obj_t == Entity) @compileError("an entity has to belong to a scene, spawn it with Scene.Spawn");
    const object = try self.CreateBlank(obj_t, engine_context);
    errdefer object.Delete(engine_context) catch {};
    try object.SetTmpl(engine_context, tmpl);
    if (obj_t == Scene) try self.SceneLoaded(engine_context, object);
    return object;
}

/// A new object read from the file at `rel_path` under `path_type`'s root (a .imsc, .impl or .imgc, going by obj_t),
/// UUID and all, the way a level is opened. Entities are loaded by the scene they go in (Scene.LoadEntity)
pub fn Load(self: *WorldManager, comptime obj_t: type, engine_context: *EngineContext, rel_path: []const u8, path_type: PathType) !obj_t {
    const zone = Tracy.ZoneInit("WorldManager::Load", @src());
    defer zone.Deinit();
    zone.Text(rel_path);
    if (obj_t == Scene) {
        const scene = try self.mSManager.LoadScene(engine_context, rel_path, path_type);
        //as just opened, it has nothing to save, whatever the editor's history says about a scene with its UUID
        Histories.MarkSaved(engine_context, scene);
        try self.SceneLoaded(engine_context, scene);
        return scene;
    } else if (obj_t == Player) {
        const player = try self.mPManager.LoadPlayer(engine_context, rel_path, path_type);
        Histories.MarkSaved(engine_context, player);
        return player;
    } else if (obj_t == GameContext) {
        const game_context = try self.mGCManager.LoadGameContext(engine_context, rel_path, path_type);
        Histories.MarkSaved(engine_context, game_context);
        return game_context;
    } else if (obj_t == Entity) {
        @compileError("an entity has to belong to a scene, load it with Scene.LoadEntity");
    } else {
        @compileError(std.fmt.comptimePrint("{s} is not an object type owned by the WorldManager", .{@typeName(obj_t)}));
    }
}

/// The object with UUID `uuid` if this world has one loaded, otherwise the file at `rel_path` loaded as Load does.
/// For something loaded once and found again each time after (a pause menu shown on every Esc) without a second
/// copy. `uuid` is the one saved in the file: if the file holds another, every call loads it again, so that is warned
pub fn LoadOrGet(self: *WorldManager, comptime obj_t: type, engine_context: *EngineContext, uuid: u64, rel_path: []const u8, path_type: PathType) !obj_t {
    if (obj_t == Entity) @compileError("an entity has to belong to a scene, use Scene.LoadOrGetEntity");
    if (self.GetObjectByUUID(obj_t, uuid)) |object| return object;
    const object = try self.Load(obj_t, engine_context, rel_path, path_type);
    if (object.GetUUID() != uuid) {
        std.log.warn("LoadOrGet: {s} has UUID {d}, not {d}, so it is loaded again each call", .{ rel_path, object.GetUUID(), uuid });
    }
    return object;
}

/// Tells the program `scene` is in this world and finished loading, see WorldEventData.SceneLoadedEvent
fn SceneLoaded(self: *WorldManager, engine_context: *EngineContext, scene: Scene) !void {
    _ = try self.mEventManager.Dispatch(engine_context, .{ .SceneLoaded = .{ .mWorld = self, .mScene = scene } });
}

/// Writes `object` (an Entity, Scene, Player or GameContext) over the file it was last saved to or loaded from,
/// asking for a file the first time, as SaveAs does (and can be cancelled the same way)
pub fn Save(self: *WorldManager, engine_context: *EngineContext, object: anytype) !void {
    const zone = Tracy.ZoneInit("WorldManager::Save", @src());
    defer zone.Deinit();
    try self.GetManager(@TypeOf(object)).SaveObject(engine_context, object);
    Histories.MarkSaved(engine_context, object);
}

/// Asks for a file (a .imen, .imsc, .impl or .imgc, going by the object's type) and writes `object` to it.
/// error.SaveCancelled when no file was picked, so nothing was written
pub fn SaveAs(self: *WorldManager, engine_context: *EngineContext, object: anytype) !void {
    const zone = Tracy.ZoneInit("WorldManager::SaveAs", @src());
    defer zone.Deinit();
    try self.GetManager(@TypeOf(object)).SaveObjectAs(engine_context, object);
    Histories.MarkSaved(engine_context, object);
}

//===============================Scenes==============================================
pub fn NewScene(self: *WorldManager, engine_context: *EngineContext, layer_type: LayerType, config: Scene.CreateConfig) !Scene {
    return try self.mSManager.CreateScene(engine_context, layer_type, config);
}

pub fn DestroyScene(self: *WorldManager, engine_context: *EngineContext, destroy_scene: Scene) !void {
    try self.mSManager.DeleteScene(engine_context, destroy_scene.mID);
}

pub fn MoveScene(self: *WorldManager, scratch_allocator: std.mem.Allocator, scene: Scene, move_to_pos: usize) !void {
    try self.mSManager.MoveScene(scratch_allocator, scene, move_to_pos);
}

pub fn GetSceneGroup(self: *WorldManager, scratch_allocator: std.mem.Allocator, comptime query: GroupQuery) !std.ArrayList(Scene.Type) {
    return try self.mSManager.GetGroup(scratch_allocator, query);
}

pub fn GetSceneStackIDs(self: *WorldManager, scratch_allocator: std.mem.Allocator) !std.ArrayList(Scene.Type) {
    return try self.mSManager.GetSceneStackIDs(scratch_allocator);
}

pub fn RmSceneComp(self: *WorldManager, keep_allocator: std.mem.Allocator, scene_id: Scene.Type, component_ind: ESceneComponents) !void {
    _ = .{ self, keep_allocator, scene_id, component_ind };
    @panic("not implemented yet");
}

//===============================Entities==============================================
pub fn GetEntityGroup(self: *WorldManager, scratch_allocator: std.mem.Allocator, comptime query: GroupQuery) !std.ArrayList(Entity.Type) {
    return try self.mEManager.GetGroup(scratch_allocator, query);
}

/// How many entities in this world have `component_type`, without building a group.
pub fn NumEntitiesWith(self: *WorldManager, comptime component_type: type) usize {
    return self.mEManager.mECSManager.NumWithComponent(component_type);
}

//===============================Players==============================================
pub fn CreatePlayer(self: *WorldManager, engine_context: *EngineContext, config: Player.CreateConfig) !Player {
    return try self.mPManager.CreatePlayer(engine_context, config);
}

pub fn GetPlayerGroup(self: *WorldManager, scratch_allocator: std.mem.Allocator, comptime query: GroupQuery) !std.ArrayList(Player.Type) {
    return try self.mPManager.GetGroup(scratch_allocator, query);
}

//===============================Game Contexts==============================================
pub fn CreateGameContext(self: *WorldManager, engine_context: *EngineContext, config: GameContext.CreateConfig) !GameContext {
    return try self.mGCManager.CreateGameContext(engine_context, config);
}

pub fn GetGameContextGroup(self: *WorldManager, scratch_allocator: std.mem.Allocator, comptime query: GroupQuery) !std.ArrayList(GameContext.Type) {
    return try self.mGCManager.GetGroup(scratch_allocator, query);
}

//===============================UUIDs==============================================
//each manager owns the UUID -> ID map for its own object type, these just route to the right one

/// Returns the object with the given UUID, or null if no object of that type with that UUID is loaded
pub fn GetObjectByUUID(self: *WorldManager, comptime obj_t: type, uuid: u64) ?obj_t {
    const obj_id = self.GetManager(obj_t).GetWorldID(uuid) orelse return null;
    return .{ .mID = obj_id, .mManager = self };
}

/// Returns the manager that owns objects of type obj_t (Entity -> EManager, Scene -> SManager, ...)
pub fn GetManager(self: *WorldManager, comptime obj_t: type) *ManagerT(obj_t) {
    if (obj_t == Entity) {
        return &self.mEManager;
    } else if (obj_t == GameContext) {
        return &self.mGCManager;
    } else if (obj_t == Player) {
        return &self.mPManager;
    } else if (obj_t == Scene) {
        return &self.mSManager;
    } else {
        @compileError(std.fmt.comptimePrint("{s} is not an object type owned by the WorldManager", .{@typeName(obj_t)}));
    }
}

pub fn ManagerT(comptime obj_t: type) type {
    if (obj_t == Entity) {
        return EManager;
    } else if (obj_t == GameContext) {
        return GCManager;
    } else if (obj_t == Player) {
        return PManager;
    } else if (obj_t == Scene) {
        return SManager;
    } else {
        @compileError(std.fmt.comptimePrint("{s} is not an object type owned by the WorldManager", .{@typeName(obj_t)}));
    }
}
