//! One value of an enum the game defines in a project .zig file (see EnumAsset): game data like a game's state, kept on
//! an object for its scripts to read and change, the way an AttribComponent keeps a number.
//!     //GameState.zig
//!     pub const GameState = enum { Playing, Paused, GameOver };
//!     //a script
//!     const GameState = @import("GameState").GameState;
//!     if (state.Get(GameState) == .Paused) ...
//!     try state.Set(GameState.Playing);
//! The value and the enum are kept by name (EnumValue), so reordering or adding values never changes what it holds, and
//! a built game needs neither the file nor parsing it. The file is only the editor's, for the dropdown of values
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const EnumValue = @import("EnumValue.zig");

const EnumComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "EnumComponent";

/// The longest an enum's or a value's name can be, in bytes
pub const MAX_NAME_LEN = EnumValue.MAX_NAME_LEN;

mValue: EnumValue = .{},

pub fn Deinit(self: *EnumComponent, _: *EngineContext, _: std.mem.Allocator) void {
    self.mValue.Deinit();
}

pub fn Clone(self: *const EnumComponent, _: *EngineContext, _: std.mem.Allocator) !EnumComponent {
    return .{ .mValue = self.mValue.Clone() };
}

/// The enum's name, empty while no file is set
pub fn GetEnumName(self: *const EnumComponent) []const u8 {
    return self.mValue.GetEnumName();
}

/// The value's name, empty while none is picked
pub fn GetName(self: *const EnumComponent) []const u8 {
    return self.mValue.GetName();
}

/// The value as the enum T (the enum from the file, e.g. @import("GameState").GameState). Null if it holds another
/// enum, or a name T hasn't (none picked yet, or a value renamed or removed since)
pub fn Get(self: *const EnumComponent, comptime T: type) ?T {
    return self.mValue.Get(T);
}

/// Sets the value to `value`, of the enum from the file. error.WrongEnum if this holds another enum
pub fn Set(self: *EnumComponent, value: anytype) error{ WrongEnum, NameTooLong }!void {
    try self.mValue.Set(value);
}

pub fn UIRender(self: *EnumComponent, ui: *Inspector.Builder) !void {
    try self.mValue.UIRender(ui, "Enum", OnEnumFileChanged);
}

fn OnEnumFileChanged(component: *anyopaque) void {
    const self: *EnumComponent = @ptrCast(@alignCast(component));
    self.mValue.FileChanged();
}

const Saved = struct {
    EnumFile: AssetHandle = .uninit,
    Enum: []const u8 = "",
    Value: []const u8 = "",
};

pub fn jsonStringify(self: *const EnumComponent, jw: anytype) !void {
    try jw.write(Saved{ .EnumFile = self.mValue.mFile, .Enum = self.GetEnumName(), .Value = self.GetName() });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!EnumComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    return .{ .mValue = .FromNames(saved.EnumFile, saved.Enum, saved.Value) };
}
