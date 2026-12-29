const std = @import("std");
const builtin = @import("builtin");
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const InputEnums = @import("InputEnums.zig");
const Tracy = @import("../Core/Tracy.zig");
const InputManager = @This();

/// How far the mouse can move between pressing and releasing a button and still count as a click
/// rather than a drag, in window coordinates. A left drag rotates the editor camera, a left click selects.
pub const CLICK_DRAG_THRESHOLD: f32 = 4.0;

/// Indexed by the scan code's value rather than std.EnumSet: ScanCodes has gaps, and EnumSet looks those enums up with
/// a linear scan over every field
const KeySet = std.StaticBitSet(@intFromEnum(InputEnums.ScanCodes.COUNT));
//BUTTON_X2 is the highest button, so this has a bit for each button's value
const MouseSet = std.StaticBitSet(@intFromEnum(InputEnums.MouseCodes.BUTTON_X2) + 1);

_KeyPressedSet: KeySet,
//which of the pressed keys the OS has started repeating. Only ever set for a key that is also in _KeyPressedSet
_KeyRepeatedSet: KeySet,
_MousePressedSet: MouseSet,
_MouseRepeatedSet: MouseSet,
_MousePosition: Vec2(f32),
_MouseScrolled: Vec2(f32),
_MousePositionDelta: Vec2(f32),
//where each button went down, while it is held. Null when it isn't, or once its release was handled
_MouseDownPositions: std.EnumArray(InputEnums.MouseCodes, ?Vec2(f32)),
/// Set while a text input has the keyboard in any world (UIManager.SyncKeyboardTaken, see FocusSystem): the keys are being typed into it, so IsKeyPressed and
/// IsKeyRepeated read false for everything else, the way a script in a scene under the text field never hears its
/// key events
mKeyboardTaken: bool,
/// Whether the window sends typed text now (UIManager.UpdateAfterLayout)
mTextInputOn: bool,
/// Set by RequestRelativeMouse while something wants the mouse relative, read and cleared by the window at the start of
/// the next frame (Window.PollInputEvents). Asked for again every frame, so it can never be left on by something that
/// stopped asking
mRelativeMouseRequested: bool,
/// Set by the editor once a frame for its camera's script (EditorCameraInput), which only it reads
mEditorCamera: EditorCameraState,

/// What the editor camera's script needs to know that only the editor can see
pub const EditorCameraState = struct {
    /// the game being played has the keyboard and mouse (PlayKeyboard): the camera reacts to neither
    Off: bool = false,
    /// the mouse is over the editor camera's view, not a window or panel in front of it: drags and the wheel start
    /// only there
    Hovered: bool = false,
    /// the letters and Space are the editor's (stopped): flying with W A S D Q E and Space + drag. In Play they are the
    /// game's
    Keys: bool = true,
    /// the direction through the mouse into the editor camera's view, on a frame the wheel turned over it, for zooming
    /// toward the mouse
    MouseRay: ?MathTypes.Vec3(f32) = null,
    /// set by the script: it is flying (right mouse held), so the editor's stopped-only keys are its until it lets go
    Flying: bool = false,
    /// on the frame a left press with Alt went down over the view: where the ray under the mouse hit something, the
    /// point the orbit goes around. Null when it hit nothing
    PressHit: ?MathTypes.Vec3(f32) = null,
    /// set by the editor (F / Shift+F), taken by the script: slide to see Center from Distance away, facing the way it
    /// faces now, and orbit around Center from then on
    FrameTo: ?FrameTarget = null,

    pub const FrameTarget = struct {
        Center: MathTypes.Vec3(f32),
        Distance: f32,
    };
};

pub const empty: InputManager = .{
    ._KeyPressedSet = .empty,
    ._KeyRepeatedSet = .empty,
    ._MousePressedSet = .empty,
    ._MouseRepeatedSet = .empty,
    ._MousePosition = .{ .x = 0.0, .y = 0.0 },
    ._MouseScrolled = .{ .x = 0.0, .y = 0.0 },
    ._MousePositionDelta = .{ .x = 0.0, .y = 0.0 },
    ._MouseDownPositions = .initFill(null),
    .mKeyboardTaken = false,
    .mTextInputOn = false,
    .mRelativeMouseRequested = false,
    .mEditorCamera = .{},
};

pub fn IsKeyPressed(self: *const InputManager, key: InputEnums.ScanCodes) bool {
    if (self.mKeyboardTaken) return false;
    return self._KeyPressedSet.isSet(@intFromEnum(key));
}
/// Whether the key is down even while a text input has the keyboard, for what is doing the typing (e.g. Ctrl for
/// Ctrl+V)
pub fn IsKeyPressedUnfiltered(self: *const InputManager, key: InputEnums.ScanCodes) bool {
    return self._KeyPressedSet.isSet(@intFromEnum(key));
}
/// Whether either Shift is down, even while a text input has the keyboard
pub fn IsShiftHeld(self: *const InputManager) bool {
    return self.IsKeyPressedUnfiltered(.LSHIFT) or self.IsKeyPressedUnfiltered(.RSHIFT);
}
pub fn IsKeyRepeated(self: *const InputManager, key: InputEnums.ScanCodes) bool {
    if (self.mKeyboardTaken) return false;
    return self._KeyRepeatedSet.isSet(@intFromEnum(key));
}
pub fn IsMousePressed(self: *const InputManager, button: InputEnums.MouseCodes) bool {
    return self._MousePressedSet.isSet(@intFromEnum(button));
}
pub fn IsMouseRepeated(self: *const InputManager, button: InputEnums.MouseCodes) bool {
    return self._MouseRepeatedSet.isSet(@intFromEnum(button));
}
pub fn GetMousePosition(self: *const InputManager) Vec2(f32) {
    return self._MousePosition;
}
/// How far the mouse moved this frame, in window coordinates. Keeps counting past the edge of the window and screen
/// while the mouse is relative (RequestRelativeMouse)
pub fn GetMousePositionDelta(self: *const InputManager) Vec2(f32) {
    return self._MousePositionDelta;
}
/// How far the wheel turned this frame: every wheel event's amount added up, zero on a frame without any
pub fn GetMouseScrolled(self: *const InputManager) Vec2(f32) {
    return self._MouseScrolled;
}

pub fn SetKeyPressed(self: *InputManager, key: InputEnums.ScanCodes) void {
    const index = @intFromEnum(key);
    //a press for a key that is already down is the OS repeating it
    if (self._KeyPressedSet.isSet(index)) self._KeyRepeatedSet.set(index);
    self._KeyPressedSet.set(index);
}

pub fn SetKeyReleased(self: *InputManager, key: InputEnums.ScanCodes) void {
    const index = @intFromEnum(key);
    self._KeyPressedSet.unset(index);
    self._KeyRepeatedSet.unset(index);
}

/// `position` is where the button went down, in window coordinates.
pub fn SetMousePressed(self: *InputManager, button: InputEnums.MouseCodes, position: Vec2(f32)) void {
    const index = @intFromEnum(button);
    if (self._MousePressedSet.isSet(index)) self._MouseRepeatedSet.set(index);
    self._MousePressedSet.set(index);
    self._MouseDownPositions.set(button, position);
}

/// `position` is where the button came up. Returns whether this press and release was a click: it went
/// down and came up within CLICK_DRAG_THRESHOLD of the same spot, rather than dragging somewhere.
pub fn SetMouseReleased(self: *InputManager, button: InputEnums.MouseCodes, position: Vec2(f32)) bool {
    const index = @intFromEnum(button);
    self._MousePressedSet.unset(index);
    self._MouseRepeatedSet.unset(index);

    const down_position = self._MouseDownPositions.get(button) orelse return false;
    self._MouseDownPositions.set(button, null);
    return down_position.Distance(position) < CLICK_DRAG_THRESHOLD;
}

/// Makes the mouse relative: the cursor is hidden and held in place, and how far it moves keeps counting however far it
/// goes, for turning a camera by dragging or a game's mouse look. Asked for as long as it is wanted: a game's script each
/// time its OnGameTick runs (the game keeps it in between, ActionInput.mLocksMouse), anything else every pass of the loop.
/// Once nothing asks, the cursor comes back where it was
pub fn RequestRelativeMouse(self: *InputManager) void {
    self.mRelativeMouseRequested = true;
}

/// `position` is where the mouse is, `delta` how far it moved this frame: the two differ while the mouse is relative,
/// when the position stays put
pub fn SetMouseMotion(self: *InputManager, position: Vec2(f32), delta: Vec2(f32)) void {
    self._MousePosition = position;
    self._MousePositionDelta = delta;
}

pub fn SetMouseScrolled(self: *InputManager, frame_scrolled: Vec2(f32)) void {
    self._MouseScrolled = frame_scrolled;
}
