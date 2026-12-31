const std = @import("std");
const EngineContext = @import("IM").EngineContext;
const Entity = @import("IM").Entity;
const ScriptResult = @import("IM").ScriptResult;
const PointerEvent = @import("IM").PointerEvent;
const WidgetActions = @import("IM").WidgetActions;
const ResetNumber = @This();

/// The number field clicking resets
mField: Entity = .uninit,

/// Stock widget script: the box naming a number field, an X, Y, Z or W (see Widgets.NumberRow). Clicking it puts the
/// field back to the value it resets to (WidgetActions.ResetNumber)
/// Hands the click on (.Continue): the entity's own scripts and the ones it is inside still hear it
pub fn OnPointerEvent(self: *ResetNumber, engine_context: *EngineContext, owner: Entity, event: *const PointerEvent) ScriptResult {
    _ = owner;
    switch (event.*) {
        .PointerClicked => |click| {
            if (click.mButton == .BUTTON_LEFT) {
                WidgetActions.ResetNumber(engine_context, self.mField) catch |err| std.log.err("ResetNumber script: {s}", .{@errorName(err)});
            }
        },
        else => {},
    }
    return .Continue;
}
