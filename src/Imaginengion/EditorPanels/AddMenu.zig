//! The Add menu, in the editor's own UI: what can be made for the selected object, opened where the mouse is by its
//! shortcut (Shift+A, EditorShortcuts). Which items it shows depends on what is selected:
//!   - an entity: New Child, New Action
//!   - a scene: New Entity (greyed out for one that isn't in the scene stack), New Action
//!   - a player: New Action, New Control
//!   - a game context: New Action
//!   - nothing: New Entity, in the scene last worked in, greyed out while there is none
//! While it is open each item's letter (shown at its right) picks it, as a click does. What an item makes is the
//! editor's (EditorProgram), the same as the hierarchy rows' menus make, and it is selected
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const PopupSystem = @import("../UI/PopupSystem.zig");
const UIManager = @import("../UI/UIManager.zig");
const ScanCodes = @import("../Inputs/InputEnums.zig").ScanCodes;
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;
const LayoutComponent = @import("../ECSComponents/EComponents.zig").LayoutComponent;

const AddMenu = @This();

pub const Item = enum {
    NewChild,
    NewEntity,
    NewAction,
    NewControl,

    fn Text(self: Item) []const u8 {
        return switch (self) {
            .NewChild => "New Child",
            .NewEntity => "New Entity",
            .NewAction => "New Action",
            .NewControl => "New Control",
        };
    }

    /// The letter that picks it while the menu is open
    pub fn Key(self: Item) ScanCodes {
        return switch (self) {
            .NewChild => .C,
            .NewEntity => .N,
            .NewAction => .A,
            .NewControl => .O,
        };
    }
};

mMenu: Entity = .uninit,
mItems: std.EnumArray(Item, Entity) = .initFill(.uninit),
/// Which items it showed, not greyed out, when it was last opened
mUsable: std.EnumArray(Item, bool) = .initFill(false),

/// Builds it, closed, at the top of `near`'s scene
pub fn Build(engine_context: *EngineContext, near: Entity) !AddMenu {
    const zone = Tracy.ZoneInit("AddMenu::Build", @src());
    defer zone.Deinit();
    var self = AddMenu{ .mMenu = try Widgets.NewContextMenu(engine_context, near) };
    inline for (comptime std.enums.values(Item)) |item| {
        self.mItems.set(item, try Widgets.MenuItem(engine_context, self.mMenu, item.Text(), .{ .Shortcut = @tagName(comptime item.Key()) }));
    }
    return self;
}

/// Opens it where the mouse is, showing the items `selected` can have made for it. `working_scene` is where New Entity
/// goes with nothing selected
pub fn Open(self: *AddMenu, engine_context: *EngineContext, selected: ?SelectedObject, working_scene: ?Scene) !void {
    const zone = Tracy.ZoneInit("AddMenu::Open", @src());
    defer zone.Deinit();
    const object = if (selected) |object| (if (object.IsActive()) object else null) else null;
    for (std.enums.values(Item)) |item| {
        const shown = if (object) |o| switch (item) {
            .NewChild => o == .entity,
            .NewEntity => o == .scene_layer,
            .NewAction => true,
            .NewControl => o == .player,
        } else item == .NewEntity;
        const usable = shown and (item != .NewEntity or CanHaveEntities(if (object) |o| o.scene_layer else working_scene));
        const entity = self.mItems.get(item);
        const layout_item = entity.GetComponentMut(LayoutComponent).?;
        if (layout_item.mCollapsed == shown) {
            layout_item.mCollapsed = !shown;
            try entity.MarkLayoutDirty(engine_context);
        }
        try WidgetActions.SetDisabled(engine_context, entity, shown and !usable);
        self.mUsable.set(item, usable);
    }
    const popups = &UIManager.Of(self.mMenu).mPopupSystem;
    const point = PopupSystem.PointerPoint(self.mMenu, self.mMenu.mManager.mPointerSystem.mInput) orelse return;
    try popups.Open(engine_context, self.mMenu, .{ .Point = point });
}

fn CanHaveEntities(scene: ?Scene) bool {
    const in = scene orelse return false;
    return in.IsActive() and in.IsInStack();
}

pub fn IsOpen(self: AddMenu) bool {
    return UIManager.Of(self.mMenu).mPopupSystem.IsOpen(self.mMenu);
}

/// The item clicked, null if `entity` isn't one of its items
pub fn ActionOf(self: *const AddMenu, entity: Entity) ?Item {
    for (std.enums.values(Item)) |item| {
        if (self.mItems.get(item).Eq(entity)) return item;
    }
    return null;
}

/// The item `key` picks while it is open, null if none: only one it showed, not greyed out
pub fn KeyItem(self: *const AddMenu, key: ScanCodes) ?Item {
    for (std.enums.values(Item)) |item| {
        if (item.Key() == key and self.mUsable.get(item)) return item;
    }
    return null;
}
