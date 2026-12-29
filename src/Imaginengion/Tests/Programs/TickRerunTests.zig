//! Presses that come between two ticks (Programs/TickRerun.zig): the newest tick taken back and run again with them, and what
//! waits for the next tick instead. Whatever happens, everything the player does is in exactly one tick, in order. No window
//! or renderer needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickRerun = @import("../../Programs/TickRerun.zig");
const PlayerInput = @import("../../Programs/PlayerInput.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const WindowEvent = @import("../../Events/WindowEventData.zig").EventT;
const Entity = @import("../../ECSObjects/Entity.zig");
const Player = @import("../../ECSObjects/Player.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const UIManager = @import("../../UI/UIManager.zig");
const DisabledTag = EntityComponents.DisabledTag;
const PressedTag = EntityComponents.PressedTag;
const LayoutComponent = EntityComponents.LayoutComponent;
const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const ControlComponent = @import("../../ECSComponents/PComponents.zig").ControlComponent;
const TimelineTickTests = @import("../Core/TimelineTickTests.zig");
const Snapshot = @import("../Core/TimelineTests.zig").Snapshot;

/// A pass exactly a tick long, and a little over so rounding can't tip it under
const TICK: f32 = 1.0 / 60.0 + 0.00001;
const SHORT: f32 = 0.001;

/// A game with a port its player presses with Space and a thing to click, whose newest tick can do something of its own
const TestGame = struct {
    mEngineContext: *EngineContext,
    mWorld: *WorldManager,
    mInput: TickInput = .empty,
    mRerun: TickRerun = .empty,
    mScene: Scene = undefined,
    mPlayer: Player = undefined,
    mPort: Entity = undefined,
    mOtherPort: Entity = undefined,
    mThing: Entity = undefined,
    /// What tick number mActAt does, after its input
    mAct: enum { Nothing, MakeThing, MakePort, PossessOther, EnableThing, OpenMenu, FocusThing } = .Nothing,
    mActAt: u64 = 0,
    mMade: Entity = .uninit,
    /// Keeps every tick's entry, as the editor's Play does to step back (GameStepper), whatever the setting
    mKeepsAll: bool = false,
    /// How many ticks have run, the ones run again too
    mRuns: usize = 0,

    fn Init() !*TestGame {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{ .concurrent_limit = .nothing, .async_limit = .nothing });
        const world = &engine_context.mGameWorld;
        try world.Init(engine_context);
        world.mPlayed = true;
        world.mRandom.Start(7, &world.mClocks);
        const self = try std.heap.page_allocator.create(TestGame);
        self.* = .{ .mEngineContext = engine_context, .mWorld = world };
        self.mScene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mPort = try self.NewPort();
        self.mOtherPort = try self.NewPort();
        self.mThing = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        var config = Player.DefaultConfig;
        config.bAddPossessComponent = true;
        self.mPlayer = try world.CreatePlayer(engine_context, config);
        self.mPlayer.Possess(self.mPort, .{ .Control = true });
        const control = try self.mPlayer.CreateChild(engine_context, .Entity, Player.DefaultConfig);
        _ = try control.AddComponent(engine_context, ControlComponent{
            .mAction = .FromNames(.uninit, "Actions", "Jump"),
            .mInput = ControlInput.Of(.{ .Key = .SPACE }, &.{}),
        });
        try world.ProcessDeletes(engine_context);
        return self;
    }

    fn Deinit(self: *TestGame) void {
        const engine_context = self.mEngineContext;
        self.mInput.Deinit(engine_context.Keep());
        self.mRerun.Deinit(engine_context.Keep());
        self.mWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn NewPort(self: *TestGame) !Entity {
        const port = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        _ = try port.AddComponent(self.mEngineContext, ActionComponent{ .mAction = .FromNames(.uninit, "Actions", "Jump") });
        return port;
    }

    pub fn HandOutInput(self: *TestGame, engine_context: *EngineContext, input: *const TickInput) !void {
        self.mRuns += 1;
        try PlayerInput.HandOut(engine_context, self.mWorld, self, input);
        if (self.mWorld.mClocks.mTick != self.mActAt) return;
        switch (self.mAct) {
            .Nothing => {},
            .MakeThing => self.mMade = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig),
            .MakePort => {
                self.mMade = try self.NewPort();
                self.mPlayer.Possess(self.mMade, .{ .Control = true });
            },
            .PossessOther => self.mPlayer.Possess(self.mOtherPort, .{ .Control = true }),
            .EnableThing => try self.mThing.SetTag(engine_context, DisabledTag, false),
            .OpenMenu => try self.mWorld.mUIManager.mPopupSystem.Open(engine_context, self.mThing, .{ .Opener = self.mPort }),
            .FocusThing => self.mWorld.mUIManager.mInputCaptureSystem.mWaiting = self.mThing,
        }
    }

    pub fn IsPlaying(_: *const TestGame) bool {
        return true;
    }

    pub fn BeforeTick(self: *TestGame, engine_context: *EngineContext) !void {
        if (!self.mKeepsAll) return try TickRerun.BeginEntry(engine_context, self.mWorld);
        if (!self.mWorld.mTimeline.mIsOn) try self.mWorld.mTimeline.Start(engine_context);
        self.mWorld.mTimeline.Begin(engine_context);
    }

    pub fn AfterTick(self: *TestGame, engine_context: *EngineContext) !void {
        if (self.mKeepsAll) return try self.mWorld.mTimeline.End(engine_context);
        try TickRerun.EndEntry(engine_context, self.mWorld);
    }

    /// A pass of the loop coming `seconds` after the last one, which runs `runs` ticks, the ones run again too
    fn Pass(self: *TestGame, seconds: f32, runs: usize) !void {
        const engine_context = self.mEngineContext;
        engine_context.mDT = seconds;
        engine_context.mScheduler.BeginLoop(engine_context, 0, &.{.Game});
        const before = self.mRuns;
        try GameTick.Run(.Game, engine_context, self, &self.mInput, &self.mRerun);
        try std.testing.expectEqual(runs, self.mRuns - before);
    }

    fn Event(self: *TestGame, event: WindowEvent) !void {
        try self.mInput.mEntries.append(self.mEngineContext.Keep(), .{ .Event = event });
    }

    fn Space(self: *TestGame, down: bool) !void {
        try self.Event(if (down) .{ .KeyboardPressed = .{ ._InputCode = .SPACE, ._Repeat = 0 } } else .{ .KeyboardReleased = .{ ._InputCode = .SPACE } });
    }

    fn PressOn(self: *TestGame, target: Entity) !void {
        try self.mInput.AddPointer(self.mEngineContext.Keep(), .{ .mAt = .{ .Target = target }, .mOverGame = true });
        try self.Event(.{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } });
    }

    /// The tick after this one does `act`
    fn NextTickDoes(self: *TestGame, act: @FieldType(TestGame, "mAct")) void {
        self.mAct = act;
        self.mActAt = self.mWorld.mClocks.mTick + 1;
    }

    fn IsDown(port: Entity) bool {
        return port.GetComponent(ActionComponent).?.mOn;
    }

    /// When `port` last went down
    fn WentDownAt(port: Entity) i64 {
        return port.GetComponent(ActionComponent).?.mStartTime;
    }
};

test "a key pressed between two ticks is in the newest one, which is run again" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const clocks = &game.mWorld.mClocks;
    for (0..3) |_| try game.Pass(TICK, 1);
    //nothing pressed: nothing to run
    try game.Pass(SHORT, 0);
    //only the newest tick can be taken back
    try std.testing.expectEqual(@as(usize, 1), game.mWorld.mTimeline.mCount);

    try game.Space(true);
    try game.Pass(SHORT, 1);
    try std.testing.expectEqual(@as(u64, 3), clocks.mTick);
    try std.testing.expectEqual(@as(u64, 3), clocks.mGameStep);
    try std.testing.expect(TestGame.IsDown(game.mPort));
    try std.testing.expectEqual(clocks.Now(.Unscaled), TestGame.WentDownAt(game.mPort));
    try std.testing.expectEqual(@as(usize, 0), game.mInput.mEntries.items.len);
    //once: the next pass has nothing new
    try game.Pass(SHORT, 0);

    //let go of in the same tick: that has the press as well, a tap
    const went_down = TestGame.WentDownAt(game.mPort);
    try game.Space(false);
    try game.Pass(SHORT, 1);
    try std.testing.expectEqual(@as(u64, 3), clocks.mTick);
    try std.testing.expect(!TestGame.IsDown(game.mPort));
    try std.testing.expectEqual(went_down, TestGame.WentDownAt(game.mPort));
    try std.testing.expectEqual(@as(usize, 2), game.mRerun.mTaken.mEntries.items.len);

    //and none of it is in the next
    try game.Pass(TICK, 1);
    try std.testing.expectEqual(@as(u64, 4), clocks.mTick);
    try std.testing.expectEqual(went_down, TestGame.WentDownAt(game.mPort));
}

test "a key in a pass with a tick due goes in that tick, and no tick is run again" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Pass(TICK, 1);
    try game.Space(true);
    try game.Pass(TICK, 1);
    try std.testing.expectEqual(@as(u64, 2), game.mWorld.mClocks.mTick);
    try std.testing.expect(TestGame.IsDown(game.mPort));
    //before the first tick there is none to run again
    const fresh = try TestGame.Init();
    defer fresh.Deinit();
    try fresh.Space(true);
    try fresh.Pass(SHORT, 0);
    try fresh.Pass(TICK, 1);
    try std.testing.expect(TestGame.IsDown(fresh.mPort));
}

test "with Instant Presses off a key waits for the next tick" {
    for ([_]bool{ false, true }) |keeps_all| {
        const game = try TestGame.Init();
        defer game.Deinit();
        game.mKeepsAll = keeps_all;
        game.mEngineContext.mTickRates.SetInstantPresses(false);
        try game.Pass(TICK, 1);
        try std.testing.expectEqual(keeps_all, game.mWorld.mTimeline.mIsOn);
        try game.Space(true);
        try game.Pass(SHORT, 0);
        try std.testing.expect(!TestGame.IsDown(game.mPort));
        try game.Pass(TICK, 1);
        try std.testing.expect(TestGame.IsDown(game.mPort));
    }
}

test "the mouse moving and a held key repeating never run a tick again, and a rerun leaves the movement for the next" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Pass(TICK, 1);
    game.mInput.mMouse.mMoved = .{ .x = 3, .y = 0 };
    game.mInput.mMouse.mScrolled = .{ .x = 0, .y = 1 };
    try game.mInput.AddPointer(game.mEngineContext.Keep(), .{ .mAt = .{ .Target = game.mThing }, .mOverGame = true });
    try game.Event(.{ .KeyboardPressed = .{ ._InputCode = .SPACE, ._Repeat = 1 } });
    try game.Pass(SHORT, 0);

    try game.Space(true);
    try game.Pass(SHORT, 1);
    try std.testing.expectEqual(@as(f32, 3), game.mInput.mMouse.mMoved.x);
    try std.testing.expectEqual(@as(f32, 0), game.mRerun.mTaken.mMouse.mMoved.x);
    //the wheel's turn goes with its event
    try std.testing.expectEqual(@as(f32, 0), game.mInput.mMouse.mScrolled.y);
    try std.testing.expectEqual(@as(f32, 1), game.mRerun.mTaken.mMouse.mScrolled.y);
    try game.Pass(TICK, 1);
    try std.testing.expectEqual(@as(f32, 3), game.mRerun.mTaken.mMouse.mMoved.x);
}

test "a click on what the newest tick made waits for the next, with what comes after it" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Pass(TICK, 1);
    game.NextTickDoes(.MakeThing);
    try game.Pass(TICK, 1);
    const made = game.mMade;
    try game.PressOn(made);
    try game.Pass(SHORT, 0);
    //the thing is still there, untouched
    try std.testing.expect(made.IsActive());
    try std.testing.expect(!made.HasComponent(PressedTag));
    //a key that could have been in the newest tick waits behind the click
    try game.Space(true);
    try game.Pass(SHORT, 0);
    try std.testing.expect(!TestGame.IsDown(game.mPort));

    try game.Pass(TICK, 1);
    try std.testing.expect(made.HasComponent(PressedTag));
    try std.testing.expect(TestGame.IsDown(game.mPort));
    //from here on it was there before, and a click on it is heard at once
    try game.Event(.{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } });
    try game.Pass(SHORT, 1);
    try std.testing.expect(!made.HasComponent(PressedTag));
}

test "a click on what was there before is heard at once" {
    const game = try TestGame.Init();
    defer game.Deinit();
    game.NextTickDoes(.MakeThing);
    try game.Pass(TICK, 1);
    const made = game.mMade;
    try game.PressOn(game.mThing);
    try game.Pass(SHORT, 1);
    try std.testing.expect(game.mThing.HasComponent(PressedTag));
    //made again, the same
    try std.testing.expect(made.IsActive());
    try std.testing.expectEqual(made.mID, game.mMade.mID);
}

test "a press waits when the newest tick changed who hears it" {
    const Case = struct {
        fn Waits(act: @FieldType(TestGame, "mAct"), is_click: bool) !*TestGame {
            const game = try TestGame.Init();
            errdefer game.Deinit();
            const engine_context = game.mEngineContext;
            if (act == .EnableThing) try game.mThing.SetTag(engine_context, DisabledTag, true);
            if (act == .OpenMenu) {
                _ = try game.mThing.AddComponent(engine_context, EntityComponents.UIElementComponent{});
                _ = try UIManager.ElementOf(game.mThing).?.AddComponent(engine_context, UIComponents.PopupComponent{});
                _ = try game.mThing.AddComponent(engine_context, LayoutComponent{ .mCollapsed = true });
            }
            try game.Pass(TICK, 1);
            game.NextTickDoes(act);
            try game.Pass(TICK, 1);
            if (is_click) try game.PressOn(game.mThing) else try game.Space(true);
            try game.Pass(SHORT, 0);
            try game.Pass(TICK, 1);
            try std.testing.expectEqual(@as(usize, 0), game.mInput.mEntries.items.len);
            return game;
        }
    };
    {
        //a new port the player controls from that tick on: it hears the key, not the old one
        const game = try Case.Waits(.MakePort, false);
        defer game.Deinit();
        try std.testing.expect(TestGame.IsDown(game.mMade));
        try std.testing.expect(!TestGame.IsDown(game.mPort));
    }
    {
        const game = try Case.Waits(.PossessOther, false);
        defer game.Deinit();
        try std.testing.expect(TestGame.IsDown(game.mOtherPort));
        try std.testing.expect(!TestGame.IsDown(game.mPort));
    }
    {
        const game = try Case.Waits(.EnableThing, true);
        defer game.Deinit();
        try std.testing.expect(game.mThing.HasComponent(PressedTag));
    }
    (try Case.Waits(.OpenMenu, false)).Deinit();
    (try Case.Waits(.FocusThing, false)).Deinit();
}

test "a press waits when the newest tick can't be taken back" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Pass(TICK, 1);
    //edited from outside
    game.mRerun.Forget();
    try game.Space(true);
    try game.Pass(SHORT, 0);
    try game.Pass(TICK, 1);
    try std.testing.expect(TestGame.IsDown(game.mPort));

    //something was made between the ticks
    const made = try game.mScene.CreateEntity(game.mEngineContext, Entity.DefaultConfig);
    try game.Space(false);
    try game.Pass(SHORT, 0);
    try std.testing.expect(made.IsActive());
    try std.testing.expect(TestGame.IsDown(game.mPort));
    try game.Pass(TICK, 1);
    try std.testing.expect(!TestGame.IsDown(game.mPort));
}

test "a game gone back to an earlier tick has a press wait, as the input kept is another tick's" {
    const game = try TestGame.Init();
    defer game.Deinit();
    game.mKeepsAll = true;
    for (0..3) |_| try game.Pass(TICK, 1);
    try std.testing.expect(game.mWorld.mTimeline.Back(game.mEngineContext));
    try game.Space(true);
    try game.Pass(SHORT, 0);
    try std.testing.expectEqual(@as(u64, 2), game.mWorld.mClocks.mTick);
    try game.Pass(TICK, 1);
    try std.testing.expect(TestGame.IsDown(game.mPort));
    //and the newest one is this game's again
    try game.Space(false);
    try game.Pass(SHORT, 1);
    try std.testing.expectEqual(@as(u64, 3), game.mWorld.mClocks.mTick);
}

test "paused and in slow motion a press is heard at once too" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const clocks = &game.mWorld.mClocks;
    clocks.SetPaused(true);
    try game.Pass(TICK, 1);
    try game.Space(true);
    try game.Pass(SHORT, 1);
    try std.testing.expect(TestGame.IsDown(game.mPort));
    try std.testing.expect(clocks.IsPaused());
    try std.testing.expectEqual(@as(u64, 0), clocks.mGameStep);

    clocks.SetPaused(false);
    clocks.SetScale(0.5);
    try game.Pass(TICK, 1);
    try std.testing.expectEqual(@as(u64, 0), clocks.mGameStep);
    try game.Space(false);
    try game.Pass(SHORT, 1);
    try std.testing.expect(!TestGame.IsDown(game.mPort));
    //the script that reads it runs with the next game step
    try std.testing.expect(game.mPort.GetComponent(ActionComponent).?.mEnded);
    try game.Pass(TICK, 1);
    try std.testing.expectEqual(@as(u64, 1), clocks.mGameStep);
    try std.testing.expect(!game.mPort.GetComponent(ActionComponent).?.mEnded);
}

/// A tick as it stayed: all the input it had, and the world after it
const Stayed = struct { mInput: TickInput, mWorld: Snapshot };

test "whenever the player does things, each is in one tick, in order, and the game is what those ticks make it" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var stayed: std.ArrayList(Stayed) = .empty;
    var done: std.ArrayList(WindowEvent) = .empty;
    {
        const game = try TimelineTickTests.Game.Init();
        defer game.Deinit();
        const engine_context = game.mEngineContext;
        const world = game.mWorld;
        var rerun: TickRerun = .empty;
        defer rerun.Deinit(engine_context.Keep());
        var prng = std.Random.DefaultPrng.init(5);
        const random = prng.random();
        var reruns: usize = 0;
        var waits: usize = 0;
        for (0..1500) |pass| {
            if (random.uintLessThan(u8, 3) != 0) {
                const before = CountEvents(game.mInput.mEntries.items);
                try game.AddInput(pass);
                var number: usize = 0;
                for (game.mInput.mEntries.items) |entry| {
                    if (entry != .Event) continue;
                    if (number >= before) try done.append(allocator, entry.Event);
                    number += 1;
                }
                game.mInput.mMouse.mMoved.x += random.float(f32);
            }
            const is_due = random.uintLessThan(u8, 4) == 0;
            if (is_due) {
                rerun.Take(world, &game.mInput);
            } else {
                const could = rerun.mTick != null and game.mInput.HasPress();
                if (!try rerun.TakeBack(engine_context, world, &game.mInput)) {
                    if (could) waits += 1;
                    try game.Frame();
                    continue;
                }
                reruns += 1;
                _ = stayed.pop();
            }
            try game.BuildTree();
            try TickRerun.BeginEntry(engine_context, world);
            try GameTick.Tick(.Game, engine_context, game, &rerun.mTaken);
            try TickRerun.EndEntry(engine_context, world);
            var taken = TickInput{ .mMouse = rerun.mTaken.mMouse };
            try taken.mEntries.appendSlice(allocator, rerun.mTaken.mEntries.items);
            try stayed.append(allocator, .{ .mInput = taken, .mWorld = try .Of(allocator, world) });
            try game.Frame();
        }
        try std.testing.expectEqual(@as(usize, @intCast(world.mClocks.mTick)), stayed.items.len);
        //or the test shows nothing
        try std.testing.expect(reruns > 200);
        try std.testing.expect(waits > 10);

        var heard: std.ArrayList(WindowEvent) = .empty;
        for (stayed.items) |tick| {
            for (tick.mInput.mEntries.items) |entry| if (entry == .Event) try heard.append(allocator, entry.Event);
        }
        for (game.mInput.mEntries.items) |entry| if (entry == .Event) try heard.append(allocator, entry.Event);
        try std.testing.expectEqual(done.items.len, heard.items.len);
        for (done.items, heard.items) |did, was_heard| try std.testing.expectEqualSlices(u8, std.mem.asBytes(&did), std.mem.asBytes(&was_heard));
    }

    //the same input tick by tick, none of them ever taken back
    const game = try TimelineTickTests.Game.Init();
    defer game.Deinit();
    for (stayed.items, 1..) |*tick, number| {
        //what was clicked is the first game's, which is gone: the same thing in this one
        for (tick.mInput.mEntries.items) |*entry| {
            if (entry.* != .Pointer) continue;
            if (entry.Pointer.mAt.Target) |*target| target.* = game.mWorld.GetEntity(target.mID);
        }
        try game.BuildTree();
        try GameTick.Tick(.Game, game.mEngineContext, game, &tick.mInput);
        tick.mWorld.ExpectNow(allocator, game.mWorld) catch |err| {
            std.debug.print("At tick {d}\n", .{number});
            return err;
        };
        try game.Frame();
    }
}

fn CountEvents(entries: []const TickInput.Entry) usize {
    var count: usize = 0;
    for (entries) |entry| count += @intFromBool(entry == .Event);
    return count;
}
