//! GPU Keep's TLSF (Renderer/backends/vulkan/TLSF.zig): ranges handed out inside chunks, freed in two steps (Waiting, then
//! Free once the GPU is done), merged, grown and shrunk in place, and old ids caught
const std = @import("std");
const TLSF = @import("../../Renderer/backends/vulkan/TLSF.zig");

const KB = 1024;
const MB = 1024 * 1024;

/// Frees `id` and releases it straight away, as if the GPU were already done with it
fn FreeNow(tlsf: *TLSF, id: TLSF.Id) !void {
    _ = try tlsf.Free(id);
    tlsf.Release(id);
}

test "ranges are handed out one after another, sized up to whole grains" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const chunk = try tlsf.AddChunk(1 * MB);

    const a = (try tlsf.Alloc(1000, 1)).?;
    try std.testing.expectEqual(chunk, a.Chunk);
    try std.testing.expectEqual(0, a.Offset);
    try std.testing.expectEqual(1024, a.Size);
    const b = (try tlsf.Alloc(TLSF.GRAIN, 1)).?;
    try std.testing.expectEqual(1024, b.Offset);
    try std.testing.expectEqual(1024 + TLSF.GRAIN, tlsf.ChunkOf(chunk).Used);
}

test "an aligned range starts at its alignment, and the padding in front is free for others" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    _ = try tlsf.AddChunk(1 * MB);

    _ = (try tlsf.Alloc(TLSF.GRAIN, 1)).?;
    const aligned = (try tlsf.Alloc(4 * KB, 64 * KB)).?;
    try std.testing.expectEqual(64 * KB, aligned.Offset);
    //the gap left in front of it takes the next small range
    const small = (try tlsf.Alloc(1 * KB, 1)).?;
    try std.testing.expect(small.Offset < 64 * KB);
}

test "a full chunk says no, and a new chunk takes the next range" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const first = try tlsf.AddChunk(64 * KB);

    const all = (try tlsf.Alloc(64 * KB, 1)).?;
    try std.testing.expectEqual(first, all.Chunk);
    try std.testing.expectEqual(null, try tlsf.Alloc(1, 1));

    const second = try tlsf.AddChunk(64 * KB);
    const next = (try tlsf.Alloc(1, 1)).?;
    try std.testing.expectEqual(second, next.Chunk);
    try std.testing.expectEqual(0, next.Offset);
}

test "freed ranges merge with free neighbours, so a chunk emptied is whole again" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const chunk = try tlsf.AddChunk(16 * KB);

    const a = (try tlsf.Alloc(4 * KB, 1)).?;
    const b = (try tlsf.Alloc(4 * KB, 1)).?;
    const c = (try tlsf.Alloc(8 * KB, 1)).?;
    try std.testing.expectEqual(null, try tlsf.Alloc(1, 1));

    //a and b freed: one range of 8 KB at the start, which an 8 KB request fits
    try FreeNow(&tlsf, b.Id);
    try FreeNow(&tlsf, a.Id);
    const ab = (try tlsf.Alloc(8 * KB, 1)).?;
    try std.testing.expectEqual(0, ab.Offset);

    try FreeNow(&tlsf, ab.Id);
    try FreeNow(&tlsf, c.Id);
    try std.testing.expectEqual(0, tlsf.ChunkOf(chunk).Used);
    //only possible with the chunk one free range again
    const whole = try tlsf.AllocWhole(chunk);
    try std.testing.expectEqual(16 * KB, whole.Size);
    try FreeNow(&tlsf, whole.Id);
    tlsf.RemoveChunk(chunk);
    try std.testing.expectEqual(null, try tlsf.Alloc(1, 1));
}

test "a waiting range stays out of reach until it is released" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const chunk = try tlsf.AddChunk(8 * KB);

    const a = (try tlsf.Alloc(8 * KB, 1)).?;
    _ = try tlsf.Free(a.Id);
    //the GPU may still read it: still counted, nothing handed out from it
    try std.testing.expectEqual(8 * KB, tlsf.ChunkOf(chunk).Used);
    try std.testing.expectEqual(null, try tlsf.Alloc(1, 1));

    tlsf.Release(a.Id);
    try std.testing.expectEqual(0, tlsf.ChunkOf(chunk).Used);
    try std.testing.expect((try tlsf.Alloc(1, 1)) != null);
}

test "freeing twice, or with an old copy of an id, is caught" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    _ = try tlsf.AddChunk(8 * KB);

    const a = (try tlsf.Alloc(4 * KB, 1)).?;
    _ = try tlsf.Free(a.Id);
    try std.testing.expectError(error.StaleBlock, tlsf.Free(a.Id));
    tlsf.Release(a.Id);
    try std.testing.expectError(error.StaleBlock, tlsf.Free(a.Id));

    //the same memory handed out again gets a fresh id: the old copy still can't free it
    const b = (try tlsf.Alloc(4 * KB, 1)).?;
    try std.testing.expectEqual(a.Offset, b.Offset);
    try std.testing.expect(a.Id != b.Id);
    try std.testing.expectError(error.StaleBlock, tlsf.Free(a.Id));
    try std.testing.expectEqual(TLSF.State.Used, tlsf.Lookup(b.Id).?.State);
    try std.testing.expectError(error.StaleBlock, tlsf.Grow(a.Id, 8 * KB));
    try std.testing.expectError(error.StaleBlock, tlsf.Shrink(a.Id, 1 * KB));
}

test "a range grows in place into the free range after it, and not into a used one" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const chunk = try tlsf.AddChunk(16 * KB);

    const a = (try tlsf.Alloc(4 * KB, 1)).?;
    const b = (try tlsf.Alloc(4 * KB, 1)).?;
    //b in the way
    try std.testing.expectEqual(null, try tlsf.Grow(a.Id, 6 * KB));
    try std.testing.expectEqual(4 * KB, tlsf.Lookup(a.Id).?.Size);

    try FreeNow(&tlsf, b.Id);
    try std.testing.expectEqual(2 * KB, (try tlsf.Grow(a.Id, 6 * KB)).?);
    const grown = tlsf.Lookup(a.Id).?;
    try std.testing.expectEqual(0, grown.Offset);
    try std.testing.expectEqual(6 * KB, grown.Size);
    try std.testing.expectEqual(6 * KB, tlsf.ChunkOf(chunk).Used);
    //what was left after it is still free
    const rest = (try tlsf.Alloc(10 * KB, 1)).?;
    try std.testing.expectEqual(6 * KB, rest.Offset);
    //the chunk is full now, so there is nothing to grow into
    try std.testing.expectEqual(null, try tlsf.Grow(a.Id, 7 * KB));
}

test "a shrunk range's end waits for the GPU, then is free again" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const chunk = try tlsf.AddChunk(8 * KB);

    const a = (try tlsf.Alloc(8 * KB, 1)).?;
    const tail = (try tlsf.Shrink(a.Id, 3 * KB)).?;
    try std.testing.expectEqual(3 * KB, tlsf.Lookup(a.Id).?.Size);
    try std.testing.expectEqual(TLSF.State.Waiting, tlsf.Lookup(tail).?.State);
    try std.testing.expectEqual(8 * KB, tlsf.ChunkOf(chunk).Used);
    try std.testing.expectEqual(null, try tlsf.Alloc(1, 1));

    tlsf.Release(tail);
    try std.testing.expectEqual(3 * KB, tlsf.ChunkOf(chunk).Used);
    const after = (try tlsf.Alloc(5 * KB, 1)).?;
    try std.testing.expectEqual(3 * KB, after.Offset);
    //nothing to cut off: nothing waits
    try std.testing.expectEqual(null, try tlsf.Shrink(a.Id, 3 * KB));
}

test "many ranges of many sizes, freed in a jumble, leave every chunk whole" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    const chunks = [_]u32{ try tlsf.AddChunk(4 * MB), try tlsf.AddChunk(4 * MB) };

    var prng = std.Random.DefaultPrng.init(42);
    const random = prng.random();
    var ids: std.ArrayList(TLSF.Id) = .empty;
    defer ids.deinit(std.testing.allocator);
    for (0..400) |_| {
        const size = random.intRangeAtMost(u64, 1, 40 * KB);
        const alignment = @as(u64, 1) << random.intRangeAtMost(u6, 0, 14);
        const placement = (try tlsf.Alloc(size, alignment)) orelse break;
        try std.testing.expect(placement.Offset % alignment == 0);
        try ids.append(std.testing.allocator, placement.Id);
    }
    try std.testing.expect(ids.items.len > 100);
    random.shuffle(TLSF.Id, ids.items);
    for (ids.items) |id| try FreeNow(&tlsf, id);
    for (chunks) |chunk| {
        try std.testing.expectEqual(0, tlsf.ChunkOf(chunk).Used);
        const whole = try tlsf.AllocWhole(chunk);
        try std.testing.expectEqual(4 * MB, whole.Size);
    }
    try std.testing.expectEqual(2, tlsf.UsedCount());
}

test "handed out ranges never overlap" {
    var tlsf = TLSF.Init(std.testing.allocator);
    defer tlsf.Deinit();
    _ = try tlsf.AddChunk(1 * MB);

    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    var live: std.ArrayList(TLSF.Placement) = .empty;
    defer live.deinit(std.testing.allocator);
    for (0..2000) |_| {
        if (live.items.len > 0 and random.boolean()) {
            const placement = live.swapRemove(random.uintLessThan(usize, live.items.len));
            try FreeNow(&tlsf, placement.Id);
        } else if (try tlsf.Alloc(random.intRangeAtMost(u64, 1, 16 * KB), @as(u64, 1) << random.intRangeAtMost(u6, 0, 12))) |placement| {
            for (live.items) |other| {
                try std.testing.expect(placement.Offset + placement.Size <= other.Offset or other.Offset + other.Size <= placement.Offset);
            }
            try live.append(std.testing.allocator, placement);
        }
    }
}
