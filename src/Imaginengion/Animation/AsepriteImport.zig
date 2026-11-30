//! Turns the .json Aseprite's "Export Sprite Sheet" writes (or a texture packer's, the same shape) into a .flip file
//! (SpriteAnimAsset): each frame tag becomes an animation of that name, its frames in the order its direction plays
//! them, each shown for its own duration. A file with no tags becomes one animation of every frame, named for the file.
//! For the Content Browser's Import Aseprite Sheet and the flip tool's Import Aseprite (Tools/FlipTool): a game only
//! ever reads .flip files. E.g.:
//!     { "frames": { "bird 0.aseprite": { "frame": { "x": 0, "y": 0, "w": 17, "h": 12 }, "duration": 100 }, ... },
//!       "meta": { "size": { "w": 51, "h": 12 },
//!                 "frameTags": [ { "name": "Flap", "from": 0, "to": 2, "direction": "forward" } ] } }
//! Frames the tool rotated to pack them are refused. Where a trimmed frame sat in its untrimmed size isn't kept, so a
//! trimmed frame is drawn stretched to the whole quad: export without trimming
const std = @import("std");
const SpriteAnimAsset = @import("../ECSComponents/Asset/SpriteAnimAsset.zig");

/// How long a frame is shown when its file doesn't say, in milliseconds
pub const DEFAULT_FRAME_MS: u32 = 100;

/// One frame: where it is on the sheet, in pixels from the image's top left (as art tools count), and how long it shows
const Frame = struct {
    mX: f32,
    mY: f32,
    mW: f32,
    mH: f32,
    mMs: u32,
};

pub const ConvertError = error{
    /// not JSON, or not an object
    NotJson,
    /// no "frames", or none in it
    NoFrames,
    /// a frame without a whole "frame": { x, y, w, h }
    BadFrame,
    /// a frame the tool turned sideways to pack it, which isn't read
    RotatedFrame,
    /// no "meta": { "size": { w, h } }
    NoSize,
    /// a frame tag without a name, or whose from/to aren't frames of the sheet
    BadTag,
    /// two frame tags of one name
    DuplicateTag,
} || SpriteAnimAsset.WriteError;

/// The .flip text for Aseprite's .json `contents`, in `allocator`, an arena: what is thrown away is left in it.
/// `untagged_name` names the one animation of a file with no tags
pub fn Convert(allocator: std.mem.Allocator, contents: []const u8, untagged_name: []const u8) ConvertError![]const u8 {
    const root = std.json.parseFromSliceLeaky(std.json.Value, allocator, contents, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotJson,
    };
    if (root != .object) return error.NotJson;

    //Aseprite and texture packers write the frames either as an object keyed by frame name or as an array, both in order
    var frames: std.ArrayList(Frame) = .empty;
    switch (root.object.get("frames") orelse return error.NoFrames) {
        .object => |by_name| {
            for (by_name.values()) |value| try frames.append(allocator, try ParseFrame(value));
        },
        .array => |list| {
            for (list.items) |value| try frames.append(allocator, try ParseFrame(value));
        },
        else => return error.NoFrames,
    }
    if (frames.items.len == 0) return error.NoFrames;

    const meta = root.object.get("meta") orelse return error.NoSize;
    const size_value = if (meta == .object) meta.object.get("size") orelse return error.NoSize else return error.NoSize;
    const width = NumberField(size_value, "w") orelse return error.NoSize;
    const height = NumberField(size_value, "h") orelse return error.NoSize;
    if (width <= 0 or height <= 0) return error.NoSize;

    var anims: std.ArrayList(SpriteAnimAsset.FileAnim) = .empty;
    const tags: []const std.json.Value = if (meta.object.get("frameTags")) |value| switch (value) {
        .array => |list| list.items,
        else => &.{},
    } else &.{};
    for (tags) |tag| {
        const order = try ParseTag(allocator, tag, frames.items.len);
        for (anims.items) |before| {
            if (std.mem.eql(u8, before.Name, order.Name)) return error.DuplicateTag;
        }
        try anims.append(allocator, try AnimOf(allocator, order.Name, order.Frames, frames.items, width, height));
    }
    if (anims.items.len == 0) {
        const every = try allocator.alloc(u32, frames.items.len);
        for (every, 0..) |*frame_index, i| frame_index.* = @intCast(i);
        try anims.append(allocator, try AnimOf(allocator, untagged_name, every, frames.items, width, height));
    }

    return try SpriteAnimAsset.Write(allocator, anims.items);
}

/// The sheet image Aseprite's .json `contents` names ("meta": { "image": ... }), as written: a path from the .json's
/// folder, usually just a file name. In `allocator`, an arena. Null when it names none, or isn't JSON
pub fn ImageOf(allocator: std.mem.Allocator, contents: []const u8) std.mem.Allocator.Error!?[]const u8 {
    const root = std.json.parseFromSliceLeaky(std.json.Value, allocator, contents, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    if (root != .object) return null;
    const meta = root.object.get("meta") orelse return null;
    if (meta != .object) return null;
    const image = meta.object.get("image") orelse return null;
    if (image != .string or image.string.len == 0) return null;
    return image.string;
}

fn ParseFrame(value: std.json.Value) ConvertError!Frame {
    if (value != .object) return error.BadFrame;
    if (value.object.get("rotated")) |rotated| {
        if (rotated == .bool and rotated.bool) return error.RotatedFrame;
    }
    const rect = value.object.get("frame") orelse return error.BadFrame;
    const ms = NumberField(value, "duration") orelse @as(f32, @floatFromInt(DEFAULT_FRAME_MS));
    const frame = Frame{
        .mX = NumberField(rect, "x") orelse return error.BadFrame,
        .mY = NumberField(rect, "y") orelse return error.BadFrame,
        .mW = NumberField(rect, "w") orelse return error.BadFrame,
        .mH = NumberField(rect, "h") orelse return error.BadFrame,
        //a frame shown for no time would never show: at least a millisecond
        .mMs = @max(1, @as(u32, @intFromFloat(@max(0, @round(ms))))),
    };
    if (frame.mW <= 0 or frame.mH <= 0) return error.BadFrame;
    return frame;
}

const TagOrder = struct {
    Name: []const u8,
    /// into the sheet's frames, in the order they are shown
    Frames: []const u32,
};

/// A frame tag's frames from from to to, in the order its direction plays them
fn ParseTag(allocator: std.mem.Allocator, tag: std.json.Value, frame_count: usize) ConvertError!TagOrder {
    if (tag != .object) return error.BadTag;
    const name = switch (tag.object.get("name") orelse return error.BadTag) {
        .string => |text| text,
        else => return error.BadTag,
    };
    if (name.len == 0) return error.BadTag;
    const from_f = NumberField(tag, "from") orelse return error.BadTag;
    const to_f = NumberField(tag, "to") orelse return error.BadTag;
    if (from_f < 0 or to_f < from_f or to_f >= @as(f32, @floatFromInt(frame_count))) return error.BadTag;
    const from: u32 = @intFromFloat(from_f);
    const to: u32 = @intFromFloat(to_f);

    const direction = if (tag.object.get("direction")) |value| switch (value) {
        .string => |text| text,
        else => "forward",
    } else "forward";
    const reverse = std.mem.startsWith(u8, direction, "reverse") or std.mem.eql(u8, direction, "pingpong_reverse");
    const ping_pong = std.mem.startsWith(u8, direction, "pingpong");

    var order: std.ArrayList(u32) = .empty;
    try AppendRun(allocator, &order, from, to, reverse);
    //there and back, without showing either end twice in a row as it loops
    if (ping_pong and to - from >= 2) try AppendRun(allocator, &order, from + 1, to - 1, !reverse);
    return .{ .Name = name, .Frames = order.items };
}

fn AppendRun(allocator: std.mem.Allocator, order: *std.ArrayList(u32), first: u32, last: u32, backwards: bool) !void {
    var i: u32 = 0;
    while (i <= last - first) : (i += 1) try order.append(allocator, if (backwards) last - i else first + i);
}

/// The frames `order` names as an animation: their UVs on a `width` by `height` image, and their durations added up
fn AnimOf(allocator: std.mem.Allocator, name: []const u8, order: []const u32, frames: []const Frame, width: f32, height: f32) !SpriteAnimAsset.FileAnim {
    const rects = try allocator.alloc([4]f32, order.len);
    const ends = try allocator.alloc(u32, order.len);
    var end: u32 = 0;
    for (order, rects, ends) |frame_index, *rect, *frame_end| {
        rect.* = UVRectOf(frames[frame_index], width, height);
        end += frames[frame_index].mMs;
        frame_end.* = end;
    }
    return .{ .Name = name, .Rects = rects, .Ends = ends };
}

/// `frame`'s [u0, v0, u1, v1] on an image `width` by `height` pixels. A frame counts down from the image's top left,
/// UVs up from its bottom left
fn UVRectOf(frame: Frame, width: f32, height: f32) [4]f32 {
    return .{
        frame.mX / width,
        1 - (frame.mY + frame.mH) / height,
        (frame.mX + frame.mW) / width,
        1 - frame.mY / height,
    };
}

/// `object`'s number called `name`, null if it has none
fn NumberField(object: std.json.Value, name: []const u8) ?f32 {
    if (object != .object) return null;
    return switch (object.object.get(name) orelse return null) {
        .integer => |n| @floatFromInt(n),
        .float => |n| @floatCast(n),
        else => null,
    };
}
