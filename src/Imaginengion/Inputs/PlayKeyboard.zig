//! While a game is played in the editor it can have the keyboard: every key goes to it, F-keys and Ctrl combinations
//! included, but one combo the editor keeps to get the keyboard and the mouse back, the take-back combo. This keeps the
//! combo, per project (Project Settings), Shift + F1 unless the project picks another. Who has the keyboard is the
//! editor's (EditorProgram). A built game has none of this: there every key is the game's
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const InputManager = @import("Input.zig");
const ControlInput = @import("ControlInput.zig");
const ScanCodes = @import("InputEnums.zig").ScanCodes;

const PlayKeyboard = @This();

/// What a project starts with: on the left of the keyboard, and a combo games almost never use
pub const DEFAULT_TAKE_BACK = ControlInput.Of(.{ .Key = .F1 }, &.{.{ .Key = .LSHIFT }});

/// The combo that takes the keyboard back from the game: always a key, never nothing, since with no way out the game
/// would keep the keyboard until it stopped
mTakeBack: ControlInput = DEFAULT_TAKE_BACK,
/// Changes whenever the combo does, for what shows it
mVersion: u32 = 0,

/// Makes `input` the take-back combo. Nothing (a box cleared) is the default again. A mouse button can't be one: the
/// game's view takes those as the game's clicks
pub fn SetTakeBack(self: *PlayKeyboard, input: ControlInput) error{NotAKey}!void {
    const kept = if (input.IsSet()) input else DEFAULT_TAKE_BACK;
    if (kept.mButton != .Key) return error.NotAKey;
    for (kept.Modifiers()) |modifier| {
        if (modifier != .Key) return error.NotAKey;
    }
    self.mTakeBack = kept;
    self.mVersion +%= 1;
}

/// Whether `key` going down with what `input` has held is the take-back combo. A modifier kept as a left key
/// (ControlInput.Button.AsModifier) is met by either side; more held than the combo asks for still counts
pub fn IsTakeBack(self: *const PlayKeyboard, key: ScanCodes, input: *const InputManager) bool {
    if (!self.mTakeBack.mButton.Eql(.{ .Key = key })) return false;
    for (self.mTakeBack.Modifiers()) |modifier| {
        const left = modifier.Key;
        const right: ?ScanCodes = switch (left) {
            .LCTRL => .RCTRL,
            .LSHIFT => .RSHIFT,
            .LALT => .RALT,
            .LGUI => .RGUI,
            else => null,
        };
        const held = input.IsKeyPressedUnfiltered(left) or (if (right) |r| input.IsKeyPressedUnfiltered(r) else false);
        if (!held) return false;
    }
    return true;
}

//=========================================== PROJECT SETTINGS ===========================================

pub const ProjectSettingsName = "PlayKeyboard";

const SettingsFile = struct {
    TakeBack: ControlInput = DEFAULT_TAKE_BACK,
};

pub fn SaveProjectSettings(self: *PlayKeyboard, _: *EngineContext, write_stream: *std.json.Stringify) !void {
    try write_stream.write(SettingsFile{ .TakeBack = self.mTakeBack });
}

/// The settings in the file. What the file doesn't have, or a combo that can't be one, is a new project's
pub fn LoadProjectSettings(self: *PlayKeyboard, engine_context: *EngineContext, scanner: *std.json.Scanner) !void {
    try self.ResetProjectSettings(engine_context);
    const settings = try std.json.innerParse(SettingsFile, engine_context.Scratch(), scanner, .{
        .allocate = .alloc_always,
        .max_value_len = std.json.default_max_value_len,
        .ignore_unknown_fields = true,
    });
    self.SetTakeBack(settings.TakeBack) catch std.log.warn("The take-back combo has to be a key, so it is Shift + F1 again", .{});
}

/// Back to a new project's: Shift + F1
pub fn ResetProjectSettings(self: *PlayKeyboard, _: *EngineContext) !void {
    self.mTakeBack = DEFAULT_TAKE_BACK;
    self.mVersion +%= 1;
}
//========================================= END PROJECT SETTINGS =========================================
