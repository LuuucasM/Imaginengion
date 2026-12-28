//! The Components panel, in the editor's own UI, in the shell's Components tab: the selected object's name, then its
//! components (ComponentList: a folding header each with its UIRender's rows, right click a header to delete it or the
//! panel to add one). Under some components it adds rows that need the object rather than only the component (After):
//! a rigid body's type, a scene's layer, an audio component's Preview and Stop, a template reference's Edit Template,
//! a surface's Edit UVs and a UI element's components with Edit UI Element. A line says
//! why when there is nothing to list. Every frame the selection and which components it has are checked against what
//! was built, and it is built again when they differ
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const UIManager = @import("../UI/UIManager.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const Inspector = @import("../UI/Inspector.zig");
const LayoutSystem = @import("../UI/LayoutSystem.zig");
const Histories = @import("../Undo/Histories.zig");
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;
const ComponentList = @import("ComponentList.zig").ComponentList;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const AudioComponent = EntityComponents.AudioComponent;
const EnumComponent = EntityComponents.EnumComponent;
const DataAsset = @import("../ECSComponents/AComponents.zig").DataAsset;
const DataComponent = EntityComponents.DataComponent;
const ActionComponent = EntityComponents.ActionComponent;
const ControlComponent = @import("../ECSComponents/PComponents.zig").ControlComponent;
const PlayerNameComponent = @import("../ECSComponents/PComponents.zig").NameComponent;
const ControlInput = @import("../Inputs/ControlInput.zig");
const UIElementComponent = EntityComponents.UIElementComponent;
const TmplRefComponent = EntityComponents.TmplRefComponent;
const SceneComponent = @import("../ECSComponents/SComponents.zig").SceneComponent;
const UIComponents = @import("../ECSComponents/UIComponents.zig");
const FieldBindingComponent = UIComponents.FieldBindingComponent;
const NameComponent = @import("../ECSComponents/Shared/NameComponent.zig");

const ComponentsPanel = @This();

const EntityList = ComponentList(Entity, &EntityComponents.ComponentPanelList);
const SceneList = ComponentList(Scene, &@import("../ECSComponents/SComponents.zig").ComponentsPanelList);
const PlayerList = ComponentList(Player, &@import("../ECSComponents/PComponents.zig").ComponentsPanelList);
const GameContextList = ComponentList(GameContext, &@import("../ECSComponents/GCComponents.zig").ComponentsPanelList);

/// What a click on the panel does
pub const Action = union(enum) {
    /// a component added or deleted, by its place in the selected object's list (ComponentList)
    Add: usize,
    Delete: usize,
    /// an audio component's
    Preview,
    Stop,
    /// the template the selected object was made from, opened for editing
    EditTemplate,
    /// the UV editor window opened on the selected entity's surface
    EditUVs,
    /// the UI Element panel shown
    EditUIElement,
};

const ButtonAction = struct {
    Button: Entity,
    Action: Action,
};

/// The panel's content, in the Components tab
mArea: Entity = .uninit,
/// The selected object's name, folded away when nothing is selected
mTitle: Entity = .uninit,
/// Why there is nothing to list, folded away when there is
mMessage: Entity = .uninit,
mEntityList: EntityList = .{},
mSceneList: SceneList = .{},
mPlayerList: PlayerList = .{},
mGameContextList: GameContextList = .{},
/// The object the components were built for, and which of its list's components it had then
mBuiltFor: ?SelectedObject = null,
mBuiltPresent: u64 = 0,
/// The collision layer names it was built with (CollisionLayers.mVersion): a collider's checkboxes show them
mBuiltLayerNames: u64 = 0,
/// The build of the data file its DataComponent's rows were made for (DataVersion): a new build can move the fields
mBuiltData: u64 = 0,
/// Which of its numbers layout set then, shown without being editable. It can change with no component of its own
/// changing: its parent becoming a container, or it moving to another
mBuiltOwned: LayoutSystem.Owned = .{},
/// The buttons it added under components, and the rigid body type dropdown, if there is one
mButtons: std.ArrayList(ButtonAction) = .empty,
mBodyType: ?Entity = null,

/// Builds the panel into `page`, the shell's Components tab
pub fn Build(engine_context: *EngineContext, page: Entity) !ComponentsPanel {
    const zone = Tracy.ZoneInit("ComponentsPanel::Build", @src());
    defer zone.Deinit();
    const area = try Widgets.ScrollArea(engine_context, .{ .Entity = page });
    //a background, so a right click on the empty part of the panel opens the Add menu
    _ = try area.AddComponent(engine_context, SurfaceComponent{});
    try UIManager.Style(engine_context, area, "Window");
    return .{
        .mArea = area,
        .mTitle = try Widgets.Label(engine_context, .{ .Entity = area }, ""),
        .mMessage = try Widgets.Label(engine_context, .{ .Entity = area }, ""),
    };
}

pub fn Deinit(self: *ComponentsPanel, keep_allocator: std.mem.Allocator) void {
    self.mEntityList.Deinit(keep_allocator);
    self.mSceneList.Deinit(keep_allocator);
    self.mPlayerList.Deinit(keep_allocator);
    self.mGameContextList.Deinit(keep_allocator);
    self.mButtons.deinit(keep_allocator);
}

/// Whether it is shown in its tab (the Window menu's Components)
pub fn IsOpen(self: ComponentsPanel) bool {
    return !self.mArea.GetComponent(LayoutComponent).?.mCollapsed;
}

/// Folds the panel away, or out again
pub fn Toggle(self: ComponentsPanel, engine_context: *EngineContext) !void {
    try WidgetActions.Fold(engine_context, self.mArea, .uninit);
}

/// Once a frame, before layout, while it is shown: the components built again if the selection or which components
/// it has changed, or a field asked for it, and the lines above them
pub fn Update(self: *ComponentsPanel, engine_context: *EngineContext, selected: ?SelectedObject) !void {
    const zone = Tracy.ZoneInit("ComponentsPanel::Update", @src());
    defer zone.Deinit();
    if (!self.IsOpen()) return;

    const object = selected orelse {
        try self.Clear(engine_context);
        try WidgetActions.ShowLine(engine_context, self.mTitle, "");
        return try WidgetActions.ShowLine(engine_context, self.mMessage, "Select an object to see its components");
    };
    if (!object.IsActive()) {
        try self.Clear(engine_context);
        try WidgetActions.ShowLine(engine_context, self.mTitle, "");
        return try WidgetActions.ShowLine(engine_context, self.mMessage, "");
    }

    const present = PresentOf(object);
    const layer_names = NamesVersion(engine_context);
    const stale = if (self.mBuiltFor) |built| !built.Eq(object) or present != self.mBuiltPresent or layer_names != self.mBuiltLayerNames or DataVersion(object) != self.mBuiltData or !std.meta.eql(OwnedOf(object), self.mBuiltOwned) or EnumFileChanged(engine_context, object) or self.TakeRebuild(engine_context) else true;
    if (stale) try self.Rebuild(engine_context, object, present);
    try WidgetActions.ShowLine(engine_context, self.mTitle, object.Name());
    try WidgetActions.ShowLine(engine_context, self.mMessage, if (present == 0) "No components yet. Right click to add one" else "");
}

/// Gives the keyboard to the Name field of the object it was built for (F2), its text emptied so typing replaces it:
/// Escape puts it back. False if the object has no Name field shown
pub fn FocusName(self: *const ComponentsPanel, engine_context: *EngineContext) !bool {
    const built = self.mBuiltFor orelse return false;
    if (!built.IsActive()) return false;
    const name: *anyopaque = switch (built) {
        inline else => |object| object.GetComponentMut(NameComponent) orelse return false,
    };
    var widgets = try engine_context.mUIManager.Elements(engine_context.Scratch(), FieldBindingComponent, null);
    while (widgets.Next()) |owned| {
        const binding = owned.Element.GetComponent(FieldBindingComponent).?;
        if (binding.mClear != null or binding.mCopies) continue;
        if (binding.mResolve(binding.mObject) != name) continue;
        const field = owned.Owner;
        const focus = &engine_context.mUIManager.mFocusSystem;
        if (!try focus.Focus(engine_context, field)) return false;
        try WidgetActions.SetText(engine_context, field, "");
        focus.mCaret = 0;
        return true;
    }
    return false;
}

/// What a click on `entity` does: one of its buttons, or a component menu's Add or Delete. Null for anything else
pub fn ActionOf(self: *const ComponentsPanel, entity: Entity) ?Action {
    for (self.mButtons.items) |entry| {
        if (entry.Button.Eq(entity)) return entry.Action;
    }
    const built = self.mBuiltFor orelse return null;
    return switch (built) {
        .entity => ListAction(self.mEntityList.ActionOf(entity)),
        .scene_layer => ListAction(self.mSceneList.ActionOf(entity)),
        .player => ListAction(self.mPlayerList.ActionOf(entity)),
        .gamecontext => ListAction(self.mGameContextList.ActionOf(entity)),
    };
}

/// Does what a click asked for, other than EditUIElement, which is the editor's (it shows the UI Element panel). The
/// components are built again the next frame if they changed
pub fn Run(self: *const ComponentsPanel, engine_context: *EngineContext, action: Action) !void {
    const built = self.mBuiltFor orelse return;
    switch (action) {
        .Add, .Delete => {
            switch (built) {
                .entity => try self.mEntityList.Run(engine_context, ToListAction(EntityList, action)),
                .scene_layer => try self.mSceneList.Run(engine_context, ToListAction(SceneList, action)),
                .player => try self.mPlayerList.Run(engine_context, ToListAction(PlayerList, action)),
                .gamecontext => try self.mGameContextList.Run(engine_context, ToListAction(GameContextList, action)),
            }
        },
        .Preview => switch (built) {
            inline else => |object| {
                _ = try object.PlayAudio(engine_context);
            },
        },
        .Stop => switch (built) {
            inline else => |object| object.StopAudio(),
        },
        .EditTemplate => {
            const tmpl_ref = switch (built) {
                inline else => |object| object.GetComponent(TmplRefComponent),
            } orelse return;
            if (!tmpl_ref.mTmpl.IsIDValid()) return;
            //the event carries a reference of its own, which the editor takes over
            tmpl_ref.mTmpl.RetainAsset();
            try engine_context.mEditorEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .OpenTmplEvent = .{ .mTmpl = tmpl_ref.mTmpl } });
        },
        .EditUVs => if (built == .entity) {
            try engine_context.mEditorEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .OpenUVEditorEvent = .{ .mEntity = built.entity } });
        },
        .EditUIElement => {},
    }
}

/// One of the frame's UI events: a new type picked for the selected entity's rigid body
pub fn OnUIEvent(self: *const ComponentsPanel, engine_context: *EngineContext, event: EntityUIEvent) !void {
    const changed = switch (event.mEvent) {
        .ValueChanged => event.mEntity,
        else => return,
    };
    const dropdown = self.mBodyType orelse return;
    if (!changed.Eq(dropdown)) return;
    const built = self.mBuiltFor orelse return;
    if (built != .entity) return;
    const index = WidgetActions.ChosenIndex(dropdown) orelse return;
    const entity = built.entity;
    inline for (Entity.BodyTypeTags, 0..) |tag_type, i| {
        if (i == index) {
            const Set = struct {
                fn Run(context: *EngineContext, on: Entity) !void {
                    try on.SetBodyType(context, tag_type);
                }
            };
            try Histories.Record(engine_context, entity, Histories.StepName(engine_context, "Edit Body Type", entity), Set.Run, .{ engine_context, entity });
        }
    }
}

/// Rows of its own under a component's (see Inspector.RenderComponent), for what needs the object
pub fn After(self: *ComponentsPanel, comptime component_type: type, ui: *Inspector.Builder, _: *component_type, object: anytype) !void {
    const keep_allocator = ui.mEngineContext.ProgramKeep();
    const Object = @TypeOf(object);
    if (comptime component_type == RigidBodyComponent and Object == Entity) {
        //which of the body type tags it has, picked like an enum
        var names: [Entity.BodyTypeTags.len][]const u8 = undefined;
        var chosen: ?usize = null;
        inline for (Entity.BodyTypeTags, 0..) |tag_type, i| {
            names[i] = tag_type.Name;
            if (object.HasComponent(tag_type)) chosen = i;
        }
        const row = try Widgets.Row(ui.mEngineContext, .{ .Entity = ui.mParent });
        const label = try Widgets.Label(ui.mEngineContext, .{ .Entity = row }, "Body Type");
        label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = Inspector.LABEL_WIDTH };
        self.mBodyType = try Widgets.Dropdown(ui.mEngineContext, .{ .Entity = row }, &names, chosen);
    }
    if (comptime component_type == ControlComponent and Object == Player) {
        //allowed, since it can be meant (one key doing two things), but usually a mistake
        const engine_context = ui.mEngineContext;
        var others = try SameInputControls(engine_context.ProgramScratch(), object);
        while (others.next()) |other| {
            const control = other.GetComponent(ControlComponent).?;
            var buffer: [ControlInput.SHOWN_LEN]u8 = undefined;
            const name = if (other.GetComponent(PlayerNameComponent)) |name_component| name_component.mName.items else "another control";
            try ui.Note(try std.fmt.allocPrint(engine_context.ProgramScratch(), "{s} is also used by {s} ({s}.{s})", .{
                control.mInput.ShownText(&buffer), name, control.mAction.GetEnumName(), control.mAction.GetName(),
            }));
        }
    }
    if (comptime component_type == SceneComponent and Object == Scene) {
        //shown, not edited: the scene stack slots a scene by its layer when it is made
        try ui.Note(try std.fmt.allocPrint(ui.mEngineContext.ProgramScratch(), "Layer: {s}", .{@tagName(object.GetLayer())}));
    }
    if (comptime component_type == AudioComponent) {
        const buttons = try ui.Buttons(&.{ "Preview", "Stop" });
        try self.mButtons.append(keep_allocator, .{ .Button = buttons[0], .Action = .Preview });
        try self.mButtons.append(keep_allocator, .{ .Button = buttons[1], .Action = .Stop });
    }
    if (comptime component_type == SurfaceComponent and Object == Entity) {
        //with or without a texture: one without is drawn with the default texture, which its UVs pick a part of too
        const buttons = try ui.Buttons(&.{"Edit UVs"});
        try self.mButtons.append(keep_allocator, .{ .Button = buttons[0], .Action = .EditUVs });
    }
    if (comptime component_type == TmplRefComponent) {
        if (object.GetComponent(TmplRefComponent).?.mTmpl.IsIDValid()) {
            const buttons = try ui.Buttons(&.{"Edit Template"});
            try self.mButtons.append(keep_allocator, .{ .Button = buttons[0], .Action = .EditTemplate });
        }
    }
    if (comptime component_type == UIElementComponent and Object == Entity) {
        var count: usize = 0;
        if (UIManager.ElementOf(object)) |element| {
            inline for (UIComponents.SerializeList) |ui_component| {
                if (element.HasComponent(ui_component)) {
                    try ui.Note(ui_component.Name);
                    count += 1;
                }
            }
        }
        if (count == 0) try ui.Note("No UI components yet");
        const buttons = try ui.Buttons(&.{"Edit UI Element"});
        try self.mButtons.append(keep_allocator, .{ .Button = buttons[0], .Action = .EditUIElement });
    }
}

fn Rebuild(self: *ComponentsPanel, engine_context: *EngineContext, object: SelectedObject, present: u64) !void {
    const zone = Tracy.ZoneInit("ComponentsPanel::Rebuild", @src());
    defer zone.Deinit();
    //every list but the one about to be built, which takes itself away as it builds: that way it keeps which of its
    //headers are open while it is built again for the same object
    if (object != .entity) try self.mEntityList.Clear(engine_context);
    if (object != .scene_layer) try self.mSceneList.Clear(engine_context);
    if (object != .player) try self.mPlayerList.Clear(engine_context);
    if (object != .gamecontext) try self.mGameContextList.Clear(engine_context);
    self.mButtons.clearRetainingCapacity();
    self.mBodyType = null;
    self.mBuiltFor = object;
    self.mBuiltPresent = present;
    self.mBuiltLayerNames = NamesVersion(engine_context);
    self.mBuiltData = DataVersion(object);
    self.mBuiltOwned = OwnedOf(object);
    switch (object) {
        .entity => |entity| try self.mEntityList.Build(engine_context, self.mArea, self.mArea, entity, self),
        .scene_layer => |scene| try self.mSceneList.Build(engine_context, self.mArea, self.mArea, scene, self),
        .player => |player| try self.mPlayerList.Build(engine_context, self.mArea, self.mArea, player, self),
        .gamecontext => |game_context| try self.mGameContextList.Build(engine_context, self.mArea, self.mArea, game_context, self),
    }
    try self.mArea.MarkLayoutDirty(engine_context);
}

/// Takes every component list away, and what was added under them
fn Clear(self: *ComponentsPanel, engine_context: *EngineContext) !void {
    try self.mEntityList.Clear(engine_context);
    try self.mSceneList.Clear(engine_context);
    try self.mPlayerList.Clear(engine_context);
    try self.mGameContextList.Clear(engine_context);
    self.mButtons.clearRetainingCapacity();
    self.mBodyType = null;
    self.mBuiltFor = null;
}

/// Whether the selected object's enum file changed last frame: its EnumComponent's or ActionComponent's dropdown lists
/// the file's values
fn EnumFileChanged(engine_context: *EngineContext, object: SelectedObject) bool {
    const asset_manager = &engine_context.mAssetManager;
    if (!asset_manager.AnyFileChanged()) return false;
    return switch (object) {
        inline else => |typed| blk: {
            if (typed.GetComponent(EnumComponent)) |component| {
                if (component.mValue.FileChangedOnDisk(engine_context)) break :blk true;
            }
            if (typed.GetComponent(ActionComponent)) |component| {
                if (component.mAction.FileChangedOnDisk(engine_context)) break :blk true;
            }
            if (@TypeOf(typed) == Player) {
                if (typed.GetComponent(ControlComponent)) |component| {
                    if (component.mAction.FileChangedOnDisk(engine_context)) break :blk true;
                }
            }
            break :blk false;
        },
    };
}

/// Whether the selected object's list asked to be built again, by a field that decides what else is shown
fn TakeRebuild(self: *ComponentsPanel, engine_context: *EngineContext) bool {
    const root = switch (self.mBuiltFor.?) {
        .entity => self.mEntityList.mRoot,
        .scene_layer => self.mSceneList.mRoot,
        .player => self.mPlayerList.mRoot,
        .gamecontext => self.mGameContextList.mRoot,
    } orelse return false;
    return engine_context.mUIManager.TakeRebuild(root);
}

/// Which of its list's components the object has, as bits
fn PresentOf(object: SelectedObject) u64 {
    return switch (object) {
        .entity => |entity| EntityList.PresentOf(entity).mask,
        .scene_layer => |scene| SceneList.PresentOf(scene).mask,
        .player => |player| PlayerList.PresentOf(player).mask,
        .gamecontext => |game_context| GameContextList.PresentOf(game_context).mask,
    };
}

fn ListAction(list_action: anytype) ?Action {
    const action = list_action orelse return null;
    return switch (action) {
        .Add => |index| .{ .Add = index },
        .Delete => |index| .{ .Delete = index },
    };
}

fn ToListAction(comptime List: type, action: Action) List.Action {
    return switch (action) {
        .Add => |index| .{ .Add = index },
        .Delete => |index| .{ .Delete = index },
        else => unreachable,
    };
}

/// Both name sets the inspector shows on checkboxes, the collision layers' and the light channels', as one number that
/// changes when either is renamed, so the components are built again with the new names
/// Which build of which data file the selected object's DataComponent values are in, below any for none: changes when a file is
/// dropped on it, its file is built again (DataAsset.Generation), or it gets values for the first time
fn DataVersion(object: SelectedObject) u64 {
    return switch (object) {
        inline else => |typed| blk: {
            const data = typed.GetComponent(DataComponent) orelse break :blk 0;
            //still compiling, or doesn't compile: its row says which
            const asset = data.AssetOf() orelse {
                if (!data.mFile.IsIDValid()) break :blk 0;
                break :blk if (data.mFile.mManager.IsLoading(DataAsset, data.mFile.mID)) 1 else 2;
            };
            break :blk (@as(u64, data.mValuesFile.mID) << 32) | asset.Generation();
        },
    };
}

/// Which of the selected object's numbers layout sets: none for anything but an entity
fn OwnedOf(object: SelectedObject) LayoutSystem.Owned {
    return switch (object) {
        .entity => |entity| LayoutSystem.OwnedOf(entity),
        else => .{},
    };
}

fn NamesVersion(engine_context: *const EngineContext) u64 {
    return @as(u64, engine_context.mCollisionLayers.mVersion) << 32 | engine_context.mLightChannels.mVersion;
}

/// The other controls of `control`'s player (its main object, see ControlComponent) listening for the same input. None
/// while its input isn't set
fn SameInputControls(scratch_allocator: std.mem.Allocator, control: Player) !SameInputIterator {
    const own = control.GetComponent(ControlComponent).?.mInput;
    const ids = if (own.IsSet()) try control.mManager.GetPlayerGroup(scratch_allocator, .{ .Component = ControlComponent }) else std.ArrayList(Player.Type).empty;
    return .{ .mControl = control, .mOwner = control.GetMainObject(), .mInput = own, .mIDs = ids.items };
}

const SameInputIterator = struct {
    mControl: Player,
    mOwner: Player,
    mInput: ControlInput,
    mIDs: []const Player.Type,
    mIndex: usize = 0,

    fn next(self: *SameInputIterator) ?Player {
        while (self.mIndex < self.mIDs.len) {
            const other = Player{ .mID = self.mIDs[self.mIndex], .mManager = self.mControl.mManager };
            self.mIndex += 1;
            if (other.Eq(self.mControl) or !other.GetMainObject().Eq(self.mOwner)) continue;
            if (ControlInput.Same(other.GetComponent(ControlComponent).?.mInput, self.mInput)) return other;
        }
        return null;
    }
};
