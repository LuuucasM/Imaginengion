//! The kernels a layer's pass is split into (RayQueue), the same for both layers: each layer's shader gives its marcher
//! and what a finished pixel's color becomes on the way to the texture. Every queued ray's entry stays at the place A
//! gave it; the lists between the kernels hold those places. Pixels A had no room to queue are traced in one go by the
//! overflow kernel, which runs right after A
const std = @import("std");
const SDFShared = @import("SDFSharedData.zig");
const spirv = std.spirv;

const Vec4 = @import("IM").Vec4;
const Ray = @import("IM").CameraRay.Ray;
const RayState = @import("IM").RayState;
const RayQueue = @import("IM").RayQueue;
const StoredHit = @import("IM").StoredHit;

const Entries = SDFShared.QueueEntriesSSBO;
const Counters = SDFShared.CountersSSBO;

/// What a pixel's finished color is handed to: the layer's own way of writing it (`pixel` is RayQueue.PackPixel's)
pub const Finished = fn (pixel: u32, color: Vec4(f32)) void;

/// Kernel A's: traces `ray`'s first segment and no more, so A never loops. A ray that goes on through it is queued for
/// the first B, or, when the queue is full, its pixel put on the overflow list, and null comes back, since a later
/// kernel finishes its pixel. Otherwise the color the ray comes out with. When no round runs after (Lists.Last), no
/// surface in the pass is see-through, so none goes on
pub fn TraceFirst(marcher: anytype, ray: Ray, pixel: u32) ?Vec4(f32) {
    const lists = SDFShared.ListsUBO.*;
    var state = RayState.Begin(ray);
    if (!marcher.Step(&state, SDFShared.imageSampleExplicitLod, SDFShared.TexturesArray) or lists.Last != 0) return marcher.Finish(state);

    const counter = &Counters.ptr[lists.Out];
    const place = SDFShared.atomicAdd(&counter.Count, 1);
    if (place < lists.Capacity) {
        if (place % RayQueue.GROUP_SIZE == 0) _ = SDFShared.atomicAdd(&counter.GroupsX, 1);
        Entries.ptr[place].State = state;
        Entries.ptr[place].Pixel = pixel;
        SDFShared.QueuedSSBO.ptr[place] = place;
        return null;
    }
    //only the pixel: the overflow kernel traces it again from the start, so the list needs no room for a ray
    const overflow = &Counters.ptr[lists.Overflow];
    const at = SDFShared.atomicAdd(&overflow.Count, 1);
    if (at % RayQueue.GROUP_SIZE == 0) _ = SDFShared.atomicAdd(&overflow.GroupsX, 1);
    SDFShared.OverflowSSBO.ptr[at] = pixel;
    return null;
}

/// The overflow kernel: traces the ray of each pixel A had no room to queue (Lists.In) to the end in one go, one thread
/// each. `ray_for` makes the ray of a pixel the way A did
pub fn TraceOverflow(marcher: anytype, comptime ray_for: fn (x: u32, y: u32) Ray, comptime finished: Finished) void {
    const lists = SDFShared.ListsUBO.*;
    const i = spirv.global_invocation_id[0];
    if (i >= Counters.ptr[lists.In].Count) return;

    const pixel = SDFShared.OverflowSSBO.ptr[i];
    finished(pixel, marcher.Trace(ray_for(RayQueue.PixelX(pixel), RayQueue.PixelY(pixel)), SDFShared.imageSampleExplicitLod, SDFShared.TexturesArray));
}

/// Kernel B: finds the next surface of each ray queued for this round (Lists.In), one thread each. One that ends on
/// nothing is finished; for the rest the hit is kept with the ray and its place added to the round's hits (Lists.Out)
pub fn FindNext(marcher: anytype, comptime finished: Finished) void {
    const lists = SDFShared.ListsUBO.*;
    const i = spirv.global_invocation_id[0];
    //A counts every ray it tried to queue, so the count can run past what fit
    if (i >= @min(Counters.ptr[lists.In].Count, lists.Capacity)) return;

    const place = SDFShared.QueuedSSBO.ptr[i];
    var state = Entries.ptr[place].State;
    const surface = marcher.FindSurface(state, SDFShared.imageSampleExplicitLod, SDFShared.TexturesArray);
    if (!surface.Found) {
        marcher.AddMiss(&state);
        finished(Entries.ptr[place].Pixel, marcher.Finish(state));
        return;
    }
    Entries.ptr[place].Hit = StoredHit.From(surface);

    const counter = &Counters.ptr[lists.Out];
    const at = SDFShared.atomicAdd(&counter.Count, 1);
    if (at % RayQueue.GROUP_SIZE == 0) _ = SDFShared.atomicAdd(&counter.GroupsX, 1);
    SDFShared.HitsSSBO.ptr[at] = place;
}

/// Kernel C: colors each hit B found this round (Lists.In), one thread each. A ray that goes on through its surface is
/// queued for the next round (Lists.Out), the rest finished. After the last round (Lists.Last) every ray is finished
/// with what is in front of it so far, the way one that runs out of segments is
pub fn ColorNext(marcher: anytype, comptime finished: Finished) void {
    const lists = SDFShared.ListsUBO.*;
    const i = spirv.global_invocation_id[0];
    if (i >= Counters.ptr[lists.In].Count) return;

    const place = SDFShared.HitsSSBO.ptr[i];
    const entry = Entries.ptr[place];
    var state = entry.State;
    if (marcher.ColorSurface(&state, entry.Hit.Hit(), SDFShared.imageSampleExplicitLod, SDFShared.TexturesArray) and lists.Last == 0) {
        Entries.ptr[place].State = state;
        const counter = &Counters.ptr[lists.Out];
        const at = SDFShared.atomicAdd(&counter.Count, 1);
        if (at % RayQueue.GROUP_SIZE == 0) _ = SDFShared.atomicAdd(&counter.GroupsX, 1);
        SDFShared.QueuedSSBO.ptr[at] = place;
        return;
    }
    finished(entry.Pixel, marcher.Finish(state));
}
