//! Presses showing at once, without waiting for the next tick (the project's Instant Presses, TickRates): a key or button
//! that goes down or up between two ticks takes the newest tick back, over its world's Timeline, and has GameTick run it
//! again with the press in its input. A frame draws the game on its way to where the newest tick left it, so the press shows
//! in the next one, things sliding on from where they were drawn (Core/DrawBlend.zig).
//!
//! The rule over all of it: no input is ever lost. Everything the player does is in exactly one tick that stays, in the order
//! it was done. A tick taken back hands all it had on to its rerun, and whenever there can't be one, or it wouldn't reach
//! the same (WhoHears: what was clicked was only made in the newest tick, a menu opened in it), the press waits for the next tick.
//!   - Only a pass of the loop with no tick due runs one again, so none has more to do than one with a tick has anyway
//!   - The mouse moving never does: it comes nearly every pass, and goes in the next tick
//!   - What can't be taken back, a sound heard (AudioManager.HoldTick) and quitting (WorldManager.QuitGame), waits until the
//!     tick can't be either: until the next one starts, or it is said not to be run again (Settle)
//!   - Whoever changes the world between ticks (the editor, on a game being played) has to say so (Forget), or going back
//!     would take that away
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const DrawBlend = @import("../Core/DrawBlend.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const TickInput = @import("../Inputs/TickInput.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const PortRef = ActionInput.PortRef;
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Player = @import("../ECSObjects/Player.zig");

const TickRerun = @This();

pub const empty: TickRerun = .{};

/// All the input the newest tick had
mTaken: TickInput = .empty,
/// That tick's number, null when it can't be run again
mTick: ?u64 = null,

pub fn Deinit(self: *TickRerun, keep_allocator: std.mem.Allocator) void {
    self.mTaken.Deinit(keep_allocator);
    self.* = .empty;
}

/// The newest tick isn't run again any more: a press waits for the next one. GameTick.Run settles it next pass (Settle)
pub fn Forget(self: *TickRerun) void {
    self.mTick = null;
}

/// Forget, and what waited for that happens: the sounds the tick started and stopped, and quitting
pub fn Settle(self: *TickRerun, engine_context: *EngineContext, world: *WorldManager) !void {
    self.Forget();
    try engine_context.mAudioManager.SettleTick(engine_context);
    if (!world.mQuitWaits) return;
    world.mQuitWaits = false;
    try world.QuitGame(engine_context);
}

/// Around a tick of `world`, a rerun too: with Instant Presses on, what it does that can't be taken back waits
pub fn Hold(engine_context: *EngineContext, world: *WorldManager) !void {
    if (!world.mClocks.Rates().mInstantPresses) return;
    try engine_context.mAudioManager.HoldTick(engine_context);
    world.mHoldsQuit = true;
}

pub fn EndHold(engine_context: *EngineContext, world: *WorldManager) void {
    engine_context.mAudioManager.EndHold();
    world.mHoldsQuit = false;
}

/// The next tick of `world` takes all of `input`, leaving it empty. It is mTaken from here. The one before is settled first
/// (Settle)
pub fn Take(self: *TickRerun, world: *const WorldManager, input: *TickInput) void {
    self.mTaken.Clear();
    std.mem.swap(TickInput, &self.mTaken, input);
    self.mTick = world.mClocks.mTick + 1;
}

/// If there is a press in `input` that the newest tick should have: takes that tick back, and adds the press and what came before
/// it to what the tick had. How the mouse moved stays in `input`. True if GameTick now has to run the tick again.
/// The world's tree has to be built after either way
pub fn TakeBack(self: *TickRerun, engine_context: *EngineContext, world: *WorldManager, input: *TickInput) !bool {
    if (!world.mClocks.Rates().mInstantPresses or !input.HasPress()) return false;
    if (self.mTick == null or self.mTick.? != world.mClocks.mTick) return false;
    const zone = Tracy.ZoneInit("TickRerun::TakeBack", @src());
    defer zone.Deinit();

    const heard_by = try WhoHears(engine_context, world, input);
    const timeline = &world.mTimeline;
    //drawn on from there whether it is run again or put back
    try DrawBlend.KeepDrawn(world);
    if (!timeline.mIsOn or !timeline.Back(engine_context)) {
        self.Forget();
        return false;
    }
    if (!std.mem.eql(u64, heard_by, try WhoHears(engine_context, world, input))) {
        _ = timeline.Forward(engine_context);
        self.Forget();
        return false;
    }
    try engine_context.mAudioManager.TakeBackTick(engine_context);
    world.mQuitWaits = false;
    try self.mTaken.TakePresses(engine_context.Keep(), input);
    return true;
}

/// Everything in `world` as it is now that what is in `input` is for, as numbers to compare: what the pointer is over, down
/// to its scripts, what has the keyboard, and the ports a key or button can press with the links on them. Rather more than would
/// hear it (a control whose modifiers aren't held, a port behind a menu): one too many only costs the wait for a tick
fn WhoHears(engine_context: *EngineContext, world: *WorldManager, input: *const TickInput) ![]const u64 {
    const zone = Tracy.ZoneInit("TickRerun::WhoHears", @src());
    defer zone.Deinit();
    const scratch_allocator = engine_context.Scratch();
    var links = LinksOn{ .mAllocator = scratch_allocator };
    const heard_by = &links.mHeardBy;

    const ui_manager = &world.mUIManager;
    for ([_]?Entity{ ui_manager.mFocusSystem.Focused(), ui_manager.mInputCaptureSystem.Waiting() }) |has_keyboard| {
        try heard_by.append(scratch_allocator, if (has_keyboard) |entity| entity.mID else Entity.NullObject);
    }
    for (ui_manager.mPopupSystem.OpenPopups()) |popup| try heard_by.append(scratch_allocator, popup.mPopup.mID);

    for (input.mEntries.items) |entry| {
        //where one entry's ends and the next one's begins
        try heard_by.append(scratch_allocator, std.math.maxInt(u64));
        switch (entry) {
            .Pointer => |pointer| {
                const target = pointer.mAt.Target orelse continue;
                if (!target.IsActive()) continue;
                const chain = try PointerSystem.EnabledChainOf(scratch_allocator, target);
                for (chain.items) |entity| {
                    try heard_by.append(scratch_allocator, entity.mID);
                    var scripts = entity.GetIterator(.Script);
                    while (scripts.next()) |script| try heard_by.append(scratch_allocator, script.mID);
                }
            },
            .Event => |event| {
                const button: ActionInput.Button = switch (event) {
                    .KeyboardPressed => |e| .{ .Key = e._InputCode },
                    .MousePressed => |e| .{ .Mouse = e._ButtonCode },
                    else => continue,
                };
                for (try ActionInput.CouldReach(world, scratch_allocator, button)) |port| {
                    try heard_by.append(scratch_allocator, NumberOf(port));
                    try links.mPorts.append(scratch_allocator, port);
                }
            },
            .Taken, .Paste => {},
        }
    }
    if (links.mPorts.items.len > 0) _ = try ScriptsProcessor.RunActionLinks(engine_context, world, &links);
    if (links.mIsOutOfMemory) return error.OutOfMemory;
    return heard_by.items;
}

fn NumberOf(port: PortRef) u64 {
    return switch (port) {
        inline else => |id| (@as(u64, @intFromEnum(port)) << 32) | id,
    };
}

/// Picks no link to run (ScriptsProcessor.RunActionLinks), but notes each that is on one of the ports
const LinksOn = struct {
    mAllocator: std.mem.Allocator,
    mPorts: std.ArrayList(PortRef) = .empty,
    mHeardBy: std.ArrayList(u64) = .empty,
    mIsOutOfMemory: bool = false,

    pub fn PlayerFor(self: *LinksOn, script_id: u32, port: PortRef) ?Player {
        for (self.mPorts.items) |heard| {
            if (!heard.Eql(port)) continue;
            self.mHeardBy.appendSlice(self.mAllocator, &.{ script_id, NumberOf(port) }) catch {
                self.mIsOutOfMemory = true;
            };
            break;
        }
        return null;
    }
};

//----------------the Timeline's entry a tick, for a program that has no other use for it----------------

/// Before a tick of a built game's world: writes down what it does, so it can be taken back. Nothing with the setting off
pub fn BeginEntry(engine_context: *EngineContext, world: *WorldManager) !void {
    if (!world.mClocks.Rates().mInstantPresses) return;
    if (!world.mTimeline.mIsOn) try world.mTimeline.Start(engine_context);
    world.mTimeline.Begin(engine_context);
}

/// After it. Only the newest tick is ever taken back
pub fn EndEntry(engine_context: *EngineContext, world: *WorldManager) !void {
    const timeline = &world.mTimeline;
    if (!timeline.mIsOpen) return;
    try timeline.End(engine_context);
    timeline.DropOldest(engine_context, timeline.mDone - 1);
}
