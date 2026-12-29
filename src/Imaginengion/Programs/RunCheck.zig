//! Whether a game plays out the same twice: `zig build rungame -Dcheckruns` in the project's folder. The game is run four
//! times, each a fresh start of it, with the same input, and its world is compared after every tick (Core/RunLog.zig):
//!   - the first makes the input up, from a fixed seed: the keys and buttons its players have controls for, and clicks on
//!     what has a script for them. It writes that and what the world was after each tick into a file
//!   - the second plays that input back, with its passes of the loop falling differently against the ticks as they would
//!     on a faster or slower machine, and says what came out differently first
//!   - the third does what the second does with the world's Timeline on (Core/Timeline.zig), an entry a tick. After every tick
//!     it goes back one and forward one, and the world has to be what it was before the tick and after it. Now and then it
//!     goes back a second and plays that again, which has to come out as it did
//!   - the fourth has every press come too late for its tick, as most do when somebody plays (TickRerun): each tick is first
//!     run with nothing pressed, and in a later pass taken back and run again with what the player did in it, which has to come
//!     out as in the first run. A press that has to wait for the next tick gets it all the same here, or the game would go
//!     another way than the first run's: the check takes the tick back itself and has it run with the press from the start
//! All also see that nothing is made or deleted in the world between two ticks, and say how long a tick took. The third says
//! what the Timeline takes too, the fourth what running a tick again does.
//! The game's random numbers start from the first run's seed in all (WorldRandom), which is written in the file: it is part
//! of what a run starts from, like its scene.
//! They go as fast as the machine can. The real keyboard and mouse do nothing meanwhile, and the game can't quit itself.
//! Without -Dcheckruns none of this is compiled in, and a game built with it but started without `record`, `compare`,
//! `goback` or `rerun` plays as always.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const WorldHash = @import("../Core/WorldHash.zig");
const RunLog = @import("../Core/RunLog.zig");
const GameTick = @import("GameTick.zig");
const TickRerun = @import("TickRerun.zig");
const TickInput = @import("../Inputs/TickInput.zig");
const InputEnums = @import("../Inputs/InputEnums.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Player = @import("../ECSObjects/Player.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const NameComponent = EntityComponents.NameComponent;

const RunCheck = @This();

/// Whether the game was built with -Dcheckruns
pub const enabled = @import("game_build_options").checkruns;

const DEFAULT_TICKS: u32 = 3600;
/// What the made up input and the game's own random numbers start from, if the first run isn't given another
const SEED: u64 = 0x1A6E;
/// How long the second run's passes are, over and over: about 240, 100, 37 and 61 a second
const UNEVEN_PASSES = [_]f32{ 1.0 / 240.0, 1.0 / 240.0, 1.0 / 100.0, 1.0 / 37.0, 1.0 / 61.0 };
/// How long the fourth run's are, in ticks. All under half of one, so there is always a pass with no tick due before the next tick
const SHORT_PASSES = [_]f32{ 0.3, 0.45, 0.2, 0.48 };
/// The most differences shown
const SHOWN = 30;

/// The third run: how many ticks it goes back and plays again, how many there are between one time and the next on average,
/// and how many the Timeline keeps, which is what its memory is given for
const PLAYED_AGAIN = 60;
const TICKS_BETWEEN = 150;
const KEPT = 600;

const Mode = enum { Off, Record, Compare, GoBack, Rerun };

/// What the fourth run does with the tick that runs next
const Turn = enum {
    /// a new one, with nothing pressed
    Without,
    /// that one again, with its presses
    Again,
    /// its presses had to wait: it was taken back, and is run as if new with them in it
    With,
};

/// What a world was after a tick
const State = struct {
    mArena: std.heap.ArenaAllocator,
    /// null before there is one
    mTick: ?u64 = null,
    mEntries: []const WorldHash.Entry = &.{},
};

/// How long something took each time, in nanoseconds
const Times = struct {
    mTimes: std.ArrayList(u32) = .empty,

    fn Add(self: *Times, keep_allocator: std.mem.Allocator, time: i96) !void {
        try self.mTimes.append(keep_allocator, std.math.lossyCast(u32, time));
    }

    pub fn format(self: Times, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const times = self.mTimes.items;
        if (times.len == 0) return writer.writeAll("never");
        std.mem.sort(u32, times, {}, std.sort.asc(u32));
        var sum: f64 = 0;
        for (times) |time| sum += @floatFromInt(time);
        try writer.print("{d:.1} us (half under {d:.1}, 99 of 100 under {d:.1})", .{ sum / @as(f64, @floatFromInt(times.len)) / 1000, Us(times[times.len / 2]), Us(times[times.len * 99 / 100]) });
    }

    fn Us(time: u32) f64 {
        return @as(f64, @floatFromInt(time)) / 1000;
    }
};

/// One thing the player does, as it is kept in the file
const Act = extern struct {
    mTick: u32,
    mKind: Kind,
    _Pad: [3]u8 = .{ 0, 0, 0 },
    /// a key's or mouse button's code, or the entity clicked
    mCode: u32,

    const Kind = enum(u8) { KeyDown, KeyUp, MouseDown, MouseUp, Click };
};

const Header = extern struct {
    mMagic: [8]u8 = "IMRUNS02".*,
    mTicks: u32,
    mActs: u32,
    mRecords: u64,
    mSeed: u64,
};

mMode: Mode = .Off,
mFile: []const u8 = "",
mTicks: u32 = DEFAULT_TICKS,
mPass: usize = 0,
mDone: bool = false,
mSeed: u64 = SEED,
/// What the input is made up with
mRandom: std.Random.DefaultPrng = .init(SEED),
/// What the player does over the run, and how much of it has been done
mActs: std.ArrayList(Act) = .empty,
mActed: usize = 0,
/// The buttons down now
mHeld: std.ArrayList(Act) = .empty,
mInput: TickInput = .empty,
mLog: RunLog = .empty,
/// Which objects there were after the last tick (WorldHash.HashIDs), null before the first, and after how many ticks something
/// was made or deleted before the next began
mIDsAfterTick: ?u64 = null,
mBetweenTicks: usize = 0,
/// How long a tick took, without what is done around it here, and when the one running started
mTickTimes: Times = .{},
mTickStart: i96 = 0,
/// The third run's: what the world was after each of the last ticks, by the tick's number around and around, the furthest
/// tick there has been, how many were played again, and how long the Timeline took and what it held
mStates: []State = &.{},
mFurthest: u32 = 0,
mPlayedAgain: usize = 0,
mBeginTimes: Times = .{},
mEndTimes: Times = .{},
mBackTimes: Times = .{},
mForwardTimes: Times = .{},
mHeldMost: i64 = 0,
mHeldSum: i64 = 0,
mHeldCount: i64 = 0,
/// The fourth run's: what runs next and what ran in this pass, if anything did, whether that has a real press, what the world was
/// with nothing pressed (HashAll), and how many ticks' presses changed it and how many had to wait
mTurn: Turn = .Without,
mRan: ?Turn = null,
mIsPressed: bool = false,
mWithoutHash: u64 = 0,
mPressed: usize = 0,
mPressesMattered: usize = 0,
mPressesWaited: usize = 0,
/// How long the game took in a pass (GameTick.Run) with no tick, with a tick, and with one run again for a press. mPassStart is when
/// this pass's started, moved on by what was done here
mEmptyPassTimes: Times = .{},
mTickPassTimes: Times = .{},
mRerunPassTimes: Times = .{},
mPassStart: i96 = 0,

/// Before the game starts, which then keeps the seed it gets here. `args` are the game's after its project file:
/// `record <file> [ticks] [seed]`, `compare <file>`, `goback <file>` or `rerun <file>`. Anything else is a game played as always
pub fn Start(self: *RunCheck, engine_context: *EngineContext, args: []const []const u8) !void {
    if (args.len < 2) return;
    const keep_allocator = engine_context.Keep();
    const modes = std.StaticStringMap(Mode).initComptime(.{ .{ "record", .Record }, .{ "compare", .Compare }, .{ "goback", .GoBack }, .{ "rerun", .Rerun } });
    self.mMode = modes.get(args[0]) orelse return;
    self.mFile = try keep_allocator.dupe(u8, args[1]);
    const world = &engine_context.mGameWorld;
    if (self.mMode == .Record) {
        if (args.len > 2) self.mTicks = try std.fmt.parseInt(u32, args[2], 10);
        if (args.len > 3) self.mSeed = try std.fmt.parseInt(u64, args[3], 10);
        self.mRandom = .init(self.mSeed);
        world.mRandom.Start(self.mSeed, &world.mClocks);
        return;
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(engine_context.Io(), self.mFile, keep_allocator, .unlimited);
    defer keep_allocator.free(bytes);
    if (bytes.len < @sizeOf(Header)) return error.NotARunFile;
    const header = std.mem.bytesToValue(Header, bytes[0..@sizeOf(Header)]);
    const acts_len = header.mActs * @sizeOf(Act);
    if (!std.mem.eql(u8, &header.mMagic, &(Header{ .mTicks = 0, .mActs = 0, .mRecords = 0, .mSeed = 0 }).mMagic) or
        bytes.len != @sizeOf(Header) + acts_len + header.mRecords * @sizeOf(RunLog.Record)) return error.NotARunFile;
    self.mTicks = header.mTicks;
    self.mSeed = header.mSeed;
    world.mRandom.Start(self.mSeed, &world.mClocks);
    try self.mActs.resize(keep_allocator, header.mActs);
    @memcpy(std.mem.sliceAsBytes(self.mActs.items), bytes[@sizeOf(Header)..][0..acts_len]);
    try self.mLog.mRecords.resize(keep_allocator, @intCast(header.mRecords));
    @memcpy(std.mem.sliceAsBytes(self.mLog.mRecords.items), bytes[@sizeOf(Header) + acts_len ..]);
    if (self.mMode == .Compare) return;
    //also for a project that has it off
    if (self.mMode == .Rerun) engine_context.mTickRates.SetInstantPresses(true);
    self.mRandom = .init(self.mSeed);
    self.mStates = try keep_allocator.alloc(State, PLAYED_AGAIN + 2);
    for (self.mStates) |*state| state.* = .{ .mArena = .init(keep_allocator) };
}

pub fn Deinit(self: *RunCheck, keep_allocator: std.mem.Allocator) void {
    keep_allocator.free(self.mFile);
    self.mActs.deinit(keep_allocator);
    self.mHeld.deinit(keep_allocator);
    self.mInput.Deinit(keep_allocator);
    self.mLog.Deinit(keep_allocator);
    for (self.mStates) |*state| state.mArena.deinit();
    keep_allocator.free(self.mStates);
    for ([_]*Times{ &self.mTickTimes, &self.mBeginTimes, &self.mEndTimes, &self.mBackTimes, &self.mForwardTimes, &self.mEmptyPassTimes, &self.mTickPassTimes, &self.mRerunPassTimes }) |times| times.mTimes.deinit(keep_allocator);
    self.* = .{};
}

pub fn IsOn(self: *const RunCheck) bool {
    return self.mMode != .Off;
}

/// How long the pass starting now counts as, in place of how long the last one took
pub fn PassSeconds(self: *RunCheck, engine_context: *const EngineContext) f32 {
    if (self.mMode == .Record) return 1.0 / 60.0;
    defer self.mPass += 1;
    if (self.mMode == .Rerun) return SHORT_PASSES[self.mPass % SHORT_PASSES.len] * engine_context.mTickRates.mRates.StepSeconds();
    return UNEVEN_PASSES[self.mPass % UNEVEN_PASSES.len];
}

/// What the player did since the last pass, into `input` in place of what the real one did: nothing, but in the fourth run what they
/// did in the tick that just ran without it
pub fn GatherInput(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager, input: *TickInput) !void {
    input.Clear();
    self.mIsPressed = false;
    if (self.mMode != .Rerun or self.mTurn == .Without) return;
    if (self.mTurn == .Again) try self.CheckIDs(engine_context, world);
    const tick: u32 = @intCast(world.mClocks.mTick + @intFromBool(self.mTurn == .With));
    self.ActAgainAfter(tick - 1);
    try self.AddActs(engine_context, world, input, tick);
    self.mIsPressed = input.mEntries.items.len > 0;
    //every tick is run again, for a key that does nothing if there is no other
    if (!self.mIsPressed) try input.mEntries.append(engine_context.Keep(), .{ .Event = .{ .KeyboardReleased = .{ ._InputCode = .UNKNOWN } } });
}

/// The input for the tick `world` is in, in place of `taken`, what the tick has: the fourth run's has been in there all along
/// (GatherInput)
pub fn InputForTick(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager, taken: *const TickInput) !*const TickInput {
    if (self.mMode == .Rerun) return taken;
    const tick: u32 = @intCast(world.mClocks.mTick);
    if (self.mMode == .Record) try self.MakeUp(engine_context, world, tick);
    self.mInput.Clear();
    try self.AddActs(engine_context, world, &self.mInput, tick);
    return &self.mInput;
}

/// The player does all of what they did after `tick` again
fn ActAgainAfter(self: *RunCheck, tick: u32) void {
    while (self.mActed > 0 and self.mActs.items[self.mActed - 1].mTick > tick) self.mActed -= 1;
}

/// Adds what the player did up to and in `tick` to `input`
fn AddActs(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager, input: *TickInput, tick: u32) !void {
    const keep_allocator = engine_context.Keep();
    while (self.mActed < self.mActs.items.len and self.mActs.items[self.mActed].mTick <= tick) : (self.mActed += 1) {
        const act = self.mActs.items[self.mActed];
        const entries = &input.mEntries;
        switch (act.mKind) {
            .KeyDown => try entries.append(keep_allocator, .{ .Event = .{ .KeyboardPressed = .{ ._InputCode = @enumFromInt(act.mCode), ._Repeat = 0 } } }),
            .KeyUp => try entries.append(keep_allocator, .{ .Event = .{ .KeyboardReleased = .{ ._InputCode = @enumFromInt(act.mCode) } } }),
            .MouseDown => try entries.append(keep_allocator, .{ .Event = .{ .MousePressed = .{ ._ButtonCode = @enumFromInt(act.mCode) } } }),
            .MouseUp => try entries.append(keep_allocator, .{ .Event = .{ .MouseReleased = .{ ._ButtonCode = @enumFromInt(act.mCode) } } }),
            .Click => {
                try input.AddPointer(keep_allocator, .{ .mAt = .{ .Target = world.GetEntity(act.mCode) }, .mOverGame = true });
                try entries.append(keep_allocator, .{ .Event = .{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } } });
                try entries.append(keep_allocator, .{ .Event = .{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } } });
                try entries.append(keep_allocator, .{ .Event = .{ .MouseClicked = .{ ._ButtonCode = .BUTTON_LEFT, ._MouseX = 0, ._MouseY = 0, ._Clicks = 1 } } });
                try input.AddPointer(keep_allocator, .{ .mOverGame = true });
            },
        }
    }
}

/// Something the player does this tick, or most often nothing: a button one of its controls has goes down or up, or
/// something with a script for it is clicked
fn MakeUp(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager, tick: u32) !void {
    const keep_allocator = engine_context.Keep();
    const scratch_allocator = engine_context.Scratch();
    const random = self.mRandom.random();
    if (random.uintLessThan(u32, 10) != 0) return;
    if (random.uintLessThan(u32, 8) == 0) {
        const scripts = try world.GetEntityGroup(scratch_allocator, .{ .Component = EntityComponents.OnPointerEventScript });
        if (scripts.items.len == 0) return;
        const script = world.GetEntity(scripts.items[random.uintLessThan(usize, scripts.items.len)]);
        const target = script.GetParent() orelse return;
        return try self.mActs.append(keep_allocator, .{ .mTick = tick, .mKind = .Click, .mCode = target.mID });
    }

    const controls = try world.GetPlayerGroup(scratch_allocator, .{ .Component = PlayerComponents.ControlComponent });
    if (controls.items.len == 0) return;
    const control = world.GetPlayer(controls.items[random.uintLessThan(usize, controls.items.len)]);
    var act: Act = switch (control.GetComponent(PlayerComponents.ControlComponent).?.mInput.mButton) {
        .None => return,
        .Key => |key| .{ .mTick = tick, .mKind = .KeyDown, .mCode = @intCast(@intFromEnum(key)) },
        .Mouse => |button| .{ .mTick = tick, .mKind = .MouseDown, .mCode = @intCast(@intFromEnum(button)) },
    };
    for (self.mHeld.items, 0..) |held, i| {
        if (held.mKind != act.mKind or held.mCode != act.mCode) continue;
        _ = self.mHeld.swapRemove(i);
        act.mKind = if (act.mKind == .KeyDown) .KeyUp else .MouseUp;
        return try self.mActs.append(keep_allocator, act);
    }
    try self.mHeld.append(keep_allocator, act);
    try self.mActs.append(keep_allocator, act);
}

fn Now(engine_context: *EngineContext) i96 {
    return std.Io.Timestamp.now(engine_context.Io(), .awake).toNanoseconds();
}

/// The game's part of a pass of the loop is about to run (GameTick.Run)
pub fn BeforeTicks(self: *RunCheck, engine_context: *EngineContext) void {
    self.mRan = null;
    self.mPassStart = Now(engine_context);
}

/// It is over. In the fourth run the newest tick may have been meant to run again and hasn't
pub fn AfterTicks(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !void {
    if (self.mMode != .Rerun) return;
    const took = Now(engine_context) - self.mPassStart;
    const keep_allocator = engine_context.Keep();
    if (self.mRan) |ran| switch (ran) {
        .Without => try self.mTickPassTimes.Add(keep_allocator, took),
        .Again => if (self.mIsPressed) try self.mRerunPassTimes.Add(keep_allocator, took),
        .With => {},
    } else if (self.mTurn != .Again) {
        try self.mEmptyPassTimes.Add(keep_allocator, took);
    } else {
        if (self.mIsPressed) self.mPressesWaited += 1;
        if (!world.mTimeline.Back(engine_context)) return error.CantGoBack;
        try GameTick.BuildTree(.Game, engine_context);
        self.mTurn = .With;
    }
}

/// A tick is about to start in `world`
pub fn BeforeTick(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !void {
    const start_check = Now(engine_context);
    const last_tick = world.mClocks.mTick;
    //one taken back has left the ids it made to be handed out again, which isn't what the last one left
    if (self.mTurn == .Without) try self.CheckIDs(engine_context, world);
    if (self.mMode == .Rerun) {
        if (self.mTurn == .Without) try self.Keep(world, last_tick) else try self.ExpectState(engine_context, world, last_tick, "the one after it taken back for a press");
        self.mPassStart += Now(engine_context) - start_check;
        try TickRerun.BeginEntry(engine_context, world);
    }
    if (self.mMode == .GoBack) {
        const timeline = &world.mTimeline;
        if (!timeline.mIsOn) try timeline.Start(engine_context);
        //the first, or a script came in between two ticks and dropped the entries: going back leads to what is here now
        if (timeline.mDone == 0) try self.Keep(world, world.mClocks.mTick);
        const start = Now(engine_context);
        timeline.Begin(engine_context);
        try self.mBeginTimes.Add(engine_context.Keep(), Now(engine_context) - start);
    }
    self.mTickStart = Now(engine_context);
}

/// Nothing may have been made or deleted in `world` since its newest tick: what takes or frees an id between ticks does it by the
/// frame rate, and the game's next objects get other ids
fn CheckIDs(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !void {
    const after = self.mIDsAfterTick orelse return;
    if (after == try WorldHash.HashIDs(engine_context.Scratch(), world)) return;
    if (self.mBetweenTicks == 0) std.log.err("Check runs: something was made or deleted in the world after tick {d}, before the next", .{world.mClocks.mTick});
    self.mBetweenTicks += 1;
}

fn StateOf(self: *const RunCheck, tick: u64) *State {
    return &self.mStates[tick % self.mStates.len];
}

/// Keeps what `world` is now, as after `tick`
fn Keep(self: *RunCheck, world: *WorldManager, tick: u64) !void {
    const state = self.StateOf(tick);
    state.mTick = null;
    _ = state.mArena.reset(.retain_capacity);
    state.mEntries = try WorldHash.Gather(state.mArena.allocator(), world);
    state.mTick = tick;
}

/// `world` has to be what it was after `tick`. `how` it came to be there is for saying it isn't
fn ExpectState(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager, tick: u64, how: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(engine_context.Keep());
    defer arena.deinit();
    const was = self.StateOf(tick);
    std.debug.assert(was.mTick == tick);
    const now = try WorldHash.Gather(arena.allocator(), world);
    var before: std.AutoHashMapUnmanaged(WorldHash.Key, WorldHash.Entry) = .empty;
    for (was.mEntries) |entry| try before.put(arena.allocator(), entry.mKey, entry);
    var differences: usize = 0;
    for (now) |entry| {
        const other = before.fetchRemove(entry.mKey);
        if (other != null and other.?.value.mHash == entry.mHash) continue;
        self.SayState(world, tick, how, entry, if (other == null) "wasn't there" else "was different", &differences);
    }
    var missing = before.valueIterator();
    while (missing.next()) |entry| self.SayState(world, tick, how, entry.*, "is gone", &differences);
    if (differences == 0) return;
    std.log.err("Check runs: {d} differences in all", .{differences});
    return error.WentBackWrong;
}

fn SayState(_: *RunCheck, world: *WorldManager, tick: u64, how: []const u8, entry: WorldHash.Entry, what: []const u8, count: *usize) void {
    if (count.* == 0) std.log.err("Check runs: the world isn't what it was after tick {d}, {s}:", .{ tick, how });
    count.* += 1;
    if (count.* > SHOWN) return;
    std.log.err("  {s} {d}{s}, {s} {s} {s}", .{ @tagName(entry.mKey.mKind), entry.mKey.mID, NameOf(world, entry.mKey), entry.mComponent, entry.mField, what });
}

/// The third run's part of AfterTick, the tick's entry having ended: back one and forward one, and now and then back a second,
/// from where the game goes on. False when that tick had been played before
fn GoOver(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager, tick: u32) !bool {
    const keep_allocator = engine_context.Keep();
    const timeline = &world.mTimeline;
    const is_new = tick > self.mFurthest;
    if (is_new) {
        self.mFurthest = tick;
        try self.Keep(world, tick);
        timeline.DropOldest(engine_context, timeline.mDone -| KEPT);
        if (timeline.mDone == KEPT) {
            const held = timeline.mMemory.Totals().Bytes();
            self.mHeldMost = @max(self.mHeldMost, held);
            self.mHeldSum += held;
            self.mHeldCount += 1;
        }
    } else {
        self.mPlayedAgain += 1;
        try self.ExpectState(engine_context, world, tick, "that tick played again");
    }

    const start = Now(engine_context);
    if (!timeline.Back(engine_context)) return error.CantGoBack;
    const back = Now(engine_context);
    try self.mBackTimes.Add(keep_allocator, back - start);
    try self.ExpectState(engine_context, world, tick - 1, "gone back to from the one after");
    const forward = Now(engine_context);
    if (!timeline.Forward(engine_context)) return error.CantGoForward;
    try self.mForwardTimes.Add(keep_allocator, Now(engine_context) - forward);
    try self.ExpectState(engine_context, world, tick, "gone forward to from the one before");

    if (is_new and tick < self.mTicks and timeline.mDone >= PLAYED_AGAIN and self.mRandom.random().uintLessThan(u32, TICKS_BETWEEN) == 0) {
        for (0..PLAYED_AGAIN) |_| {
            if (!timeline.Back(engine_context)) return error.CantGoBack;
        }
        try self.ExpectState(engine_context, world, tick - PLAYED_AGAIN, "gone back to from a second later");
        self.ActAgainAfter(tick - PLAYED_AGAIN);
    }
    //whoever goes back or forward does this (Timeline)
    try GameTick.BuildTree(.Game, engine_context);
    return is_new;
}

/// The fourth run's part of AfterTick, `entries` being what the world is now. True if the tick had its presses
fn HadPresses(self: *RunCheck, tick: u32, entries: []const WorldHash.Entry) !bool {
    const turn = self.mTurn;
    self.mRan = turn;
    if (turn == .Without) {
        self.mFurthest = tick;
        self.mWithoutHash = HashAll(entries);
        self.mTurn = .Again;
        return false;
    }
    if (tick != self.mFurthest) return error.WrongTickAgain;
    if (self.mIsPressed) {
        self.mPressed += 1;
        if (HashAll(entries) != self.mWithoutHash) self.mPressesMattered += 1;
    }
    self.mTurn = .Without;
    return true;
}

/// All of a world's state in one number, whatever order it is in
fn HashAll(entries: []const WorldHash.Entry) u64 {
    var all: u64 = 0;
    for (entries) |entry| {
        var hash = std.hash.Wyhash.init(entry.mHash);
        std.hash.autoHash(&hash, entry.mKey);
        all +%= hash.final();
    }
    return all;
}

/// The tick `world` was in is over: writes down what it left, or holds it against the first run's. After the last one the
/// file is written, or the differences are said
pub fn AfterTick(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("RunCheck::AfterTick", @src());
    defer zone.Deinit();
    const keep_allocator = engine_context.Keep();
    const tick: u32 = @intCast(world.mClocks.mTick);
    const tick_end = Now(engine_context);
    try self.mTickTimes.Add(keep_allocator, tick_end - self.mTickStart);
    if (self.mMode == .GoBack) {
        try world.mTimeline.End(engine_context);
        try self.mEndTimes.Add(keep_allocator, Now(engine_context) - tick_end);
    }
    if (self.mMode == .Rerun) try TickRerun.EndEntry(engine_context, world);
    const start_check = Now(engine_context);
    defer self.mPassStart += Now(engine_context) - start_check;
    //of its own: a run goes on far longer than a pass's scratch is meant for
    var arena = std.heap.ArenaAllocator.init(keep_allocator);
    defer arena.deinit();
    const entries = try WorldHash.Gather(arena.allocator(), world);
    switch (self.mMode) {
        .Off => return,
        .Record => try self.mLog.Add(keep_allocator, tick, entries),
        .Compare => try self.mLog.Compare(keep_allocator, tick, entries),
        .GoBack => if (try self.GoOver(engine_context, world, tick)) try self.mLog.Compare(keep_allocator, tick, entries),
        .Rerun => if (try self.HadPresses(tick, entries)) try self.mLog.Compare(keep_allocator, tick, entries),
    }
    self.mIDsAfterTick = try WorldHash.HashIDs(arena.allocator(), world);
    if (tick < self.mTicks or self.mTurn == .Again) return;
    self.mDone = true;
    engine_context.mIsRunning = false;
    if (self.mBetweenTicks > 0) {
        std.log.err("Check runs: that happened after {d} of {d} ticks", .{ self.mBetweenTicks, self.mTicks });
        return error.MadeBetweenTicks;
    }
    std.log.info("Check runs: a tick took {f}", .{self.mTickTimes});
    if (self.mMode == .Record) return try self.WriteFile(engine_context);
    if (self.mMode == .GoBack) self.SayTimeline();
    if (self.mMode == .Rerun) self.SayReruns();
    try self.Report(engine_context, world);
}

fn SayTimeline(self: *const RunCheck) void {
    std.log.info("Check runs: went back and forward over every tick, and played {d} of them again, all as they were", .{self.mPlayedAgain});
    std.log.info("Check runs: the Timeline's begin {f}, end {f}", .{ self.mBeginTimes, self.mEndTimes });
    std.log.info("Check runs: back one {f}, forward one {f}", .{ self.mBackTimes, self.mForwardTimes });
    if (self.mHeldCount == 0) return;
    const mean = @divTrunc(self.mHeldSum, self.mHeldCount);
    std.log.info("Check runs: the last {d} ticks took {d} KB on average and {d} KB at most", .{ KEPT, @divTrunc(mean, 1024), @divTrunc(self.mHeldMost, 1024) });
}

fn SayReruns(self: *const RunCheck) void {
    std.log.info("Check runs: every tick was first run without its presses. Of the {d} with any, {d} came out different with them, and {d} had to wait for the next tick", .{ self.mPressed, self.mPressesMattered, self.mPressesWaited });
    std.log.info("Check runs: the game's part of a pass took, with no tick {f}", .{self.mEmptyPassTimes});
    std.log.info("Check runs:   with a tick {f}", .{self.mTickPassTimes});
    std.log.info("Check runs:   with one run again for a press {f}", .{self.mRerunPassTimes});
}

fn WriteFile(self: *const RunCheck, engine_context: *EngineContext) !void {
    var bytes: std.ArrayList(u8) = .empty;
    const keep_allocator = engine_context.Keep();
    defer bytes.deinit(keep_allocator);
    const header = Header{ .mTicks = self.mTicks, .mActs = @intCast(self.mActs.items.len), .mRecords = self.mLog.mRecords.items.len, .mSeed = self.mSeed };
    try bytes.appendSlice(keep_allocator, std.mem.asBytes(&header));
    try bytes.appendSlice(keep_allocator, std.mem.sliceAsBytes(self.mActs.items));
    try bytes.appendSlice(keep_allocator, std.mem.sliceAsBytes(self.mLog.mRecords.items));
    try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = self.mFile, .data = bytes.items });
    std.log.info("Check runs: the first run is written down, {d} ticks with {d} presses, releases and clicks", .{ self.mTicks, self.mActs.items.len });
}

fn Report(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !void {
    const differences = self.mLog.Differences();
    if (differences.len == 0) {
        return std.log.info("Check runs: both runs were the same after every one of {d} ticks, with {d} presses, releases and clicks", .{ self.mTicks, self.mActs.items.len });
    }
    std.log.err("Check runs: the two runs differ, first after tick {d} of {d}. The first time each thing did, earliest first:", .{ differences[0].mTick, self.mTicks });
    var shown: usize = 0;
    var at: usize = 0;
    while (at < differences.len) {
        const difference = differences[at];
        const key = difference.mKey;
        //the fields of one component that went at once, on one line
        var fields: std.ArrayList(u8) = .empty;
        defer fields.deinit(engine_context.Keep());
        while (at < differences.len) : (at += 1) {
            const next = differences[at];
            if (next.mTick != difference.mTick or next.mWhat != difference.mWhat or next.mKey.mKind != key.mKind or
                next.mKey.mComponent != key.mComponent or next.mKey.mID != key.mID or !std.mem.eql(u8, next.mComponent, difference.mComponent)) break;
            if (next.mField.len > 0) try fields.print(engine_context.Keep(), "{s}{s}", .{ if (fields.items.len > 0) ", " else " (", next.mField });
        }
        if (fields.items.len > 0) try fields.append(engine_context.Keep(), ')');
        shown += 1;
        if (shown > SHOWN) continue;
        std.log.err("  tick {d}: {s} {d}{s}, {s}{s} {s}", .{
            difference.mTick,
            @tagName(key.mKind),
            key.mID,
            NameOf(world, key),
            difference.mComponent,
            fields.items,
            switch (difference.mWhat) {
                .Value => "is different",
                .Extra => "is only in the second run",
                .Missing => "was only in the first run",
            },
        });
    }
    if (shown > SHOWN) std.log.err("  and {d} more", .{shown - SHOWN});
    return error.RunsDiffer;
}

/// ` "Pipe"` for an object that is still there and has a name, a script child's the name of what it is on
fn NameOf(world: *WorldManager, key: WorldHash.Key) []const u8 {
    const Local = struct {
        var buffer: [96]u8 = undefined;
    };
    const name: []const u8 = switch (key.mKind) {
        .Entity => blk: {
            var entity = world.GetEntity(key.mID);
            if (!entity.IsActive()) return "";
            if (!entity.HasComponent(NameComponent)) entity = entity.GetParent() orelse return "";
            break :blk (entity.GetComponent(NameComponent) orelse return "").mName.items;
        },
        else => return "",
    };
    return std.fmt.bufPrint(&Local.buffer, " \"{s}\"", .{name[0..@min(name.len, 80)]}) catch "";
}
