//! The scheduler (Core/Scheduler.zig): what of the loop's timed work runs a pass, decided at the start of it from the
//! time the pass started and the length of the last one. No window, GPU or audio device needed. Run with
//! `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Scheduler = @import("../../Core/Scheduler.zig");
const PhysicsManager = @import("../../Physics/PhysicsManager.zig");
const AudioManager = @import("../../AudioManager/AudioManager.zig");
const WorldClocks = @import("../../Core/WorldClocks.zig");
const Timer = @import("../../Core/Timer.zig");

/// An engine context nothing has been started on: all the scheduler reads is plain data
fn NewContext() !*EngineContext {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    engine_context.* = .{};
    return engine_context;
}

test "physics steps are decided at the start of the pass, per world, the leftover time carried over" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;

    //two and a half steps: two now, half a step left over
    engine_context.mDT = 2.5 * PhysicsManager.PHYSICS_DT;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 2), scheduler.HowMany(.Physics, .Game));

    //three quarters more: one step, a quarter left over (well clear of a step, so rounding can't tip it)
    engine_context.mDT = 0.75 * PhysicsManager.PHYSICS_DT;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(u32, 1), scheduler.HowMany(.Physics, .Game));

    //a world the program doesn't step takes none, and builds none up for when it does
    try std.testing.expectEqual(@as(u32, 0), scheduler.HowMany(.Physics, .Simulate));
    engine_context.mDT = 0.5 * PhysicsManager.PHYSICS_DT;
    scheduler.BeginLoop(engine_context, 0, &.{.Simulate});
    try std.testing.expectEqual(@as(u32, 0), scheduler.HowMany(.Physics, .Simulate));
    //and the world that was stepped last pass takes none this one
    try std.testing.expectEqual(@as(u32, 0), scheduler.HowMany(.Physics, .Game));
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

test "a running world's clocks move on by the pass's length, the rest stand still" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;
    const game = &engine_context.mGameWorld.mClocks;
    const simulate = &engine_context.mSimulateWorld.mClocks;

    //an eighth of a second: exact as an f32, and under the hitch cap
    engine_context.mDT = 0.125;
    const eighth: i64 = 125 * std.time.ns_per_ms;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    for (std.enums.values(WorldClocks.Clock)) |clock| {
        try std.testing.expectEqual(2 * eighth, game.Now(clock));
        try std.testing.expectEqual(eighth, game.LastNow(clock));
        try std.testing.expectEqual(eighth, game.Step(clock));
        try std.testing.expectEqual(@as(i64, 0), simulate.Now(clock));
    }
    try std.testing.expectEqual(@as(f32, 0.125), game.StepSeconds(.Game));

    //a pass the world doesn't run: it stands still, and nothing reads as having moved this pass
    scheduler.BeginLoop(engine_context, 0, &.{.Simulate});
    try std.testing.expectEqual(2 * eighth, game.Now(.Game));
    try std.testing.expectEqual(game.Now(.Game), game.LastNow(.Game));
    try std.testing.expectEqual(@as(i64, 0), game.Step(.Game));
    try std.testing.expectEqual(eighth, simulate.Now(.Game));

    game.Reset();
    try std.testing.expectEqual(@as(i64, 0), game.Now(.Game));
    try std.testing.expectEqual(@as(i64, 0), game.LastNow(.Game));
}

test "a long pass moves the clocks, and so physics, at most MAX_STEP_NS" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;

    //a breakpoint held for half a minute
    engine_context.mDT = 30;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(WorldClocks.MAX_STEP_NS, engine_context.mGameWorld.mClocks.Step(.Game));
    //a quarter second is 15 steps; f32 rounding in the leftover time may leave the last one for the next pass
    const steps = scheduler.HowMany(.Physics, .Game);
    try std.testing.expect(steps >= 14 and steps <= 15);
}

test "a paused game's Game clock, and so its physics, stands still while the Unscaled clock moves on" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;
    const clocks = &engine_context.mGameWorld.mClocks;

    engine_context.mDT = 0.125;
    const eighth: i64 = 125 * std.time.ns_per_ms;
    clocks.SetPaused(true);
    try std.testing.expect(clocks.IsPaused());
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(i64, 0), clocks.Now(.Game));
    try std.testing.expectEqual(@as(i64, 0), clocks.Step(.Game));
    try std.testing.expectEqual(@as(f32, 0), clocks.StepSeconds(.Game));
    try std.testing.expectEqual(eighth, clocks.Now(.Unscaled));
    try std.testing.expectEqual(@as(u32, 0), scheduler.HowMany(.Physics, .Game));

    //going on is one pass's time, not the paused ones as well
    clocks.SetPaused(false);
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(eighth, clocks.Now(.Game));
    try std.testing.expectEqual(2 * eighth, clocks.Now(.Unscaled));
}

test "a scaled game's Game clock moves the pass times the scale, the Unscaled clock the whole pass" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;
    const clocks = &engine_context.mGameWorld.mClocks;

    engine_context.mDT = 0.125;
    const eighth: i64 = 125 * std.time.ns_per_ms;
    clocks.SetScale(0.5);
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@divExact(eighth, 2), clocks.Step(.Game));
    try std.testing.expectEqual(eighth, clocks.Step(.Unscaled));

    clocks.SetScale(2);
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(2 * eighth, clocks.Step(.Game));

    //never backwards
    clocks.SetScale(-1);
    try std.testing.expectEqual(@as(f32, 0), clocks.Scale());
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
    try std.testing.expectEqual(@as(i64, 0), clocks.Step(.Game));
}

test "a timer on the Game clock doesn't end while the game is paused, one on the Unscaled clock does" {
    const engine_context = try NewContext();
    defer std.heap.page_allocator.destroy(engine_context);
    const scheduler = &engine_context.mScheduler;
    const clocks = &engine_context.mGameWorld.mClocks;

    const game_timer = Timer.Init(clocks.Now(.Game), Timer.Seconds(0.1), false, .Game);
    const unscaled_timer = Timer.Init(clocks.Now(.Unscaled), Timer.Seconds(0.1), false, .Unscaled);
    clocks.SetPaused(true);
    engine_context.mDT = 0.125;
    scheduler.BeginLoop(engine_context, 0, &.{.Game});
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
