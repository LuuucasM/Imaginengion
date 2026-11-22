//! Names for a set of numbered bits the editor shows as checkboxes: the collision layers (Physics/CollisionLayers.zig),
//! the light channels (LightComponent.ChannelNames). Whatever uses the bits only ever sees the bits: the names are for
//! the editor, shown beside the checkboxes and renamed in a names panel (EditorPanels/LayerNamesPanel.zig). A new
//! project's names are the bits' numbers, from "1". Kept per project, in ProjectSettings/<settings_name>.json (see
//! Project.zig), each set in a file of its own
const std = @import("std");
const EngineContext = @import("EngineContext.zig");

/// The longest a name is, in bytes. A longer one is cut short
const MAX_LEN = 32;

/// `count` names, kept in ProjectSettings/`settings_name`.json
pub fn LayerNames(comptime count: usize, comptime settings_name: []const u8) type {
    return struct {
        const Self = @This();

        /// How many names there are, one per bit
        pub const COUNT = count;
        /// The longest a name is, in bytes. A longer one is cut short
        pub const MAX_NAME_LEN = MAX_LEN;

        /// Each bit's number, from 1
        const DEFAULT_NAMES = blk: {
            @setEvalBranchQuota(20_000);
            var names: [COUNT]Name = undefined;
            for (&names, 0..) |*name, layer| name.* = Name.Of(std.fmt.comptimePrint("{d}", .{layer + 1}));
            break :blk names;
        };

        mNames: [COUNT]Name = DEFAULT_NAMES,
        /// Goes up whenever a name changes, so what shows the names can tell it has to show them again
        mVersion: u32 = 0,

        /// The name of bit `layer`
        pub fn GetName(self: *const Self, layer: usize) []const u8 {
            const name = &self.mNames[layer];
            return name.mBytes[0..name.mLen];
        }

        /// Every name, in bit order, as the inspector's checkboxes take them (Inspector.FlagsOptions.Names). Good until
        /// the next rename
        pub fn AllNames(self: *const Self) [COUNT][]const u8 {
            var names: [COUNT][]const u8 = undefined;
            for (&names, 0..) |*name, layer| name.* = self.GetName(layer);
            return names;
        }

        /// Renames bit `layer`. An empty name puts its number back, and one longer than MAX_LEN is cut short,
        /// never part way through a character
        pub fn SetName(self: *Self, layer: usize, text: []const u8) void {
            const trimmed = std.mem.trim(u8, text, " \t");
            const name = if (trimmed.len == 0) DEFAULT_NAMES[layer] else Name.Of(trimmed[0..CutLength(trimmed)]);
            if (std.mem.eql(u8, name.mBytes[0..name.mLen], self.GetName(layer))) return;
            self.mNames[layer] = name;
            self.mVersion +%= 1;
        }

        //=========================================== PROJECT SETTINGS ===========================================

        pub const ProjectSettingsName = settings_name;

        const SettingsFile = struct {
            /// every bit's name, in bit order
            Names: []const []const u8 = &.{},
        };

        pub fn SaveProjectSettings(self: *Self, _: *EngineContext, write_stream: *std.json.Stringify) !void {
            const names = self.AllNames();
            try write_stream.write(SettingsFile{ .Names = &names });
        }

        /// The names in the settings. A bit the settings have no name for gets its number
        pub fn LoadProjectSettings(self: *Self, engine_context: *EngineContext, scanner: *std.json.Scanner) !void {
            try self.ResetProjectSettings(engine_context);
            const settings = try std.json.innerParse(SettingsFile, engine_context.Scratch(), scanner, .{
                .allocate = .alloc_always,
                .max_value_len = std.json.default_max_value_len,
            });
            for (settings.Names[0..@min(settings.Names.len, COUNT)], 0..) |name, layer| self.SetName(layer, name);
        }

        /// Back to a new project's names, the bits' numbers
        pub fn ResetProjectSettings(self: *Self, _: *EngineContext) !void {
            self.mNames = DEFAULT_NAMES;
            self.mVersion +%= 1;
        }
        //========================================= END PROJECT SETTINGS =========================================
    };
}

const Name = struct {
    mBytes: [MAX_LEN]u8 = @splat(0),
    mLen: u8 = 0,

    fn Of(text: []const u8) Name {
        var name: Name = .{};
        name.mLen = @intCast(text.len);
        @memcpy(name.mBytes[0..text.len], text);
        return name;
    }
};

/// How much of `text` fits in a name: all of it, or as much as fits without splitting a UTF-8 character
fn CutLength(text: []const u8) usize {
    if (text.len <= MAX_LEN) return text.len;
    var len: usize = MAX_LEN;
    //a byte 10xxxxxx continues the character before it
    while (len > 0 and text[len] & 0xC0 == 0x80) len -= 1;
    return len;
}
