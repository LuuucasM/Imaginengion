//! Every keyboard shortcut of the editor, in one table: the key, the modifiers held with it, and whether it works only
//! while stopped. EditorProgram.OnKeyboardPressedEvent finds a press here and runs its command; the menus show a
//! command's keys with Text, so what they say and what the keys do can't drift apart.
//!
//! A shortcut is the editor's alone: while playing the game never hears it (see .claude/notes/editor-controls-plan.md
//! for the scheme these keys follow)
const std = @import("std");
const InputEnums = @import("../Inputs/InputEnums.zig");
const ScanCodes = InputEnums.ScanCodes;
const InputManager = @import("../Inputs/Input.zig");

pub const Command = enum {
    PlayStop,
    TogglePause,
    /// the paused game a game step back, or forward (GameStepper)
    StepBack,
    StepForward,
    /// the shader heatmap: off, each count in turn, then off again
    NextHeatmap,
    /// the editor UI's next render writes its camera, shapes and BVH to a file (Renderer/BVHDump.zig)
    DumpBVH,
    ToggleShowColliders,
    ToggleShowCameraViews,
    ToggleShowGameScreen,
    ToggleProfiler,
    HandlesOff,
    HandlesMove,
    HandlesRotate,
    HandlesScale,
    /// take back the newest editor change, or make the next taken back one again (Undo/Histories.zig)
    Undo,
    Redo,
    Save,
    SaveAs,
    SaveProjectSettings,
    /// the selected object, as its hierarchy row's menu does
    Delete,
    Duplicate,
    Deselect,
    /// the selected object's name typed in its hierarchy row (EditorPanels/RowRename.zig)
    Rename,
    /// what can be made for the selected object, in a menu where the mouse is (EditorPanels/AddMenu.zig)
    AddMenu,
    /// the editor camera slid to show the selected object, or everything in the scenes being edited
    FrameSelected,
    FrameAll,
};

/// The modifiers held with a key. Left and right count the same
pub const Mods = struct {
    Ctrl: bool = false,
    Shift: bool = false,
    Alt: bool = false,

    /// The modifiers held now, also while a text input has the keyboard
    pub fn Held(input: *const InputManager) Mods {
        return .{
            .Ctrl = input.IsKeyPressedUnfiltered(.LCTRL) or input.IsKeyPressedUnfiltered(.RCTRL),
            .Shift = input.IsKeyPressedUnfiltered(.LSHIFT) or input.IsKeyPressedUnfiltered(.RSHIFT),
            .Alt = input.IsKeyPressedUnfiltered(.LALT) or input.IsKeyPressedUnfiltered(.RALT),
        };
    }
};

pub const When = enum {
    Always,
    /// only while the game is stopped: in Play the key is the game's
    Stopped,
};

pub const Over = enum {
    Anywhere,
    /// only with the mouse over the viewport or a hierarchy panel, where the selected object is being worked on
    Editing,
};

pub const Shortcut = struct {
    Key: ScanCodes,
    /// exactly these held, no more: Ctrl+S is Save and Ctrl+Shift+S Save As
    Mods: Mods = .{},
    When: When = .Always,
    Over: Over = .Anywhere,
    /// runs again and again while its key is held down, as fast as the OS repeats a key
    Repeats: bool = false,
};

/// What a press's command depends on besides its keys
pub const Place = struct {
    /// whether the game is stopped
    Stopped: bool,
    /// whether the mouse is over the viewport or a hierarchy panel
    OverEditing: bool,
    /// whether the editor camera is flying (right mouse held over its view): the stopped-only keys are its then,
    /// W A S D Q E flying it and Shift making it faster, so Shift+A doesn't open the Add menu
    Flying: bool = false,
};

/// Common things on the left side of the keyboard (5 T G B and leftward, Esc, Tab, Space, the modifiers, F1-F5), the
/// right hand being on the mouse; rare ones (the debug views) anywhere. Bare F4 is only ever something harmless: Alt
/// is the camera's key, and Alt+F4 closes the window
pub const SHORTCUTS = std.EnumArray(Command, Shortcut).init(.{
    .PlayStop = .{ .Key = .F5 },
    .TogglePause = .{ .Key = .F5, .Mods = .{ .Shift = true } },
    .StepBack = .{ .Key = .F3, .Repeats = true },
    .StepForward = .{ .Key = .F4, .Repeats = true },
    .NextHeatmap = .{ .Key = .F6 },
    .DumpBVH = .{ .Key = .F7 },
    .ToggleShowColliders = .{ .Key = .F9 },
    .ToggleShowCameraViews = .{ .Key = .F10 },
    .ToggleShowGameScreen = .{ .Key = .F11 },
    .ToggleProfiler = .{ .Key = .F12 },
    .HandlesOff = .{ .Key = .Q, .When = .Stopped },
    .HandlesMove = .{ .Key = .W, .When = .Stopped },
    .HandlesRotate = .{ .Key = .E, .When = .Stopped },
    .HandlesScale = .{ .Key = .R, .When = .Stopped },
    .Undo = .{ .Key = .Z, .Mods = .{ .Ctrl = true }, .When = .Stopped },
    .Redo = .{ .Key = .Z, .Mods = .{ .Ctrl = true, .Shift = true }, .When = .Stopped },
    .Save = .{ .Key = .S, .Mods = .{ .Ctrl = true } },
    .SaveAs = .{ .Key = .S, .Mods = .{ .Ctrl = true, .Shift = true } },
    .SaveProjectSettings = .{ .Key = .S, .Mods = .{ .Ctrl = true, .Alt = true } },
    //on the right, but where people look for it (Luke, 2026-12-17)
    .Delete = .{ .Key = .DELETE, .When = .Stopped, .Over = .Editing },
    .Duplicate = .{ .Key = .D, .Mods = .{ .Ctrl = true }, .When = .Stopped, .Over = .Editing },
    .Deselect = .{ .Key = .ESCAPE, .When = .Stopped, .Over = .Editing },
    .Rename = .{ .Key = .F2, .When = .Stopped, .Over = .Editing },
    .AddMenu = .{ .Key = .A, .Mods = .{ .Shift = true }, .When = .Stopped, .Over = .Editing },
    .FrameSelected = .{ .Key = .F, .When = .Stopped, .Over = .Editing },
    .FrameAll = .{ .Key = .F, .Mods = .{ .Shift = true }, .When = .Stopped, .Over = .Editing },
});

comptime {
    //two commands on the same keys would leave one of them unreachable. Every pair: more than the default quota
    @setEvalBranchQuota(10_000);
    const commands = std.enums.values(Command);
    for (commands, 0..) |a, i| {
        for (commands[i + 1 ..]) |b| {
            const sa = SHORTCUTS.get(a);
            const sb = SHORTCUTS.get(b);
            if (sa.Key == sb.Key and std.meta.eql(sa.Mods, sb.Mods)) {
                @compileError("EditorShortcuts: " ++ @tagName(a) ++ " and " ++ @tagName(b) ++ " have the same keys");
            }
        }
    }
}

/// The command `key` pressed with `mods` runs at `place`, null if none
pub fn Find(key: ScanCodes, mods: Mods, place: Place) ?Command {
    for (std.enums.values(Command)) |command| {
        const shortcut = SHORTCUTS.get(command);
        if (shortcut.Key != key or !std.meta.eql(shortcut.Mods, mods)) continue;
        if (shortcut.When == .Stopped and (!place.Stopped or place.Flying)) continue;
        if (shortcut.Over == .Editing and !place.OverEditing) continue;
        return command;
    }
    return null;
}

/// A command's keys as a menu shows them, e.g. "Ctrl+Shift+S". Inline so the text is known at compile time, for a
/// title to be put together from it
pub inline fn Text(comptime command: Command) []const u8 {
    const shortcut = comptime SHORTCUTS.get(command);
    return comptime (if (shortcut.Mods.Ctrl) "Ctrl+" else "") ++
        (if (shortcut.Mods.Shift) "Shift+" else "") ++
        (if (shortcut.Mods.Alt) "Alt+" else "") ++
        KeyName(shortcut.Key);
}

/// A key's name as the menus show it
fn KeyName(comptime key: ScanCodes) []const u8 {
    return switch (key) {
        .DELETE => "Del",
        .ESCAPE => "Esc",
        else => @tagName(key),
    };
}
