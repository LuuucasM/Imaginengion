//! Drawing a played world between its game steps (Core/DrawBlend.zig): what moves is drawn moving evenly however the passes
//! of the loop fall against the ticks, what jumps or has just come is drawn in place, and the game's own places are never
//! the drawn ones. No window and no GPU. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const DrawBlend = @import("../../Core/DrawBlend.zig");
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickRerun = @import("../../Programs/TickRerun.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const KinematicBodyTag = EntityComponents.KinematicBodyTag;
const Quat = @import("../../Math/MathTypes.zig").Quat;

const TICK: f32 = 1.0 / 60.0 + 0.00001;
/// 0.1 a game step
const SPEED: f32 = 6;

const TestGame = struct {
    mEngineContext: *EngineContext,
    mInput: TickInput = .empty,
    mRerun: TickRerun = .empty,
    mScene: Scene = .uninit,
    mMover: Entity = .uninit,
    /// Run for each tick's input, told whether something was pressed in it. Not null: a tick can be run again
    mOnInput: ?*const fn (*TestGame, bool) anyerror!void = null,

    /// A world with one body moving along x
    fn Init() !*TestGame {
        const self = try std.heap.page_allocator.create(TestGame);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try engine_context.mGameWorld.Init(engine_context);
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mMover = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try self.mMover.AddComponent(engine_context, RigidBodyComponent{});
        try self.mMover.SetBodyType(engine_context, KinematicBodyTag);
        self.mMover.GetComponentMut(RigidBodyComponent).?.SetVelocity(.{ .x = SPEED, .y = 0, .z = 0 });
        return self;
    }

    fn Deinit(self: *TestGame) void {
        const engine_context = self.mEngineContext;
        self.mInput.Deinit(engine_context.Keep());
        self.mRerun.Deinit(engine_context.Keep());
        engine_context.mGameWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn HandOutInput(self: *TestGame, _: *EngineContext, input: *const TickInput) !void {
        if (self.mOnInput) |on_input| try on_input(self, input.HasPress());
    }

    pub fn BeforeTick(self: *TestGame, engine_context: *EngineContext) !void {
        if (self.mOnInput != null) try TickRerun.BeginEntry(engine_context, &engine_context.mGameWorld);
    }

    pub fn AfterTick(_: *TestGame, engine_context: *EngineContext) !void {
        try TickRerun.EndEntry(engine_context, &engine_context.mGameWorld);
    }

    /// Something pressed, for the next pass
    fn Press(self: *TestGame) !void {
        try self.mInput.mEntries.append(self.mEngineContext.Keep(), .{ .Event = .{ .KeyboardPressed = .{ ._InputCode = .A, ._Repeat = 0 } } });
    }

    fn Tick(self: *TestGame) u64 {
        return self.mEngineContext.mGameWorld.mClocks.mTick;
    }

    /// Passes up to the first of the next tick
    fn ToNextTick(self: *TestGame, pass: f32) !void {
        const tick = self.Tick();
        while (self.Tick() == tick) try self.Pass(pass);
    }

    fn SetSpeed(self: *TestGame, speed: f32) void {
        self.mMover.GetComponentMut(RigidBodyComponent).?.SetVelocity(.{ .x = speed, .y = 0, .z = 0 });
    }

    fn ExactX(self: *TestGame) f32 {
        return self.mMover.GetComponent(TransformComponent).?.GetTranslation().x;
    }
    pub fn IsPlaying(_: *const TestGame) bool {
        return true;
    }

    /// A pass of the loop coming `seconds` after the last one, up to where its frame is drawn
    fn Pass(self: *TestGame, seconds: f32) !void {
        const engine_context = self.mEngineContext;
        const world = &engine_context.mGameWorld;
        engine_context.mDT = seconds;
        engine_context.mScheduler.BeginLoop(engine_context, 0, &.{.Game});
        try GameTick.Run(.Game, engine_context, self, &self.mInput, &self.mRerun);
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
        try DrawBlend.Blend(engine_context, world);
    }
};

/// Where it is drawn now, along x
fn DrawnX(entity: Entity) f32 {
    return entity.GetComponent(TransformComponent).?.GetWorldPosition().x;
}

test "a steady body is drawn moving steadily, at any frame rate and speed of the game" {
    //speeds whose game steps come evenly spaced over the ticks
    for ([_]f32{ 1, 0.5, 0.25, 2 }) |scale| {
        for ([_]f32{ 1.0 / 144.0, 1.0 / 260.0, 1.0 / 61.0 }) |pass| {
            const game = try TestGame.Init();
            defer game.Deinit();
            game.mEngineContext.mGameWorld.mClocks.SetScale(scale);
            //past the start, when it has just come into the world
            for (0..60) |_| try game.Pass(pass);
            for (0..200) |_| {
                const before = DrawnX(game.mMover);
                try game.Pass(pass);
                try std.testing.expectApproxEqAbs(SPEED * scale * pass, DrawnX(game.mMover) - before, 0.0005);
            }
        }
    }
}

test "at a speed whose steps come unevenly it still never stands still or skips" {
    const pass: f32 = 1.0 / 240.0;
    for ([_]f32{ 0.3, 0.7, 1.5 }) |scale| {
        const game = try TestGame.Init();
        defer game.Deinit();
        game.mEngineContext.mGameWorld.mClocks.SetScale(scale);
        for (0..60) |_| try game.Pass(pass);
        for (0..400) |_| {
            const before = DrawnX(game.mMover);
            try game.Pass(pass);
            const moved = (DrawnX(game.mMover) - before) / (SPEED * scale * pass);
            try std.testing.expect(moved > 0.6 and moved < 1.5);
        }
    }
}

test "the exact places are the game's: a drawn frame changes nothing about where it goes" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const world = &game.mEngineContext.mGameWorld;
    //two and a half ticks: drawn half way through the last step
    try game.Pass(2.5 / 60.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.15), DrawnX(game.mMover), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), game.mMover.GetComponent(TransformComponent).?.GetTranslation().x, 0.0001);

    //a child is placed from its parent's exact place, though the drawn one was there a moment ago
    const child = try game.mMover.CreateChild(game.mEngineContext, .Entity, Entity.DefaultConfig);
    try child.SetTranslation(game.mEngineContext, .{ .x = 1, .y = 0, .z = 0 });
    try game.mEngineContext.mSystems.RunSystem(TransformSystem, game.mEngineContext, .{world});
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), DrawnX(game.mMover), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), DrawnX(child), 0.0001);

    //deleted while drawn: nothing to put back
    try DrawBlend.Blend(game.mEngineContext, world);
    try game.mMover.Delete(game.mEngineContext);
    DrawBlend.Restore(world);
    try std.testing.expectEqual(@as(usize, 0), world.mDrawBlend.mExact.items.len);
}

test "paused, it is drawn going on to where it is and staying there, and going on again doesn't jump back" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const clocks = &game.mEngineContext.mGameWorld.mClocks;
    const pass: f32 = 1.0 / 240.0;
    for (0..30) |_| try game.Pass(pass);
    clocks.SetPaused(true);
    var last = DrawnX(game.mMover);
    for (0..30) |_| {
        try game.Pass(pass);
        try std.testing.expect(DrawnX(game.mMover) >= last);
        last = DrawnX(game.mMover);
    }
    try std.testing.expectEqual(game.mMover.GetComponent(TransformComponent).?.GetTranslation().x, last);
    clocks.SetPaused(false);
    for (0..30) |_| {
        try game.Pass(pass);
        try std.testing.expect(DrawnX(game.mMover) >= last - 0.0001 and DrawnX(game.mMover) - last < 0.05);
        last = DrawnX(game.mMover);
    }
}

test "what jumps is drawn at its new place at once, with what is under it, and what only moves slides there" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    const world = &engine_context.mGameWorld;
    const still = try game.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const under = try still.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    try game.Pass(TICK);

    //the way a step moves things, by hand: before the steps, the move, the step's transform pass
    const Step = struct {
        fn Transforms(context: *EngineContext) !void {
            context.mGameWorld.mDrawBlend.mStepping = true;
            defer context.mGameWorld.mDrawBlend.mStepping = false;
            try context.mSystems.RunSystem(TransformSystem, context, .{&context.mGameWorld});
        }
    };
    DrawBlend.BeforeSteps(world);
    try still.SetTranslation(engine_context, .{ .x = 10, .y = 0, .z = 0 });
    try Step.Transforms(engine_context);
    const fraction = world.mClocks.DrawFraction();
    try std.testing.expect(fraction < 0.1);
    try DrawBlend.Blend(engine_context, world);
    try std.testing.expectApproxEqAbs(10 * fraction, DrawnX(still), 0.001);
    try std.testing.expectApproxEqAbs(10 * fraction, DrawnX(under), 0.001);

    DrawBlend.Restore(world);
    DrawBlend.BeforeSteps(world);
    try still.TeleportTo(engine_context, .{ .x = -20, .y = 0, .z = 0 });
    try Step.Transforms(engine_context);
    try DrawBlend.Blend(engine_context, world);
    try std.testing.expectEqual(@as(f32, -20), DrawnX(still));
    try std.testing.expectEqual(@as(f32, -20), DrawnX(under));

    //new in a step: there at once, not sliding in from the middle of the world
    DrawBlend.Restore(world);
    DrawBlend.BeforeSteps(world);
    const spawned = try game.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try spawned.SetTranslation(engine_context, .{ .x = 5, .y = 0, .z = 0 });
    const copy = try still.Duplicate(engine_context);
    try copy.SetTranslation(engine_context, .{ .x = 7, .y = 0, .z = 0 });
    try Step.Transforms(engine_context);
    try DrawBlend.Blend(engine_context, world);
    try std.testing.expectEqual(@as(f32, 5), DrawnX(spawned));
    try std.testing.expectEqual(@as(f32, 7), DrawnX(copy));

    //put somewhere outside a step, by layout or an edit: there at once
    DrawBlend.Restore(world);
    try still.SetTranslation(engine_context, .{ .x = 3, .y = 0, .z = 0 });
    try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{world});
    try DrawBlend.Blend(engine_context, world);
    try std.testing.expectEqual(@as(f32, 3), DrawnX(still));
}

test "a turn is drawn going the short way round" {
    const Placement = TransformComponent.Placement;
    const axis = @import("../../Math/MathTypes.zig").Vec3(f32){ .x = 0, .y = 0, .z = 1 };
    const from = Placement{ .Rotation = Quat(f32).FromAxisAngle(axis, std.math.degreesToRadians(10)) };
    var target = Quat(f32).FromAxisAngle(axis, std.math.degreesToRadians(50));
    //the same turn, written the other way
    target = .{ .w = -target.w, .x = -target.x, .y = -target.y, .z = -target.z };
    const middle = from.Toward(.{ .Rotation = target }, 0.5).Rotation;
    const expected = Quat(f32).FromAxisAngle(axis, std.math.degreesToRadians(30));
    try std.testing.expectApproxEqAbs(@as(f32, 1), @abs(middle.Dot(expected)), 0.0001);
}

const OnInput = struct {
    fn Nothing(_: *TestGame, _: bool) !void {}
    fn GoWhenPressed(game: *TestGame, pressed: bool) !void {
        if (pressed) game.SetSpeed(SPEED);
    }
    fn StopWhenPressed(game: *TestGame, pressed: bool) !void {
        if (pressed) game.SetSpeed(0);
    }
    fn TurnBackWhenPressed(game: *TestGame, pressed: bool) !void {
        if (pressed) game.SetSpeed(-SPEED);
    }
    fn PauseWhenPressed(game: *TestGame, pressed: bool) !void {
        if (pressed) game.mEngineContext.mGameWorld.mClocks.SetPaused(true);
    }
    fn JumpWhenPressed(game: *TestGame, pressed: bool) !void {
        if (pressed) try game.mMover.TeleportTo(game.mEngineContext, .{ .x = 50, .y = 0, .z = 0 });
    }
    /// Something new each tick, somewhere else when pressed
    fn Make(game: *TestGame, pressed: bool) !void {
        gMade = try game.mScene.CreateEntity(game.mEngineContext, Entity.DefaultConfig);
        try gMade.SetTranslation(game.mEngineContext, .{ .x = if (pressed) 9 else 4, .y = 0, .z = 0 });
    }
};
var gMade: Entity = .uninit;

/// Passes this long: ten to a tick
const TENTH: f32 = 1.0 / 600.0;

test "a press that changes nothing about a body leaves it drawn moving just as steadily" {
    for ([_]f32{ 1, 0.5, 0.25 }) |scale| {
        const game = try TestGame.Init();
        defer game.Deinit();
        game.mOnInput = OnInput.Nothing;
        game.mEngineContext.mGameWorld.mClocks.SetScale(scale);
        for (0..60) |_| try game.Pass(TENTH);
        for (0..200) |pass| {
            const before = DrawnX(game.mMover);
            if (pass % 3 == 0) try game.Press();
            try game.Pass(TENTH);
            try std.testing.expectApproxEqAbs(SPEED * scale * TENTH, DrawnX(game.mMover) - before, 0.0005);
        }
    }
}

test "a body set moving by a press between ticks is drawn sliding off at once, and is where the tick has it by its end" {
    const game = try TestGame.Init();
    defer game.Deinit();
    game.mOnInput = OnInput.GoWhenPressed;
    game.SetSpeed(0);
    for (0..3) |_| try game.ToNextTick(TENTH);
    for (0..4) |_| try game.Pass(TENTH);
    const start = DrawnX(game.mMover);
    try std.testing.expectEqual(game.ExactX(), start);

    const tick = game.Tick();
    try game.Press();
    //five passes left of the tick or so, a tick's movement to make in them
    var last = start;
    const step = SPEED / 60.0;
    while (true) {
        try game.Pass(TENTH);
        if (game.Tick() != tick) break;
        const moved = DrawnX(game.mMover) - last;
        try std.testing.expect(moved > step / 10.0 and moved < step / 4.0);
        last = DrawnX(game.mMover);
    }
    try std.testing.expect(last > start + step * 0.75 and last <= start + step + 0.0001);
    //on from there as steadily as ever
    for (0..30) |_| {
        const moved = DrawnX(game.mMover) - last;
        try std.testing.expect(moved > 0 and moved < step / 4.0);
        last = DrawnX(game.mMover);
        try game.Pass(TENTH);
    }
    try std.testing.expectApproxEqAbs(SPEED * TENTH, DrawnX(game.mMover) - last, 0.0005);
}

/// `on_input` changing where the body goes, pressed for in the middle of a tick and again a little later, is never drawn as a
/// jump, and by the end of the tick the body is drawn where the tick left it
fn ExpectNoJump(on_input: *const fn (*TestGame, bool) anyerror!void) !void {
    const game = try TestGame.Init();
    defer game.Deinit();
    game.mOnInput = on_input;
    for (0..5) |_| try game.ToNextTick(TENTH);
    const tick = game.Tick();
    var last = DrawnX(game.mMover);
    for (0..9) |pass| {
        if (pass == 3 or pass == 5) try game.Press();
        try game.Pass(TENTH);
        if (game.Tick() != tick) break;
        try std.testing.expect(@abs(DrawnX(game.mMover) - last) < SPEED / 60.0 * 0.3);
        last = DrawnX(game.mMover);
    }
    try std.testing.expectApproxEqAbs(game.ExactX(), last, SPEED / 60.0 / 2.0);
    if (on_input != &OnInput.PauseWhenPressed) return;
    //paused from that tick on: it stays there
    for (0..3) |_| try game.ToNextTick(TENTH);
    try std.testing.expectEqual(game.ExactX(), DrawnX(game.mMover));
}

test "a body a press stops, turns back or pauses in the middle of a tick is never drawn jumping" {
    try ExpectNoJump(OnInput.StopWhenPressed);
    try ExpectNoJump(OnInput.TurnBackWhenPressed);
    try ExpectNoJump(OnInput.PauseWhenPressed);
}

test "what a tick run again teleports or makes is drawn there at once" {
    {
        const game = try TestGame.Init();
        defer game.Deinit();
        game.mOnInput = OnInput.JumpWhenPressed;
        for (0..3) |_| try game.ToNextTick(TENTH);
        for (0..4) |_| try game.Pass(TENTH);
        try game.Press();
        try game.Pass(TENTH);
        //there, and on its way through the step that came after
        try std.testing.expect(DrawnX(game.mMover) >= 50 and DrawnX(game.mMover) <= 50 + SPEED / 60.0);
    }
    const game = try TestGame.Init();
    defer game.Deinit();
    game.mOnInput = OnInput.Make;
    for (0..3) |_| try game.ToNextTick(TENTH);
    for (0..2) |_| try game.Pass(TENTH);
    const made = gMade;
    try std.testing.expectEqual(@as(f32, 4), DrawnX(made));
    //the second time what is drawn is sliding already
    for (0..2) |_| {
        try game.Press();
        try game.Pass(TENTH);
        try std.testing.expectEqual(made.mID, gMade.mID);
        try std.testing.expectEqual(@as(f32, 9), DrawnX(gMade));
    }
}

test "a tick put back after all is drawn going on as it was" {
    const game = try TestGame.Init();
    defer game.Deinit();
    game.mOnInput = OnInput.Nothing;
    const engine_context = game.mEngineContext;
    const world = &engine_context.mGameWorld;
    for (0..60) |_| try game.Pass(TENTH);
    for (0..40) |_| {
        const before = DrawnX(game.mMover);
        //what TickRerun does when the press is for something else then
        try DrawBlend.KeepDrawn(world);
        try std.testing.expect(world.mTimeline.Back(engine_context));
        try std.testing.expect(world.mTimeline.Forward(engine_context));
        try game.Pass(TENTH);
        try std.testing.expectApproxEqAbs(SPEED * TENTH, DrawnX(game.mMover) - before, 0.0005);
    }

    //gone back for good, as the editor does: drawn where it is, with no slide left over for when that tick comes again
    try game.ToNextTick(TENTH);
    try game.Press();
    try game.Pass(TENTH);
    try std.testing.expect(world.mDrawBlend.mSlide != null);
    try std.testing.expect(world.mTimeline.Back(engine_context));
    try std.testing.expect(world.mDrawBlend.mSlide == null);
    try DrawBlend.Blend(engine_context, world);
    try std.testing.expectEqual(game.ExactX(), DrawnX(game.mMover));
}
