//! Whether a game plays out the same twice: `zig build rungame -Dcheckruns` in the project's folder. The game is run two
//! times, each a fresh start of it, with the same input, and its world is compared after every tick (Core/RunLog.zig):
//!   - the first makes the input up, from a fixed seed: the keys and buttons its players have controls for, and clicks on
//!     what has a script for them. It writes that and what the world was after each tick into a file
//!   - the second plays that input back, with its passes of the loop falling differently against the ticks as they would
//!     on a faster or slower machine, and says what came out differently first
//! Both also see that nothing is made or deleted in the world between two ticks.
//! The game's random numbers start from the first run's seed in both (WorldRandom), which is written in the file: it is part
//! of what a run starts from, like its scene.
//! Both go as fast as the machine can. The real keyboard and mouse do nothing meanwhile, and the game can't quit itself.
//! Without -Dcheckruns none of this is compiled in, and a game built with it but started without `record` or `compare`
//! plays as always.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const WorldHash = @import("../Core/WorldHash.zig");
const RunLog = @import("../Core/RunLog.zig");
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
/// The most differences shown
const SHOWN = 30;

const Mode = enum { Off, Record, Compare };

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

/// Before the game starts, which then keeps the seed it gets here. `args` are the game's after its project file:
/// `record <file> [ticks] [seed]`, or `compare <file>`. Anything else is a game played as always
pub fn Start(self: *RunCheck, engine_context: *EngineContext, args: []const []const u8) !void {
    if (args.len < 2) return;
    const keep_allocator = engine_context.Keep();
    self.mMode = if (std.mem.eql(u8, args[0], "record")) .Record else if (std.mem.eql(u8, args[0], "compare")) .Compare else return;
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
}

pub fn Deinit(self: *RunCheck, keep_allocator: std.mem.Allocator) void {
    keep_allocator.free(self.mFile);
    self.mActs.deinit(keep_allocator);
    self.mHeld.deinit(keep_allocator);
    self.mInput.Deinit(keep_allocator);
    self.mLog.Deinit(keep_allocator);
    self.* = .{};
}

pub fn IsOn(self: *const RunCheck) bool {
    return self.mMode != .Off;
}

/// How long the pass starting now counts as, in place of how long the last one took
pub fn PassSeconds(self: *RunCheck) f32 {
    if (self.mMode == .Record) return 1.0 / 60.0;
    defer self.mPass += 1;
    return UNEVEN_PASSES[self.mPass % UNEVEN_PASSES.len];
}

/// The input for the tick `world` is in, in place of the real one
pub fn InputForTick(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !*const TickInput {
    const keep_allocator = engine_context.Keep();
    const tick: u32 = @intCast(world.mClocks.mTick);
    //nothing of the tick has run yet. What takes or frees an id between ticks does it by the frame rate, and the game's next
    //objects get other ids
    if (self.mIDsAfterTick) |after| {
        if (after != try WorldHash.HashIDs(engine_context.Scratch(), world)) {
            if (self.mBetweenTicks == 0) std.log.err("Check runs: something was made or deleted in the world between ticks {d} and {d}", .{ tick - 1, tick });
            self.mBetweenTicks += 1;
        }
    }
    if (self.mMode == .Record) try self.MakeUp(engine_context, world, tick);
    self.mInput.Clear();
    while (self.mActed < self.mActs.items.len and self.mActs.items[self.mActed].mTick <= tick) : (self.mActed += 1) {
        const act = self.mActs.items[self.mActed];
        const entries = &self.mInput.mEntries;
        switch (act.mKind) {
            .KeyDown => try entries.append(keep_allocator, .{ .Event = .{ .KeyboardPressed = .{ ._InputCode = @enumFromInt(act.mCode), ._Repeat = 0 } } }),
            .KeyUp => try entries.append(keep_allocator, .{ .Event = .{ .KeyboardReleased = .{ ._InputCode = @enumFromInt(act.mCode) } } }),
            .MouseDown => try entries.append(keep_allocator, .{ .Event = .{ .MousePressed = .{ ._ButtonCode = @enumFromInt(act.mCode) } } }),
            .MouseUp => try entries.append(keep_allocator, .{ .Event = .{ .MouseReleased = .{ ._ButtonCode = @enumFromInt(act.mCode) } } }),
            .Click => {
                try self.mInput.AddPointer(keep_allocator, .{ .mAt = .{ .Target = world.GetEntity(act.mCode) }, .mOverGame = true });
                try entries.append(keep_allocator, .{ .Event = .{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } } });
                try entries.append(keep_allocator, .{ .Event = .{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } } });
                try entries.append(keep_allocator, .{ .Event = .{ .MouseClicked = .{ ._ButtonCode = .BUTTON_LEFT, ._MouseX = 0, ._MouseY = 0, ._Clicks = 1 } } });
                try self.mInput.AddPointer(keep_allocator, .{ .mOverGame = true });
            },
        }
    }
    return &self.mInput;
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

/// The tick `world` was in is over: writes down what it left, or holds it against the first run's. After the last one the
/// file is written, or the differences are said
pub fn AfterTick(self: *RunCheck, engine_context: *EngineContext, world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("RunCheck::AfterTick", @src());
    defer zone.Deinit();
    const keep_allocator = engine_context.Keep();
    const tick: u32 = @intCast(world.mClocks.mTick);
    //of its own: a run goes on far longer than a pass's scratch is meant for
    var arena = std.heap.ArenaAllocator.init(keep_allocator);
    defer arena.deinit();
    const entries = try WorldHash.Gather(arena.allocator(), world);
    switch (self.mMode) {
        .Off => return,
        .Record => try self.mLog.Add(keep_allocator, tick, entries),
        .Compare => try self.mLog.Compare(keep_allocator, tick, entries),
    }
    self.mIDsAfterTick = try WorldHash.HashIDs(arena.allocator(), world);
    if (tick < self.mTicks) return;
    self.mDone = true;
    engine_context.mIsRunning = false;
    if (self.mBetweenTicks > 0) {
        std.log.err("Check runs: that happened after {d} of {d} ticks", .{ self.mBetweenTicks, self.mTicks });
        return error.MadeBetweenTicks;
    }
    if (self.mMode == .Record) return try self.WriteFile(engine_context);
    try self.Report(engine_context, world);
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
