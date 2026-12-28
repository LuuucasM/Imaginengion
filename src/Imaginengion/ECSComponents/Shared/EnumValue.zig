//! One value of an enum the game defines in a project .zig file (see EnumAsset), kept by name: what an EnumComponent
//! holds as game data, and what an ActionComponent says it is. Not a component itself, a part of those two.
//!     //GameState.zig
//!     pub const GameState = enum { Playing, Paused, GameOver };
//!     //a script
//!     if (value.Get(GameState) == .Paused) ...
//!     try value.Set(GameState.Playing);
//! The value and the enum are kept by name, so reordering or adding values never changes what it holds, and a built game
//! needs neither the file nor parsing it. The file is only the editor's, for the dropdown of values. The names are also
//! kept as one number (Hash), worked out whenever they change, for comparing values without comparing text.
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const EnumAsset = @import("../Asset/EnumAsset.zig");

const EnumValue = @This();

/// The longest an enum's or a value's name can be, in bytes
pub const MAX_NAME_LEN = 64;

/// A name kept in the value itself, so it never allocates and copies with it
pub const ShortName = struct {
    mBytes: [MAX_NAME_LEN]u8 = @splat(0),
    mLen: u8 = 0,

    pub fn Get(self: *const ShortName) []const u8 {
        return self.mBytes[0..self.mLen];
    }

    pub fn Set(self: *ShortName, text: []const u8) error{NameTooLong}!void {
        if (text.len > MAX_NAME_LEN) return error.NameTooLong;
        self.* = .{};
        @memcpy(self.mBytes[0..text.len], text);
        self.mLen = @intCast(text.len);
    }
};

/// The .zig file the enum is in, for the editor's dropdown of its values
mFile: AssetHandle = .uninit,
/// The enum's name, its file's name: which enum Get and Set take
mEnumName: ShortName = .{},
/// The value's name, empty for none picked yet
mValueName: ShortName = .{},
/// HashOfNames of the two names, 0 while no value is picked
mHash: u64 = 0,

/// Lets go of its file
pub fn Deinit(self: *EnumValue) void {
    self.mFile.ReleaseAsset();
}

/// A copy, which releases the file itself, so it takes its own reference
pub fn Clone(self: *const EnumValue) EnumValue {
    self.mFile.RetainAsset();
    return self.*;
}

/// The enum's name, empty while no file is set
pub fn GetEnumName(self: *const EnumValue) []const u8 {
    return self.mEnumName.Get();
}

/// The value's name, empty while none is picked
pub fn GetName(self: *const EnumValue) []const u8 {
    return self.mValueName.Get();
}

/// The two names as one number, 0 while no value is picked: equal for two values of the same enum with the same name
pub fn Hash(self: *const EnumValue) u64 {
    return self.mHash;
}

/// The value as the enum T (the enum from the file, e.g. @import("GameState").GameState). Null if it holds another
/// enum, or a name T hasn't (none picked yet, or a value renamed or removed since)
pub fn Get(self: *const EnumValue, comptime T: type) ?T {
    if (@typeInfo(T) != .@"enum") @compileError("EnumValue.Get takes the enum type, not " ++ @typeName(T));
    if (!std.mem.eql(u8, self.GetEnumName(), comptime EnumNameOf(T))) return null;
    return std.meta.stringToEnum(T, self.GetName());
}

/// Sets the value to `value`, of the enum from the file. error.WrongEnum if this holds another enum
pub fn Set(self: *EnumValue, value: anytype) error{ WrongEnum, NameTooLong }!void {
    const T = @TypeOf(value);
    if (@typeInfo(T) != .@"enum") @compileError("EnumValue.Set takes a value of the enum, not " ++ @typeName(T));
    if (!std.mem.eql(u8, self.GetEnumName(), comptime EnumNameOf(T))) return error.WrongEnum;
    try self.SetValueName(@tagName(value));
}

/// A value read back from a save: the names it was saved with, kept even if the file has since lost them
pub fn FromNames(file: AssetHandle, enum_name: []const u8, value_name: []const u8) EnumValue {
    var value = EnumValue{ .mFile = file };
    //a name too long for it was never saved by it: a hand edit, left empty
    value.mEnumName.Set(enum_name) catch {};
    value.mValueName.Set(value_name) catch {};
    value.mHash = HashOfNames(value.GetEnumName(), value.GetName());
    return value;
}

/// HashOfNames of an enum value known when the code is built: `comptime HashOf(GameState.Paused)`
pub fn HashOf(comptime value: anytype) u64 {
    const T = @TypeOf(value);
    if (@typeInfo(T) != .@"enum") @compileError("EnumValue.HashOf takes a value of an enum, not " ++ @typeName(T));
    return comptime HashOfNames(EnumNameOf(T), @tagName(value));
}

/// The number for the value `value_name` of the enum `enum_name`, 0 for no value. Works at compile time
pub fn HashOfNames(enum_name: []const u8, value_name: []const u8) u64 {
    if (value_name.len == 0) return 0;
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(enum_name);
    hasher.update(".");
    hasher.update(value_name);
    return hasher.final();
}

/// An enum's name: the last part of its type's name, @import("GameState").GameState's is GameState
pub fn EnumNameOf(comptime T: type) []const u8 {
    const full = @typeName(T);
    return full[if (std.mem.lastIndexOfScalar(u8, full, '.')) |dot| dot + 1 else 0..];
}

fn SetValueName(self: *EnumValue, name: []const u8) error{NameTooLong}!void {
    try self.mValueName.Set(name);
    self.mHash = HashOfNames(self.GetEnumName(), self.GetName());
}

/// After its file was changed in the editor: its enum is the one named after the file, and a value of the enum that was
/// there means nothing in it
pub fn FileChanged(self: *EnumValue) void {
    const enum_name = if (self.mFile.IsIDValid()) std.fs.path.stem(self.mFile.GetFileMetaData().mRelPath.items) else "";
    if (std.mem.eql(u8, enum_name, self.GetEnumName())) return;
    self.mEnumName.Set(enum_name) catch {
        std.log.err("An enum's name can be at most {d} characters, {s} is longer", .{ MAX_NAME_LEN, enum_name });
        self.mEnumName = .{};
    };
    self.mValueName = .{};
    self.mHash = 0;
}

/// Its rows: the file, and once there is one the dropdown of its values. `on_file_changed` is the owning component's,
/// handed the whole component, and has to call FileChanged on this
pub fn UIRender(self: *EnumValue, ui: *Inspector.Builder, file_label: []const u8, on_file_changed: Inspector.OnChange) !void {
    try ui.Asset(&self.mFile, file_label, &.{".zig"}, .{ .OnChange = on_file_changed, .Rebuilds = true });
    if (!self.mFile.IsIDValid()) return;

    //the file's values as they are now: the panel is built again when the file changes
    const enum_asset = try self.mFile.GetAsset(ui.mEngineContext, EnumAsset, .Now);
    const value = self.GetName();
    if (value.len > 0 and enum_asset.IndexOf(value) == null) {
        var buffer: [MAX_NAME_LEN * 2 + 32]u8 = undefined;
        try ui.Note(try std.fmt.bufPrint(&buffer, "\"{s}\" is no longer in {s}", .{ value, self.GetEnumName() }));
    }
    //the whole value, since which name is which depends on its file
    try ui.Choice(self, "Value", enum_asset.mNames.items, &VALUE_ACCESS, .{});
}

/// Whether its file changed last frame, which its dropdown of values is read from
pub fn FileChangedOnDisk(self: *const EnumValue, engine_context: *EngineContext) bool {
    return self.mFile.IsIDValid() and engine_context.mAssetManager.FileChanged(self.mFile.mID);
}

/// The value as its place among its file's values, read from the whole value. One that isn't among them (renamed,
/// removed, none picked) is past the end, which the dropdown shows as no choice
const VALUE_ACCESS = Inspector.Access{
    .Read = struct {
        fn Read(field: *anyopaque) Inspector.Value {
            const self: *const EnumValue = @ptrCast(@alignCast(field));
            const enum_asset = self.LoadedAsset() orelse return .{ .Choice = std.math.maxInt(usize) };
            return .{ .Choice = enum_asset.IndexOf(self.GetName()) orelse std.math.maxInt(usize) };
        }
    }.Read,
    .Write = struct {
        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Inspector.Value) anyerror!void {
            const self: *EnumValue = @ptrCast(@alignCast(field));
            const enum_asset = self.LoadedAsset() orelse return;
            if (written.Choice >= enum_asset.mNames.items.len) return;
            const name = enum_asset.mNames.items[written.Choice];
            self.SetValueName(name) catch std.log.err("A value's name can be at most {d} characters, {s} is longer", .{ MAX_NAME_LEN, name });
        }
    }.Write,
};

fn LoadedAsset(self: *const EnumValue) ?*EnumAsset {
    if (!self.mFile.IsIDValid()) return null;
    return self.mFile.mManager.GetLoadedAsset(EnumAsset, self.mFile.mID);
}
