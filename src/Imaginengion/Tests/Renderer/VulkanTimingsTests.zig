//! The part of the Vulkan backend's GPU timing that needs no GPU (VulkanTimings.Stamps): which pieces of a frame get a
//! timestamp when they run out, and how a frame's timestamps become the GPU profiler's zones. Each test fills a profiler
//! of its own. Run with `zig build test-engine`.
const std = @import("std");
const Profiler = @import("../../Core/Profiler.zig");
const VulkanTimings = @import("../../Renderer/backends/vulkan/VulkanTimings.zig");
const Stamps = VulkanTimings.Stamps;

fn Started() !*Profiler {
    const profiler = try std.testing.allocator.create(Profiler);
    profiler.* = .{};
    try profiler.Start(std.testing.allocator, std.testing.io);
    return profiler;
}

fn Done(profiler: *Profiler) void {
    profiler.Stop();
    std.testing.allocator.destroy(profiler);
}

test "each piece gets a timestamp where it starts and where it ends, in the order they're written" {
    var stamps: Stamps = .{};
    var frame: Profiler.Site = .{ .mName = "Frame" };
    var render: Profiler.Site = .{ .mName = "Render" };

    try std.testing.expectEqual(@as(?u32, 0), stamps.Begin(&frame));
    stamps.mWorld = 2;
    try std.testing.expectEqual(@as(?u32, 1), stamps.Begin(&render));
    try std.testing.expectEqual(@as(?u32, 2), stamps.End());
    stamps.mWorld = Profiler.NO_WORLD;
    try std.testing.expectEqual(@as(?u32, 3), stamps.End());

    try std.testing.expectEqual(@as(u32, 4), stamps.mCount);
    try std.testing.expectEqual(&frame, stamps.mMarks[0].Site.?);
    try std.testing.expectEqual(@as(Profiler.World, 2), stamps.mMarks[1].World);
    try std.testing.expectEqual(null, stamps.mMarks[2].Site);
    try std.testing.expectEqual(@as(u32, 0), stamps.mMissed);
}

test "out of timestamps, a piece isn't timed but every piece already timed still gets its end" {
    var stamps: Stamps = .{};
    var site: Profiler.Site = .{ .mName = "Piece" };

    //a frame open, then pieces one after another until the last pair of timestamps would leave none for the frame's end
    _ = stamps.Begin(&site).?;
    var timed: u32 = 0;
    while (stamps.Begin(&site) != null) : (timed += 1) _ = stamps.End().?;
    try std.testing.expectEqual(@as(u32, (VulkanTimings.MAX_STAMPS - 2) / 2), timed);
    //the one that didn't fit (left open by the loop) and one inside it aren't timed, and their ends write nothing
    try std.testing.expectEqual(null, stamps.Begin(&site));
    try std.testing.expectEqual(null, stamps.End());
    try std.testing.expectEqual(null, stamps.End());
    try std.testing.expectEqual(@as(u32, 2), stamps.mMissed);
    //the frame's end still fits
    try std.testing.expectEqual(@as(?u32, VulkanTimings.MAX_STAMPS - 1), stamps.End());
    try std.testing.expectEqual(@as(u32, VulkanTimings.MAX_STAMPS), stamps.mCount);
}

test "a frame's timestamps become zones from its first, in nanoseconds, on each piece's world, a pass a frame" {
    const profiler = try Started();
    defer Done(profiler);
    var stamps: Stamps = .{};
    var frame: Profiler.Site = .{ .mName = "Frame" };
    var render: Profiler.Site = .{ .mName = "Render" };
    var kernel: Profiler.Site = .{ .mName = "Kernel" };

    //Frame { Render on world 3 { Kernel, Kernel } }
    _ = stamps.Begin(&frame);
    stamps.mWorld = 3;
    _ = stamps.Begin(&render);
    _ = stamps.Begin(&kernel);
    _ = stamps.End();
    _ = stamps.Begin(&kernel);
    _ = stamps.End();
    _ = stamps.End();
    stamps.mWorld = Profiler.NO_WORLD;
    _ = stamps.End();

    //ticks of 2 ns on a 16-bit clock that wraps between the first two kernels
    const ticks = [_]u64{ 65500, 65510, 65520, 65530, 4, 14, 20, 30 };
    stamps.Replay(&ticks, 2.0, 16, profiler);

    try std.testing.expectEqual(@as(usize, 1), profiler.LoopsKept());
    var top = profiler.Children(Profiler.ROOT);
    const frame_node = top.next().?;
    var in_frame = profiler.Children(frame_node);
    const render_node = in_frame.next().?;
    var in_render = profiler.Children(render_node);
    const kernel_node = in_render.next().?;
    try std.testing.expectEqualSlices(u32, &.{2 * 66}, profiler.History(frame_node).Times.items());
    try std.testing.expectEqualSlices(u32, &.{2 * 46}, profiler.History(render_node).Times.items());
    //two kernels of 10 ticks each, one a node called twice
    try std.testing.expectEqualSlices(u32, &.{2 * 20}, profiler.History(kernel_node).Times.items());
    try std.testing.expectEqualSlices(u16, &.{2}, profiler.History(kernel_node).Calls.items());
    try std.testing.expect(profiler.StartsWorld(render_node));
    try std.testing.expectEqual(@as(Profiler.World, 3), profiler.GetNode(kernel_node).mWorld);
    try std.testing.expect(!profiler.StartsWorld(kernel_node));
}
