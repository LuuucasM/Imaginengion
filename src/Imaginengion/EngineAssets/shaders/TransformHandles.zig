//! The editor's move handles, painted over the editor camera's finished image (Renderer/TransformHandles.zig): a thread
//! per pixel of the rectangle they can land in, each testing its ray against the few handle shapes and painting the
//! nearest one hit over what is there. Nothing else is read, so this is the whole pass
const std = @import("std");
const SDFShared = @import("SDFSharedData.zig");
const spirv = std.spirv;

const Handles = @import("IM").TransformHandles;

const HandlesUBO = @extern(*addrspace(.uniform) Handles.Uniform, .{ .name = "HandlesUBO", .decoration = .{ .descriptor = .{ .set = 2, .binding = 0 } } });

export fn main() callconv(.{ .spirv_kernel = .{ .x = Handles.GROUP_SIZE, .y = Handles.GROUP_SIZE, .z = 1 } }) void {
    //copied out whole: a pointer to a uniform can't be kept in a variable
    const handles = HandlesUBO.*;
    const global = spirv.global_invocation_id;
    if (global[0] >= handles.RectWidth or global[1] >= handles.RectHeight) return;
    const x = handles.RectX + global[0];
    const y = handles.RectY + global[1];

    const ray = Handles.PixelRay(handles, x, y);
    const nearest = Handles.Nearest(handles, ray) orelse return;
    const color = Handles.ShadeHit(nearest.Shape, nearest.Hit, ray);
    std.spirv.imageWrite(SDFShared.OutTexture, u32, .{ x, y }, color.ToVector());
}
