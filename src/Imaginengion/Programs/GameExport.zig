//! Project > Export Game...: runs the project's own `zig build game` (the build.zig the editor writes into the project's
//! folder, see Project.WriteBuildFiles) in the project's folder, with --prefix set to a folder picked for it, which
//! packages the game into <folder>/<name>/. A game takes a minute or so to build, so the editor doesn't wait for it: Start
//! starts it and Poll looks once a loop whether it has finished. The build reads the project's files as they are saved, so
//! edits not saved yet aren't in it. What zig prints goes to the editor's own terminal, as a script's build does
const std = @import("std");
const builtin = @import("builtin");
const EngineContext = @import("../Core/EngineContext.zig");
const Project = @import("../Core/Project.zig");
const Tracy = @import("../Core/Tracy.zig");

const GameExport = @This();

/// How a build that has finished went. Saying so is the caller's
pub const Outcome = union(enum) {
    /// the game is in mOutPath
    Exported,
    /// zig build game's exit code, zig having printed why to the terminal. Null when it didn't exit by itself or how it
    /// ended couldn't be read, which is logged as a warning
    Failed: ?u32,
};

/// The build while it runs
mChild: ?std.process.Child = null,
/// The folder the game goes in, <folder>/<name>/, for saying so once it is done
mOutPath: std.ArrayList(u8) = .empty,
/// The folder picked for the last export, which the next one's dialog opens in. Empty before the first
mFolder: std.ArrayList(u8) = .empty,

/// Leaves a build that is still running to finish on its own: stopping it would leave half a game in mOutPath
pub fn Deinit(self: *GameExport, keep_allocator: std.mem.Allocator) void {
    if (self.mChild != null) std.log.info("the game export keeps going after the editor closes, into {s}", .{self.mOutPath.items});
    self.mOutPath.deinit(keep_allocator);
    self.mFolder.deinit(keep_allocator);
}

pub fn IsRunning(self: GameExport) bool {
    return self.mChild != null;
}

/// The game's name, which its folder is named after: the project file's name without its extension (build_script.zig
/// ProjectBuild)
fn GameName(project: *const Project) []const u8 {
    const file_name = project.mFileName.items;
    return file_name[0 .. file_name.len - std.fs.path.extension(file_name).len];
}

/// Why the game can't be exported into `folder`, made with `allocator`, or null when it can. The game goes in
/// <folder>/<name>/, and the build deletes everything in there that isn't part of the game, so that has to be a folder
/// nothing else lives in: not the project's folder or one holding it, not inside the project's folder unless in its
/// zig-out, and if it is there already, empty or an earlier export
pub fn CheckFolder(allocator: std.mem.Allocator, io: std.Io, project: *const Project, folder: []const u8) !?[]const u8 {
    const zone = Tracy.ZoneInit("GameExport::CheckFolder", @src());
    defer zone.Deinit();
    const game_path = try std.fs.path.resolveAlloc(allocator, &.{ folder, GameName(project) });
    const project_path = try std.fs.path.resolveAlloc(allocator, &.{project.GetPath()});
    const zig_out_path = try std.fs.path.resolveAlloc(allocator, &.{ project_path, "zig-out" });

    if (IsInside(project_path, game_path)) {
        return try std.fmt.allocPrint(allocator, "the game would go in {s}, which holds the project", .{game_path});
    }
    if (IsInside(game_path, project_path) and !IsInside(game_path, zig_out_path)) {
        return try std.fmt.allocPrint(allocator, "the game would go in {s}, inside the project (its zig-out folder is fine)", .{game_path});
    }

    var dir = std.Io.Dir.openDirAbsolute(io, game_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer dir.close(io);
    var iter = dir.iterate();
    if (try iter.next(io) == null) return null;
    dir.access(io, "ImaginGame.exe", .{}) catch |err| switch (err) {
        error.FileNotFound => return try std.fmt.allocPrint(allocator, "{s} already has files in it that aren't an exported game", .{game_path}),
        else => return err,
    };
    return null;
}

/// Whether `path` is `folder` or inside it, both resolved (std.fs.path.resolveAlloc), ignoring case as Windows does
fn IsInside(path: []const u8, folder: []const u8) bool {
    if (path.len < folder.len or !std.ascii.eqlIgnoreCase(path[0..folder.len], folder)) return false;
    //C:\ is the one resolved folder that ends in its separator
    return path.len == folder.len or std.fs.path.isSep(path[folder.len]) or std.fs.path.isSep(folder[folder.len - 1]);
}

/// Starts `zig build game` in `project`'s folder, putting the game in <folder>/<name>/, a folder CheckFolder said yes to.
/// Only one at a time
pub fn Start(self: *GameExport, engine_context: *EngineContext, project: *const Project, folder: []const u8) !void {
    const zone = Tracy.ZoneInit("GameExport::Start", @src());
    defer zone.Deinit();
    std.debug.assert(!self.IsRunning());
    std.debug.assert(project.IsOpen());

    const keep_allocator = engine_context.ProgramKeep();
    self.mOutPath.clearRetainingCapacity();
    try std.fs.path.resolveAppend(keep_allocator, &self.mOutPath, &.{ folder, GameName(project) });
    if (folder.ptr != self.mFolder.items.ptr) {
        self.mFolder.clearRetainingCapacity();
        try self.mFolder.appendSlice(keep_allocator, folder);
    }

    //the editor's own environment, which has zig's (the engine's Io has none of its own to pass on)
    const environ_map = try engine_context.mEnviron.createMap(engine_context.Scratch());
    self.mChild = try std.process.spawn(engine_context.Io(), .{
        .argv = &.{ "zig", "build", "game", "--prefix", folder },
        .cwd = .{ .path = project.GetPath() },
        .environ_map = &environ_map,
        .stdin = .ignore,
        .stdout = .inherit,
        .stderr = .inherit,
    });
}

/// Once a loop: how the build went if it has finished since the last look, null while it runs or when there is none
pub fn Poll(self: *GameExport, engine_context: *EngineContext) ?Outcome {
    const zone = Tracy.ZoneInit("GameExport::Poll", @src());
    defer zone.Deinit();
    const child = if (self.mChild) |*child| child else return null;
    if (!HasExited(child.*)) return null;

    //it has exited, so this doesn't wait, only reads how and closes it
    const term = child.wait(engine_context.Io());
    self.mChild = null;
    const result = term catch |err| {
        std.log.warn("couldn't read how zig build game ended: {s}", .{@errorName(err)});
        return .{ .Failed = null };
    };
    switch (result) {
        .exited => |code| return if (code == 0) .Exported else .{ .Failed = code },
        else => {
            std.log.warn("zig build game didn't exit by itself, it was ended by {s}", .{@tagName(result)});
            return .{ .Failed = null };
        },
    }
}

/// Whether `child` has exited, without waiting for it
fn HasExited(child: std.process.Child) bool {
    switch (builtin.os.tag) {
        .windows => return WaitForSingleObject(child.id.?, 0) != WAIT_TIMEOUT,
        else => @compileError("GameExport only knows how to look at a running build without waiting for it on Windows"),
    }
}

const WAIT_TIMEOUT: std.os.windows.DWORD = 0x102;

extern "kernel32" fn WaitForSingleObject(
    hHandle: std.os.windows.HANDLE,
    dwMilliseconds: std.os.windows.DWORD,
) callconv(.winapi) std.os.windows.DWORD;
