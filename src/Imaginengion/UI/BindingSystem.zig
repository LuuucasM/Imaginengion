//! Widgets tied to fields (FieldBindingComponent, made by Inspector.Builder): every frame each one shows its field's
//! value, unless it is being typed into or dragged, and an edit (its ValueChanged, or TextSubmitted for a text field)
//! is written into the field. An asset field is written by a file dropped on it instead (OnPointerEvent). After a write
//! the field's own OnChange runs, then what its component needs after an edit (dirty tags), and an inspector whose
//! field decides what else is shown is asked to be built again (TakeRebuild).
//! Showing a value never sends an event, so a widget never hears back what it was just given. Part of the UIManager.
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const EntityUIEvent = @import("../Events/UIEventData.zig").EntityEvent;
const EntityPointerEvent = @import("../Events/PointerEventData.zig").EntityEvent;
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const Quat = MathTypes.Quat;
const Vec3 = MathTypes.Vec3;
const UIManager = @import("UIManager.zig");
const WidgetActions = @import("WidgetActions.zig");
const Inspector = @import("Inspector.zig");
const Histories = @import("../Undo/Histories.zig");

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const AttribComponent = EntityComponents.AttribComponent;
const TextComponent = EntityComponents.TextComponent;
const SelectedTag = EntityComponents.SelectedTag;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const ObjectRefComponent = EntityComponents.ObjectRefComponent;
const FieldBindingComponent = @import("../ECSComponents/UIComponents.zig").FieldBindingComponent;
const InputCaptureComponent = @import("../ECSComponents/UIComponents.zig").InputCaptureComponent;
const ControlInput = @import("../Inputs/ControlInput.zig");

const BindingSystem = @This();

pub const empty: BindingSystem = .{};

/// The inspectors asked to be built again, by a field that decides what else they show
mRebuild: std.ArrayList(Entity) = .empty,

pub fn Deinit(self: *BindingSystem, keep_allocator: std.mem.Allocator) void {
    self.mRebuild.deinit(keep_allocator);
}

/// Forgets every inspector asked to be built again, for when the world they are in is cleared
pub fn Reset(self: *BindingSystem) void {
    self.mRebuild.clearRetainingCapacity();
}

/// Whether the inspector `root` was asked to be built again, which it no longer is once this has said so
pub fn TakeRebuild(self: *BindingSystem, root: Entity) bool {
    for (self.mRebuild.items, 0..) |asked, i| {
        if (asked.Eq(root)) {
            _ = self.mRebuild.swapRemove(i);
            return true;
        }
    }
    return false;
}

/// Once a frame, before the number fields show their values: every bound widget not being edited shows its field
pub const Update = struct {
    pub const Name = "BindingUpdate";

    pub fn Run(engine_context: *EngineContext, self: *BindingSystem) !void {
        const ui_manager: *UIManager = @fieldParentPtr("mBindingSystem", self);
        var widgets = try ui_manager.Elements(engine_context.Scratch(), FieldBindingComponent);
        while (widgets.Next()) |owned| {
            const widget = owned.Owner;
            const binding = owned.Element.GetComponent(FieldBindingComponent).?.*;
            //a Clear menu item only writes, and a Copy one only reads when clicked
            if (binding.mClear != null or binding.mCopies) continue;
            if (IsBeingEdited(widget)) continue;
            const field = FieldOf(binding) orelse continue;
            const value = Shown(binding, binding.mAccess.Read(field));
            if (binding.mFolds) {
                try WidgetActions.ShowLine(engine_context, widget, value.Text);
            } else {
                try Show(engine_context, widget, value);
            }
        }
    }
};

/// One of the frame's UI events: a bound widget's edit is written into its field
pub const OnUIEvent = struct {
    pub const Name = "BindingOnUIEvent";

    pub fn Run(engine_context: *EngineContext, self: *BindingSystem, event: EntityUIEvent) !void {
        //one event per entity in the chain: the bound widget's own
        const widget = switch (event.mEvent) {
            .ValueChanged => event.mEntity,
            .TextSubmitted => |e| if (event.mEntity.mID == e.mTarget.mID) event.mEntity else return,
            else => return,
        };
        const binding = (UIManager.GetUIComponent(widget, FieldBindingComponent) orelse return).*;
        const value = ValueOf(binding, widget) orelse return;
        try self.Write(engine_context, binding, value);
    }
};

/// One of the frame's pointer events: a file dropped on an asset field that takes its kind becomes the field's asset, a
/// hierarchy row dropped on a reference field that takes its kind becomes the field's object, a field's Clear
/// clicked writes what it clears to, and a readout's Copy clicked puts its text on the clipboard
pub const OnPointerEvent = struct {
    pub const Name = "BindingOnPointerEvent";

    pub fn Run(engine_context: *EngineContext, self: *BindingSystem, event: EntityPointerEvent) !void {
        const dropped = switch (event.mEvent) {
            .PointerDropped => |e| e,
            .PointerClicked => |e| {
                if (e.mButton != .BUTTON_LEFT) return;
                const binding = (UIManager.GetUIComponent(event.mEntity, FieldBindingComponent) orelse return).*;
                if (binding.mCopies) return try Copy(engine_context, binding);
                const cleared = binding.mClear orelse return;
                return try self.Write(engine_context, binding, cleared);
            },
            else => return,
        };
        const binding = (UIManager.GetUIComponent(event.mEntity, FieldBindingComponent) orelse return).*;
        if (!binding.mWritesDrops) return;
        if (dropped.mSource.GetComponent(ObjectRefComponent)) |object_ref| {
            return try self.Write(engine_context, binding, .{ .Ref = object_ref.mObject });
        }
        const file_ref = dropped.mSource.GetComponent(FileRefComponent) orelse return;
        const asset = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = file_ref.mRelPath.items, .path_type = file_ref.mPathType } });
        try self.Write(engine_context, binding, .{ .Asset = asset });
    }
};

/// Writes a value into a binding's field, then what has to happen after an edit, as one undo step ("Edit Transform
/// Player"). A number field being dragged writes every frame, and the frames of one drag merge into one step
fn Write(self: *BindingSystem, engine_context: *EngineContext, binding: FieldBindingComponent, value: Inspector.Value) !void {
    const name = StepName(engine_context, binding);
    const reshaped = try Histories.RecordDrag(engine_context, binding.mObject, name, WriteField, .{ engine_context, binding, value });
    if (binding.mRebuilds or reshaped) {
        const root = binding.mRoot;
        for (self.mRebuild.items) |asked| {
            if (asked.Eq(root)) return;
        }
        try self.mRebuild.append(root.mManager.Keep(), root);
    }
}

// the write itself, and what the field and its component need after it. True when that changed what the inspector shows
fn WriteField(engine_context: *EngineContext, binding: FieldBindingComponent, value: Inspector.Value) !bool {
    const component = binding.mResolve(binding.mObject) orelse return false;
    const field: *anyopaque = @ptrFromInt(@intFromPtr(component) + binding.mOffset);
    try binding.mAccess.Write(engine_context, binding.mKeepOf(binding.mObject), field, value);
    if (binding.mOnChange) |on_change| on_change(component);
    return try binding.mAfterEdit(engine_context, binding.mObject);
}

// "Edit Transform Player": the binding's step name, then the name of the object it edits, if it has one
fn StepName(engine_context: *EngineContext, binding: FieldBindingComponent) []const u8 {
    const object_name: []const u8 = switch (binding.mObject) {
        .Entity => |object| if (object.IsActive()) object.GetName() else "",
        .Scene => |object| if (object.IsActive()) object.GetName() else "",
        .Player => |object| if (object.IsActive()) object.GetName() else "",
        .GameContext => |object| if (object.IsActive()) object.GetName() else "",
        else => "",
    };
    if (object_name.len == 0) return binding.mStepName;
    return std.fmt.allocPrint(engine_context.Scratch(), "{s} {s}", .{ binding.mStepName, object_name }) catch binding.mStepName;
}

/// Puts a readout's text on the clipboard, as it is right now
fn Copy(engine_context: *EngineContext, binding: FieldBindingComponent) !void {
    const field = FieldOf(binding) orelse return;
    switch (binding.mAccess.Read(field)) {
        .Text => |text| try engine_context.mAppWindow.SetClipboardText(engine_context.Scratch(), text),
        else => {},
    }
}

/// Where a binding's field is right now, null once its object or component has gone
fn FieldOf(binding: FieldBindingComponent) ?*anyopaque {
    const component = binding.mResolve(binding.mObject) orelse return null;
    return @ptrFromInt(@intFromPtr(component) + binding.mOffset);
}

/// A field's value as its widget shows it: a converted number in its shown form
fn Shown(binding: FieldBindingComponent, value: Inspector.Value) Inspector.Value {
    const convert = binding.mConvert orelse return value;
    return switch (value) {
        .Number => |number| .{ .Number = convert.ToShown(number) },
        else => value,
    };
}

/// The value a widget holds, as its field keeps it: a converted number back in its kept form
fn ValueOf(binding: FieldBindingComponent, widget: Entity) ?Inspector.Value {
    const shown: Inspector.Value = switch (binding.mAccess.Read(FieldOf(binding) orelse return null)) {
        .Number => .{ .Number = (widget.GetComponent(AttribComponent) orelse return null).mData.AsFloat(f64) },
        .Bool => .{ .Bool = widget.HasComponent(SelectedTag) },
        .Choice => .{ .Choice = WidgetActions.ChosenIndex(widget) orelse return null },
        .Color => .{ .Color = WidgetActions.ColorOf(widget) },
        .Text => .{ .Text = (widget.GetComponent(TextComponent) orelse return null).mText.items },
        .Rotation => .{ .Rotation = Quat(f32).FromDegrees(DegreesOf(widget)) },
        .Input => .{ .Input = (UIManager.GetUIComponent(widget, InputCaptureComponent) orelse return null).mCaptured },
        //only ever written by a drop
        .Asset, .Ref => return null,
    };
    const convert = binding.mConvert orelse return shown;
    return switch (shown) {
        .Number => |number| .{ .Number = convert.FromShown(number) },
        else => shown,
    };
}

/// Puts a value on a widget without sending anything
fn Show(engine_context: *EngineContext, widget: Entity, value: Inspector.Value) !void {
    switch (value) {
        .Number => |number| {
            const attrib = widget.GetComponentMut(AttribComponent) orelse return;
            if (attrib.mData.AsFloat(f64) != number) attrib.mData.SetFromFloat(number);
        },
        .Bool => |checked| try widget.SetTag(engine_context, SelectedTag, checked),
        .Choice => |index| try WidgetActions.ShowChosen(engine_context, widget, index),
        .Color => |color| WidgetActions.ShowColor(widget, color),
        .Text => |text| try WidgetActions.SetText(engine_context, widget, text),
        .Rotation => |rotation| {
            //the numbers being edited stay as they are while they still make this rotation: only a rotation changed by
            //something else sets them again
            if (SameRotation(Quat(f32).FromDegrees(DegreesOf(widget)), rotation)) return;
            const degrees = rotation.ToDegrees();
            var numbers = widget.GetIterator(.Child);
            var axis: usize = 0;
            while (numbers.next()) |number| {
                const attrib = number.GetComponentMut(AttribComponent) orelse continue;
                const angle: f32 = switch (axis) {
                    0 => degrees.x,
                    1 => degrees.y,
                    else => degrees.z,
                };
                attrib.mData.SetFromFloat(angle);
                axis += 1;
            }
        },
        .Asset => |asset| {
            //a name on a label, or the asset itself on a thumbnail
            if (UIManager.LabelOf(widget)) |label| return try WidgetActions.SetText(engine_context, label, AssetName(asset));
            const surface = widget.GetComponentMut(SurfaceComponent) orelse return;
            if (surface.mTexture.mID == asset.mID) return;
            surface.mTexture.ReleaseAsset();
            surface.mTexture = asset;
            asset.RetainAsset();
        },
        .Input => |input| {
            var buffer: [ControlInput.SHOWN_LEN]u8 = undefined;
            try WidgetActions.SetText(engine_context, widget, input.ShownText(&buffer));
        },
        //never read from a field
        .Ref => {},
    }
}

/// What an asset field shows: the asset's file name without its extension, "None" for none
fn AssetName(asset: AssetHandle) []const u8 {
    if (asset.mID == AssetHandle.NullObject) return "None";
    return std.fs.path.stem(std.fs.path.basename(asset.GetFileMetaData().mRelPath.items));
}

/// A rotation row's X, Y and Z, its numbers in order
fn DegreesOf(row: Entity) Vec3(f32) {
    var degrees = [3]f32{ 0, 0, 0 };
    var numbers = row.GetIterator(.Child);
    var axis: usize = 0;
    while (numbers.next()) |number| {
        const attrib = number.GetComponent(AttribComponent) orelse continue;
        if (axis < 3) degrees[axis] = attrib.mData.AsFloat(f32);
        axis += 1;
    }
    return .{ .x = degrees[0], .y = degrees[1], .z = degrees[2] };
}

/// Whether two rotations turn things the same way, near enough: q and -q are the same rotation
fn SameRotation(a: Quat(f32), b: Quat(f32)) bool {
    const dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z;
    return @abs(dot) > 1 - 1e-5;
}

/// Whether a widget, or anything in it, is being typed into or dragged: then it is the player's, not the field's
pub fn IsBeingEdited(widget: Entity) bool {
    const ui_manager = UIManager.Of(widget);
    if (ui_manager.mFocusSystem.Focused()) |focused| {
        if (focused.IsInside(widget)) return true;
    }
    if (ui_manager.mNumberFieldSystem.mDragged) |dragged| {
        if (dragged.IsActive() and dragged.IsInside(widget)) return true;
    }
    if (ui_manager.mInputCaptureSystem.Waiting()) |waiting| {
        if (waiting.IsInside(widget)) return true;
    }
    return false;
}
