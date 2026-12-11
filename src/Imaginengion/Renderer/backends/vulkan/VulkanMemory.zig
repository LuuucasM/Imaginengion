//! The Vulkan backend's GPU memory: GPU Keep (VulkanKeep, one per kind of memory and Kind, which hand out KeepBlks) and
//! GPU Scratch (VulkanScratch: the frame ring, which hands out ScratchBlks, and the upload room, Upload). Every allocation gives a block of its kind's
//! own type, carrying the number of the allocator that gave it (mKeeps' index, or SCRATCH_ID), so a KeepBlk is freed and
//! resized on its own: it finds its allocator through Current, the backend's one VulkanMemory. Main thread only, and
//! engine code only: a script DLL carries its own copy of the engine and none of this is made in it.
//!
//! Nothing the GPU may still be reading goes at once. Later puts it on the waiting list with the number of the next
//! submit, and Collect, run as each frame begins (VulkanBackend.BeginFrame), lets go of everything whose submit the GPU
//! has finished, oldest first. A freed KeepBlk's range waits there, and so do the image or buffer that sat in it.
//!
//! What the driver says the application holds, the engine's memory and everything else, is DriverUsage's, from
//! VK_EXT_memory_budget: each heap's use and budget, added up by whether the heap is the GPU's own memory.
const std = @import("std");
const GPUCounts = @import("../../../Core/GPUCounts.zig");
const MemoryLimits = @import("../../../Core/MemoryLimits.zig");
const Tracy = @import("../../../Core/Tracy.zig");
const VulkanDevice = @import("VulkanDevice.zig");
const VulkanKeep = @import("VulkanKeep.zig");
const VulkanScratch = @import("VulkanScratch.zig");
const TLSF = @import("TLSF.zig");
const Vk = @import("Vk.zig");
const c = Vk.c;

const VulkanMemory = @This();

pub const KeepBlk = VulkanKeep.KeepBlk;
pub const ScratchBlk = VulkanScratch.ScratchBlk;

/// The allocator number ScratchBlks carry. KeepBlks carry their VulkanKeep's place in mKeeps, below this
pub const SCRATCH_ID: u8 = std.math.maxInt(u8) - 1;

/// Something to let go of once the GPU is done with it
pub const Thing = union(enum) {
    /// a freed KeepBlk's range, or the end cut off one: which VulkanKeep, and the range's TLSF id
    Range: struct { Keep: u8, Id: TLSF.Id },
    Buffer: c.VkBuffer,
    Image: c.VkImage,
    View: c.VkImageView,
    Memory: c.VkDeviceMemory,
};

/// Things waiting for the GPU, each with the number of the submit it waits for, in the order they were added: the order
/// of the submits too, so the ones the GPU is done with are always at the front
pub fn WaitingList(comptime T: type) type {
    return struct {
        const Self = @This();

        pub const Entry = struct {
            Thing: T,
            Submit: u64,
        };

        mEntries: std.ArrayList(Entry) = .empty,

        pub fn Deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.mEntries.deinit(allocator);
        }

        /// `thing`, to go once the GPU is done with submit `submit`, which is never before one added earlier
        pub fn Add(self: *Self, allocator: std.mem.Allocator, thing: T, submit: u64) !void {
            if (self.mEntries.items.len > 0) std.debug.assert(submit >= self.mEntries.items[self.mEntries.items.len - 1].Submit);
            try self.mEntries.append(allocator, .{ .Thing = thing, .Submit = submit });
        }

        /// The things whose submit the GPU has finished (the timeline reads `done`), oldest first. Drop them once handled
        pub fn Ready(self: *const Self, done: u64) []const Entry {
            var count: usize = 0;
            while (count < self.mEntries.items.len and self.mEntries.items[count].Submit <= done) count += 1;
            return self.mEntries.items[0..count];
        }

        /// Takes the first `count` off
        pub fn Drop(self: *Self, count: usize) void {
            self.mEntries.replaceRangeAssumeCapacity(0, count, &.{});
        }

        pub fn Count(self: *const Self) usize {
            return self.mEntries.items.len;
        }
    };
}

/// The backend's, set by Init: what a KeepBlk reaches its allocator through
var gCurrent: ?*VulkanMemory = null;

mDevice: *const VulkanDevice = undefined,
mCounts: *GPUCounts = undefined,
/// CPU memory for the bookkeeping (the engine's Keep)
mCPU: std.mem.Allocator = undefined,
mKeeps: std.ArrayList(VulkanKeep) = .empty,
mScratch: VulkanScratch = .{},
mWaiting: WaitingList(Thing) = .{},
/// The number the next submit signals on the frame timeline: what Later's things wait for. The backend moves it on as
/// it submits (VulkanBackend.EndFrame)
mNextSubmit: u64 = 1,
mReady: bool = false,

/// `part_count` parts in the frame ring, one per frame in flight
pub fn Init(self: *VulkanMemory, device: *const VulkanDevice, counts: *GPUCounts, cpu: std.mem.Allocator, part_count: u32) !void {
    std.debug.assert(gCurrent == null);
    self.* = .{ .mDevice = device, .mCounts = counts, .mCPU = cpu };
    counts.mChunks = .{};
    gCurrent = self;
    self.mReady = true;
    errdefer self.Deinit();
    try self.mScratch.Init(self, part_count);
}

/// After the GPU has finished everything (VulkanDevice.WaitIdle): lets go of what waits, then every chunk and the ring
pub fn Deinit(self: *VulkanMemory) void {
    if (!self.mReady) return;
    self.Collect(std.math.maxInt(u64));
    self.mWaiting.Deinit(self.mCPU);
    self.mScratch.Deinit(self);
    for (self.mKeeps.items) |*keep| keep.Deinit(self);
    self.mKeeps.deinit(self.mCPU);
    self.mCounts.mChunks = null;
    gCurrent = null;
    self.* = .{};
}

/// The backend's VulkanMemory, for KeepBlk.Free and Resize
pub fn Current() *VulkanMemory {
    return gCurrent.?;
}

/// GPU Keep memory for `image`, made and not yet bound, bound to it here. Counted on `owner` as `name`
pub fn AllocImage(self: *VulkanMemory, image: c.VkImage, owner: GPUCounts.Owner, name: []const u8) !KeepBlk {
    var needs: c.VkMemoryRequirements = undefined;
    self.mDevice.mFns.vkGetImageMemoryRequirements(self.mDevice.mDevice, image, &needs);
    var blk = try self.AllocKeep(needs, .Images, owner, name);
    errdefer blk.Free();
    try Vk.Check(self.mDevice.mFns.vkBindImageMemory(self.mDevice.mDevice, image, blk.Memory, blk.Offset), "binding an image's memory");
    return blk;
}

/// GPU Keep memory for `buffer`, made and not yet bound, bound to it here. Counted on `owner` as `name`
pub fn AllocBuffer(self: *VulkanMemory, buffer: c.VkBuffer, owner: GPUCounts.Owner, name: []const u8) !KeepBlk {
    var needs: c.VkMemoryRequirements = undefined;
    self.mDevice.mFns.vkGetBufferMemoryRequirements(self.mDevice.mDevice, buffer, &needs);
    var blk = try self.AllocKeep(needs, .Buffers, owner, name);
    errdefer blk.Free();
    try Vk.Check(self.mDevice.mFns.vkBindBufferMemory(self.mDevice.mDevice, buffer, blk.Memory, blk.Offset), "binding a buffer's memory");
    return blk;
}

/// `size` bytes of the frame being filled, for the CPU to write and the shaders to read
pub fn Scratch(self: *VulkanMemory, size: u64) !ScratchBlk {
    return self.mScratch.Alloc(self, size);
}

/// The frame using ring part `part` begins: the GPU is done with that part's last frame
pub fn StartFrame(self: *VulkanMemory, part: u32) void {
    self.mScratch.StartFrame(part);
}

/// Where an upload's bytes go on their way into an image: the CPU writes `Bytes`, and a copy reads `Buffer` at `Offset`
pub const Staging = struct {
    Buffer: c.VkBuffer,
    Offset: u64,
    Mapped: [*]u8,
    Size: u64,

    pub fn Bytes(self: Staging) []u8 {
        return self.Mapped[0..self.Size];
    }
};

/// `size` bytes for an upload that is copied out of in the next submit: the frame being filled's, or the next frame's
/// when none is. The upload room's (GPU Scratch), or a buffer of its own in system RAM when the room has no space that
/// big free. Nothing to free: either goes once the GPU is done with that submit
pub fn Upload(self: *VulkanMemory, size: u64) !Staging {
    if (try self.mScratch.Upload(self, size, self.mNextSubmit)) |blk| {
        return .{ .Buffer = blk.Buffer, .Offset = blk.Offset, .Mapped = blk.Mapped.?, .Size = size };
    }
    return self.OwnUpload(size);
}

/// An upload's buffer of its own, in memory the CPU writes and the GPU reads over the bus (not the small window of its
/// own memory the scratch buffer is in), let go of once the GPU is done with the next submit
fn OwnUpload(self: *VulkanMemory, size: u64) !Staging {
    const device = self.mDevice;
    const buffer_info = c.VkBufferCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = size,
        .usage = c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
        .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
    };
    var buffer: c.VkBuffer = null;
    try Vk.Check(device.mFns.vkCreateBuffer(device.mDevice, &buffer_info, null, &buffer), "making an upload buffer");
    errdefer device.mFns.vkDestroyBuffer(device.mDevice, buffer, null);
    device.SetName(c.VK_OBJECT_TYPE_BUFFER, buffer, "Upload");

    var needs: c.VkMemoryRequirements = undefined;
    device.mFns.vkGetBufferMemoryRequirements(device.mDevice, buffer, &needs);
    const coherent = c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    const memory_type = self.FindType(needs.memoryTypeBits, coherent, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) orelse return error.VulkanNoMemoryType;
    const device_memory = try self.TakeFromDriver(memory_type, needs.size, "Uploads");
    errdefer self.GiveToDriver(device_memory);
    try Vk.Check(device.mFns.vkBindBufferMemory(device.mDevice, buffer, device_memory, 0), "binding an upload buffer");
    var mapped: ?*anyopaque = null;
    try Vk.Check(device.mFns.vkMapMemory(device.mDevice, device_memory, 0, c.VK_WHOLE_SIZE, 0, &mapped), "mapping an upload buffer");
    std.log.info("Vulkan: an upload of {d} KB has no room in the upload room, so it gets a buffer of its own", .{size / 1024});

    //counted while it is made; gone from the counts at once, like a freed Keep block, though it waits for the GPU
    self.mCounts.Took(self.mScratch.mUploadGroup, needs.size);
    self.mCounts.Gave(self.mScratch.mUploadGroup, needs.size);
    self.Later(.{ .Buffer = buffer });
    self.Later(.{ .Memory = device_memory });
    return .{ .Buffer = buffer, .Offset = 0, .Mapped = @ptrCast(mapped.?), .Size = size };
}

/// Lets go of `thing` once the GPU is done with every submit sent so far and the one being filled. If even the list's
/// own memory can't be had, waits for the GPU and lets go of it now
pub fn Later(self: *VulkanMemory, thing: Thing) void {
    self.mWaiting.Add(self.mCPU, thing, self.mNextSubmit) catch {
        std.log.warn("Vulkan: no memory to put a GPU object on the waiting list, so waiting for the GPU to let go of it", .{});
        self.mDevice.WaitIdle();
        self.LetGo(thing);
    };
}

/// Lets go of everything waiting whose submit the GPU has finished, the upload room's space too: the frame timeline
/// reads `done`
pub fn Collect(self: *VulkanMemory, done: u64) void {
    const ready = self.mWaiting.Ready(done);
    for (ready) |entry| self.LetGo(entry.Thing);
    self.mWaiting.Drop(ready.len);
    self.mScratch.Collect(done);
}

/// The memory type among `type_bits` (vkGet*MemoryRequirements) that has every `want` property and no `avoid` one, or
/// with every `want` one if none avoids them all. Null when none has every `want` one
pub fn FindType(self: *const VulkanMemory, type_bits: u32, want: c.VkMemoryPropertyFlags, avoid: c.VkMemoryPropertyFlags) ?u32 {
    const props = &self.mDevice.mMemoryProps;
    var fallback: ?u32 = null;
    for (0..props.memoryTypeCount) |i| {
        if (type_bits & (@as(u32, 1) << @intCast(i)) == 0) continue;
        const flags = props.memoryTypes[i].propertyFlags;
        if (flags & want != want) continue;
        if (flags & avoid == 0) return @intCast(i);
        if (fallback == null) fallback = @intCast(i);
    }
    return fallback;
}

/// `size` bytes of memory type `memory_type` from the driver, held to a game's video limit first (`name` says what for)
pub fn TakeFromDriver(self: *VulkanMemory, memory_type: u32, size: u64, name: []const u8) !c.VkDeviceMemory {
    //the driver is only asked when there is a limit: never in the editor
    if (MemoryLimits.VIDEO_LIMIT != 0) MemoryLimits.CheckVideo(self.mCounts.InUse(self.DriverUsage()), size, name);
    const info = c.VkMemoryAllocateInfo{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = size,
        .memoryTypeIndex = memory_type,
    };
    var device_memory: c.VkDeviceMemory = null;
    try Vk.Check(self.mDevice.mFns.vkAllocateMemory(self.mDevice.mDevice, &info, null, &device_memory), "taking GPU memory from the driver");
    return device_memory;
}

/// What the driver says the application holds in video memory now, null when the GPU has no VK_EXT_memory_budget. The
/// driver works it out when asked, so this costs a call into it each time
pub fn DriverUsage(self: *const VulkanMemory) ?GPUCounts.DriverUsage {
    if (!self.mReady or !self.mDevice.mMemoryBudget) return null;
    const zone = Tracy.ZoneInit("VulkanMemory::DriverUsage", @src());
    defer zone.Deinit();
    var budget = c.VkPhysicalDeviceMemoryBudgetPropertiesEXT{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_BUDGET_PROPERTIES_EXT };
    var props = c.VkPhysicalDeviceMemoryProperties2{ .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2, .pNext = &budget };
    self.mDevice.mInstanceFns.vkGetPhysicalDeviceMemoryProperties2(self.mDevice.mPhysical, &props);
    const count = props.memoryProperties.memoryHeapCount;
    return AddHeaps(props.memoryProperties.memoryHeaps[0..count], budget.heapUsage[0..count], budget.heapBudget[0..count]);
}

/// The driver's count from each heap's `usage` and `budget`: the GPU's own memory is every heap marked device local
/// (on a GPU without memory of its own, the part of system memory set aside for it), the rest is shared. Each heap
/// counts only what is in it (two device local heaps of an integrated GPU too), so they are added
pub fn AddHeaps(heaps: []const c.VkMemoryHeap, usage: []const u64, budget: []const u64) GPUCounts.DriverUsage {
    var total: GPUCounts.DriverUsage = .{};
    for (heaps, usage, budget) |heap, used, room| {
        if (heap.flags & c.VK_MEMORY_HEAP_DEVICE_LOCAL_BIT != 0) {
            total.Used += used;
            total.Budget += room;
        } else total.Shared += used;
    }
    return total;
}

/// Memory back to the driver, nothing in it in use by the GPU any more
pub fn GiveToDriver(self: *VulkanMemory, device_memory: c.VkDeviceMemory) void {
    self.mDevice.mFns.vkFreeMemory(self.mDevice.mDevice, device_memory, null);
}

/// The GPU Keep a request with `needs` goes to: the GPU's own memory where it can (not memory the CPU can also see, a
/// small heap on many cards), any memory it may sit in otherwise. Made the first time it is needed
fn AllocKeep(self: *VulkanMemory, needs: c.VkMemoryRequirements, kind: VulkanKeep.Kind, owner: GPUCounts.Owner, name: []const u8) !KeepBlk {
    const memory_type = self.FindType(needs.memoryTypeBits, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT) orelse
        self.FindType(needs.memoryTypeBits, 0, 0) orelse return error.VulkanNoMemoryType;
    const keep = for (self.mKeeps.items) |*keep| {
        if (keep.mType == memory_type and keep.mKind == kind) break keep;
    } else blk: {
        std.debug.assert(self.mKeeps.items.len < SCRATCH_ID);
        try self.mKeeps.append(self.mCPU, VulkanKeep.Init(self.mCPU, memory_type, kind, @intCast(self.mKeeps.items.len)));
        break :blk &self.mKeeps.items[self.mKeeps.items.len - 1];
    };
    return keep.Alloc(self, needs.size, needs.alignment, owner, name);
}

fn LetGo(self: *VulkanMemory, thing: Thing) void {
    const device = self.mDevice;
    switch (thing) {
        .Range => |range| self.mKeeps.items[range.Keep].Release(self, range.Id),
        .Buffer => |buffer| device.mFns.vkDestroyBuffer(device.mDevice, buffer, null),
        .Image => |image| device.mFns.vkDestroyImage(device.mDevice, image, null),
        .View => |view| device.mFns.vkDestroyImageView(device.mDevice, view, null),
        .Memory => |device_memory| self.GiveToDriver(device_memory),
    }
}
