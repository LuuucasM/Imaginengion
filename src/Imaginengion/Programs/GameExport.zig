//! Project > Export Game: runs the project's own `zig build game` (the build.zig the editor writes into the project's
//! folder, see Project.WriteBuildFiles) in the project's folder, which packages the game into <project>/zig-out/<name>/.
//! A game takes a minute or so to build, so the editor doesn't wait for it: Start starts it and Poll looks once a loop
//! whether it has finished. The build reads the project's files as they are saved, so edits not saved yet aren't in it.
//! What zig prints goes to the editor's own terminal, as a script's build does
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
/// The folder the game goes in, <project>/zig-out/<name>/, for saying so once it is done
mOutPath: std.ArrayList(u8) = .empty,

/// Leaves a build that is still running to finish on its own: stopping it would leave half a game in mOutPath
pub fn Deinit(self: *GameExport, keep_allocator: std.mem.Allocator) void {
    if (self.mChild != null) std.log.info("the game export keeps going after the editor closes, into {s}", .{self.mOutPath.items});
    self.mOutPath.deinit(keep_allocator);
}

pub fn IsRunning(self: GameExport) bool {
    return self.mChild != null;
}

/// Starts `zig build game` in `project`'s folder. Only one at a time
pub fn Start(self: *GameExport, engine_context: *EngineContext, project: *const Project) !void {
    const zone = Tracy.ZoneInit("GameExport::Start", @src());
    defer zone.Deinit();
    std.debug.assert(!self.IsRunning());
    std.debug.assert(project.IsOpen());

    //the game's folder is named after the project file (build_script.zig ProjectBuild)
    const file_name = project.mFileName.items;
    const game_name = file_name[0 .. file_name.len - std.fs.path.extension(file_name).len];
    self.mOutPath.clearRetainingCapacity();
    try self.mOutPath.print(engine_context.ProgramKeep(), "{s}{c}zig-out{c}{s}", .{ project.GetPath(), std.fs.path.sep, std.fs.path.sep, game_name });

    //the editor's own environment, which has zig's (the engine's Io has none of its own to pass on)
    const environ_map = try engine_context.mEnviron.createMap(engine_context.Scratch());
    self.mChild = try std.process.spawn(engine_context.Io(), .{
        .argv = &.{ "zig", "build", "game" },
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
