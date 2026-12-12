const std = @import("std");
const EngineContext = @import("IM").EngineContext;
const Entity = @import("IM").Entity;
const ScriptResult = @import("IM").ScriptResult;
const PointerEvent = @import("IM").PointerEvent;
const WidgetActions = @import("IM").WidgetActions;
const WindowResize = @This();

/// The window dragging the grip resizes
mWindow: Entity = .uninit,

/// Stock widget script: a floating window's resize grip in its bottom right corner (see Widgets.FloatingWindow).
/// Dragging it (left button) resizes the window (WidgetActions.ResizeWindow)
/// Keeps its drag (.Handled), so the window it is in doesn't also take it as a drag of its own
pub fn OnPointerEvent(self: *WindowResize, engine_context: *EngineContext, owner: Entity, event: *const PointerEvent) ScriptResult {
    _ = owner;
    switch (event.*) {
        .PointerDrag => |drag| {
            if (drag.mButton == .BUTTON_LEFT) {
                WidgetActions.ResizeWindow(engine_context, self.mWindow, drag.mDelta) catch |err| std.log.err("WindowResize script: {s}", .{@errorName(err)});
                return .Handled;
            }
        },
        else => {},
    }
    return .Continue;
}
