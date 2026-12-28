//! Building and loading a script's DLL on Windows, for ScriptAsset. A build goes to zig-out/bin/<DllName>.dll, and what is
//! loaded is a numbered copy of it (<DllName>.<generation>.dll): Windows won't let a loaded DLL be written over, and
//! the old build has to stay loaded while the next one is built, to keep running if that one doesn't
const std = @import("std");
const builtin = @import("builtin");
const WindowsScriptAsset = @This();

const ScriptAsset = @import("../ScriptAsset.zig");
const EngineContext = @import("../../../Core/EngineContext.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const LoadJob = @import("../../../ECSManagers/LoadJob.zig");
const ScriptABI = @import("../../../Scripts/ScriptABI.zig");

mLib: ?std.os.windows.HMODULE = null,
/// the copy that is loaded, deleted once it is unloaded
mLoadedPath: std.ArrayList(u8) = .empty,

/// What the DLL of the file at abs_path is called, built as `kind`: the file's name, then which file of that name it is
/// (a hash of its whole path), as two folders can each have a Button.zig and be built at once, then `data` for a data
/// file, so one file can be both
fn DllName(allocator: std.mem.Allocator, abs_path: []const u8, kind: ScriptAsset.Kind) ![]const u8 {
    const hash: u32 = @truncate(std.hash.Fnv1a_64.hash(abs_path));
    return std.fmt.allocPrint(allocator, "{s}.{x:0>8}{s}", .{ std.fs.path.basename(abs_path), hash, switch (kind) {
        .Script => "",
        .Data => ".data",
    } });
}

/// Builds the load's file as `kind` into zig-out/bin/<DllName>.dll with the engine's own build (zig build script). Runs on
/// any thread: it only uses `load`. What the compiler has to say is logged all at once, as several can be going
pub fn Build(load: *const LoadJob.Context, kind: ScriptAsset.Kind) !void {
    const zone = Tracy.ZoneInit("WindowsScriptAsset::Build", @src());
    defer zone.Deinit();
    zone.Text(load.RelPath);

    const said = try RunBuild(load, kind) orelse return;
    //Zig sometimes can't open a file of its own standard library while other builds run, and can the next time
    if (std.mem.indexOf(u8, said, "unable to load") != null and std.mem.indexOf(u8, said, ": Unexpected") != null) {
        std.log.warn("Compiling {s} again: Zig couldn't read one of its own files", .{load.RelPath});
        if (try RunBuild(load, kind)) |said_again| return Failed(load, said_again);
        return;
    }
    return Failed(load, said);
}

fn Failed(load: *const LoadJob.Context, said: []const u8) error{AssetInitFailed} {
    std.log.err("{s} doesn't compile:\n{s}", .{ load.RelPath, said });
    return error.AssetInitFailed;
}

/// Null if it built, or what the compiler said if it didn't
fn RunBuild(load: *const LoadJob.Context, kind: ScriptAsset.Kind) !?[]const u8 {
    const arena = load.Arena;
    const environ_map = try load.Environ.createMap(arena);

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        "zig",
        "build",
        "script",
        try std.fmt.allocPrint(arena, "-Dscript_path={s}", .{load.AbsPath}),
        try std.fmt.allocPrint(arena, "-Dscript_name={s}", .{try DllName(arena, load.AbsPath, kind)}),
        //the same mode as the engine: a script shares the engine's structs (EngineContext and the rest), whose
        //layout can differ between modes, so a script built in another one reads their fields from the wrong place
        "-Doptimize=" ++ @tagName(builtin.mode),
    });
    if (kind == .Data) try argv.append(arena, "-Dscript_kind=data");
    //a project's script can import the project's files by their names (see build_script.zig)
    if (load.ProjectPath) |project_path| {
        if (std.mem.startsWith(u8, load.AbsPath, project_path)) try argv.append(arena, try std.fmt.allocPrint(arena, "-Dproject_path={s}", .{project_path}));
    }

    var child = try std.process.spawn(load.Io, .{
        .argv = argv.items,
        .environ_map = &environ_map,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .pipe,
    });
    //told to stop (the engine is closing), so the compiler is too. Nothing once it has ended by itself
    defer child.kill(load.Io);
    var stderr = child.stderr.?.reader(load.Io, &.{});
    const said = stderr.interface.allocRemaining(arena, .unlimited) catch |err| switch (err) {
        error.ReadFailed => return stderr.err orelse error.ReadFailed,
        else => return err,
    };
    const result = try child.wait(load.Io);
    if (result == .exited and result.exited == 0) {
        std.log.info("{s} compiled", .{load.RelPath});
        return null;
    }
    return said;
}

/// Loads the last build as `kind` of the file at abs_path, as copy number `generation`, and hands back what it exports
pub fn Open(self: *WindowsScriptAsset, engine_context: *EngineContext, abs_path: []const u8, _: []const u8, generation: u32, kind: ScriptAsset.Kind) !*const ScriptABI.ScriptInfo {
    const scratch_allocator = engine_context.Scratch();
    const name = try DllName(scratch_allocator, abs_path, kind);
    const built_path = try std.fmt.allocPrint(scratch_allocator, "zig-out/bin/{s}.dll", .{name});

    const load_path = try std.fmt.allocPrint(scratch_allocator, "zig-out/bin/{s}.{d}.dll", .{ name, generation });
    const built_w = try std.unicode.utf8ToUtf16LeAllocZ(scratch_allocator, built_path);
    const copy_w = try std.unicode.utf8ToUtf16LeAllocZ(scratch_allocator, load_path);
    if (!CopyFileW(built_w.ptr, copy_w.ptr, .FALSE).toBool()) {
        std.log.err("Failed to copy {s} to {s} to load it", .{ built_path, load_path });
        return error.AssetInitFailed;
    }
    try self.mLoadedPath.appendSlice(engine_context.mAssetManager.KeepFor(ScriptAsset), load_path);
    errdefer self.Close(engine_context);

    const load_path_w = try std.unicode.utf8ToUtf16LeAllocZ(scratch_allocator, load_path);
    self.mLib = LoadLibraryExW(load_path_w.ptr, null, 0) orelse {
        std.log.err("Failed to load DLL: {s}", .{load_path});
        return error.AssetInitFailed;
    };

    const get_info: ScriptABI.GetInfoFn = @ptrCast(@alignCast(GetProcAddress(self.mLib.?, ScriptABI.INFO_SYMBOL) orelse {
        std.log.err("{s} exports no {s}: it wasn't built by zig build script", .{ load_path, ScriptABI.INFO_SYMBOL });
        return error.AssetInitFailed;
    }));
    return get_info();
}

/// Unloads what Open loaded, and deletes the copy
pub fn Close(self: *WindowsScriptAsset, engine_context: *EngineContext) void {
    if (self.mLib) |lib| _ = FreeLibrary(lib);
    self.mLib = null;
    if (self.mLoadedPath.items.len != 0) {
        //best effort: a copy left behind is written over by the next one with its number
        if (std.unicode.utf8ToUtf16LeAllocZ(engine_context.Scratch(), self.mLoadedPath.items)) |path_w| {
            _ = DeleteFileW(path_w.ptr);
        } else |_| {}
    }
    self.mLoadedPath.deinit(engine_context.mAssetManager.KeepFor(ScriptAsset));
    self.mLoadedPath = .empty;
}

extern "kernel32" fn LoadLibraryExW(
    lpLibFileName: std.os.windows.LPCWSTR,
    hFile: ?std.os.windows.HANDLE,
    dwFlags: std.os.windows.DWORD,
) callconv(.winapi) ?std.os.windows.HMODULE;

extern "kernel32" fn GetProcAddress(
    hModule: std.os.windows.HMODULE,
    lpProcName: std.os.windows.LPCSTR,
) callconv(.winapi) ?std.os.windows.FARPROC;

extern "kernel32" fn FreeLibrary(
    hModule: std.os.windows.HMODULE,
) callconv(.winapi) std.os.windows.BOOL;

extern "kernel32" fn CopyFileW(
    lpExistingFileName: std.os.windows.LPCWSTR,
    lpNewFileName: std.os.windows.LPCWSTR,
    bFailIfExists: std.os.windows.BOOL,
) callconv(.winapi) std.os.windows.BOOL;

extern "kernel32" fn DeleteFileW(
    lpFileName: std.os.windows.LPCWSTR,
) callconv(.winapi) std.os.windows.BOOL;
