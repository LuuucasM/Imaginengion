//! The Scripts panel, in the editor's own UI, in the shell's Scripts tab: the selected object's name, then a row for
//! each of its scripts, which right clicking offers to delete, with the script's variables under it to edit (see
//! ScriptValues.BuildFields). A line says why when there is nothing to list. Every frame the selection, its scripts and
//! the builds they run are checked against what the rows were built for, and they are built again when they differ. A
//! script is added by dropping it on the panel from the Content Browser: an entity script onto an entity, a scene script
//! onto a scene, a player script onto a player, a game context script onto a game context
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Histories = @import("../Undo/Histories.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const UIManager = @import("../UI/UIManager.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const DropTargetComponent = EntityComponents.DropTargetComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const ScriptAsset = @import("../ECSComponents/AComponents.zig").ScriptAsset;
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const OwnerKind = @import("../Scripts/ScriptABI.zig").OwnerKind;
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const PointerDroppedEvent = @import("../Events/PointerEventData.zig").PointerDroppedEvent;
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;

const ScriptsPanel = @This();

/// What a script row's menu item does: delete that script
const ItemAction = struct {
    Item: Entity,
    Script: SelectedObject,
};

/// The panel's content, in the Scripts tab
mArea: Entity = .uninit,
/// The selected object's name, folded away when nothing is selected
mTitle: Entity = .uninit,
/// Why there is nothing to list, folded away when there is
mMessage: Entity = .uninit,
/// The column of script rows, null while none is built
mRows: ?Entity = null,
/// The rows' right-click menus, each a popup at the top of the scene
mMenus: std.ArrayList(Entity) = .empty,
mItems: std.ArrayList(ItemAction) = .empty,
/// The object the rows were built for, and its scripts then, with which build of its script each was running (Version)
mBuiltFor: ?SelectedObject = null,
mBuiltScripts: std.ArrayList(SelectedObject) = .empty,
mBuiltVersions: std.ArrayList(u32) = .empty,
/// The line under each script's row for what there is to say about it (NoteOn), folded away while there is nothing
mNotes: std.ArrayList(Entity) = .empty,
/// The collision layer names the rows were built with (CollisionLayers.mVersion): a CollisionMask variable shows them
mBuiltLayerNames: u32 = 0,

/// Builds the panel into `page`, the shell's Scripts tab
pub fn Build(engine_context: *EngineContext, page: Entity) !ScriptsPanel {
    const zone = Tracy.ZoneInit("ScriptsPanel::Build", @src());
    defer zone.Deinit();
    const area = try Widgets.ScrollArea(engine_context, .{ .Entity = page });
    //a background, so dropping on the empty part of the panel lands on it, and it takes script files
    _ = try area.AddComponent(engine_context, SurfaceComponent{});
    try UIManager.Style(engine_context, area, "Window");
    _ = try area.AddComponent(engine_context, DropTargetComponent.Files(&.{".zig"}));
    return .{
        .mArea = area,
        .mTitle = try Widgets.Label(engine_context, .{ .Entity = area }, ""),
        .mMessage = try Widgets.Label(engine_context, .{ .Entity = area }, ""),
    };
}

pub fn Deinit(self: *ScriptsPanel, keep_allocator: std.mem.Allocator) void {
    self.mMenus.deinit(keep_allocator);
    self.mItems.deinit(keep_allocator);
    self.mBuiltScripts.deinit(keep_allocator);
    self.mBuiltVersions.deinit(keep_allocator);
    self.mNotes.deinit(keep_allocator);
}

/// Whether it is shown in its tab (the Window menu's Scripts)
pub fn IsOpen(self: ScriptsPanel) bool {
    return !self.mArea.GetComponent(LayoutComponent).?.mCollapsed;
}

/// Folds the panel away, or out again
pub fn Toggle(self: ScriptsPanel, engine_context: *EngineContext) !void {
    try WidgetActions.Fold(engine_context, self.mArea, .uninit);
}

/// Once a frame, before layout, while it is shown: the rows built again if the selection or its scripts changed or the
/// collision layers were renamed, and the lines above them
pub fn Update(self: *ScriptsPanel, engine_context: *EngineContext, selected: ?SelectedObject) !void {
    const zone = Tracy.ZoneInit("ScriptsPanel::Update", @src());
    defer zone.Deinit();
    if (!self.IsOpen()) return;

    const scratch_allocator = engine_context.ProgramScratch();
    var title: []const u8 = "";
    var message: []const u8 = "";
    var scripts: std.ArrayList(SelectedObject) = .empty;
    var listed: ?SelectedObject = null;
    if (selected) |object| {
        if (object.IsActive()) {
            title = object.Name();
            listed = object;
            try ScriptsOf(scratch_allocator, object, &scripts);
            if (scripts.items.len == 0) message = "No scripts yet";
        }
    } else {
        message = "Select an object to see its scripts";
    }

    const layer_names_changed = self.mBuiltLayerNames != engine_context.mCollisionLayers.mVersion;
    if (layer_names_changed or !self.IsBuiltFor(listed, scripts.items)) try self.Rebuild(engine_context, listed, scripts.items);
    for (self.mNotes.items, self.mBuiltScripts.items) |note, script| try WidgetActions.ShowLine(engine_context, note, try NoteOn(scratch_allocator, script));
    try WidgetActions.ShowLine(engine_context, self.mTitle, title);
    try WidgetActions.ShowLine(engine_context, self.mMessage, message);
}

/// What clicking `item` does: the script to delete, null if it isn't one of the panel's menu items
pub fn ActionOf(self: *const ScriptsPanel, item: Entity) ?SelectedObject {
    for (self.mItems.items) |entry| {
        if (entry.Item.Eq(item)) return entry.Script;
    }
    return null;
}

/// Deletes a script, at the end of the frame. The rows are built again the next frame, seeing it has gone
pub fn Run(engine_context: *EngineContext, script: SelectedObject) !void {
    switch (script) {
        inline else => |object| try Histories.Record(engine_context, object, Histories.StepName(engine_context, "Delete Script", object), @TypeOf(object).Delete, .{ object, engine_context }),
    }
}

/// Which kind of selected object a script goes on
pub fn ScriptOwnerOf(owner: OwnerKind) std.meta.Tag(SelectedObject) {
    return switch (owner) {
        .Entity => .entity,
        .Scene => .scene_layer,
        .Player => .player,
        .GameContext => .gamecontext,
    };
}

/// A drop on the panel: a script added to the selected object, if it is the kind of script that object takes
pub fn OnDrop(self: ScriptsPanel, engine_context: *EngineContext, on: Entity, dropped: PointerDroppedEvent, selected: ?SelectedObject) !void {
    if (!on.Eq(self.mArea)) return;
    const file_ref = dropped.mSource.GetComponent(FileRefComponent) orelse return;
    const rel_path = file_ref.mRelPath.items;
    const object = selected orelse return;
    if (!object.IsActive()) return;

    //what it is a script for is only known once it is compiled. One that hasn't been is added right away, and its row says
    //so if it turns out to be for something else
    var script_handle = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = file_ref.mPathType } });
    defer script_handle.ReleaseAsset();
    const loaded: ?*ScriptAsset = script_handle.GetAsset(engine_context, ScriptAsset, .WhenReady) catch |err| switch (err) {
        //it failed to load (the reason is already logged), so there is nothing to add
        error.NoDefaultAsset => return,
        error.StillLoading => null,
        else => return err,
    };
    if (loaded) |script_asset| {
        const owner = script_asset.GetOwner();
        if (ScriptOwnerOf(owner) != std.meta.activeTag(object)) {
            std.log.warn("{s} is a {s} script, which doesn't go on a {s}", .{ rel_path, @tagName(owner), @tagName(object) });
            return;
        }
    }
    const name = std.fmt.allocPrint(engine_context.ProgramScratch(), "Add Script {s}", .{std.fs.path.stem(rel_path)}) catch "Add Script";
    switch (object) {
        inline else => |typed| try Histories.Record(engine_context, typed, name, @TypeOf(typed).AddComponentScript, .{ typed, engine_context, rel_path, file_ref.mPathType }),
    }
}

fn IsBuiltFor(self: ScriptsPanel, listed: ?SelectedObject, scripts: []const SelectedObject) bool {
    if ((listed == null) != (self.mBuiltFor == null)) return false;
    if (listed) |object| {
        if (!object.Eq(self.mBuiltFor.?)) return false;
    }
    if (scripts.len != self.mBuiltScripts.items.len) return false;
    for (scripts, self.mBuiltScripts.items, self.mBuiltVersions.items) |script, built, version| {
        if (!script.Eq(built)) return false;
        //swapped for a new build, whose variables can be others or elsewhere: the rows editing them are built again
        if (Version(script) != version) return false;
    }
    return true;
}

/// Which build of its script a script child runs, so a new one is noticed: NO_BUILD for one with no variables yet (its
/// script is still compiling, or never loaded), which has none to show
fn Version(script: SelectedObject) u32 {
    const component = switch (script) {
        inline else => |typed| typed.GetComponent(ScriptComponent),
    } orelse return NO_BUILD;
    if (ScriptValues.InstanceOf(component) == null) return NO_BUILD;
    return ScriptValues.AssetOf(component).?.mGeneration;
}
const NO_BUILD: u32 = std.math.maxInt(u32);

/// What is said under a script's row: why it can't run, or isn't running its file as it is now. "" when it is
fn NoteOn(scratch_allocator: std.mem.Allocator, script: SelectedObject) ![]const u8 {
    if (!script.IsActive()) return "";
    const component = switch (script) {
        inline else => |typed| typed.GetComponent(ScriptComponent) orelse return "",
    };
    const handle = component.mScriptAssetHandle;
    //one with no script file yet
    if (!handle.IsIDValid()) return "";
    const loading = handle.mManager.IsLoading(ScriptAsset, handle.mID);
    if (Version(script) == NO_BUILD) {
        if (loading) return "compiling...";
        return if (handle.mManager.HasLoadFailed(ScriptAsset, handle.mID)) "doesn't compile, the log says why" else "";
    }
    const asset = ScriptValues.AssetOf(component).?;
    const owner = asset.GetOwner();
    if (ScriptOwnerOf(owner) == std.meta.activeTag(script)) return asset.ChangeNote(loading);
    return try std.fmt.allocPrint(scratch_allocator, "is a script for a {s}, so it doesn't run here", .{switch (owner) {
        .Entity => "entity",
        .Scene => "scene",
        .Player => "player",
        .GameContext => "game context",
    }});
}

/// The old rows hidden and deleted, and new ones built for `scripts`
fn Rebuild(self: *ScriptsPanel, engine_context: *EngineContext, listed: ?SelectedObject, scripts: []const SelectedObject) !void {
    const zone = Tracy.ZoneInit("ScriptsPanel::Rebuild", @src());
    defer zone.Deinit();
    const keep_allocator = engine_context.ProgramKeep();
    //each row's menu goes with it
    if (self.mRows) |rows| try Widgets.Remove(engine_context, rows, &.{});
    self.mRows = null;
    self.mMenus.clearRetainingCapacity();
    self.mItems.clearRetainingCapacity();
    self.mBuiltScripts.clearRetainingCapacity();
    self.mBuiltVersions.clearRetainingCapacity();
    self.mNotes.clearRetainingCapacity();
    try self.mBuiltScripts.appendSlice(keep_allocator, scripts);
    for (scripts) |script| try self.mBuiltVersions.append(keep_allocator, Version(script));
    self.mBuiltFor = listed;
    self.mBuiltLayerNames = engine_context.mCollisionLayers.mVersion;
    try self.mArea.MarkLayoutDirty(engine_context);
    if (scripts.len == 0) return;

    const rows = try Widgets.Column(engine_context, .{ .Entity = self.mArea });
    self.mRows = rows;
    for (scripts) |script| {
        //a plain row: it only has its menu, clicking it does nothing
        const row = try Widgets.PlainRow(engine_context, .{ .Entity = rows }, script.Name());
        const menu = try Widgets.ContextMenu(engine_context, row);
        try self.mMenus.append(keep_allocator, menu);
        const item = try Widgets.MenuItem(engine_context, menu, "Delete Script", .{});
        try self.mItems.append(keep_allocator, .{ .Item = item, .Script = script });

        try self.mNotes.append(keep_allocator, try Widgets.Label(engine_context, .{ .Entity = rows }, ""));
        //its variables under it, for one that has some
        if (Version(script) == NO_BUILD) continue;
        switch (script) {
            inline else => |typed| {
                if (ScriptValues.InstanceOf(typed.GetComponent(ScriptComponent).?).?.mInfo.mFieldCount == 0) continue;
                const fields = try Widgets.Column(engine_context, .{ .Entity = rows });
                try ScriptValues.BuildFields(engine_context, fields, fields, typed);
            },
        }
    }
}

/// An entity's or scene's scripts, in order
fn ScriptsOf(scratch_allocator: std.mem.Allocator, object: SelectedObject, scripts: *std.ArrayList(SelectedObject)) !void {
    switch (object) {
        inline else => |typed, tag| {
            var iter = typed.GetIterator(.Script);
            while (iter.next()) |script| try scripts.append(scratch_allocator, @unionInit(SelectedObject, @tagName(tag), script));
        },
    }
}
