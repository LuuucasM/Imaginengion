const std = @import("std");
const builtin = @import("builtin");
const game_build_options = @import("game_build_options");

const ECSManager = @import("../ECS/ECSManager.zig");
const EngineFiles = @import("../GameBuild/EngineFiles.zig");
const ProjectWalk = @import("../GameBuild/ProjectWalk.zig");
const GroupQuery = ECSManager.GroupQuery;

const EventManager = @import("../Events/EventManager.zig");
const EventResult = EventManager.EventResult;
pub const EventData = @import("../Events/AManagerData.zig");

const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const AssetComponents = @import("../ECSComponents/AComponents.zig");
const AssetComponentsList = AssetComponents.ComponentsList;
const FileMetaData = AssetComponents.FileMetaData;
const PendingDelete = AssetComponents.PendingDelete;
const LoadFailedComponent = AssetComponents.LoadFailedComponent;
const LoadingComponent = AssetComponents.LoadingComponent;
const LoadEndedComponent = AssetComponents.LoadEndedComponent;
const LoadJob = @import("LoadJob.zig");
const FileChangedTag = AssetComponents.FileChangedTag;
const AssetMetaData = AssetComponents.AssetMetaData;
const GenMetaData = AssetComponents.GenMetaData;
const Texture2D = AssetComponents.Texture2D;
const TextAsset = AssetComponents.TextAsset;
const AudioAsset = AssetComponents.AudioAsset;
const EnumAsset = AssetComponents.EnumAsset;
const SpriteAnimAsset = AssetComponents.SpriteAnimAsset;
const EngineContext = @import("../Core/EngineContext.zig");
const Project = @import("../Core/Project.zig");
const ScriptABI = @import("../Scripts/ScriptABI.zig");

const Entity = @import("../ECSObjects/Entity.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const Player = @import("../ECSObjects/Player.zig");
const Scene = @import("../ECSObjects/Scene.zig");

const AManager = @This();

/// How long an asset marked for deletion (PendingDelete) is kept, in case its file comes back or something takes it up again
pub const ASSET_DELETE_TIMEOUT_NS: i96 = 1_000_000_000;

pub const ECSManagerT = ECSManager.ECSManager(AssetHandle.Type, &AssetComponentsList, "AssetECS");
pub const EventManagerT = EventManager.EventManager(EventData);

const Tracy = @import("../Core/Tracy.zig");
const PlatformUtils = @import("../PlatformUtils/PlatformUtils.zig");
const FileTimeAndSize = PlatformUtils.FileTimeAndSize;

const ECSCore = @import("Manager.zig").Core;
const ListInd = @import("../ECS/Components.zig").ListInd;
const BuiltinComponentCount = @import("../ECS/Components.zig").BuiltinComponentCount;
const UUIDMap = @import("Manager.zig").UUIDMap;

/// How each asset type that loads in the background is loaded (LoadJob), by its place in the components list, null for
/// the others
const Loaders = [AssetComponentsList.len]?LoadJob.Loader;

const LOADERS: Loaders = blk: {
    @setEvalBranchQuota(100_000);
    var loaders: Loaders = @splat(null);
    for (AssetComponentsList, 0..) |component_type, kind| {
        if (LoadsInBackground(component_type)) loaders[kind] = .Of(component_type);
    }
    break :blk loaders;
};

/// Whether an asset type's load has the two halves a load in the background is made of (see LoadJob). Any other is loaded
/// by its Init, right when it is asked for
fn LoadsInBackground(comptime asset_type: type) bool {
    return @hasDecl(asset_type, "Prepare") and @hasDecl(asset_type, "Finish");
}

/// An asset type's place in the components list, which its loads and failed loads are kept by
fn KindOf(comptime asset_type: type) usize {
    return comptime ListInd(&AssetComponentsList, asset_type) - BuiltinComponentCount;
}

/// How soon whoever asks for an asset needs it (GetAsset), the least soon first. An asset asked for more than once while it
/// loads is loaded as soon as the soonest needs it.
/// Later: Streaming, a part of the asset at a time
pub const LoadOption = enum(u8) {
    /// Whenever it is ready, however many frames that takes. What is drawn or played meanwhile is its stand-in
    WhenReady,
    /// Before this frame shows anything: the loads asked for this way run side by side while the rest of the game logic
    /// does, and FinishLoads waits for the last of them. Asked for after FinishLoads, it is the next frame's
    ThisFrame,
    /// Before GetAsset returns
    Now,
};

pub const EventType = enum {
    ECSRemove,
};

/// Which folder a file's path is from
pub const PathType = enum {
    /// the engine's (the working directory)
    Eng,
    /// the open project's
    Prj,
    /// none: made while running, with no file
    Gen,
    /// none: a file outside both, by its whole path, such as one a tool's user picked from anywhere on their computer.
    /// The path only means something on this computer
    Abs,
};

pub const FileSource = struct {
    rel_path: []const u8,
    path_type: PathType,
};

pub const ComputedSource = union(enum) {
    Entity: Entity,
    GameContext: GameContext,
    Player: Player,
    Scene: Scene,

    pub fn GetUUID(self: ComputedSource) u64 {
        return switch (self) {
            .Entity => |entity| entity.GetUUID(),
            .GameContext => |context| context.GetUUID(),
            .Player => |player| player.GetUUID(),
            .Scene => |scene| scene.GetUUID(),
        };
    }
};

pub const AssetErrorFlags = struct {
    pub const Reason = enum {
        FileNotFound,
        /// nothing holds a handle to it any more
        Unreferenced,
    };
    pub const FileNotFound: u32 = 1 << 0;
    pub const Unreferenced: u32 = 1 << 1;

    pub fn Of(reason: Reason) u32 {
        return switch (reason) {
            .FileNotFound => FileNotFound,
            .Unreferenced => Unreferenced,
        };
    }
};

pub const AssetSource = union(enum) {
    File: FileSource,
    Computed: ComputedSource,
    Default: struct {},
    pub fn GetPathType(self: AssetSource) PathType {
        return switch (self) {
            .File => |f| f.path_type,
            .Computed => PathType.Gen,
            .Default => PathType.Eng,
        };
    }
};

const InternalData = struct {
    pub const uninit: InternalData = .{
        .DefaultFileMetaData = .{},
        .DefaultTexture2D = .{},
        .DefaultTextAsset = .{},
        .DefaultAudioAsset = .{},
        .DefaultEnumAsset = .{},
        .DefaultSpriteAnimAsset = .{},
    };
    /// The stand-ins for a texture, font and sound are never made, so have nothing to let go of
    pub fn Deinit(self: *InternalData, engine_context: *EngineContext) void {
        const keep_allocator = engine_context.Keep();
        self.DefaultFileMetaData.Deinit(engine_context, keep_allocator);
        self.DefaultEnumAsset.Deinit(engine_context, keep_allocator);
    }
    /// The default texture, font and sound are ordinary assets, held for the program's whole run (Setup, HoldDefault),
    /// so a file naming the same one (the theme naming the default font) shares it rather than loading it again. Null
    /// before Setup
    DefaultTexture2DHandle: ?AssetHandle = null,
    DefaultTextHandle: ?AssetHandle = null,
    DefaultAudioHandle: ?AssetHandle = null,
    DefaultFileMetaData: FileMetaData,
    /// Empty stand-ins, never made: what GetDefaultAsset hands out when there is no held default (before Setup, so in
    /// tests, which fill the font's by hand) or its file can't be read
    DefaultTexture2D: Texture2D,
    DefaultTextAsset: TextAsset,
    DefaultAudioAsset: AudioAsset,
    /// no values: an enum file that can't be read shows an empty dropdown
    DefaultEnumAsset: EnumAsset,
    /// no frames or clips: a sheet that can't be read plays nothing
    DefaultSpriteAnimAsset: SpriteAnimAsset,
};

pub const empty: AManager = .{
    .mECSManager = .empty,
    .mEventManager = .empty,
    .mUUIDToWorldID = .empty,
    .mCWD = undefined,
    .mCWDPath = .empty,
    ._internal = .uninit,
};

const Core = ECSCore(AManager);

mECSManager: ECSManagerT,

mUUIDToWorldID: UUIDMap(AssetHandle.Type),

mEventManager: EventManagerT,

mCWD: std.Io.Dir,
mCWDPath: std.ArrayList(u8),
/// The scripts compiled into the exe (the editor's stock scripts, or every script of a packaged game), which ScriptAsset
/// looks in before building one into a DLL. Init points it at the exe's table: a script DLL's copy of ScriptAsset finds
/// it here rather than importing it, so a DLL never compiles its own copy of every stock script
mCompiledScripts: []const ScriptABI.CompiledScript = &.{},
/// How to load each asset type that loads in the background. Init points it at the exe's, for a script DLL's copy of this
/// code to load with (see LoadJob.Loader)
mLoaders: *const Loaders = &@as(Loaders, @splat(null)),
_internal: InternalData,

pub fn Init(self: *AManager, engine_context: *EngineContext) !void {
    try self.mECSManager.Init(engine_context.Keep());
    self.mCompiledScripts = &@import("compiled_scripts").scripts;
    self.mLoaders = &LOADERS;

    self.mCWD = std.Io.Dir.cwd();
    const cwd_path = try self.mCWD.realPathFileAlloc(engine_context.Io(), ".", engine_context.Scratch());
    _ = try self.mCWDPath.print(engine_context.Keep(), "{s}", .{cwd_path});
}

///Setup needed to initialize "default" assets
pub fn Setup(self: *AManager, engine_context: *EngineContext) !void {
    //FILE META DATA =======================
    _ = try self._internal.DefaultFileMetaData.mRelPath.appendSlice(engine_context.Keep(), "default");

    //started here and waited for later (WaitForDefaults), so the rest of the start goes on meanwhile
    try self.StartDefault(engine_context, Texture2D, EngineFiles.DEFAULT_TEXTURE);
    try self.StartDefault(engine_context, TextAsset, EngineFiles.DEFAULT_FONT);
    try self.StartDefault(engine_context, AudioAsset, EngineFiles.DEFAULT_SOUND);
}

/// Makes the engine file at `rel_path` the default `asset_type`: an ordinary asset, held until the asset manager goes, so
/// anything else naming the file gets this one. Its load is only started: whoever needs it first waits for it
/// (GetDefaultAsset)
fn StartDefault(self: *AManager, engine_context: *EngineContext, comptime asset_type: type, rel_path: []const u8) !void {
    const held = self.HeldDefault(asset_type);
    std.debug.assert(held.* == null);
    held.* = try self.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = .Eng } });
    try self.StartLoading(engine_context, asset_type, held.*.?.mID);
}

/// Returns once the default assets are there, for the end of the program's start. One that can't be read stops it starting
pub fn WaitForDefaults(self: *AManager, engine_context: *EngineContext) !void {
    inline for (.{ Texture2D, TextAsset, AudioAsset }) |asset_type| {
        const id = self.HeldDefault(asset_type).*.?.mID;
        _ = try self.GetAsset(engine_context, asset_type, id, .Now);
        if (self.HasLoadFailed(asset_type, id)) return error.DefaultAssetFailed;
    }
}

/// StartDefault, and waits for it
pub fn HoldDefault(self: *AManager, engine_context: *EngineContext, comptime asset_type: type, rel_path: []const u8) !void {
    try self.StartDefault(engine_context, asset_type, rel_path);
    const id = self.HeldDefault(asset_type).*.?.mID;
    _ = try self.GetAsset(engine_context, asset_type, id, .Now);
    if (self.HasLoadFailed(asset_type, id)) return error.DefaultAssetFailed;
}

/// Where the held default of `asset_type` is, for the types with one read from a file
fn HeldDefault(self: *AManager, comptime asset_type: type) *?AssetHandle {
    return switch (asset_type) {
        Texture2D => &self._internal.DefaultTexture2DHandle,
        TextAsset => &self._internal.DefaultTextHandle,
        AudioAsset => &self._internal.DefaultAudioHandle,
        else => @compileError("no default of " ++ @typeName(asset_type) ++ " is read from a file"),
    };
}

/// The Keep of an asset type's array: what an asset of that type owns (an enum's names, a theme's styles) is taken from
/// it, since that is what frees it, so it is counted on that array's node of the memory tree
pub fn KeepFor(self: *AManager, comptime asset_type: type) std.mem.Allocator {
    return self.mECSManager.KeepFor(asset_type);
}

pub fn Deinit(self: *AManager, engine_context: *EngineContext) void {
    //let go of while the assets are still there; they go with the rest of them
    inline for (.{ Texture2D, TextAsset, AudioAsset }) |asset_type| {
        if (self.HeldDefault(asset_type).*) |*handle| handle.ReleaseAsset();
        self.HeldDefault(asset_type).* = null;
    }
    self.StopWaitingLoads(engine_context) catch |err| std.log.err("Loads still waiting couldn't be stopped: {s}", .{@errorName(err)});
    //what is still being loaded is told to stop and waited for, as its LoadingComponent goes
    Core.Deinit(self, engine_context);
    self.mCWDPath.deinit(engine_context.Keep());

    self.mCWD.close(engine_context.Io());

    self._internal.Deinit(engine_context);
}

/// The file that stands for `rel_path` here: a packaged game has no font files, only the atlas made from each
/// (ProjectWalk), so a font's atlas .json is what it opens, watches and hands TextAsset
fn PackagedPath(allocator: std.mem.Allocator, rel_path: []const u8) ![]const u8 {
    if (!game_build_options.packaged_game or !ProjectWalk.IsFontFile(rel_path)) return rel_path;
    return try ProjectWalk.AtlasJsonOf(allocator, rel_path);
}

/// Whether `rel_path` is a file that isn't there to open because this is a packaged game, which has no code: its scripts
/// are compiled in (AManager.mCompiledScripts) and it only knows an enum by name (EnumAsset). The asset still has its path
fn HasNoFile(rel_path: []const u8) bool {
    return game_build_options.packaged_game and ProjectWalk.IsCodeFile(rel_path);
}

pub fn GetAssetHandle(self: *AManager, engine_context: *EngineContext, requested_source: AssetSource) !AssetHandle {
    if (requested_source == .Default) {
        return AssetHandle{
            .mID = AssetHandle.NullObject,
            .mManager = self,
        };
    }

    var asset_source = requested_source;
    if (asset_source == .File) asset_source.File.rel_path = try PackagedPath(engine_context.Scratch(), asset_source.File.rel_path);

    const asset_hash = switch (asset_source) {
        .File => |f| blk: {
            const abs_path = try self.GetAbsPath(engine_context.Scratch(), f.rel_path, f.path_type);
            break :blk ComputePathHash(abs_path);
        },
        .Computed => |c| c.GetUUID(),
        .Default => unreachable,
    };

    const asset_id = self.GetWorldID(asset_hash);

    //the UUID map is the manager's own, so its ECS's, as Deinit frees it
    const keep_allocator = self.mECSManager.Keep();

    if (asset_id) |id| {
        std.debug.assert(self.mECSManager.HasComponent(AssetMetaData, id));
        self.mECSManager.GetComponentMut(AssetMetaData, id).?.AddRef();
        return AssetHandle{ .mID = id, .mManager = self };
    } else {
        const new_asset_id = switch (asset_source) {
            .File => |f| try self.CreateAssetFile(engine_context, f),
            .Computed => try self.CreateAssetGen(engine_context),
            .Default => unreachable,
        };

        self.mECSManager.GetComponentMut(AssetMetaData, new_asset_id).?.AddRef();

        try self.AddUUID(keep_allocator, asset_hash, new_asset_id);

        return AssetHandle{ .mID = new_asset_id, .mManager = self };
    }
}

/// Takes another reference to an asset that is already loaded, for code that copies a handle it owns.
pub fn RetainAssetHandle(self: *AManager, asset_id: AssetHandle.Type) void {
    //atomic: a hook running in a batch on a worker thread retains one when it copies a component holding a handle
    self.mECSManager.GetComponentMut(AssetMetaData, asset_id).?.AddRef();
}

pub fn ReleaseAssetHandle(self: *AManager, asset_handle: *AssetHandle) void {
    const asset_meta_data = self.mECSManager.GetComponentMut(AssetMetaData, asset_handle.mID).?;
    asset_meta_data.DropRef();
    asset_handle.mID = AssetHandle.NullObject;
}

/// Whether an asset is read in right now: not before the first GetAsset, nor between a change to its file unloading it
/// and the next GetAsset reading it again
pub fn IsLoaded(self: *AManager, comptime asset_type: type, asset_id: AssetHandle.Type) bool {
    return self.mECSManager.IsActiveEntity(asset_id) and self.mECSManager.HasComponent(asset_type, asset_id);
}

/// Whether any asset's file changed last frame (see FileChangedTag)
pub fn AnyFileChanged(self: *AManager) bool {
    return self.mECSManager.NumWithComponent(FileChangedTag) != 0;
}

/// Whether this asset's file changed last frame (see FileChangedTag)
pub fn FileChanged(self: *AManager, asset_id: AssetHandle.Type) bool {
    return self.mECSManager.IsActiveEntity(asset_id) and self.mECSManager.HasComponent(FileChangedTag, asset_id);
}

/// The asset if it is loaded, never loading it: for something that only has work to do if it is (a script child giving
/// back its variables)
pub fn GetLoadedAsset(self: *AManager, comptime asset_type: type, asset_id: AssetHandle.Type) ?*asset_type {
    _ValidateAssetType(asset_type);
    if (!self.mECSManager.IsActiveEntity(asset_id)) return null;
    return self.mECSManager.GetComponentMut(asset_type, asset_id);
}

/// The asset, or what stands in for it (GetDefaultAsset) if it can't be had. The first time it is asked for it is loaded.
/// `option` is how soon it is needed, for a type that loads in the background (LoadJob): any other is always loaded now.
/// Until it is loaded its stand-in is handed back, or error.StillLoading for a type with none, which .Now never does
pub fn GetAsset(self: *AManager, engine_context: *EngineContext, comptime asset_type: type, asset_id: AssetHandle.Type, option: LoadOption) !*asset_type {
    _ValidateAssetType(asset_type);

    //no asset set
    if (asset_id == AssetHandle.NullObject) return try self.GetDefaultAsset(engine_context, asset_type);

    if (self.mECSManager.IsActiveEntity(asset_id)) {
        if (self.mECSManager.GetComponentMut(asset_type, asset_id)) |asset| {
            return asset;
        } else if (self.HasLoadFailed(asset_type, asset_id)) {
            //it failed last time and the file has not changed since, so it would only fail again
            return try self.GetDefaultAsset(engine_context, asset_type);
        } else if (comptime LoadsInBackground(asset_type)) {
            try self.AskToLoad(engine_context, asset_id, KindOf(asset_type), option);
            //loaded by now, if it was waited for or there are no threads to load on
            if (self.mECSManager.GetComponentMut(asset_type, asset_id)) |asset| return asset;
            if (comptime !HasDefault(asset_type)) {
                if (!self.HasLoadFailed(asset_type, asset_id)) return error.StillLoading;
            }
            return try self.GetDefaultAsset(engine_context, asset_type);
        } else {
            //a load changes the asset manager, which a hook speculating in a batch mustn't: it runs again on its own
            if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
            engine_context.mTransactions.CheckMainThread("Loading an asset");

            //only the load is zoned: the hit path above is a lookup that runs for every drawn shape
            const zone = Tracy.ZoneInit("AssetManager::LoadAsset", @src());
            defer zone.Deinit();

            const file_data = self.mECSManager.GetComponent(FileMetaData, asset_id).?;
            zone.Text(file_data.mRelPath.items);
            //TODO: maybe a check to ensure rel path is valid?

            const abs_path = try self.GetAbsPath(engine_context.Scratch(), file_data.mRelPath.items, file_data.mPathType);

            //a packaged game's scripts and data files are compiled in and have no file, and neither asset reads one
            const compiled_in = game_build_options.packaged_game and (asset_type == AssetComponents.ScriptAsset or asset_type == AssetComponents.DataAsset);
            const asset_file: std.Io.File = if (compiled_in) undefined else try self.OpenFile(engine_context, file_data.mRelPath.items, file_data.mPathType);
            defer if (!compiled_in) self.CloseFile(engine_context.Io(), asset_file);

            var asset_component = asset_type{};
            asset_component.Init(engine_context, abs_path, file_data.mRelPath.items, asset_file) catch |err| {
                if (err == error.AssetInitFailed) {
                    std.log.err("Failed To initialize asset {s} for asset type {s}\n", .{ abs_path, @typeName(asset_type) });
                    try self.MarkLoadFailed(engine_context, asset_type, asset_id);
                    return try self.GetDefaultAsset(engine_context, asset_type);
                } else return err;
            };

            return self.mECSManager.AddComponentSync(engine_context, asset_id, asset_component);
        }
    } else {
        return try self.GetDefaultAsset(engine_context, asset_type);
    }
}

//------------------------------loading in the background------------------------------

/// Whether the asset is being loaded as an `asset_type` right now, or waiting for a thread to be
pub fn IsLoading(self: *AManager, comptime asset_type: type, asset_id: AssetHandle.Type) bool {
    return self.FindLoad(asset_id, KindOf(asset_type)) != null;
}

/// Whether the asset is being loaded as an `asset_type` for the first time, so that GetAsset hands back a stand-in for it:
/// for what would rather show or play nothing until it is there. Once it is loaded it stays so while a change to its file
/// is loaded. `asset_id` can be of no asset, which isn't
pub fn IsArriving(self: *AManager, comptime asset_type: type, asset_id: AssetHandle.Type) bool {
    //almost always: nothing is loading at all
    if (self.NumLoading() == 0) return false;
    return self.IsLoading(asset_type, asset_id) and !self.IsLoaded(asset_type, asset_id);
}

/// How many assets are still loading
pub fn NumLoading(self: *AManager) usize {
    return self.mECSManager.NumWithComponent(LoadingComponent);
}

/// Whether any asset's load ended in the last pass of the loop (see LoadEndedComponent)
pub fn AnyLoadEnded(self: *AManager) bool {
    return self.mECSManager.NumWithComponent(LoadEndedComponent) != 0;
}

/// Whether this asset's load ended in the last pass of the loop, well or not (see LoadEndedComponent)
pub fn LoadEnded(self: *AManager, asset_id: AssetHandle.Type) bool {
    return self.mECSManager.IsActiveEntity(asset_id) and self.mECSManager.HasComponent(LoadEndedComponent, asset_id);
}

/// LoadEnded for the held default of `asset_type`: what an object with no asset of that type set is using
pub fn DefaultLoadEnded(self: *AManager, comptime asset_type: type) bool {
    const held = self.HeldDefault(asset_type).* orelse return false;
    return self.LoadEnded(held.mID);
}

/// Whether the asset couldn't be loaded as an `asset_type`, and its file hasn't changed since
pub fn HasLoadFailed(self: *AManager, comptime asset_type: type, asset_id: AssetHandle.Type) bool {
    if (!self.mECSManager.IsActiveEntity(asset_id)) return false;
    const failed = self.mECSManager.GetComponent(LoadFailedComponent, asset_id) orelse return false;
    return failed.Has(KindOf(asset_type));
}

/// Remembers that the asset can't be loaded as an `asset_type`, until its file changes
pub fn MarkLoadFailed(self: *AManager, engine_context: *EngineContext, comptime asset_type: type, asset_id: AssetHandle.Type) !void {
    try self.MarkKindFailed(engine_context, asset_id, KindOf(asset_type));
}

fn MarkKindFailed(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type, kind: usize) !void {
    if (self.mECSManager.GetComponentMut(LoadFailedComponent, asset_id)) |failed| {
        failed.mKinds |= LoadFailedComponent.Bit(kind);
        return;
    }
    _ = try self.mECSManager.AddComponentSync(engine_context, asset_id, LoadFailedComponent{ .mKinds = LoadFailedComponent.Bit(kind) });
}

/// Once a pass of the loop, after the game logic and before what shows it (layout, rendering, sound): nothing holds a
/// pointer to an asset then, and what loaded is there for the same frame. Every load whose job is done is finished, and
/// the ones needed this frame (LoadOption.ThisFrame) are waited for if they aren't. An asset whose load ended says so (LoadEndedComponent)
/// for the rest of the pass.
/// Scripts and data files being loaded again while they are in use (Reload) are all replaced at once, when the last of them is
/// done: ones built with the old version of a file they share and ones built with the new don't understand each other
pub fn FinishLoads(self: *AManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("AssetManager::FinishLoads", @src());
    defer zone.Deinit();
    const scratch_allocator = engine_context.Scratch();

    if (self.mECSManager.NumWithComponent(LoadEndedComponent) != 0) {
        const ended = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = LoadEndedComponent });
        for (ended.items) |asset_id| {
            const load_ended = self.mECSManager.GetComponentMut(LoadEndedComponent, asset_id).?;
            if (load_ended.mEarly) {
                load_ended.mEarly = false;
                continue;
            }
            try self.mECSManager.RemoveComponentSync(engine_context, asset_id, ECSManagerT.ComponentInd(LoadEndedComponent));
        }
    }

    if (self.NumLoading() != 0) {
        const loading = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = LoadingComponent });
        zone.Value(loading.items.len);
        //this thread loads what is needed this frame and no other thread has started, before it waits for the ones they have
        for (loading.items) |asset_id| {
            if (!self.IsHeld(asset_id)) continue;
            var next = self.mECSManager.GetComponent(LoadingComponent, asset_id).?.mFirst;
            while (next) |job| : (next = job.mNext) {
                if (job.mOption == .ThisFrame and job.IsWaiting()) job.Wait(engine_context);
            }
        }
        const replacing = self.HasReplacing(loading.items, .Any);
        try self.FinishDone(engine_context, loading.items, replacing);
        if (replacing and !self.HasReplacing(loading.items, .NotDone)) {
            for (loading.items) |asset_id| {
                for (self.mLoaders, 0..) |loader, kind| {
                    if (loader == null) continue;
                    const job = self.FindLoad(asset_id, kind) orelse continue;
                    if (job.mReplaces and job.mLoader.mReplacedTogether) try self.FinishLoad(engine_context, asset_id, job, .Finishing);
                }
            }
            //and the ones that waited to come in with them
            try self.FinishDone(engine_context, loading.items, false);
        }
    }
}

/// Finishes the loads of `asset_ids` that are done. While some are `replacing` ones in use that have to be replaced together,
/// neither those nor a first load of a type like theirs, which come in all at once (see FinishLoads)
fn FinishDone(self: *AManager, engine_context: *EngineContext, asset_ids: []const AssetHandle.Type, replacing: bool) !void {
    for (asset_ids) |asset_id| {
        //by kind, each looked up again: finishing one can change the list, or take the component away
        for (self.mLoaders, 0..) |maybe_loader, kind| {
            const loader = maybe_loader orelse continue;
            //again while it is there: one whose file changed is loaded again, which is waited for too
            while (self.FindLoad(asset_id, kind)) |job| {
                if (!self.IsHeld(asset_id)) {
                    //thrown away: right now if it hasn't started, else once it has ended
                    if (!job.IsWaiting() and !job.IsDone()) break;
                } else if (job.mOption == .ThisFrame) {
                    job.Wait(engine_context);
                } else {
                    if (!job.IsDone()) break;
                    if (replacing and loader.mReplacedTogether and !job.mStale) break;
                }
                try self.FinishLoad(engine_context, asset_id, job, .Finishing);
            }
        }
    }
}

/// Whether any of `asset_ids` that is to be replaced together with others is being loaded again, or any that is isn't done yet
fn HasReplacing(self: *AManager, asset_ids: []const AssetHandle.Type, which: enum { Any, NotDone }) bool {
    for (asset_ids) |asset_id| {
        if (!self.mECSManager.IsActiveEntity(asset_id)) continue;
        const loading = self.mECSManager.GetComponent(LoadingComponent, asset_id) orelse continue;
        var next = loading.mFirst;
        while (next) |job| : (next = job.mNext) {
            if (job.mReplaces and job.mLoader.mReplacedTogether and (which == .Any or !job.IsDone() or job.mStale)) return true;
        }
    }
    return false;
}

/// Loads an asset that is loaded again, as its file changed, while it stays in use: the new one takes its place in a
/// FinishLoads. For a type that says so (LoadJob.StaysInUse).
/// `other_changed` says it is a file it depends on that changed, not its own: a load of it going on already may have read
/// that as it was, so it starts over, which for its own file is seen to already (EventData.FileUpdate)
pub fn Reload(self: *AManager, engine_context: *EngineContext, comptime asset_type: type, asset_id: AssetHandle.Type, other_changed: bool) !void {
    comptime std.debug.assert(LoadJob.StaysInUse(asset_type));
    const kind = comptime KindOf(asset_type);
    std.debug.assert(self.IsLoaded(asset_type, asset_id));
    if (self.FindLoad(asset_id, kind)) |job| {
        if (other_changed and !job.IsWaiting()) job.mStale = true;
        return;
    }
    try self.StartLoad(engine_context, asset_id, kind, .WhenReady, true);
}

/// Has the asset loading as `kind`, as soon as `option` says: started if it isn't, and done when this returns for .Now
fn AskToLoad(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type, kind: usize, option: LoadOption) !void {
    if (self.FindLoad(asset_id, kind)) |job| {
        if (@intFromEnum(option) <= @intFromEnum(job.mOption)) return;
    }
    //a load changes the asset manager, which a hook speculating in a batch mustn't: it runs again on its own
    if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
    if (self.FindLoad(asset_id, kind)) |job| job.mOption = option else try self.StartLoad(engine_context, asset_id, kind, option, false);
    if (option != .Now) return;
    //again while it is there: one whose file changed while it was read is loaded again
    while (self.FindLoad(asset_id, kind)) |job| {
        job.Wait(engine_context);
        try self.FinishLoad(engine_context, asset_id, job, .Asked);
    }
}

/// Has the asset loading as an `asset_type`, if it isn't loaded and can be, without waiting or handing anything back: for
/// starting several before the first is needed
pub fn StartLoading(self: *AManager, engine_context: *EngineContext, comptime asset_type: type, asset_id: AssetHandle.Type) !void {
    comptime std.debug.assert(LoadsInBackground(asset_type));
    if (self.IsLoaded(asset_type, asset_id) or self.HasLoadFailed(asset_type, asset_id)) return;
    try self.AskToLoad(engine_context, asset_id, KindOf(asset_type), .WhenReady);
}

/// Starts loading the asset as `kind` on the engine's threads, once one gets to it. With no threads to have it is loaded when
/// this returns. `replaces` is for one that is loaded already (Reload)
fn StartLoad(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type, kind: usize, option: LoadOption, replaces: bool) anyerror!void {
    engine_context.mTransactions.CheckMainThread("Loading an asset");
    const loader = &self.mLoaders[kind].?;

    const file_data = self.mECSManager.GetComponent(FileMetaData, asset_id).?;
    const abs_path = try self.GetAbsPath(engine_context.Scratch(), file_data.mRelPath.items, file_data.mPathType);
    const job = try loader.mCreate(loader, engine_context, kind, abs_path, file_data.mRelPath.items);
    job.mOption = option;
    job.mReplaces = replaces;
    {
        errdefer job.Destroy(engine_context, true);
        const loading = self.mECSManager.GetComponentMut(LoadingComponent, asset_id) orelse
            try self.mECSManager.AddComponentSync(engine_context, asset_id, LoadingComponent{});
        job.mNext = loading.mFirst;
        loading.mFirst = job;
    }
    loader.mStart(job, engine_context);
    if (job.mFuture == null or job.mFuture.?.any_future == null) try self.FinishLoad(engine_context, asset_id, job, .Asked);
}

/// Ends a load whose job is done, or that never started: its asset is moved into the ECS, or marked failed, or has the one
/// in use replaced (LoadJob.mReplaces). One whose file
/// changed since it started is loaded again instead, and one nothing holds any more is thrown away, unless whoever is
/// asking for it wants it. `from` is FinishLoads (.Finishing) or someone asking for the asset (.Asked)
fn FinishLoad(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type, job: *LoadJob, from: enum { Finishing, Asked }) !void {
    const zone = Tracy.ZoneInit("AssetManager::FinishLoad", @src());
    defer zone.Deinit();
    zone.Text(job.mContext.RelPath);

    const kind = job.mKind;
    const loader = job.mLoader;
    const loading = self.mECSManager.GetComponentMut(LoadingComponent, asset_id).?;
    loading.Take(job);
    if (loading.mFirst == null) try self.mECSManager.RemoveComponentSync(engine_context, asset_id, ECSManagerT.ComponentInd(LoadingComponent));

    var added = false;
    defer job.Destroy(engine_context, !added);

    if (from == .Finishing and !self.IsHeld(asset_id)) return;
    if (job.mStale) return try self.StartLoad(engine_context, asset_id, kind, job.mOption, job.mReplaces);

    const load_ended = LoadEndedComponent{ .mEarly = from == .Asked };
    if (self.mECSManager.GetComponentMut(LoadEndedComponent, asset_id)) |ended| {
        ended.* = load_ended;
    } else {
        _ = try self.mECSManager.AddComponentSync(engine_context, asset_id, load_ended);
    }
    if (job.mReplaces) return try loader.mReplace.?(job.mAsset, engine_context, asset_id, &job.mContext, job.mError);
    if (job.mError == null) {
        loader.mFinish(job.mAsset, engine_context, &job.mContext) catch |err| {
            job.mError = err;
        };
    }
    if (job.mError) |err| {
        //the asset type has already logged why, for one of its own
        if (err != error.AssetInitFailed) std.log.err("{s} couldn't be loaded as a {s}: {s}", .{ job.mContext.RelPath, loader.mTypeName, @errorName(err) });
        return try self.MarkKindFailed(engine_context, asset_id, kind);
    }
    try loader.mAdd(job.mAsset, engine_context, asset_id);
    added = true;
}

/// Has every load no thread has started come to nothing when one gets to it, for closing: the threads would go on to them
/// as the ones they are at are stopped
pub fn StopWaitingLoads(self: *AManager, engine_context: *EngineContext) !void {
    const loading = try self.mECSManager.GetGroup(engine_context.Scratch(), .{ .Component = LoadingComponent });
    for (loading.items) |asset_id| {
        var next = self.mECSManager.GetComponent(LoadingComponent, asset_id).?.mFirst;
        while (next) |job| : (next = job.mNext) {
            if (job.IsWaiting()) job.mUnwanted.store(true, .release);
        }
    }
}

fn FindLoad(self: *AManager, asset_id: AssetHandle.Type, kind: usize) ?*LoadJob {
    if (!self.mECSManager.IsActiveEntity(asset_id)) return null;
    const loading = self.mECSManager.GetComponent(LoadingComponent, asset_id) orelse return null;
    return loading.Find(kind);
}

/// Whether anything holds a handle to the asset
fn IsHeld(self: *AManager, asset_id: AssetHandle.Type) bool {
    const meta_data = self.mECSManager.GetComponent(AssetMetaData, asset_id) orelse return true;
    return @atomicLoad(usize, &meta_data.mRefs, .monotonic) != 0;
}

pub fn GetFileMetaData(self: *AManager, id: AssetHandle.Type) *FileMetaData {
    if (self.mECSManager.IsActiveEntity(id)) {
        return self.mECSManager.GetComponentMut(FileMetaData, id).?;
    } else {
        return &self._internal.DefaultFileMetaData;
    }
}

pub fn OnUpdate(self: *AManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("AssetManager::OnUpdate", @src());
    defer zone.Deinit();

    const scratch_allocator = engine_context.Scratch();

    //the files that changed last frame have had their frame to be caught up with
    try self.ClearFileChanged(engine_context);

    //check through all the assets we currently have to see if they are still valid/need to be updated
    const group = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = FileMetaData });
    zone.Value(group.items.len);
    Tracy.Plot("Assets/Tracked Files", .{ .color = 0x607D8B }, group.items.len);
    Tracy.Plot("Assets/Pending Delete", .{ .color = 0x9E9E9E }, self.mECSManager.NumWithComponent(PendingDelete));
    //every file stat'ed at once, one task per asset on the job Io: a stat is mostly waiting on the OS. Each task only
    //reads its own path and writes its own result, so they share nothing; everything that changes the asset ECS waits
    //for the loop after, on this thread
    const checks = try scratch_allocator.alloc(FileCheck, group.items.len);
    for (group.items, checks) |asset_id, *check| {
        const file_data = self.mECSManager.GetComponent(FileMetaData, asset_id).?;
        check.* = .{ .mRelPath = file_data.mRelPath.items, .mPathType = file_data.mPathType };
    }
    const io = engine_context.Io();
    var stats: std.Io.Group = .init;
    for (checks) |*check| stats.async(io, StatFile, .{ self, engine_context, check });
    try stats.await(io);

    for (group.items, checks) |asset_id, check| {
        const file_data = self.mECSManager.GetComponentMut(FileMetaData, asset_id).?;

        //the stat tells us the file still exists, and costs no handle (see StatTimeAndSize)
        const stat = check.mResult catch |err| {
            if (err == error.FileNotFound) {
                try self.MarkForDelete(engine_context, asset_id, .FileNotFound);
                continue;
            }
            return err;
        };

        //the stat worked, so the file is there: the mark it got while missing no longer applies, and neither does a load
        //that failed for want of it
        if (self.mECSManager.GetComponent(PendingDelete, asset_id)) |pending_delete| {
            if (pending_delete.mReason & AssetErrorFlags.FileNotFound != 0) try self.ForgetFailedLoads(engine_context, asset_id);
        }
        try self.UnmarkForDelete(engine_context, asset_id, .FileNotFound);

        //an edit that leaves mtime and size untouched is not detected. Catching that would mean
        //hashing every asset's full contents every frame, which is not worth it here.
        if (file_data.mLastModified.nanoseconds == stat.mtime.nanoseconds and file_data.mSize == stat.size) continue;

        const file = self.OpenFile(engine_context, file_data.mRelPath.items, file_data.mPathType) catch |err| {
            if (err == error.FileNotFound) {
                try self.MarkForDelete(engine_context, asset_id, .FileNotFound);
                continue;
            }
            return err;
        };
        defer self.CloseFile(engine_context.Io(), file);

        if (!try file_data.Eql(engine_context, file, stat)) {
            try file_data.UpdateMetaData(engine_context, file, stat);
            try self.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .FileUpdate = .{ .mAssetID = asset_id } });
        }
    }
}

/// One tracked file's stat in OnUpdate: where it is, copied out of its FileMetaData before the stats start, and what
/// its stat found
const FileCheck = struct {
    mRelPath: []const u8,
    mPathType: PathType,
    mResult: anyerror!FileTimeAndSize = error.NotChecked,
};

/// One task of OnUpdate's stats
fn StatFile(self: *AManager, engine_context: *EngineContext, check: *FileCheck) void {
    check.mResult = self.OpenFileStats(engine_context, check.mRelPath, check.mPathType);
}

/// Takes every FileChangedTag off, done at the start of OnUpdate so each lasts the one frame after its change
pub fn ClearFileChanged(self: *AManager, engine_context: *EngineContext) !void {
    if (!self.AnyFileChanged()) return;
    const changed = try self.mECSManager.GetGroup(engine_context.Scratch(), .{ .Component = FileChangedTag });
    for (changed.items) |asset_id| {
        //a tag has no value to move, so it is safe to take off now
        try self.mECSManager.RemoveComponentSync(engine_context, asset_id, ECSManagerT.ComponentInd(FileChangedTag));
    }
}

/// The project .Prj paths are relative to. Reached through the EngineContext this manager lives in, since the path
/// helpers are called without one
fn GetProject(self: *AManager) *const Project {
    const engine_context: *EngineContext = @alignCast(@fieldParentPtr("mAssetManager", self));
    return &engine_context.mProject;
}

pub fn OpenFileStats(self: *AManager, engine_context: *EngineContext, rel_path: []const u8, path_type: PathType) !FileTimeAndSize {
    const zone = Tracy.ZoneInit("AssetManager::OpenFileStats", @src());
    defer zone.Deinit();

    switch (path_type) {
        .Eng => return try PlatformUtils.StatTimeAndSize(engine_context.Io(), self.mCWD, rel_path),
        .Prj => return try PlatformUtils.StatTimeAndSize(engine_context.Io(), engine_context.mProject.GetDirectory(), rel_path),
        .Gen => return error.NoFileToOpen,
        //a whole path is opened as it is, whatever folder it is asked from
        .Abs => return try PlatformUtils.StatTimeAndSize(engine_context.Io(), self.mCWD, rel_path),
    }
}

pub fn OpenFile(self: *AManager, engine_context: *EngineContext, rel_path: []const u8, path_type: PathType) !std.Io.File {
    const zone = Tracy.ZoneInit("AssetManager::OpenFile", @src());
    defer zone.Deinit();
    switch (path_type) {
        .Eng => return try self.mCWD.openFile(engine_context.Io(), rel_path, .{}),
        .Prj => return try engine_context.mProject.GetDirectory().openFile(engine_context.Io(), rel_path, .{}),
        .Gen => unreachable,
        .Abs => return try self.mCWD.openFile(engine_context.Io(), rel_path, .{}),
    }
}

pub fn CloseFile(_: *AManager, io: std.Io, file: std.Io.File) void {
    const zone = Tracy.ZoneInit("AssetManager::CloseFile", @src());
    defer zone.Deinit();
    file.close(io);
}

pub fn GetFileStats(_: *AManager, engine_context: *EngineContext, file: std.Io.File) !std.Io.File.Stat {
    const zone = Tracy.ZoneInit("AssetManager::GetFileStats", @src());
    defer zone.Deinit();
    return try file.stat(engine_context.Io());
}

pub fn GetAbsPath(self: *AManager, allocator: std.mem.Allocator, rel_path: []const u8, path_type: PathType) ![]const u8 {
    switch (path_type) {
        .Eng => {
            return try std.fs.path.join(allocator, &[_][]const u8{ self.mCWDPath.items, rel_path });
        },
        .Prj => {
            return try self.GetProject().GetAbsPath(allocator, rel_path);
        },
        .Gen => unreachable,
        .Abs => return try allocator.dupe(u8, rel_path),
    }
}

/// Which root an absolute path (from a file dialog) is kept by: the open project's if it is inside it, else the
/// engine's if it is inside that, else none (.Abs)
pub fn PathTypeOf(self: *AManager, abs_path: []const u8) PathType {
    const project = self.GetProject();
    if (project.IsOpen() and IsInside(abs_path, project.mPath.items)) return .Prj;
    if (IsInside(abs_path, self.mCWDPath.items)) return .Eng;
    return .Abs;
}

/// `abs_path` from the root PathTypeOf picks for it, to ask for its asset by:
///     const texture = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = asset_manager.FileSourceOf(abs_path) });
/// The path is a part of `abs_path`
pub fn FileSourceOf(self: *AManager, abs_path: []const u8) FileSource {
    const path_type = self.PathTypeOf(abs_path);
    return .{ .rel_path = self.GetRelPath(abs_path, path_type), .path_type = path_type };
}

/// `abs_path` from `path_type`'s root, which it has to be inside (PathTypeOf). A part of `abs_path`
pub fn GetRelPath(self: *AManager, abs_path: []const u8, path_type: PathType) []const u8 {
    return switch (path_type) {
        .Eng => abs_path[self.mCWDPath.items.len + 1 ..],
        .Prj => self.GetProject().GetRelPath(abs_path),
        .Gen => unreachable,
        .Abs => abs_path,
    };
}

/// Whether `path` is of something inside `folder`, both absolute: a file in "C:/Games/Pong" is in "C:/Games" but not in
/// "C:/Game". Windows' paths are the same whatever their letters' case
pub fn IsInside(path: []const u8, folder: []const u8) bool {
    if (folder.len == 0 or path.len <= folder.len) return false;
    if (!std.fs.path.isSep(path[folder.len])) return false;
    const start = path[0..folder.len];
    return if (builtin.os.tag == .windows) std.ascii.eqlIgnoreCase(start, folder) else std.mem.eql(u8, start, folder);
}

//From general managers
pub const GetGroup = Core.GetGroup;

pub const SetSyncCallback = Core.SetSyncCallback;

pub const IsActiveObj = Core.IsActiveObj;

pub fn clearAndFree(self: *AManager, engine_context: *EngineContext) void {
    Core.clearAndFree(self, engine_context);
}

pub fn ProcessEvents(self: *AManager, comptime event_data: type, comptime event_category: event_data.EventCategories, engine_context: *EngineContext, callback_list: *std.DoublyLinkedList) !void {
    if (event_data == EventData) {
        var callback = EventManagerT.EventCallback{
            .mCtx = self,
            .mCallbackFn = struct {
                fn thunk(ctx: *anyopaque, ec: *EngineContext, event: *const event_data.EventT) anyerror!EventResult {
                    return @as(*AManager, @ptrCast(@alignCast(ctx))).OnManagerEvents(ec, event.*);
                }
            }.thunk,
        };
        //the node is ours, but the list belongs to the caller, so unlink again on the way out
        callback_list.append(&callback.mNode);
        defer callback_list.remove(&callback.mNode);

        try self.mEventManager.ProcessCategory(event_category, engine_context, callback_list.*);
        self.mEventManager.ClearCategory(engine_context.Keep(), event_category, .ClearRetainingCapacity);
    } else {
        std.log.err("AManager.ProcessEvents does not currently handle processing events of type {s}", .{@typeName(event_data)});
    }
}

/// Runs the asset destroys queued this frame: the manager events hand each dead asset to the ECS
/// as a destroy, then the ECS events actually free it.
pub fn ProcessDestroyedAssets(self: *AManager, engine_context: *EngineContext) !void {
    try self.SweepPendingDeletes(engine_context);
    var callback_list: std.DoublyLinkedList = .{};
    try self.ProcessEvents(EventData, .EndOfFrame, engine_context, &callback_list);
    try self.mECSManager.ProcessEvents(engine_context);
}

pub fn OnManagerEvents(self: *AManager, engine_context: *EngineContext, event: EventData.EventT) anyerror!EventManager.EventResult {
    switch (event) {
        .FileUpdate => |e| {
            inline for (AssetComponents.FileUpdateList) |comp_type| {
                if (self.mECSManager.HasComponent(comp_type, e.mAssetID)) {
                    try self.mECSManager.RemoveComponent(engine_context, e.mAssetID, ECSManagerT.ComponentInd(comp_type));
                }
            }
            //new contents get a fresh try
            try self.ForgetFailedLoads(engine_context, e.mAssetID);
            //a load going on may have read the old ones, so it goes again once it ends. One not started will read the new
            if (self.mECSManager.GetComponent(LoadingComponent, e.mAssetID)) |loading| {
                var next = loading.mFirst;
                while (next) |job| : (next = job.mNext) {
                    if (!job.IsWaiting()) job.mStale = true;
                }
            }
            //what stays in use until the new contents are loaded. A script or data file is ScriptsProcessor's to build again
            inline for (AssetComponentsList) |asset_type| {
                if (comptime !@hasDecl(asset_type, "StaysInUse")) continue;
                if (self.IsLoaded(asset_type, e.mAssetID)) try self.Reload(engine_context, asset_type, e.mAssetID, false);
            }
            //for the next frame, so what was built from the old contents can catch up (see FileChangedTag)
            if (!self.mECSManager.HasComponent(FileChangedTag, e.mAssetID)) {
                _ = try self.mECSManager.AddComponentSync(engine_context, e.mAssetID, FileChangedTag{});
            }
        },
        .ToDestroyAsset => |e| {
            //queued earlier this frame and taken up again since (or already gone)
            if (!self.mECSManager.IsActiveEntity(e.mAssetID)) return .Continue;
            if (@atomicLoad(usize, &self.mECSManager.GetComponent(AssetMetaData, e.mAssetID).?.mRefs, .monotonic) != 0) return .Continue;
            //destroying it now would wait for its load to stop. It ends by itself, thrown away (FinishLoad), and the asset
            //is queued to go again every frame until then
            if (self.mECSManager.HasComponent(LoadingComponent, e.mAssetID)) return .Continue;
            const file_data = self.mECSManager.GetComponent(FileMetaData, e.mAssetID).?;
            const abs_path = try self.GetAbsPath(engine_context.Scratch(), file_data.mRelPath.items, file_data.mPathType);
            const asset_hash = ComputePathHash(abs_path);
            self.RemoveUUID(asset_hash);
            try self.mECSManager.DestroyEntity(engine_context, e.mAssetID);
        },
        .Default => unreachable,
    }
    return .Continue;
}

pub const AddUUID = Core.AddUUID;

pub const RemoveUUID = Core.RemoveUUID;

pub const GetWorldID = Core.GetWorldID;

fn CreateAssetFile(self: *AManager, engine_context: *EngineContext, file_source: FileSource) !AssetHandle.Type {
    const zone = Tracy.ZoneInit("AssetManager::CreateAssetFile", @src());
    defer zone.Deinit();

    //the path is its FileMetaData's, which frees it
    const keep_allocator = self.mECSManager.KeepFor(FileMetaData);

    const new_asset_id = try self.mECSManager.CreateEntity();

    _ = try self.mECSManager.AddComponentSync(engine_context, new_asset_id, AssetMetaData{ .mRefs = 0 });

    var file_meta_data = FileMetaData{
        .mPathType = file_source.path_type,
    };
    _ = try file_meta_data.mRelPath.print(keep_allocator, "{s}", .{file_source.rel_path});
    const new_file_data = try self.mECSManager.AddComponentSync(engine_context, new_asset_id, file_meta_data);
    if (HasNoFile(file_source.rel_path)) return new_asset_id;

    const file = try self.OpenFile(engine_context, file_source.rel_path, file_source.path_type);
    defer self.CloseFile(engine_context.Io(), file);
    //nothing watches a packaged game's files (GameProgram never calls OnUpdate), so it only has to be there
    if (game_build_options.packaged_game) return new_asset_id;
    const fstats = try file.stat(engine_context.Io());

    try new_file_data.UpdateMetaData(engine_context, file, .{ .mtime = fstats.mtime, .size = fstats.size });

    return new_asset_id;
}

fn CreateAssetGen(self: *AManager, engine_context: *EngineContext) !AssetHandle.Type {
    const zone = Tracy.ZoneInit("AssetManager::CreateAssetGen", @src());
    defer zone.Deinit();

    const new_asset_id = try self.mECSManager.CreateEntity();

    _ = try self.mECSManager.AddComponentSync(engine_context, new_asset_id, AssetMetaData{ .mRefs = 0 });
    _ = try self.mECSManager.AddComponentSync(engine_context, new_asset_id, GenMetaData{});

    return new_asset_id;
}

fn ComputePathHash(path: []const u8) u64 {
    var hasher = std.hash.Fnv1a_64.init();
    hasher.update(path);
    return hasher.final();
}

/// Whether an asset type has a stand-in (GetDefaultAsset)
fn HasDefault(comptime asset_type: type) bool {
    return switch (asset_type) {
        FileMetaData, Texture2D, TextAsset, AudioAsset, EnumAsset, SpriteAnimAsset => true,
        else => false,
    };
}

/// What stands in for an asset of `asset_type` that can't be had. A texture, font or sound is the held default (Setup),
/// read again if a change to its file unloaded it; the empty stand-in if there is none, or it can't be read either
fn GetDefaultAsset(self: *AManager, engine_context: *EngineContext, asset_type: type) anyerror!*asset_type {
    if (asset_type == FileMetaData) {
        return &self._internal.DefaultFileMetaData;
    } else if (asset_type == Texture2D or asset_type == TextAsset or asset_type == AudioAsset) {
        const stand_in = switch (asset_type) {
            Texture2D => &self._internal.DefaultTexture2D,
            TextAsset => &self._internal.DefaultTextAsset,
            AudioAsset => &self._internal.DefaultAudioAsset,
            else => unreachable,
        };
        const held = self.HeldDefault(asset_type).* orelse return stand_in;
        if (self.mECSManager.GetComponentMut(asset_type, held.mID)) |asset| return asset;
        //a failed read lands back here, finds the mark and takes the stand-in, so this reads it at most once
        if (self.HasLoadFailed(asset_type, held.mID)) return stand_in;
        return try self.GetAsset(engine_context, asset_type, held.mID, .Now);
    } else if (asset_type == EnumAsset) {
        return &self._internal.DefaultEnumAsset;
    } else if (asset_type == SpriteAnimAsset) {
        return &self._internal.DefaultSpriteAnimAsset;
    } else {
        //not every asset type has a stand-in; those just fail the load instead. Why it couldn't be loaded is logged already
        std.log.warn("No default asset available for asset type {s}", .{@typeName(asset_type)});
        return error.NoDefaultAsset;
    }
}

/// Forgets that the asset couldn't be loaded, so the next GetAsset tries again
fn ForgetFailedLoads(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type) !void {
    if (!self.mECSManager.HasComponent(LoadFailedComponent, asset_id)) return;
    try self.mECSManager.RemoveComponentSync(engine_context, asset_id, ECSManagerT.ComponentInd(LoadFailedComponent));
}

/// Once a frame, at its end, once the objects deleted this frame have let go of their handles: an asset nothing holds a
/// handle to is marked for deletion, and one held again is unmarked. Then every asset marked longer than the grace
/// period (ASSET_DELETE_TIMEOUT_NS) that nothing holds is queued to be destroyed (a held one whose file is missing waits
/// for its file or for its holders to let go), which lets go of what it holds (a texture's atlas slot).
/// The grace period lets the next scene take up an asset the last one let go of without reading it again
fn SweepPendingDeletes(self: *AManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("AssetManager::SweepPendingDeletes", @src());
    defer zone.Deinit();
    const scratch_allocator = engine_context.Scratch();

    //file assets only: destroying one takes it out of the map by its file's path
    const assets = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = FileMetaData });
    for (assets.items) |asset_id| {
        const meta_data = self.mECSManager.GetComponent(AssetMetaData, asset_id) orelse continue;
        const refs = @atomicLoad(usize, &meta_data.mRefs, .monotonic);
        if (refs == 0) {
            try self.MarkForDelete(engine_context, asset_id, .Unreferenced);
        } else {
            try self.UnmarkForDelete(engine_context, asset_id, .Unreferenced);
        }
    }

    //asked of the ECS rather than kept in a side map, so the mark cannot outlive the asset: a
    //destroyed asset takes its PendingDelete with it instead of leaving an entry that re-queues
    //ToDestroyAsset every frame against a dead (or worse, recycled) id
    const pending = try self.mECSManager.GetGroup(scratch_allocator, .{ .Component = PendingDelete });
    const t1 = std.Io.Timestamp.now(engine_context.Io(), .awake);
    for (pending.items) |asset_id| {
        const pending_delete = self.mECSManager.GetComponent(PendingDelete, asset_id).?;

        //TODO: here I can add different things to see if I can possibly recover the file based on its different reasons

        //an asset something still holds a handle to stays, whatever else is wrong with it (its file gone): a file put
        //back is picked up again, and destroying it would leave the holders with a handle to nothing
        if (@atomicLoad(usize, &self.mECSManager.GetComponent(AssetMetaData, asset_id).?.mRefs, .monotonic) != 0) continue;

        const duration = pending_delete.mTime.durationTo(t1);
        const ns = duration.toNanoseconds();
        if (ns > ASSET_DELETE_TIMEOUT_NS) {
            try self.mEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .ToDestroyAsset = .{ .mAssetID = asset_id } });
        }
    }
}

fn MarkForDelete(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type, reason: AssetErrorFlags.Reason) !void {
    const error_flags = AssetErrorFlags.Of(reason);

    //already marked: add the reason and leave mTime alone, so the grace period runs from the first
    //thing that went wrong rather than restarting on every later one
    if (self.mECSManager.GetComponentMut(PendingDelete, asset_id)) |pending_delete| {
        pending_delete.mReason |= error_flags;
        return;
    }

    _ = try self.mECSManager.AddComponentSync(engine_context, asset_id, PendingDelete{
        .mReason = error_flags,
        .mTime = std.Io.Timestamp.now(engine_context.Io(), .awake),
    });
}

/// Called when a reason an asset was marked for no longer holds: its file turns out to be fine after all, so a file that
/// only briefly went missing (an editor saving by rename, say) is not destroyed a second later, or something holds it
/// again. The mark goes once no reason is left
fn UnmarkForDelete(self: *AManager, engine_context: *EngineContext, asset_id: AssetHandle.Type, reason: AssetErrorFlags.Reason) !void {
    const pending_delete = self.mECSManager.GetComponentMut(PendingDelete, asset_id) orelse return;
    pending_delete.mReason &= ~AssetErrorFlags.Of(reason);
    if (pending_delete.mReason != 0) return;
    try self.mECSManager.RemoveComponentSync(engine_context, asset_id, ECSManagerT.ComponentInd(PendingDelete));
}

fn _ValidateAssetType(asset_type: type) void {
    comptime var is_valid = false;

    inline for (AssetComponentsList) |c| {
        if (asset_type == c) {
            is_valid = true;
        }
    }

    if (is_valid == false) {
        @compileError(std.fmt.comptimePrint("Invalid asset type: {s}", @typeName(asset_type)));
    }
}
