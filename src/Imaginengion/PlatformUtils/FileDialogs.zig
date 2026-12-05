//! The system's open file, save file and pick folder dialogs, for scripts as well as the engine:
//!     const path = try engine_context.mFileDialogs.OpenFile(engine_context.Scratch(), ".png");
//!     if (path.len == 0) return .Continue; //cancelled
//! The dialogs are nativefiledialog's, a C library a script DLL can't link (it compiles its own copy of the engine code
//! it calls), so they are function pointers the exe fills in (EngineContext.Init, with PlatformUtils'): a script's copy
//! of this file runs the exe's dialogs. Each blocks until it is closed, and gives an empty path when it is cancelled.
//! `filter` is one file extension with its dot, e.g. ".png"
const std = @import("std");

const FileDialogs = @This();

pub const OpenFileFn = *const fn (allocator: std.mem.Allocator, filter: [*c]const u8) std.mem.Allocator.Error![]const u8;
pub const SaveFileFn = *const fn (allocator: std.mem.Allocator, filter: [*c]const u8, default_folder: ?[]const u8) std.mem.Allocator.Error![]const u8;
pub const OpenFolderFn = *const fn (allocator: std.mem.Allocator, default_folder: ?[]const u8) std.mem.Allocator.Error![]const u8;

/// Until the exe fills them in, each logs that there are no dialogs and gives the empty path of a cancelled one
mOpenFile: OpenFileFn = NoOpenFile,
mSaveFile: SaveFileFn = NoSaveFile,
mOpenFolder: OpenFolderFn = NoOpenFolder,

/// The file picked to open, in `allocator`. Empty when cancelled
pub fn OpenFile(self: *const FileDialogs, allocator: std.mem.Allocator, filter: [*c]const u8) std.mem.Allocator.Error![]const u8 {
    return self.mOpenFile(allocator, filter);
}

/// Where to save, in `allocator`, ending in `filter`'s extension ("" for none: the name as typed, e.g. a new folder's).
/// `default_folder` is where the dialog opens, null for the system's choice. Empty when cancelled
pub fn SaveFile(self: *const FileDialogs, allocator: std.mem.Allocator, filter: [*c]const u8, default_folder: ?[]const u8) std.mem.Allocator.Error![]const u8 {
    return self.mSaveFile(allocator, filter, default_folder);
}

/// The folder picked, in `allocator`. `default_folder` is where the dialog opens, null for the system's choice. Empty
/// when cancelled
pub fn OpenFolder(self: *const FileDialogs, allocator: std.mem.Allocator, default_folder: ?[]const u8) std.mem.Allocator.Error![]const u8 {
    return self.mOpenFolder(allocator, default_folder);
}

fn NoOpenFile(_: std.mem.Allocator, _: [*c]const u8) std.mem.Allocator.Error![]const u8 {
    std.log.err("No file dialogs: the engine's exe hasn't set them up", .{});
    return &.{};
}

fn NoSaveFile(_: std.mem.Allocator, _: [*c]const u8, _: ?[]const u8) std.mem.Allocator.Error![]const u8 {
    std.log.err("No file dialogs: the engine's exe hasn't set them up", .{});
    return &.{};
}

fn NoOpenFolder(_: std.mem.Allocator, _: ?[]const u8) std.mem.Allocator.Error![]const u8 {
    std.log.err("No file dialogs: the engine's exe hasn't set them up", .{});
    return &.{};
}
