//! The parts of the Vulkan backend's textures that need no GPU: the texture table's places (TextureSlots), the upload
//! room's ring (VulkanScratch.UploadRing), how a set GPU scratch size is shared out, and where a bindless texture is
//! read (TextureManager/BindlessTextures.zig)
const std = @import("std");
const TextureSlots = @import("../../Renderer/backends/vulkan/TextureSlots.zig");
const VulkanScratch = @import("../../Renderer/backends/vulkan/VulkanScratch.zig");
const BindlessTextures = @import("../../TextureManager/BindlessTextures.zig");
const Vec2 = @import("../../Math/MathTypes.zig").Vec2;

const MB: u64 = 1024 * 1024;

test "table places are handed out lowest first, until the table is full" {
    var slots = TextureSlots.Init(std.testing.allocator, 3);
    defer slots.Deinit();
    try std.testing.expectEqual(0, slots.Take().?);
    try std.testing.expectEqual(1, slots.Take().?);
    try std.testing.expectEqual(2, slots.Take().?);
    try std.testing.expectEqual(null, slots.Take());
    try std.testing.expectEqual(3, slots.Held());
}

test "a freed place waits until the GPU is done with every frame that might read it" {
    var slots = TextureSlots.Init(std.testing.allocator, 2);
    defer slots.Deinit();
    const first = slots.Take().?;
    _ = slots.Take().?;

    //freed while submit 5 is being filled: frames up to 5 may still read it
    try slots.Free(first, 5);
    try std.testing.expectEqual(1, slots.Held());
    try std.testing.expectEqual(null, slots.Take());
    slots.Collect(4);
    try std.testing.expectEqual(null, slots.Take());

    slots.Collect(5);
    try std.testing.expectEqual(first, slots.Take().?);
    try std.testing.expectEqual(2, slots.Held());
}

test "places freed for later submits come back in their turn" {
    var slots = TextureSlots.Init(std.testing.allocator, 4);
    defer slots.Deinit();
    for (0..4) |_| _ = slots.Take().?;
    try slots.Free(2, 1);
    try slots.Free(0, 2);
    try slots.Free(3, 2);
    slots.Collect(1);
    try std.testing.expectEqual(2, slots.Take().?);
    try std.testing.expectEqual(null, slots.Take());
    //the GPU can be several submits on by the next look
    slots.Collect(10);
    try std.testing.expectEqual(2, slots.mFree.items.len);
    try std.testing.expectEqual(2, slots.Held());
}

test "uploads are taken one after another through the room, aligned" {
    var room = VulkanScratch.UploadRing{ .Size = 1024 };
    defer room.Deinit(std.testing.allocator);
    try std.testing.expectEqual(0, (try room.Take(std.testing.allocator, 10, 256, 1)).?);
    try std.testing.expectEqual(256, (try room.Take(std.testing.allocator, 300, 256, 1)).?);
    try std.testing.expectEqual(768, (try room.Take(std.testing.allocator, 256, 256, 2)).?);
    //full until the GPU is done with them
    try std.testing.expectEqual(null, try room.Take(std.testing.allocator, 1, 256, 2));
    try std.testing.expectEqual(1024, room.Used());
}

test "the room's space comes back once the GPU is done with the submit that copies out of it" {
    var room = VulkanScratch.UploadRing{ .Size = 1024 };
    defer room.Deinit(std.testing.allocator);
    _ = (try room.Take(std.testing.allocator, 512, 16, 1)).?;
    _ = (try room.Take(std.testing.allocator, 512, 16, 2)).?;
    try std.testing.expectEqual(null, try room.Take(std.testing.allocator, 16, 16, 3));

    //submit 1 done: its half of the room is free again, at the room's start
    room.Collect(1);
    try std.testing.expectEqual(512, room.Used());
    try std.testing.expectEqual(0, (try room.Take(std.testing.allocator, 256, 16, 3)).?);
    try std.testing.expectEqual(256, (try room.Take(std.testing.allocator, 256, 16, 3)).?);
    try std.testing.expectEqual(null, try room.Take(std.testing.allocator, 16, 16, 3));

    room.Collect(3);
    try std.testing.expectEqual(0, room.Used());
}

test "an upload that would run off the room's end starts at its start again, once that is free" {
    var room = VulkanScratch.UploadRing{ .Size = 1024 };
    defer room.Deinit(std.testing.allocator);
    _ = (try room.Take(std.testing.allocator, 600, 16, 1)).?;
    _ = (try room.Take(std.testing.allocator, 300, 16, 2)).?;
    //the 124 bytes left at the end are too few, and the start is still taken
    try std.testing.expectEqual(null, try room.Take(std.testing.allocator, 200, 16, 3));
    room.Collect(1);
    try std.testing.expectEqual(0, (try room.Take(std.testing.allocator, 200, 16, 3)).?);
    //taken from submit 2's start to the end, the skipped end with it, and the new 200 at the start
    try std.testing.expectEqual(1024 - 600 + 200, room.Used());
}

test "an upload bigger than the room never fits it, and an emptied room starts over" {
    var room = VulkanScratch.UploadRing{ .Size = 1024 };
    defer room.Deinit(std.testing.allocator);
    try std.testing.expectEqual(null, try room.Take(std.testing.allocator, 1025, 16, 1));
    _ = (try room.Take(std.testing.allocator, 100, 16, 1)).?;
    //the buffer it was in was remade: what it held waits with the old buffer
    room.Clear();
    try std.testing.expectEqual(0, room.Used());
    try std.testing.expectEqual(0, (try room.Take(std.testing.allocator, 1024, 16, 2)).?);
}

test "a set GPU scratch size is the upload room and the frames' parts sharing the rest" {
    try std.testing.expectEqual(8 * MB, VulkanScratch.SetPartSize(32 * MB, 2, 256));
    try std.testing.expectEqual(24 * MB, VulkanScratch.SetPartSize(64 * MB, 2, 256));
    //never less than a part can be
    try std.testing.expectEqual(VulkanScratch.MIN_PART_SIZE, VulkanScratch.SetPartSize(16 * MB, 2, 256));
    //a multiple of the alignment
    try std.testing.expectEqual(0, VulkanScratch.SetPartSize(33 * MB + 7, 2, 256) % 256);
}

test "a bindless texture is read at its own UV, by its id" {
    const coord = BindlessTextures.Locate(42, Vec2(f32){ .x = 0.25, .y = 1.0 }, 64, 32);
    try std.testing.expectEqual(42, coord.Texture);
    try std.testing.expectEqual(0.25, coord.U);
    try std.testing.expectEqual(1.0, coord.V);
}

test "every part of the Vulkan textures compiles" {
    //not VulkanTarget, which reaches the backend through the engine and so only compiles in a Vulkan build
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanTextures.zig"));
    std.testing.refAllDecls(TextureSlots);
    //and the drawing's own files, which are only handed what they use
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanPipelines.zig"));
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanRayQueue.zig"));
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanPassMemory.zig"));
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanFrameSets.zig"));
}
