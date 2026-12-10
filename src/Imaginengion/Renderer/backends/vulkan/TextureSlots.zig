//! The places in the bindless texture table (VulkanTextures), which are the texture ids the shaders read by. Handed out
//! lowest first; a freed place waits until the GPU is done with every frame that might still read it, as Vulkan forbids
//! rewriting a table entry a frame on the GPU may read, and only then can be handed out again. No GPU in it, so it is
//! tested on its own (Tests/Renderer/VulkanTexturesTests.zig).
const std = @import("std");
const WaitingList = @import("VulkanMemory.zig").WaitingList;

const TextureSlots = @This();

/// How many places the table has
mCount: u32,
/// The places never handed out start here
mNext: u32 = 0,
/// Freed places the GPU is done with, to hand out again
mFree: std.ArrayList(u32) = .empty,
/// Freed places the GPU may still read, each with the submit it waits for
mWaiting: WaitingList(u32) = .{},
mAllocator: std.mem.Allocator,

pub fn Init(allocator: std.mem.Allocator, count: u32) TextureSlots {
    return .{ .mCount = count, .mAllocator = allocator };
}

pub fn Deinit(self: *TextureSlots) void {
    self.mFree.deinit(self.mAllocator);
    self.mWaiting.Deinit(self.mAllocator);
}

/// A place nothing holds, null when every one is held or still waiting
pub fn Take(self: *TextureSlots) ?u32 {
    if (self.mFree.pop()) |slot| return slot;
    if (self.mNext == self.mCount) return null;
    defer self.mNext += 1;
    return self.mNext;
}

/// `slot` handed back, to be handed out again once the GPU is done with submit `submit` (the next one to be sent: every
/// frame that might read the slot is sent by then)
pub fn Free(self: *TextureSlots, slot: u32, submit: u64) !void {
    std.debug.assert(slot < self.mNext);
    //room for it in the free list too, so Collect can't fail
    try self.mFree.ensureUnusedCapacity(self.mAllocator, self.mWaiting.Count() + 1);
    try self.mWaiting.Add(self.mAllocator, slot, submit);
}

/// The places whose submit the GPU has finished (the timeline reads `done`), free to hand out again
pub fn Collect(self: *TextureSlots, done: u64) void {
    const ready = self.mWaiting.Ready(done);
    for (ready) |entry| self.mFree.appendAssumeCapacity(entry.Thing);
    self.mWaiting.Drop(ready.len);
}

/// How many places are held: handed out, not freed
pub fn Held(self: *const TextureSlots) u32 {
    return self.mNext - @as(u32, @intCast(self.mFree.items.len + self.mWaiting.Count()));
}
