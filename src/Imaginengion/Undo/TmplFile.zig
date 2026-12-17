//! The file a Make Template step wrote (.claude/notes/undo-plan.md, step 6). Undoing the step brings the object back
//! (its rows, Apply) and parks the template file in a hidden undo folder (`.undo`, beside the root the file is in: the
//! project's, or the engine's assets), so the template is gone but not lost; redoing moves it back. A file that was
//! already there under that name, which Make Template writes over, is parked when the step is made instead, and comes
//! back when it is undone.
//! The template is only parked if it is unchanged since Make Template wrote it (its size and modified time): one that
//! was edited since is left where it is, with a log line, and the object still comes back.
//! A parked file is deleted for real when its step leaves the history (Drop): the template if the step is undone then,
//! the file written over if it is done.
//! What pointed at the template (a template variable, a template nested in another) finds no file while it is parked,
//! the way it would for one deleted, and finds it again once it is back.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");

const TmplFile = @This();

/// The folder parked files wait in, inside the root (project or engine assets) the template is in. Its dot keeps it out
/// of the Content Browser and the game's files
pub const UNDO_FOLDER = ".undo";

/// Where the template is, as the step stands
pub const State = enum {
    /// at mPath: the step is done
    Live,
    /// in the undo folder at mParkedTmpl: the step is undone
    Parked,
    /// at mPath though the step is undone: it was changed after Make Template wrote it, so undo left it there
    Left,
};

/// Where the template is written (absolute). Owned, like the other paths, by the history's Keep
mPath: []const u8,
/// Where it waits while the step is undone
mParkedTmpl: []const u8,
/// Where the file that was at mPath before Make Template waits while the step is done, null if there was none
mParkedOld: ?[]const u8,
/// The template file as Make Template left it: undo only parks it while it is still this size and was last changed then
mSize: u64 = 0,
mModified: std.Io.Timestamp = .zero,
mState: State = .Live,

/// Before Make Template writes `abs_path`: picks where its files would be parked in `undo_dir` (made if it isn't
/// there), and parks the file already at `abs_path`, if there is one. Paths are made with `keep_allocator`
pub fn Prepare(engine_context: *EngineContext, keep_allocator: std.mem.Allocator, abs_path: []const u8, undo_dir: []const u8) !TmplFile {
    const io = engine_context.Io();
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, undo_dir);

    const io_source = std.Random.IoSource{ .io = io };
    const stamp = io_source.interface().int(u64);
    const name = std.fs.path.basename(abs_path);
    const path = try keep_allocator.dupe(u8, abs_path);
    errdefer keep_allocator.free(path);
    const parked_tmpl = try std.fmt.allocPrint(keep_allocator, "{s}/{x}-tmpl-{s}", .{ undo_dir, stamp, name });
    errdefer keep_allocator.free(parked_tmpl);

    var parked_old: ?[]const u8 = null;
    if (Exists(engine_context, abs_path)) {
        const old = try std.fmt.allocPrint(keep_allocator, "{s}/{x}-old-{s}", .{ undo_dir, stamp, name });
        errdefer keep_allocator.free(old);
        try cwd.rename(abs_path, cwd, old, io);
        parked_old = old;
    }
    return .{ .mPath = path, .mParkedTmpl = parked_tmpl, .mParkedOld = parked_old };
}

/// After Make Template wrote the file: what it is like now, which undo checks it is still like
pub fn Wrote(self: *TmplFile, engine_context: *EngineContext) !void {
    const stat = try std.Io.Dir.cwd().statFile(engine_context.Io(), self.mPath, .{});
    self.mSize = stat.size;
    self.mModified = stat.mtime;
}

/// When Make Template failed, so there is no step: the file written over goes back, if nothing took its place
pub fn Abandon(self: *TmplFile, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) void {
    if (self.mParkedOld) |old| {
        if (Exists(engine_context, self.mPath)) {
            std.log.warn("Make Template failed, and {s} is in the way of the file it was written over, which is at {s}", .{ self.mPath, old });
            self.mParkedOld = null;
        } else _ = Move(engine_context, old, self.mPath);
    }
    self.Free(keep_allocator);
}

/// The step undone: the template parked, unless it changed since it was written, and the file written over put back
pub fn Undo(self: *TmplFile, engine_context: *EngineContext) void {
    if (self.mState != .Live) return;
    if (!self.IsAsWritten(engine_context)) {
        std.log.warn("{s} was changed after Make Template made it, so undo leaves it there", .{self.mPath});
        self.mState = .Left;
        return;
    }
    if (!Move(engine_context, self.mPath, self.mParkedTmpl)) return;
    self.mState = .Parked;
    if (self.mParkedOld) |old| _ = Move(engine_context, old, self.mPath);
}

/// The step made again: the template back where it was, the file written over parked again
pub fn Redo(self: *TmplFile, engine_context: *EngineContext) void {
    switch (self.mState) {
        .Live => {},
        .Left => self.mState = .Live,
        .Parked => {
            if (self.mParkedOld) |old| {
                if (Exists(engine_context, self.mPath) and !Move(engine_context, self.mPath, old)) return;
            }
            if (Exists(engine_context, self.mPath)) {
                std.log.warn("Redo can't put the template back: {s} is there again", .{self.mPath});
                return;
            }
            if (Move(engine_context, self.mParkedTmpl, self.mPath)) self.mState = .Live;
        },
    }
}

/// The step leaves the history: whatever of it is parked is deleted for real, and the paths freed
pub fn Drop(self: *TmplFile, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) void {
    const parked = switch (self.mState) {
        .Parked => self.mParkedTmpl,
        .Live, .Left => self.mParkedOld,
    };
    if (parked) |path| {
        std.Io.Dir.cwd().deleteFile(engine_context.Io(), path) catch |err| {
            std.log.err("An undo step's parked file {s} could not be deleted: {s}", .{ path, @errorName(err) });
        };
    }
    self.Free(keep_allocator);
}

fn Free(self: *TmplFile, keep_allocator: std.mem.Allocator) void {
    keep_allocator.free(self.mPath);
    keep_allocator.free(self.mParkedTmpl);
    if (self.mParkedOld) |old| keep_allocator.free(old);
}

fn IsAsWritten(self: *const TmplFile, engine_context: *EngineContext) bool {
    const stat = std.Io.Dir.cwd().statFile(engine_context.Io(), self.mPath, .{}) catch return false;
    return stat.size == self.mSize and stat.mtime.nanoseconds == self.mModified.nanoseconds;
}

fn Exists(engine_context: *EngineContext, path: []const u8) bool {
    std.Io.Dir.cwd().access(engine_context.Io(), path, .{}) catch return false;
    return true;
}

// moves a file, logging why it couldn't be. True when it was moved
fn Move(engine_context: *EngineContext, from: []const u8, to: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    cwd.rename(from, cwd, to, engine_context.Io()) catch |err| {
        std.log.err("Undo couldn't move {s} to {s}: {s}", .{ from, to, @errorName(err) });
        return false;
    };
    return true;
}
