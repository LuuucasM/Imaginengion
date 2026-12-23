const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Inspector = @import("../../UI/Inspector.zig");

const FieldBindingComponent = @This();

pub const Editable: bool = false;
pub const Name: []const u8 = "FieldBindingComponent";

/// On a widget's UI element: the field of an object's component the widget shows and edits (made by Inspector.Builder).
/// The binding system (UI/BindingSystem.zig) puts the field's value on the widget every frame it isn't being edited,
/// and writes the widget's value into the field when it is. The field is found again each time from the object, the
/// component and where the field is inside it, since components move in memory. Never saved: the inspector that made it
/// is built again from the object
/// The object the component is on
mObject: Inspector.ObjectRef,
/// Finds the object's component again, null once either has gone
mResolve: *const fn (Inspector.ObjectRef) ?*anyopaque,
/// The Keep of the component's array, for what a written field owns (Inspector.KeepOfFor)
mKeepOf: *const fn (Inspector.ObjectRef) std.mem.Allocator,
/// Where the field is inside the component, in bytes
mOffset: usize,
/// How the field's type is read and written
mAccess: *const Inspector.Access,
/// What has to happen after the component is edited (dirty tags and the like). True when that changed what the
/// inspector shows, so it is built again
mAfterEdit: *const fn (*EngineContext, Inspector.ObjectRef) anyerror!bool,
/// What an edit of the field is called in the undo history ("Edit Transform"), with the object's name after it
mStepName: []const u8 = "Edit",
/// The field's own, after it is edited
mOnChange: ?Inspector.OnChange = null,
/// How a number is shown, if not as it is kept
mConvert: ?Inspector.Conversion = null,
/// The inspector the field is in, built again when an edit changes what it shows
mRoot: Entity,
/// Whether every edit of this field changes what is shown (e.g. a dropdown picking which fields come after it)
mRebuilds: bool = false,
/// For an asset or reference field: a file or object dropped on its widget (what its DropTargetComponent takes) is
/// written into the field
mWritesDrops: bool = false,
/// For a field's Clear menu item: the value clicking it writes. Such a binding is never shown, it only writes
mClear: ?Inspector.Value = null,
/// For a readout's Copy menu item: clicking it puts the field's text on the clipboard. Such a binding is never shown
mCopies: bool = false,
/// For a note that is only sometimes there (Inspector.Builder.LiveNote): folded away while its text is empty
mFolds: bool = false,

pub fn Deinit(_: *FieldBindingComponent, _: *EngineContext, _: std.mem.Allocator) void {}
