//! The scheduler (Core/Scheduler.zig): what of the loop's timed work runs a pass, decided at the start of it from the
//! time the pass started and the length of the last one. No window, GPU or audio device needed. Run with
//! `zig build test-engine`.
const std = @import("std");
const TestClocks = @import("TestClocks.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Scheduler = @import("../../Core/Scheduler.zig");
const TickRates = @import("../../Core/TickRates.zig");
const AudioManager = @import("../../AudioManager/AudioManager.zig");
const WorldClocks = @import("../../Core/WorldClocks.zig");
const Timer = @import("../../Core/Timer.zig");

/// A step at a new project's rates
const STEP_SECONDS = (TickRates.Rates{}).StepSeconds();

/// An engine context nothing has been started on: all the scheduler reads is plain data
fn NewContext() !*EngineContext {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    engine_context.* = .{};
    return engine_context;
}

test "no pass renders without a renderer to take a frame from, whatever the frame limit says" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;

    //no limit, so the limit says every pass may render: it's taking the window image that decides, and there is no
    //device here to take one from (the renderer was never started)
    try std.testing.expect(engine_context.mRenderer.mFrameLimiter.IsDue(0));
    scheduler.BeginLoop(engine_context, 1234, &.{});
    try std.testing.expect(!scheduler.CanRun(.Render));
    try std.testing.expect(!engine_context.mRenderer.BeginFrame(engine_context));
    try std.testing.expectEqual(@as(i96, 1234), scheduler.LoopStart());
}

test "the audio is mixed while its buffer is below the target" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;

    scheduler.BeginLoop(engine_context, 0, &.{});
    try std.testing.expect(scheduler.CanRun(.AudioMix));

    //topped up to the target: nothing to mix until the device takes some
    const samples: [AudioManager.TARGET_FRAMES * AudioManager.AUDIO_CHANNELS]f32 = @splat(0);
    _ = engine_context.mAudioManager.mOutputBuffer.PushSlice(&samples);
    scheduler.BeginLoop(engine_context, 0, &.{});
    try std.testing.expect(!scheduler.CanRun(.AudioMix));
}

test "the stats are refreshed on the first pass, then every STATS_REFRESH_SECONDS" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;

    //powers of two, so four of them add up to exactly STATS_REFRESH_SECONDS
    engine_context.mDT = Scheduler.STATS_REFRESH_SECONDS / 4;
    scheduler.BeginLoop(engine_context, 0, &.{});
    try std.testing.expect(scheduler.CanRun(.StatsRefresh));

    for (0..3) |_| {
        scheduler.BeginLoop(engine_context, 0, &.{});
        try std.testing.expect(!scheduler.CanRun(.StatsRefresh));
    }
    scheduler.BeginLoop(engine_context, 0, &.{});
    try std.testing.expect(scheduler.CanRun(.StatsRefresh));
}

const TICK_NS = std.time.ns_per_s / 60;

test "a tick moves the Unscaled clock, a game step the Game clock, and each stands still while the other moves" {
    var clocks: WorldClocks = .{};
    clocks.BeginTick();
    try std.testing.expectEqual(@as(i64, TICK_NS), clocks.Now(.Unscaled));
    try std.testing.expectEqual(@as(i64, 0), clocks.LastNow(.Unscaled));
    try std.testing.expectEqual(@as(i64, 0), clocks.Now(.Game));

    clocks.AddGameTime();
    try std.testing.expect(clocks.NextStep());
    try std.testing.expectEqual(@as(i64, TICK_NS), clocks.Now(.Game));
    try std.testing.expectEqual(@as(i64, 0), clocks.LastNow(.Game));
    try std.testing.expectEqual(clocks.Now(.Unscaled), clocks.LastNow(.Unscaled));
    try std.testing.expectEqual(STEP_SECONDS, clocks.StepSeconds(.Game));
    try std.testing.expectEqual(STEP_SECONDS, clocks.StepSeconds(.Unscaled));
    try std.testing.expect(!clocks.NextStep());

    clocks.BeginTick();
    try std.testing.expectEqual(clocks.Now(.Game), clocks.LastNow(.Game));

    //nothing adds up: an hour of ticks is an hour to the nanosecond
    clocks.Reset();
    for (0..60 * 60 * 60) |_| TestClocks.Tick(&clocks);
    for (std.enums.values(WorldClocks.Clock)) |clock| try std.testing.expectEqual(@as(i64, 3600 * std.time.ns_per_s), clocks.Now(clock));
}

test "a paused game's Game clock stands still while the Unscaled clock moves on" {
    var clocks: WorldClocks = .{};
    clocks.SetPaused(true);
    TestClocks.Advance(&clocks, TestClocks.QUARTER);
    try std.testing.expectEqual(@as(i64, 0), clocks.Now(.Game));
    try std.testing.expectEqual(@as(f32, 0), clocks.StepSeconds(.Game));
    try std.testing.expectEqual(TestClocks.QUARTER, clocks.Now(.Unscaled));

    //going on is from there, without the paused time
    clocks.SetPaused(false);
    TestClocks.Advance(&clocks, TestClocks.QUARTER);
    try std.testing.expectEqual(TestClocks.QUARTER, clocks.Now(.Game));
    try std.testing.expectEqual(2 * TestClocks.QUARTER, clocks.Now(.Unscaled));
}

test "at another speed the game steps are as long, and only come more or less often" {
    var clocks: WorldClocks = .{};
    clocks.SetScale(0.5);
    clocks.BeginTick();
    //what a held port's link moves gameplay by, the tick's share of game time
    try std.testing.expectEqual(STEP_SECONDS * 0.5, clocks.StepSeconds(.Game));
    clocks.AddGameTime();
    try std.testing.expect(!clocks.NextStep());
    clocks.BeginTick();
    clocks.AddGameTime();
    try std.testing.expect(clocks.NextStep());
    try std.testing.expectEqual(STEP_SECONDS, clocks.StepSeconds(.Game));
    try std.testing.expectEqual(@as(i64, TICK_NS), clocks.Now(.Game));

    //never backwards
    clocks.SetScale(-1);
    try std.testing.expectEqual(@as(f32, 0), clocks.Scale());
    clocks.BeginTick();
    clocks.AddGameTime();
    try std.testing.expect(!clocks.NextStep());
}

test "a step that pauses the game is the last one of its tick" {
    var clocks: WorldClocks = .{};
    clocks.SetScale(3);
    clocks.BeginTick();
    clocks.AddGameTime();
    try std.testing.expect(clocks.NextStep());
    clocks.SetPaused(true);
    try std.testing.expect(!clocks.NextStep());
}

test "a timer on the Game clock doesn't end while the game is paused, one on the Unscaled clock does" {
    var clocks: WorldClocks = .{};
    const game_timer = Timer.Init(clocks.Now(.Game), TICK_NS, false, .Game);
    const unscaled_timer = Timer.Init(clocks.Now(.Unscaled), TICK_NS, false, .Unscaled);
    clocks.SetPaused(true);
    TestClocks.Tick(&clocks);
    try std.testing.expect(!game_timer.EndedBetween(clocks.LastNow(.Game), clocks.Now(.Game)));
    try std.testing.expect(!game_timer.Done(clocks.Now(.Game)));
    try std.testing.expect(unscaled_timer.EndedBetween(clocks.LastNow(.Unscaled), clocks.Now(.Unscaled)));
}

test "a game starting over is unpaused at speed 1" {
    var clocks: WorldClocks = .{};
    clocks.SetPaused(true);
    clocks.SetScale(0.25);
    clocks.Reset();
    try std.testing.expect(!clocks.IsPaused());
    try std.testing.expectEqual(@as(f32, 1), clocks.Scale());
}

/// How many ticks are due over `passes` passes of `dt_ns` each
fn TicksOver(clocks: *WorldClocks, passes: usize, dt_ns: i64) u32 {
    var ticks: u32 = 0;
    for (0..passes) |_| ticks += clocks.TakeDueTicks(dt_ns);
    return ticks;
}

/// How many game steps the next tick has
fn StepsOfTick(clocks: *WorldClocks) u32 {
    const before = clocks.mGameStep;
    TestClocks.Tick(clocks);
    return @intCast(clocks.mGameStep - before);
}

/// How many game steps `ticks` ticks have
fn StepsOver(clocks: *WorldClocks, ticks: usize) u32 {
    var steps: u32 = 0;
    for (0..ticks) |_| steps += StepsOfTick(clocks);
    return steps;
}

test "a second of passes is a second's ticks, however long each pass is" {
    //250, 125 and 20 passes a second
    for ([_]i64{ 4, 8, 50 }) |pass_ms| {
        var clocks: WorldClocks = .{};
        const passes: usize = @intCast(@divExact(1000, pass_ms));
        try std.testing.expectEqual(@as(u32, 60), TicksOver(&clocks, passes, pass_ms * std.time.ns_per_ms));
        //and nothing is lost over a longer time: the leftover is exact
        try std.testing.expectEqual(@as(u32, 60 * 60), TicksOver(&clocks, 60 * passes, pass_ms * std.time.ns_per_ms));
        try std.testing.expectEqual(@as(i64, 0), clocks.mTickLeftover);
    }
}

test "a pass has at most MAX_TICKS_PER_PASS ticks, and the time past them is dropped" {
    var clocks: WorldClocks = .{};
    try std.testing.expectEqual(WorldClocks.MAX_TICKS_PER_PASS, clocks.TakeDueTicks(30 * std.time.ns_per_s));
    //a breakpoint held for a year or a clock gone backwards doesn't upset it
    try std.testing.expectEqual(WorldClocks.MAX_TICKS_PER_PASS, clocks.TakeDueTicks(std.math.maxInt(i64)));
    clocks.Reset();
    try std.testing.expectEqual(@as(u32, 0), clocks.TakeDueTicks(-std.time.ns_per_s));
    try std.testing.expectEqual(@as(u32, 1), clocks.TakeDueTicks(17 * std.time.ns_per_ms));
}

test "the scheduler has each running world's ticks, paused or not, and none for the rest" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;

    //a sixteenth of a second is 3.75 ticks
    engine_context.mDT = 0.0625;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 3), scheduler.HowMany(.Tick, .Game));
    try std.testing.expectEqual(@as(u32, 0), scheduler.HowMany(.Tick, .Simulate));

    engine_context.mGameWorld.mClocks.SetPaused(true);
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 4), scheduler.HowMany(.Tick, .Game));

    scheduler.BeginLoop(engine_context, 0, &.{});
    try std.testing.expectEqual(@as(u32, 0), scheduler.HowMany(.Tick, .Game));
}

test "a tick has one game step at normal speed, fewer or more at another, none while paused" {
    var clocks: WorldClocks = .{};
    for (0..60) |_| try std.testing.expectEqual(@as(u32, 1), StepsOfTick(&clocks));
    try std.testing.expectEqual(@as(u64, 60), clocks.mTick);

    //half speed: every second tick
    clocks.SetScale(0.5);
    for (0..10) |_| {
        try std.testing.expectEqual(@as(u32, 0), StepsOfTick(&clocks));
        try std.testing.expectEqual(@as(u32, 1), StepsOfTick(&clocks));
    }
    clocks.SetScale(2);
    for (0..10) |_| try std.testing.expectEqual(@as(u32, 2), StepsOfTick(&clocks));
    //one that doesn't divide evenly still comes to its share
    clocks.SetScale(0.3);
    const steps = StepsOver(&clocks, 1000);
    try std.testing.expect(steps >= 299 and steps <= 301);
    clocks.SetScale(0);
    try std.testing.expectEqual(@as(u32, 0), StepsOver(&clocks, 100));

    //paused: the ticks still count
    clocks.SetScale(1);
    clocks.SetPaused(true);
    const before = clocks.mTick;
    try std.testing.expectEqual(@as(u32, 0), StepsOver(&clocks, 100));
    try std.testing.expectEqual(before + 100, clocks.mTick);

    clocks.Reset();
    try std.testing.expectEqual(@as(u64, 0), clocks.mTick);
}

test "a world keeps the rates its game started with until it starts over" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;
    const clocks = &engine_context.mGameWorld.mClocks;

    engine_context.mTickRates.SetTicksPerSecond(32);
    engine_context.mDT = 0.125;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 4), scheduler.HowMany(.Tick, .Game));

    engine_context.mTickRates.SetTicksPerSecond(16);
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 4), scheduler.HowMany(.Tick, .Game));

    clocks.Reset();
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 2), scheduler.HowMany(.Tick, .Game));
}
