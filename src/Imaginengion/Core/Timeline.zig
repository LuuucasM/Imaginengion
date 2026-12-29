//! What happened in a world, so it can be gone back over and forward again. It is written down in entries: from Begin to End,
//! every component's value that changes is kept as it was before, and what is put on, taken off, made, deleted or moved under
//! another parent is too (ECS/ECSTimeline.zig). A deleted object comes back with the id it had. Back puts the world as it was before
//! the newest entry done, Forward does that entry again. Neither runs any of the game: an entry's values and the world's are
//! swapped. The entries gone back over are kept until another is begun, which drops them: there is one straight line.
//!
//! It only records and goes back and forward. What an entry is for is up to what uses it: the ticks of a game for a replay
//! or a rollback, one action of the editor's for undo. How many to keep is too (DropOldest), and anything to do with inputs,
//! names, files or sounds.
//!
//! Off until Start. A value changed between entries isn't written down: for a game that is only what is worked out again each
//! pass (layout, what is drawn). Nothing may be made or deleted between them, which would give the ids out in another order:
//! the entries there are by then are dropped (DropCutOff).
//!
//! What a world keeps beside its ECSs and goes by which objects there are comes along: the UUIDs, the scene stack. What it
//! remembers of them otherwise is its user's to see to after going back or forward, the tree (BuildBVH) for one. Not yet:
//! script variables, clocks, input and the rest (.claude/notes/timeline-plan.md, steps 3 and 4).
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

pub const empty: Timeline = .{};

mTracks: Tracks = .{ .empty, .empty, .empty, .empty, .empty, .empty },
mIsOn: bool = false,
/// An entry is being recorded
mIsOpen: bool = false,
/// How many entries there are, and how many of them the world is past: the ones after were gone back over
mCount: usize = 0,
mDone: usize = 0,
/// Each entry's side of the scene stack, and as it was when the one being recorded was begun
mStacks: std.ArrayList(SceneStack) = .empty,
mStackBefore: SceneStack = .{},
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
    self.mStacks.deinit(self.mMemory.Keep());
    self.mMemory.Detach();
    self.* = .empty;
}

/// Begins an entry: what changes from here goes in it. The entries gone back over are dropped. Not during a run, whose
/// changes are still to land
pub fn Begin(self: *Timeline, engine_context: *EngineContext) void {
    std.debug.assert(self.mIsOn and !self.mIsOpen);
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    self.DropCutOff(engine_context);
    self.DropAhead(engine_context);
    self.mIsOpen = true;
    self.mStackBefore = StackOf(self.World());
    inline for (&self.mTracks) |*track| track.Begin(engine_context);
}

/// Ends the entry. One nothing changed in is kept too: what uses this counts on one for each Begin
pub fn End(self: *Timeline, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Timeline::End", @src());
    defer zone.Deinit();
    std.debug.assert(self.mIsOpen);
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    self.mIsOpen = false;
    inline for (&self.mTracks) |*track| try track.End(engine_context);
    try self.mStacks.append(self.mMemory.Keep(), self.mStackBefore);
    self.mCount += 1;
    self.mDone = self.mCount;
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
    inline for (managers, 0..) |manager, i| {
        for (self.mTracks[i].RowsOf(index)) |row| {
            const uuid = UUIDOf(manager, row.mEntity) orelse continue;
            if (manager.GetWorldID(uuid) == row.mEntity) manager.RemoveUUID(uuid);
        }
    }
    inline for (&self.mTracks) |*track| track.Swap(engine_context, index, back);
    inline for (managers, 0..) |manager, i| {
        for (self.mTracks[i].RowsOf(index)) |row| {
            const uuid = UUIDOf(manager, row.mEntity) orelse continue;
            //another object with the same UUID keeps it
            if (manager.GetWorldID(uuid) != null) continue;
            manager.AddUUID(manager.mECSManager.Keep(), uuid, row.mEntity) catch |err| std.debug.panic("Going over a Timeline's entry: {s}", .{@errorName(err)});
        }
    }

    const stack = StackOf(world);
    world.mSManager.mGameLayerInsertIndex = self.mStacks.items[index].mGameLayerInsertIndex;
    world.mSManager.mNumofLayers = self.mStacks.items[index].mNumofLayers;
    self.mStacks.items[index] = stack;
    //which scripts hear events, and in what order, may be another now
    world.mEventHandlersVersion +%= 1;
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
fn DropCutOff(self: *Timeline, engine_context: *EngineContext) void {
    var is_cut_off = false;
    inline for (&self.mTracks) |*track| {
        is_cut_off = is_cut_off or track.mIsCutOff;
        track.mIsCutOff = false;
    }
    if (!is_cut_off or self.mCount == 0) return;
    std.log.warn("Something was made or deleted outside a Timeline's entries, so the {d} there are were dropped", .{self.mCount});
    self.DropEntries(engine_context, 0, self.mCount);
    self.mDone = 0;
}

fn DropEntries(self: *Timeline, engine_context: *EngineContext, from: usize, to: usize) void {
    inline for (&self.mTracks) |*track| track.Drop(engine_context, from, to);
    self.mStacks.replaceRangeAssumeCapacity(from, to - from, &.{});
    self.mCount -= to - from;
}

/// Forgets the entries gone back over: the world goes another way from here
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

/// How many objects entry `index` changed, made or deleted, 0 being the oldest entry
pub fn ChangedIn(self: *const Timeline, index: usize) usize {
    var count: usize = 0;
    inline for (&self.mTracks) |*track| count += track.RowsOf(index).len;
    return count;
}
