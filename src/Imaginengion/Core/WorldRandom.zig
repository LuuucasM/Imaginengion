//! A world's random numbers for gameplay (WorldManager.Random), which come out the same again from the same seed. The game
//! gets its seed when it starts (WorldManager.StartRandom), a new one each time, and keeps it, so a run can be repeated. A
//! game can set one of its own (WorldManager.SeedRandom), for a level that is the same for everyone.
//!
//! The numbers start over at the start of every tick and of every game step (BeginTick, BeginStep, by Programs/GameTick.zig),
//! from the seed and how long ago it was set. So what was drawn earlier changes nothing later, and going back to a tick needs
//! no more than its number. A game step goes by its own number, not its tick's: a pause and slow motion change nothing in it.
//!
//! What runs one at a time shares the world's generator. The OnGameTick and OnLateGameTick hooks run several at a time, in no
//! order, and some are run again, so each has numbers of its own (OfHook), which come from the script's own number too
//! (ScriptComponent.mNumber).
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
/// Whether a game step has started since the last tick did, and how many UUIDs were given out since the later of them
/// (NewUUID). Not started over by a seed
mInStep: bool = false,
mUUIDs: u64 = 0,

/// The random numbers of one hook run in a batch, kept in its transaction (Transaction.mHookRandom)
pub const OfHook = struct {
    mWorld: *const WorldRandom,
    /// its script's own number, and which hook it is
    mScript: u64,
    mHook: u64,
    /// null until it first asks for a number
    mGenerator: ?std.Random.DefaultPrng = null,

    pub fn Random(self: *OfHook) std.Random {
        if (self.mGenerator == null) self.mGenerator = .init(self.mWorld._Hash(.{ self.mScript, self.mHook }));
        return self.mGenerator.?.random();
    }
};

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

/// The own number (ScriptComponent.mNumber) of a script that has just been put on an object in the game: by how many have
/// been in this tick or step, so it doesn't matter how many there were earlier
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
    self.mGenerator = .init(self._Hash(.{}));
}

// from the seed, the time and `what` (a tuple of u64s): other for another count of them too
fn _Hash(self: *const WorldRandom, what: anytype) u64 {
    const from = [_]u64{ @intFromEnum(self.mPart), self.mSinceSeed } ++ @as([what.len]u64, what);
    return std.hash.Wyhash.hash(self.mSeed, std.mem.sliceAsBytes(&from));
}
