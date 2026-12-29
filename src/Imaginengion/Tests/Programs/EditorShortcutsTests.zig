//! The editor's shortcut table (Programs/EditorShortcuts.zig): a press finds its command only with exactly its
//! modifiers, stopped-only keys are the game's in Play, and the text the menus show. Run with `zig build test-engine`.
const std = @import("std");
const EditorShortcuts = @import("../../Programs/EditorShortcuts.zig");
const Find = EditorShortcuts.Find;

/// Stopped with the mouse elsewhere than the viewport and the hierarchy panels, playing, and stopped with the mouse
/// over one of them
const STOPPED = EditorShortcuts.Place{ .Stopped = true, .OverEditing = false };
const PLAYING = EditorShortcuts.Place{ .Stopped = false, .OverEditing = true };
const EDITING = EditorShortcuts.Place{ .Stopped = true, .OverEditing = true };

test "a press finds its command only with exactly its modifiers" {
    try std.testing.expectEqual(EditorShortcuts.Command.Save, Find(.S, .{ .Ctrl = true }, STOPPED).?);
    try std.testing.expectEqual(EditorShortcuts.Command.SaveAs, Find(.S, .{ .Ctrl = true, .Shift = true }, STOPPED).?);
    //S alone is no shortcut, and nor is a modifier too many
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.S, .{}, STOPPED));
    try std.testing.expectEqual(EditorShortcuts.Command.SaveProjectSettings, Find(.S, .{ .Ctrl = true, .Alt = true }, STOPPED).?);
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.S, .{ .Ctrl = true, .Shift = true, .Alt = true }, STOPPED));
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.W, .{ .Ctrl = true }, STOPPED));
    try std.testing.expectEqual(EditorShortcuts.Command.TogglePause, Find(.F5, .{ .Shift = true }, PLAYING).?);
}

test "the handle keys are the editor's while stopped and the game's in Play, F-keys are the editor's in both" {
    try std.testing.expectEqual(EditorShortcuts.Command.HandlesMove, Find(.W, .{}, STOPPED).?);
    try std.testing.expectEqual(EditorShortcuts.Command.HandlesRotate, Find(.E, .{}, STOPPED).?);
    try std.testing.expectEqual(EditorShortcuts.Command.HandlesScale, Find(.R, .{}, STOPPED).?);
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.W, .{}, PLAYING));
    try std.testing.expectEqual(EditorShortcuts.Command.PlayStop, Find(.F5, .{}, STOPPED).?);
    try std.testing.expectEqual(EditorShortcuts.Command.PlayStop, Find(.F5, .{}, PLAYING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.ToggleShowColliders, Find(.F9, .{}, PLAYING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.StepBack, Find(.F3, .{}, PLAYING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.StepForward, Find(.F4, .{}, PLAYING).?);
    //Alt+F4 closes the window
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.F4, .{ .Alt = true }, PLAYING));
}

test "a command's keys as the menus show them" {
    try std.testing.expectEqualStrings("Ctrl+S", EditorShortcuts.Text(.Save));
    try std.testing.expectEqualStrings("Ctrl+Shift+S", EditorShortcuts.Text(.SaveAs));
    try std.testing.expectEqualStrings("Ctrl+Alt+S", EditorShortcuts.Text(.SaveProjectSettings));
    try std.testing.expectEqualStrings("F5", EditorShortcuts.Text(.PlayStop));
    try std.testing.expectEqualStrings("Shift+F5", EditorShortcuts.Text(.TogglePause));
}

test "F frames the selection and Shift+F everything, over the viewport or hierarchy while stopped" {
    try std.testing.expectEqual(EditorShortcuts.Command.FrameSelected, Find(.F, .{}, EDITING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.FrameAll, Find(.F, .{ .Shift = true }, EDITING).?);
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.F, .{}, STOPPED));
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.F, .{}, PLAYING));
}

test "while the editor camera flies the stopped-only keys are its, the rest still the editor's" {
    const flying = EditorShortcuts.Place{ .Stopped = true, .OverEditing = true, .Flying = true };
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.W, .{}, flying));
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.E, .{}, flying));
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.A, .{ .Shift = true }, flying));
    try std.testing.expectEqual(EditorShortcuts.Command.Save, Find(.S, .{ .Ctrl = true }, flying).?);
    try std.testing.expectEqual(EditorShortcuts.Command.PlayStop, Find(.F5, .{}, flying).?);
}

test "the editing keys need the mouse over the viewport or a hierarchy panel, while stopped" {
    try std.testing.expectEqual(EditorShortcuts.Command.Delete, Find(.DELETE, .{}, EDITING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.Duplicate, Find(.D, .{ .Ctrl = true }, EDITING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.Deselect, Find(.ESCAPE, .{}, EDITING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.Rename, Find(.F2, .{}, EDITING).?);
    try std.testing.expectEqual(EditorShortcuts.Command.AddMenu, Find(.A, .{ .Shift = true }, EDITING).?);
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.A, .{}, EDITING));
    //elsewhere, or in Play, where Escape is the game's
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.DELETE, .{}, STOPPED));
    try std.testing.expectEqual(@as(?EditorShortcuts.Command, null), Find(.ESCAPE, .{}, PLAYING));
    try std.testing.expectEqualStrings("Del", EditorShortcuts.Text(.Delete));
    try std.testing.expectEqualStrings("Ctrl+D", EditorShortcuts.Text(.Duplicate));
}