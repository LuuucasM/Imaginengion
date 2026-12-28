//! A world's random numbers for gameplay (WorldManager.Random), which come out the same again from the same seed. The game
//! gets its seed when it starts (WorldManager.StartRandom), a new one each time, and keeps it, so a run can be repeated. A
//! game can set one of its own (WorldManager.SeedRandom), for a level that is the same for everyone.
//!
//! The numbers start over at the start of every tick and of every game step (BeginTick, BeginStep, by Programs/GameTick.zig),
//! from the seed and how long ago it was set. So what was drawn earlier changes nothing later, and going back to a tick needs
//! no more than its number. A game step goes by its own number, not its tick's: a pause and slow motion change nothing in it.
//!
//! Every function of a script that the engine runs has numbers of its own (OfFunction), which come from the script's own
//! number too (ScriptComponent.mNumber), and so have the scripts on what it makes. So it doesn't matter which runs first:
//! OnGameTick hooks run several at a time and some are run again, and the order of the others goes by entity ids, which
//! come out differently in a game that was played differently before. The world's own generator is for the rest.
//!
//! The UUIDs of objects made during play are worked out here too (NewUUID), but always from the seed the game started with.
const std = @import("std");
const WorldClocks = @import("WorldClocks.zig");

const WorldRandom = @This();

/// What the numbers were last started over for. Part of what they come from, so tick 5 and step 5 have others
const Part = enum(u64) {
    /// the seed being set
    Seed,
    /// what is in a tick but in none of its game steps: the input, the timers on the Unscaled clock
    Tick,
    Step,
};

/// The seed the game started with, whatever it has set since. Null before it starts
mStartSeed: ?u64 = null,
/// The seed the numbers come from now, and the tick and game step it was set in
mSeed: u64 = 0,
mSeedTick: u64 = 0,
mSeedStep: u64 = 0,
mGenerator: std.Random.DefaultPrng = .init(0),
/// What the numbers were last started over for, and how many ticks or steps after the seed that was
mPart: Part = .Seed,
mSinceSeed: u64 = 0,
/// How many numbers were given to scripts since (NumberScript)
mNumbered: u64 = 0,
/// How many times each script function that wanted numbers has run since (OfFunction). Only looked up, never walked
mRuns: std.AutoHashMapUnmanaged(ScriptFunction, u64) = .empty,
/// Whether a game step has started since the last tick did, and how many UUIDs were given out since the later of them
/// (NewUUID). Not started over by a seed
mInStep: bool = false,
mUUIDs: u64 = 0,

/// One of a script's functions: a hook, a game event's handler, what a link or a timer started from code runs
pub const ScriptFunction = struct {
    /// the script's own number
    mScript: u64,
    mKind: Kind,
    /// which of its functions of that kind
    mID: u64,

    pub const Kind = enum(u64) { Hook, EventHandler, TimerLink, ActionLink, CodeTimer };
};

/// The random numbers of one run of a script's function, kept in its transaction while it runs (Transaction.mOwnRandom)
pub const OfFunction = struct {
    mWorld: *WorldRandom,
    mFunction: ScriptFunction,
    /// Where its runs are counted from, null for a hook of a batch: that runs once a step, and mustn't count while others run
    mKeepAllocator: ?std.mem.Allocator,
    /// Which of the function's runs in this tick or step this is, of those that wanted numbers. Null until it does
    mRun: ?u64 = null,
    mGenerator: ?std.Random.DefaultPrng = null,
    /// How many scripts it has put on objects
    mNumbered: u64 = 0,

    pub fn Random(self: *OfFunction) std.Random {
        if (self.mGenerator == null) self.mGenerator = .init(self._Hash(.{}));
        return self.mGenerator.?.random();
    }

    /// WorldRandom.NumberScript, for a script it puts on an object
    pub fn NumberScript(self: *OfFunction) u64 {
        self.mNumbered += 1;
        return self._Hash(.{self.mNumbered});
    }

    /// The world's seed was set while it ran: its numbers start over with it
    pub fn StartOver(self: *OfFunction) void {
        self.* = .{ .mWorld = self.mWorld, .mFunction = self.mFunction, .mKeepAllocator = self.mKeepAllocator };
    }

    fn _Hash(self: *OfFunction, what: anytype) u64 {
        if (self.mRun == null) self.mRun = if (self.mKeepAllocator) |keep_allocator| self.mWorld._CountRun(keep_allocator, self.mFunction) else 0;
        return self.mWorld._Hash(.{ self.mFunction.mScript, @intFromEnum(self.mFunction.mKind), self.mFunction.mID, self.mRun.? } ++ what);
    }
};

pub fn Deinit(self: *WorldRandom, keep_allocator: std.mem.Allocator) void {
    self.mRuns.deinit(keep_allocator);
    self.* = .{};
}

/// As before a game: no seed
pub fn Reset(self: *WorldRandom) void {
    var runs = self.mRuns;
    runs.clearRetainingCapacity();
    self.* = .{ .mRuns = runs };
}

/// The game starts, with `seed`
pub fn Start(self: *WorldRandom, seed: u64, clocks: *const WorldClocks) void {
    self.mStartSeed = seed;
    self.SetSeed(seed, clocks);
}

/// From here on the numbers come from `seed`, and ticks and steps are counted from now
pub fn SetSeed(self: *WorldRandom, seed: u64, clocks: *const WorldClocks) void {
    self.mSeed = seed;
    self.mSeedTick = clocks.mTick;
    self.mSeedStep = clocks.mGameStep;
    self._StartOver(.Seed, 0);
}

/// A tick has started
pub fn BeginTick(self: *WorldRandom, clocks: *const WorldClocks) void {
    self._StartOver(.Tick, clocks.mTick - self.mSeedTick);
    self.mInStep = false;
    self.mUUIDs = 0;
}

/// A game step has started
pub fn BeginStep(self: *WorldRandom, clocks: *const WorldClocks) void {
    self._StartOver(.Step, clocks.mGameStep - self.mSeedStep);
    self.mInStep = true;
    self.mUUIDs = 0;
}

/// The own number (ScriptComponent.mNumber) of a script that has just been put on an object in the game by something other
/// than a script (OfFunction.NumberScript): by how many have been in this tick or step, so it doesn't matter how many there
/// were earlier
pub fn NumberScript(self: *WorldRandom) u64 {
    self.mNumbered += 1;
    return self._Hash(.{self.mNumbered});
}

/// The own number of the `nth` script of an object read from a file, by the UUID the object has in it: the same in every
/// game, whatever its seed and whatever was made before
pub fn SavedNumber(uuid: u64, nth: u64) u64 {
    return std.hash.Wyhash.hash(uuid, std.mem.asBytes(&nth));
}

/// A UUID for an object made during play: the same one each time the game is played the same way from the same start. By
/// the seed it started with and the ticks or steps since then, not by a seed set since: a level started over with the same
/// seed would give an object the UUID of one from before that is still there
pub fn NewUUID(self: *WorldRandom, clocks: *const WorldClocks) u64 {
    self.mUUIDs += 1;
    const from = [_]u64{ @intFromBool(self.mInStep), if (self.mInStep) clocks.mGameStep else clocks.mTick, self.mUUIDs };
    return std.hash.Wyhash.hash(self.mStartSeed.?, std.mem.sliceAsBytes(&from));
}

/// Changes the numbers of a world that has no ticks to start them over, for what it runs next: the editor's own
pub fn NextPass(self: *WorldRandom, clocks: *const WorldClocks) void {
    self.SetSeed(self.mGenerator.next(), clocks);
}

fn _StartOver(self: *WorldRandom, part: Part, since_seed: u64) void {
    self.mPart = part;
    self.mSinceSeed = since_seed;
    self.mNumbered = 0;
    self.mRuns.clearRetainingCapacity();
    self.mGenerator = .init(self._Hash(.{}));
}

// the number of this run of `function`, from 0. Out of memory it is the first again, and has that one's numbers
fn _CountRun(self: *WorldRandom, keep_allocator: std.mem.Allocator, function: ScriptFunction) u64 {
    const runs = self.mRuns.getOrPutValue(keep_allocator, function, 0) catch return 0;
    defer runs.value_ptr.* += 1;
    return runs.value_ptr.*;
}

// from the seed, the time and `what` (a tuple of u64s): other for another count of them too
fn _Hash(self: *const WorldRandom, what: anytype) u64 {
    const from = [_]u64{ @intFromEnum(self.mPart), self.mSinceSeed } ++ @as([what.len]u64, what);
    return std.hash.Wyhash.hash(self.mSeed, std.mem.sliceAsBytes(&from));
}
