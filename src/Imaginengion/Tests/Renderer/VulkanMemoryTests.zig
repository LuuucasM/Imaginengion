//! The parts of the Vulkan backend's GPU memory that need no GPU: the frame ring's parts (VulkanScratch.Parts) and the
//! waiting list that holds what the GPU may still be reading (VulkanMemory.WaitingList)
const std = @import("std");
const VulkanScratch = @import("../../Renderer/backends/vulkan/VulkanScratch.zig");
const VulkanMemory = @import("../../Renderer/backends/vulkan/VulkanMemory.zig");

test "a frame's ring blocks are taken one after another in its own part, aligned" {
    var parts = VulkanScratch.Parts{ .PartSize = 1024, .Count = 2 };
    parts.Start(1);
    try std.testing.expectEqual(1024, parts.Take(10, 256).?);
    //the next starts at the alignment after the first
    try std.testing.expectEqual(1024 + 256, parts.Take(100, 256).?);
    try std.testing.expectEqual(1024 + 512, parts.Take(512, 256).?);
    //the part is full: the frame's next block needs a bigger ring
    try std.testing.expectEqual(null, parts.Take(1, 256));

    //the other part, from its beginning, whatever the last frame took
    parts.Start(0);
    try std.testing.expectEqual(0, parts.Take(1024, 256).?);
    parts.Start(1);
    try std.testing.expectEqual(1024, parts.Take(1, 16).?);
}

test "a ring that runs out doubles, until the block fits" {
    try std.testing.expectEqual(16, VulkanScratch.GrownPartSize(8, 1));
    try std.testing.expectEqual(16, VulkanScratch.GrownPartSize(8, 16));
    try std.testing.expectEqual(64, VulkanScratch.GrownPartSize(8, 40));
}

test "waiting things go once the GPU is done with their submit, oldest first" {
    var list: VulkanMemory.WaitingList(u32) = .{};
    defer list.Deinit(std.testing.allocator);
    try list.Add(std.testing.allocator, 10, 1);
    try list.Add(std.testing.allocator, 11, 1);
    try list.Add(std.testing.allocator, 20, 2);
    try list.Add(std.testing.allocator, 30, 3);

    //nothing done yet
    try std.testing.expectEqual(0, list.Ready(0).len);

    const first = list.Ready(1);
    try std.testing.expectEqual(2, first.len);
    try std.testing.expectEqual(10, first[0].Thing);
    try std.testing.expectEqual(11, first[1].Thing);
    list.Drop(first.len);

    //the GPU can be more than one submit on by the next look
    const rest = list.Ready(5);
    try std.testing.expectEqual(2, rest.len);
    try std.testing.expectEqual(20, rest[0].Thing);
    try std.testing.expectEqual(30, rest[1].Thing);
    list.Drop(rest.len);
    try std.testing.expectEqual(0, list.Count());
}

test "every part of GPU memory compiles, the parts nothing calls yet too (buffers, Resize, the ring's growth)" {
    std.testing.refAllDecls(VulkanMemory);
    std.testing.refAllDecls(VulkanMemory.KeepBlk);
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanKeep.zig"));
    std.testing.refAllDecls(VulkanScratch);
    std.testing.refAllDecls(VulkanScratch.ScratchBlk);
}
