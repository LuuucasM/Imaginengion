//! RadixSort against the standard library's sort, on lists of every kind of order. Run with `zig build test-engine`.
const std = @import("std");
const RadixSort = @import("../../Core/RadixSort.zig");
const allocator = std.testing.allocator;

const Order = enum { Random, FewValues, Reversed, TwoRuns, OneOutOfPlace, LowestLast, OnlyHighBytes };

fn Fill(comptime T: type, order: Order, items: []T, random: std.Random) void {
    const high = @bitSizeOf(T) - 8;
    for (items, 0..) |*item, i| {
        const n: T = @intCast(i);
        item.* = switch (order) {
            .Random => random.int(T),
            .FewValues => random.uintLessThan(T, 3),
            .Reversed => @as(T, @intCast(items.len)) - n,
            .TwoRuns => (n % @as(T, @intCast(items.len / 2 + 1))) * 7,
            .OneOutOfPlace => if (i == items.len / 3) std.math.maxInt(T) else n,
            .LowestLast => if (i + 1 == items.len) 0 else n + 1,
            .OnlyHighBytes => @as(T, random.int(u8)) << high,
        };
    }
}

test "it sorts as the standard sort does, whatever the order and length" {
    var prng = std.Random.DefaultPrng.init(0x50F7);
    const random = prng.random();
    inline for (.{ u32, u64 }) |T| {
        for ([_]usize{ 0, 1, 2, 63, 64, 65, 300, 5000 }) |len| {
            for (std.enums.values(Order)) |order| {
                const items = try allocator.alloc(T, len);
                defer allocator.free(items);
                Fill(T, order, items, random);
                const expected = try allocator.dupe(T, items);
                defer allocator.free(expected);
                std.mem.sort(T, expected, {}, std.sort.asc(T));
                try RadixSort.Sort(T, allocator, items);
                try std.testing.expectEqualSlices(T, expected, items);
            }
        }
    }
}

test "a list that is sorted already, or short, takes no memory" {
    var items: [500]u32 = undefined;
    for (&items, 0..) |*item, i| item.* = @intCast(i * 3);
    try RadixSort.Sort(u32, std.testing.failing_allocator, &items);
    try std.testing.expectEqual(@as(u32, 1497), items[499]);
    var short = [_]u32{ 5, 1, 4 };
    try RadixSort.Sort(u32, std.testing.failing_allocator, &short);
    try std.testing.expectEqualSlices(u32, &.{ 1, 4, 5 }, &short);
}
