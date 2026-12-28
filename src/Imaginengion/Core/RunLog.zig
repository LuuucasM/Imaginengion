//! What a played world was after every tick of a run (WorldHash), kept small by only writing down what changed, and another
//! run held against it: a Log is filled by one run (Add) and compared with by the next (Compare), which finds the first
//! tick each field of each kind of component came out differently. One wrong value soon makes others wrong, so the
//! earliest differences are the ones to look at.
const std = @import("std");
const WorldHash = @import("WorldHash.zig");
const Key = WorldHash.Key;
const Entry = WorldHash.Entry;

const RunLog = @This();

/// One hash that changed, as it is kept in a file. A hash of GONE is one that isn't there any more
pub const Record = extern struct {
    mTick: u32,
    mID: u32,
    mField: u32,
    mKind: u8,
    mComponent: u8,
    _Pad: [2]u8 = .{ 0, 0 },
    mHash: u64,

    fn Of(tick: u32, key: Key, hash: u64) Record {
        return .{ .mTick = tick, .mID = key.mID, .mField = key.mField, .mKind = @intFromEnum(key.mKind), .mComponent = key.mComponent, .mHash = hash };
    }

    fn KeyOf(self: Record) Key {
        return .{ .mKind = @enumFromInt(self.mKind), .mComponent = self.mComponent, .mField = self.mField, .mID = self.mID };
    }
};
const GONE: u64 = 0;

/// The first time a field of a kind of component wasn't the same
pub const Difference = struct {
    mTick: u32,
    mKey: Key,
    mWhat: enum {
        /// there in both, with another value
        Value,
        /// only this run has it
        Extra,
        /// only the run in the log had it
        Missing,
    },
    mComponent: []const u8 = "",
    /// Empty when this run has never had one to know its name from, and for a tag
    mField: []const u8 = "",
};

/// A field of a kind of component, whichever object it is on
const Field = struct { mKind: WorldHash.Kind, mComponent: u8, mField: u32 };

const State = struct { mHash: u64, mTick: u32 };

pub const empty: RunLog = .{};

mRecords: std.ArrayList(Record) = .empty,
/// Each hash as of the last tick: of this run while it is being filled, of the run in the log while it is compared with
mStates: std.AutoArrayHashMapUnmanaged(Key, State) = .empty,
/// While comparing: how many of mRecords are in mStates, the first differences, and the names seen
mRead: usize = 0,
mDifferences: std.AutoArrayHashMapUnmanaged(Field, Difference) = .empty,
mNames: std.AutoHashMapUnmanaged(Field, [2][]const u8) = .empty,

pub fn Deinit(self: *RunLog, allocator: std.mem.Allocator) void {
    self.mRecords.deinit(allocator);
    self.mStates.deinit(allocator);
    self.mDifferences.deinit(allocator);
    var names = self.mNames.valueIterator();
    while (names.next()) |pair| {
        for (pair) |name| allocator.free(name);
    }
    self.mNames.deinit(allocator);
    self.* = .empty;
}

/// Writes down what changed in tick `tick`, whose world is `entries`
pub fn Add(self: *RunLog, allocator: std.mem.Allocator, tick: u32, entries: []const Entry) !void {
    for (entries) |entry| {
        const state = try self.mStates.getOrPut(allocator, entry.mKey);
        const changed = !state.found_existing or state.value_ptr.mHash != entry.mHash;
        state.value_ptr.* = .{ .mHash = entry.mHash, .mTick = tick };
        if (changed) try self.mRecords.append(allocator, .Of(tick, entry.mKey, entry.mHash));
    }
    var i: usize = 0;
    while (i < self.mStates.count()) {
        if (self.mStates.values()[i].mTick == tick) {
            i += 1;
            continue;
        }
        try self.mRecords.append(allocator, .Of(tick, self.mStates.keys()[i], GONE));
        self.mStates.swapRemoveAt(i);
    }
}

/// Holds tick `tick` of this run, whose world is `entries`, against the same tick of the run in the log. Tick by tick from
/// the first
pub fn Compare(self: *RunLog, allocator: std.mem.Allocator, tick: u32, entries: []const Entry) !void {
    while (self.mRead < self.mRecords.items.len and self.mRecords.items[self.mRead].mTick <= tick) : (self.mRead += 1) {
        const record = self.mRecords.items[self.mRead];
        if (record.mHash == GONE) {
            _ = self.mStates.swapRemove(record.KeyOf());
        } else try self.mStates.put(allocator, record.KeyOf(), .{ .mHash = record.mHash, .mTick = 0 });
    }

    for (entries) |entry| {
        const names = try self.mNames.getOrPut(allocator, FieldOf(entry.mKey));
        if (!names.found_existing) names.value_ptr.* = .{ try allocator.dupe(u8, entry.mComponent), try allocator.dupe(u8, entry.mField) };
        if (self.mStates.getPtr(entry.mKey)) |state| {
            state.mTick = tick;
            if (state.mHash != entry.mHash) try self.Note(allocator, tick, entry.mKey, .Value);
        } else try self.Note(allocator, tick, entry.mKey, .Extra);
    }
    for (self.mStates.keys(), self.mStates.values()) |key, state| {
        if (state.mTick != tick) try self.Note(allocator, tick, key, .Missing);
    }
}

fn FieldOf(key: Key) Field {
    return .{ .mKind = key.mKind, .mComponent = key.mComponent, .mField = key.mField };
}

fn Note(self: *RunLog, allocator: std.mem.Allocator, tick: u32, key: Key, what: @FieldType(Difference, "mWhat")) !void {
    const first = try self.mDifferences.getOrPut(allocator, FieldOf(key));
    if (first.found_existing) return;
    const names: [2][]const u8 = self.mNames.get(FieldOf(key)) orelse .{ WorldHash.ComponentName(key), "" };
    first.value_ptr.* = .{ .mTick = tick, .mKey = key, .mWhat = what, .mComponent = names[0], .mField = names[1] };
}

/// The first difference of each field that has one, the earliest first
pub fn Differences(self: *RunLog) []const Difference {
    const Sort = struct {
        mValues: []const Difference,
        pub fn lessThan(sort: @This(), a: usize, b: usize) bool {
            const one = sort.mValues[a];
            const other = sort.mValues[b];
            if (one.mTick != other.mTick) return one.mTick < other.mTick;
            //a component's fields together, the world's own state first: other things come from it
            const one_key = one.mKey;
            const other_key = other.mKey;
            const one_kind = if (one_key.mKind == .World) 0 else @intFromEnum(one_key.mKind) + 1;
            const other_kind = if (other_key.mKind == .World) 0 else @intFromEnum(other_key.mKind) + 1;
            if (one_kind != other_kind) return one_kind < other_kind;
            if (one_key.mComponent != other_key.mComponent) return one_key.mComponent < other_key.mComponent;
            return one_key.mID < other_key.mID;
        }
    };
    self.mDifferences.sort(Sort{ .mValues = self.mDifferences.values() });
    return self.mDifferences.values();
}
