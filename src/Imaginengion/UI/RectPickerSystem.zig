//! Rectangle pickers: images whose UI element has a RectPickerComponent (Widgets.RectPicker). Part of the UIManager.
//!   - the left button going down on one is where a drag picks from
//!   - each move of that drag picks every whole pixel from there to where the pointer is, which is the picker's mPicked,
//!     and the picker and everything it is inside get a ValueChanged: on the drag's first move whatever it picks, as
//!     what the picks went to may have changed since the last drag, then only when it picks a different rectangle
//! The math is UI/RectPicker.zig's
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const EntityPointerEvent = @import("../Events/PointerEventData.zig").EntityEvent;
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const UIManager = @import("UIManager.zig");
const RectPicker = @import("RectPicker.zig");
const RectPickerComponent = @import("../ECSComponents/UIComponents.zig").RectPickerComponent;
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;

const RectPickerSystem = @This();

pub const empty: RectPickerSystem = .{};

/// The picker the left button went down on, while it is held
mDragged: ?Entity = null,
/// Where it went down, in the picker's own space
mDragStart: Vec2(f32) = .{ .x = 0, .y = 0 },
/// Whether this drag has sent its first ValueChanged
mSent: bool = false,

/// A frame's pointer events: a left drag on a picker picks
pub const OnPointerEvent = struct {
    pub const Name = "RectPickerOnPointerEvent";

    pub fn Run(engine_context: *EngineContext, self: *RectPickerSystem, event: EntityPointerEvent) !void {
        const entity = event.mEntity;
        switch (event.mEvent) {
            .PointerPressed => |pressed| if (pressed.mButton == .BUTTON_LEFT and UIManager.HasUIComponent(entity, RectPickerComponent)) {
                const start = PointerSystem.LocalPoint(entity, pressed.mPosition, engine_context.mPointerSystem.mInput.View) orelse return;
                self.mDragged = entity;
                self.mDragStart = start;
                self.mSent = false;
            },
            .PointerDrag => |drag| if (drag.mButton == .BUTTON_LEFT) {
                const dragged = self.mDragged orelse return;
                if (!dragged.Eq(entity)) return;
                const picker = UIManager.GetUIComponentMut(entity, RectPickerComponent) orelse return;
                const moved = PointerSystem.LocalVector(entity, drag.mTotal) orelse return;
                const picked = RectPicker.DragRect(
                    RectPicker.PixelAt(self.mDragStart, picker.mImageSize, picker.mTextureSize),
                    RectPicker.PixelAt(self.mDragStart.AddVec(moved), picker.mImageSize, picker.mTextureSize),
                    picker.mTextureSize,
                );
                if (self.mSent and std.meta.eql(picked, picker.mPicked)) return;
                self.mSent = true;
                picker.mPicked = picked;
                try engine_context.mUIManager.SendToChain(engine_context, entity, .ValueChanged);
            },
            .PointerReleased => |released| if (released.mButton == .BUTTON_LEFT) {
                self.mDragged = null;
            },
            else => {},
        }
    }
};
