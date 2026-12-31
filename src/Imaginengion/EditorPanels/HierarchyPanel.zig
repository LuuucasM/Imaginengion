//! A hierarchy panel, in the editor's own UI, in one of the shell's hierarchy tabs: a tree of the world's objects of one
//! type (entities, scenes, players or game contexts), the top level ones with what is under each nested below it. Scenes
//! come in stack order, the top layer first. Clicking a row selects its object, clicking the colored stripe a scene's
//! row or a top level entity's row starts with selects that scene, and the selected object's row is highlighted
//! however it was selected. Every row can be dragged, carrying its object (ObjectRefComponent): dropped on another row
//! it goes under that row's object, dropped on the panel around the rows it is taken off its parent. Right
//! clicking a row offers New Child, Make Template, Duplicate and Delete (and New Entity for a scene), right clicking the panel New
//! of its type. Entities and scenes also offer ready-made UI entities (a panel, text, a button, ...), each made by its
//! widget builder (Widgets): the panel's menu puts one in the selected scene, an entity's row under that entity, a
//! scene's row at the top of that scene. An object file of its type dragged from the Content Browser onto the panel is loaded into the world (an
//! entity into the selected scene) and selected. Every frame its tab is shown the world's objects are walked and checked against the shape of the tree that was built
//! (which objects, under which), and it is built again when that changed, keeping which nodes were open; a rename only
//! changes the row's text. Built with BuildForRoots it shows only the objects it is handed each frame and what is under
//! them instead of a whole world, with no menu of its own and no Delete or Make Template on those top rows: a template's
//! tree, in a template edit window, where a template file dropped on a row nests a copy of it there (OnTmplDrop)
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const EditorShortcuts = @import("../Programs/EditorShortcuts.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const PathType = @import("../ECSManagers/AManager.zig").PathType;
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const UIManager = @import("../UI/UIManager.zig");
const Widgets = @import("../UI/Widgets.zig");
const StyleSystem = @import("../UI/StyleSystem.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const EntityTagComponent = @import("../ECS/Components.zig").EntityTagComponent;
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;
const Histories = @import("../Undo/Histories.zig");
const RowRename = @import("RowRename.zig");
const Serializer = @import("../Serializer/Serializer.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const PointerDroppedEvent = @import("../Events/PointerEventData.zig").PointerDroppedEvent;
const MathTypes = @import("../Math/MathTypes.zig");

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const LayoutSystem = @import("../UI/LayoutSystem.zig");
const TextComponent = EntityComponents.TextComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const SelectedTag = EntityComponents.SelectedTag;
const DragSourceComponent = EntityComponents.DragSourceComponent;
const DropTargetComponent = EntityComponents.DropTargetComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const ObjectRefComponent = EntityComponents.ObjectRefComponent;
const NameComponent = EntityComponents.NameComponent;
const TmplRefComponent = EntityComponents.TmplRefComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const HoveredTag = EntityComponents.HoveredTag;
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const StackPosComponent = SceneComponents.StackPosComponent;
const SceneUUIDComponent = SceneComponents.UUIDComponent;
const ActionComponent = EntityComponents.ActionComponent;
const ControlComponent = @import("../ECSComponents/PComponents.zig").ControlComponent;

/// The ready-made UI entities the entity and scene menus offer, each one widget builder's
pub const UIKind = enum {
    Panel,
    Text,
    Button,
    Checkbox,
    TextField,

    /// Its menu item's text, and the name of what it makes
    pub fn Name(self: UIKind) []const u8 {
        return switch (self) {
            .Panel => "Panel",
            .Text => "Text",
            .Button => "Button",
            .Checkbox => "Checkbox",
            .TextField => "Text Field",
        };
    }
};

/// A new Panel's size
const UI_PANEL_SIZE = MathTypes.Vec2(f32){ .x = 200, .y = 150 };
/// The width a ready-made UI entity that fills what it is in gets when it isn't in a layout, where there is nothing to
/// fill (in an overlay it would be the whole screen). In overlay units, like the rest of a widget's sizes
const UI_TOP_WIDTH: f32 = 200;

/// The panel for objects of type T
pub fn HierarchyPanel(comptime T: type) type {
    const ECSManagerT = WorldManager.ManagerT(T).ECSManagerT;
    const ChildComponent = ECSManagerT.ChildComponent;
    const EntityTagQuery = GroupQuery{ .Component = EntityTagComponent };
    const ChildQuery = GroupQuery{ .Component = ChildComponent };

    return struct {
        const Self = @This();

        /// The kind of object its rows carry (ObjectRefComponent)
        const OBJECT_KIND: std.meta.Tag(ObjectRefComponent.Ref) = switch (T) {
            Entity => .entity,
            Scene => .scene_layer,
            Player => .player,
            GameContext => .gamecontext,
            else => unreachable,
        };

        /// The files it takes: of its type. A constant, so the drop target can keep pointing at it
        const FILE_EXTENSIONS: []const []const u8 = &.{std.mem.span(Serializer.FileExtension(T))};
        /// The template files a row of a template's tree takes, to nest a copy under its object: of its type, and for a
        /// scene entity templates too
        const TMPL_EXTENSIONS: []const []const u8 = if (T == Scene) &.{ FILE_EXTENSIONS[0], std.mem.span(Serializer.FileExtension(Entity)) } else FILE_EXTENSIONS;

        /// Top level objects: tagged as real objects, minus anything that is someone's child
        const ROOT_QUERY = GroupQuery{ .Not = .{ .mFirst = &EntityTagQuery, .mSecond = &ChildQuery } };

        /// What a click on the panel does
        pub const Action = union(enum) {
            /// a row clicked: its object selected
            Select: T,
            /// a row's stripe clicked: the scene it is the color of selected
            SelectScene: Scene,
            /// from a row's menu, for the object it was opened on. A scene's NewChild isn't in the scene stack and only
            /// holds more components for it, the other two are, in the game or the overlay layer
            NewChild,
            NewGameChild,
            NewOverlayChild,
            NewEntity,
            MakeTemplate,
            Duplicate,
            Delete,
            /// a ready-made UI entity under the entity, or at the top of the scene, it was opened on
            NewUIChild: UIKind,
            /// a child holding an action port (ActionComponent), and for a player one holding a control
            NewAction,
            NewControl,
            /// from the panel's menu
            New,
            NewOverlay,
            /// a ready-made UI entity in the selected scene
            NewUI: UIKind,
        };

        const MenuItem = struct {
            Item: Entity,
            Action: Action,
        };

        const Row = struct {
            Header: Entity,
            Label: Entity,
            /// what folds away under a node, null for a leaf, and the arrow that says whether it is
            Content: ?Entity,
            Arrow: Entity,
            Object: T,
            /// 0 for a top row
            Depth: u32,
            /// the stripe the row starts with and the scene it is the color of, null for none
            Stripe: ?Stripe,
        };

        const Stripe = struct {
            Bar: Entity,
            Scene: Scene,
        };

        /// A whole world's objects, or only what it is handed (BuildForRoots)
        const Mode = enum { World, Roots };

        /// The tab's page (or pane) it is built into, folded away while another tab is picked
        mPage: Entity = .uninit,
        mArea: Entity = .uninit,
        /// The tree, null while none is built
        mTree: ?Entity = null,
        mRows: std.ArrayList(Row) = .empty,
        /// The world and the tree's shape (each object's id and depth, in order) as they were when it was built
        mBuiltWorld: ?*WorldManager = null,
        mBuiltShape: std.ArrayList(u64) = .empty,
        /// Which objects' nodes were open, kept across building the tree again
        mOpen: std.AutoHashMapUnmanaged(T.Type, void) = .empty,
        /// The menu every row opens, and its items, and the object it was last opened on
        mRowMenu: Entity = .uninit,
        mRowItems: std.ArrayList(MenuItem) = .empty,
        mMenuObject: ?T = null,
        /// The panel's own menu's items
        mAreaItems: std.ArrayList(MenuItem) = .empty,
        mMode: Mode = .World,

        /// Builds the panel into `page`, one of the shell's hierarchy tabs: a whole world's objects
        pub fn Build(engine_context: *EngineContext, page: Entity) !Self {
            var self = try Make(engine_context, page, .World);
            try self.AddAreaMenu(engine_context);
            //it takes files of its type, and its own rows, which are taken off their parents
            var drop_target = DropTargetComponent.Accepting(&.{ FileRefComponent, ObjectRefComponent });
            drop_target.mExtensions = FILE_EXTENSIONS;
            drop_target.mObjectKind = OBJECT_KIND;
            _ = try self.mArea.AddComponent(engine_context, drop_target);
            return self;
        }

        /// Builds a tree of only the objects UpdateRoots hands it, into `page`
        pub fn BuildForRoots(engine_context: *EngineContext, page: Entity) !Self {
            return try Make(engine_context, page, .Roots);
        }

        fn Make(engine_context: *EngineContext, page: Entity, mode: Mode) !Self {
            const zone = Tracy.ZoneInit("HierarchyPanel::Build", @src());
            defer zone.Deinit();
            var self = Self{ .mMode = mode, .mPage = page };
            self.mArea = try Widgets.ScrollArea(engine_context, .{ .Entity = page });
            //a background, so a right click on the empty part of the panel opens its menu
            _ = try self.mArea.AddComponent(engine_context, SurfaceComponent{});
            try UIManager.Style(engine_context, self.mArea, "Window");

            //one menu for every row, made once: its items act on the row it was opened on
            self.mRowMenu = try Widgets.NewContextMenu(engine_context, self.mArea);
            const type_name = TypeName();
            try self.AddRowItem(engine_context, try std.fmt.allocPrint(engine_context.ProgramScratch(), "New Child {s}", .{type_name}), .NewChild);
            if (T == Scene) {
                try self.AddRowItem(engine_context, "New Game Child Scene", .NewGameChild);
                try self.AddRowItem(engine_context, "New Overlay Child Scene", .NewOverlayChild);
                try self.AddRowItem(engine_context, "New Entity", .NewEntity);
            }
            if (T == Entity or T == Scene) {
                const ui_menu = try Widgets.Submenu(engine_context, self.mRowMenu, if (T == Entity) "New UI Child" else "New UI Entity");
                for (std.enums.values(UIKind)) |kind| {
                    try self.AddItem(engine_context, ui_menu, &self.mRowItems, kind.Name(), .{ .NewUIChild = kind });
                }
            }
            try self.AddItemWith(engine_context, self.mRowMenu, &self.mRowItems, "New Action", .NewAction, .{});
            if (T == Player) try self.AddItemWith(engine_context, self.mRowMenu, &self.mRowItems, "New Control", .NewControl, .{});
            try self.AddRowItem(engine_context, "Make Template", .MakeTemplate);
            //the keys work on the editor's selection, which a template window's tree doesn't pick
            const keys = mode == .World;
            try self.AddItemWith(engine_context, self.mRowMenu, &self.mRowItems, try std.fmt.allocPrint(engine_context.ProgramScratch(), "Duplicate {s}", .{type_name}), .Duplicate, .{ .Shortcut = if (keys) EditorShortcuts.Text(.Duplicate) else null });
            try self.AddItemWith(engine_context, self.mRowMenu, &self.mRowItems, try std.fmt.allocPrint(engine_context.ProgramScratch(), "Delete {s}", .{type_name}), .Delete, .{ .Shortcut = if (keys) EditorShortcuts.Text(.Delete) else null });
            return self;
        }

        /// The panel's own menu, New of its type, on its empty space
        fn AddAreaMenu(self: *Self, engine_context: *EngineContext) !void {
            const keep_allocator = engine_context.ProgramKeep();
            const item_options: Widgets.MenuItemOptions = .{};
            const area_menu = try Widgets.ContextMenu(engine_context, self.mArea);
            switch (T) {
                Entity => {
                    try self.mAreaItems.append(keep_allocator, .{ .Item = try Widgets.MenuItem(engine_context, area_menu, "New Entity", item_options), .Action = .New });
                    const ui_menu = try Widgets.Submenu(engine_context, area_menu, "New UI Entity");
                    for (std.enums.values(UIKind)) |kind| {
                        try self.AddItem(engine_context, ui_menu, &self.mAreaItems, kind.Name(), .{ .NewUI = kind });
                    }
                },
                Scene => {
                    try self.mAreaItems.append(keep_allocator, .{ .Item = try Widgets.MenuItem(engine_context, area_menu, "New Game Scene", item_options), .Action = .New });
                    try self.mAreaItems.append(keep_allocator, .{ .Item = try Widgets.MenuItem(engine_context, area_menu, "New Overlay Scene", item_options), .Action = .NewOverlay });
                },
                Player => try self.mAreaItems.append(keep_allocator, .{ .Item = try Widgets.MenuItem(engine_context, area_menu, "New Player", item_options), .Action = .New }),
                GameContext => try self.mAreaItems.append(keep_allocator, .{ .Item = try Widgets.MenuItem(engine_context, area_menu, "New Game Context", item_options), .Action = .New }),
                else => @compileError("Not an object type: " ++ @typeName(T)),
            }
        }

        pub fn Deinit(self: *Self, keep_allocator: std.mem.Allocator) void {
            self.mRows.deinit(keep_allocator);
            self.mBuiltShape.deinit(keep_allocator);
            self.mOpen.deinit(keep_allocator);
            self.mRowItems.deinit(keep_allocator);
            self.mAreaItems.deinit(keep_allocator);
        }

        /// Whether it is shown: a hierarchy tab's page is folded away while another tab is picked, and the scenes' tree is
        /// while the scene stack is open (SceneStackPanel)
        pub fn IsOpen(self: Self) bool {
            for ([_]Entity{ self.mPage, self.mArea }) |part| {
                const item = part.GetComponent(LayoutComponent) orelse continue;
                if (item.mCollapsed) return false;
            }
            return true;
        }

        /// Once a frame, before layout, while its page is shown: `world`'s tree built again if its shape changed, each row named after its
        /// object, the selected object's row highlighted, and the panel's menu's items greyed out when they can't be
        /// done (New Entity and the New UI Entity ones need a scene in the scene stack selected)
        pub fn Update(self: *Self, engine_context: *EngineContext, world: *WorldManager, selected: ?SelectedObject) !void {
            if (!self.IsOpen()) return;
            const zone = Tracy.ZoneInit("HierarchyPanel::Update", @src());
            defer zone.Deinit();
            const scratch_allocator = engine_context.ProgramScratch();

            //as many as last time, which is how many there are unless the tree changed
            var objects: std.ArrayList(T) = try .initCapacity(scratch_allocator, self.mBuiltShape.items.len);
            var shape: std.ArrayList(u64) = try .initCapacity(scratch_allocator, self.mBuiltShape.items.len);
            try Walk(scratch_allocator, world, &objects, &shape);
            try self.Sync(engine_context, world, objects.items, shape.items, selected);
            if (T == Entity) {
                const has_scene = SelectedSceneOf(selected) != null;
                for (self.mAreaItems.items) |item| try WidgetActions.SetDisabled(engine_context, item.Item, !has_scene);
            }
        }

        /// Once a frame, while its page is shown, for a tree built with BuildForRoots: `roots` and what is under them, in that order, the tree built
        /// again if that changed, and the selected object's row highlighted
        pub fn UpdateRoots(self: *Self, engine_context: *EngineContext, roots: []const T, selected: ?SelectedObject) !void {
            if (!self.IsOpen()) return;
            const zone = Tracy.ZoneInit("HierarchyPanel::UpdateRoots", @src());
            defer zone.Deinit();
            const scratch_allocator = engine_context.ProgramScratch();
            var objects: std.ArrayList(T) = .empty;
            var shape: std.ArrayList(u64) = .empty;
            for (roots) |root| {
                if (root.IsActive()) try Visit(scratch_allocator, root, 0, &objects, &shape);
            }
            try self.Sync(engine_context, null, objects.items, shape.items, selected);
        }

        /// The tree built again if its shape changed, each row named after its object, and the selection highlighted
        fn Sync(self: *Self, engine_context: *EngineContext, world: ?*WorldManager, objects: []const T, shape: []const u64, selected: ?SelectedObject) !void {
            if (self.mBuiltWorld != world or !std.mem.eql(u64, shape, self.mBuiltShape.items) or self.mTree == null) {
                try self.Rebuild(engine_context, world, objects, shape);
            }
            for (self.mRows.items) |row| try WidgetActions.SetText(engine_context, row.Label, self.LabelOf(engine_context, row));
            try self.ShowSelected(engine_context, selected);
        }

        // a row's name, with " *" after it for an object saved in a file of its own with changes not saved yet: a
        // scene, or a player or game context at the top
        fn LabelOf(self: *const Self, engine_context: *EngineContext, row: Row) []const u8 {
            if (T == Entity or self.mMode != .World or row.Depth != 0) return NameOf(row.Object);
            return MarkedName(engine_context, row.Object);
        }

        /// What a left click on `entity` does, `target` being what is deepest under the pointer: a row selects its
        /// object, or its scene if it was the row's stripe that was clicked, a menu item does its action. Null for
        /// anything else
        pub fn ActionOf(self: *const Self, entity: Entity, target: Entity) ?Action {
            for (self.mRows.items) |row| {
                if (!row.Header.Eq(entity)) continue;
                if (row.Stripe) |stripe| {
                    if (stripe.Bar.Eq(target)) return .{ .SelectScene = stripe.Scene };
                }
                return .{ .Select = row.Object };
            }
            for ([_][]const MenuItem{ self.mRowItems.items, self.mAreaItems.items }) |items| {
                for (items) |item| {
                    if (item.Item.Eq(entity)) return item.Action;
                }
            }
            return null;
        }

        /// A right click on `entity`: on a row, the row menu is about to open for its object, and its items are greyed
        /// out for what can't be done to it (Make Template with no project open, for a copy of a template, or for a
        /// template's own root, which it would delete, or an entity in a scene that isn't in the scene stack)
        pub fn OnRightClick(self: *Self, engine_context: *EngineContext, entity: Entity) !void {
            for (self.mRows.items) |row| {
                if (!row.Header.Eq(entity)) continue;
                self.mMenuObject = row.Object;
                //a template's own root can't go, or have a copy next to it: the template is it
                const can_delete = self.mMode == .World or row.Depth > 0;
                const can_have_entities = T != Scene or row.Object.IsInStack();
                const can_make_template = engine_context.mProject.IsOpen() and !row.Object.HasComponent(TmplRefComponent) and can_delete;
                for (self.mRowItems.items) |item| {
                    if (item.Action == .MakeTemplate) try WidgetActions.SetDisabled(engine_context, item.Item, !can_make_template);
                    if (item.Action == .Delete or item.Action == .Duplicate) try WidgetActions.SetDisabled(engine_context, item.Item, !can_delete);
                    if (item.Action == .NewEntity or item.Action == .NewUIChild) try WidgetActions.SetDisabled(engine_context, item.Item, !can_have_entities);
                }
                return;
            }
        }

        /// Does what a click asked for, in `world`. Select changes the editor's selection, and so does Duplicate, to the copy. One that changes objects is one undo step ("Delete Player"), in the history of the
        /// object it is for, or of `world` for a new top level object
        pub fn Run(self: *const Self, engine_context: *EngineContext, action: Action, world: *WorldManager, selected: *?SelectedObject) !void {
            switch (action) {
                .Select => |object| selected.* = ToSelected(object),
                .SelectScene => |scene| selected.* = .{ .scene_layer = scene },
                //the editor makes it at the end of the frame, and records it there with the file it writes
                .MakeTemplate => try self.Do(engine_context, action, world, selected),
                else => {
                    const step = self.StepOf(engine_context, action, world, selected.*) orelse return;
                    try Histories.RecordAt(engine_context, step.Target, step.Name, Do, .{ self, engine_context, action, world, selected });
                },
            }
        }

        /// The undo step an action that changes objects is: its name, and the history it goes in (null for none)
        const StepInfo = struct { Target: ?Histories.Target, Name: []const u8 };

        // the selected scene if entities can go in it, null for anything else
        fn SelectedSceneOf(selected: ?SelectedObject) ?Scene {
            const object = selected orelse return null;
            if (object != .scene_layer or !object.scene_layer.IsActive() or !object.scene_layer.IsInStack()) return null;
            return object.scene_layer;
        }

        // null for an action that does nothing: a menu whose object has gone, or no scene for the entity to go in
        fn StepOf(self: *const Self, engine_context: *EngineContext, action: Action, world: *WorldManager, selected: ?SelectedObject) ?StepInfo {
            const selected_scene = SelectedSceneOf(selected);
            switch (action) {
                .Select, .SelectScene, .MakeTemplate => unreachable,
                .New => {
                    if (T == Entity) {
                        const scene = selected_scene orelse return null;
                        return .{ .Target = Histories.TargetFor(engine_context, scene), .Name = "New Entity" };
                    }
                    return .{ .Target = Histories.TargetFor(engine_context, world), .Name = StepName(engine_context, "New", TypeName()) };
                },
                .NewOverlay => return .{ .Target = Histories.TargetFor(engine_context, world), .Name = "New Overlay Scene" },
                .NewUI => |kind| {
                    const scene = selected_scene orelse return null;
                    return .{ .Target = Histories.TargetFor(engine_context, scene), .Name = StepName(engine_context, "New", kind.Name()) };
                },
                .NewChild, .NewGameChild, .NewOverlayChild, .NewEntity, .Duplicate, .Delete, .NewUIChild, .NewAction, .NewControl => {
                    const object = self.mMenuObject orelse return null;
                    if (!object.IsActive()) return null;
                    if (T == Scene and (action == .NewEntity or action == .NewUIChild) and !object.IsInStack()) return null;
                    const name = switch (action) {
                        .NewChild => StepName(engine_context, "New Child of", NameOf(object)),
                        .NewGameChild => StepName(engine_context, "New Game Child of", NameOf(object)),
                        .NewOverlayChild => StepName(engine_context, "New Overlay Child of", NameOf(object)),
                        .NewEntity => StepName(engine_context, "New Entity in", NameOf(object)),
                        .Duplicate => StepName(engine_context, "Duplicate", NameOf(object)),
                        .Delete => StepName(engine_context, "Delete", NameOf(object)),
                        .NewUIChild => |kind| StepName(engine_context, "New", kind.Name()),
                        .NewAction => StepName(engine_context, "New Action on", NameOf(object)),
                        .NewControl => StepName(engine_context, "New Control on", NameOf(object)),
                        else => unreachable,
                    };
                    return .{ .Target = Histories.TargetFor(engine_context, object), .Name = name };
                },
            }
        }

        // what Run does for an action
        fn Do(self: *const Self, engine_context: *EngineContext, action: Action, world: *WorldManager, selected: *?SelectedObject) !void {
            const keep_allocator = engine_context.Keep();
            switch (action) {
                .Select, .SelectScene => unreachable,
                .New => switch (T) {
                    Entity => if (selected.*) |object| {
                        if (object == .scene_layer) _ = try object.scene_layer.CreateEntity(engine_context, Entity.DefaultConfig);
                    },
                    Scene => _ = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig),
                    Player => _ = try world.CreatePlayer(engine_context, Player.DefaultConfig),
                    GameContext => _ = try world.CreateGameContext(engine_context, GameContext.DefaultConfig),
                    else => unreachable,
                },
                .NewOverlay => if (T == Scene) {
                    _ = try world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
                },
                .NewUI => |kind| if (T == Entity) {
                    if (selected.*) |object| {
                        if (object == .scene_layer) _ = try self.NewUIEntity(engine_context, kind, .{ .Scene = object.scene_layer });
                    }
                },
                .NewChild, .NewGameChild, .NewOverlayChild, .NewEntity, .MakeTemplate, .Duplicate, .Delete, .NewUIChild, .NewAction, .NewControl => {
                    const object = self.mMenuObject orelse return;
                    if (!object.IsActive()) return;
                    switch (action) {
                        .NewChild => _ = try object.CreateChild(engine_context, .Entity, T.DefaultConfig),
                        .NewGameChild, .NewOverlayChild => if (T == Scene) {
                            _ = try object.CreateStackedChild(engine_context, if (action == .NewGameChild) .GameLayer else .OverlayLayer, Scene.DefaultConfig);
                        },
                        .NewEntity => if (T == Scene) {
                            _ = try object.CreateEntity(engine_context, Entity.DefaultConfig);
                        },
                        .MakeTemplate => try engine_context.mEditorEventManager.Insert(keep_allocator, .EndOfFrame, .{ .MakeTmplEvent = .{ .mObject = ToSelected(object) } }),
                        .Duplicate => selected.* = ToSelected(try object.Duplicate(engine_context)),
                        .Delete => try object.Delete(engine_context),
                        .NewUIChild => |kind| switch (T) {
                            Entity => _ = try self.NewUIEntity(engine_context, kind, .{ .Entity = object }),
                            Scene => _ = try self.NewUIEntity(engine_context, kind, .{ .Scene = object }),
                            else => {},
                        },
                        .NewAction => selected.* = ToSelected(try NewAction(engine_context, object)),
                        .NewControl => if (T == Player) {
                            selected.* = ToSelected(try NewControl(engine_context, object));
                        },
                        else => unreachable,
                    }
                },
            }
        }

        /// A drop on the panel. One of its rows dropped on another row is moved under that row's object, keeping its
        /// local transform (SetParent), and dropped on the panel around the rows it is taken off its parent (to the top
        /// of its scene, for an entity). Let go over its own row it stays where it was. A move that can't be made (under
        /// itself, into another scene) is logged and nothing changes. An object file of its type is opened in
        /// `world` (OpenFile), as Open Scene does. An entity goes into the selected scene, as New Entity does. The selection stays
        /// as it was, so more can be dropped into that scene
        pub fn OnDrop(self: *const Self, engine_context: *EngineContext, on: Entity, dropped: PointerDroppedEvent, world: *WorldManager, selected: ?SelectedObject) !void {
            if (dropped.mSource.GetComponent(ObjectRefComponent)) |object_ref| {
                if (std.meta.activeTag(object_ref.mObject) != OBJECT_KIND) return;
                const moved: T = @field(object_ref.mObject, @tagName(OBJECT_KIND));
                if (!moved.IsActive()) return;
                const new_parent: ?T = if (on.Eq(self.mArea)) parent: {
                    //the pointer is still over the dragged row: it was let go where it started
                    if (dropped.mSource.HasComponent(HoveredTag)) return;
                    break :parent null;
                } else self.RowObjectOf(on) orelse return;
                const name = if (new_parent) |parent|
                    std.fmt.allocPrint(engine_context.ProgramScratch(), "Move {s} under {s}", .{ NameOf(moved), NameOf(parent) }) catch "Move"
                else
                    StepName(engine_context, "Move to the Top", NameOf(moved));
                Histories.Record(engine_context, moved, name, T.SetParent, .{ moved, engine_context, new_parent }) catch |err| {
                    if (!IsRefusedMove(err)) return err;
                    std.log.warn("{s} can't be moved there: {s}", .{ NameOf(moved), @errorName(err) });
                };
                return;
            }
            if (!on.Eq(self.mArea)) return;
            const file_ref = dropped.mSource.GetComponent(FileRefComponent) orelse return;
            const rel_path = file_ref.mRelPath.items;
            switch (T) {
                Entity => {
                    const scene = SelectedSceneOf(selected) orelse {
                        std.log.warn("Select a scene in the scene stack to load {s} into", .{rel_path});
                        return;
                    };
                    OpenFile(Entity, engine_context, scene, rel_path, file_ref.mPathType);
                },
                else => OpenFile(T, engine_context, world, rel_path, file_ref.mPathType),
            }
        }

        /// A drop on a row of a template's tree (BuildForRoots): a template file nests a copy of that template under the
        /// row's object (NewTmplShell) as an undo step, which is handed back to be selected. Null for anything else, and for `own`, the
        /// template the tree is of, which can't go inside itself
        pub fn OnTmplDrop(self: *const Self, engine_context: *EngineContext, on: Entity, dropped: PointerDroppedEvent, own: AssetHandle) !?SelectedObject {
            if (self.mMode != .Roots) return null;
            const object = self.RowObjectOf(on) orelse return null;
            const file_ref = dropped.mSource.GetComponent(FileRefComponent) orelse return null;
            const rel_path = file_ref.mRelPath.items;
            const kind = Serializer.ObjectKindOf(std.fs.path.extension(rel_path)) orelse return null;
            var tmpl = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = file_ref.mPathType } });
            defer tmpl.ReleaseAsset();
            if (tmpl.mID == own.mID) {
                std.log.warn("{s} can't go inside itself", .{rel_path});
                return null;
            }
            const name = std.fmt.allocPrint(engine_context.ProgramScratch(), "Put {s} in {s}", .{ std.fs.path.stem(rel_path), NameOf(object) }) catch "Put Template In";
            const shell = try Histories.Record(engine_context, object, name, NewShell, .{ engine_context, object, kind, tmpl });
            if (shell == null) std.log.warn("{s} can't go under {s}", .{ rel_path, NameOf(object) });
            return shell;
        }

        // null for a kind of template that can't go under the object
        fn NewShell(engine_context: *EngineContext, object: T, kind: Serializer.ObjectKind, tmpl: AssetHandle) !?SelectedObject {
            return switch (kind) {
                .Entity => if (T == Entity or (T == Scene and object.IsInStack())) .{ .entity = try object.NewTmplShell(Entity, engine_context, tmpl) } else null,
                .Scene => if (T == Scene) .{ .scene_layer = try object.NewTmplShell(Scene, engine_context, tmpl) } else null,
                .Player => if (T == Player) .{ .player = try object.NewTmplShell(Player, engine_context, tmpl) } else null,
                .GameContext => if (T == GameContext) .{ .gamecontext = try object.NewTmplShell(GameContext, engine_context, tmpl) } else null,
            };
        }

        /// The row of `object`, every folded node it is under opened, to be renamed in. Null for an object with no row here
        pub fn OpenRow(self: *const Self, engine_context: *EngineContext, object: T) !?RowRename.Row {
            const rows = self.mRows.items;
            const index = for (rows, 0..) |row, i| {
                if (row.Object.Eq(object)) break i;
            } else return null;
            //what it is under: going up the rows, each one less deep than any before it
            var depth = rows[index].Depth;
            var above = index;
            while (depth > 0) {
                above -= 1;
                if (rows[above].Depth >= depth) continue;
                depth = rows[above].Depth;
                const content = rows[above].Content.?;
                if (content.GetComponent(LayoutComponent).?.mCollapsed) try WidgetActions.Fold(engine_context, content, rows[above].Arrow);
            }
            return .{ .Header = rows[index].Header, .Label = rows[index].Label };
        }

        /// The object of the row whose header is `header`, null for none of this panel's
        fn RowObjectOf(self: *const Self, header: Entity) ?T {
            for (self.mRows.items) |row| {
                if (row.Header.Eq(header)) return row.Object;
            }
            return null;
        }

        /// Whether SetParent turned the move down (see its errors), rather than failing
        fn IsRefusedMove(err: anyerror) bool {
            return switch (err) {
                error.WouldLoop, error.IsScript, error.OtherWorld, error.OtherScene => true,
                else => false,
            };
        }

        fn AddRowItem(self: *Self, engine_context: *EngineContext, text: []const u8, action: Action) !void {
            try self.AddItem(engine_context, self.mRowMenu, &self.mRowItems, text, action);
        }

        /// An item of `menu` doing `action`, kept in `items`
        fn AddItem(self: *Self, engine_context: *EngineContext, menu: Entity, items: *std.ArrayList(MenuItem), text: []const u8, action: Action) !void {
            try self.AddItemWith(engine_context, menu, items, text, action, .{});
        }

        fn AddItemWith(_: *Self, engine_context: *EngineContext, menu: Entity, items: *std.ArrayList(MenuItem), text: []const u8, action: Action, options: Widgets.MenuItemOptions) !void {
            const item = try Widgets.MenuItem(engine_context, menu, text, options);
            try items.append(engine_context.ProgramKeep(), .{ .Item = item, .Action = action });
        }

        /// A ready-made UI entity of `kind` under `parent`, named after its kind. It takes the theme's look once and is
        /// then no longer styled, so the colors and font set on it stay. One that starts a layout tree of its own
        /// (not inside a container) gets a width of its own if it fills what it is in. Widgets are built in the
        /// theme's units, so its sizes are turned into the scene's the same way the theme's are: world units in a
        /// game scene, and menu sized in a game's overlay (StyleSystem.ThemeUnit)
        fn NewUIEntity(_: *const Self, engine_context: *EngineContext, kind: UIKind, parent: Widgets.Parent) !Entity {
            const entity = switch (kind) {
                .Panel => try Widgets.Panel(engine_context, parent, UI_PANEL_SIZE),
                .Text => try Widgets.Label(engine_context, parent, "Text"),
                .Button => try Widgets.Button(engine_context, parent, "Button"),
                .Checkbox => try Widgets.Checkbox(engine_context, parent, "Checkbox"),
                .TextField => try Widgets.TextField(engine_context, parent, "Text"),
            };
            try entity.SetName(engine_context, kind.Name());
            //what is inside it named for what it is too: a button's or field's text, a checkbox's box and text
            var children = entity.GetIterator(.Child);
            while (children.next()) |child| try child.SetName(engine_context, if (child.HasComponent(TextComponent)) "Text" else "Box");
            //with no theme to color its box when it is checked, a checkbox shows it with a mark
            if (kind == .Checkbox) try (try Widgets.AddCheckMark(engine_context, entity)).SetName(engine_context, "Check");
            const starts_tree = switch (parent) {
                .Scene => true,
                .Entity => |parent_entity| !LayoutSystem.IsContainer(parent_entity),
            };
            if (starts_tree) {
                const item = entity.GetComponentMut(LayoutComponent).?;
                if (item.mWidth == .Fill) item.mWidth = .{ .Fixed = UI_TOP_WIDTH };
            }
            const unit = StyleSystem.ThemeUnit(entity);
            if (unit != 1) try Widgets.ScaleSizes(engine_context, entity, unit);
            //it starts out looking as the theme has it, and then keeps what is set on it: only the editor follows a theme
            UIManager.StyleOnce(entity);
            return entity;
        }

        /// The world's objects of type T in the order the tree shows them, each before what is under it, and the
        /// tree's shape: each one's id and depth
        fn Walk(scratch_allocator: std.mem.Allocator, world: *WorldManager, objects: *std.ArrayList(T), shape: *std.ArrayList(u64)) !void {
            const root_ids = switch (T) {
                Entity => try world.GetEntityGroup(scratch_allocator, ROOT_QUERY),
                Scene => try world.GetSceneGroup(scratch_allocator, ROOT_QUERY),
                Player => try world.GetPlayerGroup(scratch_allocator, ROOT_QUERY),
                GameContext => try world.GetGameContextGroup(scratch_allocator, ROOT_QUERY),
                else => unreachable,
            };
            //the top layer first, so the scene that gets events first is the first row
            if (T == Scene) std.sort.insertion(Scene.Type, root_ids.items, world, struct {
                fn Above(w: *WorldManager, a: Scene.Type, b: Scene.Type) bool {
                    return StackPosOf(w, b) < StackPosOf(w, a);
                }
            }.Above);
            for (root_ids.items) |id| try Visit(scratch_allocator, ObjectOf(world, id), 0, objects, shape);
        }

        fn Visit(scratch_allocator: std.mem.Allocator, object: T, depth: u32, objects: *std.ArrayList(T), shape: *std.ArrayList(u64)) !void {
            try objects.append(scratch_allocator, object);
            try shape.append(scratch_allocator, (@as(u64, object.mID) << 32) | depth);
            var children = object.GetIterator(.Child);
            while (children.next()) |child| try Visit(scratch_allocator, child, depth + 1, objects, shape);
        }

        /// The old tree hidden and deleted, and a new one built for `objects`, its open nodes still open
        fn Rebuild(self: *Self, engine_context: *EngineContext, world: ?*WorldManager, objects: []const T, shape: []const u64) !void {
            const zone = Tracy.ZoneInit("HierarchyPanel::Rebuild", @src());
            defer zone.Deinit();
            const keep_allocator = engine_context.ProgramKeep();
            //which nodes were open, from the tree about to go
            for (self.mRows.items) |row| {
                const content = row.Content orelse continue;
                if (content.GetComponent(LayoutComponent).?.mCollapsed) {
                    _ = self.mOpen.remove(row.Object.mID);
                } else {
                    try self.mOpen.put(keep_allocator, row.Object.mID, {});
                }
            }
            //the rows' menus go with them, all but the one they share
            if (self.mTree) |tree| try Widgets.Remove(engine_context, tree, &.{self.mRowMenu});
            self.mRows.clearRetainingCapacity();
            self.mBuiltShape.clearRetainingCapacity();
            try self.mBuiltShape.appendSlice(keep_allocator, shape);
            self.mBuiltWorld = world;

            const tree = try Widgets.Tree(engine_context, .{ .Entity = self.mArea });
            self.mTree = tree;
            //the content each depth's next node goes in: a node's children follow it straight away in the walk
            var parents: std.ArrayList(Entity) = .empty;
            try parents.append(engine_context.ProgramScratch(), tree);
            for (objects, shape, 0..) |object, packed_shape, i| {
                const depth: usize = @intCast(packed_shape & 0xFFFF_FFFF);
                parents.shrinkRetainingCapacity(depth + 1);
                const has_children = i + 1 < shape.len and (shape[i + 1] & 0xFFFF_FFFF) > depth;
                const stripe_scene = if (self.mMode == .World) StripeSceneOf(object, depth) else null;
                const node = try Widgets.TreeNode(engine_context, .{ .Entity = parents.items[depth] }, NameOf(object), .{
                    .Leaf = !has_children,
                    .Open = self.mOpen.contains(object.mID),
                    .Stripe = if (stripe_scene) |scene| SceneColor(scene) else null,
                });
                //what dragging the row carries, and the row menu, opened for it
                _ = try node.Header.AddComponent(engine_context, DragSourceComponent{});
                _ = try node.Header.AddComponent(engine_context, ObjectRefComponent{ .mObject = .Of(object) });
                //another row dropped on it goes under its object; in a template's tree, a template file dropped on it is
                //nested under its object
                _ = try node.Header.AddComponent(engine_context, switch (self.mMode) {
                    .World => DropTargetComponent.Objects(OBJECT_KIND),
                    .Roots => DropTargetComponent.Files(TMPL_EXTENSIONS),
                });
                try Widgets.ShareContextMenu(engine_context, node.Header, self.mRowMenu);
                const stripe: ?Stripe = if (stripe_scene) |scene| .{ .Bar = node.Stripe.?, .Scene = scene } else null;
                try self.mRows.append(keep_allocator, .{ .Header = node.Header, .Label = UIManager.LabelOf(node.Header).?, .Content = node.Content, .Arrow = node.Arrow, .Object = object, .Depth = @intCast(depth), .Stripe = stripe });
                if (node.Content) |content| try parents.append(engine_context.ProgramScratch(), content);
            }
            try self.mArea.MarkLayoutDirty(engine_context);
        }

        /// The selected object's row highlighted, and no row if it isn't one of this panel's
        fn ShowSelected(self: *Self, engine_context: *EngineContext, selected: ?SelectedObject) !void {
            const target: ?T = if (selected) |object| switch (T) {
                Entity => if (object == .entity) object.entity else null,
                Scene => if (object == .scene_layer) object.scene_layer else null,
                Player => if (object == .player) object.player else null,
                GameContext => if (object == .gamecontext) object.gamecontext else null,
                else => unreachable,
            } else null;
            for (self.mRows.items) |row| {
                const is_target = if (target) |object| object.mID == row.Object.mID else false;
                if (is_target) {
                    try WidgetActions.Select(engine_context, row.Header);
                } else {
                    try row.Header.SetTag(engine_context, SelectedTag, false);
                }
            }
        }

        fn ObjectOf(world: *WorldManager, id: T.Type) T {
            return switch (T) {
                Entity => world.GetEntity(id),
                Scene => world.GetScene(id),
                Player => world.GetPlayer(id),
                GameContext => world.GetGameContext(id),
                else => unreachable,
            };
        }

        /// The scene whose color the stripe a row starts with is, which clicking the stripe selects: every scene's row,
        /// and a top level entity's (what is under it is in the same scene). Nothing for players and game contexts,
        /// which aren't in a scene
        fn StripeSceneOf(object: T, depth: usize) ?Scene {
            return switch (T) {
                Scene => object,
                Entity => if (depth == 0) (object.GetComponent(EntitySceneComponent) orelse return null).mScene else null,
                else => null,
            };
        }

        /// A scene only gets a stack position through CreateScene, so one that came another way sorts to the bottom
        fn StackPosOf(world: *WorldManager, scene_id: Scene.Type) usize {
            const stack_pos = world.mSManager.GetComponent(StackPosComponent, scene_id) orelse return 0;
            return stack_pos.mPosition;
        }

        fn TypeName() []const u8 {
            return ObjectTypeName(T);
        }

        // "Delete Player": what the action does and what to, in the program's Scratch (the history copies it)
        fn StepName(engine_context: *EngineContext, verb: []const u8, what: []const u8) []const u8 {
            return std.fmt.allocPrint(engine_context.ProgramScratch(), "{s} {s}", .{ verb, what }) catch verb;
        }

        fn NameOf(object: T) []const u8 {
            return ObjectName(object);
        }

        fn ToSelected(object: T) SelectedObject {
            return switch (T) {
                Entity => .{ .entity = object },
                Scene => .{ .scene_layer = object },
                Player => .{ .player = object },
                GameContext => .{ .gamecontext = object },
                else => unreachable,
            };
        }
    };
}

fn ObjectTypeName(comptime T: type) []const u8 {
    return switch (T) {
        Entity => "Entity",
        Scene => "Scene",
        Player => "Player",
        GameContext => "Game Context",
        else => unreachable,
    };
}

/// Loads the object file at `rel_path` under `path_type`'s root `in` a world, or for an entity a scene, as it was saved, as
/// one undo step ("Open Scene Level1"). A file that can't be read is logged, and nothing of it is left behind
pub fn OpenFile(comptime T: type, engine_context: *EngineContext, in: if (T == Entity) Scene else *WorldManager, rel_path: []const u8, path_type: PathType) void {
    const Load = struct {
        fn Run(where: @TypeOf(in), context: *EngineContext, path: []const u8, root: PathType) !void {
            _ = if (T == Entity) try where.LoadEntity(context, path, root) else try where.Load(T, context, path, root);
        }
    };
    const name = std.fmt.allocPrint(engine_context.ProgramScratch(), "Open {s} {s}", .{ ObjectTypeName(T), std.fs.path.stem(rel_path) }) catch "Open " ++ comptime ObjectTypeName(T);
    Histories.Record(engine_context, in, name, Load.Run, .{ in, engine_context, rel_path, path_type }) catch |err| {
        std.log.err("{s} couldn't be opened: {s}", .{ rel_path, @errorName(err) });
    };
}

/// A new child of `object` (any of the four object types) holding an action port with no action picked yet, named
/// "Action": one more thing it can be told to do
pub fn NewAction(engine_context: *EngineContext, object: anytype) !@TypeOf(object) {
    return try NewPartChild(engine_context, object, ActionComponent{}, "Action");
}

/// A new child of `player` holding a control with no action or input yet, named "Control": one more binding
pub fn NewControl(engine_context: *EngineContext, player: Player) !Player {
    return try NewPartChild(engine_context, player, ControlComponent{}, "Control");
}

/// A child of `object` holding `component`, named `name`
fn NewPartChild(engine_context: *EngineContext, object: anytype, component: anytype, name: []const u8) !@TypeOf(object) {
    const T = @TypeOf(object);
    const child = try object.CreateChild(engine_context, .Entity, T.DefaultConfig);
    _ = try child.AddComponent(engine_context, component);
    try child.SetName(engine_context, name);
    return child;
}

/// An object's name as the panels show it
pub fn ObjectName(object: anytype) []const u8 {
    const name = (object.GetComponent(NameComponent) orelse return "Unnamed").mName.items;
    return name[0 .. std.mem.indexOfScalar(u8, name, 0) orelse name.len];
}

/// A scene's name with " *" after it if it has changes not saved yet. Only for one at the top, as in the tree: a child is in
/// its parent's file
pub fn SceneRowName(engine_context: *EngineContext, scene: Scene) []const u8 {
    return if (scene.GetParent() == null) MarkedName(engine_context, scene) else ObjectName(scene);
}

fn MarkedName(engine_context: *EngineContext, object: anytype) []const u8 {
    const name = ObjectName(object);
    if (!Histories.IsModified(engine_context, object)) return name;
    return std.fmt.allocPrint(engine_context.ProgramScratch(), "{s} *", .{name}) catch name;
}

/// A scene's color in the hierarchy panels and the scene stack: a hue picked from its UUID, so it stays the same each time the project is
/// opened, at a brightness that shows on any theme. Its id if it has no UUID
pub fn SceneColor(scene: Scene) MathTypes.Vec4(f32) {
    const key: u64 = if (scene.GetComponent(SceneUUIDComponent)) |uuid| uuid.ID else scene.mID;
    const hash = std.hash.Wyhash.hash(0, std.mem.asBytes(&key));
    //hue in sixths of the color wheel, 0 to 6
    const hue: f32 = @as(f32, @floatFromInt(hash % 360)) / 60;
    const value: f32 = 0.9;
    const chroma: f32 = value * 0.65;
    const mid = chroma * (1 - @abs(@mod(hue, 2) - 1));
    const rgb: [3]f32 = switch (@as(u32, @intFromFloat(hue))) {
        0 => .{ chroma, mid, 0 },
        1 => .{ mid, chroma, 0 },
        2 => .{ 0, chroma, mid },
        3 => .{ 0, mid, chroma },
        4 => .{ mid, 0, chroma },
        else => .{ chroma, 0, mid },
    };
    const low = value - chroma;
    return .{ .x = rgb[0] + low, .y = rgb[1] + low, .z = rgb[2] + low, .w = 1 };
}
