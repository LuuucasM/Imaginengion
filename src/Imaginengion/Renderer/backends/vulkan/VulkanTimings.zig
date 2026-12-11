//! The GPU's own times for its work, for the Profiler's GPU tree (Profiler.gGPU). While that profiler runs, a frame has
//! a timestamp written where each piece of its work starts and where it ends: the frame itself, uploads, each render
//! (named by whoever asked for it, on its target's world), each render's layer passes and their kernels, the move
//! handles, the present. The GPU writes one once everything before it is done (ALL_COMMANDS), and as each kernel already
//! waits for the one before, that adds no waiting. Once the GPU is done with the frame (BeginFrame, when the frame comes
//! round again) its times are read without waiting and given to the profiler as zones (Profiler.BeginAt/EndAt), a
//! rendered frame a pass of that profiler's loop.
//!
//! The present takes as long as the window image takes to be free as well, which with vsync can be most of a frame.
//!
//! A frame has room for MAX_STAMPS timestamps; past them the rest of its pieces aren't timed, only counted (Missed). A
//! GPU whose queue has no clock (timestampValidBits 0) times nothing.
const std = @import("std");
const Profiler = @import("../../../Core/Profiler.zig");
const Backend = @import("../../Backend.zig");
const PassPlan = @import("../../PassPlan.zig");
const VulkanDevice = @import("VulkanDevice.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanTimings = @This();

/// The most timestamps a frame writes, two a piece
pub const MAX_STAMPS = 1024;
/// The most pieces open inside each other: a frame, a render, a pass, a kernel
const MAX_DEPTH = 8;
/// The most frames in flight it has room for
const MAX_FRAMES = 4;

/// A piece of a frame's work that isn't a render or a kernel
pub const Piece = enum {
    Frame,
    /// what new images need before they're read: uploads copied in, first clears (VulkanTextures.Flush)
    Uploads,
    OverlayPass,
    GamePass,
    /// the editor's move handles, painted over the render before
    Handles,
    /// the picture into the window image
    Present,

    fn Name(self: Piece) [:0]const u8 {
        return switch (self) {
            .Frame => "GPU frame",
            .Uploads => "Uploads",
            .OverlayPass => "Overlay pass",
            .GamePass => "Game pass",
            .Handles => "Move handles",
            .Present => "Present",
        };
    }
};

fn KernelName(kernel: PassPlan.Kernel) [:0]const u8 {
    return switch (kernel) {
        .First => "First",
        .FindNext => "Find next",
        .ColorNext => "Color next",
        .Overflow => "Overflow",
    };
}

//a profiler node is told apart by its site, so each kind of piece has one, the same every frame
var piece_sites = SitesOf(Piece, Piece.Name);
var render_sites = SitesOf(Backend.RenderName, Backend.RenderName.Title);
var kernel_sites = SitesOf(PassPlan.Kernel, KernelName);

fn SitesOf(comptime E: type, comptime name: fn (E) [:0]const u8) std.EnumArray(E, Profiler.Site) {
    var sites: std.EnumArray(E, Profiler.Site) = undefined;
    inline for (comptime std.enums.values(E)) |value| sites.set(value, .{ .mName = name(value) });
    return sites;
}

/// What one timestamp marks: a piece starting (its site, and the world it runs on), or the piece begun last ending
pub const Mark = struct {
    /// null for an end
    Site: ?*Profiler.Site,
    World: Profiler.World = Profiler.NO_WORLD,
};

/// One frame's marks, a timestamp each in the order they're written. The part of timing that needs no GPU
pub const Stamps = struct {
    mMarks: [MAX_STAMPS]Mark = undefined,
    mCount: u32 = 0,
    /// pieces begun with no room left, not timed
    mMissed: u32 = 0,
    /// whether each piece open got a timestamp, innermost last
    mOpen: [MAX_DEPTH]bool = undefined,
    mDepth: u32 = 0,
    /// how many of those open did: room is kept for their ends
    mOpenTimed: u32 = 0,
    /// the world pieces begun now run on
    mWorld: Profiler.World = Profiler.NO_WORLD,

    pub fn Reset(self: *Stamps) void {
        self.mCount = 0;
        self.mMissed = 0;
        self.mDepth = 0;
        self.mOpenTimed = 0;
        self.mWorld = Profiler.NO_WORLD;
    }

    /// A piece at `site` begins: the index of its timestamp, null when there is no room left for it and its end. Every
    /// piece inside one that wasn't timed isn't either, as the room only gets less
    pub fn Begin(self: *Stamps, site: *Profiler.Site) ?u32 {
        std.debug.assert(self.mDepth < MAX_DEPTH);
        const timed = self.mCount + 2 + self.mOpenTimed <= MAX_STAMPS;
        self.mOpen[self.mDepth] = timed;
        self.mDepth += 1;
        if (!timed) {
            self.mMissed += 1;
            return null;
        }
        self.mOpenTimed += 1;
        return self.Add(.{ .Site = site, .World = self.mWorld });
    }

    /// The piece begun last ends: the index of its timestamp, null when its start had none
    pub fn End(self: *Stamps) ?u32 {
        std.debug.assert(self.mDepth > 0);
        self.mDepth -= 1;
        if (!self.mOpen[self.mDepth]) return null;
        self.mOpenTimed -= 1;
        return self.Add(.{ .Site = null });
    }

    fn Add(self: *Stamps, mark: Mark) u32 {
        const index = self.mCount;
        self.mMarks[index] = mark;
        self.mCount += 1;
        return index;
    }

    /// Gives the pieces to `profiler` as zones, then ends a pass of its loop. `ticks` are their timestamps, one a mark, in
    /// the GPU's ticks of `period` nanoseconds, of which only the low `bits` count (the clock wraps past them)
    pub fn Replay(self: *const Stamps, ticks: []const u64, period: f32, bits: u32, profiler: *Profiler) void {
        std.debug.assert(ticks.len == self.mCount);
        if (ticks.len == 0) return;
        const mask: u64 = if (bits >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(bits)) - 1;
        for (self.mMarks[0..self.mCount], ticks) |mark, tick| {
            //counted from the first, so a clock that wrapped in between still counts up
            const at: u64 = @intFromFloat(@as(f64, @floatFromInt((tick -% ticks[0]) & mask)) * period);
            if (mark.Site) |site| {
                const outer = profiler.EnterWorld(mark.World);
                defer profiler.LeaveWorld(outer);
                //not measuring (stopped, another thread): then none of them are
                if (!profiler.BeginAt(site, at)) return;
            } else profiler.EndAt(at);
        }
        profiler.EndLoop();
    }
};

const Frame = struct {
    mPool: c.VkQueryPool = null,
    mStamps: Stamps = .{},
};

mDevice: *const VulkanDevice = undefined,
mFrames: [MAX_FRAMES]Frame = @splat(.{}),
mFrameCount: u32 = 0,
/// The frame whose work is being timed, null while it isn't
mRecording: ?u32 = null,
/// One frame's timestamps, read into here
mTicks: [MAX_STAMPS]u64 = undefined,
/// Pieces of the last frame read that weren't timed, the frame out of timestamps
mLastMissed: u32 = 0,

/// No query pools on a GPU whose queue has no clock: nothing is timed
pub fn Init(self: *VulkanTimings, device: *const VulkanDevice, frame_count: u32) !void {
    std.debug.assert(frame_count <= MAX_FRAMES);
    self.mDevice = device;
    self.mFrameCount = frame_count;
    if (device.mTimestampBits == 0) {
        std.log.info("Vulkan: this GPU's queue has no clock, so GPU times aren't measured", .{});
        return;
    }
    const pool_info = c.VkQueryPoolCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
        .queryType = c.VK_QUERY_TYPE_TIMESTAMP,
        .queryCount = MAX_STAMPS,
    };
    for (self.mFrames[0..frame_count]) |*frame| {
        try Vk.Check(device.mFns.vkCreateQueryPool(device.mDevice, &pool_info, null, &frame.mPool), "making a frame's timestamps");
        device.SetName(c.VK_OBJECT_TYPE_QUERY_POOL, frame.mPool, "Frame timestamps");
    }
}

/// After the GPU is done with every frame
pub fn Deinit(self: *VulkanTimings) void {
    for (self.mFrames[0..self.mFrameCount]) |*frame| {
        if (frame.mPool != null) self.mDevice.mFns.vkDestroyQueryPool(self.mDevice.mDevice, frame.mPool, null);
        frame.mPool = null;
    }
    self.mFrameCount = 0;
    self.mRecording = null;
}

/// Whether this GPU can time its work
pub fn CanTime(self: *const VulkanTimings) bool {
    return self.mFrameCount > 0 and self.mFrames[0].mPool != null;
}

/// Once the GPU is done with frame `frame`, before it is recorded again: its times given to `profiler` (Stamps.Replay),
/// without waiting, as they are all written by then
pub fn Read(self: *VulkanTimings, frame: u32, profiler: *Profiler) void {
    const slot = &self.mFrames[frame];
    const count = slot.mStamps.mCount;
    if (count == 0) return;
    //read once: the frame may not start again before the next read
    defer slot.mStamps.Reset();
    self.mLastMissed = slot.mStamps.mMissed;
    if (!profiler.IsRunning()) return;
    const device = self.mDevice;
    const read = device.mFns.vkGetQueryPoolResults(device.mDevice, slot.mPool, 0, count, count * @sizeOf(u64), &self.mTicks, @sizeOf(u64), c.VK_QUERY_RESULT_64_BIT);
    if (read != c.VK_SUCCESS) {
        Vk.Check(read, "reading a frame's timestamps") catch {};
        return;
    }
    slot.mStamps.Replay(self.mTicks[0..count], device.mProperties.limits.timestampPeriod, device.mTimestampBits, profiler);
}

/// Frame `frame` starts recording into `cmd`: its work is timed while `profiler` runs
pub fn StartFrame(self: *VulkanTimings, cmd: c.VkCommandBuffer, frame: u32, profiler: *const Profiler) void {
    self.mRecording = null;
    const slot = &self.mFrames[frame];
    if (slot.mPool == null or !profiler.IsRunning()) return;
    self.mDevice.mFns.vkCmdResetQueryPool(cmd, slot.mPool, 0, MAX_STAMPS);
    slot.mStamps.Reset();
    self.mRecording = frame;
    self.Begin(cmd, .Frame);
}

/// The frame's last command is recorded
pub fn EndFrame(self: *VulkanTimings, cmd: c.VkCommandBuffer) void {
    const frame = self.mRecording orelse return;
    self.End(cmd);
    std.debug.assert(self.mFrames[frame].mStamps.mDepth == 0);
    self.mRecording = null;
}

pub fn Begin(self: *VulkanTimings, cmd: c.VkCommandBuffer, piece: Piece) void {
    self.Open(cmd, piece_sites.getPtr(piece));
}

pub fn BeginKernel(self: *VulkanTimings, cmd: c.VkCommandBuffer, kernel: PassPlan.Kernel) void {
    self.Open(cmd, kernel_sites.getPtr(kernel));
}

/// A render named `name` begins, it and everything in it running on `world` (its target's owner). Ended by EndRender
pub fn BeginRender(self: *VulkanTimings, cmd: c.VkCommandBuffer, name: Backend.RenderName, world: Profiler.World) void {
    const frame = self.mRecording orelse return;
    self.mFrames[frame].mStamps.mWorld = world;
    self.Open(cmd, render_sites.getPtr(name));
}

pub fn EndRender(self: *VulkanTimings, cmd: c.VkCommandBuffer) void {
    const frame = self.mRecording orelse return;
    self.End(cmd);
    self.mFrames[frame].mStamps.mWorld = Profiler.NO_WORLD;
}

/// The piece begun last ends
pub fn End(self: *VulkanTimings, cmd: c.VkCommandBuffer) void {
    const frame = self.mRecording orelse return;
    const slot = &self.mFrames[frame];
    if (slot.mStamps.End()) |query| self.Write(cmd, slot.mPool, query);
}

fn Open(self: *VulkanTimings, cmd: c.VkCommandBuffer, site: *Profiler.Site) void {
    const frame = self.mRecording orelse return;
    const slot = &self.mFrames[frame];
    if (slot.mStamps.Begin(site)) |query| self.Write(cmd, slot.mPool, query);
}

fn Write(self: *const VulkanTimings, cmd: c.VkCommandBuffer, pool: c.VkQueryPool, query: u32) void {
    self.mDevice.mFns.vkCmdWriteTimestamp2(cmd, c.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, pool, query);
}
