//! What the editor's panels ask the editor itself to do, handled at the end of the frame (EditorProgram.OnEditorEvent):
//! things that need the editor's own state, like the selection, or the content browser's folder to save into.
const SelectedObject = @import("../Programs/EditorProgram.zig").SelectedObject;
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Entity = @import("../ECSObjects/Entity.zig");

pub const EventCategories = enum {
    EndOfFrame,
};

pub const EventT = union(enum) {
    DefaultEvent: DefaultEvent,
    SelectObjectEvent: SelectObjectEvent,
    MakeTmplEvent: MakeTmplEvent,
    OpenTmplEvent: OpenTmplEvent,
    OpenUVEditorEvent: OpenUVEditorEvent,
    OpenThemeEvent: OpenThemeEvent,
};

pub const DefaultEvent = struct {};

/// The editor's selection becomes this object, or nothing, e.g. from a click in a viewport
pub const SelectObjectEvent = struct {
    mObject: ?SelectedObject,
};

/// Make Template from the hierarchy's right click menu. Handled by the editor since it saves into the content
/// browser's current folder
pub const MakeTmplEvent = struct {
    mObject: SelectedObject,
};

/// Opens a template in its own edit window (see TmplEditPanel), or brings its window forward if it is already open.
/// Carries a reference of its own on the handle, which the editor takes over or releases
pub const OpenTmplEvent = struct {
    mTmpl: AssetHandle,
};

/// A SurfaceComponent's Edit UVs: the UV editor window opened on the entity (see UVEditorPanel). Sent rather than done
/// by the Components panel, since there is one window and the editor has it, and template windows have Components
/// panels of their own
pub const OpenUVEditorEvent = struct {
    mEntity: Entity,
};

/// Opens a theme file in the theme editor window (see ThemeEditorPanel). Carries a reference of its own on the handle, which
/// the window takes over or releases
pub const OpenThemeEvent = struct {
    mTheme: AssetHandle,
};
