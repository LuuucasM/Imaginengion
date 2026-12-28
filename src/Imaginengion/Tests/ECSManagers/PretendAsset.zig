//! Asset types only a test exe has (AComponents.ComponentsList), which load in the background (LoadJob) by reading their
//! file, and which a test can hold up part way and make fail. Not a test file itself, see AsyncLoadTests.zig
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const LoadJob = @import("../../ECSManagers/LoadJob.zig");

/// Two, for one file being loaded as two kinds at once
pub const One = PretendAsset("PretendOne");
pub const Two = PretendAsset("PretendTwo");
pub const ALL = [_]type{ One, Two, Swapped };

fn PretendAsset(comptime name: []const u8) type {
    return struct {
        const Self = @This();

        pub const Name: []const u8 = name;
        pub const StaysInUse = true;

        /// What the tests set and look at, by any thread
        pub var gHold: std.atomic.Value(bool) = .init(false);
        /// Held up only until a Two has been prepared
        pub var gReleasedByTwo: std.atomic.Value(bool) = .init(false);
        /// How long a Prepare takes at least
        pub var gMilliseconds: std.atomic.Value(u32) = .init(0);
        pub var gFailPrepare: std.atomic.Value(bool) = .init(false);
        pub var gFailFinish: std.atomic.Value(bool) = .init(false);
        /// How many times each half has started, and how many Prepares were told to stop
        pub var gPrepares: std.atomic.Value(u32) = .init(0);
        pub var gFinishes: std.atomic.Value(u32) = .init(0);
        pub var gCanceled: std.atomic.Value(u32) = .init(0);
        /// The thread the last Prepare ran on
        pub var gThread: std.atomic.Value(std.Thread.Id) = .init(0);

        /// The file's text, there once it is loaded
        mText: std.ArrayList(u8) = .empty,
        mFinished: bool = false,

        pub fn Reset() void {
            gHold.store(false, .release);
            gReleasedByTwo.store(false, .release);
            gMilliseconds.store(0, .release);
            gFailPrepare.store(false, .release);
            gFailFinish.store(false, .release);
            gPrepares.store(0, .release);
            gFinishes.store(0, .release);
            gCanceled.store(0, .release);
        }

        pub fn Prepare(self: *Self, load: *const LoadJob.Context) !void {
            gThread.store(std.Thread.getCurrentId(), .release);
            _ = gPrepares.fetchAdd(1, .acq_rel);
            //what it takes before it is held up has to be let go of if it never gets further
            try self.mText.appendSlice(load.Keep, "read: ");
            BeHeldUp(load.Io) catch |err| {
                _ = gCanceled.fetchAdd(1, .acq_rel);
                return err;
            };
            if (gFailPrepare.load(.acquire)) return error.AssetInitFailed;
            try self.mText.appendSlice(load.Keep, try load.ReadFile());
        }

        fn BeHeldUp(io: std.Io) !void {
            try io.sleep(.fromMilliseconds(gMilliseconds.load(.acquire)), .awake);
            while (gHold.load(.acquire) and !(gReleasedByTwo.load(.acquire) and Two.gPrepares.load(.acquire) != 0)) {
                try io.sleep(.fromMilliseconds(1), .awake);
            }
        }

        pub fn Finish(self: *Self, _: *EngineContext, _: *const LoadJob.Context) !void {
            _ = gFinishes.fetchAdd(1, .acq_rel);
            if (gFailFinish.load(.acquire)) return error.AssetInitFailed;
            self.mFinished = true;
        }

        pub fn Deinit(self: *Self, _: *EngineContext, keep_allocator: std.mem.Allocator) void {
            self.mText.deinit(keep_allocator);
        }
    };
}

/// One that stays in use while its file is loaded again and is replaced together with the others, as a script is. Loading a file that says
/// "slow" is held up by gHold, and one that says "broken" fails
pub const Swapped = struct {
    pub const Name: []const u8 = "PretendSwapped";
    pub const ReplacedTogether = true;

    pub var gHold: std.atomic.Value(bool) = .init(false);
    pub var gPrepares: std.atomic.Value(u32) = .init(0);

    mText: std.ArrayList(u8) = .empty,
    /// How often it was replaced, and how often it was told it couldn't be
    mReplaced: u32 = 0,
    mFailed: u32 = 0,

    pub fn Reset() void {
        gHold.store(false, .release);
        gPrepares.store(0, .release);
    }

    pub fn Prepare(_: *Swapped, load: *const LoadJob.Context) !void {
        _ = gPrepares.fetchAdd(1, .acq_rel);
        const text = try load.ReadFile();
        while (std.mem.startsWith(u8, text, "slow") and gHold.load(.acquire)) try load.Io.sleep(.fromMilliseconds(1), .awake);
        if (std.mem.startsWith(u8, text, "broken")) return error.AssetInitFailed;
    }

    pub fn Finish(self: *Swapped, engine_context: *EngineContext, load: *const LoadJob.Context) !void {
        self.mText.clearRetainingCapacity();
        try self.mText.appendSlice(engine_context.mAssetManager.KeepFor(Swapped), try load.ReadFile());
    }

    pub fn Replace(self: *Swapped, engine_context: *EngineContext, load: *const LoadJob.Context, failure: ?anyerror) !void {
        if (failure != null) {
            self.mFailed += 1;
            return;
        }
        try self.Finish(engine_context, load);
        self.mReplaced += 1;
    }

    pub fn Deinit(self: *Swapped, _: *EngineContext, keep_allocator: std.mem.Allocator) void {
        self.mText.deinit(keep_allocator);
    }
};
