//! One asset being loaded in the background (async loading plan, .claude/notes/async-loading-plan.md). A load has two
//! halves, which an asset type that loads this way declares:
//!     /// The slow part, on one of the engine's shared threads: reading, decoding, compiling. Fills in `self`
//!     pub fn Prepare(self: *T, load: *const LoadJob.Context) !void
//!     /// The quick part, on the main thread, once Prepare is done: what needs the rest of the engine
//!     pub fn Finish(self: *T, engine_context: *EngineContext, load: *const LoadJob.Context) !void
//! and, if some of its files have nothing slow to do, which are then loaded when they are asked for:
//!     pub fn NothingToPrepare(engine_context: *EngineContext, rel_path: []const u8) bool
//! and, if a loaded one stays in use while its changed file is loaded again (AManager.Reload), one of these. The first is
//! for one that can simply be exchanged for the new one, which is finished first; it stays if that can't be loaded:
//!     pub const StaysInUse = true;
//!     /// Puts the new one in its place itself, in place of Finish, or carries on without if its Prepare failed (`failure`)
//!     pub fn Replace(self: *T, engine_context: *EngineContext, load: *const LoadJob.Context, failure: ?anyerror) !void
//! and with either, if every one of its kind being loaded again has to take its place at once (AManager.FinishLoads):
//!     pub const ReplacedTogether = true;
//! The asset is filled in here, outside the asset ECS: a component moves in memory when another is added or removed, and
//! having the component is what says an asset is loaded. The main thread moves it in once it is finished.
//! The asset needs no lock: the main thread makes the job and starts it (Io.async), only the thread running it touches the
//! asset meanwhile, and the main thread only touches it again once it is Done.
//! A half that fails returns error.AssetInitFailed once it has logged why, or any other error, which is logged for it.
//! T.Deinit has to manage an asset only partly made: one whose Prepare failed, or whose Finish never ran.
//! Which jobs there are is for the asset manager, which holds each in its asset's LoadingComponent
const LoadJob = @This();

const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const Tracy = @import("../Core/Tracy.zig");
const LoadOption = @import("AManager.zig").LoadOption;

/// What Prepare gets to work with, and all it may use besides its own asset. Not the engine's Scratch, which is emptied
/// at the end of every pass of the loop while a load goes on for many, and not EngineContext.Io, which asks after the
/// main thread's open transaction
pub const Context = struct {
    /// The asset's file, whole and as it is known to the asset manager. Both the job's own copies
    AbsPath: []const u8,
    RelPath: []const u8,
    /// For files, processes and waiting. A call can return error.Canceled, when the engine is closing: pass it on
    Io: std.Io,
    /// For what the asset holds once it is loaded, which its Deinit frees: its array's (AManager.KeepFor)
    Keep: std.mem.Allocator,
    /// For what is only needed while loading: all of it goes with the job
    Arena: std.mem.Allocator,
    /// When the load was started, by the clock files are dated with: a file changed since may not have been read as it is now
    Started: std.Io.Timestamp,
    /// The open project's folder, null with none open, and the environment programs are run in
    ProjectPath: ?[]const u8,
    Environ: std.process.Environ,

    /// For doing a Prepare's work on the main thread instead, within a pass of the loop
    pub fn OnMainThread(engine_context: *EngineContext, abs_path: []const u8, rel_path: []const u8, keep_allocator: std.mem.Allocator) Context {
        return .{
            .AbsPath = abs_path,
            .RelPath = rel_path,
            .Io = engine_context.Io(),
            .Keep = keep_allocator,
            .Arena = engine_context.Scratch(),
            .Started = .now(engine_context.Io(), .real),
            .ProjectPath = if (engine_context.mProject.IsOpen()) engine_context.mProject.mPath.items else null,
            .Environ = engine_context.mEnviron,
        };
    }

    /// All of the asset's file, in Arena
    pub fn ReadFile(self: *const Context) ![]u8 {
        const file = try std.Io.Dir.cwd().openFile(self.Io, self.AbsPath, .{});
        defer file.close(self.Io);
        var reader = file.reader(self.Io, &.{});
        return try reader.interface.allocRemaining(self.Arena, .unlimited);
    }
};

/// Whether a loaded asset of a type stays in use while its changed file is loaded again
pub fn StaysInUse(comptime asset_type: type) bool {
    return @hasDecl(asset_type, "Replace") or @hasDecl(asset_type, "StaysInUse");
}

/// How one asset type is loaded, with the type erased. The asset manager has one for each type that loads in the background
/// (AManager.mLoaders), filled in by the engine: a script DLL asking for an asset has code of its own for all this, which
/// must not be what is running on another thread when the DLL goes
pub const Loader = struct {
    mTypeName: []const u8,
    /// An empty asset, from `allocator`
    mMake: *const fn (allocator: std.mem.Allocator) std.mem.Allocator.Error!*anyopaque,
    mPrepare: *const fn (asset: *anyopaque, load: *const Context) anyerror!void,
    mFinish: *const fn (asset: *anyopaque, engine_context: *EngineContext, load: *const Context) anyerror!void,
    /// Puts `prepared` in the place of the one in use, leaving what is to be dropped in it. Null for a type whose changed
    /// file unloads it instead
    mReplace: ?*const fn (prepared: *anyopaque, engine_context: *EngineContext, asset_id: u32, load: *const Context, failure: ?anyerror) anyerror!void,
    mReplacedTogether: bool,
    mNothingToPrepare: *const fn (engine_context: *EngineContext, rel_path: []const u8) bool,
    /// Moves the asset into the asset ECS, onto `asset_id`
    mAdd: *const fn (asset: *anyopaque, engine_context: *EngineContext, asset_id: u32) anyerror!void,
    /// Deinitializes one that never gets there
    mDrop: *const fn (asset: *anyopaque, engine_context: *EngineContext) void,
    /// Gives back what mMake took
    mFree: *const fn (asset: *anyopaque, allocator: std.mem.Allocator) void,
    /// The Keep of the type's array (Context.Keep)
    mKeepFor: *const fn (engine_context: *EngineContext) std.mem.Allocator,
    /// The engine's own Start and Create
    mStart: *const fn (job: *LoadJob, engine_context: *EngineContext) void = &Start,
    mCreate: *const fn (loader: *const Loader, engine_context: *EngineContext, kind: usize, abs_path: []const u8, rel_path: []const u8) anyerror!*LoadJob = &Create,

    pub fn Of(comptime asset_type: type) Loader {
        const fns = struct {
            fn Make(allocator: std.mem.Allocator) std.mem.Allocator.Error!*anyopaque {
                const asset = try allocator.create(asset_type);
                asset.* = .{};
                return asset;
            }
            fn Prepare(asset: *anyopaque, load: *const Context) anyerror!void {
                const zone = Tracy.ZoneInit("LoadJob::Prepare", @src());
                defer zone.Deinit();
                zone.Text(load.RelPath);
                try Typed(asset).Prepare(load);
            }
            fn Finish(asset: *anyopaque, engine_context: *EngineContext, load: *const Context) anyerror!void {
                try Typed(asset).Finish(engine_context, load);
            }
            fn Replace(prepared: *anyopaque, engine_context: *EngineContext, asset_id: u32, load: *const Context, failure: ?anyerror) anyerror!void {
                const current = engine_context.mAssetManager.GetLoadedAsset(asset_type, asset_id) orelse return;
                if (@hasDecl(asset_type, "Replace")) return try current.Replace(engine_context, load, failure);
                var failed = failure;
                if (failed == null) Typed(prepared).Finish(engine_context, load) catch |err| {
                    failed = err;
                };
                if (failed) |err| {
                    std.log.err("{s} changed but can't be loaded as it is now ({s}), so the version from before stays in use", .{ load.RelPath, @errorName(err) });
                    return;
                }
                std.mem.swap(asset_type, current, Typed(prepared));
            }
            fn NothingToPrepare(engine_context: *EngineContext, rel_path: []const u8) bool {
                return if (@hasDecl(asset_type, "NothingToPrepare")) asset_type.NothingToPrepare(engine_context, rel_path) else false;
            }
            fn Add(asset: *anyopaque, engine_context: *EngineContext, asset_id: u32) anyerror!void {
                _ = try engine_context.mAssetManager.mECSManager.AddComponentSync(engine_context, asset_id, Typed(asset).*);
            }
            fn Drop(asset: *anyopaque, engine_context: *EngineContext) void {
                Typed(asset).Deinit(engine_context, engine_context.mAssetManager.KeepFor(asset_type));
            }
            fn Free(asset: *anyopaque, allocator: std.mem.Allocator) void {
                allocator.destroy(Typed(asset));
            }
            fn KeepFor(engine_context: *EngineContext) std.mem.Allocator {
                return engine_context.mAssetManager.KeepFor(asset_type);
            }
            fn Typed(asset: *anyopaque) *asset_type {
                return @ptrCast(@alignCast(asset));
            }
        };
        return .{
            .mTypeName = Tracy.ShortTypeName(asset_type),
            .mMake = &fns.Make,
            .mPrepare = &fns.Prepare,
            .mFinish = &fns.Finish,
            .mReplace = if (StaysInUse(asset_type)) &fns.Replace else null,
            .mReplacedTogether = @hasDecl(asset_type, "ReplacedTogether"),
            .mNothingToPrepare = &fns.NothingToPrepare,
            .mAdd = &fns.Add,
            .mDrop = &fns.Drop,
            .mFree = &fns.Free,
            .mKeepFor = &fns.KeepFor,
        };
    }
};

pub const State = enum(u8) {
    /// for a thread to get to it
    Waiting,
    /// in Prepare
    Running,
    /// Prepare has returned: the asset is the main thread's again
    Done,
};

mLoader: *const Loader,
/// Which asset type is being loaded, its place in AManager.mLoaders: one file can be loaded as several at once
mKind: usize,
/// The asset being filled in
mAsset: *anyopaque,
/// Where Context.Arena takes from, and the paths are
mArena: std.heap.ArenaAllocator,
mContext: Context,
/// How far it is, set by the thread running it
mState: std.atomic.Value(State) = .init(.Waiting),
/// Nothing needs it any more, so if it hasn't started, there is nothing to do. The main thread's to set
mUnwanted: std.atomic.Value(bool) = .init(false),
/// Its job on the engine's Io, once started
mFuture: ?std.Io.Future(void) = null,
/// Why Prepare failed, null if it didn't. The main thread's once Done
mError: ?anyerror = null,
/// How soon it is needed, the soonest of everyone who asked. Only the main thread's
mOption: LoadOption = .WhenReady,
/// Its file changed after it started, so what it read may be the old contents: it is thrown away and loaded again.
/// Only the main thread's
mStale: bool = false,
/// The asset is loaded and in use, and this is its changed file being loaded again (AManager.Reload)
mReplaces: bool = false,
/// Another kind the same file is being loaded as (LoadingComponent.mFirst)
mNext: ?*LoadJob = null,

/// A job for the file at `abs_path`, not started. Called through Loader.mCreate
fn Create(loader: *const Loader, engine_context: *EngineContext, kind: usize, abs_path: []const u8, rel_path: []const u8) anyerror!*LoadJob {
    const keep_allocator = engine_context.Keep();
    const self = try keep_allocator.create(LoadJob);
    errdefer keep_allocator.destroy(self);
    self.* = .{
        .mLoader = loader,
        .mKind = kind,
        .mAsset = undefined,
        .mArena = std.heap.ArenaAllocator.init(keep_allocator),
        .mContext = undefined,
    };
    errdefer self.mArena.deinit();
    //from the job's own arena now that the job is where it stays
    const arena = self.mArena.allocator();
    self.mContext = .{
        .AbsPath = try arena.dupe(u8, abs_path),
        .RelPath = try arena.dupe(u8, rel_path),
        .Io = engine_context.mJobPool.mIo orelse engine_context.Io(),
        .Keep = loader.mKeepFor(engine_context),
        .Arena = arena,
        .Started = .now(engine_context.Io(), .real),
        .ProjectPath = if (engine_context.mProject.IsOpen()) try arena.dupe(u8, engine_context.mProject.mPath.items) else null,
        .Environ = engine_context.mEnviron,
    };
    self.mAsset = try loader.mMake(keep_allocator);
    return self;
}

/// Starts it on the engine's threads: done when this returns if there are none, or nothing for them to do. Called through
/// Loader.mStart
fn Start(self: *LoadJob, engine_context: *EngineContext) void {
    if (self.mLoader.mNothingToPrepare(engine_context, self.mContext.RelPath)) {
        self.mState.store(.Done, .monotonic);
        return;
    }
    self.mFuture = engine_context.Io().async(Run, .{self});
}

fn Run(self: *LoadJob) void {
    self.mState.store(.Running, .monotonic);
    if (!self.mUnwanted.load(.acquire)) {
        self.mLoader.mPrepare(self.mAsset, &self.mContext) catch |err| {
            self.mError = err;
        };
    }
    self.mState.store(.Done, .release);
}

/// Asked by the main thread: true once Prepare is done, and everything it wrote can be read
pub fn IsDone(self: *const LoadJob) bool {
    return self.mState.load(.acquire) == .Done;
}

/// Whether Prepare hasn't started yet
pub fn IsWaiting(self: *const LoadJob) bool {
    return self.mState.load(.monotonic) == .Waiting;
}

/// Returns once it is done, running it here if no thread has got to it
pub fn Wait(self: *LoadJob, engine_context: *EngineContext) void {
    if (self.mFuture) |*future| future.await(engine_context.Io());
}

/// Lets go of the job, and with `drop_asset` of the asset too (not once it was moved into the ECS). One still running is
/// told to stop, and waited for
pub fn Destroy(self: *LoadJob, engine_context: *EngineContext, drop_asset: bool) void {
    self.mUnwanted.store(true, .release);
    if (self.mFuture) |*future| {
        if (self.IsDone()) future.await(engine_context.Io()) else future.cancel(engine_context.Io());
    }
    const keep_allocator = engine_context.Keep();
    if (drop_asset) self.mLoader.mDrop(self.mAsset, engine_context);
    self.mLoader.mFree(self.mAsset, keep_allocator);
    self.mArena.deinit();
    keep_allocator.destroy(self);
}
