//! PassPlan: which compute passes a render runs. No engine needed. Run with `zig build test`.
const std = @import("std");
const PassPlan = @import("../../Renderer/PassPlan.zig");

fn ExpectPlan(expected: PassPlan, actual: PassPlan) !void {
    try std.testing.expectEqualDeep(expected, actual);
}

test "both layers with shapes run both passes, the game under the overlay" {
    try ExpectPlan(.{ .Overlay = true, .Game = true, .OverlayOnGameBackground = false, .GameUnderOverlay = true, .ClearTo = .None }, PassPlan.Init(true, true, 5, 7));
}

test "an empty overlay skips its pass, and the game pass has nothing above it to read" {
    try ExpectPlan(.{ .Overlay = false, .Game = true, .OverlayOnGameBackground = false, .GameUnderOverlay = false, .ClearTo = .None }, PassPlan.Init(true, true, 0, 7));
}

test "an empty game layer skips its pass, and the overlay puts the game's background under what it drew" {
    try ExpectPlan(.{ .Overlay = true, .Game = false, .OverlayOnGameBackground = true, .GameUnderOverlay = false, .ClearTo = .None }, PassPlan.Init(true, true, 5, 0));
}

test "both empty runs no pass and clears to the game's background" {
    try ExpectPlan(.{ .Overlay = false, .Game = false, .OverlayOnGameBackground = false, .GameUnderOverlay = false, .ClearTo = .GameBackground }, PassPlan.Init(true, true, 0, 0));
}

test "an overlay-only render keeps a transparent background behind it" {
    //the editor's own UI: no game layer, so nothing is put behind the overlay, empty or not
    try ExpectPlan(.{ .Overlay = true, .Game = false, .OverlayOnGameBackground = false, .GameUnderOverlay = false, .ClearTo = .None }, PassPlan.Init(true, false, 5, 0));
    try ExpectPlan(.{ .Overlay = false, .Game = false, .OverlayOnGameBackground = false, .GameUnderOverlay = false, .ClearTo = .Transparent }, PassPlan.Init(true, false, 0, 0));
}

test "a game-only render ignores the overlay's shapes" {
    try ExpectPlan(.{ .Overlay = false, .Game = true, .OverlayOnGameBackground = false, .GameUnderOverlay = false, .ClearTo = .None }, PassPlan.Init(false, true, 5, 7));
    try ExpectPlan(.{ .Overlay = false, .Game = false, .OverlayOnGameBackground = false, .GameUnderOverlay = false, .ClearTo = .GameBackground }, PassPlan.Init(false, true, 5, 0));
}

test "a pass with only direct shapes and no merges runs the lean shader" {
    try std.testing.expectEqual(PassPlan.ShaderVariant.Lean, PassPlan.VariantFor(0, 40, 40, 0));
}

test "an empty pass would run the lean shader" {
    try std.testing.expectEqual(PassPlan.ShaderVariant.Lean, PassPlan.VariantFor(0, 0, 0, 0));
}

test "a merge needs the full shader" {
    try std.testing.expectEqual(PassPlan.ShaderVariant.Full, PassPlan.VariantFor(1, 40, 40, 0));
}

test "a marched shape needs the full shader" {
    try std.testing.expectEqual(PassPlan.ShaderVariant.Full, PassPlan.VariantFor(0, 40, 39, 0));
}

test "a lit shape needs the full shader, even with no light in the pass" {
    try std.testing.expectEqual(PassPlan.ShaderVariant.Full, PassPlan.VariantFor(0, 40, 40, 1));
}

const RayQueue = @import("../../Renderer/SDFRayMarcher.zig").RayQueue;

test "a pass without see-through surfaces is First alone, and so is the heatmap's" {
    try std.testing.expectEqual(1, PassPlan.KernelCount(.Full, 0));
    try std.testing.expectEqual(1, PassPlan.KernelCount(.Heatmap, 5));
    //First finishes every ray, as no round runs after it
    try std.testing.expectEqual(1, PassPlan.StepOf(0, .Full, 0, .Game, 64).Lists.Last);
}

test "a pass's rounds follow its see-through surfaces, up to RayQueue.ROUNDS" {
    try std.testing.expectEqual(2 + 2 * 2, PassPlan.KernelCount(.Lean, 2));
    try std.testing.expectEqual(2 + 2 * RayQueue.ROUNDS, PassPlan.KernelCount(.Full, 1000));
}

test "a pass's kernels run First, Overflow, then each round's FindNext and ColorNext, on the right counters" {
    const layer = RayQueue.Layer.Overlay;
    const first = PassPlan.StepOf(0, .Full, 1, layer, 64);
    try std.testing.expectEqual(PassPlan.Kernel.First, first.Kernel);
    try std.testing.expectEqual(RayQueue.Lists{ .Out = RayQueue.QueueCounter(layer, 1), .Last = 0, .Capacity = 64, .Overflow = RayQueue.OverflowCounter(layer) }, first.Lists);

    const overflow = PassPlan.StepOf(1, .Full, 1, layer, 64);
    try std.testing.expectEqual(PassPlan.Kernel.Overflow, overflow.Kernel);
    try std.testing.expectEqual(RayQueue.OverflowCounter(layer), overflow.Lists.In);

    const find = PassPlan.StepOf(2, .Full, 1, layer, 64);
    try std.testing.expectEqual(PassPlan.Kernel.FindNext, find.Kernel);
    try std.testing.expectEqual(RayQueue.Lists{ .In = RayQueue.QueueCounter(layer, 1), .Out = RayQueue.HitCounter(layer, 1), .Capacity = 64 }, find.Lists);

    //the last round's ColorNext finishes every ray
    const color = PassPlan.StepOf(3, .Full, 1, layer, 64);
    try std.testing.expectEqual(PassPlan.Kernel.ColorNext, color.Kernel);
    try std.testing.expectEqual(RayQueue.Lists{ .In = RayQueue.HitCounter(layer, 1), .Out = RayQueue.QueueCounter(layer, 2), .Last = 1, .Capacity = 64 }, color.Lists);
}

test "each kernel's compile is named the way build_shaders.zig names it" {
    try std.testing.expectEqualStrings("SDFComputeOverlay", comptime PassPlan.ShaderName(.Overlay, .First, .Full).?);
    try std.testing.expectEqualStrings("SDFComputeGameLeanFindNext", comptime PassPlan.ShaderName(.Game, .FindNext, .Lean).?);
    try std.testing.expectEqualStrings("SDFComputeGameHeatmap", comptime PassPlan.ShaderName(.Game, .First, .Heatmap).?);
    //the heatmap's pass isn't split
    try std.testing.expect(comptime PassPlan.ShaderName(.Game, .ColorNext, .Heatmap) == null);
}
