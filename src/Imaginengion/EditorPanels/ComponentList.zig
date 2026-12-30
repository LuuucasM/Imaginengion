//! An object's components as the editor's own UI shows them, for a panel to put in itself: a folding header for each
//! component the object has, in the list's order, with the rows its UIRender asks for under it (a component without a
//! UIRender has an empty header, so it can still be seen and deleted). Right clicking a header offers to delete that
//! component, and right clicking the panel (the menu target the panel hands in) offers to add one the object doesn't
//! have, in a submenu for each group of them (Group) when there are more than ADD_MENU_ROWS. An entity's UI components
//! (UIComponents.zig) are shown among its own, though they are kept on its UI element, which the entity gets with the first
//! of them and loses with the last (IsUI). The menus' clicks come in through the editor's pointer events (ActionOf), and Run does what was picked.
//! Built once for an object: the panel builds it again when the object or which components it has change, or when a
//! field asks for it (BindingSystem.TakeRebuild with Root). Every header starts folded for an object just picked, and
//! one that was opened stays open while the list is built again for the same object, so adding a component (which
//! starts folded too) or editing a field doesn't fold or open anything.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const UIElement = @import("../ECSObjects/UIElement.zig");
const UIManager = @import("../UI/UIManager.zig");
const Widgets = @import("../UI/Widgets.zig");
const Inspector = @import("../UI/Inspector.zig");
const Histories = @import("../Undo/Histories.zig");

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const ShapeGeometry = @import("../Renderer/ShapeGeometry.zig");
const MaskComponent = EntityComponents.MaskComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const AttribComponent = EntityComponents.AttribComponent;
const GameLayerTag = EntityComponents.GameLayerTag;
const UIElementComponent = EntityComponents.UIElementComponent;
const UIComponents = @import("../ECSComponents/UIComponents.zig");

/// How many components the Add menu lists as they are: with more to add they go in a submenu for each group. A group with
/// more than this scrolls
pub const ADD_MENU_ROWS: usize = 10;

/// What a component is for: which of the Add menu's submenus it is in, in this order
pub const Group = enum {
    Core,
    Visual,
    Physics,
    Gameplay,
    UI,

    fn Members(comptime self: Group) []const type {
        return switch (self) {
            .Core => &.{
                EntityComponents.NameComponent,
                EntityComponents.UUIDComponent,
                EntityComponents.TransformComponent,
                EntityComponents.ViewComponent,
                EntityComponents.AudioComponent,
                EntityComponents.ScreenComponent,
                EntityComponents.MainObjectComponent,
                EntityComponents.TmplRefComponent,
                SceneComponents.SceneComponent,
                SceneComponents.SpawnPossComponent,
                PlayerComponents.PossessComponent,
                PlayerComponents.OverlayComponent,
                PlayerComponents.SpeakerComponent,
            },
            .Visual => &.{
                ShapeComponent,
                SurfaceComponent,
                EntityComponents.TextComponent,
                EntityComponents.SpriteAnimComponent,
                EntityComponents.LightComponent,
                MaskComponent,
                EntityComponents.MergeComponent,
                EntityComponents.CombineOpComponent,
                EntityComponents.AreaVisComponent,
                EntityComponents.ShouldRenderTag,
            },
            .Physics => &.{
                EntityComponents.ColliderComponent,
                EntityComponents.RigidBodyComponent,
                EntityComponents.ConstantForceComponent,
                SceneComponents.PhysicsComponent,
            },
            .Gameplay => &.{
                AttribComponent,
                EntityComponents.EnumComponent,
                EntityComponents.DataComponent,
                EntityComponents.TimerComponent,
                EntityComponents.ActionComponent,
                EntityComponents.AISlotComponent,
                PlayerComponents.ControlComponent,
            },
            .UI => &([_]type{ LayoutComponent, EntityComponents.DisabledTag } ++ UIComponents.SerializeList),
        };
    }

    /// The group `component_type` is in. Every component a panel shows has to be in one
    pub fn Of(comptime component_type: type) Group {
        for (std.enums.values(Group)) |group| {
            for (group.Members()) |member| {
                if (member == component_type) return group;
            }
        }
        @compileError(@typeName(component_type) ++ " is in no group of the Add menu: put it in one of Group.Members");
    }
};

/// The list for objects of type ObjectType, showing the components in `components`
pub fn ComponentList(comptime ObjectType: type, comptime components: []const type) type {
    return struct {
        const Self = @This();

        /// Which of the components an object has
        pub const Present = std.StaticBitSet(components.len);

        /// What a menu item does: add or delete the component at that place in the list
        pub const Action = union(enum) {
            Add: usize,
            Delete: usize,
        };

        const ItemAction = struct {
            Item: Entity,
            Action: Action,
        };

        mObject: ObjectType = undefined,
        /// The column of headers, null while nothing is built. What a field that asks to be built again names
        mRoot: ?Entity = null,
        /// The right-click menus it made, each a popup at the top of its scene: its headers', and the Add menu
        mMenus: std.ArrayList(Entity) = .empty,
        mAddMenu: ?Entity = null,
        /// What each of the menus' items does
        mItems: std.ArrayList(ItemAction) = .empty,
        /// The content under each component's header, null for a component the object hasn't got
        mSections: [components.len]?Entity = @splat(null),
        /// Which headers are open, kept from one build to the next for the same object
        mOpen: Present = .empty,

        pub fn Deinit(self: *Self, keep_allocator: std.mem.Allocator) void {
            self.mMenus.deinit(keep_allocator);
            self.mItems.deinit(keep_allocator);
        }

        pub fn PresentOf(object: ObjectType) Present {
            @setEvalBranchQuota(20_000);
            var present: Present = .empty;
            inline for (components, 0..) |component_type, i| {
                if (Has(object, component_type)) present.set(i);
            }
            return present;
        }

        /// Builds the list for `object` in `parent`, in place of the one there was. Right clicking `menu_target`
        /// opens the menu to add a component. `extras` adds rows of its own under each component's, for what needs the
        /// object and not only the component (see Inspector.RenderComponent), or is null
        pub fn Build(self: *Self, engine_context: *EngineContext, parent: Entity, menu_target: Entity, object: ObjectType, extras: anytype) !void {
            //the loops over the components, each looked for among the UI ones
            @setEvalBranchQuota(20_000);
            const zone = Tracy.ZoneInit("ComponentList::Build", @src());
            defer zone.Deinit();
            const same_object = self.mRoot != null and self.mObject.mID == object.mID and self.mObject.mManager == object.mManager;
            self.mOpen = if (same_object) self.OpenSections() else .empty;
            try self.Clear(engine_context);
            const keep_allocator = engine_context.ProgramKeep();
            self.mObject = object;

            const root = try Widgets.Column(engine_context, .{ .Entity = parent });
            self.mRoot = root;
            inline for (components, 0..) |component_type, i| {
                if (Has(object, component_type)) {
                    const section = try Widgets.CollapsingHeader(engine_context, .{ .Entity = root }, component_type.Name, self.mOpen.isSet(i));
                    self.mSections[i] = section.Content;
                    if (comptime @hasDecl(component_type, "UIRender") or @TypeOf(extras) != @TypeOf(null)) {
                        try Inspector.RenderComponent(engine_context, section.Content.?, root, HolderOf(object, component_type).?, component_type, extras);
                    }
                    if (comptime IsRemovable(component_type)) {
                        const menu = try Widgets.ContextMenu(engine_context, section.Header);
                        try self.mMenus.append(keep_allocator, menu);
                        try self.AddItem(engine_context, menu, "Delete Component", .{ .Delete = i });
                    }
                }
            }

            //what can be added: only made when there is something, so a right click with nothing to add opens nothing
            var addable: usize = 0;
            var in_group = std.EnumArray(Group, usize).initFill(0);
            inline for (components) |component_type| {
                if (comptime IsAddable(component_type)) {
                    if (!Has(object, component_type)) {
                        addable += 1;
                        in_group.getPtr(comptime Group.Of(component_type)).* += 1;
                    }
                }
            }
            if (addable == 0) return;
            const add_menu = try Widgets.ContextMenu(engine_context, menu_target);
            self.mAddMenu = add_menu;
            var menus = std.EnumArray(Group, Entity).initFill(add_menu);
            if (addable > ADD_MENU_ROWS) {
                for (std.enums.values(Group)) |group| {
                    if (in_group.get(group) > 0) menus.set(group, try Widgets.Submenu(engine_context, add_menu, @tagName(group)));
                }
            }
            inline for (components, 0..) |component_type, i| {
                if (comptime IsAddable(component_type)) {
                    const menu = menus.get(comptime Group.Of(component_type));
                    if (!Has(object, component_type)) try self.AddItem(engine_context, menu, component_type.Name, .{ .Add = i });
                }
            }
            //a long group scrolls rather than running off the screen
            for (std.enums.values(Group)) |group| {
                if (in_group.get(group) > ADD_MENU_ROWS) try Widgets.ScrollingMenu(engine_context, menus.get(group), ADD_MENU_ROWS);
            }
        }

        /// Takes the list and its menus away: hidden now, deleted at the end of the frame. The headers' menus and the
        /// rows' popups (dropdowns, Clear menus) go with the list, the Add menu is on the menu target and goes by itself
        pub fn Clear(self: *Self, engine_context: *EngineContext) !void {
            if (self.mRoot) |root| try Widgets.Remove(engine_context, root, &.{});
            if (self.mAddMenu) |add_menu| try Widgets.Remove(engine_context, add_menu, &.{});
            self.mAddMenu = null;
            self.mRoot = null;
            self.mMenus.clearRetainingCapacity();
            self.mItems.clearRetainingCapacity();
            self.mSections = @splat(null);
        }

        /// Which of the built headers are open right now
        fn OpenSections(self: *const Self) Present {
            var open: Present = .empty;
            for (self.mSections, 0..) |maybe_content, i| {
                const content = maybe_content orelse continue;
                if (!content.IsActive()) continue;
                const item = content.GetComponent(LayoutComponent) orelse continue;
                if (!item.mCollapsed) open.set(i);
            }
            return open;
        }

        /// What clicking `item` does, null if it isn't one of the list's menu items
        pub fn ActionOf(self: *const Self, item: Entity) ?Action {
            for (self.mItems.items) |entry| {
                if (entry.Item.mID == item.mID and entry.Item.mManager == item.mManager) return entry.Action;
            }
            return null;
        }

        /// Does what a menu item asked for, to the object the list was built for, as one undo step ("Add Transform")
        pub fn Run(self: *const Self, engine_context: *EngineContext, action: Action) !void {
            @setEvalBranchQuota(20_000);
            inline for (components, 0..) |component_type, i| {
                switch (action) {
                    .Add => |index| if (index == i) {
                        const name = "Add " ++ comptime Inspector.ShortNameOf(component_type);
                        try Histories.Record(engine_context, self.mObject, name, Change(component_type).Add, .{ engine_context, self.mObject });
                    },
                    .Delete => |index| if (index == i) {
                        const name = "Remove " ++ comptime Inspector.ShortNameOf(component_type);
                        try Histories.Record(engine_context, self.mObject, name, Change(component_type).Remove, .{ engine_context, self.mObject });
                    },
                }
            }
        }

        // adding and taking off one type, as functions with no comptime parameter for Histories.Record
        fn Change(comptime component_type: type) type {
            return struct {
                fn Add(engine_context: *EngineContext, object: ObjectType) !void {
                    if (comptime !IsUI(ObjectType, component_type)) return try AddFromPanel(component_type, engine_context, object);
                    if (UIManager.ElementOf(object) == null) _ = try object.AddComponent(engine_context, UIElementComponent{});
                    try AddFromPanel(component_type, engine_context, UIManager.ElementOf(object).?);
                }

                fn Remove(engine_context: *EngineContext, object: ObjectType) !void {
                    const holder = HolderOf(object, component_type) orelse return;
                    if (comptime IsUI(ObjectType, component_type)) {
                        //the element goes with the last of them, and what is on it with the element
                        if (IsOnlyUI(holder, component_type)) return try object.RemoveComponent(engine_context, UIElementComponent);
                    }
                    try holder.RemoveComponent(engine_context, component_type);
                }
            };
        }

        fn AddItem(self: *Self, engine_context: *EngineContext, menu: Entity, text: []const u8, action: Action) !void {
            const item = try Widgets.MenuItem(engine_context, menu, text, .{});
            try self.mItems.append(engine_context.ProgramKeep(), .{ .Item = item, .Action = action });
        }
    };
}

/// Whether `component_type` is one of an entity's that is kept on its UI element rather than on itself
fn IsUI(comptime ObjectType: type, comptime component_type: type) bool {
    if (ObjectType != Entity) return false;
    for (UIComponents.SerializeList) |ui_component| {
        if (ui_component == component_type) return true;
    }
    return false;
}

/// What has the object's components of type `component_type`: its UI element for a UI component, null if it has none, and
/// otherwise the object itself
fn HolderOf(object: anytype, comptime component_type: type) if (IsUI(@TypeOf(object), component_type)) ?UIElement else ?@TypeOf(object) {
    return if (comptime IsUI(@TypeOf(object), component_type)) UIManager.ElementOf(object) else object;
}

fn Has(object: anytype, comptime component_type: type) bool {
    const holder = HolderOf(object, component_type) orelse return false;
    return holder.HasComponent(component_type);
}

/// Whether an element has none of the UI components a panel shows but `component_type`
fn IsOnlyUI(element: UIElement, comptime component_type: type) bool {
    inline for (UIComponents.SerializeList) |ui_component| {
        if (ui_component != component_type and element.HasComponent(ui_component)) return false;
    }
    return true;
}

/// A component the object can't work without declares `Removable = false`, and is offered no delete
fn IsRemovable(comptime component_type: type) bool {
    return !@hasDecl(component_type, "Removable") or component_type.Removable;
}

/// A component that only makes sense set up by the engine declares `Addable = false`, and is shown but never offered
fn IsAddable(comptime component_type: type) bool {
    return !@hasDecl(component_type, "Addable") or component_type.Addable;
}

/// Adds a component the way picking it from a panel's menu does: at its defaults, except that adding layout to
/// something with a quad keeps the quad the size it is: it starts at the quad's size, fixed. Fitting would shrink the quad to nothing, since layout only ever sizes
/// a quad (it's the element's background), and never fits to one. A shape or text comes with a surface if the entity
/// has none, so it shows up. Code, files and templates add exactly what they're given instead: a saved Fit is a real
/// choice, and can't be told apart from a default one
pub fn AddFromPanel(comptime component_type: type, engine_context: *EngineContext, object: anytype) !void {
    if (comptime @TypeOf(object) == Entity and component_type == LayoutComponent) {
        if (ShapeGeometry.QuadOf(object)) |quad| {
            _ = try object.AddComponent(engine_context, LayoutComponent{ .mWidth = .{ .Fixed = quad.Size.x }, .mHeight = .{ .Fixed = quad.Size.y } });
            return;
        }
    }
    if (comptime @TypeOf(object) == Entity and component_type == SurfaceComponent) {
        _ = try object.AddComponent(engine_context, PanelSurface(object));
        return;
    }
    _ = try object.AddComponent(engine_context, component_type{});
    if (comptime @TypeOf(object) == Entity and (component_type == EntityComponents.ShapeComponent or component_type == EntityComponents.TextComponent)) {
        if (!object.HasComponent(SurfaceComponent)) _ = try object.AddComponent(engine_context, PanelSurface(object));
    }
    //what a UI component needs of its entity, given the way picking it from the entity's menu would give it: a popup
    //opens and closes through the entity's layout item, a scroll cuts off what runs past with the entity's mask (and a
    //shape for it to mask with, which layout sizes, if it has none), and a
    //number field shows the entity's attribute, a float to start with
    if (comptime @TypeOf(object) == UIElement) {
        const owner = object.GetOwner();
        if (owner.IsActive()) {
            if (comptime component_type == UIComponents.PopupComponent) {
                if (!owner.HasComponent(LayoutComponent)) try AddFromPanel(LayoutComponent, engine_context, owner);
            }
            if (comptime component_type == UIComponents.ScrollComponent) {
                if (!owner.HasComponent(MaskComponent)) _ = try owner.AddComponent(engine_context, MaskComponent{});
                if (!owner.HasComponent(ShapeComponent)) _ = try owner.AddComponent(engine_context, ShapeComponent{});
            }
            if (comptime component_type == UIComponents.NumberFieldComponent) {
                if (!owner.HasComponent(AttribComponent)) _ = try owner.AddComponent(engine_context, AttribComponent{ .mData = .{ .float32 = 0 } });
            }
        }
    }
}

/// The surface picking one from a panel gives `entity`: lit all the way in a game scene, so a light put in it lights
/// what is there with nothing set up, and unlit in an overlay, where UI keeps its own colors
fn PanelSurface(entity: Entity) SurfaceComponent {
    return .{ .mLitAmount = if (entity.HasComponent(GameLayerTag)) 1 else 0 };
}
