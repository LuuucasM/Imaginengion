const std = @import("std");
const ScriptComponent = @This();

const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const WaitingValues = @import("../../Scripts/WaitingValues.zig");
const Same = @import("../../ECS/ECSTimeline.zig").Same;

const EngineContext = @import("../../Core/EngineContext.zig");

//the owning object is the ECS ChildComponent's mParent: scripts are made with CreateChild(.Script)
mScriptAssetHandle: AssetHandle = .uninit,
/// This script child's variables, kept by the script's DLL under this id (see ScriptAsset.NewInstance). Null until the
/// script has loaded once; after that it stays, even while the script doesn't build (the last build keeps running)
mInstance: ?u32 = null,
/// The object each object variable wants, whether it is loaded or not (see ScriptValues). The variables themselves are in
/// the script's DLL, and are only handles, which can't hold it
mLinks: std.ArrayList(Link) = .empty,
/// Its variables' saved values, while the script is compiling or doesn't compile. None once it has an instance
mWaiting: WaitingValues = .{},
/// What tells this script from every other for the random numbers its functions draw, the same each time the game is played
/// the same way, unlike an entity id: from its object's file (WorldRandom.SavedNumber), or for one added during play from
/// the seed and what added it (WorldManager.NumberScript). Not saved. 0 for one added in the editor since its scene was
/// opened (OwnNumber)
mNumber: u64 = 0,

pub const Link = struct {
    /// the variable's name, hashed: the name itself is in the script's DLL, which a new build replaces
    mNameHash: u64,
    mUUID: u64,
};

pub const Editable: bool = false;
pub const Name: []const u8 = "ScriptComponent";

pub fn Deinit(self: *ScriptComponent, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) void {
    //the asset is loaded while there is an instance: this component holds a reference to it, and a script is swapped in
    //place rather than unloaded when its file changes
    if (ScriptValues.InstanceOf(self)) |instance| ScriptValues.ReleaseRefs(instance);
    if (self.mInstance) |id| {
        if (ScriptValues.AssetOf(self)) |asset| asset.FreeInstance(engine_context, id);
    }
    self.mInstance = null;
    self.mScriptAssetHandle.ReleaseAsset();
    self.mLinks.deinit(keep_allocator);
    self.mWaiting.Deinit(keep_allocator);
}

const link_fns = LinkFns(ScriptComponent);
pub const GetLink = link_fns.GetLink;
pub const SetLink = link_fns.SetLink;
pub const RemoveLink = link_fns.RemoveLink;
pub const CopyLinks = link_fns.CopyLinks;

/// What a component holding variables (ScriptComponent, DataComponent) does with its mLinks, a list of Link: the
/// object each object variable wants, by its name's hash
pub fn LinkFns(comptime Holder: type) type {
    return struct {
        /// The UUID the variable called `name` wants, null if it wants none
        pub fn GetLink(self: *const Holder, name: []const u8) ?u64 {
            const hash = std.hash.Fnv1a_64.hash(name);
            for (self.mLinks.items) |link| {
                if (link.mNameHash == hash) return link.mUUID;
            }
            return null;
        }

        /// `keep_allocator` is the Keep of the component's object (Entity.KeepFor and the like), which frees the links
        pub fn SetLink(self: *Holder, keep_allocator: std.mem.Allocator, name: []const u8, uuid: u64) !void {
            const hash = std.hash.Fnv1a_64.hash(name);
            for (self.mLinks.items) |*link| {
                if (link.mNameHash == hash) {
                    link.mUUID = uuid;
                    return;
                }
            }
            try self.mLinks.append(keep_allocator, .{ .mNameHash = hash, .mUUID = uuid });
        }

        pub fn RemoveLink(self: *Holder, name: []const u8) void {
            const hash = std.hash.Fnv1a_64.hash(name);
            for (self.mLinks.items, 0..) |link, index| {
                if (link.mNameHash == hash) {
                    _ = self.mLinks.swapRemove(index);
                    return;
                }
            }
        }

        /// Wants what `from` wants, instead of what it wanted
        pub fn CopyLinks(self: *Holder, keep_allocator: std.mem.Allocator, from: *const Holder) !void {
            self.mLinks.clearRetainingCapacity();
            try self.mLinks.appendSlice(keep_allocator, from.mLinks.items);
        }
    };
}

/// mNumber, or for a script without one something else no other script has
pub fn OwnNumber(self: *const ScriptComponent) u64 {
    if (self.mNumber != 0) return self.mNumber;
    const instance: u64 = self.mInstance orelse 0;
    return std.hash.Wyhash.hash(self.mScriptAssetHandle.mID, std.mem.asBytes(&instance));
}

pub fn Clone(self: *const ScriptComponent, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) !ScriptComponent {
    var new_component = self.*;

    // the copy releases the script asset itself, so it needs its own reference
    new_component.mScriptAssetHandle.RetainAsset();
    errdefer new_component.mScriptAssetHandle.ReleaseAsset();

    // and its own list of what its variables want
    new_component.mLinks = try self.mLinks.clone(keep_allocator);
    errdefer new_component.mLinks.deinit(keep_allocator);
    new_component.mWaiting = try self.mWaiting.Clone(keep_allocator);
    errdefer new_component.mWaiting.Deinit(keep_allocator);

    // and its own variables, starting as these are
    new_component.mInstance = null;
    if (self.mInstance) |id| {
        if (ScriptValues.AssetOf(self)) |asset| new_component.mInstance = try asset.NewInstance(engine_context, keep_allocator, id);
    }
    //the variables came across byte for byte, so each file ref needs its own reference
    if (ScriptValues.InstanceOf(&new_component)) |instance| ScriptValues.RetainRefs(instance);

    return new_component;
}

/// Whether both run the same script with the same variables, each its own, for a Timeline: which instance they are in is
/// nothing
pub fn IsSame(self: *const ScriptComponent, other: *const ScriptComponent) bool {
    return self.mScriptAssetHandle.mID == other.mScriptAssetHandle.mID and self.mNumber == other.mNumber and
        Same(&self.mLinks, &other.mLinks) and Same(&self.mWaiting, &other.mWaiting) and
        ScriptValues.IsSame(ScriptValues.InstanceOf(self), ScriptValues.InstanceOf(other));
}

/// Swaps everything with `other`, a Timeline's old or new value of it, but which instance the variables are in: code that is
/// handed them has them stay where they are, and a script with no mNumber is told from others by it (OwnNumber)
pub fn SwapValues(self: *ScriptComponent, other: *ScriptComponent) void {
    const own = ScriptValues.InstanceOf(self);
    const others = ScriptValues.InstanceOf(other);
    std.mem.swap(ScriptComponent, self, other);
    //one of the two may be from before the script was loaded, or another script's
    if (own == null or others == null or own.?.mInfo != others.?.mInfo) return;
    std.mem.swap(?u32, &self.mInstance, &other.mInstance);
    ScriptValues.SwapBytes(own.?, others.?);
}

/// The script, and its variables by name (see ScriptValues.Write), or their saved values while they wait for it. Read back by TextSerializer.DeserializeScripts, which
/// has to add the script before its variables can be set
pub fn jsonStringify(self: *const ScriptComponent, jw: anytype) !void {
    try jw.beginObject();
    try jw.objectField("Script");
    try jw.write(self.mScriptAssetHandle);
    if (ScriptValues.InstanceOf(self)) |instance| {
        try jw.objectField("Values");
        try ScriptValues.Write(self, instance, jw);
    } else if (self.mWaiting.IsSet()) {
        try jw.objectField("Values");
        try self.mWaiting.Write(jw);
    }
    try jw.endObject();
}

const Json = JsonUtils.JsonFields(ScriptComponent, .{ .Script = "mScriptAssetHandle" });
pub const jsonParse = Json.jsonParse;
