//! What the player did for one tick (Inputs/TickInput.zig): gathered over passes in order, and handed out by a game
//! (GameProgram.HandOutInput) with nothing but it to go by. No window, renderer or font needed. Run with
//! `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const GameProgram = @import("../../Programs/GameProgram.zig");
const WindowEvent = @import("../../Events/WindowEventData.zig").EventT;
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const UIManager = @import("../../UI/UIManager.zig");
const Widgets = @import("../../UI/Widgets.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TextComponent = EntityComponents.TextComponent;
const AttribComponent = EntityComponents.AttribComponent;
const HoveredTag = EntityComponents.HoveredTag;

/// A game world with a text field and a number field in it, and the program playing it
const TestGame = struct {
    mEngineContext: *EngineContext,
    mProgram: GameProgram = .{},
    mInput: TickInput = .empty,
    mText: Entity = .uninit,
    mNumber: Entity = .uninit,

    fn Init() !*TestGame {
        const self = try std.heap.page_allocator.create(TestGame);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try engine_context.mGameWorld.Init(engine_context);
        const scene = try engine_context.mGameWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        const panel = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        self.mText = UIManager.LabelOf(try Widgets.TextField(engine_context, .{ .Entity = panel }, "")).?;
        self.mNumber = try Widgets.NumberField(engine_context, .{ .Entity = panel }, .{ .float32 = 0 }, .{ .mSpeed = 1 });
        return self;
    }

    fn Deinit(self: *TestGame) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mInput.Deinit(keep_allocator);
        self.mProgram.mInput.Deinit(keep_allocator);
        engine_context.mSystemEventManager.Deinit(keep_allocator);
        engine_context.mGameWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn At(self: *TestGame, target: ?Entity) !void {
        try self.mInput.AddPointer(self.mEngineContext.Keep(), .{ .mAt = .{ .Target = target }, .mOverGame = true });
    }

    fn Event(self: *TestGame, event: WindowEvent) !void {
        try self.mInput.mEntries.append(self.mEngineContext.Keep(), .{ .Event = event });
    }

    fn Type(self: *TestGame, comptime text: []const u8) !void {
        var bytes: [16]u8 = undefined;
        @memcpy(bytes[0..text.len], text);
        try self.Event(.{ .TextTyped = .{ ._Bytes = bytes, ._Len = text.len } });
    }

    fn Tick(self: *TestGame) !void {
        try GameTick.Tick(.Game, self.mEngineContext, &self.mProgram, &self.mInput);
        self.mInput.Clear();
    }

    fn Text(self: *const TestGame) []const u8 {
        return self.mText.GetComponent(TextComponent).?.mText.items;
    }
};

test "passes with no tick add up: the events in order, where the pointer was for each, the mouse's movement summed" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    const keep_allocator = engine_context.Keep();
    const input = &game.mInput;

    //a pass with nothing but the mouse moving, then one with a tap in it
    engine_context.mInputManager.SetMouseMotion(.{ .x = 1, .y = 0 }, .{ .x = 1, .y = 0 });
    try input.Gather(engine_context, .{ .mAt = .{ .Pixel = .{ .x = 1, .y = 0 } }, .mOverGame = true }, true);
    engine_context.mInputManager.SetMouseMotion(.{ .x = 3, .y = 4 }, .{ .x = 2, .y = 4 });
    engine_context.mInputManager.SetMouseScrolled(.{ .x = 0, .y = 1 });
    try engine_context.mSystemEventManager.Insert(keep_allocator, .InputEvent, .{ .KeyboardPressed = .{ ._InputCode = .SPACE, ._Repeat = 0 } });
    try engine_context.mSystemEventManager.Insert(keep_allocator, .InputEvent, .{ .KeyboardReleased = .{ ._InputCode = .SPACE } });
    try input.Gather(engine_context, .{ .mAt = .{ .Pixel = .{ .x = 3, .y = 4 } }, .mOverGame = true }, true);
    //the mouse on the editor's UI isn't the game's
    try input.Gather(engine_context, .{ .mAt = .{ .Pixel = .{ .x = 9, .y = 9 } } }, false);

    //where the pointer was before anything happened there isn't kept
    const entries = input.mEntries.items;
    try std.testing.expectEqual(@as(usize, 4), entries.len);
    try std.testing.expectEqual(@as(f32, 3), entries[0].Pointer.mAt.Pixel.x);
    try std.testing.expect(entries[1].Event == .KeyboardPressed);
    try std.testing.expect(entries[2].Event == .KeyboardReleased);
    try std.testing.expectEqual(@as(f32, 9), entries[3].Pointer.mAt.Pixel.x);
    try std.testing.expect(!entries[3].Pointer.mOverGame);
    try std.testing.expectEqual(@as(f32, 3), input.mMouse.mMoved.x);
    try std.testing.expectEqual(@as(f32, 4), input.mMouse.mMoved.y);
    try std.testing.expectEqual(@as(f32, 1), input.mMouse.mScrolled.y);
    //taken off the window's queue, so the next pass doesn't have them again
    try std.testing.expectEqual(@as(usize, 0), engine_context.mSystemEventManager.mEventsArray.get(.InputEvent).items.len);

    //at half speed the first tick has no game step, so the scripts haven't read it yet
    engine_context.mGameWorld.mClocks.SetScale(0.5);
    try game.Tick();
    try std.testing.expectEqual(@as(usize, 0), input.mEntries.items.len);
    try std.testing.expectEqual(@as(f32, 0), input.mMouse.mMoved.x);
    //what the scripts read, until they have
    try std.testing.expectEqual(@as(f32, 3), game.mText.MouseMoved().x);
    try game.Tick();
    try std.testing.expectEqual(@as(f32, 0), game.mText.MouseMoved().x);
}

/// A click into the text field, typing, a paste and Enter, all for one tick
fn AddEdits(game: *TestGame) !void {
    try game.At(game.mText);
    try game.Event(.{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } });
    try game.Event(.{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } });
    try game.Type("Luck");
    try game.Event(.{ .KeyboardPressed = .{ ._InputCode = .BACKSPACE, ._Repeat = 0 } });
    try game.mInput.AddPaste(game.mEngineContext.Keep(), "a!");
    try game.Event(.{ .KeyboardPressed = .{ ._InputCode = .RETURN, ._Repeat = 0 } });
}

test "what the UI makes of the input happens in the tick, and the same input again does the same thing" {
    var typed: [2][]const u8 = undefined;
    var games: [2]*TestGame = undefined;
    for (&games, &typed) |*game, *text| {
        game.* = try TestGame.Init();
        try AddEdits(game.*);
        //gathered, and nothing has changed yet
        try std.testing.expectEqualStrings("", game.*.Text());
        try game.*.Tick();
        text.* = game.*.Text();
        //Enter ended the edit
        try std.testing.expect(game.*.mEngineContext.mGameWorld.mUIManager.mFocusSystem.Focused() == null);
        try std.testing.expect(game.*.mText.HasComponent(HoveredTag));
    }
    defer for (games) |game| game.Deinit();
    try std.testing.expectEqualStrings("Luca!", typed[0]);
    try std.testing.expectEqualStrings(typed[0], typed[1]);
}

test "a key is the game's scripts' to read while it is held, unless it is typed into a text field" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const owner = game.mNumber;

    try game.Event(.{ .KeyboardPressed = .{ ._InputCode = .W, ._Repeat = 0 } });
    try std.testing.expect(!owner.IsKeyHeld(.W));
    try game.Tick();
    try std.testing.expect(owner.IsKeyHeld(.W));
    try game.Tick();
    try std.testing.expect(owner.IsKeyHeld(.W));
    try game.Event(.{ .KeyboardReleased = .{ ._InputCode = .W } });
    try game.Tick();
    try std.testing.expect(!owner.IsKeyHeld(.W));

    //a button that goes down on the UI is the UI's
    try game.At(game.mText);
    try game.Event(.{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } });
    try game.Event(.{ .KeyboardPressed = .{ ._InputCode = .W, ._Repeat = 0 } });
    try game.Tick();
    try std.testing.expect(!owner.IsKeyHeld(.W));
    try std.testing.expect(!owner.IsMouseHeld(.BUTTON_LEFT));
    try game.Event(.{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } });
    try game.At(null);
    try game.Event(.{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } });
    try game.Tick();
    try std.testing.expect(owner.IsMouseHeld(.BUTTON_LEFT));
}

test "presses taken from later input come after what was there, each paste with its own text" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const keep_allocator = game.mEngineContext.Keep();
    var earlier: TickInput = .empty;
    defer earlier.Deinit(keep_allocator);
    try earlier.AddPaste(keep_allocator, "first");
    earlier.mMouse = .{ .mMoved = .{ .x = 1, .y = 0 } };
    try game.At(game.mText);
    try std.testing.expect(!game.mInput.HasPress());
    try game.mInput.AddPaste(keep_allocator, "second one");
    try std.testing.expect(game.mInput.HasPress());
    game.mInput.mMouse = .{ .mMoved = .{ .x = 5, .y = 0 }, .mScrolled = .{ .x = 0, .y = 2 } };

    try earlier.TakePresses(keep_allocator, &game.mInput);
    try std.testing.expectEqual(@as(usize, 3), earlier.mEntries.items.len);
    try std.testing.expectEqualStrings("first", earlier.TextOf(earlier.mEntries.items[0].Paste));
    try std.testing.expectEqualStrings("second one", earlier.TextOf(earlier.mEntries.items[2].Paste));
    try std.testing.expectEqual(@as(f32, 1), earlier.mMouse.mMoved.x);
    try std.testing.expectEqual(@as(f32, 2), earlier.mMouse.mScrolled.y);
    //the movement is still to come
    try std.testing.expectEqual(@as(usize, 0), game.mInput.mEntries.items.len);
    try std.testing.expectEqual(@as(f32, 5), game.mInput.mMouse.mMoved.x);
    try std.testing.expectEqual(@as(f32, 0), game.mInput.mMouse.mScrolled.y);
}
