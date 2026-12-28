//! A world's random numbers for gameplay (WorldManager.Random), which come out the same again from the same seed. The game
//! gets its seed when it starts (WorldManager.StartRandom), a new one each time, and keeps it, so a run can be repeated. A
//! game can set one of its own (WorldManager.SeedRandom), for a level that is the same for everyone.
//!
//! The numbers start over at the start of every tick and of every game step (BeginTick, BeginStep, by Programs/GameTick.zig), from the
//! seed and how long ago it was set. So what was drawn earlier changes nothing later, and going back to a tick needs no
//! more than its number. A game step goes by its own number, not its tick's: a pause and slow motion change nothing in it.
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
}

/// A game step has started
pub fn BeginStep(self: *WorldRandom, clocks: *const WorldClocks) void {
    self._StartOver(.Step, clocks.mGameStep - self.mSeedStep);
}

fn _StartOver(self: *WorldRandom, part: Part, since_seed: u64) void {
    const from = [_]u64{ @intFromEnum(part), since_seed };
    self.mGenerator = .init(std.hash.Wyhash.hash(self.mSeed, std.mem.sliceAsBytes(&from)));
}
