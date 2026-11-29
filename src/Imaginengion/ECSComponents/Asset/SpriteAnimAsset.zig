//! Sprite flipping animations: for each, which part of a texture each frame shows and when each frame ends. A file
//! holds one or more, by name (a character's Flap, Idle, Die...). It knows nothing of the texture (the entity's
//! SurfaceComponent has that) or how one is played (looping, speed: SpriteAnimComponent's, like a sound that doesn't
//! say whether it loops). A .flip file, JSON inside:
//!     { "Animations": [
//!         { "Name": "Flap", "Rects": [ [0.0, 0.5, 0.25, 1.0], [0.25, 0.5, 0.5, 1.0] ], "Ends": [ 100, 200 ] },
//!         { "Name": "Die",  "Rects": [ [0.5, 0.0, 0.75, 0.5] ],                         "Ends": [ 400 ] } ] }
//! Name: unique in the file. Rects: a frame's [u0, v0, u1, v1], SurfaceComponent's UV0 and UV1, 0 to 1 across the
//! texture from its bottom left. Ends: when each frame stops showing, in milliseconds from that animation's start (each
//! frame's length added up), so the last is its length. One per rect, each later than the one before.
//! Animations are found by their name's hash (NameHash), which a script's Play works out when it compiles
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const Tracy = @import("../../Core/Tracy.zig");
const MathTypes = @import("../../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;

const SpriteAnimAsset = @This();

pub const Name: []const u8 = "SpriteAnimAsset";

/// What a sprite animation file ends in
pub const FILE_EXTENSION = ".flip";

pub const Frame = struct {
    mUV0: Vec2(f32),
    mUV1: Vec2(f32),
    /// milliseconds from its animation's start
    mEnd: u32,
};

pub const Anim = struct {
    /// NameHash of its name
    mHash: u64,
    /// its name, in mNames
    mNameStart: u32,
    mNameLen: u32,
    /// its frames, in mFrames
    mFirst: u32,
    mCount: u32,
};

/// Every animation's frames, one animation after another. Empty for the default asset, which a file that can't be
/// read gets: it plays nothing
mFrames: std.MultiArrayList(Frame) = .empty,
mAnims: std.MultiArrayList(Anim) = .empty,
/// The animations' names, one after the other
mNames: std.ArrayList(u8) = .empty,

/// The hash an animation is found by. Works at compile time, so `comptime NameHash("Flap")` costs nothing running
pub fn NameHash(name: []const u8) u64 {
    @setEvalBranchQuota(10_000);
    return std.hash.Wyhash.hash(0, name);
}

pub fn Init(self: *SpriteAnimAsset, engine_context: *EngineContext, _: []const u8, rel_path: []const u8, asset_file: std.Io.File) !void {
    const zone = Tracy.ZoneInit("SpriteAnimAsset::Init", @src());
    defer zone.Deinit();
    zone.Text(rel_path);

    const scratch_allocator = engine_context.Scratch();
    var file_reader = asset_file.reader(engine_context.Io(), &.{});
    const contents = try file_reader.interface.allocRemaining(scratch_allocator, .unlimited);

    const keep_allocator = engine_context.mAssetManager.KeepFor(SpriteAnimAsset);
    self.* = Parse(keep_allocator, scratch_allocator, contents) catch |err| {
        switch (err) {
            error.OutOfMemory => return err,
            else => std.log.err("Sprite animation file {s} can't be read: {s}", .{ rel_path, @errorName(err) }),
        }
        return error.AssetInitFailed;
    };
}

pub fn Deinit(self: *SpriteAnimAsset, _: *EngineContext, keep_allocator: std.mem.Allocator) void {
    self.mFrames.deinit(keep_allocator);
    self.mAnims.deinit(keep_allocator);
    self.mNames.deinit(keep_allocator);
}

/// Which animation has the name hashed to `hash`, null if none
pub fn AnimIndex(self: *const SpriteAnimAsset, hash: u64) ?u32 {
    for (self.mAnims.items(.mHash), 0..) |anim_hash, i| {
        if (anim_hash == hash) return @intCast(i);
    }
    return null;
}

pub fn AnimName(self: *const SpriteAnimAsset, anim_index: u32) []const u8 {
    const anim = self.mAnims.get(anim_index);
    return self.mNames.items[anim.mNameStart..][0..anim.mNameLen];
}

/// How long animation `anim_index` is, in milliseconds
pub fn Length(self: *const SpriteAnimAsset, anim_index: u32) u32 {
    const anim = self.mAnims.get(anim_index);
    return self.mFrames.items(.mEnd)[anim.mFirst + anim.mCount - 1];
}

/// Which frame (into mFrames) animation `anim_index` shows `time_ms` milliseconds in: the first that hasn't ended yet.
/// Past its end, its last
pub fn FrameAt(self: *const SpriteAnimAsset, anim_index: u32, time_ms: u32) usize {
    const anim = self.mAnims.get(anim_index);
    const ends = self.mFrames.items(.mEnd)[anim.mFirst..][0..anim.mCount];
    var low: usize = 0;
    var high: usize = ends.len - 1;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (ends[middle] > time_ms) high = middle else low = middle + 1;
    }
    return anim.mFirst + low;
}

/// The file as written, before it is checked
pub const FileFormat = struct {
    Animations: []const FileAnim,
};

pub const FileAnim = struct {
    Name: []const u8,
    Rects: []const [4]f32,
    Ends: []const u32,
};

pub const WriteError = std.mem.Allocator.Error || std.Io.Writer.Error;

/// The .flip text for `anims`, in `allocator`: an animation a line, readable and easy to edit by hand. What every maker
/// of .flip files writes with (the editor's Aseprite import, a tool's script), so they all write the same
pub fn Write(allocator: std.mem.Allocator, anims: []const FileAnim) WriteError![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    const writer = &out.writer;
    try writer.writeAll("{ \"Animations\": [\n");
    for (anims, 0..) |anim, i| {
        try writer.writeAll("    { \"Name\": ");
        try std.json.Stringify.value(anim.Name, .{}, writer);
        try writer.writeAll(", \"Rects\": [");
        for (anim.Rects, 0..) |rect, r| {
            try writer.print("{s}[{d}, {d}, {d}, {d}]", .{ if (r == 0) " " else ", ", rect[0], rect[1], rect[2], rect[3] });
        }
        try writer.writeAll(" ], \"Ends\": [");
        for (anim.Ends, 0..) |end, e| try writer.print("{s}{d}", .{ if (e == 0) " " else ", ", end });
        try writer.print(" ] }}{s}\n", .{if (i + 1 < anims.len) "," else ""});
    }
    try writer.writeAll("] }\n");
    return out.written();
}

pub const ParseError = error{
    /// not JSON, or not { "Animations": [ { "Name", "Rects", "Ends" }... ] }
    NotAnAnimation,
    /// no animations
    NoAnimations,
    /// an animation with an empty name
    NoName,
    /// two animations of one name (or whose names hash the same, or to 0, which is as good as never)
    DuplicateName,
    /// an animation with no rects
    NoFrames,
    /// not one end per rect
    CountMismatch,
    /// an end no later than the one before it, or a first end of 0: a frame that never shows
    EndsNotIncreasing,
} || std.mem.Allocator.Error;

/// Reads a sprite animation file into an asset whose lists are in `keep_allocator`, the caller's to Deinit.
/// `scratch_allocator` an arena: what is thrown away is left in it
pub fn Parse(keep_allocator: std.mem.Allocator, scratch_allocator: std.mem.Allocator, contents: []const u8) ParseError!SpriteAnimAsset {
    const file = std.json.parseFromSliceLeaky(FileFormat, scratch_allocator, contents, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotAnAnimation,
    };
    if (file.Animations.len == 0) return error.NoAnimations;

    var frame_count: usize = 0;
    var name_bytes: usize = 0;
    for (file.Animations, 0..) |anim, i| {
        if (anim.Name.len == 0) return error.NoName;
        //0 is what a SpriteAnimComponent playing its file's first animation has
        if (NameHash(anim.Name) == 0) return error.DuplicateName;
        for (file.Animations[0..i]) |before| {
            if (NameHash(before.Name) == NameHash(anim.Name)) return error.DuplicateName;
        }
        if (anim.Rects.len == 0) return error.NoFrames;
        if (anim.Rects.len != anim.Ends.len) return error.CountMismatch;
        var previous_end: u32 = 0;
        for (anim.Ends) |end| {
            if (end <= previous_end) return error.EndsNotIncreasing;
            previous_end = end;
        }
        frame_count += anim.Rects.len;
        name_bytes += anim.Name.len;
    }

    var self: SpriteAnimAsset = .{};
    errdefer self.Deinit(undefined, keep_allocator);
    try self.mFrames.ensureTotalCapacity(keep_allocator, frame_count);
    try self.mAnims.ensureTotalCapacity(keep_allocator, file.Animations.len);
    try self.mNames.ensureTotalCapacityPrecise(keep_allocator, name_bytes);
    for (file.Animations) |anim| {
        self.mAnims.appendAssumeCapacity(.{
            .mHash = NameHash(anim.Name),
            .mNameStart = @intCast(self.mNames.items.len),
            .mNameLen = @intCast(anim.Name.len),
            .mFirst = @intCast(self.mFrames.len),
            .mCount = @intCast(anim.Rects.len),
        });
        self.mNames.appendSliceAssumeCapacity(anim.Name);
        for (anim.Rects, anim.Ends) |rect, end| {
            self.mFrames.appendAssumeCapacity(.{
                .mUV0 = .{ .x = rect[0], .y = rect[1] },
                .mUV1 = .{ .x = rect[2], .y = rect[3] },
                .mEnd = end,
            });
        }
    }
    return self;
}
