const std = @import("std");
const EngineContext = @import("IM").EngineContext;
const Entity = @import("IM").Entity;
const ScriptResult = @import("IM").ScriptResult;
const PointerEvent = @import("IM").PointerEvent;
const WidgetActions = @import("IM").WidgetActions;
const Toggle = @This();

/// What clicking checks or unchecks: a checkbox's box, for the row it is in with its label. uninit for the entity itself
mBox: Entity = .uninit,
/// The check mark shown only while it is checked (Widgets.AddCheckMark). None needed: a theme can color the
/// box by its state instead
mMark: Entity = .uninit,

/// Stock widget script: clicking the entity, or anything in it, checks or unchecks its box (see WidgetActions.Toggle).
/// Checked is SelectedTag on the box, and each click sends it and everything it is inside a ValueChanged
/// Hands the click on (.Continue): the entity's own scripts and the ones it is inside still hear it
pub fn OnPointerEvent(self: *Toggle, engine_context: *EngineContext, owner: Entity, event: *const PointerEvent) ScriptResult {
    switch (event.*) {
        .PointerClicked => |click| {
            if (click.mButton == .BUTTON_LEFT) {
                const box = if (self.mBox.IsActive()) self.mBox else owner;
                WidgetActions.Toggle(engine_context, box, self.mMark) catch |err| std.log.err("Toggle script: {s}", .{@errorName(err)});
            }
        },
        else => {},
    }
    return .Continue;
}
