//! The editor's undo at random (Undo/Histories.zig): actions of every kind, some of them failing, drags, undo and redo in any
//! order, and the world is always what it was at that step, down to the ids it gives out next. Run with
//! `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Histories = @import("../../Undo/Histories.zig");
const TestUndo = @import("TestUndo.zig").TestUndo;
const TimelineTests = @import("../Core/TimelineTests.zig");
const Snapshot = TimelineTests.Snapshot;
const Change = TimelineTests.Change;

fn DoSome(engine_context: *EngineContext, world: *WorldManager, change: Change, random: std.Random, fails: bool) !void {
    try TimelineTests.DoChange(engine_context, world, change, random);
    if (random.boolean()) try TimelineTests.DoChange(engine_context, world, random.enumValue(Change), random);
    if (fails) return error.ChangedMyMind;
}

test "at random, done, failed, dragged, undone and redone, the world is always what it was at that step" {
    for ([_]u64{ 1, 2, 3 }) |seed| {
        const fixture = try TestUndo.Init();
        defer fixture.Deinit();
        const engine_context = fixture.mEngineContext;
        const world = fixture.World();
        for (0..6) |_| _ = try fixture.NewEntity("Start");
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();

        //the world after each step there is, the first before any of them
        var worlds: std.ArrayList(Snapshot) = .empty;
        try worlds.append(arena.allocator(), try .Of(arena.allocator(), world));
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        const buffer = &fixture.mHistories.mMain;
        var most: usize = 0;
        var undone: usize = 0;
        for (0..600) |_| {
            switch (random.uintLessThan(u32, 10)) {
                0...4 => {
                    if (random.uintLessThan(u32, 3) == 0) fixture.mHistories.NewPress();
                    const change = random.enumValue(Change);
                    const fails = random.uintLessThan(u32, 5) == 0;
                    const args = .{ engine_context, world, change, random, fails };
                    const done = buffer.mDone;
                    const newest = buffer.mNextID;
                    const result = if (random.boolean())
                        Histories.RecordDrag(engine_context, world, @tagName(change), DoSome, args)
                    else
                        Histories.Record(engine_context, world, @tagName(change), DoSome, args);
                    try std.testing.expectEqual(fails, if (result) false else |_| true);
                    if (buffer.mNextID == newest) {
                        try std.testing.expectEqual(done, buffer.mDone);
                    } else {
                        try std.testing.expect(!fails);
                        //merged into the newest, a step of its own, or one of its own at the limit, which drops the oldest
                        if (buffer.mDone == done and done < buffer.mLimit) {
                            worlds.shrinkRetainingCapacity(done);
                        } else if (buffer.mDone == done and buffer.ToUndo().?.mEntries > 1) {
                            worlds.shrinkRetainingCapacity(done);
                        } else if (buffer.mDone == done) {
                            _ = worlds.orderedRemove(0);
                        } else worlds.shrinkRetainingCapacity(done + 1);
                        try worlds.append(arena.allocator(), try .Of(arena.allocator(), world));
                    }
                },
                5...7 => undone += @intFromBool(try fixture.Undo()),
                else => _ = try fixture.Redo(),
            }
            try std.testing.expectEqual(world.mTimeline.mCount, buffer.mEntries);
            try std.testing.expectEqual(worlds.items.len, buffer.mSteps.items.len + 1);
            try worlds.items[buffer.mDone].ExpectNow(arena.allocator(), world);
            most = @max(most, buffer.mSteps.items.len);
            _ = engine_context._Internal.ScratchArena.reset(.retain_capacity);
        }
        try std.testing.expect(undone > 60 and most > 10);
    }
}
