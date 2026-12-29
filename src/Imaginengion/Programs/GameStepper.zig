//! Going back and forward in the game being played in the editor while it is paused, a game step at a time: F3 and F4
//! (EditorProgram). Built on the played world's Timeline (Core/Timeline.zig), which has an entry for each tick from the first
//! (BeforeTick, AfterTick, called by GameTick.Run), and holds what the Timeline doesn't know: which entries had a game step.
//!
//! A tick is no good to step by: ticks keep coming while the game is paused, for a pause menu, and nothing moves in those. So a
//! step goes over as many as it takes to have the game one game step earlier or later. Forward ends at the newest there is:
//! nothing here runs any of the game.
//!
//! From the first step on the game is held (mIsHeld): it has no ticks at all, which would go on from where it was gone back to
//! and drop what is ahead. Resume lets go, and the game goes on from where it is.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const WorldType = EngineContext.WorldType;
const TickInput = @import("../Inputs/TickInput.zig");
const GameTick = @import("GameTick.zig");

const GameStepper = @This();

/// How many game steps it can go back: ten seconds at 60 a second
pub const KEPT_STEPS = 600;
/// The most entries kept for them. Paused ticks have one each too, small ones: ten minutes of those
const KEPT_ENTRIES = KEPT_STEPS + 60 * 60 * 10;

pub const empty: GameStepper = .{};

/// The game stands still where it was stepped to
mIsHeld: bool = false,
/// The editor paused the game, rather than its own scripts (a pause menu)
mIsEditorsPause: bool = false,
/// Steps asked for and not taken yet: below 0 back, above it forward
mWanted: i32 = 0,
/// How many game steps the game had run before each of the Timeline's entries
mStepsBefore: std.ArrayList(u64) = .empty,
/// How many it had run after the newest
mNewestStep: u64 = 0,

pub fn Deinit(self: *GameStepper, keep_allocator: std.mem.Allocator) void {
    self.mStepsBefore.deinit(keep_allocator);
    self.* = .empty;
}

/// For another game, or none
pub fn Reset(self: *GameStepper) void {
    self.mStepsBefore.clearRetainingCapacity();
    self.* = .{ .mStepsBefore = self.mStepsBefore };
}

/// Whether the game is paused, or held which looks the same: when it can be stepped
pub fn IsPaused(self: *const GameStepper, world: *const WorldManager) bool {
    return self.mIsHeld or world.mClocks.IsPaused();
}

/// Pauses the game, or goes on with it. From where it was stepped to, if it was: `input`, the next tick's, lets go of the keys
/// and buttons that were down there and aren't any more. A game its own scripts had paused there is paused still, its menu
/// working again
pub fn TogglePause(self: *GameStepper, engine_context: *EngineContext, world: *WorldManager, input: *TickInput) !void {
    self.mWanted = 0;
    const clocks = &world.mClocks;
    if (self.mIsHeld) {
        self.mIsHeld = false;
        try LetGo(engine_context, world, input);
        if (self.mIsEditorsPause) clocks.SetPaused(false);
        self.mIsEditorsPause = false;
        return;
    }
    clocks.SetPaused(!clocks.IsPaused());
    self.mIsEditorsPause = clocks.IsPaused();
}

fn LetGo(engine_context: *EngineContext, world: *WorldManager, input: *TickInput) !void {
    const keep_allocator = engine_context.Keep();
    const manager = &engine_context.mInputManager;
    var keys = world.mActionInput.mKeysHeld.iterator(.{});
    while (keys.next()) |code| {
        if (!manager.IsKeyPressedUnfiltered(@fromBackingInt(@intCast(code)))) try input.mEntries.append(keep_allocator, .{ .Event = .{ .KeyboardReleased = .{ ._InputCode = @fromBackingInt(@intCast(code)) } } });
    }
    var buttons = world.mActionInput.mMouseHeld.iterator(.{});
    while (buttons.next()) |code| {
        if (!manager.IsMousePressed(@fromBackingInt(@intCast(code)))) try input.mEntries.append(keep_allocator, .{ .Event = .{ .MouseReleased = .{ ._ButtonCode = @fromBackingInt(@intCast(code)) } } });
    }
}

/// A step back (-1) or forward (1), taken by TakeSteps. Nothing while the game runs, nor forward before it has gone back
pub fn Ask(self: *GameStepper, world: *const WorldManager, steps: i32) void {
    if (!self.IsPaused(world) or (steps > 0 and !self.mIsHeld)) return;
    self.mIsHeld = true;
    self.mWanted += steps;
}

/// Whether there is anything to go back to
pub fn CanStepBack(self: *const GameStepper, world: *const WorldManager) bool {
    return self.IsPaused(world) and world.mTimeline.mDone > 0;
}

/// Whether there is anything gone back over to go forward to
pub fn CanStepForward(self: *const GameStepper, world: *const WorldManager) bool {
    return self.mIsHeld and world.mTimeline.mDone < world.mTimeline.mCount;
}

/// Before a tick of the game. Its first starts the Timeline
pub fn BeforeTick(self: *GameStepper, engine_context: *EngineContext, world: *WorldManager) !void {
    const timeline = &world.mTimeline;
    if (!timeline.mIsOn) try timeline.Start(engine_context);
    timeline.Begin(engine_context);
    //the entries ahead are gone, and with something made between ticks or a script built again all of them
    self.mStepsBefore.shrinkRetainingCapacity(@min(self.mStepsBefore.items.len, timeline.mDone));
    std.debug.assert(self.mStepsBefore.items.len == timeline.mDone);
    try self.mStepsBefore.append(engine_context.Keep(), world.mClocks.mGameStep);
}

/// After it
pub fn AfterTick(self: *GameStepper, engine_context: *EngineContext, world: *WorldManager) !void {
    if (!world.mClocks.IsPaused()) self.mIsEditorsPause = false;
    const timeline = &world.mTimeline;
    try timeline.End(engine_context);
    self.mNewestStep = world.mClocks.mGameStep;
    const steps = self.mStepsBefore.items;
    //the entry before the first step still wanted is needed to go back over it
    const oldest = world.mClocks.mGameStep -| KEPT_STEPS;
    var dropped = steps.len -| KEPT_ENTRIES;
    while (dropped < steps.len and steps[dropped] < oldest) dropped += 1;
    if (dropped == 0) return;
    timeline.DropOldest(engine_context, dropped);
    self.mStepsBefore.replaceRangeAssumeCapacity(0, dropped, &.{});
}

/// Takes the steps asked for since the last pass
pub fn TakeSteps(self: *GameStepper, comptime world_type: WorldType, engine_context: *EngineContext) !void {
    if (self.mWanted == 0) return;
    const zone = Tracy.ZoneInit("GameStepper::TakeSteps", @src());
    defer zone.Deinit();
    const world = engine_context.World(world_type);
    while (self.mWanted < 0) : (self.mWanted += 1) Back(engine_context, world);
    while (self.mWanted > 0) : (self.mWanted -= 1) self.Forward(engine_context, world);
    //whoever goes back or forward does this (Timeline)
    try GameTick.BuildTree(world_type, engine_context);
}

/// To before the newest game step, or the oldest there is
fn Back(engine_context: *EngineContext, world: *WorldManager) void {
    const step = world.mClocks.mGameStep;
    while (world.mTimeline.Back(engine_context)) {
        if (world.mClocks.mGameStep < step) return;
    }
}

/// To after the next game step gone back over, or the newest there is: after the last one that is where the game was when it
/// was first stepped back
fn Forward(self: *const GameStepper, engine_context: *EngineContext, world: *WorldManager) void {
    const step = world.mClocks.mGameStep;
    while (world.mTimeline.Forward(engine_context)) {
        const now = world.mClocks.mGameStep;
        if (now > step and now < self.mNewestStep) return;
    }
}
