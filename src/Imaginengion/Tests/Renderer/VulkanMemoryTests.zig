//! The parts of the Vulkan backend's GPU memory that need no GPU: the frame ring's parts (VulkanScratch.Parts), the
//! waiting list that holds what the GPU may still be reading (VulkanMemory.WaitingList), the driver's count of
//! video memory from its heaps (VulkanMemory.AddHeaps), and the ray queue's layout in the pass memory
//! (VulkanRayQueue.LayoutFor)
const std = @import("std");
const VulkanScratch = @import("../../Renderer/backends/vulkan/VulkanScratch.zig");
const VulkanMemory = @import("../../Renderer/backends/vulkan/VulkanMemory.zig");
const VulkanRayQueue = @import("../../Renderer/backends/vulkan/VulkanRayQueue.zig");
const RayQueue = @import("../../Renderer/SDFRayMarcher.zig").RayQueue;
const c = @import("../../Renderer/backends/vulkan/Vk.zig").c;

const MB: u64 = 1024 * 1024;
const DEVICE_LOCAL = c.VK_MEMORY_HEAP_DEVICE_LOCAL_BIT;

test "the ray queue's parts sit one after another in the pass memory, each where a storage buffer may begin" {
    const pixels: u32 = 1600 * 900;
    const alignment: u64 = 256;
    const layout = VulkanRayQueue.LayoutFor(pixels, alignment);
    try std.testing.expectEqual(RayQueue.Capacity(pixels), layout.Capacity);
    try std.testing.expectEqual(@as(u64, layout.Capacity) * @sizeOf(RayQueue.Entry), layout.Sizes.get(.Entries));
    try std.testing.expectEqual(@as(u64, pixels) * 4, layout.Sizes.get(.Overflow));

    //the first at the start, each after the one before it, none overlapping, at the alignment
    try std.testing.expectEqual(0, layout.Offsets.get(.Entries));
    var end: u64 = 0;
    for (std.enums.values(VulkanRayQueue.Which)) |which| {
        const offset = layout.Offsets.get(which);
        try std.testing.expect(offset % alignment == 0);
        try std.testing.expect(offset >= end);
        try std.testing.expect(offset - end < alignment);
        end = offset + layout.Sizes.get(which);
    }
    try std.testing.expectEqual(end, layout.Total);

    //an odd size before a part pushes it to the next multiple
    const small = VulkanRayQueue.LayoutFor(10, alignment);
    try std.testing.expectEqual(0, small.Offsets.get(.Hits) % alignment);
    try std.testing.expect(small.Offsets.get(.Hits) >= small.Offsets.get(.Queued) + small.Sizes.get(.Queued));
}

test "the driver's count: device local heaps are the GPU's own memory, the rest shared" {
    //a discrete GPU (an RTX 4060's): its memory, and system memory
    const discrete = [_]c.VkMemoryHeap{ .{ .size = 8 * 1024 * MB, .flags = DEVICE_LOCAL }, .{ .size = 16 * 1024 * MB, .flags = 0 } };
    const on_discrete = VulkanMemory.AddHeaps(&discrete, &.{ 66 * MB, 12 * MB }, &.{ 7188 * MB, 15162 * MB });
    try std.testing.expectEqual(66 * MB, on_discrete.Used);
    try std.testing.expectEqual(7188 * MB, on_discrete.Budget);
    try std.testing.expectEqual(12 * MB, on_discrete.Shared);

    //an integrated GPU (an AMD Radeon's): two device local heaps, each counting only what is in it, so both are added
    const integrated = [_]c.VkMemoryHeap{
        .{ .size = 256 * MB, .flags = DEVICE_LOCAL },
        .{ .size = 15 * 1024 * MB, .flags = 0 },
        .{ .size = 256 * MB, .flags = DEVICE_LOCAL },
    };
    const on_integrated = VulkanMemory.AddHeaps(&integrated, &.{ 64 * MB, 10 * MB, 32 * MB }, &.{ 243 * MB, 14890 * MB, 243 * MB });
    try std.testing.expectEqual(96 * MB, on_integrated.Used);
    try std.testing.expectEqual(486 * MB, on_integrated.Budget);
    try std.testing.expectEqual(10 * MB, on_integrated.Shared);
}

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

test "GPU scratch use keeps each owner's most in a frame, and a whole frame's" {
    var use = VulkanScratch.ScratchUse{};
    use.Add(1, 100);
    use.Add(2, 50);
    use.Add(1, 20);
    //nothing counts until the frame is done
    try std.testing.expectEqual(0, use.PeakOf(1));
    use.EndFrame();
    try std.testing.expectEqual(120, use.PeakOf(1));
    try std.testing.expectEqual(50, use.PeakOf(2));
    try std.testing.expectEqual(170, use.PeakOf(null));

    //a smaller frame leaves the peaks
    use.Add(1, 10);
    use.EndFrame();
    try std.testing.expectEqual(120, use.PeakOf(1));
    try std.testing.expectEqual(170, use.PeakOf(null));
    //an owner that never drew took nothing
    try std.testing.expectEqual(0, use.PeakOf(7));
}

test "GPU scratch use past the most owners it keeps apart still counts towards the whole frame" {
    var use = VulkanScratch.ScratchUse{};
    for (0..VulkanScratch.ScratchUse.MAX_OWNERS + 1) |owner| use.Add(@intCast(owner), 10);
    use.EndFrame();
    try std.testing.expectEqual(10 * (VulkanScratch.ScratchUse.MAX_OWNERS + 1), use.PeakOf(null));
    try std.testing.expectEqual(0, use.PeakOf(VulkanScratch.ScratchUse.MAX_OWNERS));
}

test "every part of GPU memory compiles, the parts nothing calls yet too (buffers, Resize, the ring's growth)" {
    std.testing.refAllDecls(VulkanMemory);
    std.testing.refAllDecls(VulkanMemory.KeepBlk);
    std.testing.refAllDecls(@import("../../Renderer/backends/vulkan/VulkanKeep.zig"));
    std.testing.refAllDecls(VulkanScratch);
    std.testing.refAllDecls(VulkanScratch.ScratchBlk);
}
