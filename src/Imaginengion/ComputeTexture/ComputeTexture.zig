const builtin = @import("builtin");
const TextureFormat = @import("../ECSComponents/AComponents.zig").Texture2D.TextureFormat;
const EngineContext = @import("../Core/EngineContext.zig");
const GPUAllocator = @import("../Core/GPUAllocator.zig");

pub fn ComputeStorageTexture(comptime format: TextureFormat) type {
    return struct {
        const Self = @This();
        const Impl = switch (builtin.os.tag) {
            .windows => @import("SDLComputeTexture.zig").SDLComputeStorageTexture,
            else => @compileError("Not supported yet"),
        };
        const ImplType = Impl(format);

        _Impl: ImplType,

        pub const empty: Self = .{
            ._Impl = .empty,
        };

        pub fn Init(self: *Self, engine_context: *EngineContext, owner: GPUAllocator.Owner, width: usize, height: usize) !void {
            try self._Impl.Init(engine_context, owner, width, height);
        }

        pub fn Deinit(self: *Self, engine_context: *EngineContext) void {
            self._Impl.Deinit(engine_context);
        }

        /// `owner` is who the texture is for (GPUAllocator.Owner): the world of the player it draws
        pub fn Resize(self: *Self, engine_context: *EngineContext, owner: GPUAllocator.Owner, width: usize, height: usize) !void {
            try self._Impl.Resize(engine_context, owner, width, height);
        }

        pub fn Invalidate(self: *Self, engine_context: *EngineContext) !void {
            try self._Impl.Invalidate(engine_context);
        }

        /// `buffers` are bound read-write after the texture, in order, and never cycled (SDFRayQueue.Buffers)
        pub fn BeginComputePass(self: *Self, engine_context: *EngineContext, cycle: bool, buffers: []const *anyopaque) *anyopaque {
            return self._Impl.BeginComputePass(engine_context, cycle, buffers);
        }

        pub fn EndComputePass(self: Self, pass: *anyopaque) void {
            self._Impl.EndComputePass(pass);
        }

        pub fn Clear(self: *Self, engine_context: *EngineContext, color: [4]f32) void {
            self._Impl.Clear(engine_context, color);
        }

        pub fn BindSampler(self: Self, render_pass: *anyopaque, slot: u32) void {
            self._Impl.BindSampler(render_pass, slot);
        }

        pub fn IsCreated(self: Self) bool {
            return self._Impl.IsCreated();
        }

        pub fn GetTexture(self: Self) *anyopaque {
            return self._Impl.GetTexture();
        }

        pub fn GetWidth(self: Self) usize {
            return self._Impl.GetWidth();
        }

        pub fn GetHeight(self: Self) usize {
            return self._Impl.GetHeight();
        }

        /// Who its GPU memory is for (GPUAllocator.Owner): the world of the player it draws
        pub fn GetOwner(self: Self) GPUAllocator.Owner {
            return self._Impl.GetOwner();
        }
    };
}
