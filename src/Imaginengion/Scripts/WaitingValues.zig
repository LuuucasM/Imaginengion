//! The saved values of a script's variables, or of a data file's fields, while there is nowhere to put them: its file is
//! still compiling, or doesn't compile. Held by the component (ScriptComponent, DataComponent) as they were saved, so a save
//! writes them back, and a copy of the object or an undo has them too. Set once it is ready (ScriptValues.TakeWaiting).
//! Which kinds the variables are is only known then, so what an object variable is to point at in a copy of its object is
//! written down for every number that could be one (NoteCopies)
const WaitingValues = @This();

const std = @import("std");
const Entity = @import("../ECSObjects/Entity.zig");
const RefMap = @import("../ECSObjects/ECSObject.zig").RefMap;

/// The values by name, the JSON object ScriptValues.Write makes. Empty while nothing is waiting
mJson: std.ArrayList(u8) = .empty,
/// What the UUIDs among them stand for here, in a copy
mCopies: std.ArrayList(Copy) = .empty,

/// In a copy of an object, saved UUID `mUUID` is that of an entity copied with it, whose copy is `mEntity`, in the same
/// world as the component
pub const Copy = struct {
    mUUID: u64,
    mEntity: Entity.Type,
};

pub fn Deinit(self: *WaitingValues, keep_allocator: std.mem.Allocator) void {
    self.mJson.deinit(keep_allocator);
    self.mCopies.deinit(keep_allocator);
    self.* = .{};
}

pub fn Clone(self: *const WaitingValues, keep_allocator: std.mem.Allocator) !WaitingValues {
    var copy: WaitingValues = .{ .mJson = try self.mJson.clone(keep_allocator) };
    errdefer copy.mJson.deinit(keep_allocator);
    copy.mCopies = try self.mCopies.clone(keep_allocator);
    return copy;
}

pub fn IsSet(self: *const WaitingValues) bool {
    return self.mJson.items.len != 0;
}

/// Has `values` wait, in place of any that did
pub fn Set(self: *WaitingValues, keep_allocator: std.mem.Allocator, values: std.json.Value) !void {
    var out: std.Io.Writer.Allocating = .init(keep_allocator);
    errdefer out.deinit();
    var jw: std.json.Stringify = .{ .writer = &out.writer };
    try jw.write(values);
    self.Deinit(keep_allocator);
    self.mJson = out.toArrayList();
}

/// The values, made in `scratch_allocator`
pub fn Parse(self: *const WaitingValues, scratch_allocator: std.mem.Allocator) !std.json.Value {
    return try std.json.parseFromSliceLeaky(std.json.Value, scratch_allocator, self.mJson.items, .{ .allocate = .alloc_always });
}

/// Writes them as they were saved, laid out like the rest of the file
pub fn Write(self: *const WaitingValues, jw: anytype) !void {
    //where a component is written from, there is no scratch memory to be had
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    if (self.Parse(arena.allocator())) |values| {
        return try jw.write(values);
    } else |_| {}
    //no memory to parse them in: all on one line then
    try jw.beginWriteRaw();
    try jw.writer.writeAll(self.mJson.items);
    jw.endWriteRaw();
}

/// In a copy, once everything copied along with it is there: writes down whose copy each UUID among the values now stands for
pub fn NoteCopies(self: *WaitingValues, keep_allocator: std.mem.Allocator, scratch_allocator: std.mem.Allocator, ref_map: *const RefMap) !void {
    if (!self.IsSet()) return;
    //a copy of a copy
    for (self.mCopies.items) |*copy| {
        if (ref_map.mEntities.get(copy.mEntity)) |entity| copy.mEntity = entity.mID;
    }
    const values = try self.Parse(scratch_allocator);
    if (values != .object) return;
    for (values.object.values()) |value| {
        const uuid = UUIDOf(value) orelse continue;
        if (self.CopyOf(uuid) != null) continue;
        const entity = ref_map.mByUUID.get(uuid) orelse continue;
        try self.mCopies.append(keep_allocator, .{ .mUUID = uuid, .mEntity = entity.mID });
    }
}

pub fn CopyOf(self: *const WaitingValues, uuid: u64) ?Entity.Type {
    for (self.mCopies.items) |copy| {
        if (copy.mUUID == uuid) return copy.mEntity;
    }
    return null;
}

/// The UUID an object variable was saved as, null for a value that can't be one
pub fn UUIDOf(value: std.json.Value) ?u64 {
    return switch (value) {
        .integer => |i| if (i < 0) null else @intCast(i),
        .number_string => |s| std.fmt.parseInt(u64, s, 10) catch null,
        else => null,
    };
}
