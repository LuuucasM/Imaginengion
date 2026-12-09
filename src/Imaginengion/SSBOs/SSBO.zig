const std = @import("std");
const builtin = @import("builtin");
const EngineContext = @import("../Core/EngineContext.zig");
/// The shader stage a storage buffer is read in
pub const Stage = enum { Vertex, Fragment, Compute };
const Tracy = @import("../Core/Tracy.zig");
const SSBO = @This();

const Impl = switch (builtin.os.tag) {
    .windows => @import("SDLGPUSSBO.zig"),
    else => @compileError("This shouldnt happne"),
};

mImpl: Impl = .empty,

/// `name` says what it is for, a string that lasts as long as the program, shown with its GPU memory
pub fn Init(self: *SSBO, engine_context: *EngineContext, name: []const u8, size: usize, slot: usize, stage: Stage) void {
    self.mImpl.Init(engine_context, name, size, slot, stage);
}

pub fn Deinit(self: *SSBO, engine_context: *EngineContext) void {
    self.mImpl.Deinit(engine_context);
}

pub fn Bind(self: SSBO, render_pass: *anyopaque) void {
    self.mImpl.Bind(render_pass);
}

pub fn Unbind(self: SSBO) void {
    self.mImpl.Unbind();
}

/// Uploads in `copy_pass` (RenderPlatform.BeginCopyPass)
pub fn SetData(self: *SSBO, engine_context: *EngineContext, copy_pass: *anyopaque, data: *anyopaque, size: usize, offset: u32) bool {
    const setdata_zone = Tracy.ZoneInit("SSBO::SetData", @src());
    defer setdata_zone.Deinit();
    return self.mImpl.SetData(engine_context, copy_pass, data, size, offset);
}

pub fn GetBuffer(self: SSBO) *anyopaque {
    return self.mImpl.GetBuffer();
}

pub fn GetBinding(self: SSBO) usize {
    return self.mImpl.GetBinding();
}
