//! The input step (Inputs/ActionInput.zig) on real worlds: players' controls pressing the ports they reach, in walk order
//! (scenes from the top, the controlled entity's ports then the scene's, the player's own, the game context last), the
//! most specific control winning and falling back, releases going back where the press went, a port held by two inputs or
//! two players staying down, and the UI taking a press at its scene's turn. Buttons are handed over the way the game and
//! editor loops hand them. No window needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const ActionInput = @import("../../Inputs/ActionInput.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const ScanCodes = @import("../../Inputs/InputEnums.zig").ScanCodes;
const EnumValue = @import("../../ECSComponents/Shared/EnumValue.zig");
const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const PlayerComponents = @import("../../ECSComponents/PComponents.zig");
const ControlComponent = PlayerComponents.ControlComponent;
const OverlayComponent = PlayerComponents.OverlayComponent;
const UIElementComponent = @import("../../ECSComponents/EComponents.zig").UIElementComponent;

/// The port on `object`, where it is now
fn A(object: anytype) *ActionComponent {
    return object.GetComponentMut(ActionComponent).?;
}

/// What PongActions.zig would hold
const PongActions = enum { Up, Down, Save, Pause, Confirm, Fire };

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mGame: Scene = undefined,
    mOverlay: Scene = undefined,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mEditorWorld.Init(engine_context);
        self.mGame = try self.World().NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mOverlay = try self.World().NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn World(self: *TestWorld) *WorldManager {
        return &self.mEngineContext.mEditorWorld;
    }

    fn NewPlayer(self: *TestWorld) !Player {
        var config = Player.DefaultConfig;
        config.bAddPossessComponent = true;
        return try self.World().CreatePlayer(self.mEngineContext, config);
    }

    fn NewEntity(self: *TestWorld) !Entity {
        return try self.mGame.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
    }

    /// A port for `action` on a new child of `object`, firing when pressed. The child, since the port itself moves in
    /// memory as more are added (A)
    fn Port(self: *TestWorld, object: anytype, action: PongActions) !@TypeOf(object) {
        const child = try object.CreateChild(self.mEngineContext, .Entity, @TypeOf(object).DefaultConfig);
        _ = try child.AddComponent(self.mEngineContext, ActionComponent{ .mAction = .FromNames(.uninit, "PongActions", @tagName(action)) });
        return child;
    }

    /// A control on a new child of `player`: `button` with `modifiers` presses `action`
    fn Control(self: *TestWorld, player: Player, action: PongActions, button: ScanCodes, modifiers: []const ScanCodes) !void {
        const child = try player.CreateChild(self.mEngineContext, .Entity, Player.DefaultConfig);
        var held: [ControlInput.MAX_MODIFIERS]ControlInput.Button = undefined;
        for (modifiers, 0..) |modifier, i| held[i] = .{ .Key = modifier };
        _ = try child.AddComponent(self.mEngineContext, ControlComponent{
            .mAction = .FromNames(.uninit, "PongActions", @tagName(action)),
            .mInput = ControlInput.Of(.{ .Key = button }, held[0..modifiers.len]),
        });
    }

    fn NewPass(self: *TestWorld) !void {
        try self.mEngineContext.mSystems.RunSystem(ActionInput.Forget, self.mEngineContext, .{self.World()});
        try self.mEngineContext.mSystems.RunSystem(ActionInput.NewTick, self.mEngineContext, .{self.World()});
    }

    fn Down(self: *TestWorld, key: ScanCodes) !void {
        try self.DownReaching(key, .All);
    }

    fn DownReaching(self: *TestWorld, key: ScanCodes, reach: ActionInput.Reach) !void {
        _ = try self.mEngineContext.mSystems.RunSystem(ActionInput.OnButton, self.mEngineContext, .{ self.World(), ActionInput.Button{ .Key = key }, true, reach });
    }

    fn Up(self: *TestWorld, key: ScanCodes) !void {
        _ = try self.mEngineContext.mSystems.RunSystem(ActionInput.OnButton, self.mEngineContext, .{ self.World(), ActionInput.Button{ .Key = key }, false, ActionInput.Reach.All });
    }

    /// The ports that changed this pass, in the order they did
    fn Changed(self: *TestWorld) []const ActionInput.PortRef {
        return self.World().mActionInput.Changed();
    }
};

test "a key presses the port under the entity the player controls, and letting go lets it up" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer();
    const paddle = try world.NewEntity();
    player.Possess(paddle, .{ .Control = true });
    const up = try world.Port(paddle, .Up);
    try world.Control(player, .Up, .W, &.{});

    try world.NewPass();
    try world.Down(.W);
    try std.testing.expect(A(up).IsHeld() and A(up).mStarted and A(up).Fired());
    try std.testing.expectEqual(player.mID, A(up).mDriver.mID);
    try std.testing.expectEqual(@as(usize, 1), world.Changed().len);

    //held on: the next pass it is held, not pressed again, and the OS repeating the key changes nothing
    try world.NewPass();
    try world.Down(.W);
    try std.testing.expect(A(up).IsHeld() and !A(up).mStarted);
    try std.testing.expectEqual(@as(usize, 0), world.Changed().len);

    try world.Up(.W);
    try std.testing.expect(!A(up).IsHeld() and A(up).mEnded);

    //a port under something nobody controls is never pressed
    const loose = try world.Port(try world.NewEntity(), .Up);
    try world.NewPass();
    try world.Down(.W);
    try std.testing.expect(!A(loose).IsHeld());
}

test "a port goes to the player controlling the nearest entity above it: a tank and its turret" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const driver = try world.NewPlayer();
    const gunner = try world.NewPlayer();
    const tank = try world.NewEntity();
    const turret = try tank.CreateChild(world.mEngineContext, .Entity, Entity.DefaultConfig);
    driver.Possess(tank, .{ .Control = true });
    gunner.Possess(turret, .{ .Control = true });
    const tank_fire = try world.Port(tank, .Fire);
    const turret_fire = try world.Port(turret, .Fire);
    try world.Control(driver, .Fire, .SPACE, &.{});
    try world.Control(gunner, .Fire, .RETURN, &.{});

    try world.Down(.SPACE);
    try std.testing.expect(A(tank_fire).IsHeld() and !A(turret_fire).IsHeld());
    try world.Up(.SPACE);
    try world.Down(.RETURN);
    try std.testing.expect(A(turret_fire).IsHeld() and !A(tank_fire).IsHeld());
    try std.testing.expectEqual(gunner.mID, A(turret_fire).mDriver.mID);
}

test "the walk: scenes from the top (the controlled entity's ports, then the scene's), the player's own, the game context last" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer();
    const other = try world.NewPlayer();
    const paddle = try world.NewEntity();
    player.Possess(paddle, .{ .Control = true });
    const game_context = try world.World().CreateGameContext(engine_context, GameContext.DefaultConfig);
    //the overlay is the player's, not the other's
    _ = try player.AddComponent(engine_context, OverlayComponent{ .mScene = world.mOverlay });

    const on_game_context = try world.Port(game_context, .Pause);
    const on_player = try world.Port(player, .Pause);
    const on_game_scene = try world.Port(world.mGame, .Pause);
    const on_paddle = try world.Port(paddle, .Pause);
    const on_overlay = try world.Port(world.mOverlay, .Pause);
    try world.Control(player, .Pause, .ESCAPE, &.{});

    try world.Down(.ESCAPE);
    const changed = world.Changed();
    const expected = [_]*ActionComponent{ A(on_overlay), A(on_paddle), A(on_game_scene), A(on_player), A(on_game_context) };
    try std.testing.expectEqual(expected.len, changed.len);
    for (expected, changed) |port, ref| try std.testing.expectEqual(port, ref.Port(world.World()).?);
    try world.Up(.ESCAPE);

    //the other player reaches the game scene and the game context, but not the overlay or the first player's own
    try world.Control(other, .Pause, .P, &.{});
    try world.NewPass();
    try world.Down(.P);
    try std.testing.expect(A(on_game_scene).IsHeld() and A(on_game_context).IsHeld());
    try std.testing.expect(!A(on_overlay).IsHeld() and !A(on_player).IsHeld() and !A(on_paddle).IsHeld());
}

test "the most specific control wins, and falls back when its action reaches no port" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer();
    const paddle = try world.NewEntity();
    player.Possess(paddle, .{ .Control = true });
    const up = try world.Port(paddle, .Up);
    try world.Control(player, .Up, .W, &.{});
    try world.Control(player, .Save, .W, &.{.LCTRL});

    //no Save port anywhere: Ctrl + W falls back to W
    try world.Down(.RCTRL);
    try world.Down(.W);
    try std.testing.expect(A(up).IsHeld());
    try world.Up(.W);

    //with one, Ctrl + W presses Save and leaves Up alone. The right Ctrl stands for either
    const game_context = try world.World().CreateGameContext(engine_context, GameContext.DefaultConfig);
    const save = try world.Port(game_context, .Save);
    try world.NewPass();
    try world.Down(.W);
    try std.testing.expect(A(save).IsHeld() and !A(up).IsHeld());
    try world.Up(.W);
    try world.Up(.RCTRL);

    //the modifier has to be down first
    try world.NewPass();
    try world.Down(.W);
    try world.Down(.LCTRL);
    try std.testing.expect(A(up).IsHeld() and !A(save).IsHeld());
    try world.Up(.LCTRL);
    try world.Up(.W);

    //once pressed, letting go of the modifier first keeps it down until its button comes up
    try world.Down(.LCTRL);
    try world.Down(.W);
    try world.Up(.LCTRL);
    try std.testing.expect(A(save).IsHeld());
    try world.Up(.W);
    try std.testing.expect(!A(save).IsHeld());
}

test "a port stays down while any press holds it: two keys of one player, or two players" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const first = try world.NewPlayer();
    const second = try world.NewPlayer();
    const paddle = try world.NewEntity();
    first.Possess(paddle, .{ .Control = true });
    const up = try world.Port(paddle, .Up);
    try world.Control(first, .Up, .W, &.{});
    try world.Control(first, .Up, .UP, &.{});

    try world.Down(.W);
    try world.Down(.UP);
    try world.Up(.W);
    try std.testing.expect(A(up).IsHeld());
    try world.Up(.UP);
    try std.testing.expect(!A(up).IsHeld());

    const game_context = try world.World().CreateGameContext(engine_context, GameContext.DefaultConfig);
    const confirm = try world.Port(game_context, .Confirm);
    try world.Control(first, .Confirm, .SPACE, &.{});
    try world.Control(second, .Confirm, .RETURN, &.{});
    try world.Down(.SPACE);
    try world.Down(.RETURN);
    try world.Up(.SPACE);
    try std.testing.expect(A(confirm).IsHeld());
    try std.testing.expectEqual(second.mID, A(confirm).mDriver.mID);
    try world.Up(.RETURN);
    try std.testing.expect(!A(confirm).IsHeld());
}

test "a release goes back where its press went, and a port that appeared since gets nothing" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer();
    const left = try world.NewEntity();
    const right = try world.NewEntity();
    player.Possess(left, .{ .Control = true });
    const left_up = try world.Port(left, .Up);
    const right_up = try world.Port(right, .Up);
    try world.Control(player, .Up, .W, &.{});

    try world.Down(.W);
    player.Possess(right, .{ .Control = true });
    const late = try world.Port(left, .Up);
    try world.Up(.W);
    try std.testing.expect(!A(left_up).IsHeld() and A(left_up).mEnded);
    try std.testing.expect(!A(right_up).IsHeld() and !A(right_up).mStarted);
    try std.testing.expect(!A(late).mStarted and !A(late).mEnded);
}

test "a press the UI takes reaches only the scenes above it, and one taken outside the world none, but still counts as held" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer();
    const game_context = try world.World().CreateGameContext(engine_context, GameContext.DefaultConfig);
    const on_overlay = try world.Port(world.mOverlay, .Confirm);
    const on_game_scene = try world.Port(world.mGame, .Confirm);
    const on_game_context = try world.Port(game_context, .Confirm);
    try world.Control(player, .Confirm, .RETURN, &.{});
    try world.Control(player, .Save, .S, &.{.LCTRL});
    const save = try world.Port(game_context, .Save);

    //a text field in the game scene has the keyboard: the overlay above it still hears Enter
    const game_pos = world.mGame.GetComponent(@import("../../ECSComponents/SComponents.zig").StackPosComponent).?.mPosition;
    try world.DownReaching(.RETURN, .{ .Above = game_pos });
    try std.testing.expect(A(on_overlay).IsHeld());
    try std.testing.expect(!A(on_game_scene).IsHeld() and !A(on_game_context).IsHeld());
    try world.Up(.RETURN);
    try std.testing.expect(!A(on_overlay).IsHeld());

    //the editor's UI took Ctrl: no port hears it, but it is held for Ctrl + S
    try world.DownReaching(.LCTRL, .None);
    try world.Down(.S);
    try std.testing.expect(A(save).IsHeld());
}

test "a click on a widget is taken at its scene's turn, and a key at a focused text field's" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const button = try world.mOverlay.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try button.AddComponent(engine_context, UIElementComponent{});
    const target = try world.NewEntity();
    const pointer = &engine_context.mEditorWorld.mPointerSystem;

    try pointer.Update(engine_context, .{ .Target = button });
    const on_widget = ActionInput.ClickReach(pointer);
    try std.testing.expectEqual(@import("../../UI/UIManager.zig").StackPosOf(button), on_widget.Above);

    try pointer.Update(engine_context, .{ .Target = target });
    try std.testing.expect(ActionInput.ClickReach(pointer) == .All);

    //a key: nothing in the UI takes it, or the UI takes it at its scene's turn
    try std.testing.expect(ActionInput.KeyReach(null) == .All);
    const taker = @import("../../UI/UIManager.zig").KeyTaker{ .StackPos = 3, .Kind = .Focus };
    try std.testing.expectEqual(@as(usize, 3), ActionInput.KeyReach(taker).Above);
}

test "a child scene in the scene stack has its own turn, and one that isn't has its parent's" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer();
    const cave = try world.mGame.CreateStackedChild(engine_context, .GameLayer, Scene.DefaultConfig);
    //Port makes each on a child that isn't in the stack
    const on_game = try world.Port(world.mGame, .Pause);
    const on_cave = try world.Port(cave, .Pause);
    try world.Control(player, .Pause, .ESCAPE, &.{});

    //taken by the UI in the game scene: only the cave, above it, still hears it
    try world.DownReaching(.ESCAPE, .{ .Above = world.mGame.GetComponent(@import("../../ECSComponents/SComponents.zig").StackPosComponent).?.mPosition });
    try std.testing.expect(A(on_cave).IsHeld() and !A(on_game).IsHeld());
    try world.Up(.ESCAPE);

    try world.NewPass();
    try world.Down(.ESCAPE);
    const changed = world.Changed();
    try std.testing.expectEqual(@as(usize, 2), changed.len);
    try std.testing.expectEqual(A(on_cave), changed[0].Port(world.World()).?);
    try std.testing.expectEqual(A(on_game), changed[1].Port(world.World()).?);
}
