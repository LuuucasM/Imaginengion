const std = @import("std");
const builtin = @import("builtin");
const WindowEvent = @import("../Events/WindowEventData.zig").Event;
const TextTypedEvent = @import("../Events/WindowEventData.zig").TextTypedEvent;

const sdl = @import("../Core/CImports.zig").sdl;
const stb = @import("../Core/CImports.zig").stb;

const Tracy = @import("../Core/Tracy.zig");
const Vec2 = @import("../Math/MathTypes.zig").Vec2;

const EngineContext = @import("../Core/EngineContext.zig");

const SDLWindow = @This();

_Title: []const u8 = "Imaginengion\x00",
_Width: usize = 1600,
_Height: usize = 900,
_Window: ?*sdl.SDL_Window = null,
/// Set and cleared by SDL's minimize and restore events (PollInputEvents). While true nothing can be drawn into the
/// window, so no pass renders (Renderer.AcquireFrame)
mIsMinimized: bool = false,
/// While the mouse is relative (InputManager.RequestRelativeMouse): where the cursor was when it started, which is
/// where it is put back when it ends. Null while it isn't
mRelativeStart: ?Vec2(f32) = null,

pub fn Init(self: *SDLWindow, engine_context: *EngineContext) void {
    self._Window = sdl.SDL_CreateWindow(self._Title.ptr, @intCast(self._Width), @intCast(self._Height), sdl.SDL_WINDOW_RESIZABLE);
    std.debug.assert(self._Window != null);
    _ = sdl.SDL_SetPointerProperty(sdl.SDL_GetWindowProperties(self._Window), "engine", engine_context);
}

pub fn Deinit(self: *SDLWindow) void {
    std.debug.assert(self._Window != null);
    sdl.SDL_DestroyWindow(self._Window);
}

pub fn GetWidth(self: SDLWindow) usize {
    return self._Width;
}

pub fn GetHeight(self: SDLWindow) usize {
    return self._Height;
}

pub fn GetNativeWindow(self: SDLWindow) *sdl.SDL_Window {
    std.debug.assert(self._Window != null);
    return self._Window.?;
}

pub fn IsMinimized(self: SDLWindow) bool {
    return self.mIsMinimized;
}

/// Pixels per window coordinate. 1.0 means mouse positions and render target
/// pixels are all the same unit.
pub fn GetPixelDensity(self: SDLWindow) f32 {
    return sdl.SDL_GetWindowPixelDensity(self._Window);
}

/// The OS content scale for the display the window is on, e.g. 1.5 at 150% Windows scaling.
pub fn GetDisplayScale(self: SDLWindow) f32 {
    return sdl.SDL_GetWindowDisplayScale(self._Window);
}

/// Sets the icon in the title bar and taskbar from a PNG's bytes. SDL keeps its own copy, so the bytes can go away after.
/// Does nothing if there is no window (tests)
pub fn SetIcon(self: SDLWindow, png_bytes: []const u8) !void {
    const window = self._Window orelse return;

    var width: c_int = 0;
    var height: c_int = 0;
    var channels: c_int = 0;
    //the texture loaders turn flipping on for the GPU, the icon wants rows top to bottom
    stb.stbi_set_flip_vertically_on_load(0);
    const pixels = stb.stbi_load_from_memory(png_bytes.ptr, @intCast(png_bytes.len), &width, &height, &channels, 4) orelse return error.IconDecodeFailed;
    defer stb.stbi_image_free(pixels);

    const surface = sdl.SDL_CreateSurfaceFrom(width, height, sdl.SDL_PIXELFORMAT_RGBA32, pixels, width * 4) orelse return error.IconSurfaceFailed;
    defer sdl.SDL_DestroySurface(surface);

    if (!sdl.SDL_SetWindowIcon(window, surface)) return error.SetIconFailed;
}

/// Sets the text in the title bar. SDL wants it ending in a zero, so it is copied with one. Does nothing if there is no
/// window (tests)
pub fn SetTitle(self: SDLWindow, allocator: std.mem.Allocator, title: []const u8) !void {
    const window = self._Window orelse return;
    const terminated = try allocator.dupeSentinel(u8, title, 0);
    defer allocator.free(terminated);
    if (!sdl.SDL_SetWindowTitle(window, terminated.ptr)) return error.SetTitleFailed;
}

/// Asks SDL for typed text (SDL_EVENT_TEXT_INPUT), which it only sends while this is on. On a phone it would also
/// bring up the on-screen keyboard. Does nothing if it is already on, or if there is no window (tests)
pub fn StartTextInput(self: SDLWindow) void {
    const window = self._Window orelse return;
    if (!sdl.SDL_TextInputActive(window)) _ = sdl.SDL_StartTextInput(window);
}

pub fn StopTextInput(self: SDLWindow) void {
    const window = self._Window orelse return;
    if (sdl.SDL_TextInputActive(window)) _ = sdl.SDL_StopTextInput(window);
}

/// A copy of the text on the clipboard, empty if there is none. The caller frees it
pub fn GetClipboardText(_: SDLWindow, allocator: std.mem.Allocator) ![]u8 {
    const clipboard = sdl.SDL_GetClipboardText();
    if (clipboard == null) return allocator.alloc(u8, 0);
    defer sdl.SDL_free(clipboard);
    return allocator.dupe(u8, std.mem.span(clipboard));
}

/// Puts `text` on the clipboard, in place of whatever was there. SDL wants it ending in a zero, so it is copied with one
pub fn SetClipboardText(_: SDLWindow, allocator: std.mem.Allocator, text: []const u8) !void {
    const terminated = try allocator.dupeSentinel(u8, text, 0);
    defer allocator.free(terminated);
    if (!sdl.SDL_SetClipboardText(terminated.ptr)) return error.SetClipboardFailed;
}

/// Turns relative mouse on or off. On: SDL hides the cursor, keeps it in the window, and on Windows reads raw input, so
/// motion keeps coming past the edge of the screen. Off: the cursor comes back where it was when it went relative.
/// Does nothing if there is no window (tests)
fn ApplyRelativeMouse(self: *SDLWindow, want: bool, mouse_position: Vec2(f32)) void {
    const window = self._Window orelse return;
    if (want and self.mRelativeStart == null) {
        if (sdl.SDL_SetWindowRelativeMouseMode(window, true)) self.mRelativeStart = mouse_position;
    } else if (!want) {
        const start = self.mRelativeStart orelse return;
        //while still relative a warp only moves where SDL thinks the cursor is, without a motion event; turning it
        //off then puts the real cursor there
        sdl.SDL_WarpMouseInWindow(window, start.x, start.y);
        _ = sdl.SDL_SetWindowRelativeMouseMode(window, false);
        self.mRelativeStart = null;
    }
}

pub fn PollInputEvents(self: *SDLWindow, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Window::PollInputEvents", @src());
    defer zone.Deinit();
    const input_manager = &engine_context.mInputManager;

    //asked for during the last frame, so before this frame's motion is read
    self.ApplyRelativeMouse(input_manager.mRelativeMouseRequested, input_manager.GetMousePosition());
    input_manager.mRelativeMouseRequested = false;

    //the input manager is the polled state scripts read each frame, so it is kept in step with
    //the events here. mouse motion and scroll are committed once after the loop: the position is
    //the last one, the delta and the scroll are every event's amount added up, zero on a frame
    //without any. The delta is SDL's own per-move amount rather than the change in position, so it
    //keeps counting while the mouse is relative and the position stays put.
    //Motion is not sent as events: nothing needs each move, the pointer system works from the final
    //position once a pass. Windows already folds mouse moves into one per read of the message queue
    //(WM_MOUSEMOVE), so there is at most about one motion event a pass anyway; relative mode reads
    //raw input, which is every move the mouse reports
    var final_mouse_pos = input_manager.GetMousePosition();
    var frame_mouse_delta = Vec2(f32){ .x = 0.0, .y = 0.0 };
    var frame_mouse_scroll = Vec2(f32){ .x = 0.0, .y = 0.0 };

    var event: sdl.SDL_Event = undefined;
    while (sdl.SDL_PollEvent(&event)) {
        switch (event.type) {
            sdl.SDL_EVENT_WINDOW_CLOSE_REQUESTED => {
                try engine_context.mSystemEventManager.Insert(
                    engine_context.Keep(),
                    .WindowEvent,
                    .{ .WindowClose = .{ ._Window = self } },
                );
            },
            sdl.SDL_EVENT_WINDOW_RESIZED => {
                try engine_context.mSystemEventManager.Insert(
                    engine_context.Keep(),
                    .WindowEvent,
                    .{ .WindowResize = .{ ._Width = @intCast(event.window.data1), ._Height = @intCast(event.window.data2) } },
                );
                self._Width = @intCast(event.window.data1);
                self._Height = @intCast(event.window.data2);
            },
            //a minimized window doesn't come as a resize to nothing, it has events of its own. Coming back from it can
            //be either a restore or, for a window that was maximized, a maximize
            sdl.SDL_EVENT_WINDOW_MINIMIZED => self.mIsMinimized = true,
            sdl.SDL_EVENT_WINDOW_RESTORED, sdl.SDL_EVENT_WINDOW_MAXIMIZED => self.mIsMinimized = false,
            sdl.SDL_EVENT_KEY_DOWN => {
                input_manager.SetKeyPressed(@enumFromInt(event.key.scancode));
                if (event.key.repeat) {
                    try engine_context.mSystemEventManager.Insert(
                        engine_context.Keep(),
                        .InputEvent,
                        .{ .KeyboardPressed = .{ ._InputCode = @enumFromInt(event.key.scancode), ._Repeat = 1 } },
                    );
                } else {
                    try engine_context.mSystemEventManager.Insert(
                        engine_context.Keep(),
                        .InputEvent,
                        .{ .KeyboardPressed = .{ ._InputCode = @enumFromInt(event.key.scancode), ._Repeat = 0 } },
                    );
                }
            },
            sdl.SDL_EVENT_KEY_UP => {
                input_manager.SetKeyReleased(@enumFromInt(event.key.scancode));
                try engine_context.mSystemEventManager.Insert(
                    engine_context.Keep(),
                    .InputEvent,
                    .{ .KeyboardReleased = .{ ._InputCode = @enumFromInt(event.key.scancode) } },
                );
            },
            sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                input_manager.SetMousePressed(@enumFromInt(event.button.button), .{ .x = event.button.x, .y = event.button.y });
                try engine_context.mSystemEventManager.Insert(
                    engine_context.Keep(),
                    .InputEvent,
                    .{ .MousePressed = .{
                        ._ButtonCode = @enumFromInt(event.button.button),
                    } },
                );
            },
            sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
                const was_click = input_manager.SetMouseReleased(@enumFromInt(event.button.button), .{ .x = event.button.x, .y = event.button.y });
                try engine_context.mSystemEventManager.Insert(
                    engine_context.Keep(),
                    .InputEvent,
                    .{ .MouseReleased = .{
                        ._ButtonCode = @enumFromInt(event.button.button),
                    } },
                );
                //SDL has no click event, only down and up. its `clicks` counts quick repeats (2 for a
                //double click) but can't tell a click from a drag, so the input manager decides that
                if (was_click) {
                    try engine_context.mSystemEventManager.Insert(
                        engine_context.Keep(),
                        .InputEvent,
                        .{ .MouseClicked = .{
                            ._ButtonCode = @enumFromInt(event.button.button),
                            ._MouseX = event.button.x,
                            ._MouseY = event.button.y,
                            ._Clicks = event.button.clicks,
                        } },
                    );
                }
            },
            sdl.SDL_EVENT_MOUSE_MOTION => {
                //while relative the cursor is hidden and held where it was: SDL's position drifts with the moves
                if (self.mRelativeStart == null) final_mouse_pos = .{ .x = event.motion.x, .y = event.motion.y };
                frame_mouse_delta.x += event.motion.xrel;
                frame_mouse_delta.y += event.motion.yrel;
            },
            sdl.SDL_EVENT_TEXT_INPUT => {
                //SDL's text is only good until the next poll, so it is copied into events, in pieces that end
                //between codepoints
                const text: []const u8 = std.mem.span(event.text.text);
                var start: usize = 0;
                while (start < text.len) {
                    var end = @min(start + TextTypedEvent.MAX_LEN, text.len);
                    while (end < text.len and end > start and text[end] & 0b1100_0000 == 0b1000_0000) end -= 1;
                    var typed = TextTypedEvent{ ._Bytes = undefined, ._Len = @intCast(end - start) };
                    @memcpy(typed._Bytes[0..typed._Len], text[start..end]);
                    try engine_context.mSystemEventManager.Insert(engine_context.Keep(), .InputEvent, .{ .TextTyped = typed });
                    start = end;
                }
            },
            sdl.SDL_EVENT_MOUSE_WHEEL => {
                frame_mouse_scroll.x += event.wheel.x;
                frame_mouse_scroll.y += event.wheel.y;
                try engine_context.mSystemEventManager.Insert(
                    engine_context.Keep(),
                    .InputEvent,
                    .{ .MouseScrolled = .{ ._XOffset = event.wheel.x, ._YOffset = event.wheel.y } },
                );
            },
            else => {},
        }
    }

    input_manager.SetMouseMotion(final_mouse_pos, frame_mouse_delta);
    input_manager.SetMouseScrolled(frame_mouse_scroll);
}
