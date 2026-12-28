//! A world's timers started from code (Core/CodeTimers.zig) and the handle to one (ECSObjects/CodeTimer.zig): they go
//! by the world's clocks, the handle pauses, speeds up and cancels its timer, does nothing once it has gone (an old
//! handle never reaches a new timer in its slot), and they go with the world's game: cleared with it, and a copy of the
//! world starts with none. No window and no GPU. Run with `zig build test-engine`.
const std = @import("std");
const TestClocks = @import("TestClocks.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Timer = @import("../../Core/Timer.zig");
const CodeTimers = @import("../../Core/CodeTimers.zig");
const CodeTimer = @import("../../ECSObjects/CodeTimer.zig");
const FieldKind = @import("../../Scripts/ScriptABI.zig").FieldKind;

const S = std.time.ns_per_s;
const STEP = TestClocks.QUARTER;

const TestWorld = struct {
    mEngineContext: *EngineContext,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        self.mEngineContext.* = .{};
        try self.mEngineContext.mEditorWorld.Init(self.mEngineContext);
        //play mode's copy of the world
        try self.mEngineContext.mSimulateWorld.Init(self.mEngineContext);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mSimulateWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }
};

test "a code timer counts down on its world's clock from when it starts" {
    const tw = try TestWorld.Init();
    defer tw.Deinit();
    const engine_context = tw.mEngineContext;
    const world = &engine_context.mEditorWorld;

    //started a second into the game: its 2 s count from then
    TestClocks.Advance(&world.mClocks, STEP);
    TestClocks.Advance(&world.mClocks, STEP);
    TestClocks.Advance(&world.mClocks, STEP);
    TestClocks.Advance(&world.mClocks, STEP);
    const fuse = try CodeTimers.Start(world, engine_context, .{ .mLength = 2 * S }, null);
    try std.testing.expect(fuse.IsActive());
    try std.testing.expectEqual(@as(usize, 1), world.mCodeTimers.Count());
    try std.testing.expectEqual(@as(i64, 2 * S), fuse.Left());

    TestClocks.Advance(&world.mClocks, STEP);
    TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, 3 * S / 2), fuse.Left());
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), fuse.LeftSeconds(), 0.0001);
    try std.testing.expect(!fuse.Get().?.Done(world.mClocks.Now(.Game)));

    for (0..6) |_| TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, 0), fuse.Left());
    try std.testing.expect(fuse.Get().?.Done(world.mClocks.Now(.Game)));
}

test "a code timer's handle pauses it, resumes it and changes its speed" {
    const tw = try TestWorld.Init();
    defer tw.Deinit();
    const engine_context = tw.mEngineContext;
    const world = &engine_context.mEditorWorld;

    const timer = try CodeTimers.Start(world, engine_context, .{ .mLength = 4 * S }, null);
    TestClocks.Advance(&world.mClocks, STEP);
    timer.Pause();
    try std.testing.expect(timer.IsPaused());
    for (0..4) |_| TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, 4 * S - STEP), timer.Left());

    timer.Resume();
    try std.testing.expect(!timer.IsPaused());
    timer.SetSpeed(2);
    TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, 4 * S - 3 * STEP), timer.Left());

    //started paused, it holds still until resumed
    const held = try CodeTimers.Start(world, engine_context, .{ .mLength = S, .mPaused = true }, null);
    TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, S), held.Left());
    held.Resume();
    TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, S - STEP), held.Left());
}

test "a code timer on the unscaled clock keeps going while the game is paused" {
    const tw = try TestWorld.Init();
    defer tw.Deinit();
    const engine_context = tw.mEngineContext;
    const world = &engine_context.mEditorWorld;

    const game = try CodeTimers.Start(world, engine_context, .{ .mLength = S }, null);
    const unscaled = try CodeTimers.Start(world, engine_context, .{ .mLength = S, .mClock = .Unscaled }, null);
    world.mClocks.SetPaused(true);
    TestClocks.Advance(&world.mClocks, STEP);
    try std.testing.expectEqual(@as(i64, S), game.Left());
    try std.testing.expectEqual(@as(i64, S - STEP), unscaled.Left());
}

test "a cancelled code timer has gone, and its old handle never reaches the timer made in its place" {
    const tw = try TestWorld.Init();
    defer tw.Deinit();
    const engine_context = tw.mEngineContext;
    const world = &engine_context.mEditorWorld;

    const old = try CodeTimers.Start(world, engine_context, .{ .mLength = S }, null);
    try old.Cancel(engine_context);
    try std.testing.expect(!old.IsActive());
    try std.testing.expectEqual(@as(usize, 0), world.mCodeTimers.Count());
    try std.testing.expectEqual(@as(i64, 0), old.Left());
    try std.testing.expect(old.Get() == null);
    //cancelling again does nothing
    try old.Cancel(engine_context);

    const new = try CodeTimers.Start(world, engine_context, .{ .mLength = 3 * S }, null);
    try std.testing.expect(!old.IsActive());
    old.Pause();
    try old.Cancel(engine_context);
    try std.testing.expect(new.IsActive());
    try std.testing.expect(!new.IsPaused());
    try std.testing.expectEqual(@as(i64, 3 * S), new.Left());
}

test "an empty code timer handle does nothing and reads as nothing left" {
    const tw = try TestWorld.Init();
    defer tw.Deinit();
    const engine_context = tw.mEngineContext;

    var handle: CodeTimer = .{};
    try std.testing.expect(!handle.IsActive());
    try std.testing.expectEqual(@as(i64, 0), handle.Left());
    try std.testing.expect(!handle.IsPaused());
    handle.Pause();
    handle.Resume();
    handle.SetSpeed(3);
    try handle.Cancel(engine_context);

    //emptying one leaves its timer running
    handle = try CodeTimers.Start(&engine_context.mEditorWorld, engine_context, .{ .mLength = S }, null);
    handle.Invalidate();
    try std.testing.expect(!handle.IsActive());
    try std.testing.expectEqual(@as(usize, 1), engine_context.mEditorWorld.mCodeTimers.Count());
}

test "code timers go when their world is cleared, and a copy of the world starts with none" {
    const tw = try TestWorld.Init();
    defer tw.Deinit();
    const engine_context = tw.mEngineContext;
    const world = &engine_context.mEditorWorld;

    _ = try CodeTimers.Start(world, engine_context, .{ .mLength = S }, null);
    _ = try CodeTimers.Start(world, engine_context, .{ .mLength = S, .mRepeat = true }, null);
    try world.Copy(engine_context, &engine_context.mSimulateWorld);
    try std.testing.expectEqual(@as(usize, 2), world.mCodeTimers.Count());
    try std.testing.expectEqual(@as(usize, 0), engine_context.mSimulateWorld.mCodeTimers.Count());

    world.clearAndFree(engine_context, .All);
    try std.testing.expectEqual(@as(usize, 0), world.mCodeTimers.Count());
}

test "a code timer handle can be a script variable" {
    comptime std.debug.assert(FieldKind.Of(CodeTimer).? == .CodeTimer);
}
