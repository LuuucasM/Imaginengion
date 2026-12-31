//! This file exists as a location to group together all the functions that run
//! scripts rather than cluddering up other engine files like scene manager or something
//!
//! A script is a child object of the thing it belongs to: it carries a ScriptComponent
//! holding the asset handle and a tag component saying when it runs. That shape is the
//! same for entities, scenes, players and game contexts, so RunScript covers all four.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const WorldRandom = @import("../Core/WorldRandom.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const Systems = @import("../ECS/Systems.zig");
const SManager = @import("../ECSManagers/SManager.zig");

const Entity = @import("../ECSObjects/Entity.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const Player = @import("../ECSObjects/Player.zig");
const Scene = @import("../ECSObjects/Scene.zig");

const EComponents = @import("../ECSComponents/EComponents.zig");
const GCComponents = @import("../ECSComponents/GCComponents.zig");
const PComponents = @import("../ECSComponents/PComponents.zig");
const SComponents = @import("../ECSComponents/SComponents.zig");

const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const DataAsset = @import("../ECSComponents/AComponents.zig").DataAsset;
const DataComponent = @import("../ECSComponents/Shared/DataComponent.zig");
const ChildComponent = @import("../ECS/Components.zig").ChildComponent;
const EntitySceneComponent = EComponents.EntitySceneComponent;
const StackPosComponent = SComponents.StackPosComponent;
const OnCollisionBeginScript = EComponents.OnCollisionBeginScript;
const OnCollisionEndScript = EComponents.OnCollisionEndScript;
const OnPreSolveScript = EComponents.OnPreSolveScript;
const OnPointerEventScript = EComponents.OnPointerEventScript;
const OnUIEventScript = EComponents.OnUIEventScript;
const UntypedScriptTag = @import("../ECSComponents/Shared/ScriptTags.zig").UntypedScriptTag;
const GameEventScript = @import("../ECSComponents/Shared/ScriptTags.zig").GameEventScript;
const TimerLinkScript = @import("../ECSComponents/Shared/ScriptTags.zig").TimerLinkScript;
const ActionLinkScript = @import("../ECSComponents/Shared/ScriptTags.zig").ActionLinkScript;
const OnSpawnScript = EComponents.OnSpawnScript;
const OnSceneStartScript = SComponents.OnSceneStartScript;
const OnAlwaysTickScript = EComponents.OnAlwaysTickScript;
const SpawnedScript = EComponents.SpawnedScript;
const PortRef = @import("../Inputs/ActionInput.zig").PortRef;
const TimerSystem = @import("../Core/TimerSystem.zig");
const CodeTimer = @import("../ECSObjects/CodeTimer.zig");
const CodeTimerComponent = @import("../ECSComponents/CTComponents.zig").CodeTimerComponent;
const GameEvents = @import("GameEvents.zig");
const GamePhase = GameEvents.GamePhase;
const EntityPointerEvent = @import("../Events/PointerEventData.zig").EntityEvent;
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;

const CollisionInfo = @import("../Physics/Collisions.zig").CollisionInfo;
const CollisionBeginEvent = @import("../Events/PhysicsEventData.zig").CollisionBeginEvent;
const CollisionEndEvent = @import("../Events/PhysicsEventData.zig").CollisionEndEvent;
const PreSolveEvent = @import("../Events/PhysicsEventData.zig").PreSolveEvent;
const PhysicsEventData = @import("../Events/PhysicsEventData.zig");
const PhysicsEvent = PhysicsEventData.EventT;
const EventResult = @import("../Events/EventManager.zig").EventResult;
const PreSolveInfo = @import("../Physics/Collisions.zig").PreSolveInfo;

const Assets = @import("../ECSComponents/AComponents.zig");
const ScriptAsset = Assets.ScriptAsset;
const ScriptABI = @import("ScriptABI.zig");
const ScriptValues = @import("ScriptValues.zig");
pub const ScriptResult = ScriptABI.ScriptResult;
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");

const Tracy = @import("../Core/Tracy.zig");

/// Runs every script of the given tag type belonging to objects of ObjectType, in scene stack order, and stops early
/// if a script says it handled what it ran for. Handled if one did
pub fn RunScript(
    comptime ObjectType: type,
    comptime script_type: type,
    comptime world_type: EngineContext.WorldType,
    engine_context: *EngineContext,
    args: anytype,
) !ScriptResult {
    return RunScriptsFrom(ObjectType, script_type, WorldOf(world_type, engine_context), @tagName(world_type), engine_context, null, args);
}

/// RunScript for a world given directly rather than by its type, for something that is handed the world it is
/// about (a physics step on that world)
pub fn RunScriptInWorld(
    comptime ObjectType: type,
    comptime script_type: type,
    world_manager: *WorldManager,
    engine_context: *EngineContext,
    args: anytype,
) !ScriptResult {
    return RunScriptsFrom(ObjectType, script_type, world_manager, "World", engine_context, null, args);
}

fn WorldOf(comptime world_type: EngineContext.WorldType, engine_context: *EngineContext) *WorldManager {
    return switch (world_type) {
        .Game => &engine_context.mGameWorld,
        .Editor => &engine_context.mEditorWorld,
        .Simulate => &engine_context.mSimulateWorld,
    };
}

/// RunScript for only the scenes above `stack_pos` in the scene stack: their turns come before that scene's. For an
/// event something in that scene takes at its own turn (a key a focused text field is typed with), so the scenes
/// under it never hear it. Handled if a script above dealt with the event, so it never reaches that scene
pub fn RunScriptAbove(
    comptime ObjectType: type,
    comptime script_type: type,
    comptime world_type: EngineContext.WorldType,
    engine_context: *EngineContext,
    stack_pos: usize,
    args: anytype,
) !ScriptResult {
    comptime std.debug.assert(ObjectType == Entity or ObjectType == Scene);
    return RunScriptsFrom(ObjectType, script_type, WorldOf(world_type, engine_context), @tagName(world_type), engine_context, stack_pos, args);
}

/// `above`: only scripts whose owner sits higher in the scene stack than this, null for all of them.
/// `world_name` is only for the profiler zone's name
fn RunScriptsFrom(
    comptime ObjectType: type,
    comptime script_type: type,
    world_manager: *WorldManager,
    comptime world_name: []const u8,
    engine_context: *EngineContext,
    above: ?usize,
    args: anytype,
) !ScriptResult {
    _ValidateScriptType(ObjectType, script_type);
    if (comptime !ScriptAsset.HookIsUsed(ObjectType, script_type.Hook)) return .Continue;
    const S = ScriptLoop(ObjectType, script_type, world_name, @TypeOf(args));
    return engine_context.mSystems.RunSystem(S, engine_context, .{ world_manager, above, args });
}

/// Every script loop is a system (ECS/Systems.zig). It holds a list of script ids, or walks an object's script children,
/// while the scripts it runs can delete things, and the scripts' hooks run inside it (ScriptExport.RunHook): what they
/// add, remove or delete, the running script's own object among them, waits until the loop is done
fn ScriptLoop(comptime ObjectType: type, comptime script_type: type, comptime world_name: []const u8, comptime Args: type) type {
    return struct {
        pub const Name = std.fmt.comptimePrint("ScriptsProcessor::RunScript({s}, {s}, {s})", .{ Tracy.ShortTypeName(ObjectType), Tracy.ShortTypeName(script_type), world_name });

        pub fn Run(engine_context: *EngineContext, world_manager: *WorldManager, above: ?usize, args: Args) !ScriptResult {
            const scratch_allocator = world_manager.Scratch();
            const manager = world_manager.GetManager(ObjectType);

            const script_ids = try manager.GetGroup(scratch_allocator, GroupQuery{ .Component = script_type });
            SortByOwnerStackPos(ObjectType, world_manager, script_ids.items);

            if (comptime IsBatched(script_type)) {
                var hooks: std.ArrayList(Batched) = .empty;
                for (script_ids.items) |script_id| {
                    if (!manager.mECSManager.IsActiveEntity(script_id)) continue;
                    if (above) |stack_pos| {
                        if (OwnerStackPos(ObjectType, world_manager, OwnerOf(ObjectType, world_manager, script_id)) <= stack_pos) break;
                    }
                    const script_component = manager.GetComponent(ScriptComponent, script_id) orelse continue;
                    const prepared = Prepare(ObjectType, script_type, script_id, script_component) orelse continue;
                    try hooks.append(scratch_allocator, .{
                        .mPrepared = prepared,
                        .mOwner = .{ .mID = OwnerOf(ObjectType, world_manager, script_id), .mManager = world_manager },
                    });
                }
                //the hooks' own random numbers come from it: here, not by whichever asks first
                if (hooks.items.len > 0) world_manager.StartRandom(engine_context);
                //every hook a task of one group on the AriaIo: queued here, run as a batch of transactions by await
                const aria = engine_context.AriaIo();
                var group: std.Io.Group = .init;
                for (hooks.items) |*hook| group.async(aria, RunBatched, .{ engine_context, hook, args });
                try group.await(aria);
                return .Continue;
            }

            for (script_ids.items) |script_id| {
                if (!manager.mECSManager.IsActiveEntity(script_id)) continue;
                //sorted from the top of the stack down, so the rest are no higher
                if (above) |stack_pos| {
                    if (OwnerStackPos(ObjectType, world_manager, OwnerOf(ObjectType, world_manager, script_id)) <= stack_pos) break;
                }

                const script_component = manager.GetComponent(ScriptComponent, script_id) orelse continue;
                const owner = ObjectType{ .mID = OwnerOf(ObjectType, world_manager, script_id), .mManager = world_manager };
                if (RunHook(ObjectType, script_type, engine_context, script_id, script_component, &owner, args) == .Handled) return .Handled;
            }

            return .Continue;
        }

        /// One hook of the batch, found before it runs
        const Batched = struct {
            mPrepared: Prepared,
            mOwner: ObjectType,
        };

        // one hook of the batch: a task hands nothing back, so one that failed says so (Transactions.MarkFailed)
        fn RunBatched(engine_context: *EngineContext, hook: *const Batched, args: Args) void {
            //the same ones if it is run again
            var random = OwnRandom(hook.mOwner.GetWorld(), hook.mPrepared.mScriptComponent, .Hook, @intFromEnum(script_type.Hook));
            random.mKeepAllocator = null;
            const result = WithRandom(engine_context, random, RunPreparedCall(ObjectType, script_type, Args), .{ engine_context, hook.mPrepared, &hook.mOwner, args });
            if (!KeepsChanges(result)) engine_context.mTransactions.MarkFailed();
        }
    };
}

/// Whether a script loop runs its hooks as one batch (a group on EngineContext.AriaIo): the hooks every object runs once a frame or a
/// step, in no order anything relies on. The rest (keys, pointer, UI, collisions, game events, starts) run one after
/// another, since they rely on .Handled stopping the line and on order. In a batch .Handled stops nothing
fn IsBatched(comptime script_type: type) bool {
    return switch (script_type.Hook) {
        .OnGameTick, .OnLateGameTick, .OnAlwaysTick => true,
        else => false,
    };
}

/// A loop over one object's own script children of one type, until one hands back .Handled: what it reads is their
/// ScriptComponents, in that object's ECS
fn OwnScriptsLoop(comptime ObjectType: type, comptime script_type: type, comptime Args: type) type {
    return struct {
        pub const Name = std.fmt.comptimePrint("ScriptsProcessor::RunOwnScripts({s}, {s})", .{ Tracy.ShortTypeName(ObjectType), Tracy.ShortTypeName(script_type) });

        pub fn Run(engine_context: *EngineContext, owner: ObjectType, args: Args) ScriptResult {
            var script_iter = owner.GetIterator(.Script);
            while (script_iter.next()) |script| {
                if (!script.HasComponent(script_type)) continue;

                const script_component = script.GetComponent(ScriptComponent) orelse continue;
                if (RunHook(ObjectType, script_type, engine_context, script.mID, script_component, &owner, args) == .Handled) return .Handled;
            }
            return .Continue;
        }
    };
}

/// Runs the hook `script_type` stands for (its Hook) of script child `script_id`, whose ScriptComponent is
/// `script_component`, on `owner`. A script with nothing to run is skipped (.Continue): one that never loaded, one that is stopped (a file
/// it imports changed and it doesn't build), or one edited since it was tagged into one without the hook or for another
/// object type (retagged by SyncScripts)
fn RunHook(comptime ObjectType: type, comptime script_type: type, engine_context: *EngineContext, script_id: ObjectType.Type, script_component: *const ScriptComponent, owner: *const ObjectType, args: anytype) ScriptResult {
    const prepared = Prepare(ObjectType, script_type, script_id, script_component) orelse return .Continue;
    const random = OwnRandom(owner.GetWorld(), script_component, .Hook, @intFromEnum(script_type.Hook));
    return RunFunction(engine_context, random, RunPreparedCall(ObjectType, script_type, @TypeOf(args)), .{ engine_context, prepared, owner, args });
}

/// RunPrepared as a function of its own for these types, to hand to WithRandom
fn RunPreparedCall(comptime ObjectType: type, comptime script_type: type, comptime Args: type) fn (*EngineContext, Prepared, *const ObjectType, Args) ScriptResult {
    return struct {
        fn Run(engine_context: *EngineContext, prepared: Prepared, owner: *const ObjectType, args: Args) ScriptResult {
            return RunPrepared(ObjectType, script_type, engine_context, prepared, owner, args);
        }
    }.Run;
}

/// The random numbers for running one function of a script (WorldRandom.OfFunction), `id` saying which of its `kind`
fn OwnRandom(world: *WorldManager, script_component: *const ScriptComponent, kind: WorldRandom.ScriptFunction.Kind, id: u64) WorldRandom.OfFunction {
    return .{
        .mWorld = &world.mRandom,
        .mFunction = .{ .mScript = script_component.OwnNumber(), .mKind = kind, .mID = id },
        .mKeepAllocator = world.Keep(),
    };
}

/// Runs `func`, which runs a script's function, in a transaction of its own and with random numbers of its own. Every way
/// a script's function is run by the engine one at a time goes through here
fn RunFunction(engine_context: *EngineContext, random: WorldRandom.OfFunction, comptime func: anytype, args: anytype) ScriptResult {
    const Call = struct {
        fn Run(context: *EngineContext, call_random: WorldRandom.OfFunction, call_args: @TypeOf(args)) ScriptResult {
            return WithRandom(context, call_random, func, call_args);
        }
    };
    return engine_context.mTransactions.RunTransaction(engine_context, Call.Run, .{ engine_context, random, args }, KeepsChanges);
}

/// Calls `func` with `random` as what it draws from. The open transaction can be another function's this one is run by (an
/// event sent right away), whose numbers go on after
fn WithRandom(engine_context: *EngineContext, random: WorldRandom.OfFunction, comptime func: anytype, args: anytype) ScriptResult {
    const transaction = engine_context.mTransactions.OpenTransaction().?;
    const outer = transaction.mOwnRandom;
    defer transaction.mOwnRandom = outer;
    transaction.mOwnRandom = random;
    return @call(.auto, func, args);
}

/// What a script child needs to run one of its hooks, found before it runs (Prepare)
const Prepared = struct {
    /// The script child, in the ECS of its owner's type
    mScript: u32,
    mAsset: *const ScriptAsset,
    mInstance: *anyopaque,
    mScriptComponent: *const ScriptComponent,
};

/// What a script child runs `script_type`'s hook with, null for one with nothing to run (see RunHook)
fn Prepare(comptime ObjectType: type, comptime script_type: type, script_id: ObjectType.Type, script_component: *const ScriptComponent) ?Prepared {
    const id = script_component.mInstance orelse return null;
    const script_asset = ScriptValues.AssetOf(script_component) orelse return null;
    if (script_asset.mStopped) return null;
    if (script_asset.GetOwner() != ScriptABI.OwnerKind.Of(ObjectType) or !script_asset.HasHook(script_type.Hook)) return null;
    const instance = script_asset.GetInstance(id) orelse return null;
    return .{ .mScript = script_id, .mAsset = script_asset, .mInstance = instance, .mScriptComponent = script_component };
}

/// Runs a prepared hook, inside the transaction it is to run in
fn RunPrepared(comptime ObjectType: type, comptime script_type: type, engine_context: *EngineContext, prepared: Prepared, owner: *const ObjectType, args: anytype) ScriptResult {
    //one zone per script, renamed to the script's file so a slow script shows up by name
    const script_zone = Tracy.ZoneInit("ScriptsProcessor::Script", @src());
    defer script_zone.Deinit();
    if (Tracy.enable_tracy) script_zone.Name(prepared.mScriptComponent.mScriptAssetHandle.GetFileMetaData().mRelPath.items);

    if (!KeepForDiscard(engine_context, ObjectType{ .mID = prepared.mScript, .mManager = owner.mManager }, .{ .mInfo = prepared.mAsset.GetInfo(), .mData = prepared.mInstance }, args)) return .Error;
    return prepared.mAsset.RunHook(ObjectType, script_type.Hook, .{ engine_context, owner, prepared.mInstance } ++ args);
}

/// Has what a hook of script child `script` can change outside the ECSs put back if its transaction is dropped: its variables, and
/// what each pointer it is handed to change points at (OnPreSolve's PreSolveInfo). False, logged, when there was no
/// room to keep them, and then the hook mustn't run
fn KeepForDiscard(engine_context: *EngineContext, script: anytype, instance: ScriptValues.Instance, args: anytype) bool {
    const transaction = engine_context.mTransactions.OpenTransaction() orelse return true;
    ScriptValues.KeepForDiscard(transaction, script, instance) catch |err| {
        std.log.err("A hook was skipped: its script's variables couldn't be kept to put back if it failed: {s}", .{@errorName(err)});
        return false;
    };
    inline for (args) |arg| {
        const info = @typeInfo(@TypeOf(arg));
        if (comptime info == .pointer and info.pointer.size == .one and !info.pointer.attrs.@"const") {
            const Saved = SavedArg(info.pointer.child);
            transaction.OnDiscard(Saved{ .mTarget = arg, .mValue = arg.* }, Saved.PutBack) catch |err| {
                std.log.err("A hook was skipped: what it was handed couldn't be kept to put back if it failed: {s}", .{@errorName(err)});
                return false;
            };
        }
    }
    return true;
}

/// What a pointer handed to a hook pointed at before it ran (KeepForDiscard)
fn SavedArg(comptime T: type) type {
    return struct {
        mTarget: *T,
        mValue: T,

        fn PutBack(_: *EngineContext, self: *@This()) void {
            self.mTarget.* = self.mValue;
        }
    };
}

/// Whether what a hook or handler changed stays (see Transactions.RunTransaction): not when it couldn't do what it was for
/// (.Failed) or hit an error (.Error), when it goes as if the hook never ran
fn KeepsChanges(result: ScriptResult) bool {
    return switch (result) {
        .Handled, .Continue => true,
        .Failed, .Error => false,
    };
}

/// Runs the OnCollisionBegin scripts of the entities in a collision that has just begun, each one that collides with the
/// other (Contact.mOriginCares): a pipe colliding with nothing isn't told a bird hit it. Meant for
/// after the physics step and never during it: a script is free to move or delete things, which the
/// step's contact lists could not survive.
pub fn RunCollisionBeginScripts(engine_context: *EngineContext, event: CollisionBeginEvent) !void {
    //each side is told about the contact as it sees it, so the normal always points at the other one
    if (event.mOriginCares) try RunCollisionScripts(OnCollisionBeginScript, engine_context, event.mOrigin, event.mTarget, &CollisionInfo{
        .mNormal = event.mNormal,
        .mIsTrigger = event.mIsTrigger,
        .mSelfCollider = event.mOriginCollider,
        .mOtherCollider = event.mTargetCollider,
    });
    if (event.mTargetCares) try RunCollisionScripts(OnCollisionBeginScript, engine_context, event.mTarget, event.mOrigin, &CollisionInfo{
        .mNormal = event.mNormal.Neg(),
        .mIsTrigger = event.mIsTrigger,
        .mSelfCollider = event.mTargetCollider,
        .mOtherCollider = event.mOriginCollider,
    });
}

/// Runs the OnCollisionEnd scripts of the entities in a collision that has just ended, each one that collides with the
/// other, after the physics step, the same as RunCollisionBeginScripts. A collision also ends when one side is deleted, so a side that is gone is
/// skipped and the other is still told: its script checks other.IsActive() before reading anything off it
pub fn RunCollisionEndScripts(engine_context: *EngineContext, event: CollisionEndEvent) !void {
    //apart, or one side gone, so there is no direction between them
    const no_normal = std.mem.zeroes(@FieldType(CollisionInfo, "mNormal"));
    if (event.mOriginCares and event.mOrigin.IsActive()) {
        try RunCollisionScripts(OnCollisionEndScript, engine_context, event.mOrigin, event.mTarget, &CollisionInfo{
            .mNormal = no_normal,
            .mIsTrigger = event.mIsTrigger,
            .mSelfCollider = event.mOriginCollider,
            .mOtherCollider = event.mTargetCollider,
        });
    }
    if (event.mTargetCares and event.mTarget.IsActive()) {
        try RunCollisionScripts(OnCollisionEndScript, engine_context, event.mTarget, event.mOrigin, &CollisionInfo{
            .mNormal = no_normal,
            .mIsTrigger = event.mIsTrigger,
            .mSelfCollider = event.mTargetCollider,
            .mOtherCollider = event.mOriginCollider,
        });
    }
}

/// Runs the OnPreSolve scripts of both main objects in a solid contact the solver is about to act on, and writes
/// whether it should back into the event. From the middle of the physics step, see PreSolveEvent. The contact stays
/// enabled only if both sides leave it so, and once one side has switched it off the other's scripts are not asked
pub fn RunPreSolveScripts(engine_context: *EngineContext, event: PreSolveEvent) !void {
    var origin_info: PreSolveInfo = .{
        .mNormal = event.mNormal,
        .mSeparation = event.mSeparation,
        .mSelfCollider = event.mOriginCollider,
        .mOtherCollider = event.mTargetCollider,
    };
    try RunCollisionScripts(OnPreSolveScript, engine_context, event.mOrigin, event.mTarget, &origin_info);
    if (!origin_info.mEnabled) {
        event.mEnabled.* = false;
        return;
    }

    var target_info: PreSolveInfo = .{
        .mNormal = event.mNormal.Neg(),
        .mSeparation = event.mSeparation,
        .mSelfCollider = event.mTargetCollider,
        .mOtherCollider = event.mOriginCollider,
    };
    try RunCollisionScripts(OnPreSolveScript, engine_context, event.mTarget, event.mOrigin, &target_info);
    event.mEnabled.* = target_info.mEnabled;
}

/// What a physics step had to report, see PhysicsEventData: the callback a program processes a world's PostPhysics
/// category with. No else, so a new physics event has to be given an arm here
pub fn OnPhysicsEvent(_: *anyopaque, engine_context: *EngineContext, event: *const PhysicsEvent) anyerror!EventResult {
    switch (event.*) {
        .Default => {},
        //dispatched synchronously, never queued, see the programs' OnEvent
        .PreSolve => {},
        .CollisionBegin => |e| try RunCollisionBeginScripts(engine_context, e),
        .CollisionEnd => |e| try RunCollisionEndScripts(engine_context, e),
    }
    return .Continue;
}

/// Runs owner's own collision scripts of one type. Nothing is checked for them first: every one is
/// handed the collision, and it is the script that looks at what it hit. Unlike RunScript this starts
/// from the one object and walks its script children, since a collision is about two entities and
/// not every entity in the world. A script that returns false stops the ones after it.
/// info is a pointer to the script type's info (CollisionInfo, PreSolveInfo), so a script can write back into it
fn RunCollisionScripts(comptime script_type: type, engine_context: *EngineContext, owner: Entity, other: Entity, info: anytype) !void {
    _ValidateScriptType(Entity, script_type);
    if (comptime !ScriptAsset.HookIsUsed(Entity, script_type.Hook)) return;
    if (!owner.IsActive()) return;

    const args = .{ &other, info };
    const S = OwnScriptsLoop(Entity, script_type, @TypeOf(args));
    _ = try engine_context.mSystems.RunSystem(S, engine_context, .{ owner, args });
}

/// Hands the pointer's and the UI's events to the event scripts of the entities they are sent to (OnPointerEventScript,
/// OnUIEventScript), one batch at a time, the way the batch is processed. Only the scripts of the entity an event is
/// sent to run, and they are handed the event without who it is for: they are its scripts, so it is always for them.
/// One thing that happened (a click, a drop, a text input getting the keyboard) is sent as one event to each entity in
/// a chain, the one it happened to first and then each one it is inside, next to each other in the batch. A script
/// that hands back .Handled for one of them keeps it from the rest of that chain. Enter and exit are each entity's
/// own, so nothing stops them
pub const EventScripts = struct {
    /// The last thing a script handled in this batch: the chain's later events for it are skipped
    mHandled: ?Moment = null,

    /// One thing that happened, as the events of its chain all describe it
    pub const Moment = struct {
        Kind: u16,
        Target: Entity,
        /// tells two clicks of different buttons on the same thing apart
        Button: u8 = 0,

        fn Same(a: Moment, b: Moment) bool {
            return a.Kind == b.Kind and a.Button == b.Button and a.Target.mID == b.Target.mID and a.Target.mManager == b.Target.mManager;
        }
    };

    /// Starts a new batch: nothing handled in it yet
    pub fn Reset(self: *EventScripts) void {
        self.mHandled = null;
    }

    pub fn OnPointerEvent(self: *EventScripts, engine_context: *EngineContext, event: EntityPointerEvent) !void {

        const zone = Tracy.ZoneInit("EventScripts::OnPointerEvent", @src());

        defer zone.Deinit();
        try self.Run(OnPointerEventScript, engine_context, event);
    }

    pub fn OnUIEvent(self: *EventScripts, engine_context: *EngineContext, event: EntityUIEvent) !void {

        const zone = Tracy.ZoneInit("EventScripts::OnUIEvent", @src());

        defer zone.Deinit();
        try self.Run(OnUIEventScript, engine_context, event);
    }

    fn Run(self: *EventScripts, comptime script_type: type, engine_context: *EngineContext, event: anytype) !void {
        if (!self.ShouldRun(event)) return;
        const result = try RunOwnScripts(Entity, script_type, engine_context, event.mEntity, .{&event.mEvent});
        self.After(event, result);
    }

    /// Whether `event` still goes to its entity's scripts: it is sent to one that is still there, and no script before
    /// it in its chain has handled what it is about
    pub fn ShouldRun(self: *const EventScripts, event: anytype) bool {
        if (!event.mEntity.IsActive()) return false;
        const moment = MomentOf(event) orelse return true;
        const handled = self.mHandled orelse return true;
        return !moment.Same(handled);
    }

    /// What `event`'s scripts handed back: once one handled it, the rest of its chain is skipped
    pub fn After(self: *EventScripts, event: anytype, result: ScriptResult) void {
        if (result != .Handled) return;
        if (MomentOf(event)) |moment| self.mHandled = moment;
    }

    /// The thing that happened that an event is one of a chain's events for, null for an event that is only its
    /// entity's own (an enter, an exit)
    pub fn MomentOf(event: anytype) ?Moment {
        return switch (event.mEvent) {
            inline else => |e| blk: {
                const E = @TypeOf(e);
                if (!@hasField(E, "mTarget")) {
                    //a drop goes to the one target alone, it has no chain to stop
                    break :blk null;
                }
                break :blk Moment{
                    .Kind = @intFromEnum(std.meta.activeTag(event.mEvent)),
                    .Target = e.mTarget,
                    .Button = if (@hasField(E, "mButton")) @intFromEnum(e.mButton) else 0,
                };
            },
        };
    }
};

/// Runs the start scripts of a scene that has just loaded and of every scene under it, which came with it, in the order a
/// game starting runs them all in (RunScript): top of the scene stack first, until one hands back .Handled
pub fn RunSceneStarts(engine_context: *EngineContext, scene: Scene) !ScriptResult {
    if (comptime !ScriptAsset.HookIsUsed(Scene, OnSceneStartScript.Hook)) return .Continue;
    return engine_context.mSystems.RunSystem(SceneStartsLoop, engine_context, .{scene});
}

const SceneStartsLoop = struct {
    pub const Name = "ScriptsProcessor::RunSceneStarts";

    pub fn Run(engine_context: *EngineContext, scene: Scene) !ScriptResult {
        const world_manager = scene.GetWorld();
        const manager = world_manager.GetManager(Scene);
        const script_ids = try manager.GetGroup(world_manager.Scratch(), GroupQuery{ .Component = OnSceneStartScript });
        SortByOwnerStackPos(Scene, world_manager, script_ids.items);

        for (script_ids.items) |script_id| {
            if (!manager.mECSManager.IsActiveEntity(script_id)) continue;
            const owner = world_manager.GetScene(OwnerOf(Scene, world_manager, script_id));
            if (!owner.IsInside(scene)) continue;
            const script_component = manager.GetComponent(ScriptComponent, script_id) orelse continue;
            if (RunHook(Scene, OnSceneStartScript, engine_context, script_id, script_component, &owner, .{}) == .Handled) return .Handled;
        }
        return .Continue;
    }
};

/// Runs `owner`'s own scripts of one type, in order, until one hands back .Handled. Unlike RunScript only the one
/// object's
pub fn RunOwnScripts(comptime ObjectType: type, comptime script_type: type, engine_context: *EngineContext, owner: ObjectType, args: anytype) !ScriptResult {
    _ValidateScriptType(ObjectType, script_type);
    if (comptime !ScriptAsset.HookIsUsed(ObjectType, script_type.Hook)) return .Continue;
    const S = OwnScriptsLoop(ObjectType, script_type, @TypeOf(args));
    return engine_context.mSystems.RunSystem(S, engine_context, .{ owner, args });
}

/// Hands the game events sent in `world` for `phase` (WorldManager.Emit) to every script in it with a handler for them,
/// in the order they were sent. For each event: the game context's scripts first, then the players', the scenes' and
/// the entities', top of the scene stack first, and a handler handing back .Handled keeps it from the rest. An event sent
/// for the same phase while this runs is handled in this same pass. The phase's queue is empty after
pub fn ProcessGameEvents(engine_context: *EngineContext, world: *WorldManager, comptime phase: GamePhase) !void {
    const zone = Tracy.ZoneInit("ScriptsProcessor::ProcessGameEvents(" ++ @tagName(phase) ++ ")", @src());
    defer zone.Deinit();

    const queue = world.mGameEventManager.GetQueue(phase);
    defer world.mGameEventManager.Clear(phase);
    const scratch_allocator = world.Scratch();

    //built when the first event comes, so a phase with none costs nothing, and again only when the scripts that hear
    //events or their order may have changed (WorldManager.mEventHandlersVersion). Not for every event: most handlers
    //change values, not which scripts there are
    var handlers: ?HandlerList = null;
    var index: usize = 0;
    //by index: a handler can send more, which go on the end and can move the queue
    while (index < queue.mEntries.items.len) : (index += 1) {
        const entry = queue.mEntries.items[index];
        if (handlers == null or handlers.?.mVersion != world.mEventHandlersVersion) handlers = try HandlerList.Build(scratch_allocator, world);
        const scripts = try handlers.?.For(scratch_allocator, entry.mId);
        //the handlers are handed a copy, aligned for any event, which a handler sending an event can't move
        const copy = try scratch_allocator.alignedAlloc(u8, .@"16", @max(entry.mSize, 1));
        @memcpy(copy[0..entry.mSize], queue.BytesOf(index));
        _ = try engine_context.mSystems.RunSystem(EventHandlersLoop, engine_context, .{ world, scripts, entry.mId, @as(*const anyopaque, copy.ptr) });
    }
    zone.Value(index);
}

/// Runs every handler in `world` for the game event with id `id`, whose bytes are at `event`, until one hands back
/// .Handled. What WorldManager.Dispatch does for an event sent right away
pub fn RunEventHandlers(engine_context: *EngineContext, world: *WorldManager, id: u64, event: *const anyopaque) !ScriptResult {
    return engine_context.mSystems.RunSystem(EventHandlersLoop, engine_context, .{ world, @as(?HandlerList.Lists, null), id, event });
}

/// Every script in a world with game event handlers, in the order they hear an event: the game context's first, then the
/// players', the scenes' and the entities', each top of the scene stack first the way RunScript orders them. Built once
/// for a pass of ProcessGameEvents and used for each of its events, for as long as WorldManager.mEventHandlersVersion
/// stays where it was. Holds ids, not pointers: a script deleted since is skipped as gone, and its component, script
/// and variables are looked up as it runs
const HandlerList = struct {
    /// WorldManager.mEventHandlersVersion when it was built
    mVersion: u64,
    mWorld: *WorldManager,
    mAll: Lists,
    /// for each event id seen since it was built: only the scripts with a handler for it
    mByEvent: std.AutoHashMapUnmanaged(u64, Lists) = .empty,

    const OBJECT_TYPES = .{ GameContext, Player, Scene, Entity };
    /// one list per object type, in OBJECT_TYPES' order
    const Lists = struct { []const Script(GameContext), []const Script(Player), []const Script(Scene), []const Script(Entity) };

    fn Script(comptime ObjectType: type) type {
        return struct {
            mScript: ObjectType.Type,
            mOwner: ObjectType.Type,
            /// where its owner sits in the scene stack, what the list is ordered by
            mStackPos: usize,

            fn Higher(_: void, a: @This(), b: @This()) bool {
                return a.mStackPos > b.mStackPos;
            }
        };
    }

    fn Build(allocator: std.mem.Allocator, world: *WorldManager) !HandlerList {
        const zone = Tracy.ZoneInit("ScriptsProcessor::BuildHandlerList", @src());
        defer zone.Deinit();
        var all: Lists = undefined;
        inline for (OBJECT_TYPES, 0..) |ObjectType, i| all[i] = try Ordered(ObjectType, allocator, world);
        return .{ .mVersion = world.mEventHandlersVersion, .mWorld = world, .mAll = all };
    }

    /// The scripts of one object type with GameEventScript, top of the stack first, scripts on the same level by
    /// id, as the ECS hands them back. Each owner's place is looked up once, then sorted
    fn Ordered(comptime ObjectType: type, allocator: std.mem.Allocator, world: *WorldManager) ![]const Script(ObjectType) {
        const script_ids = try world.GetManager(ObjectType).GetGroup(allocator, GroupQuery{ .Component = GameEventScript });
        const scripts = try allocator.alloc(Script(ObjectType), script_ids.items.len);
        for (script_ids.items, scripts) |script_id, *script| {
            const owner = OwnerOf(ObjectType, world, script_id);
            script.* = .{ .mScript = script_id, .mOwner = owner, .mStackPos = OwnerStackPos(ObjectType, world, owner) };
        }
        //stable, so a level keeps the ECS's order. Game contexts and players have no place in the stack
        if (ObjectType == Scene or ObjectType == Entity) std.sort.block(Script(ObjectType), scripts, {}, Script(ObjectType).Higher);
        return scripts;
    }

    /// The scripts with a handler for the event with id `id`, worked out the first time it comes
    fn For(self: *HandlerList, allocator: std.mem.Allocator, id: u64) !Lists {
        const entry = try self.mByEvent.getOrPut(allocator, id);
        if (!entry.found_existing) {
            inline for (OBJECT_TYPES, 0..) |ObjectType, i| entry.value_ptr[i] = try HandlersOf(ObjectType, allocator, self.mWorld, self.mAll[i], id);
        }
        return entry.value_ptr.*;
    }

    /// Leaves out the scripts whose script has no handler for `id`. Only those: whether one can run (loaded, not
    /// stopped, its variables there) is checked as it runs (RunHandler). What handlers a script has changes only when it
    /// is built again, at the start of a frame (SyncScripts)
    fn HandlersOf(comptime ObjectType: type, allocator: std.mem.Allocator, world: *WorldManager, all: []const Script(ObjectType), id: u64) ![]const Script(ObjectType) {
        const manager = world.GetManager(ObjectType);
        var kept: std.ArrayList(Script(ObjectType)) = .empty;
        for (all) |script| {
            if (!manager.mECSManager.IsActiveEntity(script.mScript)) continue;
            const script_component = manager.GetComponent(ScriptComponent, script.mScript) orelse continue;
            if (ScriptValues.AssetOf(script_component)) |script_asset| {
                if (script_asset.GetInfo().HandlerFor(id) == null) continue;
            }
            try kept.append(allocator, script);
        }
        return kept.items;
    }
};

/// The loop over the scripts in a world with game event handlers, the game context's first (see HandlerList): the ones
/// with a handler for this event when ProcessGameEvents has the list already, or every one there is, found now, for an
/// event sent right away
const EventHandlersLoop = struct {
    pub const Name = "ScriptsProcessor::RunEventHandlers";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager, known: ?HandlerList.Lists, id: u64, event: *const anyopaque) !ScriptResult {
        const scripts = known orelse (try HandlerList.Build(world.Scratch(), world)).mAll;
        inline for (HandlerList.OBJECT_TYPES, 0..) |ObjectType, i| {
            const manager = world.GetManager(ObjectType);
            for (scripts[i]) |script| {
                if (!manager.mECSManager.IsActiveEntity(script.mScript)) continue;
                const script_component = manager.GetComponent(ScriptComponent, script.mScript) orelse continue;
                const owner = ObjectType{ .mID = script.mOwner, .mManager = world };
                if (RunHandler(ObjectType, engine_context, script.mScript, script_component, &owner, id, event) == .Handled) return .Handled;
            }
        }
        return .Continue;
    }
};

/// Runs one script child's handler for the game event with id `id`, if it has one and can run (see RunHook)
fn RunHandler(comptime ObjectType: type, engine_context: *EngineContext, script_id: ObjectType.Type, script_component: *const ScriptComponent, owner: *const ObjectType, id: u64, event: *const anyopaque) ScriptResult {
    const instance_id = script_component.mInstance orelse return .Continue;
    const script_asset = ScriptValues.AssetOf(script_component) orelse return .Continue;
    if (script_asset.mStopped or script_asset.GetOwner() != ScriptABI.OwnerKind.Of(ObjectType)) return .Continue;
    const handler = script_asset.GetInfo().HandlerFor(id) orelse return .Continue;
    const instance = script_asset.GetInstance(instance_id) orelse return .Continue;

    const script_zone = Tracy.ZoneInit("ScriptsProcessor::EventHandler", @src());
    defer script_zone.Deinit();
    if (Tracy.enable_tracy) script_zone.Name(script_component.mScriptAssetHandle.GetFileMetaData().mRelPath.items);

    const Call = struct {
        fn Run(context: *EngineContext, script: ObjectType, asset: *const ScriptAsset, handler_ptr: *const ScriptABI.EventHandler, handler_owner: *const ObjectType, handler_instance: *anyopaque, handler_event: *const anyopaque) ScriptResult {
            if (!KeepForDiscard(context, script, .{ .mInfo = asset.GetInfo(), .mData = handler_instance }, .{})) return .Error;
            return ScriptAsset.RunHandler(ObjectType, handler_ptr, context, handler_owner, handler_instance, handler_event);
        }
    };
    return RunFunction(engine_context, OwnRandom(owner.GetWorld(), script_component, .EventHandler, id), Call.Run, .{ engine_context, ObjectType{ .mID = script_id, .mManager = owner.mManager }, script_asset, handler, owner, instance, event });
}

/// Runs the function of every timer link in `world` whose timer ended this pass (`ended`, from TimerSystem): a script
/// listening to a timer has its function run each time it ends (Scripts/TimerLink.zig). Which timer a link points at is
/// read from it now, so one set this pass counts. Game contexts' scripts first, then players', scenes' and entities', top
/// of the scene stack first, the way RunScript orders them. A function can't stop the others running: .Handled is the
/// same as .Continue. Nothing at all on a pass no timer ended
pub fn RunTimerLinks(engine_context: *EngineContext, world: *WorldManager, ended: TimerSystem.Ended) !void {
    if (ended.IsEmpty()) return;
    try engine_context.mSystems.RunSystem(TimerLinksLoop, engine_context, .{ world, ended });
}

/// The loop over the scripts in a world with timer links, while what they change waits (see Systems)
const TimerLinksLoop = struct {
    pub const Name = "ScriptsProcessor::RunTimerLinks";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager, ended: TimerSystem.Ended) !void {
        inline for (TimerSystem.ObjectTypes) |ObjectType| {
            const manager = world.GetManager(ObjectType);
            const script_ids = try manager.GetGroup(world.Scratch(), GroupQuery{ .Component = TimerLinkScript });
            SortByOwnerStackPos(ObjectType, world, script_ids.items);
            for (script_ids.items) |script_id| {
                if (!manager.mECSManager.IsActiveEntity(script_id)) continue;
                const script_component = manager.GetComponent(ScriptComponent, script_id) orelse continue;
                const owner = ObjectType{ .mID = OwnerOf(ObjectType, world, script_id), .mManager = world };
                RunEndedLinks(ObjectType, engine_context, world, script_id, script_component, &owner, &ended);
            }
        }
    }
};

/// Runs the function of each of one script child's timer links whose timer is in `ended`, if its script can run (see
/// RunHook). Each in a transaction of its own, like a hook
fn RunEndedLinks(comptime ObjectType: type, engine_context: *EngineContext, world: *WorldManager, script_id: ObjectType.Type, script_component: *const ScriptComponent, owner: *const ObjectType, ended: *const TimerSystem.Ended) void {
    const instance_id = script_component.mInstance orelse return;
    const script_asset = ScriptValues.AssetOf(script_component) orelse return;
    if (script_asset.mStopped or script_asset.GetOwner() != ScriptABI.OwnerKind.Of(ObjectType)) return;
    const instance = script_asset.GetInstance(instance_id) orelse return;
    const info = script_asset.GetInfo();

    for (info.TimerLinks()) |*link| {
        const field = info.Fields()[link.mField];
        const timer_ended = switch (field.mKind) {
            inline .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink => |kind| blk: {
                const object = ScriptValues.VariableAt(kind.ObjectType(), .{ .mInfo = info, .mData = instance }, field).*;
                const ended_ids = ended.Ids(kind.ObjectType());
                break :blk object.mManager == world and std.mem.indexOfScalar(kind.ObjectType().Type, ended_ids, object.mID) != null;
            },
            else => false,
        };
        if (!timer_ended) continue;

        const script_zone = Tracy.ZoneInit("ScriptsProcessor::TimerLink", @src());
        defer script_zone.Deinit();
        if (Tracy.enable_tracy) script_zone.Name(script_component.mScriptAssetHandle.GetFileMetaData().mRelPath.items);

        const Call = struct {
            fn Run(context: *EngineContext, script: ObjectType, link_ptr: *const ScriptABI.LinkDesc, link_info: *const ScriptABI.ScriptInfo, link_owner: *const ObjectType, link_instance: *anyopaque) ScriptResult {
                if (!KeepForDiscard(context, script, .{ .mInfo = link_info, .mData = link_instance }, .{})) return .Error;
                return ScriptAsset.RunTimerLink(ObjectType, link_ptr, context, link_owner, link_instance);
            }
        };
        _ = RunFunction(engine_context, OwnRandom(world, script_component, .TimerLink, link.mField), Call.Run, .{ engine_context, ObjectType{ .mID = script_id, .mManager = world }, link, info, owner, instance });
    }
}

/// Runs the script function of every timer started from code in `world` (owner.After, owner.Every; Core/CodeTimers.zig)
/// that ended this pass, found by its name in the script's build as it is now, so a script built again since runs its new
/// function. Game contexts' scripts first, then players', scenes' and entities', top of the scene stack first, the way
/// RunScript orders them, each function in a transaction of its own like a hook. A timer that ends once goes once it has,
/// whether its function was kept or not; a repeating one runs at most once a pass and stays until it is cancelled. A
/// timer goes, without running, when its script child is gone, and (warned) when its script has no function by that name
/// any more. One whose script stopped (a build that failed) runs nothing while it is stopped, so one that ends once while
/// it is goes without running. Nothing at all in a world with no code timers
/// How many times RunSpawnHooks looks again for scripts to run: an OnSpawn that spawns something has that run in the
/// next round, so a chain of spawns this deep all run before their first OnGameTick. Deeper ones wait for the next pass
const SPAWN_ROUNDS = 8;

/// Which scripts RunSpawnHooks is for
pub const SpawnHooksOf = enum {
    All,
    /// those with an OnAlwaysTick, which comes before the rest of the tick
    WithAlwaysTick,
};

/// Runs OnSpawn once for every entity script child in `world` that hasn't run it yet (EntityOnSpawnScript without
/// SpawnedScript): the entities spawned since the last pass, and on the first pass every entity in the scenes. Each
/// is marked SpawnedScript before its hook runs, so it never runs again, even when the hook fails. Once a pass, right
/// before the entities' OnGameTick, so anything spawned by the game context, the players, the scenes or a timer this pass
/// runs OnSpawn first. One after another, top scene first, like the start hooks. Those of scripts with an OnAlwaysTick
/// (`of`) are run before that
pub fn RunSpawnHooks(engine_context: *EngineContext, world: *WorldManager, comptime of: SpawnHooksOf) !void {
    if (comptime !ScriptAsset.HookIsUsed(Entity, .OnSpawn)) return;
    if (comptime of == .WithAlwaysTick and !ScriptAsset.HookIsUsed(Entity, .OnAlwaysTick)) return;
    if (of == .WithAlwaysTick and world.NumEntitiesWith(OnAlwaysTickScript) == 0) return;
    //which have run, so a round can't run one again while its mark is still waiting to land (a run inside another)
    var ran: std.AutoHashMapUnmanaged(Entity.Type, void) = .empty;
    for (0..SPAWN_ROUNDS) |_| {
        //each round its own system run, so what one spawned has landed for the next to find
        const count = try engine_context.mSystems.RunSystem(SpawnHooksLoop, engine_context, .{ world, &ran, of });
        if (count == 0) return;
    }
}

/// One round of RunSpawnHooks: how many it ran
const SpawnHooksLoop = struct {
    pub const Name = "ScriptsProcessor::RunSpawnHooks";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager, ran: *std.AutoHashMapUnmanaged(Entity.Type, void), of: SpawnHooksOf) !usize {
        const scratch = world.Scratch();
        const manager = world.GetManager(Entity);
        const OnSpawnQuery = GroupQuery{ .Component = OnSpawnScript };
        const SpawnedQuery = GroupQuery{ .Component = SpawnedScript };
        const script_ids = try manager.GetGroup(scratch, GroupQuery{ .Not = .{ .mFirst = &OnSpawnQuery, .mSecond = &SpawnedQuery } });
        SortByOwnerStackPos(Entity, world, script_ids.items);

        var count: usize = 0;
        for (script_ids.items) |script_id| {
            if (!manager.mECSManager.IsActiveEntity(script_id)) continue;
            const script = Entity{ .mID = script_id, .mManager = world };
            if (of == .WithAlwaysTick and !script.HasComponent(OnAlwaysTickScript)) continue;
            if ((try ran.getOrPut(scratch, script_id)).found_existing) continue;
            _ = try script.AddComponent(engine_context, SpawnedScript{});
            count += 1;

            const script_component = manager.GetComponent(ScriptComponent, script_id) orelse continue;
            const owner = Entity{ .mID = OwnerOf(Entity, world, script_id), .mManager = world };
            _ = RunHook(Entity, OnSpawnScript, engine_context, script_id, script_component, &owner, .{});
        }
        return count;
    }
};

pub fn RunCodeTimers(engine_context: *EngineContext, world: *WorldManager) !void {
    if (world.mCodeTimers.Count() == 0) return;
    try engine_context.mSystems.RunSystem(CodeTimersLoop, engine_context, .{world});
}

/// The loop over a world's code timers, while what their functions change waits (see Systems)
const CodeTimersLoop = struct {
    pub const Name = "ScriptsProcessor::RunCodeTimers";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager) !void {
        const ecs = &world.mCodeTimers.mECSManager;
        const scratch = world.Scratch();
        const timer_ids = try ecs.GetGroup(scratch, GroupQuery{ .Component = CodeTimerComponent });

        //which ended, read before any function runs: one started by a function this pass starts from now
        var ended: std.ArrayList(CodeTimer.Type) = .empty;
        for (timer_ids.items) |timer_id| {
            const component = ecs.GetComponent(CodeTimerComponent, timer_id) orelse continue;
            if (component.mCall) |call| {
                if (!IsScriptChild(world, call)) {
                    try ecs.DestroyEntity(engine_context, timer_id);
                    continue;
                }
            }
            const timer = &component.mTimer;
            if (timer.EndedBetween(world.mClocks.LastNow(timer.mClock), world.mClocks.Now(timer.mClock))) try ended.append(scratch, timer_id);
        }
        if (ended.items.len == 0) return;

        inline for (TimerSystem.ObjectTypes) |ObjectType| {
            var calls: std.ArrayList(EndedCall) = .empty;
            for (ended.items) |timer_id| {
                const call = (ecs.GetComponent(CodeTimerComponent, timer_id) orelse continue).mCall orelse continue;
                if (call.mKind == ScriptABI.OwnerKind.Of(ObjectType)) try calls.append(scratch, .{ .mTimer = timer_id, .mScript = call.mScript, .mFnHash = call.mFnHash });
            }
            SortCallsByStackPos(ObjectType, world, calls.items);
            for (calls.items) |ended_call| try RunEndedCodeTimer(ObjectType, engine_context, world, ended_call);
        }

        //what ends once has, the ones with nothing to run too
        for (ended.items) |timer_id| {
            if (!ecs.IsActiveEntity(timer_id)) continue;
            const component = ecs.GetComponent(CodeTimerComponent, timer_id) orelse continue;
            if (!component.mTimer.mRepeat) try ecs.DestroyEntity(engine_context, timer_id);
        }
    }
};

/// A code timer that ended this pass, and what it runs
const EndedCall = struct {
    mTimer: CodeTimer.Type,
    mScript: u32,
    mFnHash: u64,
};

/// Whether the script child a code timer runs a function of is still there
fn IsScriptChild(world: *WorldManager, call: CodeTimerComponent.Call) bool {
    return switch (call.mKind) {
        inline else => |kind| world.GetManager(kind.Type()).mECSManager.IsActiveEntity(call.mScript),
    };
}

/// Top of the scene stack first, as SortByOwnerStackPos; by the timers' ids where that is the same
fn SortCallsByStackPos(comptime ObjectType: type, world: *WorldManager, calls: []EndedCall) void {
    if (ObjectType != Entity and ObjectType != Scene) return;
    const Sorter = struct {
        fn StackPosOf(wm: *WorldManager, script_id: ObjectType.Type) usize {
            return OwnerStackPos(ObjectType, wm, OwnerOf(ObjectType, wm, script_id));
        }
        fn lessThan(wm: *WorldManager, a: EndedCall, b: EndedCall) bool {
            return StackPosOf(wm, b.mScript) < StackPosOf(wm, a.mScript);
        }
    };
    std.mem.sort(EndedCall, calls, world, Sorter.lessThan);
}

/// Runs the function of one code timer that ended, if its script can run (see RunHook), in a transaction of its own
fn RunEndedCodeTimer(comptime ObjectType: type, engine_context: *EngineContext, world: *WorldManager, ended_call: EndedCall) !void {
    const ecs = &world.mCodeTimers.mECSManager;
    const manager = world.GetManager(ObjectType);
    if (!manager.mECSManager.IsActiveEntity(ended_call.mScript)) return;
    const script_component = manager.GetComponent(ScriptComponent, ended_call.mScript) orelse return;
    const instance_id = script_component.mInstance orelse return;
    const script_asset = ScriptValues.AssetOf(script_component) orelse return;
    if (script_asset.mStopped) return;
    const rel_path = script_component.mScriptAssetHandle.GetFileMetaData().mRelPath.items;

    const info = script_asset.GetInfo();
    const code_timer_fn = if (script_asset.GetOwner() == ScriptABI.OwnerKind.Of(ObjectType)) info.CodeTimerFnFor(ended_call.mFnHash) else null;
    const timer_fn = code_timer_fn orelse {
        std.log.warn("{s}: a timer started from code ended, but the script has no function by its name to run any more (it was built again since), so the timer is dropped", .{rel_path});
        try ecs.DestroyEntity(engine_context, ended_call.mTimer);
        return;
    };
    const instance = script_asset.GetInstance(instance_id) orelse return;
    const owner = ObjectType{ .mID = OwnerOf(ObjectType, world, ended_call.mScript), .mManager = world };

    const script_zone = Tracy.ZoneInit("ScriptsProcessor::CodeTimer", @src());
    defer script_zone.Deinit();
    if (Tracy.enable_tracy) script_zone.Name(rel_path);

    const Call = struct {
        fn Run(context: *EngineContext, script: ObjectType, fn_ptr: *const anyopaque, call_info: *const ScriptABI.ScriptInfo, call_owner: *const ObjectType, call_instance: *anyopaque) ScriptResult {
            if (!KeepForDiscard(context, script, .{ .mInfo = call_info, .mData = call_instance }, .{})) return .Error;
            const run: ScriptABI.TimerFn(ObjectType) = @ptrCast(@alignCast(fn_ptr));
            return run(context, call_owner, call_instance);
        }
    };
    _ = RunFunction(engine_context, OwnRandom(world, script_component, .CodeTimer, ended_call.mFnHash), Call.Run, .{ engine_context, ObjectType{ .mID = ended_call.mScript, .mManager = world }, timer_fn.mFn, info, &owner, instance });
}

/// Runs the function of every action link in `world` that `pick` picks (Scripts/ActionLink.zig): `pick.PlayerFor(script_id, port)`
/// is the player to run the script child's link pointing at `port` for, null for one not to run. Which port a link points at is read from
/// it now. Game contexts' scripts first, then players', scenes' and entities', top of the scene stack first, the way
/// RunScript orders them, each function in a transaction of its own like a hook. Run inside a system (ActionInput's),
/// whose run holds what they change. .Handled if one of them handed it back; the rest run all the same
pub fn RunActionLinks(engine_context: *EngineContext, world: *WorldManager, pick: anytype) !ScriptResult {
    var result: ScriptResult = .Continue;
    inline for (.{ GameContext, Player, Scene, Entity }) |ObjectType| {
        const manager = world.GetManager(ObjectType);
        const script_ids = try manager.GetGroup(world.Scratch(), GroupQuery{ .Component = ActionLinkScript });
        SortByOwnerStackPos(ObjectType, world, script_ids.items);
        for (script_ids.items) |script_id| {
            if (!manager.mECSManager.IsActiveEntity(script_id)) continue;
            const script_component = manager.GetComponent(ScriptComponent, script_id) orelse continue;
            const owner = ObjectType{ .mID = OwnerOf(ObjectType, world, script_id), .mManager = world };
            if (RunPickedLinks(ObjectType, engine_context, world, script_id, script_component, &owner, pick) == .Handled) result = .Handled;
        }
    }
    return result;
}

/// Runs the function of each of one script child's action links that `pick` picks, if its script can run (see RunHook)
fn RunPickedLinks(comptime ObjectType: type, engine_context: *EngineContext, world: *WorldManager, script_id: ObjectType.Type, script_component: *const ScriptComponent, owner: *const ObjectType, pick: anytype) ScriptResult {
    const instance_id = script_component.mInstance orelse return .Continue;
    const script_asset = ScriptValues.AssetOf(script_component) orelse return .Continue;
    if (script_asset.mStopped or script_asset.GetOwner() != ScriptABI.OwnerKind.Of(ObjectType)) return .Continue;
    const instance = script_asset.GetInstance(instance_id) orelse return .Continue;
    const info = script_asset.GetInfo();

    var result: ScriptResult = .Continue;
    for (info.ActionLinks()) |*link| {
        const field = info.Fields()[link.mField];
        const port: PortRef = switch (field.mKind) {
            inline .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| blk: {
                const object = ScriptValues.VariableAt(kind.ObjectType(), .{ .mInfo = info, .mData = instance }, field).*;
                if (object.mID == kind.ObjectType().NullObject or object.mManager != world) continue;
                break :blk PortRef.Of(object);
            },
            else => continue,
        };
        const player = pick.PlayerFor(script_id, port) orelse continue;

        const script_zone = Tracy.ZoneInit("ScriptsProcessor::ActionLink", @src());
        defer script_zone.Deinit();
        if (Tracy.enable_tracy) script_zone.Name(script_component.mScriptAssetHandle.GetFileMetaData().mRelPath.items);

        const Call = struct {
            fn Run(context: *EngineContext, script: ObjectType, link_ptr: *const ScriptABI.LinkDesc, link_info: *const ScriptABI.ScriptInfo, link_owner: *const ObjectType, link_instance: *anyopaque, link_player: *const Player) ScriptResult {
                if (!KeepForDiscard(context, script, .{ .mInfo = link_info, .mData = link_instance }, .{})) return .Error;
                return ScriptAsset.RunActionLink(ObjectType, link_ptr, context, link_owner, link_instance, link_player);
            }
        };
        if (RunFunction(engine_context, OwnRandom(world, script_component, .ActionLink, link.mField), Call.Run, .{ engine_context, ObjectType{ .mID = script_id, .mManager = world }, link, info, owner, instance, &player }) == .Handled) result = .Handled;
    }
    return result;
}

/// Catches the scripts in `worlds` up with the files that changed last frame (AManager.FileChanged), and with what has been
/// built since. Each script whose own file or a project file it imports changed is built again in the background, its last
/// build running until then (AManager.Reload). Once it has been swapped in, its script children keeping their variables
/// (ScriptAsset.Replace), each of them gets the tags of what it has now (SetUpLoaded). A script whose own file no longer
/// builds keeps running the last build that did; one that doesn't build after a file it imports changed stops until it
/// does. One that never built is loaded now if it does. Has to come after AManager.FinishLoads, and before
/// AManager.OnUpdate, which clears what changed. On a frame where nothing changed it does nothing
pub fn SyncScripts(engine_context: *EngineContext, worlds: []const *WorldManager) !void {
    const zone = Tracy.ZoneInit("ScriptsProcessor::SyncScripts", @src());
    defer zone.Deinit();

    const asset_manager = &engine_context.mAssetManager;
    //a build that ended can turn out to be out of date already
    if (asset_manager.AnyFileChanged() or asset_manager.AnyLoadEnded()) try BuildChanged(engine_context, worlds);
    if (asset_manager.AnyLoadEnded()) try SetUpLoaded(engine_context, worlds);
}

fn BuildChanged(engine_context: *EngineContext, worlds: []const *WorldManager) !void {
    const zone = Tracy.ZoneInit("ScriptsProcessor::BuildChanged", @src());
    defer zone.Deinit();
    const asset_manager = &engine_context.mAssetManager;
    const scratch_allocator = engine_context.Scratch();
    //every loaded one, whatever holds it: a deleted object's isn't in any world, but undo can bring it back
    try BuildEachChanged(ScriptAsset, engine_context);
    try BuildEachChanged(DataAsset, engine_context);
    //and those that never built
    for (worlds) |world_manager| {
        inline for (.{ Entity, Scene, Player, GameContext }) |ObjectType| {
            const manager = world_manager.GetManager(ObjectType);
            const script_ids = try manager.GetGroup(scratch_allocator, GroupQuery{ .Component = ScriptComponent });
            for (script_ids.items) |script_id| {
                const handle = manager.GetComponent(ScriptComponent, script_id).?.mScriptAssetHandle;
                if (handle.mID == AssetHandle.NullObject) continue;
                if (asset_manager.IsLoaded(ScriptAsset, handle.mID) or !asset_manager.FileChanged(handle.mID)) continue;
                try SetUpScript(ObjectType, .{ .mID = script_id, .mManager = world_manager }, engine_context);
            }
            const data_ids = try manager.GetGroup(scratch_allocator, GroupQuery{ .Component = DataComponent });
            for (data_ids.items) |id| {
                const data = manager.GetComponent(DataComponent, id).?;
                if (data.AssetOf() != null or !data.mFile.IsIDValid() or !asset_manager.FileChanged(data.mFile.mID)) continue;
                _ = try DataComponent.CatchUp(engine_context, ObjectType{ .mID = id, .mManager = world_manager }, .WhenReady);
            }
        }
    }
}

/// Has each file loaded as an `asset_type` built again if it or one it imports changed
fn BuildEachChanged(comptime asset_type: type, engine_context: *EngineContext) !void {
    const asset_manager = &engine_context.mAssetManager;
    const ids = try asset_manager.mECSManager.GetGroup(engine_context.Scratch(), .{ .Component = asset_type });
    for (ids.items) |id| {
        const asset = asset_manager.GetLoadedAsset(asset_type, id).?;
        const build: *ScriptAsset = if (asset_type == DataAsset) &asset.mBuild else asset;
        const import_changed = build.DependencyChanged(engine_context);
        if (!import_changed and !asset_manager.FileChanged(id)) continue;
        const handle = AssetHandle{ .mID = id, .mManager = asset_manager };
        if (!build.CanReload(handle.GetFileMetaData().mRelPath.items)) continue;
        build.mOutdated = false;
        if (import_changed) build.mImportChanged = true;
        try asset_manager.Reload(engine_context, asset_type, id, import_changed);
    }
}

/// Every script child and DataComponent in `worlds` whose file has just been loaded and that has been waiting for it: a
/// script is set up (SetUpScript), a DataComponent given its values, each with the saved values that waited, whose object
/// variables are then linked. And every script child whose script was swapped for a new build, which can have other hooks
fn SetUpLoaded(engine_context: *EngineContext, worlds: []const *WorldManager) !void {
    const zone = Tracy.ZoneInit("ScriptsProcessor::SetUpLoaded", @src());
    defer zone.Deinit();
    const asset_manager = &engine_context.mAssetManager;
    const scratch_allocator = engine_context.Scratch();
    for (worlds) |world_manager| {
        var any = false;
        inline for (.{ Entity, Scene, Player, GameContext }) |ObjectType| {
            const manager = world_manager.GetManager(ObjectType);
            const script_ids = try manager.GetGroup(scratch_allocator, GroupQuery{ .Component = ScriptComponent });
            for (script_ids.items) |script_id| {
                const component = manager.GetComponent(ScriptComponent, script_id).?;
                if (!asset_manager.LoadEnded(component.mScriptAssetHandle.mID)) continue;
                //set up as it was added, and its script the same one since
                if (component.mInstance != null and (ScriptValues.AssetOf(component) orelse continue).mGeneration == 0) continue;
                try SetUpScript(ObjectType, .{ .mID = script_id, .mManager = world_manager }, engine_context);
                any = true;
            }
            const data_ids = try manager.GetGroup(scratch_allocator, GroupQuery{ .Component = DataComponent });
            for (data_ids.items) |id| {
                if (!asset_manager.LoadEnded(manager.GetComponent(DataComponent, id).?.mFile.mID)) continue;
                if (try DataComponent.CatchUp(engine_context, ObjectType{ .mID = id, .mManager = world_manager }, .WhenReady)) any = true;
            }
        }
        if (!any) continue;
        try ScriptValues.Relink(engine_context, world_manager);
        //a game went by the old build's functions until now, so what came before isn't gone back over. An edited world's
        //entries are of what was done to it, and the old values were carried over to the new build with the rest
        if (world_manager.mPlayed) world_manager.mTimeline.DropAll(engine_context);
    }
    engine_context.mSerializer.ResolveUUIDs();
}

/// Sets `script` up if its script has been loaded since it was added (SetUpScript), rather than the next time SyncScripts
/// runs: for what is about to copy it. With `now`, a script still loading is waited for
pub fn CatchUpScript(comptime ObjectType: type, script: ObjectType, engine_context: *EngineContext, now: bool) !void {
    const component = script.GetComponent(ScriptComponent) orelse return;
    const handle = component.mScriptAssetHandle;
    if (component.mInstance != null or !handle.IsIDValid()) return;
    const asset_manager = &engine_context.mAssetManager;
    if (now) {
        _ = handle.GetAsset(engine_context, ScriptAsset, .Now) catch |err| switch (err) {
            error.NoDefaultAsset => return,
            else => return err,
        };
    }
    if (asset_manager.IsLoaded(ScriptAsset, handle.mID)) try SetUpScript(ObjectType, script, engine_context);
}

/// Gives a script child what it needs to run its script: its variables (an instance in the script's DLL, kept from
/// then on, starting as the saved values waiting for it if there are any), a tag for each of the script's hooks, GameEventScript if it handles game events, TimerLinkScript if it
/// has a timer link and ActionLinkScript if it has an action link. A script with nothing
/// it can run here gets UntypedScriptTag
/// instead: one that doesn't load (does not compile, say), or one for another kind of object. Done when the script is
/// added (Core.AddScript), and again when its file changes (SyncScripts). One that still has to be compiled has the tag
/// meanwhile, and this is done again once it has been (SetUpLoaded), except in a game being played, which waits for it here
pub fn SetUpScript(comptime ObjectType: type, script: ObjectType, engine_context: *EngineContext) !void {
    const script_handle = script.GetComponent(ScriptComponent).?.mScriptAssetHandle;
    const script_asset: ?*ScriptAsset = script_handle.GetAsset(engine_context, ScriptAsset, if (script.mManager.mPlayed) .Now else .WhenReady) catch |err| switch (err) {
        //it failed to load, the reason is already logged, or it is still compiling
        error.NoDefaultAsset, error.StillLoading => null,
        else => return err,
    };

    if (script_asset) |asset| {
        if (script.GetComponent(ScriptComponent).?.mInstance == null) {
            const id = try asset.NewInstance(engine_context, script.KeepFor(ScriptComponent), null);
            script.GetComponentMut(ScriptComponent).?.mInstance = id;
            try ScriptValues.TakeWaiting(ScriptComponent, engine_context, script);
        }
    }

    //tags carry no value to move, so they are safe to take off now
    inline for (comptime SetUpTagsFor(ObjectType)) |tag_type| {
        if (script.HasComponent(tag_type)) try script.RemoveComponentSync(engine_context, tag_type);
    }
    inline for (comptime SetUpTagsFor(ObjectType)) |tag_type| {
        if (GetsTag(ObjectType, tag_type, script_asset)) _ = try script.AddComponent(engine_context, tag_type{});
    }

    if (script_asset) |asset| {
        if (asset.GetOwner() != ScriptABI.OwnerKind.Of(ObjectType)) std.log.warn("{s} is a script for a {s}, which doesn't go on a {s}, so it will not run", .{ script_handle.GetFileMetaData().mRelPath.items, @tagName(asset.GetOwner()), Tracy.ShortTypeName(ObjectType) });
    }
}

/// Every tag SetUpScript puts on a script child, going by what its script has
fn SetUpTagsFor(comptime ObjectType: type) []const type {
    return ScriptsListFor(ObjectType) ++ [_]type{ GameEventScript, TimerLinkScript, ActionLinkScript, UntypedScriptTag };
}

/// Whether SetUpScript gives a script child of this kind `tag_type`, `asset` being its script's build, null for none
fn GetsTag(comptime ObjectType: type, comptime tag_type: type, asset: ?*const ScriptAsset) bool {
    const runs = asset != null and asset.?.GetOwner() == ScriptABI.OwnerKind.Of(ObjectType);
    if (tag_type == UntypedScriptTag) return !runs;
    if (!runs) return false;
    const info = asset.?.GetInfo();
    return switch (tag_type) {
        GameEventScript => info.mHandlerCount != 0,
        TimerLinkScript => info.mTimerLinkCount != 0,
        ActionLinkScript => info.mActionLinkCount != 0,
        else => asset.?.HasHook(tag_type.Hook),
    };
}

/// For an object a Timeline has gone over: one from before the build its script or data file has now, or from before the
/// first one, is given what that build has (SetUpScript, DataComponent.CatchUp)
pub fn CatchUpBuilds(comptime ObjectType: type, object: ObjectType, engine_context: *EngineContext) !void {
    if (object.HasComponent(DataComponent)) _ = try DataComponent.CatchUp(engine_context, object, .WhenReady);
    const component = object.GetComponent(ScriptComponent) orelse return;
    const asset = ScriptValues.AssetOf(component) orelse {
        //one that doesn't compile stays without one, and one still compiling is set up once it has (SetUpLoaded). Its file may
        //have changed since it didn't, with nobody asking for it again
        const handle = component.mScriptAssetHandle;
        if (!handle.IsIDValid() or handle.mManager.IsLoading(ScriptAsset, handle.mID) or handle.mManager.HasLoadFailed(ScriptAsset, handle.mID)) return;
        return try SetUpScript(ObjectType, object, engine_context);
    };
    inline for (comptime SetUpTagsFor(ObjectType)) |tag_type| {
        if (object.HasComponent(tag_type) != GetsTag(ObjectType, tag_type, asset)) return try SetUpScript(ObjectType, object, engine_context);
    }
}

/// Scripts run top layer first, matching the order scenes are drawn in. The sort is
/// stable, so scripts sharing a layer stay in order of their ids, as the ECS handed them back, and for
/// object types with no place in the scene stack it leaves the list alone.
fn SortByOwnerStackPos(comptime ObjectType: type, world_manager: *WorldManager, script_ids: []ObjectType.Type) void {
    if (ObjectType != Entity and ObjectType != Scene) return;

    const Sorter = struct {
        fn StackPosOf(wm: *WorldManager, script_id: ObjectType.Type) usize {
            return OwnerStackPos(ObjectType, wm, OwnerOf(ObjectType, wm, script_id));
        }
        fn lessThan(wm: *WorldManager, a: ObjectType.Type, b: ObjectType.Type) bool {
            return StackPosOf(wm, b) < StackPosOf(wm, a);
        }
    };

    std.sort.insertion(ObjectType.Type, script_ids, world_manager, Sorter.lessThan);
}

/// The object a script belongs to. Scripts are created through CreateChild(.Script), so the
/// ECS ChildComponent is what records the owner.
fn OwnerOf(comptime ObjectType: type, world_manager: *WorldManager, script_id: ObjectType.Type) ObjectType.Type {
    const child_component = world_manager.GetManager(ObjectType).GetComponent(ChildComponent(ObjectType.Type), script_id) orelse return ObjectType.NullObject;
    return child_component.mParent;
}

/// Where the script's owner sits in the scene stack. A scene answers for itself, an
/// entity answers with the scene it lives in, and anything that never went through
/// CreateScene reports 0 so it sorts last rather than crashing.
fn OwnerStackPos(comptime ObjectType: type, world_manager: *WorldManager, owner_id: ObjectType.Type) usize {
    if (ObjectType == Scene) {
        const stack_pos = world_manager.mSManager.GetComponent(StackPosComponent, owner_id) orelse return 0;
        return stack_pos.mPosition;
    } else if (ObjectType == Entity) {
        const scene_component = world_manager.mEManager.GetComponent(EntitySceneComponent, owner_id) orelse return 0;
        const stack_pos = world_manager.mSManager.GetComponent(StackPosComponent, scene_component.mScene.mID) orelse return 0;
        return stack_pos.mPosition;
    } else {
        return 0;
    }
}

/// The script tags an object of this type is allowed to carry.
fn ScriptsListFor(comptime ObjectType: type) []const type {
    if (ObjectType == Entity) {
        return &EComponents.ScriptsList;
    } else if (ObjectType == GameContext) {
        return &GCComponents.ScriptsList;
    } else if (ObjectType == Player) {
        return &PComponents.ScriptsList;
    } else if (ObjectType == Scene) {
        return &SComponents.ScriptsList;
    } else {
        @compileError(std.fmt.comptimePrint("{s} is not a scriptable object type", .{@typeName(ObjectType)}));
    }
}

fn _ValidateScriptType(comptime ObjectType: type, comptime script_type: type) void {
    comptime var is_valid: bool = false;
    const scripts_list = comptime ScriptsListFor(ObjectType);
    inline for (scripts_list) |s_type| {
        if (script_type == s_type) {
            is_valid = true;
        }
    }
    if (is_valid == false) {
        @compileError(std.fmt.comptimePrint("{s} is not a script type for {s}\n", .{ @typeName(script_type), @typeName(ObjectType) }));
    }
}
