const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");

/// On an asset whose last load failed, with what it was loaded as. AManager.GetAsset hands back the default asset for that
/// without trying again, since loading the same file a second time fails the same way (and some
/// loads, like a font's atlas generation, take seconds). A change to the file is what clears it,
/// through the FileUpdate event, so the next GetAsset tries the new contents.
/// Kept for each kind on its own: a .zig file that can't be a data file can still be a script
const LoadFailedComponent = @This();

pub const Name: []const u8 = "LoadFailedComponent";

/// A bit for each asset type, by its place in the asset ECS's list of components. Never none
mKinds: u64 = 0,

pub fn Deinit(_: *LoadFailedComponent, _: *EngineContext, _: std.mem.Allocator) void {}

pub fn Has(self: LoadFailedComponent, kind: usize) bool {
    return self.mKinds & Bit(kind) != 0;
}

pub fn Bit(kind: usize) u64 {
    return @as(u64, 1) << @intCast(kind);
}
