//! What happened in a world, so it can be gone back over and forward again. It is written down in entries: from Begin to End,
//! every component's value that changes is kept as it was before (ECS/ECSTimeline.zig). Back puts the world as it was before
//! the newest entry done, Forward does that entry again. Neither runs any of the game: an entry's values and the world's are
//! swapped. The entries gone back over are kept until another is begun, which drops them: there is one straight line.
//!
//! It only records and goes back and forward. What an entry is for is up to what uses it: the ticks of a game for a replay
//! or a rollback, one action of the editor's for undo. How many to keep is too (DropOldest), and anything to do with inputs,
//! names, files or sounds.
//!
//! Off until Start. What is changed between entries isn't written down: for a game that is only what is worked out again each
//! pass (layout, what is drawn).
//!
//! So far only components' values: not what is made, deleted, put on, taken off or moved under another parent, script
//! variables, or what a world keeps outside its components (.claude/notes/timeline-plan.md, steps 2 to 4).
//!
//!     try world.mTimeline.Start(engine_context, world);
//!     world.mTimeline.Begin(engine_context);
//!     ...
//!     try world.mTimeline.End(engine_context);
//!     _ = world.mTimeline.Back(engine_context);
const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const WorldManager = @import("WorldManager.zig");
const CodeTimers = @import("CodeTimers.zig");
const Tracy = @import("Tracy.zig");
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

pub const empty: Timeline = .{};

mTracks: Tracks = .{ .empty, .empty, .empty, .empty, .empty, .empty },
mIsOn: bool = false,
/// An entry is being recorded
mIsOpen: bool = false,
/// How many entries there are, and how many of them the world is past: the ones after were gone back over
mCount: usize = 0,
mDone: usize = 0,
/// What the old values take, on a node of its own under the world's
mMemory: MemoryNode = .{},

/// Starts writing down what happens in `world`, whose Timeline this is, once an entry is begun
pub fn Start(self: *Timeline, engine_context: *EngineContext, world: *WorldManager) !void {
    std.debug.assert(!self.mIsOn);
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
    self.mMemory.Detach();
    self.* = .empty;
}

/// Begins an entry: what changes from here goes in it. The entries gone back over are dropped. Not during a run, whose
/// changes are still to land
pub fn Begin(self: *Timeline, engine_context: *EngineContext) void {
    std.debug.assert(self.mIsOn and !self.mIsOpen);
    std.debug.assert(engine_context.mSystems.mRunDepth == 0);
    self.DropAhead(engine_context);
    self.mIsOpen = true;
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
    self.mCount += 1;
    self.mDone = self.mCount;
}

/// Puts the world as it was before the newest entry it is past. False when it is at the oldest there is
pub fn Back(self: *Timeline, engine_context: *EngineContext) bool {
    std.debug.assert(!self.mIsOpen and engine_context.mSystems.mRunDepth == 0);
    if (self.mDone == 0) return false;
    self.mDone -= 1;
    self.SwapEntry(self.mDone);
    return true;
}

/// Puts the world as it was after the next entry gone back over. False when there is none
pub fn Forward(self: *Timeline, engine_context: *EngineContext) bool {
    std.debug.assert(!self.mIsOpen and engine_context.mSystems.mRunDepth == 0);
    if (self.mDone == self.mCount) return false;
    self.SwapEntry(self.mDone);
    self.mDone += 1;
    return true;
}

fn SwapEntry(self: *Timeline, index: usize) void {
    const zone = Tracy.ZoneInit("Timeline::SwapEntry", @src());
    defer zone.Deinit();
    inline for (&self.mTracks) |*track| track.Swap(index);
}

/// Forgets the entries gone back over: the world goes another way from here
pub fn DropAhead(self: *Timeline, engine_context: *EngineContext) void {
    std.debug.assert(!self.mIsOpen);
    inline for (&self.mTracks) |*track| track.Drop(engine_context, self.mDone, self.mCount);
    self.mCount = self.mDone;
}

/// Forgets the `count` oldest entries, of those the world is past: it can't go back that far any more
pub fn DropOldest(self: *Timeline, engine_context: *EngineContext, count: usize) void {
    std.debug.assert(!self.mIsOpen);
    const dropped = @min(count, self.mDone);
    inline for (&self.mTracks) |*track| track.Drop(engine_context, 0, dropped);
    self.mCount -= dropped;
    self.mDone -= dropped;
}

/// How many objects entry `index` changed something of, 0 being the oldest entry
pub fn ChangedIn(self: *const Timeline, index: usize) usize {
    var count: usize = 0;
    inline for (&self.mTracks) |*track| count += track.CountOf(index);
    return count;
}
