//! Which of a render's two compute passes run. The overlay pass writes every pixel first, then the game pass draws
//! under it, so skipping an empty layer means telling the other pass what it would have done: the game pass then has no
//! overlay to read, and the overlay pass puts the game's background under what it drew. With both empty neither pass
//! runs and the texture is only cleared. Also how a layer's pass is split into kernels (Kernel, StepOf), the same on
//! every backend.
const RayQueue = @import("SDFRayMarcher.zig").RayQueue;

const PassPlan = @This();

pub const Clear = enum {
    /// a pass runs and writes every pixel
    None,
    /// nothing is drawn behind the overlay layer either (a render of the overlay only)
    Transparent,
    GameBackground,
};

Overlay: bool,
Game: bool,
/// The overlay pass puts the game's background under what it drew: the game layer is drawn but has nothing in it, so
/// its pass doesn't run
OverlayOnGameBackground: bool,
/// The game pass draws under what the overlay pass wrote, so it reads the texture first
GameUnderOverlay: bool,
/// What the texture is cleared to when neither pass runs
ClearTo: Clear,

/// From whether the render draws each layer at all and how many shapes each has
pub fn Init(draws_overlay: bool, draws_game: bool, overlay_count: u32, game_count: u32) PassPlan {
    const overlay = draws_overlay and overlay_count > 0;
    const game = draws_game and game_count > 0;
    return .{
        .Overlay = overlay,
        .Game = game,
        .OverlayOnGameBackground = overlay and draws_game and !game,
        .GameUnderOverlay = overlay and game,
        .ClearTo = if (overlay or game) .None else if (draws_game) .GameBackground else .Transparent,
    };
}

/// Which compile of a pass's shader runs it (build_shaders.zig, SDFRayMarcher.Features)
pub const ShaderVariant = enum {
    /// everything the marcher can do
    Full,
    /// only direct shapes and their masks, with merges, marching and lighting compiled out: fewer registers, so more
    /// pixels in flight at once
    Lean,
    /// everything, with the work each pixel's ray does counted and drawn as a heatmap instead of the picture: the
    /// editor's debug view, never picked by VariantFor
    Heatmap,
};

/// The leanest compile that can draw a pass: Lean unless it has a merge, a shape found by marching (every shape past
/// the first `direct_count`), or a lit shape (`lit_count`). A lit shape needs the full one even when the pass has no
/// light, since with none reaching it it is black, not its own color
pub fn VariantFor(merge_count: usize, shape_count: usize, direct_count: usize, lit_count: usize) ShaderVariant {
    return if (merge_count == 0 and direct_count == shape_count and lit_count == 0) .Lean else .Full;
}

/// The kernels a layer's pass is split into (RayQueue, SDFKernels.zig)
pub const Kernel = enum {
    /// a ray per pixel, its first segment traced, and queued if it goes on
    First,
    /// the next surface of each queued ray
    FindNext,
    /// each hit FindNext found colored, and its ray queued again if it goes on
    ColorNext,
    /// the pixels First had no room to queue, each traced in one go
    Overflow,

    /// The name build_shaders.zig gives this kernel's compiles after the variant's
    pub fn Suffix(self: Kernel) []const u8 {
        return switch (self) {
            .First => "",
            .FindNext => "FindNext",
            .ColorNext => "ColorNext",
            .Overflow => "Overflow",
        };
    }
};

/// The side of First's thread groups, 8 by 8 pixels (the shaders' group_size). The others run RayQueue.GROUP_SIZE
/// threads in a row, one per queued ray, hit or pixel
pub const FIRST_GROUP_SIZE: u32 = 8;

/// The compile of `kernel` for `variant` of `layer`'s pass, as build_shaders.zig names it: the layer's shader, the
/// variant's name, then the kernel's. Null for one that isn't compiled: the heatmap's pass isn't split, so it has only a
/// First
pub fn ShaderName(comptime layer: RayQueue.Layer, comptime kernel: Kernel, comptime variant: ShaderVariant) ?[]const u8 {
    if (variant == .Heatmap and kernel != .First) return null;
    const layer_name = switch (layer) {
        .Overlay => "SDFComputeOverlay",
        .Game => "SDFComputeGame",
    };
    const variant_name = switch (variant) {
        .Full => "",
        .Lean => "Lean",
        .Heatmap => "Heatmap",
    };
    return layer_name ++ variant_name ++ comptime kernel.Suffix();
}

/// How many kernels a layer's pass runs: First, then, unless it's the heatmap's, which isn't split, Overflow for the
/// pixels First had no room to queue and a FindNext and ColorNext for each round its see-through surfaces need
/// (RayQueue.RoundsFor). Without any see-through surface no ray goes on, so First is the whole pass
pub fn KernelCount(variant: ShaderVariant, see_through_surfaces: u32) usize {
    const rounds = Rounds(variant, see_through_surfaces);
    return if (rounds == 0) 1 else 2 + 2 * @as(usize, rounds);
}

/// One kernel of a layer's pass: which, and the queue's lists it uses (RayQueue.Lists)
pub const KernelStep = struct {
    Kernel: Kernel,
    Lists: RayQueue.Lists,
};

/// The `step`th kernel (below KernelCount) of `layer`'s pass: First, Overflow, then each round's FindNext and ColorNext.
/// `capacity` is how many entries the queue has room for
pub fn StepOf(step: usize, variant: ShaderVariant, see_through_surfaces: u32, layer: RayQueue.Layer, capacity: u32) KernelStep {
    const rounds = Rounds(variant, see_through_surfaces);
    const round: u32 = @intCast(step / 2);
    const kernel: Kernel = if (step == 0) .First else if (step == 1) .Overflow else if (step % 2 == 0) .FindNext else .ColorNext;
    var lists: RayQueue.Lists = switch (kernel) {
        .First => .{ .Out = RayQueue.QueueCounter(layer, 1), .Last = @intFromBool(rounds == 0), .Overflow = RayQueue.OverflowCounter(layer) },
        .Overflow => .{ .In = RayQueue.OverflowCounter(layer) },
        .FindNext => .{ .In = RayQueue.QueueCounter(layer, round), .Out = RayQueue.HitCounter(layer, round) },
        .ColorNext => .{ .In = RayQueue.HitCounter(layer, round), .Out = RayQueue.QueueCounter(layer, round + 1), .Last = @intFromBool(round == rounds) },
    };
    lists.Capacity = capacity;
    return .{ .Kernel = kernel, .Lists = lists };
}

fn Rounds(variant: ShaderVariant, see_through_surfaces: u32) u32 {
    return if (variant == .Heatmap) 0 else RayQueue.RoundsFor(see_through_surfaces);
}
