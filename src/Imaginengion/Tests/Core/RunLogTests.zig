//! Holding one run of a game against another (Core/RunLog.zig): two that are the same have no differences, and each kind of
//! difference is found at the tick it first shows. Run with `zig build test-engine`.
const std = @import("std");
const RunLog = @import("../../Core/RunLog.zig");
const Entry = @import("../../Core/WorldHash.zig").Entry;

const allocator = std.testing.allocator;

fn EntryOf(id: u32, field: []const u8, hash: u64) Entry {
    return .{
        .mKey = .{ .mKind = .Entity, .mComponent = 3, .mField = std.hash.Fnv1a_32.hash(field), .mID = id },
        .mHash = hash,
        .mComponent = "Thing",
        .mField = field,
    };
}

/// A run of four ticks: one thing always the same, one changing each tick, one there only in ticks 2 and 3
fn TickOf(tick: u32, buffer: *[3]Entry) []const Entry {
    buffer[0] = EntryOf(1, "still", 10);
    buffer[1] = EntryOf(1, "moving", 100 + tick);
    buffer[2] = EntryOf(2, "still", 20);
    return if (tick == 2 or tick == 3) buffer else buffer[0..2];
}

fn Recorded() !RunLog {
    var log: RunLog = .empty;
    var buffer: [3]Entry = undefined;
    for (1..5) |tick| try log.Add(allocator, @intCast(tick), TickOf(@intCast(tick), &buffer));
    return log;
}

test "the same run again has no differences, and only what changed was written down" {
    var log = try Recorded();
    defer log.Deinit(allocator);
    //still once, moving four times, the third there and gone
    try std.testing.expectEqual(@as(usize, 1 + 4 + 2), log.mRecords.items.len);
    log.mStates.clearRetainingCapacity();
    var buffer: [3]Entry = undefined;
    for (1..5) |tick| try log.Compare(allocator, @intCast(tick), TickOf(@intCast(tick), &buffer));
    try std.testing.expectEqual(@as(usize, 0), log.Differences().len);
}

test "each field's first difference is found, the earliest first: another value, one missing, one extra" {
    var log = try Recorded();
    defer log.Deinit(allocator);
    log.mStates.clearRetainingCapacity();
    var buffer: [3]Entry = undefined;
    for (1..5) |tick_index| {
        const tick: u32 = @intCast(tick_index);
        var entries: std.ArrayList(Entry) = .empty;
        defer entries.deinit(allocator);
        for (TickOf(tick, &buffer)) |entry| {
            //the third is there from tick 3 only
            if (tick == 2 and entry.mKey.mID == 2) continue;
            try entries.append(allocator, entry);
        }
        if (tick == 3) entries.items[1].mHash += 1;
        if (tick == 4) try entries.append(allocator, EntryOf(9, "new", 1));
        try log.Compare(allocator, tick, entries.items);
    }
    const differences = log.Differences();
    try std.testing.expectEqual(@as(usize, 3), differences.len);
    try std.testing.expectEqual(@as(u32, 2), differences[0].mTick);
    try std.testing.expectEqual(.Missing, differences[0].mWhat);
    try std.testing.expectEqualStrings("still", differences[0].mField);
    try std.testing.expectEqual(@as(u32, 3), differences[1].mTick);
    try std.testing.expectEqual(.Value, differences[1].mWhat);
    try std.testing.expectEqualStrings("moving", differences[1].mField);
    try std.testing.expectEqual(@as(u32, 4), differences[2].mTick);
    try std.testing.expectEqual(.Extra, differences[2].mWhat);
    try std.testing.expectEqualStrings("new", differences[2].mField);
}
