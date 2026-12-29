//! "Press a key" boxes: boxes whose UI element has an InputCaptureComponent (Widgets.InputBox), each catching one
//! ControlInput, a key or mouse button and what was held with it. Part of the UIManager.
//!   - a left press on one starts it waiting: it shows WAITING_TEXT and takes the keyboard, the way a text field does,
//!     so a key pressed while it waits does nothing else (no editor shortcut, no game key)
//!   - it finishes when a button pressed while it waits comes up: the last one pressed is the input's button, the others
//!     pressed while it waits and still down are its modifiers (tap W: W; hold Ctrl, tap W: Ctrl + W; tap Ctrl alone:
//!     Ctrl). The input goes in its mCaptured, and it and everything it is inside get a ValueChanged
//!   - a mouse button counts when it is pressed on the waiting box; one pressed anywhere else stops the wait, catching
//!     nothing. So no key is kept for stopping it, and Escape can be caught like any other
//! Keys reach it the way they reach a text input: at its scene's turn (UIManager.FindKeyTaker). Key and mouse releases
//! come straight from the window's events (UIManager.OnInputEvent).
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const InputEnums = @import("../Inputs/InputEnums.zig");
const ScanCodes = InputEnums.ScanCodes;
const MouseCodes = InputEnums.MouseCodes;
const ControlInput = @import("../Inputs/ControlInput.zig");
const UIManager = @import("UIManager.zig");
const WidgetActions = @import("WidgetActions.zig");
const InputCaptureComponent = @import("../ECSComponents/UIComponents.zig").InputCaptureComponent;

const InputCaptureSystem = @This();

/// What a waiting box shows
pub const WAITING_TEXT = "Press a key...";
/// The most buttons it keeps track of while waiting: the button and its modifiers, and room for a few more held
const MAX_HELD = 8;

pub const empty: InputCaptureSystem = .{};

/// The box waiting for an input
mWaiting: ?Entity = null,
/// The buttons pressed while it waits and not yet up, in the order they went down
mHeld: [MAX_HELD]ControlInput.Button = @splat(.None),
mHeldCount: usize = 0,

/// The box waiting for an input, null if none is
pub fn Waiting(self: *const InputCaptureSystem) ?Entity {
    const waiting = self.mWaiting orelse return null;
    return if (waiting.IsActive()) waiting else null;
}

/// Where the waiting box's scene sits in the scene stack, which is its turn at key events. Null if none is waiting
pub fn WaitingStackPos(self: *const InputCaptureSystem) ?usize {
    return UIManager.StackPosOf(self.Waiting() orelse return null);
}

/// Forgets the waiting box without touching an entity, for when the world it is in is about to be thrown away
pub fn Reset(self: *InputCaptureSystem, engine_context: *EngineContext) void {
    const was_waiting = self.mWaiting != null;
    self.* = .empty;
    //the keyboard stays taken if a text input has it
    if (was_waiting) UIManager.SyncKeyboardTaken(engine_context);
}

/// A mouse button went down on what the pointer system has it over: call it after the focus system's OnPressed, which
/// gives the keyboard back when a press ends a text input's edit, so a press that starts a wait keeps it. On the
/// waiting box it counts as pressed; anywhere else it stops the wait. A left press on a box that isn't waiting starts
/// it waiting
pub const OnPressed = struct {
    pub const Name = "InputCaptureOnPressed";

    pub fn Run(engine_context: *EngineContext, self: *InputCaptureSystem, pointer: *const PointerSystem, button: MouseCodes) !void {
        const pressed = BoxUnder(pointer);
        if (self.Waiting()) |waiting| {
            if (pressed != null and pressed.?.Eq(waiting)) return self.Hold(.{ .Mouse = button });
            self.Stop(engine_context);
        }
        if (button != .BUTTON_LEFT) return;
        try self.Start(engine_context, pressed orelse return);
    }
};

/// A mouse button came up
pub const OnMouseReleased = struct {
    pub const Name = "InputCaptureOnMouseReleased";

    pub fn Run(engine_context: *EngineContext, self: *InputCaptureSystem, button: MouseCodes) !void {
        try self.Released(engine_context, .{ .Mouse = button });
    }
};

/// A key went down and it is the waiting box's turn at it. A key held long enough to repeat is the same press
pub const OnKeyPressed = struct {
    pub const Name = "InputCaptureOnKeyPressed";

    pub fn Run(_: *EngineContext, self: *InputCaptureSystem, key: ScanCodes, repeat: bool) !void {
        if (repeat or self.Waiting() == null) return;
        self.Hold(.{ .Key = key });
    }
};

/// A key came up
pub const OnKeyReleased = struct {
    pub const Name = "InputCaptureOnKeyReleased";

    pub fn Run(engine_context: *EngineContext, self: *InputCaptureSystem, key: ScanCodes) !void {
        try self.Released(engine_context, .{ .Key = key });
    }
};

/// Part of the UI's check (UIManager.Check): lets go of a waiting box that has gone (its inspector built again), giving the
/// keyboard back
pub const Check = struct {
    pub const Name = "InputCaptureCheck";

    pub fn Run(engine_context: *EngineContext, self: *InputCaptureSystem) !void {
        if (self.mWaiting != null and self.Waiting() == null) self.Stop(engine_context);
    }
};

/// The input the buttons held make: the last one pressed, with the ones before it as its modifiers, the nearest first.
/// None when nothing was pressed
pub fn InputOf(held: []const ControlInput.Button) ControlInput {
    if (held.len == 0) return .{};
    var modifiers: [MAX_HELD]ControlInput.Button = undefined;
    const before = held[0 .. held.len - 1];
    for (0..before.len) |i| modifiers[i] = before[before.len - 1 - i];
    return ControlInput.Of(held[held.len - 1], modifiers[0..before.len]);
}

fn Start(self: *InputCaptureSystem, engine_context: *EngineContext, box: Entity) !void {
    self.* = .{ .mWaiting = box };
    engine_context.mInputManager.mKeyboardTaken = true;
    const label = UIManager.LabelOf(box) orelse return;
    try WidgetActions.SetText(engine_context, label, WAITING_TEXT);
}

/// Stops waiting, catching nothing: the box shows its field again from the next frame
fn Stop(self: *InputCaptureSystem, engine_context: *EngineContext) void {
    self.Reset(engine_context);
}

fn Hold(self: *InputCaptureSystem, button: ControlInput.Button) void {
    for (self.mHeld[0..self.mHeldCount]) |held| {
        if (held.Eql(button)) return;
    }
    if (self.mHeldCount == MAX_HELD) return;
    self.mHeld[self.mHeldCount] = button;
    self.mHeldCount += 1;
}

/// `button` came up: if it was pressed while waiting, the wait ends with what is held
fn Released(self: *InputCaptureSystem, engine_context: *EngineContext, button: ControlInput.Button) !void {
    const zone = Tracy.ZoneInit("InputCaptureSystem::Released", @src());
    defer zone.Deinit();
    const waiting = self.Waiting() orelse return;
    for (self.mHeld[0..self.mHeldCount]) |held| {
        if (held.Eql(button)) break;
    } else return;

    const input = InputOf(self.mHeld[0..self.mHeldCount]);
    self.Stop(engine_context);
    const capture = UIManager.GetUIComponentMut(waiting, InputCaptureComponent) orelse return;
    capture.mCaptured = input;
    try UIManager.Of(waiting).SendToChain(engine_context, waiting, .ValueChanged);
}

/// The "press a key" box the pointer is over, if it is over one: the pressed entity or what it is inside
fn BoxUnder(pointer: *const PointerSystem) ?Entity {
    for (pointer.mHovered.items) |entity| {
        if (entity.IsActive() and UIManager.HasUIComponent(entity, InputCaptureComponent)) return entity;
    }
    return null;
}
