//! Script variables for an asset file used as it is, not an object made from it: IM.Texture (a picture) and IM.Audio (a
//! sound). It names the file, dropped on it in the editor, and is handed to a component's asset field with PutIn:
//!     Icon: IM.Texture = .none,
//!     self.Icon.PutIn(&icon_quad.GetComponentMut(IM.EntityComponents.SurfaceComponent).?.mTexture);
//! mFile holds a reference on the file's asset, so the engine keeps the count (ScriptValues.RetainRefs, ReleaseRefs).
//! A script reads one and calls PutIn but never assigns one: a copy of the handle would be released twice
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const RefMap = @import("../ECSObjects/ECSObject.zig").RefMap;
const Inspector = @import("../UI/Inspector.zig");
const ObjectFile = @import("ObjectFile.zig");

/// A picture: what a SurfaceComponent's texture takes
pub const Texture = AssetVar("Texture", &.{ ".png", ".jpg", ".jpeg" }, true);
/// A sound: what an AudioComponent's audio takes
pub const Audio = AssetVar("Audio", &.{ ".mp3", ".wav", ".flac" }, false);

fn AssetVar(comptime label: []const u8, comptime extensions: []const []const u8, comptime thumbnail: bool) type {
    return struct {
        const Self = @This();

        /// The files it takes
        pub const EXTENSIONS = extensions;

        pub const none: Self = .{};

        mFile: AssetHandle = .uninit,

        /// Puts the file in `field`, a component's asset field (SurfaceComponent.mTexture, AudioComponent.mAudioAsset),
        /// with a reference of its own, giving back the one it had. An unset variable empties the field
        pub fn PutIn(self: Self, field: *AssetHandle) void {
            self.mFile.RetainAsset();
            field.ReleaseAsset();
            field.* = self.mFile;
        }

        /// Takes a reference on the file for a copy of this variable
        pub fn Retain(self: Self) void {
            self.mFile.RetainAsset();
        }

        /// Gives back this variable's reference on the file
        pub fn Release(self: *Self) void {
            self.mFile.ReleaseAsset();
        }

        /// Whether it has anything worth saving
        pub fn IsSet(self: Self) bool {
            return self.mFile.IsIDValid();
        }

        /// Nothing to point anywhere: it holds no object, and the file's asset manager is the one every world shares
        pub fn Retarget(_: *Self, _: *WorldManager) void {}
        pub fn RemapRefs(_: *Self, _: *const RefMap, _: *WorldManager) void {}

        pub fn UIRender(self: *Self, ui: *Inspector.Builder) !void {
            try ui.Asset(&self.mFile, label, EXTENSIONS, .{ .Thumbnail = thumbnail });
        }

        /// The file as every asset reference is written, left out when it isn't set
        pub fn jsonStringify(self: *const Self, jw: anytype) !void {
            try jw.beginObject();
            if (self.mFile.IsIDValid()) {
                try jw.objectField("File");
                try jw.write(self.mFile);
            }
            try jw.endObject();
        }

        /// Takes the file from `value`, a JSON object jsonStringify made (see ObjectFile.FileWithExtension: one it can't
        /// use leaves it as it is)
        pub fn ReadFile(self: *Self, engine_context: *EngineContext, value: std.json.Value) !void {
            const handle = ObjectFile.FileWithExtension(engine_context, value, EXTENSIONS) orelse return;
            self.mFile.ReleaseAsset();
            self.mFile = handle;
        }
    };
}
