//! A script file, built into a DLL and loaded. The DLL hands back a ScriptInfo (see Scripts/ScriptABI.zig): which object
//! type the script goes on, its hooks, and its variables. Every script child running this script has an instance of the
//! variables, kept in the DLL by an instance id handed out here (ScriptComponent.mInstance).
//! When the file changes it is built again in the background (AManager.Reload), the old build running meanwhile, and swapped
//! in place (Replace), the instances carried over by variable name. A script that no longer compiles keeps running the last
//! version that did.
//! It is built again too when a project file it imports changes (its dependencies, from the DLL, which this holds asset
//! handles to so the asset manager watches them). If that build fails the script stops (mStopped) rather than keep
//! running: its old build was made with the old file, and a game event is only understood the same way by every script
//! when they are all built with the same version of it (see Scripts/GameEvents.zig). Which is also why everything being built
//! again is swapped in at once
//! The same file built as a data file (a DataComponent's, see DataAsset) is a ScriptAsset of kind Data: its DLL has only
//! the variables, kept and reloaded the same way, and nothing to run.
//! A script compiled into the exe has none of that: its ScriptInfo comes from the exe's table instead
//! (AManager.mCompiledScripts), and nothing reloads it. The editor's stock scripts are, and every script of a
//! packaged game
const std = @import("std");
const builtin = @import("builtin");
const game_build_options = @import("game_build_options");
const ScriptAsset = @This();

const EngineContext = @import("../../Core/EngineContext.zig");
const Tracy = @import("../../Core/Tracy.zig");
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const LoadJob = @import("../../ECSManagers/LoadJob.zig");
const Player = @import("../../ECSObjects/Player.zig");
const ScriptInfo = ScriptABI.ScriptInfo;
const Hook = ScriptABI.Hook;

pub const ScriptResult = ScriptABI.ScriptResult;

/// How a script that isn't compiled in is built and loaded. A packaged game has every script compiled in, so none
const Lib = if (game_build_options.packaged_game) struct {} else switch (builtin.os.tag) {
    .windows => @import("ScriptAssets/WindowsScriptAsset.zig"),
    else => @compileError("Script DLLs are only built and loaded on Windows so far: ScriptAssets/ has no loader for " ++ @tagName(builtin.os.tag)),
};

pub const Name: []const u8 = "ScriptAsset";

/// Scripts built with different versions of a file they share don't understand each other
pub const ReplacedTogether = true;

/// What a file is built as (ScriptABI.BuildKind)
pub const Kind = ScriptABI.BuildKind;

/// Whether a script could run `hook` on an object of type ObjectType: a packaged game knows at compile time, since all its
/// scripts are compiled in. Anywhere else a script can turn up at any time
pub fn HookIsUsed(comptime ObjectType: type, comptime hook: Hook) bool {
    if (game_build_options.packaged_game) {
        const owner = ScriptABI.OwnerKind.Of(ObjectType);
        for (@import("compiled_scripts").scripts) |script| {
            if (script.mKind == .Script and script.mInfo.mOwner == owner and script.mInfo.HasHook(hook)) return true;
        }
        return false;
    } else {
        return true;
    }
}

_Lib: Lib = .{},
_Info: ?*const ScriptInfo = null,
/// set from the start by the asset holding it (DataAsset): it can't be told from the file
_Kind: Kind = .Script,
/// it's compiled into the exe (AManager.mCompiledScripts): _Lib is unused, and a change to its file isn't built
_CompiledIn: bool = false,
/// which instance ids are in use, so a new one gets a free id and a reload knows which to carry over
_Live: std.DynamicBitSetUnmanaged = .{},
/// the Keep each instance id was made in (NewInstance), its script child's: what it is freed with, and what its copy is
/// made in when the script is swapped for a new build. As long as _Live
_Keeps: std.ArrayList(std.mem.Allocator) = .empty,
/// goes up each time the script is swapped for a new build, which can move its variables: what was built from the old
/// variable table (the Scripts panel's fields) checks it to know to build again
mGeneration: u32 = 0,
/// a file it imports changed and it didn't build after: nothing of it runs until it does
mStopped: bool = false,
/// the last change didn't build, so it runs the version from before it (or not at all, mStopped)
mChangeFailed: bool = false,
/// it is being built again because a file it imports changed, not only its own
mImportChanged: bool = false,
/// a file it imports was changed while it was being built, which it may have been built without: it has to be built again
mOutdated: bool = false,
/// the project files it imports, as file-only assets so the asset manager watches them
_Dependencies: std.ArrayList(AssetHandle) = .empty,

/// Building it is the slow part of loading it (LoadJob)
pub fn Prepare(self: *ScriptAsset, load: *const LoadJob.Context) !void {
    if (game_build_options.packaged_game) return;
    try Lib.Build(load, self._Kind);
}

/// Loads what was built, or finds the one compiled into the exe
pub fn Finish(self: *ScriptAsset, engine_context: *EngineContext, load: *const LoadJob.Context) !void {
    if (CompiledIn(engine_context, load.RelPath, self._Kind)) |info| {
        self._Info = info;
        self._CompiledIn = true;
        return;
    }
    if (game_build_options.packaged_game) {
        std.log.err("{s} isn't compiled into the game: nothing the build could find uses it", .{load.RelPath});
        return error.AssetInitFailed;
    } else {
        self._Info = try self._Lib.Open(engine_context, load.AbsPath, load.RelPath, 0, self._Kind);
        try self.WatchDependencies(engine_context, load);
    }
}

pub fn NothingToPrepare(engine_context: *EngineContext, rel_path: []const u8) bool {
    return IsCompiledIn(engine_context, rel_path, .Script);
}

/// Whether the file at rel_path has nothing to build as `kind`: it is compiled into the exe, as all of them are in a
/// packaged game
pub fn IsCompiledIn(engine_context: *EngineContext, rel_path: []const u8, kind: Kind) bool {
    return game_build_options.packaged_game or CompiledIn(engine_context, rel_path, kind) != null;
}

/// The ScriptInfo of the file at rel_path built as `kind` if it's compiled into the exe, null if it's built into a DLL.
/// Either slash counts as a separator: the table's paths have `/`
fn CompiledIn(engine_context: *EngineContext, rel_path: []const u8, kind: Kind) ?*const ScriptInfo {
    for (engine_context.mAssetManager.mCompiledScripts) |script| {
        if (script.mKind != kind or script.mPath.len != rel_path.len) continue;
        for (script.mPath, rel_path) |a, b| {
            if (a != b and !(IsSeparator(a) and IsSeparator(b))) break;
        } else return script.mInfo;
    }
    return null;
}

pub fn Deinit(self: *ScriptAsset, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) void {
    //every script child gives its instance back first (ScriptComponent.Deinit holds a reference to this asset)
    if (self._Info) |info| info.mDeinit(engine_context);
    if (!game_build_options.packaged_game and !self._CompiledIn) self._Lib.Close(engine_context);
    self._Live.deinit(keep_allocator);
    self._Keeps.deinit(keep_allocator);
    self.ReleaseDependencies(engine_context);
}

/// Whether a change to its file, or one it imports, can be built and swapped in: not for one compiled into the exe
pub fn CanReload(self: *const ScriptAsset, rel_path: []const u8) bool {
    if (self._CompiledIn) std.log.warn("{s} is compiled into the editor: the change is used once the editor is built again", .{rel_path});
    return !self._CompiledIn and !game_build_options.packaged_game;
}

/// It has been built again (AManager.Reload): the new build is swapped in, every instance carried over by variable name: a
/// variable that is still there with the same kind keeps its value, a new one starts at its default. If it didn't build
/// (`failure`) or doesn't load, why is logged, and the old build keeps running, unless a file it imports changed, when it
/// stops until a build works (mStopped)
pub fn Replace(self: *ScriptAsset, engine_context: *EngineContext, load: *const LoadJob.Context, failure: ?anyerror) !void {
    const zone = Tracy.ZoneInit("ScriptAsset::Replace", @src());
    defer zone.Deinit();
    zone.Text(load.RelPath);

    if (game_build_options.packaged_game) return;
    if (failure) |err| {
        //the compiler's own message is logged already
        if (err != error.AssetInitFailed) std.log.err("{s} couldn't be built: {s}", .{ load.RelPath, @errorName(err) });
        return self.Failed(load.RelPath, "build");
    }
    var new_lib: Lib = .{};
    const new_info = new_lib.Open(engine_context, load.AbsPath, load.RelPath, self.mGeneration + 1, self._Kind) catch |err| switch (err) {
        error.AssetInitFailed => return self.Failed(load.RelPath, "load"),
        else => return err,
    };
    errdefer new_lib.Close(engine_context);
    try self.SwapIn(engine_context, new_info);
    //the old build can be unloaded now that nothing of it is in use
    self._Lib.Close(engine_context);
    self._Lib = new_lib;
    if (self.mStopped) std.log.info("{s} builds again, so it runs again", .{load.RelPath});
    self.mStopped = false;
    self.mChangeFailed = false;
    self.mImportChanged = false;
    //what it imports can be different now
    try self.WatchDependencies(engine_context, load);
}

/// Has the asset run `new_info` from now on, every instance carried over to it. As it was if there isn't the memory to
pub fn SwapIn(self: *ScriptAsset, engine_context: *EngineContext, new_info: *const ScriptInfo) !void {
    const old_info = self._Info.?;

    var live = self._Live.iterator(.{});
    while (live.next()) |index| {
        const id: u32 = @intCast(index);
        if (!new_info.mNewInstance(engine_context, &self._Keeps.items[id], id, null)) {
            //out of memory part way through: the new build goes and the old one stays as it was
            var made = self._Live.iterator(.{});
            while (made.next()) |made_index| {
                if (made_index >= index) break;
                new_info.mFreeInstance(engine_context, &self._Keeps.items[made_index], @intCast(made_index));
            }
            new_info.mDeinit(engine_context);
            return error.OutOfMemory;
        }
        ScriptValues.CarryOver(old_info, old_info.mGetInstance(id).?, new_info, new_info.mGetInstance(id).?);
    }

    //only now that nothing can turn the new build down
    live = self._Live.iterator(.{});
    while (live.next()) |index| ScriptValues.ReleaseDropped(old_info, old_info.mGetInstance(@intCast(index)).?, new_info);
    //the old build's instances go before it does, each in the Keep it was made in
    live = self._Live.iterator(.{});
    while (live.next()) |index| old_info.mFreeInstance(engine_context, &self._Keeps.items[index], @intCast(index));

    old_info.mDeinit(engine_context);
    self._Info = new_info;
    self.mGeneration += 1;
}

/// A change that didn't build or load. A script already stopped stays stopped: its old build is still the stale one
fn Failed(self: *ScriptAsset, rel_path: []const u8, comptime what: []const u8) void {
    self.mChangeFailed = true;
    if (self.mImportChanged or self.mStopped) {
        self.mStopped = true;
        std.log.err("{s} didn't " ++ what ++ " after a file it imports changed: it stops until it builds, so it never runs with an old version of that file", .{rel_path});
    } else {
        std.log.err("{s} didn't " ++ what ++ ", it keeps running the last version that did", .{rel_path});
    }
    self.mImportChanged = false;
}

/// Whether a project file it imports changed last frame (see FileChangedTag), or while it was being built
pub fn DependencyChanged(self: *const ScriptAsset, engine_context: *EngineContext) bool {
    if (self.mOutdated) return true;
    for (self._Dependencies.items) |dependency| {
        if (engine_context.mAssetManager.FileChanged(dependency.mID)) return true;
    }
    return false;
}

/// Holds an asset handle for each project file the loaded build, made by `load`, imports, in place of the last build's.
/// Until now nothing said it imports them, so one that changed while it was being built went by unnoticed (mOutdated)
fn WatchDependencies(self: *ScriptAsset, engine_context: *EngineContext, load: *const LoadJob.Context) !void {
    self.mOutdated = false;
    self.ReleaseDependencies(engine_context);
    const now = std.Io.Timestamp.now(engine_context.Io(), .real);
    const asset_manager = &engine_context.mAssetManager;
    for (self.GetInfo().Dependencies()) |dependency| {
        const abs_path = std.mem.span(dependency);
        //what the build finds is in the project, imported by name or next to such a file: anything else is left alone
        const rel_path = InProject(engine_context, abs_path) orelse continue;
        const handle = asset_manager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = .Prj } }) catch |err| {
            std.log.warn("couldn't watch {s}, a file a script imports: {s}", .{ abs_path, @errorName(err) });
            continue;
        };
        //one dated later than now says nothing, and would have it built over and over
        const changed = handle.GetFileMetaData().mLastModified.nanoseconds;
        if (changed >= load.Started.nanoseconds and changed <= now.nanoseconds) self.mOutdated = true;
        try self._Dependencies.append(engine_context.mAssetManager.KeepFor(ScriptAsset), handle);
    }
}

/// `abs_path` from the open project's folder, null if it isn't in it. Either slash counts as a separator: the build
/// writes paths its own way
fn InProject(engine_context: *EngineContext, abs_path: []const u8) ?[]const u8 {
    const project = &engine_context.mProject;
    if (!project.IsOpen()) return null;
    const folder = project.mPath.items;
    if (abs_path.len <= folder.len + 1) return null;
    for (folder, abs_path[0..folder.len]) |a, b| {
        const same = std.ascii.toLower(a) == std.ascii.toLower(b) or (IsSeparator(a) and IsSeparator(b));
        if (!same) return null;
    }
    if (!IsSeparator(abs_path[folder.len])) return null;
    return abs_path[folder.len + 1 ..];
}

fn IsSeparator(c: u8) bool {
    return c == '/' or c == '\\';
}

fn ReleaseDependencies(self: *ScriptAsset, engine_context: *EngineContext) void {
    for (self._Dependencies.items) |*dependency| dependency.ReleaseAsset();
    self._Dependencies.deinit(engine_context.mAssetManager.KeepFor(ScriptAsset));
    self._Dependencies = .empty;
}

pub fn GetInfo(self: *const ScriptAsset) *const ScriptInfo {
    return self._Info.?;
}

/// What there is to say about its last change, "" when it runs its file as it is. `loading` is whether it is being built
/// again right now
pub fn ChangeNote(self: *const ScriptAsset, loading: bool) []const u8 {
    if (loading) return if (self.mStopped) "compiling the change..." else "compiling the change, the last version is used until then";
    if (self.mStopped) return "stopped: a file it imports changed, and it doesn't compile with it. The log says why";
    if (self.mChangeFailed) return "the change doesn't compile, so the last version is used. The log says why";
    return "";
}

/// The object type the script goes on
pub fn GetOwner(self: *const ScriptAsset) ScriptABI.OwnerKind {
    return self.GetInfo().mOwner;
}

pub fn HasHook(self: *const ScriptAsset, hook: Hook) bool {
    return self.GetInfo().HasHook(hook);
}

/// A new instance of the script's variables: a copy of instance `copy_from`'s, or the script's defaults when null.
/// `keep_allocator` is the Keep of the script child it is for (Entity.Keep and the like), which it is made in
pub fn NewInstance(self: *ScriptAsset, engine_context: *EngineContext, keep_allocator: std.mem.Allocator, copy_from: ?u32) !u32 {
    //which ids are taken is the asset's, so the engine's
    const asset_keep = engine_context.mAssetManager.KeepFor(ScriptAsset);
    var free_ids = self._Live.iterator(.{ .kind = .unset });
    const id = free_ids.next() orelse blk: {
        const old_len = self._Live.bit_length;
        const new_len = @max(16, old_len * 2);
        try self._Keeps.ensureTotalCapacityPrecise(asset_keep, new_len);
        try self._Live.resize(asset_keep, new_len, false);
        self._Keeps.items.len = new_len;
        break :blk old_len;
    };
    self._Live.set(id);
    errdefer self._Live.unset(id);
    self._Keeps.items[id] = keep_allocator;

    const from: ?*const anyopaque = if (copy_from) |from_id| self.GetInstance(from_id) else null;
    if (!self.GetInfo().mNewInstance(engine_context, &self._Keeps.items[id], @intCast(id), from)) return error.OutOfMemory;
    return @intCast(id);
}

pub fn FreeInstance(self: *ScriptAsset, engine_context: *EngineContext, id: u32) void {
    self.GetInfo().mFreeInstance(engine_context, &self._Keeps.items[id], id);
    self._Live.unset(id);
}

/// Where instance `id`'s variables are, until it is freed or the script is swapped for a new build (Replace)
pub fn GetInstance(self: *const ScriptAsset, id: u32) ?*anyopaque {
    return self.GetInfo().mGetInstance(id);
}

/// Runs the script's `hook` on an owner of type ObjectType. `args` is (engine context, owner pointer, instance) then the
/// hook's own parameters, see ScriptABI.HookFn. The script has to have the hook
pub fn RunHook(self: *const ScriptAsset, comptime ObjectType: type, comptime hook: Hook, args: anytype) ScriptResult {
    const hook_fn: ScriptABI.HookFn(ObjectType, hook) = @ptrCast(@alignCast(self.GetInfo().mHooks[@intFromEnum(hook)].?));
    return @call(.auto, hook_fn, args);
}

/// Runs one of the script's game event handlers (from its ScriptInfo) on an owner of type ObjectType, with the event's
/// bytes at `event`
pub fn RunHandler(comptime ObjectType: type, handler: *const ScriptABI.EventHandler, engine_context: *EngineContext, owner: *const ObjectType, instance: *anyopaque, event: *const anyopaque) ScriptResult {
    const handler_fn: ScriptABI.HandlerFn(ObjectType) = @ptrCast(@alignCast(handler.mFn));
    return handler_fn(engine_context, owner, instance, event);
}

/// Runs the function of one of the script's timer links (ScriptInfo.TimerLinks) on `instance`
pub fn RunTimerLink(comptime ObjectType: type, link: *const ScriptABI.LinkDesc, engine_context: *EngineContext, owner: *const ObjectType, instance: *anyopaque) ScriptResult {
    const timer_fn: ScriptABI.TimerFn(ObjectType) = @ptrCast(@alignCast(link.mFn));
    return timer_fn(engine_context, owner, instance);
}

/// Runs the function of one of the script's action links (ScriptInfo.ActionLinks) on `instance`, for `player`'s input
pub fn RunActionLink(comptime ObjectType: type, link: *const ScriptABI.LinkDesc, engine_context: *EngineContext, owner: *const ObjectType, instance: *anyopaque, player: *const Player) ScriptResult {
    const action_fn: ScriptABI.ActionFn(ObjectType) = @ptrCast(@alignCast(link.mFn));
    return action_fn(engine_context, owner, instance, player);
}
