//! The take-back combo of a game played in the editor (Inputs/PlayKeyboard.zig): Shift + F1 unless the project picks
//! another key, never nothing or a mouse button, met with either side's modifier, and its setting's file. Run with
//! `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const InputManager = @import("../../Inputs/Input.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const PlayKeyboard = @import("../../Inputs/PlayKeyboard.zig");

test "Shift + F1 takes the keyboard back, with either Shift, and F1 alone doesn't" {
    const keyboard = PlayKeyboard{};
    var input = InputManager.empty;
    try std.testing.expect(!keyboard.IsTakeBack(.F1, &input));
    input.SetKeyPressed(.RSHIFT);
    try std.testing.expect(keyboard.IsTakeBack(.F1, &input));
    try std.testing.expect(!keyboard.IsTakeBack(.F2, &input));
    input.SetKeyReleased(.RSHIFT);
    input.SetKeyPressed(.LSHIFT);
    //more held than the combo asks for still counts
    input.SetKeyPressed(.LCTRL);
    try std.testing.expect(keyboard.IsTakeBack(.F1, &input));
}

test "a project's own combo, nothing is the default again, and a mouse button can't be one" {
    var keyboard = PlayKeyboard{};
    const version = keyboard.mVersion;
    try keyboard.SetTakeBack(ControlInput.Of(.{ .Key = .F11 }, &.{.{ .Key = .LCTRL }}));
    try std.testing.expect(keyboard.mVersion != version);
    var input = InputManager.empty;
    input.SetKeyPressed(.LCTRL);
    try std.testing.expect(keyboard.IsTakeBack(.F11, &input));
    try std.testing.expect(!keyboard.IsTakeBack(.F1, &input));

    try std.testing.expectError(error.NotAKey, keyboard.SetTakeBack(ControlInput.Of(.{ .Mouse = .BUTTON_X1 }, &.{})));
    try std.testing.expectError(error.NotAKey, keyboard.SetTakeBack(ControlInput.Of(.{ .Key = .F11 }, &.{.{ .Mouse = .BUTTON_RIGHT }})));
    //kept as it was
    try std.testing.expect(keyboard.IsTakeBack(.F11, &input));

    try keyboard.SetTakeBack(.{});
    try std.testing.expect(ControlInput.Same(PlayKeyboard.DEFAULT_TAKE_BACK, keyboard.mTakeBack));
}

test "the combo is saved to its file and read back, and a file without it is a new project's" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    defer _ = engine_context._Internal.KeepHeap.deinit();

    var keyboard = PlayKeyboard{};
    try keyboard.SetTakeBack(ControlInput.Of(.{ .Key = .F11 }, &.{.{ .Key = .LCTRL }}));

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    try keyboard.SaveProjectSettings(engine_context, &write_stream);

    var loaded = PlayKeyboard{};
    var scanner = std.json.Scanner.initCompleteInput(engine_context.Scratch(), out.written());
    defer scanner.deinit();
    try loaded.LoadProjectSettings(engine_context, &scanner);
    try std.testing.expect(ControlInput.Same(keyboard.mTakeBack, loaded.mTakeBack));

    var scanner_empty = std.json.Scanner.initCompleteInput(engine_context.Scratch(), "{}");
    defer scanner_empty.deinit();
    try loaded.LoadProjectSettings(engine_context, &scanner_empty);
    try std.testing.expect(ControlInput.Same(PlayKeyboard.DEFAULT_TAKE_BACK, loaded.mTakeBack));
}
