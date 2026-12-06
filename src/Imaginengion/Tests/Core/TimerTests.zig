//! Timers (Core/Timer.zig): plain values worked out from a clock's now, so these need no engine. Run with
//! `zig build test-engine`.
const std = @import("std");
const Timer = @import("../../Core/Timer.zig");

const S = std.time.ns_per_s;

test "a timer that ends once is done at its length, and ends on the pass it gets there" {
    const timer = Timer.Init(10 * S, 2 * S, false, .Game);

    try std.testing.expectEqual(@as(i64, S), timer.Elapsed(11 * S));
    try std.testing.expectEqual(@as(i64, S), timer.Left(11 * S));
    try std.testing.expect(!timer.Done(11 * S));
    try std.testing.expect(timer.Done(12 * S));
    try std.testing.expectEqual(@as(i64, 0), timer.Left(20 * S));

    //it ends on the pass that reaches its length, and on no other
    try std.testing.expect(!timer.EndedBetween(10 * S, 11 * S));
    try std.testing.expect(timer.EndedBetween(11 * S, 12 * S));
    try std.testing.expect(!timer.EndedBetween(12 * S, 13 * S));
}

test "a repeating timer ends each time it goes past its length, once for a long pass, and never drifts" {
    const timer = Timer.Init(0, 2 * S, true, .Game);

    try std.testing.expect(timer.EndedBetween(S, 2 * S));
    try std.testing.expect(!timer.EndedBetween(2 * S, 3 * S));
    try std.testing.expect(timer.EndedBetween(3 * S, 4 * S));
    //three lengths gone by in one pass: it ends once
    try std.testing.expect(timer.EndedBetween(4 * S, 10 * S));
    //still on the same beat a thousand lengths on
    try std.testing.expect(timer.EndedBetween(2000 * S - 1, 2000 * S));
    try std.testing.expectEqual(@as(i64, S), timer.Left(2001 * S));
    try std.testing.expect(!timer.Done(5000 * S));
}

test "a paused timer holds still and goes on from there when resumed" {
    var timer = Timer.Init(0, 4 * S, false, .Game);

    timer.Pause(S);
    try std.testing.expectEqual(@as(i64, S), timer.Elapsed(100 * S));
    try std.testing.expect(!timer.EndedBetween(S, 100 * S));

    timer.Resume(100 * S);
    try std.testing.expectEqual(@as(i64, 2 * S), timer.Elapsed(101 * S));
    try std.testing.expect(timer.EndedBetween(102 * S, 103 * S));
}

test "a speed change goes on from where the timer is, and backwards counts down to 0" {
    var timer = Timer.Init(0, 4 * S, false, .Game);

    //a second in, then half speed: two more seconds on the clock are one of the timer's
    timer.SetSpeed(S, 0.5);
    try std.testing.expectEqual(@as(i64, 2 * S), timer.Elapsed(3 * S));
    try std.testing.expect(timer.EndedBetween(6 * S, 7 * S));

    //speed 0 holds still like a pause
    var held = Timer.Init(0, 4 * S, false, .Game);
    held.SetSpeed(S, 0);
    try std.testing.expectEqual(@as(i64, S), held.Elapsed(50 * S));

    //backwards from the start counts down from its length, and ends at 0
    var back: Timer = .{ .mLength = 4 * S, .mSpeed = -1 };
    back.Restart(0);
    try std.testing.expectEqual(@as(i64, 3 * S), back.Left(S));
    try std.testing.expect(!back.Done(S));
    try std.testing.expect(back.EndedBetween(3 * S, 4 * S));
    try std.testing.expect(back.Done(4 * S));
}

test "a timer made or changed partway looks back no further than that" {
    //a repeating timer made at 5 s, checked over a pass that started before it: nothing has gone by yet
    const timer = Timer.Init(5 * S, 2 * S, true, .Game);
    try std.testing.expect(!timer.EndedBetween(4 * S, 5 * S));
    try std.testing.expect(timer.EndedBetween(6 * S, 7 * S));

    //ended this pass, then slowed: the next pass doesn't end it again
    var slowed = Timer.Init(0, 2 * S, false, .Game);
    try std.testing.expect(slowed.EndedBetween(S, 2 * S));
    slowed.SetSpeed(2 * S, 0.3);
    try std.testing.expect(!slowed.EndedBetween(2 * S, 3 * S));
}

test "Seconds rounds to the nearest nanosecond" {
    try std.testing.expectEqual(@as(i64, 1_500_000_000), Timer.Seconds(1.5));
    try std.testing.expectEqual(@as(i64, 100_000_000), Timer.Seconds(0.1));
}
