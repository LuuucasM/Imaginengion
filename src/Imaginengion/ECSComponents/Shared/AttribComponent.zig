const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");

const JsonUtils = @import("../../Serializer/JsonUtils.zig");

const AttribComponent = @This();

pub const ValueEnum = enum {
    uint32,
    int32,
    float32,
    bool,
};

pub const ValueTypes = union(ValueEnum) {
    uint32: u32,
    int32: i32,
    float32: f32,
    bool: bool,
    pub const default: ValueTypes = .{ .uint32 = 0 };

    /// The value as a float of `float_type` (f32, f64...), whatever its type: 1 or 0 for a bool
    pub fn AsFloat(self: ValueTypes, comptime float_type: type) float_type {
        comptime std.debug.assert(_VerifyFloatType(float_type));
        return switch (self) {
            .uint32 => |v| @floatFromInt(v),
            .int32 => |v| @floatFromInt(v),
            .float32 => |v| @floatCast(v),
            .bool => |v| if (v) 1 else 0,
        };
    }

    /// Sets the value from a float, keeping its type: rounded to the nearest whole number for the integer types (u32
    /// stopping at 0 and both at the ends of their range), and true for anything but 0 for a bool
    pub fn SetFromFloat(self: *ValueTypes, value: f64) void {
        switch (self.*) {
            .uint32 => |*v| v.* = @intFromFloat(std.math.clamp(@round(value), 0, std.math.maxInt(u32))),
            .int32 => |*v| v.* = @intFromFloat(std.math.clamp(@round(value), std.math.minInt(i32), std.math.maxInt(i32))),
            .float32 => |*v| v.* = @floatCast(value),
            .bool => |*v| v.* = value != 0,
        }
    }
};

mData: ValueTypes = .default,

pub const Editable: bool = true;
pub const Name: []const u8 = "AttribComponent";

pub fn Deinit(_: *AttribComponent, _: *EngineContext, _: std.mem.Allocator) void {}

pub fn UIRender(self: *AttribComponent, ui: *Inspector.Builder) !void {
    try ui.Union(&self.mData, "Value", .{});
}

//the value is written as { "<type>": value }, which is how std.json handles a tagged union
const Json = JsonUtils.JsonFields(AttribComponent, .{ .Data = "mData" });
pub const jsonStringify = Json.jsonStringify;
pub const jsonParse = Json.jsonParse;

fn _VerifyFloatType(float_type: type) bool {
    const type_info = @typeInfo(float_type);
    if (type_info == .float) return true else return false;
}
