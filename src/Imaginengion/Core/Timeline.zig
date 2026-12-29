//! What happened in a world, so it can be gone back over and forward again. It is written down in entries: from Begin to End,
//! every component's value that changes is kept as it was before, and what is put on, taken off, made, deleted or moved under
//! another parent is too (ECS/ECSTimeline.zig). A deleted object comes back with the id it had. Back puts the world as it was before
//! the newest entry done, Forward does that entry again. Neither runs any of the game: an entry's values and the world's are
//! swapped. The entries gone back over are kept until another is ended, which drops them: there is one straight line. One can be
//! cancelled instead (Cancel, EndIfChanged), which puts the world back as it was begun and leaves the others as they were.
//!
//! It only records and goes back and forward. What an entry is for is up to what uses it: the ticks of a game for a replay
//! or a rollback, one action of the editor's for undo. How many to keep is too (DropOldest), and anything to do with inputs,
//! names, files or sounds.
//!
//! Off until Start. A value changed between entries isn't written down: for a game that is only what is worked out again each
//! pass (layout, what is drawn). Nothing may be made or deleted between them, which would give the ids out in another order:
//! the entries there are by then are dropped (DropCutOff).
//!
//! What is part of the game beside the ECSs comes along: which objects have which UUID, the scene stack, and what is in
//! WorldState.zig (clocks, random numbers, input, what touches, events still waiting, what is open and typed into). What is
//! worked out from the values (where things are in the world, layout, styles) is marked to be worked out again (CatchUp). The
//! tree isn't: whoever goes back or forward has it built again (WorldManager.BuildBVH) before anything looks in it. A sound
//! goes on playing whichever way the world goes, one that stops with its source once that is gone.
//!
//! Scripts' variables and data files' values are gone back over too, though they are in DLLs. One built again carries the old
//! values over to the new build with the live ones, by name (ScriptAsset.Replace), and a script that comes back from before
//! the build is set up for the new one. A game being played drops its entries then all the same (ScriptsProcessor.SyncScripts):
//! they ran with the old code.
//!
//!     try world.mTimeline.Start(engine_context);
//!     world.mTimeline.Begin(engine_context);
//!     ...
//!     try world.mTimeline.End(engine_context);
//!     _ = world.mTimeline.Back(engine_context);
const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const WorldManager = @import("WorldManager.zig");
const CodeTimers = @import("CodeTimers.zig");
const Tracy = @import("Tracy.zig");
const DrawBlend = @import("DrawBlend.zig");
const WorldState = @import("WorldState.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const EntityECS = @import("../ECSManagers/EManager.zig").ECSManagerT;
const EntityChildComponent = EntityECS.ChildComponent;
const Entity = @import("../ECSObjects/Entity.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const Player = @import("../ECSObjects/Player.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const UIElement = @import("../ECSObjects/UIElement.zig");
const LayoutSystem = @import("../UI/LayoutSystem.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const UUIDComponent = @import("../ECSComponents/Shared/UUIDComponent.zig");
const MemoryNode = @import("Allocators.zig").MemoryNode;
const ECSTimeline = @import("../ECS/ECSTimeline.zig").ECSTimeline;
const EManager = @import("../ECSManagers/EManager.zig");
const GCManager = @import("../ECSManagers/GCManager.zig");
const PManager = @import("../ECSManagers/PManager.zig");
const SManager = @import("../ECSManagers/SManager.zig");
const UIManager = @import("../UI/UIManager.zig");

const Timeline = @This();

/// One for each of the world's ECSs, in the order of WorldManager.ECSs
const Tracks = struct {
    ECSTimeline(EManager.ECSManagerT),
    ECSTimeline(GCManager.ECSManagerT),
    ECSTimeline(PManager.ECSManagerT),
    ECSTimeline(SManager.ECSManagerT),
    ECSTimeline(CodeTimers.ECSManagerT),
    ECSTimeline(UIManager.ECSManagerT),
};

/// How the scenes are stacked, beside each one's own place (SManager)
const SceneStack = struct { mGameLayerInsertIndex: usize = 0, mNumofLayers: usize = 0 };

const State = struct { mStack: SceneStack, mWorld: WorldState.Changed };
const Before = struct { mStack: SceneStack, mWorld: WorldState.Copy };

pub const empty: Timeline = .{};

mTracks: Tracks = .{ .empty, .empty, .empty, .empty, .empty, .empty },
mIsOn: bool = false,
/// An entry is being recorded
mIsOpen: bool = false,
/// How many entries there are, and how many of them the world is past: the ones after were gone back over
mCount: usize = 0,
mDone: usize = 0,
/// What each entry changed outside the ECSs, and all of that as it was when the one being recorded was begun
mStates: std.ArrayList(State) = .empty,
mBefore: ?Before = null,
/// What the old values take, on a node of its own under the world's
mMemory: MemoryNode = .{},

/// Starts writing down what happens in its world, once an entry is begun
pub fn Start(self: *Timeline, engine_context: *EngineContext) !void {
    std.debug.assert(!self.mIsOn);
    const world = self.World();
    self.mMemory.Init(engine_context, "Timeline");
    self.mMemory.Attach(&world.mMemory, 0, false);
    self.mIsOn = true;
    errdefer self.Stop(engine_context);
    inline for (&self.mTracks, world.ECSs()) |*track, ecs| try track.Start(ecs, self.mMemory.Keep());
}

/// Stops, and forgets every entry. The world stays as it is now. Nothing when it wasn't on
pub fn Stop(self: *Timeline, engine_context: *EngineContext) void {
    if (!self.mIsOn) return;
    inline for (&self.mTracks) |*track| track.Stop(engine_context);
    const world = self.World();
    for (self.mStates.items) |*state| WorldState.Free(&state.mWorld, world, self.mMemory.Keep());
    self.mStates.deinit(self.mMemory.Keep());
    if (self.mBefore) |*before| WorldState.FreeCopy(&before.mWorld, world);
    self.mMemory.Detach();
    self.* = .empty;
}

/// Begins an entry: what changes from here goes in it. The entries gone back over are still there until it is ended. Not
/// during a run, whose changes are still to land
pub fn Begin(self: *Timeline, engine_context: *EngineContext) void {
    std.debug.assert(self.mIsOn and !self.mIsOpen);
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    self.DropCutOff(engine_context);
    self.mIsOpen = true;
    const world = self.World();
    self.mBefore = .{ .mStack = StackOf(world), .mWorld = WorldState.Take(world) catch |err| OutOfMemory(err) };
    inline for (&self.mTracks) |*track| track.Begin(engine_context);
}

/// Ends the entry, which drops the ones gone back over. One nothing changed in is kept too: a game counts on one for each
/// tick
pub fn End(self: *Timeline, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Timeline::End", @src());
    defer zone.Deinit();
    try self.PutLast(engine_context);
    self.KeepLast(engine_context);
}

/// Ends the entry, or cancels it when nothing changed in it, or only what is worked out from the rest (a tag that asks for
/// that). Only the objects count, not what is in WorldState.zig alone. True when it was kept
pub fn EndIfChanged(self: *Timeline, engine_context: *EngineContext) !bool {
    const zone = Tracy.ZoneInit("Timeline::EndIfChanged", @src());
    defer zone.Deinit();
    try self.PutLast(engine_context);
    var is_changed = false;
    inline for (&self.mTracks) |*track| is_changed = is_changed or track.IsChangedIn(self.mCount - 1);
    if (is_changed) self.KeepLast(engine_context) else self.UndoLast(engine_context);
    return is_changed;
}

/// Puts the world back as it was when the entry was begun, down to which ids it gives out next, and forgets the entry. The
/// ones gone back over can still be gone forward to. What waits to be deleted has to have been first: left waiting, it would
/// go by its id, which is something else's by then
pub fn Cancel(self: *Timeline, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Timeline::Cancel", @src());
    defer zone.Deinit();
    try self.PutLast(engine_context);
    self.UndoLast(engine_context);
}

/// Ends the entry being recorded and puts it after every other, the ones gone back over among them: for KeepLast or UndoLast
fn PutLast(self: *Timeline, engine_context: *EngineContext) !void {
    std.debug.assert(self.mIsOpen);
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    self.mIsOpen = false;
    inline for (&self.mTracks) |*track| try track.End(engine_context);
    var before = self.mBefore.?;
    self.mBefore = null;
    const keep_allocator = self.mMemory.Keep();
    try self.mStates.append(keep_allocator, .{ .mStack = before.mStack, .mWorld = try WorldState.KeepChanged(&before.mWorld, self.World(), keep_allocator) });
    self.mCount += 1;
}

/// The world goes on from the last entry: the ones gone back over before it are dropped
fn KeepLast(self: *Timeline, engine_context: *EngineContext) void {
    self.DropEntries(engine_context, self.mDone, self.mCount - 1);
    self.mDone = self.mCount;
}

fn UndoLast(self: *Timeline, engine_context: *EngineContext) void {
    self.SwapEntry(engine_context, self.mCount - 1, true);
    self.DropEntries(engine_context, self.mCount - 1, self.mCount);
}

/// Puts the world as it was before the newest entry it is past. False when it is at the oldest there is
pub fn Back(self: *Timeline, engine_context: *EngineContext) bool {
    std.debug.assert(!self.mIsOpen and engine_context.mSystems.mRunDepth == 0);
    self.DropCutOff(engine_context);
    if (self.mDone == 0) return false;
    self.mDone -= 1;
    self.SwapEntry(engine_context, self.mDone, true);
    return true;
}

/// Puts the world as it was after the next entry gone back over. False when there is none
pub fn Forward(self: *Timeline, engine_context: *EngineContext) bool {
    std.debug.assert(!self.mIsOpen and engine_context.mSystems.mRunDepth == 0);
    self.DropCutOff(engine_context);
    if (self.mDone == self.mCount) return false;
    self.SwapEntry(engine_context, self.mDone, false);
    self.mDone += 1;
    return true;
}

fn SwapEntry(self: *Timeline, engine_context: *EngineContext, index: usize, back: bool) void {
    const zone = Tracy.ZoneInit("Timeline::SwapEntry", @src());
    defer zone.Deinit();
    const world = self.World();
    //the places the last frame was drawn at aren't the game's, and name objects that may be about to go
    DrawBlend.Restore(world);

    //a UUID is looked up in its manager's map, which goes by which objects there are: out as they are now, in as they will be
    const managers = .{ &world.mEManager, &world.mGCManager, &world.mPManager, &world.mSManager };
    var gone: [managers.len]std.AutoHashMapUnmanaged(u64, void) = @splat(.empty);
    inline for (managers, 0..) |manager, i| {
        for (self.mTracks[i].RowsOf(index)) |row| {
            const uuid = UUIDOf(manager, row.mEntity) orelse continue;
            if (manager.GetWorldID(uuid) != row.mEntity) continue;
            manager.RemoveUUID(uuid);
            //the editor can have a file open twice: the one still there is looked up again below. A game has one of each
            if (!world.mPlayed) gone[i].put(engine_context.Scratch(), uuid, {}) catch |err| OutOfMemory(err);
        }
    }
    inline for (&self.mTracks) |*track| track.Swap(engine_context, index, back);
    inline for (managers, 0..) |manager, i| {
        for (self.mTracks[i].RowsOf(index)) |row| {
            const uuid = UUIDOf(manager, row.mEntity) orelse continue;
            _ = gone[i].remove(uuid);
            //another object with the same UUID keeps it
            if (manager.GetWorldID(uuid) != null) continue;
            manager.AddUUID(manager.mECSManager.Keep(), uuid, row.mEntity) catch |err| OutOfMemory(err);
        }
        if (gone[i].count() > 0) FindAnother(engine_context, manager, &gone[i]) catch |err| OutOfMemory(err);
    }

    const state = &self.mStates.items[index];
    const stack = StackOf(world);
    world.mSManager.mGameLayerInsertIndex = state.mStack.mGameLayerInsertIndex;
    world.mSManager.mNumofLayers = state.mStack.mNumofLayers;
    state.mStack = stack;
    WorldState.Swap(&state.mWorld, world);

    //which scripts hear events, and in what order, may be another now
    world.mEventHandlersVersion +%= 1;
    //so may who has the keyboard
    UIManager.SyncKeyboardTaken(engine_context);
    //nothing is drawn sliding from where it was before to where it is now
    DrawBlend.StartOver(world);
    self.CatchUp(engine_context, index) catch |err| std.log.err("What is worked out from the world may not have caught up with going over a Timeline's entry: {s}", .{@errorName(err)});
}

/// What is worked out from the values outside the entries (world transforms, layout, styles) is worked out again for what
/// entry `index` changed, and scripts from before what they run was built are set up for the build there is now
fn CatchUp(self: *Timeline, engine_context: *EngineContext, index: usize) !void {
    const world = self.World();
    for (self.mTracks[0].RowsOf(index)) |row| {
        const entity = world.GetEntity(row.mEntity);
        if (!entity.IsActive()) {
            //what it was laid out in closes up
            const child = self.mTracks[0].OtherSideOf(EntityChildComponent, row) orelse continue;
            const parent = world.GetEntity(child.mParent);
            if (parent.IsActive() and LayoutSystem.IsInLayout(parent)) try parent.MarkLayoutDirty(engine_context);
            continue;
        }
        //also one put under another parent, whose own values are the same
        if (entity.HasComponent(EntityComponents.TransformComponent)) try entity.MarkTransformDirty(engine_context);
        //one whose settings came or went as well: what is inside it may have become laid out on its own, or stopped
        if (row.mTouched.isSet(EntityECS.ComponentInd(EntityComponents.LayoutComponent)) or LayoutSystem.IsInLayout(entity)) {
            try LayoutSystem.OnLayoutEdited(engine_context, entity);
        } else if (entity.HasComponent(EntityComponents.TextComponent)) try entity.MarkLayoutDirty(engine_context);
        //what is inside it shows its being disabled too
        try world.mUIManager.MarkStyleDirtyTree(engine_context, entity);
    }
    //how an element scrolls or opens is part of its entity's layout, and its style of how that looks
    for (self.mTracks[5].RowsOf(index)) |row| {
        const element = UIElement{ .mID = row.mEntity, .mManager = &world.mUIManager };
        if (!element.IsActive()) continue;
        try world.mUIManager.MarkElementStyleDirty(engine_context, element);
        const owner = element.GetOwner();
        if (owner.IsActive() and LayoutSystem.IsInLayout(owner)) try owner.MarkLayoutDirty(engine_context);
    }

    inline for (.{ Entity, GameContext, Player, Scene }, 0..) |ObjectType, i| {
        for (self.mTracks[i].RowsOf(index)) |row| {
            const object = ObjectType{ .mID = row.mEntity, .mManager = world };
            if (object.IsActive()) try ScriptsProcessor.CatchUpBuilds(ObjectType, object, engine_context);
        }
    }
}

/// Has each of the UUIDs in `gone` looked up to another object that has it, if there is one
fn FindAnother(engine_context: *EngineContext, manager: anytype, gone: *const std.AutoHashMapUnmanaged(u64, void)) !void {
    const ids = try manager.mECSManager.GetGroup(engine_context.Scratch(), .{ .Component = UUIDComponent });
    for (ids.items) |id| {
        const uuid = UUIDOf(manager, id) orelse continue;
        if (gone.contains(uuid) and manager.GetWorldID(uuid) == null) try manager.AddUUID(manager.mECSManager.Keep(), uuid, id);
    }
}

fn OutOfMemory(err: anyerror) noreturn {
    std.debug.panic("Keeping what a Timeline goes back over: {s}", .{@errorName(err)});
}

fn UUIDOf(manager: anytype, id: anytype) ?u64 {
    const ecs = &manager.mECSManager;
    if (!ecs.IsActiveEntity(id)) return null;
    return (ecs.GetComponent(UUIDComponent, id) orelse return null).ID;
}

fn StackOf(world: *const WorldManager) SceneStack {
    return .{ .mGameLayerInsertIndex = world.mSManager.mGameLayerInsertIndex, .mNumofLayers = world.mSManager.mNumofLayers };
}

/// The world this is the Timeline of
fn World(self: *Timeline) *WorldManager {
    return @fieldParentPtr("mTimeline", self);
}

/// Something was made or deleted between two entries: ids have been given out in between, so the entries can't be gone over
/// any more, back or forward, and are dropped. Nothing when nothing was
pub fn DropCutOff(self: *Timeline, engine_context: *EngineContext) void {
    var is_cut_off = false;
    inline for (&self.mTracks) |*track| {
        is_cut_off = is_cut_off or track.mIsCutOff;
        track.mIsCutOff = false;
    }
    if (!is_cut_off or self.mCount == 0) return;
    std.log.warn("Something was made or deleted outside a Timeline's entries, so the {d} there are were dropped", .{self.mCount});
    self.DropAll(engine_context);
}

/// Forgets every entry, back and forward: the world can only go on from here. Nothing when it isn't on
pub fn DropAll(self: *Timeline, engine_context: *EngineContext) void {
    std.debug.assert(!self.mIsOpen);
    self.DropEntries(engine_context, 0, self.mCount);
    self.mDone = 0;
}

fn DropEntries(self: *Timeline, engine_context: *EngineContext, from: usize, to: usize) void {
    inline for (&self.mTracks) |*track| track.Drop(engine_context, from, to);
    for (self.mStates.items[from..to]) |*state| WorldState.Free(&state.mWorld, self.World(), self.mMemory.Keep());
    self.mStates.replaceRangeAssumeCapacity(from, to - from, &.{});
    self.mCount -= to - from;
}

/// Forgets the entries gone back over
pub fn DropAhead(self: *Timeline, engine_context: *EngineContext) void {
    std.debug.assert(!self.mIsOpen);
    self.DropEntries(engine_context, self.mDone, self.mCount);
}

/// Forgets the `count` oldest entries, of those the world is past: it can't go back that far any more
pub fn DropOldest(self: *Timeline, engine_context: *EngineContext, count: usize) void {
    std.debug.assert(!self.mIsOpen);
    const dropped = @min(count, self.mDone);
    self.DropEntries(engine_context, 0, dropped);
    self.mDone -= dropped;
}

/// Whether entry `index` only changed values of what entry `of` changed too, as one frame of a drag does the frame before
pub fn IsWithin(self: *const Timeline, index: usize, of: usize) bool {
    inline for (&self.mTracks) |*track| if (!track.IsWithin(index, of)) return false;
    return true;
}

/// How many objects entry `index` changed, made or deleted, 0 being the oldest entry
pub fn ChangedIn(self: *const Timeline, index: usize) usize {
    var count: usize = 0;
    inline for (&self.mTracks) |*track| count += track.RowsOf(index).len;
    return count;
}
