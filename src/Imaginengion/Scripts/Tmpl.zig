//! A script variable for a template, something a game makes many of (bullets, enemies, pipes): IM.Tmpl(Entity), or
//! Tmpl(SceneLayer), (Player), (GameContext). It names the template's file, dropped on it in the editor, and Spawn
//! makes a new copy of it each call, with no UUIDs: a copy only lives while the game runs, is never saved, and nothing
//! saved can point at it (what inside it points at another part of it points at the copy's own). For one specific
//! thing loaded with its UUIDs, like a level or a menu, see IM.ObjectFile (Scripts/ObjectFile.zig).
//! mFile holds a reference on the file's asset, so the engine keeps the count (ScriptValues.RetainRefs, ReleaseRefs).
//! A script reads one and calls Spawn but never assigns one: a copy of the handle would be released twice
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const RefMap = @import("../ECSObjects/ECSObject.zig").RefMap;
const Inspector = @import("../UI/Inspector.zig");
const ObjectFile = @import("ObjectFile.zig");
const AssetsUsed = @import("../ECSManagers/AssetsUsed.zig");

/// Whether T is a Tmpl type
pub fn IsTmpl(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "Object") and @hasDecl(T, "IS_TMPL") and T == Tmpl(T.Object);
}

pub fn Tmpl(comptime obj_t: type) type {
    return struct {
        const Self = @This();

        /// The type of object it makes
        pub const Object = obj_t;
        /// What a copy goes in: the world, or for an entity the scene
        pub const Where = if (obj_t == Entity) Scene else *WorldManager;
        pub const IS_TMPL = true;
        const EXTENSIONS = ObjectFile.Extensions(obj_t);

        pub const uninit: Self = .{};

        mFile: AssetHandle = .uninit,

        /// A new copy of the template in `where`, with no UUID. error.NoFileSet if it has no file
        pub fn Spawn(self: Self, engine_context: *EngineContext, where: Where) !obj_t {
            if (!self.mFile.IsIDValid()) return error.NoFileSet;
            if (obj_t == Entity) return try where.Spawn(engine_context, self.mFile);
            return try where.Spawn(obj_t, engine_context, self.mFile);
        }

        /// Starts loading everything a copy of it uses, without waiting, and says how far that is: for a loading screen, or
        /// a while before the first Spawn, which otherwise draws and plays things as they come in. Called again each frame
        /// until it IsDone. error.NoFileSet if it has no file
        pub fn LoadAhead(self: Self, engine_context: *EngineContext) !AssetsUsed.Progress {
            if (!self.mFile.IsIDValid()) return error.NoFileSet;
            return try AssetsUsed.LoadFile(obj_t, engine_context, self.mFile, .{});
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
            try ui.Asset(&self.mFile, "Template", EXTENSIONS, .{});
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

        /// Takes the file from `value`, a JSON object jsonStringify made (see ObjectFile.FileIn: one it can't use
        /// leaves it as it is)
        pub fn ReadFile(self: *Self, engine_context: *EngineContext, value: std.json.Value) !void {
            const handle = ObjectFile.FileIn(obj_t, engine_context, value) orelse return;
            self.mFile.ReleaseAsset();
            self.mFile = handle;
        }
    };
}
