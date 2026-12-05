const InputEnums = @import("../Inputs/InputEnums.zig");
const ScanCodes = InputEnums.ScanCodes;
const MouseCodes = InputEnums.MouseCodes;
const MouseWheelDir = InputEnums.MouseWheelDir;
const Window = @import("../Windows/Window.zig");
const PresentMode = @import("../Renderer/RenderPlatform.zig").PresentMode;

pub const EventCategories = enum {
    InputEvent,
    WindowEvent,
    /// processed at the very start of the next pass of the loop, before it takes its frame's window image: for changes
    /// that can only be made between frames
    FrameStart,
};

pub const EventT = union(enum) {
    DefaultEvent: DefaultEvent,
    WindowClose: WindowCloseEvent,
    WindowResize: WindowResizeEvent,
    KeyboardPressed: KeyboardPressedEvent,
    KeyboardReleased: KeyboardReleasedEvent,
    MousePressed: MousePressedEvent,
    MouseReleased: MouseReleasedEvent,
    MouseClicked: MouseClickedEvent,
    MouseMoved: MouseMovedEvent,
    MouseScrolled: MouseScrolledEvent,
    TextTyped: TextTypedEvent,
    PresentMode: PresentModeEvent,
};

/// Switches vsync on or off (Renderer.SetPresentMode). A FrameStart event: the switch can only be made between frames,
/// which the start of a pass always is
pub const PresentModeEvent = struct {
    _Mode: PresentMode,
};

pub const DefaultEvent = struct {};

pub const KeyboardPressedEvent = struct {
    _InputCode: ScanCodes,
    _Repeat: u8,
};
pub const KeyboardReleasedEvent = struct {
    _InputCode: ScanCodes,
};
pub const MousePressedEvent = struct {
    _ButtonCode: MouseCodes,
};
pub const MouseReleasedEvent = struct {
    _ButtonCode: MouseCodes,
};
/// Sent after MouseReleased when the button came up where it went down (within the input manager's
/// CLICK_DRAG_THRESHOLD), rather than after a drag.
pub const MouseClickedEvent = struct {
    _ButtonCode: MouseCodes,
    _MouseX: f32, //where it was clicked, in window coordinates
    _MouseY: f32,
    _Clicks: u8, //from SDL: 1 for a single click, 2 for a double click, and so on
};
/// Text the keyboard typed: what the keys make with shift, the keyboard's layout and accents worked out, so not one
/// event per key. Only sent while something is taking text (see FocusSystem). Longer text (pasted from an input
/// method) comes as several events in a row, split between codepoints
pub const TextTypedEvent = struct {
    pub const MAX_LEN = 16;
    _Bytes: [MAX_LEN]u8,
    _Len: u8,

    pub fn Text(self: *const TextTypedEvent) []const u8 {
        return self._Bytes[0..self._Len];
    }
};

pub const MouseMovedEvent = struct {
    _MouseX: f32,
    _MouseY: f32,
};

pub const MouseScrolledEvent = struct {
    _XOffset: f32,
    _YOffset: f32,
};

pub const WindowCloseEvent = struct {
    _Window: *anyopaque,
};

pub const WindowResizeEvent = struct {
    _Width: usize,
    _Height: usize,
};
