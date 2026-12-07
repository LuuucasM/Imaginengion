//! What one control listens for (see ControlComponent): a key or mouse button, and up to MAX_MODIFIERS more buttons that
//! have to be held first, any key or mouse button (Ctrl + W, Shift + Left Click, W + E).
//!   - a modifier means "must be held", not "nothing else held": W still fires with Shift down
//!   - a left/right key as a modifier counts either side: it is kept as the left one (Same), so a Ctrl + W saved with
//!     the left Ctrl is met by the right one too. As the button itself a key keeps its side
//! Which binding wins when two match, and the modifiers going down first, are the input step's (it reads the keys).
const std = @import("std");
const InputEnums = @import("InputEnums.zig");
const ScanCodes = InputEnums.ScanCodes;
const MouseCodes = InputEnums.MouseCodes;

const ControlInput = @This();

/// The most modifiers one input has: enough for Ctrl + Shift + S
pub const MAX_MODIFIERS = 2;

/// One key or mouse button, or none
pub const Button = union(enum) {
    None,
    Key: ScanCodes,
    Mouse: MouseCodes,

    pub fn Eql(a: Button, b: Button) bool {
        return switch (a) {
            .None => b == .None,
            .Key => |key| b == .Key and b.Key == key,
            .Mouse => |mouse| b == .Mouse and b.Mouse == mouse,
        };
    }

    /// As a modifier: a right Ctrl, Shift, Alt or GUI key is kept as the left one, which stands for either side
    pub fn AsModifier(self: Button) Button {
        const key = switch (self) {
            .Key => |key| key,
            else => return self,
        };
        return .{ .Key = switch (key) {
            .RCTRL => .LCTRL,
            .RSHIFT => .LSHIFT,
            .RALT => .LALT,
            .RGUI => .LGUI,
            else => key,
        } };
    }

    /// Its name as the editor shows it: "W", "Left Ctrl", "Mouse Right". As a modifier a left/right key drops its side
    /// ("Ctrl"), since it stands for either
    pub fn ShownName(self: Button, as_modifier: bool) []const u8 {
        return switch (self) {
            .None => "Not set",
            .Mouse => |mouse| switch (mouse) {
                .BUTTON_LEFT => "Mouse Left",
                .BUTTON_MIDDLE => "Mouse Middle",
                .BUTTON_RIGHT => "Mouse Right",
                .BUTTON_X1 => "Mouse Back",
                .BUTTON_X2 => "Mouse Forward",
            },
            .Key => |key| switch (key) {
                .LCTRL => if (as_modifier) "Ctrl" else "Left Ctrl",
                .LSHIFT => if (as_modifier) "Shift" else "Left Shift",
                .LALT => if (as_modifier) "Alt" else "Left Alt",
                .LGUI => if (as_modifier) "Win" else "Left Win",
                .RCTRL => if (as_modifier) "Ctrl" else "Right Ctrl",
                .RSHIFT => if (as_modifier) "Shift" else "Right Shift",
                .RALT => if (as_modifier) "Alt" else "Right Alt",
                .RGUI => if (as_modifier) "Win" else "Right Win",
                .RETURN => "Enter",
                .ESCAPE => "Escape",
                .BACKSPACE => "Backspace",
                .TAB => "Tab",
                .SPACE => "Space",
                .UP => "Up Arrow",
                .DOWN => "Down Arrow",
                .LEFT => "Left Arrow",
                .RIGHT => "Right Arrow",
                else => @tagName(key),
            },
        };
    }
};

/// The button that fires it
mButton: Button = .None,
/// What has to be held for it, the used ones first, the rest None
mModifiers: [MAX_MODIFIERS]Button = @splat(.None),

/// `button` with `modifiers` held: each modifier kept as AsModifier, one that is the button itself or already listed
/// left out, and past MAX_MODIFIERS dropped
pub fn Of(button: Button, modifiers: []const Button) ControlInput {
    var input = ControlInput{ .mButton = button };
    var count: usize = 0;
    for (modifiers) |modifier| {
        if (count == MAX_MODIFIERS) break;
        const kept = modifier.AsModifier();
        if (kept == .None or kept.Eql(button.AsModifier())) continue;
        if (input.HasModifier(kept)) continue;
        input.mModifiers[count] = kept;
        count += 1;
    }
    return input;
}

/// Whether it has a button: one with none is never pressed
pub fn IsSet(self: ControlInput) bool {
    return self.mButton != .None;
}

/// The modifiers it has, in the order they were given
pub fn Modifiers(self: *const ControlInput) []const Button {
    for (self.mModifiers, 0..) |modifier, i| {
        if (modifier == .None) return self.mModifiers[0..i];
    }
    return &self.mModifiers;
}

/// Whether `modifier` (as AsModifier keeps it) is one of its modifiers
pub fn HasModifier(self: ControlInput, modifier: Button) bool {
    for (self.mModifiers) |own| {
        if (own != .None and own.Eql(modifier)) return true;
    }
    return false;
}

/// The same button with the same modifiers, in any order: two controls listening for this are pressed together
pub fn Same(a: ControlInput, b: ControlInput) bool {
    if (!a.mButton.Eql(b.mButton)) return false;
    if (a.Modifiers().len != b.Modifiers().len) return false;
    for (a.Modifiers()) |modifier| {
        if (!b.HasModifier(modifier)) return false;
    }
    return true;
}

/// The longest ShownText can be: a few names and their pluses
pub const SHOWN_LEN = 64;

/// How the editor shows it: "Ctrl + Shift + S", "Mouse Right", "Not set"
pub fn ShownText(self: ControlInput, buffer: *[SHOWN_LEN]u8) []const u8 {
    var writer = std.Io.Writer.fixed(buffer);
    for (self.Modifiers()) |modifier| {
        writer.print("{s} + ", .{modifier.ShownName(true)}) catch break;
    }
    writer.writeAll(self.mButton.ShownName(false)) catch {};
    return writer.buffered();
}

/// Saved as the button and the used modifiers, each by its name in the code: {"Button":{"Key":"W"},"Modifiers":[...]}
const Saved = struct {
    Button: Button = .None,
    Modifiers: []const Button = &.{},
};

pub fn jsonStringify(self: *const ControlInput, jw: anytype) !void {
    try jw.write(Saved{ .Button = self.mButton, .Modifiers = self.Modifiers() });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!ControlInput {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    return Of(saved.Button, saved.Modifiers);
}
