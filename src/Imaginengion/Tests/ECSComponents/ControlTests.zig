//! A player's controls (ECSComponents/Player/ControlComponent.zig): what an input is (Inputs/ControlInput.zig: modifiers
//! kept side-free, the same input in any order), how it is shown and saved, which player a control belongs to through
//! plain children (GetMainObject), and the "press a key" box (UI/InputCaptureSystem.zig) catching an input into a
//! control's field the way the editor hands it presses and keys. No window needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const UIManager = @import("../../UI/UIManager.zig");
const Inspector = @import("../../UI/Inspector.zig");
const InputCaptureSystem = @import("../../UI/InputCaptureSystem.zig");
const HierarchyPanel = @import("../../EditorPanels/HierarchyPanel.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const InputEnums = @import("../../Inputs/InputEnums.zig");
const ScanCodes = InputEnums.ScanCodes;
const MouseCodes = InputEnums.MouseCodes;
const ControlComponent = @import("../../ECSComponents/PComponents.zig").ControlComponent;
const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const MainObjectComponent = @import("../../ECS/Components.zig").MainObjectComponent;
const TextComponent = @import("../../ECSComponents/EComponents.zig").TextComponent;

/// What PongActions.zig would hold
const PongActions = enum { Up, Down };

fn Key(key: ScanCodes) ControlInput.Button {
    return .{ .Key = key };
}

test "modifiers are kept side-free, and the same input is the same in any order" {
    //the right Ctrl kept as the left, which stands for either; the button itself and repeats left out; at most two
    const input = ControlInput.Of(Key(.W), &.{ Key(.RCTRL), Key(.W), Key(.LCTRL), Key(.LSHIFT), Key(.LALT) });
    try std.testing.expectEqual(@as(usize, 2), input.Modifiers().len);
    try std.testing.expect(input.HasModifier(Key(.LCTRL)));
    try std.testing.expect(input.HasModifier(Key(.LSHIFT)));
    try std.testing.expect(!input.HasModifier(Key(.LALT)));

    const shift_ctrl = ControlInput.Of(Key(.W), &.{ Key(.RSHIFT), Key(.LCTRL) });
    try std.testing.expect(ControlInput.Same(input, shift_ctrl));
    //fewer modifiers, or another button, is another input
    try std.testing.expect(!ControlInput.Same(input, ControlInput.Of(Key(.W), &.{Key(.LCTRL)})));
    try std.testing.expect(!ControlInput.Same(input, ControlInput.Of(Key(.S), &.{ Key(.LCTRL), Key(.LSHIFT) })));

    //as the button a key keeps its side
    try std.testing.expect(!ControlInput.Same(ControlInput.Of(Key(.LCTRL), &.{}), ControlInput.Of(Key(.RCTRL), &.{})));
    //any button can be a modifier, a mouse button too
    const aim_fire = ControlInput.Of(.{ .Mouse = .BUTTON_LEFT }, &.{.{ .Mouse = .BUTTON_RIGHT }});
    try std.testing.expect(aim_fire.HasModifier(.{ .Mouse = .BUTTON_RIGHT }));
}

test "an input is shown with its modifiers first, side-free" {
    var buffer: [ControlInput.SHOWN_LEN]u8 = undefined;
    try std.testing.expectEqualStrings("Ctrl + Shift + S", ControlInput.Of(Key(.S), &.{ Key(.RCTRL), Key(.LSHIFT) }).ShownText(&buffer));
    try std.testing.expectEqualStrings("W + E", ControlInput.Of(Key(.E), &.{Key(.W)}).ShownText(&buffer));
    try std.testing.expectEqualStrings("Mouse Right", ControlInput.Of(.{ .Mouse = .BUTTON_RIGHT }, &.{}).ShownText(&buffer));
    try std.testing.expectEqualStrings("Left Ctrl", ControlInput.Of(Key(.LCTRL), &.{}).ShownText(&buffer));
    try std.testing.expectEqualStrings("Up Arrow", ControlInput.Of(Key(.UP), &.{}).ShownText(&buffer));
    try std.testing.expectEqualStrings("Not set", (ControlInput{}).ShownText(&buffer));
}

test "a control is saved with its action and input by name, and read back" {
    const text =
        \\{"EnumFile":null,"Enum":"PongActions","Value":"Up","Input":{"Button":{"Key":"W"},"Modifiers":[{"Key":"RCTRL"}]}}
    ;
    const parsed = try std.json.parseFromSlice(ControlComponent, std.testing.allocator, text, .{});
    defer parsed.deinit();
    const control = parsed.value;
    try std.testing.expect(control.Is(PongActions.Up));
    try std.testing.expectEqual(ActionComponent.ActionId.Of(PongActions.Up), control.Id());
    try std.testing.expect(ControlInput.Same(control.mInput, ControlInput.Of(Key(.W), &.{Key(.LCTRL)})));

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    try write_stream.write(control);
    //the right Ctrl was read as either side, so it is written as the left
    try std.testing.expectEqualStrings(
        \\{"EnumFile":null,"Enum":"PongActions","Value":"Up","Input":{"Button":{"Key":"W"},"Modifiers":[{"Key":"LCTRL"}]}}
    , out.written());

    //a new control saves as having no input
    out.clearRetainingCapacity();
    var empty_stream: std.json.Stringify = .{ .writer = &out.writer };
    try empty_stream.write(ControlComponent{});
    const reread = try std.json.parseFromSlice(ControlComponent, std.testing.allocator, out.written(), .{});
    defer reread.deinit();
    try std.testing.expect(!reread.value.mInput.IsSet());
    try std.testing.expectEqual(ActionComponent.ActionId.none, reread.value.Id());
}

test "the input the held buttons make: the last pressed, with the ones before it as its modifiers" {
    try std.testing.expect(!InputCaptureSystem.InputOf(&.{}).IsSet());
    try std.testing.expect(ControlInput.Same(InputCaptureSystem.InputOf(&.{Key(.W)}), ControlInput.Of(Key(.W), &.{})));
    try std.testing.expect(ControlInput.Same(InputCaptureSystem.InputOf(&.{ Key(.LCTRL), Key(.W) }), ControlInput.Of(Key(.W), &.{Key(.LCTRL)})));
    try std.testing.expect(ControlInput.Same(
        InputCaptureSystem.InputOf(&.{ Key(.LCTRL), Key(.LSHIFT), Key(.S) }),
        ControlInput.Of(Key(.S), &.{ Key(.LCTRL), Key(.LSHIFT) }),
    ));
    //Ctrl alone, for crouch
    try std.testing.expect(ControlInput.Same(InputCaptureSystem.InputOf(&.{Key(.LCTRL)}), ControlInput.Of(Key(.LCTRL), &.{})));
}

/// A player, and an overlay scene for an inspector's rows to go in
const TestWorld = struct {
    mEngineContext: *EngineContext,
    mPanel: Entity = .uninit,
    mPlayer: Player = .uninit,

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
        try engine_context.mUIManager.Init(engine_context);
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        self.mPanel = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        self.mPlayer = try engine_context.mEditorWorld.CreatePlayer(engine_context, Player.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mPointerSystem.Deinit(engine_context.Keep());
        engine_context.mPointerEventManager.Deinit(engine_context.Keep());
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// `control`'s Input row, returning its "press a key" box
    fn InputBox(self: *TestWorld, control: Player) !Entity {
        var ui = Inspector.ForComponent(self.mEngineContext, self.mPanel, self.mPanel, control, ControlComponent);
        try ui.Input(&control.GetComponentMut(ControlComponent).?.mInput, "Input", .{});
        var rows = self.mPanel.GetIterator(.Child);
        var parts = rows.next().?.GetIterator(.Child);
        _ = parts.next().?; //the label
        return parts.next().?;
    }

    /// A mouse button going down and up over `target`, handed to the pointer system and then the UI like the editor does
    fn Click(self: *TestWorld, target: ?Entity, button: MouseCodes) !void {
        const engine_context = self.mEngineContext;
        try engine_context.mPointerSystem.Update(engine_context, .{ .Target = target });
        try engine_context.mPointerSystem.OnPressed(engine_context, button);
        try engine_context.mUIManager.OnInputEvent(engine_context, &engine_context.mPointerSystem, .{ .MousePressed = .{ ._ButtonCode = button } });
        try engine_context.mPointerSystem.OnReleased(engine_context, button);
        try engine_context.mUIManager.OnInputEvent(engine_context, &engine_context.mPointerSystem, .{ .MouseReleased = .{ ._ButtonCode = button } });
    }

    /// A key going down, handed to whoever in the UI takes it the way the editor does. False if nothing in the UI did
    fn KeyDown(self: *TestWorld, key: ScanCodes) !bool {
        const engine_context = self.mEngineContext;
        const ui_manager = &engine_context.mUIManager;
        const taker = try engine_context.mSystems.RunSystem(UIManager.FindKeyTaker, engine_context, .{ ui_manager, key }) orelse return false;
        try ui_manager.OnKeyTaken(engine_context, taker, .{ ._InputCode = key, ._Repeat = 0 });
        return true;
    }

    fn KeyUp(self: *TestWorld, key: ScanCodes) !void {
        const engine_context = self.mEngineContext;
        try engine_context.mUIManager.OnInputEvent(engine_context, &engine_context.mPointerSystem, .{ .KeyboardReleased = .{ ._InputCode = key } });
    }

    /// The frame's UI events handed out, which is when a caught input is written into its field
    fn ProcessUIEvents(self: *TestWorld) !void {
        try self.mEngineContext.mUIManager.ProcessUIEvents(self.mEngineContext, .{});
    }

    fn Waiting(self: *TestWorld) ?Entity {
        return self.mEngineContext.mUIManager.mInputCaptureSystem.Waiting();
    }
};

fn ShownOn(box: Entity) []const u8 {
    return UIManager.LabelOf(box).?.GetComponent(TextComponent).?.mText.items;
}

test "a control belongs to its player through plain children, and a child marked as a main object keeps its own" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = world.mPlayer;

    const keyboard = try player.CreateChild(engine_context, .Entity, Player.DefaultConfig);
    try keyboard.SetName(engine_context, "Keyboard & Mouse");
    const up = try HierarchyPanel.NewControl(engine_context, keyboard);
    try std.testing.expect(up.HasComponent(ControlComponent));
    try std.testing.expectEqualStrings("Control", up.GetName());
    try std.testing.expect(up.GetMainObject().Eq(player));
    try std.testing.expect(player.GetMainObject().Eq(player));

    _ = try keyboard.AddComponent(engine_context, MainObjectComponent{});
    try std.testing.expect(up.GetMainObject().Eq(keyboard));
}

test "New Action puts a port on a child of any of the four object types" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    const game_context = try engine_context.mEditorWorld.CreateGameContext(engine_context, @import("../../ECSObjects/GameContext.zig").DefaultConfig);

    const on_entity = try HierarchyPanel.NewAction(engine_context, entity);
    const on_scene = try HierarchyPanel.NewAction(engine_context, scene);
    const on_player = try HierarchyPanel.NewAction(engine_context, world.mPlayer);
    const on_game_context = try HierarchyPanel.NewAction(engine_context, game_context);
    try std.testing.expect(on_entity.HasComponent(ActionComponent) and on_entity.GetParent().?.Eq(entity));
    try std.testing.expect(on_scene.HasComponent(ActionComponent) and on_scene.GetParent().?.Eq(scene));
    try std.testing.expect(on_player.HasComponent(ActionComponent) and on_player.GetParent().?.Eq(world.mPlayer));
    try std.testing.expect(on_game_context.HasComponent(ActionComponent) and on_game_context.GetParent().?.Eq(game_context));
    try std.testing.expectEqualStrings("Action", on_entity.GetName());
}

test "press a key: hold Ctrl and tap W, and the control's input is Ctrl + W" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const control = try HierarchyPanel.NewControl(engine_context, world.mPlayer);
    const box = try world.InputBox(control);
    try std.testing.expectEqualStrings("Not set", ShownOn(box));

    //pressing it starts the wait, taking the keyboard; the press itself catches nothing when it comes up
    try world.Click(box, .BUTTON_LEFT);
    try std.testing.expect(world.Waiting().?.Eq(box));
    try std.testing.expect(engine_context.mInputManager.mKeyboardTaken);
    try std.testing.expectEqualStrings(InputCaptureSystem.WAITING_TEXT, ShownOn(box));

    //every key is the box's while it waits
    try std.testing.expect(try world.KeyDown(.LCTRL));
    try std.testing.expect(try world.KeyDown(.W));
    try world.KeyUp(.W);
    try std.testing.expect(world.Waiting() == null);
    try std.testing.expect(!engine_context.mInputManager.mKeyboardTaken);
    try world.KeyUp(.LCTRL);
    try world.ProcessUIEvents();

    const input = control.GetComponent(ControlComponent).?.mInput;
    try std.testing.expect(ControlInput.Same(input, ControlInput.Of(Key(.W), &.{Key(.LCTRL)})));
    //and the key that is let go of after it was caught changes nothing
    try std.testing.expect(!try world.KeyDown(.S));
}

test "a mouse button is caught on the waiting box, Escape like any key, and a press elsewhere catches nothing" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const control = try HierarchyPanel.NewControl(engine_context, world.mPlayer);
    const box = try world.InputBox(control);
    const fields = &control.GetComponentMut(ControlComponent).?.mInput;

    try world.Click(box, .BUTTON_LEFT);
    try world.Click(UIManager.LabelOf(box).?, .BUTTON_RIGHT);
    try world.ProcessUIEvents();
    try std.testing.expect(ControlInput.Same(fields.*, ControlInput.Of(.{ .Mouse = .BUTTON_RIGHT }, &.{})));

    //Escape doesn't stop a wait: it is caught
    try world.Click(box, .BUTTON_LEFT);
    try std.testing.expect(try world.KeyDown(.ESCAPE));
    try world.KeyUp(.ESCAPE);
    try world.ProcessUIEvents();
    try std.testing.expect(ControlInput.Same(control.GetComponent(ControlComponent).?.mInput, ControlInput.Of(Key(.ESCAPE), &.{})));

    //a press anywhere else stops the wait, and the field keeps what it had
    try world.Click(box, .BUTTON_LEFT);
    try std.testing.expect(world.Waiting() != null);
    try world.Click(world.mPanel, .BUTTON_LEFT);
    try std.testing.expect(world.Waiting() == null);
    try std.testing.expect(!engine_context.mInputManager.mKeyboardTaken);
    try world.ProcessUIEvents();
    try std.testing.expect(ControlInput.Same(control.GetComponent(ControlComponent).?.mInput, ControlInput.Of(Key(.ESCAPE), &.{})));
}
