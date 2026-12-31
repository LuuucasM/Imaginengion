//! Renaming an object in place (F2), in the editor's own UI: a text field where its row's name is, in the hierarchy
//! panels or the scene stack, with the keyboard in it. It starts empty, so typing replaces the name. Enter or a press
//! somewhere else keeps what was typed, as one undo step ("Rename Player"), Escape or nothing typed leaves the name as it
//! was, and then the row shows its name again. A row scrolled out of sight is scrolled into view. One at a time, for
//! whichever panel has the row
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const UIManager = @import("../UI/UIManager.zig");
const Widgets = @import("../UI/Widgets.zig");
const ScrollSystem = @import("../UI/ScrollSystem.zig");
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;
const Histories = @import("../Undo/Histories.zig");
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const TextComponent = EntityComponents.TextComponent;
const NameComponent = EntityComponents.NameComponent;

const RowRename = @This();

/// An object's row: the header everything in it is in, and the part of it showing the name
pub const Row = struct {
    Header: Entity,
    Label: Entity,
};

const Editing = struct {
    Object: SelectedObject,
    Row: Row,
    Field: Entity,
    /// the field's text, which has the keyboard
    Text: Entity,
    /// the row still has to be scrolled into view, once it has been laid out with the field in it
    Reveal: bool = true,
    /// the keyboard has left the field
    Ended: bool = false,
};

/// The rename going on, null for none
mEditing: ?Editing = null,

/// Puts the field in `row`, `object`'s, in place of its name, and gives it the keyboard. Nothing for an object that has
/// no name to change
pub fn Start(self: *RowRename, engine_context: *EngineContext, object: SelectedObject, row: Row) !void {
    const zone = Tracy.ZoneInit("RowRename::Start", @src());
    defer zone.Deinit();
    try self.Close(engine_context);
    const has_name = object.IsActive() and switch (object) {
        inline else => |typed| typed.HasComponent(NameComponent),
    };
    if (!has_name) return;

    const field = try Widgets.TextField(engine_context, .{ .Entity = row.Header }, "");
    //the row's own padding is enough above and below, so the row stays as tall as it was
    const padding = &field.GetComponentMut(LayoutComponent).?.mPadding;
    padding.Top = 0;
    padding.Bottom = 0;
    var parts = row.Header.GetIterator(.Child);
    while (parts.next()) |part| {
        if (part.Eq(row.Label)) break;
    }
    if (parts.next()) |after| {
        if (!after.Eq(field)) try field.MoveBefore(engine_context, after);
    }
    try ShowName(engine_context, row, false);

    const text = UIManager.LabelOf(field).?;
    self.mEditing = .{ .Object = object, .Row = row, .Field = field, .Text = text };
    _ = try UIManager.Of(text).mFocusSystem.Focus(engine_context, text);
}

/// Once a frame, before layout and after the panels with the rows: the row scrolled into view, and its name back once
/// the edit has ended
pub fn Update(self: *RowRename, engine_context: *EngineContext) !void {
    const editing = if (self.mEditing) |*editing| editing else return;
    //its row went, with the field in it: the panel was built again
    if (editing.Ended or !editing.Field.IsActive()) return try self.Close(engine_context);
    if (!editing.Reveal) return;
    editing.Reveal = false;
    try ScrollSystem.Reveal(engine_context, editing.Row.Header);
}

/// One of the frame's UI events: the field's text kept becomes the object's name
pub fn OnUIEvent(self: *RowRename, engine_context: *EngineContext, event: EntityUIEvent) !void {
    const editing = if (self.mEditing) |*editing| editing else return;
    //one event per entity in the chain: the text's own
    if (!event.mEntity.Eq(editing.Text)) return;
    switch (event.mEvent) {
        .TextSubmitted => if (editing.Text.IsActive()) try Rename(engine_context, editing.Object, editing.Text.GetComponent(TextComponent).?.mText.items),
        .FocusLost => editing.Ended = true,
        else => {},
    }
}

fn Rename(engine_context: *EngineContext, object: SelectedObject, typed: []const u8) !void {
    const name = std.mem.trim(u8, typed, " ");
    if (name.len == 0 or !object.IsActive() or std.mem.eql(u8, name, object.Name())) return;
    const step = Histories.StepName(engine_context, "Rename", object);
    switch (object) {
        inline else => |target| try Histories.Record(engine_context, target, step, @TypeOf(target).SetName, .{ target, engine_context, name }),
    }
}

fn Close(self: *RowRename, engine_context: *EngineContext) !void {
    const editing = self.mEditing orelse return;
    self.mEditing = null;
    try Widgets.Remove(engine_context, editing.Field, &.{});
    if (editing.Row.Label.IsActive()) try ShowName(engine_context, editing.Row, true);
}

fn ShowName(engine_context: *EngineContext, row: Row, shown: bool) !void {
    row.Label.GetComponentMut(LayoutComponent).?.mCollapsed = !shown;
    try row.Label.MarkLayoutDirty(engine_context);
}
