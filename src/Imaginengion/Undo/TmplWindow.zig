//! The template window a step opened or closed (EditorPanels/TmplWindows.zig): what it takes to open a window on the template's
//! objects again once undo or redo has brought them back, under the ids they had. The window itself is the editor's own UI, in a
//! world nothing goes back over.
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;

const TmplWindow = @This();

/// The template's objects in the template editing world: its root, and for an entity template the scene of its own it is in
pub const Objects = struct {
    mRoot: SelectedObject,
    mEntityScene: ?Scene = null,
};

/// The template, with a reference of its own
mTmpl: AssetHandle,
mObjects: Objects,
/// Whether the step opened the window, rather than closing it
mOpens: bool,

/// The step leaves the history, or never was one
pub fn Drop(self: *TmplWindow) void {
    self.mTmpl.ReleaseAsset();
}
