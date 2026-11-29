//! Plays one of a .flip file's animations (SpriteAnimAsset) on its entity: the sprite animation system
//! (Animation/SpriteAnimSystem.zig) moves its clock on each frame and sets the entity's SurfaceComponent's UVs to the
//! frame that is showing. The texture is the surface's own, picked there; the surface knows nothing of this, so an
//! entity without one shows nothing. Which animation plays and when is up to the developer and the scripts:
//!     const anim = owner.GetComponentMut(IM.EntityComponents.SpriteAnimComponent) orelse return .Continue;
//!     anim.Play("Flap");
//! Play hashes the name when the script compiles, so playing costs a number compare, not a string one
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const PlaybackClock = @import("../../Animation/PlaybackClock.zig");
const SpriteAnimAsset = @import("../Asset/SpriteAnimAsset.zig");

const SpriteAnimComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "SpriteAnimComponent";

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
/// How far into it it is and how it moves on. Its time isn't saved: a loaded one starts from the start
mClock: PlaybackClock = .{},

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
    self.mClock.Restart();
}

fn SetAnim(self: *SpriteAnimComponent, name: []const u8, hash: u64) void {
    self.mName.Set(name);
    self.mHash = hash;
    self.mIndex = NO_INDEX;
}

fn HashOf(name: []const u8) u64 {
    return if (name.len == 0) FIRST_ANIM else SpriteAnimAsset.NameHash(name);
}

/// Plays its animation again from the start
pub fn Restart(self: *SpriteAnimComponent) void {
    self.mClock.Restart();
}

/// Holds it on the frame it is on. Setting mClock.mPlaying carries on from there
pub fn Stop(self: *SpriteAnimComponent) void {
    self.mClock.mPlaying = false;
}

/// Whether an animation that doesn't loop has reached its end, or it was stopped
pub fn IsStopped(self: *const SpriteAnimComponent) bool {
    return !self.mClock.mPlaying;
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
        const file = try self.mFile.GetAsset(ui.mEngineContext, SpriteAnimAsset);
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
    try ui.Float(&self.mClock.mSpeed, "Speed", .{ .Speed = 0.01, .Min = 0, .Decimals = 2 });
    try ui.Bool(&self.mClock.mLoop, "Loop", .{});
    try ui.Bool(&self.mClock.mPlaying, "Playing", .{});
}

/// A new file picked: an animation of the old one means nothing in it, so it plays the new one's first
fn OnFileChanged(component: *anyopaque) void {
    const self: *SpriteAnimComponent = @ptrCast(@alignCast(component));
    self.SetAnim("", FIRST_ANIM);
    self.mClock.mTime = 0;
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
            self.mClock.mTime = 0;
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
};

pub fn jsonStringify(self: *const SpriteAnimComponent, jw: anytype) !void {
    try jw.write(Saved{
        .File = self.mFile,
        .Anim = self.GetAnimName(),
        .Speed = self.mClock.mSpeed,
        .Loop = self.mClock.mLoop,
        .Playing = self.mClock.mPlaying,
    });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!SpriteAnimComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    var component = SpriteAnimComponent{
        .mFile = saved.File,
        .mClock = .{ .mSpeed = saved.Speed, .mLoop = saved.Loop, .mPlaying = saved.Playing },
    };
    //a name too long for the component was never saved by it: a hand edit, left to the first animation
    if (saved.Anim.len <= MAX_NAME_LEN) component.SetAnim(saved.Anim, HashOf(saved.Anim));
    return component;
}
