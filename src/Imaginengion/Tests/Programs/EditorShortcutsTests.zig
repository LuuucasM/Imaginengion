//! The editor's shortcut table (Programs/EditorShortcuts.zig): a press finds its command only with exactly its
//! modifiers, stopped-only keys are the game's in Play, and the text the menus show. Run with `zig build test-engine`.
const std = @import("std");
const EditorShortcuts = @import("../../Programs/EditorShortcuts.zig");
const Find = EditorShortcuts.Find;

test "a press finds its command only with exactly its modifiers" {
    try std.testing.expectEqual(EditorShortcuts.Command.Save, Find(.S, .{ .Ctrl = true }, true).?);
    try std.testing.expectEqual(EditorShortcuts.Command.SaveAs, Find(.S, .{ .Ctrl = true, .Shift = true }, true).?);
    //S alone is no shortcut, and nor is a modifier too many
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.S, .{}, true));
    try std.testing.expectEqual(EditorShortcuts.Command.SaveProjectSettings, Find(.S, .{ .Ctrl = true, .Alt = true }, true).?);
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.S, .{ .Ctrl = true, .Shift = true, .Alt = true }, true));
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.W, .{ .Ctrl = true }, true));
    try std.testing.expectEqual(EditorShortcuts.Command.TogglePause, Find(.F5, .{ .Shift = true }, false).?);
}

test "the handle keys are the editor's while stopped and the game's in Play, F-keys are the editor's in both" {
    try std.testing.expectEqual(EditorShortcuts.Command.HandlesMove, Find(.W, .{}, true).?);
    try std.testing.expectEqual(EditorShortcuts.Command.HandlesRotate, Find(.E, .{}, true).?);
    try std.testing.expectEqual(EditorShortcuts.Command.HandlesScale, Find(.R, .{}, true).?);
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.W, .{}, false));
    try std.testing.expectEqual(EditorShortcuts.Command.PlayStop, Find(.F5, .{}, true).?);
    try std.testing.expectEqual(EditorShortcuts.Command.PlayStop, Find(.F5, .{}, false).?);
    try std.testing.expectEqual(EditorShortcuts.Command.ToggleShowColliders, Find(.F9, .{}, false).?);
}

test "a command's keys as the menus show them" {
    try std.testing.expectEqualStrings("Ctrl+S", EditorShortcuts.Text(.Save));
    try std.testing.expectEqualStrings("Ctrl+Shift+S", EditorShortcuts.Text(.SaveAs));
    try std.testing.expectEqualStrings("Ctrl+Alt+S", EditorShortcuts.Text(.SaveProjectSettings));
    try std.testing.expectEqualStrings("F5", EditorShortcuts.Text(.PlayStop));
    try std.testing.expectEqualStrings("Shift+F5", EditorShortcuts.Text(.TogglePause));
}
