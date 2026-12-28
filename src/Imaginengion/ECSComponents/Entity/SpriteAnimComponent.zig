//! Plays one of a .flip file's animations (SpriteAnimAsset) on its entity: the sprite animation system
//! (Animation/SpriteAnimSystem.zig) sets the entity's SurfaceComponent's UVs to the frame that is showing each pass.
//! How far in it is is a timer (Core/Timer.zig) on one of its world's clocks, so pausing or slowing the game does the
//! same to it, and one on the Unscaled clock keeps going while the game is paused.
//!
//! Play, Restart, Stop, the inspector and loading only set what it should be doing (mSpeed, mLoop, mPlaying, mClock,
//! mRestart): a timer needs its clock's reading to start over, stop or change speed, which the component can't look
//! up. The animation pass has the world, and hands them to the timer with this pass's reading (Update). It runs after
//! the scripts, so what a script asks for starts this pass. The texture is the surface's own, picked there; the surface knows nothing of this, so an
//! entity without one shows nothing. Which animation plays and when is up to the developer and the scripts:
//!     const anim = owner.GetComponentMut(IM.EntityComponents.SpriteAnimComponent) orelse return .Continue;
//!     anim.Play("Flap");
//! Play hashes the name when the script compiles, so playing costs a number compare, not a string one
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Timer = @import("../../Core/Timer.zig");
const WorldClocks = @import("../../Core/WorldClocks.zig");
const SpriteAnimAsset = @import("../Asset/SpriteAnimAsset.zig");

const SpriteAnimComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "SpriteAnimComponent";

/// What it holds, and what as (AssetsUsed)
pub const UsedAssets = .{.{ "mFile", @import("../AComponents.zig").SpriteAnimAsset }};

/// The longest an animation's name can be, in bytes
pub const MAX_NAME_LEN = 64;

/// mHash of no name: the file's first animation
pub const FIRST_ANIM: u64 = 0;

const NO_INDEX = std.math.maxInt(u32);

/// A name kept in the component itself, so it never allocates and copies with it
const ShortName = struct {
    mBytes: [MAX_NAME_LEN]u8 = @splat(0),
    mLen: u8 = 0,

    fn Get(self: *const ShortName) []const u8 {
        return self.mBytes[0..self.mLen];
    }

    /// `text` must fit
    fn Set(self: *ShortName, text: []const u8) void {
        std.debug.assert(text.len <= MAX_NAME_LEN);
        self.* = .{};
        @memcpy(self.mBytes[0..text.len], text);
        self.mLen = @intCast(text.len);
    }
};

/// The .flip file
mFile: AssetHandle = .uninit,
/// The animation playing, by name, which is what is saved. Empty plays the file's first
mName: ShortName = .{},
/// SpriteAnimAsset.NameHash of mName, what the animation is found by. FIRST_ANIM for no name
mHash: u64 = FIRST_ANIM,
/// Where the animation was last found among the file's, so it is only looked for again when it changes
mIndex: u32 = NO_INDEX,
/// How fast it plays: 1 as it was made, 2 twice as fast, 0 held still, -1 backwards
mSpeed: f32 = 1,
/// Starts over at its end (its start, backwards), or stops there
mLoop: bool = true,
/// Whether it moves on. Turned off when what doesn't loop reaches its end
mPlaying: bool = true,
/// The world clock it goes by: Game, or Unscaled to keep going while the game is paused
mClock: Timer.Clock = .Game,
/// It is to start over on the next pass (Play, Restart). Set as made and loaded, so it starts when the pass first sees
/// it, on its world's clock
mRestart: bool = true,
/// How far into its animation it is. Only Update changes it, from the settings above; not saved
mTimer: Timer = .{},

pub fn Deinit(self: *SpriteAnimComponent, _: *EngineContext, _: std.mem.Allocator) void {
    self.mFile.ReleaseAsset();
}

pub fn Clone(self: *const SpriteAnimComponent, _: *EngineContext, _: std.mem.Allocator) !SpriteAnimComponent {
    //the copy releases the file itself, so it needs its own reference
    self.mFile.RetainAsset();
    return self.*;
}

/// Plays the file's animation called `name` from its start, its name hashed when the script compiles. The one it
/// already has is left as it is (still going, or ended on its last frame), so a script can ask for what should be
/// showing every frame: Restart plays it again. A name the file has no animation of shows nothing until it has
pub fn Play(self: *SpriteAnimComponent, comptime name: []const u8) void {
    if (name.len > MAX_NAME_LEN) @compileError(std.fmt.comptimePrint("An animation's name can be at most {d} characters", .{MAX_NAME_LEN}));
    self.PlayHashed(name, comptime HashOf(name));
}

/// Play for a name only known while the game runs, which is hashed on each call
pub fn PlayByName(self: *SpriteAnimComponent, name: []const u8) error{NameTooLong}!void {
    if (name.len > MAX_NAME_LEN) return error.NameTooLong;
    self.PlayHashed(name, HashOf(name));
}

fn PlayHashed(self: *SpriteAnimComponent, name: []const u8, hash: u64) void {
    if (self.mHash == hash) return;
    self.SetAnim(name, hash);
    self.Restart();
}

fn SetAnim(self: *SpriteAnimComponent, name: []const u8, hash: u64) void {
    self.mName.Set(name);
    self.mHash = hash;
    self.mIndex = NO_INDEX;
}

fn HashOf(name: []const u8) u64 {
    return if (name.len == 0) FIRST_ANIM else SpriteAnimAsset.NameHash(name);
}

/// Plays its animation again from the start (its end, backwards), from this pass
pub fn Restart(self: *SpriteAnimComponent) void {
    self.mRestart = true;
    self.mPlaying = true;
}

/// Holds it on the frame it is on. Setting mPlaying carries on from there
pub fn Stop(self: *SpriteAnimComponent) void {
    self.mPlaying = false;
}

/// Whether an animation that doesn't loop has reached its end, or it was stopped
pub fn IsStopped(self: *const SpriteAnimComponent) bool {
    return !self.mPlaying;
}

/// Hands what it should be doing to its timer with `clocks`' readings this pass, for an animation `length_ms` long, and
/// returns how many milliseconds into the animation the frame to show is. The animation pass calls it once a pass
pub fn Update(self: *SpriteAnimComponent, clocks: *const WorldClocks, length_ms: u32) u32 {
    const timer = &self.mTimer;
    const length: i64 = @as(i64, length_ms) * std.time.ns_per_ms;
    //onto the clock it is to go by, from where it was on the other one
    if (timer.mClock != self.mClock) {
        const elapsed = timer.Elapsed(clocks.Now(timer.mClock));
        timer.mClock = self.mClock;
        timer.SetElapsed(clocks.Now(timer.mClock), elapsed);
    }
    const now = clocks.Now(timer.mClock);
    if (timer.mSpeed != self.mSpeed) timer.SetSpeed(now, self.mSpeed);
    //looping turned on or off, or another length (its file read again): carries on from the same point inside it
    if (timer.mRepeat != self.mLoop or timer.mLength != length) {
        timer.SetElapsed(now, Inside(timer.Elapsed(now), length, timer.mRepeat, timer.mSpeed < 0));
        timer.mRepeat = self.mLoop;
        timer.mLength = length;
    }
    if (self.mRestart) {
        self.mRestart = false;
        timer.Restart(now);
    }
    if (self.mPlaying) timer.Resume(now) else timer.Pause(now);
    //what plays once stops at its end, as if stopped there
    if (self.mPlaying and timer.Done(now)) {
        self.mPlaying = false;
        timer.Pause(now);
    }
    return @intCast(@divFloor(Inside(timer.Elapsed(now), length, self.mLoop, self.mSpeed < 0), std.time.ns_per_ms));
}

/// `elapsed` as a point inside an animation `length` long: held at its ends for one that plays once, wrapped round for
/// one that loops. Wrapped going forwards it is from 0 up to just before its end; going backwards from just after 0 up to
/// its end, so that starting over at its end shows its last frame, not its first
fn Inside(elapsed: i64, length: i64, loop: bool, backwards: bool) i64 {
    if (length <= 0) return 0;
    if (!loop) return std.math.clamp(elapsed, 0, length);
    return if (backwards) length - @mod(-elapsed, length) else @mod(elapsed, length);
}

/// The animation's name, empty for the file's first
pub fn GetAnimName(self: *const SpriteAnimComponent) []const u8 {
    return self.mName.Get();
}

/// Where its animation is among `file`'s (its file's), null if it has none of that name. Kept, so a frame where
/// nothing changed only compares a number
pub fn AnimIndexIn(self: *SpriteAnimComponent, file: *const SpriteAnimAsset) ?u32 {
    const hashes = file.mAnims.items(.mHash);
    if (self.mHash == FIRST_ANIM) return if (hashes.len > 0) 0 else null;
    //the file can be read again with its animations moved, so the place kept is checked
    if (self.mIndex < hashes.len and hashes[self.mIndex] == self.mHash) return self.mIndex;
    const found = file.AnimIndex(self.mHash) orelse return null;
    self.mIndex = found;
    return found;
}

pub fn UIRender(self: *SpriteAnimComponent, ui: *Inspector.Builder) !void {
    try ui.Asset(&self.mFile, "Animations", &.{SpriteAnimAsset.FILE_EXTENSION}, .{ .OnChange = OnFileChanged, .Rebuilds = true });
    if (self.mFile.IsIDValid()) {
        //the file's animations as they are now: the panel is built again when it changes
        const file = try self.mFile.GetAsset(ui.mEngineContext, SpriteAnimAsset, .Now);
        const name = self.GetAnimName();
        if (name.len > 0 and file.AnimIndex(self.mHash) == null) {
            var buffer: [MAX_NAME_LEN + 48]u8 = undefined;
            try ui.Note(try std.fmt.bufPrint(&buffer, "The file has no animation \"{s}\" any more", .{name}));
        }
        const names = try ui.mEngineContext.Scratch().alloc([]const u8, file.mAnims.len);
        for (names, 0..) |*anim_name, i| anim_name.* = file.AnimName(@intCast(i));
        //the whole component, since which animation is which depends on its file
        try ui.Choice(self, "Animation", names, &ANIM_ACCESS, .{});
    }
    try ui.Float(&self.mSpeed, "Speed", .{ .Speed = 0.01, .Decimals = 2 });
    try ui.Bool(&self.mLoop, "Loop", .{});
    try ui.Bool(&self.mPlaying, "Playing", .{});
    try ui.Enum(Timer.Clock, &self.mClock, "Clock", .{});
}

/// A new file picked: an animation of the old one means nothing in it, so it plays the new one's first
fn OnFileChanged(component: *anyopaque) void {
    const self: *SpriteAnimComponent = @ptrCast(@alignCast(component));
    self.SetAnim("", FIRST_ANIM);
    self.mRestart = true;
}

/// The animation as its place among its file's. One the file hasn't is past the end, which shows as no choice
const ANIM_ACCESS = Inspector.Access{
    .Read = struct {
        fn Read(field: *anyopaque) Inspector.Value {
            const self: *const SpriteAnimComponent = @ptrCast(@alignCast(field));
            const file = LoadedFile(self) orelse return .{ .Choice = std.math.maxInt(usize) };
            if (self.mHash == FIRST_ANIM) return .{ .Choice = 0 };
            return .{ .Choice = file.AnimIndex(self.mHash) orelse std.math.maxInt(usize) };
        }
    }.Read,
    .Write = struct {
        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Inspector.Value) anyerror!void {
            const self: *SpriteAnimComponent = @ptrCast(@alignCast(field));
            const file = LoadedFile(self) orelse return;
            if (written.Choice >= file.mAnims.len) return;
            const name = file.AnimName(@intCast(written.Choice));
            if (name.len > MAX_NAME_LEN) {
                std.log.err("An animation's name can be at most {d} characters, {s} is longer", .{ MAX_NAME_LEN, name });
                return;
            }
            self.SetAnim(name, HashOf(name));
            self.mRestart = true;
        }
    }.Write,
};

fn LoadedFile(self: *const SpriteAnimComponent) ?*SpriteAnimAsset {
    if (!self.mFile.IsIDValid()) return null;
    return self.mFile.mManager.GetLoadedAsset(SpriteAnimAsset, self.mFile.mID);
}

const Saved = struct {
    File: AssetHandle = .uninit,
    Anim: []const u8 = "",
    Speed: f32 = 1,
    Loop: bool = true,
    Playing: bool = true,
    Clock: Timer.Clock = .Game,
};

pub fn jsonStringify(self: *const SpriteAnimComponent, jw: anytype) !void {
    try jw.write(Saved{
        .File = self.mFile,
        .Anim = self.GetAnimName(),
        .Speed = self.mSpeed,
        .Loop = self.mLoop,
        .Playing = self.mPlaying,
        .Clock = self.mClock,
    });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!SpriteAnimComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    var component = SpriteAnimComponent{
        .mFile = saved.File,
        .mSpeed = saved.Speed,
        .mLoop = saved.Loop,
        .mPlaying = saved.Playing,
        .mClock = saved.Clock,
    };
    //a name too long for the component was never saved by it: a hand edit, left to the first animation
    if (saved.Anim.len <= MAX_NAME_LEN) component.SetAnim(saved.Anim, HashOf(saved.Anim));
    return component;
}
