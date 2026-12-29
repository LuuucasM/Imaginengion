//! Everything the player did for one tick of the played world (Programs/GameTick.zig), in the order it happened: what the
//! pointer was over, the buttons, keys and wheel, and the text typed and pasted. A program gathers into it each pass of
//! the loop (Gather), the tick takes all of it, and then it is empty again. A pass with no tick to take it only adds to it.
//!
//! It is all a tick knows of this machine: what the pointer is over is found while gathering, and the clipboard read then,
//! so handing the same input over again does the same thing with no mouse, window or layout. What a widget makes of it (a
//! checkbox ticked, a slider's value, a text field's text) isn't kept: the widget does it again inside the tick.
//!
//!     try input.Gather(engine_context, pointer, true);
//!     try GameTick.Run(.Game, engine_context, program, &input, &rerun);
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const UIManager = @import("../UI/UIManager.zig");
const WindowEventData = @import("../Events/WindowEventData.zig");
const WindowEvent = WindowEventData.EventT;
const Vec2 = @import("../Math/MathTypes.zig").Vec2;

const TickInput = @This();

/// Where the pointer is, for the world the input is for
pub const Pointer = struct {
    mAt: PointerSystem.Input = .{},
    /// it is over a view of the played world, rather than the editor's own UI around it
    mOverGame: bool = false,
};

/// One thing that happened
pub const Entry = union(enum) {
    /// where the pointer is, and what it is over, for everything after it up to the next one
    Pointer: Pointer,
    /// one of the window's input events
    Event: WindowEvent,
    /// a key that went down for something outside the world (the editor's own UI or shortcuts): held as far as the world's
    /// modifiers go, but pressing none of its ports, and nothing its UI hears
    Taken: WindowEventData.KeyboardPressedEvent,
    /// text pasted (TextOf), after the event of the key that did it
    Paste: struct { mStart: usize, mLen: usize },
};

/// How the mouse moved, for game scripts (Core.MouseMoved, Core.MouseScrolled)
pub const Mouse = struct {
    /// in window pixels. Keeps counting while the mouse is locked
    mMoved: Vec2(f32) = .{ .x = 0, .y = 0 },
    mScrolled: Vec2(f32) = .{ .x = 0, .y = 0 },

    pub fn Add(self: *Mouse, more: Mouse) void {
        self.mMoved = Sum(self.mMoved, more.mMoved);
        self.mScrolled = Sum(self.mScrolled, more.mScrolled);
    }
};

pub const empty: TickInput = .{};

mEntries: std.ArrayList(Entry) = .empty,
/// The bytes of the entries' pasted text
mPasted: std.ArrayList(u8) = .empty,
mMouse: Mouse = .{},

pub fn Deinit(self: *TickInput, keep_allocator: std.mem.Allocator) void {
    self.mEntries.deinit(keep_allocator);
    self.mPasted.deinit(keep_allocator);
    self.* = .empty;
}

/// Empty again, for the next tick
pub fn Clear(self: *TickInput) void {
    self.mEntries.clearRetainingCapacity();
    self.mPasted.clearRetainingCapacity();
    self.mMouse = .{};
}

/// Adds this pass's input, once the window's events are read (Window.PollInputEvents): where the pointer is now, then the
/// events, which are taken off the queue. `games_mouse`: whether the mouse is the played world's to read, so its scripts
/// don't turn with a mouse that is on the editor's UI
pub fn Gather(self: *TickInput, engine_context: *EngineContext, pointer: Pointer, games_mouse: bool) !void {
    const zone = Tracy.ZoneInit("TickInput::Gather", @src());
    defer zone.Deinit();
    try self.AddPointer(engine_context.Keep(), pointer);

    const events = engine_context.mSystemEventManager.mEventsArray.getPtr(.InputEvent);
    zone.Value(events.items.len);
    for (events.items) |event| try self.AddEvent(engine_context, event);
    events.clearRetainingCapacity();

    if (games_mouse) self.GatherMouse(engine_context);
}

/// Adds how the mouse moved this pass
pub fn GatherMouse(self: *TickInput, engine_context: *EngineContext) void {
    const input_manager = &engine_context.mInputManager;
    self.mMouse.Add(.{ .mMoved = input_manager.GetMousePositionDelta(), .mScrolled = input_manager.GetMouseScrolled() });
}

fn Sum(a: Vec2(f32), b: Vec2(f32)) Vec2(f32) {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

/// Whether the player did something in it that shouldn't wait for the next tick (Programs/TickRerun.zig): anything but moving the
/// mouse, a key held down repeating, and what the editor took
pub fn HasPress(self: *const TickInput) bool {
    for (self.mEntries.items) |entry| switch (entry) {
        .Event => |event| switch (event) {
            .KeyboardPressed => |e| if (e._Repeat == 0) return true,
            .KeyboardReleased, .MousePressed, .MouseReleased, .MouseClicked, .MouseScrolled, .TextTyped => return true,
            else => {},
        },
        .Paste => return true,
        .Pointer, .Taken => {},
    };
    return false;
}

/// Moves everything in `later` to after what is in here, but how the mouse moved, which stays there for the next tick
pub fn TakePresses(self: *TickInput, keep_allocator: std.mem.Allocator, later: *TickInput) !void {
    try self.mEntries.ensureUnusedCapacity(keep_allocator, later.mEntries.items.len);
    try self.mPasted.ensureUnusedCapacity(keep_allocator, later.mPasted.items.len);
    const pasted_before = self.mPasted.items.len;
    self.mPasted.appendSliceAssumeCapacity(later.mPasted.items);
    for (later.mEntries.items) |entry| {
        var moved = entry;
        if (moved == .Paste) moved.Paste.mStart += pasted_before;
        self.mEntries.appendAssumeCapacity(moved);
    }
    self.mMouse.Add(.{ .mScrolled = later.mMouse.mScrolled });
    const moved = later.mMouse.mMoved;
    later.Clear();
    later.mMouse.mMoved = moved;
}

/// Where the pointer is now. In place of where it was, if nothing has happened there
pub fn AddPointer(self: *TickInput, keep_allocator: std.mem.Allocator, pointer: Pointer) !void {
    if (self.mEntries.items.len > 0) {
        const newest = &self.mEntries.items[self.mEntries.items.len - 1];
        if (newest.* == .Pointer) {
            newest.* = .{ .Pointer = pointer };
            return;
        }
    }
    try self.mEntries.append(keep_allocator, .{ .Pointer = pointer });
}

fn AddEvent(self: *TickInput, engine_context: *EngineContext, event: WindowEvent) !void {
    const keep_allocator = engine_context.Keep();
    try self.mEntries.append(keep_allocator, .{ .Event = event });

    //Ctrl+V while a text input has the keyboard: what is on the clipboard now, which a tick can't read for itself
    if (event != .KeyboardPressed or event.KeyboardPressed._InputCode != .V) return;
    const input_manager = &engine_context.mInputManager;
    if (!input_manager.IsKeyPressedUnfiltered(.LCTRL) and !input_manager.IsKeyPressedUnfiltered(.RCTRL)) return;
    if (!UIManager.IsTyping(engine_context)) return;
    try self.AddPaste(keep_allocator, try engine_context.mAppWindow.GetClipboardText(engine_context.Scratch()));
}

/// `text` pasted into the text input with the keyboard
pub fn AddPaste(self: *TickInput, keep_allocator: std.mem.Allocator, text: []const u8) !void {
    const start = self.mPasted.items.len;
    try self.mPasted.appendSlice(keep_allocator, text);
    try self.mEntries.append(keep_allocator, .{ .Paste = .{ .mStart = start, .mLen = text.len } });
}

/// A paste's text. Good until the next Gather or Clear
pub fn TextOf(self: *const TickInput, paste: @FieldType(Entry, "Paste")) []const u8 {
    return self.mPasted.items[paste.mStart..][0..paste.mLen];
}
