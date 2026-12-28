//! A script variable for one specific thing with a file of its own, like a level or a menu: IM.ObjectFile(SceneLayer).
//! It names the file, and holds the object loaded from it. Get hands back the one it has, or loads the file the first
//! time, as the real thing: with the UUIDs it is saved with, so a saved link to something in it (a script variable, a
//! component) finds it once it is loaded. Because of those UUIDs there is only ever one; for many copies of a file,
//! with no UUIDs, see IM.Tmpl (Scripts/Tmpl.zig).
//! mFile holds a reference on the file's asset, so the engine keeps the count (ScriptValues.RetainRefs, ReleaseRefs).
//! A script reads one and calls Get but never assigns one: a copy of the handle would be released twice
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const RefMap = @import("../ECSObjects/ECSObject.zig").RefMap;
const Serializer = @import("../Serializer/Serializer.zig");
const Inspector = @import("../UI/Inspector.zig");
const AssetsUsed = @import("../ECSManagers/AssetsUsed.zig");
const UUIDComponent = @import("../ECSComponents/Shared/UUIDComponent.zig");
const PathType = @import("../ECSManagers/AManager.zig").PathType;

/// For a copy of an object put in `world` (a template's copy, a duplicate): an entity handle pointing into what was
/// copied points at its copy instead, one pointing elsewhere in `world` stays, and one pointing into another world (a
/// template's own) is cleared
pub fn RemapObject(object: anytype, ref_map: *const RefMap, world: *WorldManager) void {
    const obj_t = @TypeOf(object.*);
    if (object.mID == obj_t.NullObject) return;
    if (obj_t == Entity) {
        if (ref_map.Get(object.*)) |copy| {
            object.* = copy;
            return;
        }
    }
    if (object.mManager != world) object.* = .uninit;
}

/// Whether T is an ObjectFile type
pub fn IsObjectFile(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "Object") and @hasDecl(T, "IS_OBJECT_FILE") and T == ObjectFile(T.Object);
}

/// The extensions an object type's files have: what a file variable of that type takes
pub fn Extensions(comptime obj_t: type) []const []const u8 {
    //made at compile time, so the list lives in the exe: a list made at run time would be gone once this returns
    return comptime &.{std.mem.span(Serializer.FileExtension(obj_t))};
}

/// The file in `value`, a saved file variable ({"File": {"Path", "PathType"}, ...}), with a reference of its own. Null
/// if it has none, or one that can't be found or isn't `obj_t`'s kind of file (the script was changed since)
pub fn FileIn(comptime obj_t: type, engine_context: *EngineContext, value: std.json.Value) ?AssetHandle {
    return FileWithExtension(engine_context, value, Extensions(obj_t));
}

/// The file in `value`, a saved file variable ({"File": {"Path", "PathType"}, ...}), with a reference of its own. Null
/// if it has none, or one that can't be found or has none of `extensions` (the script was changed since)
pub fn FileWithExtension(engine_context: *EngineContext, value: std.json.Value, extensions: []const []const u8) ?AssetHandle {
    const file = value.object.get("File") orelse return null;
    if (file != .object) return null;
    const path = file.object.get("Path") orelse return null;
    const path_type_name = file.object.get("PathType") orelse return null;
    if (path != .string or path_type_name != .string) return null;
    const path_type = std.meta.stringToEnum(PathType, path_type_name.string) orelse return null;
    const extension = std.fs.path.extension(path.string);
    const takes = for (extensions) |wanted| {
        if (std.ascii.eqlIgnoreCase(extension, wanted)) break true;
    } else false;
    if (!takes) {
        std.log.warn("{s} can't go in a variable that takes {s} files", .{ path.string, extensions[0] });
        return null;
    }

    return engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = path.string, .path_type = path_type } }) catch |err| {
        std.log.warn("couldn't find {s}, a file a script variable points at: {s}", .{ path.string, @errorName(err) });
        return null;
    };
}

pub fn ObjectFile(comptime obj_t: type) type {
    return struct {
        const Self = @This();

        /// The type of object it loads
        pub const Object = obj_t;
        /// What an object of this type goes in: the world, or for an entity the scene
        pub const Where = if (obj_t == Entity) Scene else *WorldManager;
        pub const IS_OBJECT_FILE = true;
        const EXTENSIONS = Extensions(obj_t);

        pub const uninit: Self = .{};

        mFile: AssetHandle = .uninit,
        mObject: obj_t = .uninit,

        /// The object it holds if that is still there, otherwise a new one read from the file, UUID and all, which it
        /// then holds. error.NoFileSet if it has neither
        pub fn Get(self: *Self, engine_context: *EngineContext, where: Where) !obj_t {
            if (self.mObject.IsActive()) return self.mObject;
            if (!self.mFile.IsIDValid()) return error.NoFileSet;
            //loading goes through the asset world, outside transactions, which a hook speculating in a batch mustn't
            //change: it runs again on its own
            if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
            const file_data = self.mFile.GetFileMetaData();
            self.mObject = if (obj_t == Entity)
                try where.LoadEntity(engine_context, file_data.mRelPath.items, file_data.mPathType)
            else
                try where.Load(obj_t, engine_context, file_data.mRelPath.items, file_data.mPathType);
            return self.mObject;
        }

        /// Starts loading everything what is in the file uses, without waiting, and says how far that is: for a loading
        /// screen, or a while before Get, which otherwise draws and plays things as they come in. Called again each frame
        /// until it IsDone:
        ///     const progress = try self.Level.LoadAhead(engine_context);
        ///     if (progress.IsDone()) _ = try self.Level.Get(engine_context, world) else ShowBar(progress.Fraction());
        /// error.NoFileSet if it has no file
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
            return self.mFile.IsIDValid() or self.mObject.IsActive();
        }

        /// Points the object at `world`: for a copy of a whole world, where ids carry over. The file's asset manager is
        /// the one every world shares
        pub fn Retarget(self: *Self, world: *WorldManager) void {
            self.mObject.mManager = world;
        }

        /// For a copy of this variable's owner, see RemapObject. The file stays, so Get can load one for the copy
        pub fn RemapRefs(self: *Self, ref_map: *const RefMap, world: *WorldManager) void {
            RemapObject(&self.mObject, ref_map, world);
        }

        pub fn UIRender(self: *Self, ui: *Inspector.Builder) !void {
            try ui.Asset(&self.mFile, "File", EXTENSIONS, .{});
            _ = try ui.Ref(&self.mObject, "Loaded", .{});
        }

        /// The file as every asset reference is written, and the object as its UUID. Each left out when it isn't set
        pub fn jsonStringify(self: *const Self, jw: anytype) !void {
            try jw.beginObject();
            if (self.mFile.IsIDValid()) {
                try jw.objectField("File");
                try jw.write(self.mFile);
            }
            if (self.mObject.IsActive()) {
                if (self.mObject.GetComponent(UUIDComponent)) |uuid| {
                    try jw.objectField("Object");
                    try jw.write(uuid.ID);
                }
            }
            try jw.endObject();
        }

        /// Takes the file from `value`, a JSON object jsonStringify made (see FileIn: one it can't use leaves it as
        /// it is). The object is up to the caller, which knows which variable this is to ask for it (ScriptValues.Read)
        pub fn ReadFile(self: *Self, engine_context: *EngineContext, value: std.json.Value) !void {
            const handle = FileIn(obj_t, engine_context, value) orelse return;
            self.mFile.ReleaseAsset();
            self.mFile = handle;
        }
    };
}
