//! Named, typed values a game declares in a data file (DataComponent plan, .claude/notes/data-component-plan.md): a
//! sword's icon, the template spawned in its hand, its damage. The game writes the struct in a project .zig file, as a
//! struct named after the file or the whole file:
//!     //ItemLooks.zig
//!     pub const ItemLooks = struct {
//!         Icon: IM.Texture = .none,
//!         InHand: IM.Tmpl(IM.Entity) = .uninit,
//!         Damage: f32 = 5,
//!     };
//! This component picks the file and holds one value for each field, shown as typed rows in the editor and saved by
//! name. The file is built as a data file (DataAsset), whose DLL keeps the values, the way a script's keeps its
//! variables: ScriptValues shows, saves, reads, copies and relinks them, with this as their holder.
//! A copy of the component (Clone) has values of its own, so a copied object can change its own, and an edit inside a
//! transaction goes into the transaction's copy, leaving what was there for undo to keep. One per object; two data files
//! on one object = child entities
const std = @import("std");
const DataComponent = @This();

const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Inspector = @import("../../UI/Inspector.zig");
const DataAsset = @import("../Asset/DataAsset.zig");
const ScriptComponent = @import("ScriptComponent.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const WaitingValues = @import("../../Scripts/WaitingValues.zig");
const Same = @import("../../ECS/ECSTimeline.zig").Same;

pub const Editable: bool = true;
pub const Name: []const u8 = "DataComponent";

/// The data file picked, what is saved. Its values follow it (Follow) after it is changed
mFile: AssetHandle = .uninit,
/// The file whose build the values are in, with a reference of its own: mFile's, unless mFile was just changed or
/// never built
mValuesFile: AssetHandle = .uninit,
/// The values, kept by the data file's DLL under this id (DataAsset.NewInstance). Null while it has none
mInstance: ?u32 = null,
/// The object each object field wants, whether it is loaded or not (see ScriptValues)
mLinks: std.ArrayList(ScriptComponent.Link) = .empty,
/// The saved values of mWaitingFor's fields, while that file is compiling or doesn't compile. None once it has an instance
mWaiting: WaitingValues = .{},
mWaitingFor: AssetHandle.Type = AssetHandle.NullObject,
/// The values read from a file, for PostParse to set, or have wait until there is somewhere for them to go. Only between
/// jsonParse and PostParse
_LoadValues: ?std.json.Value = null,

const link_fns = ScriptComponent.LinkFns(DataComponent);
pub const GetLink = link_fns.GetLink;
pub const SetLink = link_fns.SetLink;
pub const RemoveLink = link_fns.RemoveLink;
pub const CopyLinks = link_fns.CopyLinks;

/// The data file's build the values are in, if it is loaded. Never loads it
pub fn AssetOf(self: *const DataComponent) ?*DataAsset {
    const handle = self.mValuesFile;
    if (handle.mID == AssetHandle.NullObject) return null;
    return handle.mManager.GetLoadedAsset(DataAsset, handle.mID);
}

/// The values, and the table that says what is in them. Null while it has none (no file, or it never built)
pub fn Values(self: *const DataComponent) ?ScriptValues.Instance {
    const id = self.mInstance orelse return null;
    const asset = self.AssetOf() orelse return null;
    return .{ .mInfo = asset.GetInfo(), .mData = asset.GetInstance(id) orelse return null };
}

pub fn Deinit(self: *DataComponent, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) void {
    self.DropValues(engine_context);
    self.mFile.ReleaseAsset();
    self.mLinks.deinit(keep_allocator);
    self.mWaiting.Deinit(keep_allocator);
}

/// Lets go of the values and the build they are in: the field references they hold, their instance, and the
/// reference on mValuesFile. Links are kept, a new file's fields may want them
fn DropValues(self: *DataComponent, engine_context: *EngineContext) void {
    if (self.Values()) |instance| ScriptValues.ReleaseRefs(instance);
    if (self.mInstance) |id| {
        if (self.AssetOf()) |asset| asset.FreeInstance(engine_context, id);
    }
    self.mInstance = null;
    self.mValuesFile.ReleaseAsset();
    self.mValuesFile = .uninit;
}

/// Values for mFile, at its struct's defaults, made in `keep_allocator` (its object's KeepFor(DataComponent)): none if
/// it has no file, it is still compiling, or it doesn't build (why is logged). `option` is how soon it is needed
fn MakeValues(self: *DataComponent, engine_context: *EngineContext, keep_allocator: std.mem.Allocator, option: AssetHandle.LoadOption) !void {
    if (!self.mFile.IsIDValid()) return;
    const asset = self.mFile.GetAsset(engine_context, DataAsset, option) catch |err| switch (err) {
        error.NoDefaultAsset, error.StillLoading => return,
        else => return err,
    };
    self.mInstance = try asset.NewInstance(engine_context, keep_allocator, null);
    self.mFile.RetainAsset();
    self.mValuesFile = self.mFile;
}

/// After mFile is changed (a file dropped on its row): values for the new file, at its defaults, in place of the old
/// file's. Nothing when they already go together. True when it changed which fields there are
pub fn Follow(self: *DataComponent, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) !bool {
    if (self.mFile.mID == self.mValuesFile.mID and (self.mInstance != null or !self.mFile.IsIDValid())) return false;
    //values are waiting for this very file (an undo put the component back while it compiles): they still are
    if (self.mWaiting.IsSet() and self.mWaitingFor == self.mFile.mID) return false;
    self.DropValues(engine_context);
    self.mLinks.clearRetainingCapacity();
    self.mWaiting.Deinit(keep_allocator);
    try self.MakeValues(engine_context, keep_allocator, .WhenReady);
    return true;
}

/// Gives the component on `owner` its values if its file is ready for it now and wasn't before, with what was saved for them.
/// `option` is how soon they are needed. True if it has values it hadn't
pub fn CatchUp(engine_context: *EngineContext, owner: anytype, option: AssetHandle.LoadOption) !bool {
    const self = owner.GetComponentMut(DataComponent) orelse return false;
    if (self.mInstance != null or !self.mFile.IsIDValid()) return false;
    try self.MakeValues(engine_context, owner.KeepFor(DataComponent), option);
    if (self.mInstance == null) return false;
    try ScriptValues.TakeWaiting(DataComponent, engine_context, owner);
    return true;
}

pub fn Clone(self: *const DataComponent, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) !DataComponent {
    //new values are a new instance in the data file's build, which a hook speculating in a batch on another thread
    //mustn't make: GetDataMut there runs the hook again on its own
    if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
    var new_component = self.*;
    new_component._LoadValues = null;

    //the copy releases both files itself, so it needs its own references
    new_component.mFile.RetainAsset();
    errdefer new_component.mFile.ReleaseAsset();
    new_component.mValuesFile.RetainAsset();
    errdefer new_component.mValuesFile.ReleaseAsset();

    new_component.mLinks = try self.mLinks.clone(keep_allocator);
    errdefer new_component.mLinks.deinit(keep_allocator);
    new_component.mWaiting = try self.mWaiting.Clone(keep_allocator);
    errdefer new_component.mWaiting.Deinit(keep_allocator);

    //and values of its own, starting as these are
    new_component.mInstance = null;
    if (self.mInstance) |id| {
        if (self.AssetOf()) |asset| new_component.mInstance = try asset.NewInstance(engine_context, keep_allocator, id);
    }
    //the values came across byte for byte, so each file field needs its own reference
    if (new_component.Values()) |instance| ScriptValues.RetainRefs(instance);
    return new_component;
}

/// Whether both hold the same values for the same file, each its own, for a Timeline: which instance they are in is nothing
pub fn IsSame(self: *const DataComponent, other: *const DataComponent) bool {
    return self.mFile.mID == other.mFile.mID and self.mValuesFile.mID == other.mValuesFile.mID and self.mWaitingFor == other.mWaitingFor and
        Same(&self.mLinks, &other.mLinks) and Same(&self.mWaiting, &other.mWaiting) and
        ScriptValues.IsSame(self.Values(), other.Values());
}

/// Loaded from a file, or copied onto an object: values for the file if it has none yet, and then the ones read, which wait
/// if there is nowhere for them to go yet. A world being played can't go on without them, so there its file is waited for
pub fn PostParse(self: *DataComponent, engine_context: *EngineContext, owner: anytype) !void {
    if (self.mInstance == null) try self.MakeValues(engine_context, owner.KeepFor(DataComponent), if (owner.mManager.mPlayed) .Now else .WhenReady);
    if (self._LoadValues) |values| {
        self._LoadValues = null;
        if (self.mInstance != null) return try ScriptValues.ReadInto(DataComponent, engine_context, owner, values);
        try self.mWaiting.Set(owner.KeepFor(DataComponent), values);
        self.mWaitingFor = self.mFile.mID;
    }
}

pub fn UIRender(self: *DataComponent, ui: *Inspector.Builder) !void {
    try ui.Asset(&self.mFile, "Data File", &.{".zig"}, .{ .Rebuilds = true });
    if (self.mInstance == null) {
        if (!self.mFile.IsIDValid()) return;
        const asset_manager = self.mFile.mManager;
        if (asset_manager.IsLoading(DataAsset, self.mFile.mID)) try ui.Note("compiling...");
        if (asset_manager.HasLoadFailed(DataAsset, self.mFile.mID)) try ui.Note("doesn't compile, the log says why");
        return;
    }
    try ui.LiveNote(self, ChangeNote);
    switch (ui.mObject) {
        inline .Entity, .Scene, .Player, .GameContext => |object| try ScriptValues.BuildFieldsFor(DataComponent, ui.mEngineContext, ui.mParent, ui.mRoot, object),
        else => {},
    }
}

fn ChangeNote(self: *const DataComponent) []const u8 {
    const asset = self.AssetOf() orelse return "";
    return asset.mBuild.ChangeNote(self.mValuesFile.mManager.IsLoading(DataAsset, self.mValuesFile.mID));
}

/// The file and the values by name (ScriptValues.Write), the way a script is saved
pub fn jsonStringify(self: *const DataComponent, jw: anytype) !void {
    try jw.beginObject();
    try jw.objectField("File");
    try jw.write(self.mFile);
    if (self.Values()) |instance| {
        try jw.objectField("Values");
        try ScriptValues.Write(self, instance, jw);
    } else if (self.mWaiting.IsSet()) {
        try jw.objectField("Values");
        try self.mWaiting.Write(jw);
    }
    try jw.endObject();
}

const Saved = struct {
    File: AssetHandle = .uninit,
    Values: ?std.json.Value = null,
};

/// The values are only parsed here (into the parse's scratch), and set by PostParse, once there is somewhere to put them
pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!DataComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    return .{ .mFile = saved.File, ._LoadValues = saved.Values };
}
