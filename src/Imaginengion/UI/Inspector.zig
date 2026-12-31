//! Building the UI that edits an object's component, out of the editor UI's widgets. A component (or any struct in it)
//! that has a
//!     pub fn UIRender(self: *T, ui: *Inspector.Builder) !void
//! is shown by calling it once, when the inspector is built. Each Builder call makes a widget for one field and ties
//! the widget to it (FieldBindingComponent): from then on the binding system (UI/BindingSystem.zig) keeps the widget
//! showing the field and writes edits back into it. A struct without a UIRender shows nothing.
//! A widget can't keep a pointer to its field: components move in memory as their ECS grows. So it keeps where the field
//! is inside its component (its offset), and the component is looked up again each time it is needed.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const Bus = @import("../ECSObjects/Bus.zig");
const UIElement = @import("../ECSObjects/UIElement.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ControlInput = @import("../Inputs/ControlInput.zig");
const WidgetActions = @import("WidgetActions.zig");
const UIManager = @import("UIManager.zig");
const Widgets = @import("Widgets.zig");
const LayoutSystem = @import("LayoutSystem.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const Vec2 = MathTypes.Vec2;
const Vec3 = MathTypes.Vec3;
const Vec4 = MathTypes.Vec4;
const Quat = MathTypes.Quat;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const ShapeComponent = EntityComponents.ShapeComponent;
const TextComponent = EntityComponents.TextComponent;
const TransformComponent = EntityComponents.TransformComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const UIElementComponent = EntityComponents.UIElementComponent;
const NameComponent = EntityComponents.NameComponent;
const DropTargetComponent = EntityComponents.DropTargetComponent;
const ObjectRefComponent = EntityComponents.ObjectRefComponent;
const DataComponent = EntityComponents.DataComponent;
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const UIComponents = @import("../ECSComponents/UIComponents.zig");
const FieldBindingComponent = UIComponents.FieldBindingComponent;
const NumberFieldComponent = UIComponents.NumberFieldComponent;
const ScrollComponent = UIComponents.ScrollComponent;
const StyleComponent = UIComponents.StyleComponent;
const PopupComponent = UIComponents.PopupComponent;

/// How wide a field's label is, in canvas units: every field of an inspector lines up after it
pub const LABEL_WIDTH: f32 = 120;

/// The object a component being edited is on: any of the four object types, an audio bus (in the AudioManager's ECS),
/// or an entity's UI element (in the UIManager's)
pub const ObjectRef = union(enum) {
    Entity: Entity,
    Scene: Scene,
    Player: Player,
    GameContext: GameContext,
    Bus: Bus,
    UIElement: UIElement,

    pub fn Of(object: anytype) ObjectRef {
        return switch (@TypeOf(object)) {
            Entity => .{ .Entity = object },
            Scene => .{ .Scene = object },
            Player => .{ .Player = object },
            GameContext => .{ .GameContext = object },
            Bus => .{ .Bus = object },
            UIElement => .{ .UIElement = object },
            else => @compileError("Not an object type: " ++ @typeName(@TypeOf(object))),
        };
    }
};

/// A field's value as a widget shows it
pub const Value = union(enum) {
    Number: f64,
    Bool: bool,
    /// which of an enum's values, by its place among them
    Choice: usize,
    Color: Vec4(f32),
    Text: []const u8,
    /// a rotation, shown as X, Y and Z in degrees
    Rotation: Quat(f32),
    /// an asset field's asset: only ever written by a file dropped on its widget, or its Clear
    Asset: AssetHandle,
    /// a reference field's object: only ever written by a hierarchy row dropped on its widget, or null by its Clear
    Ref: ?ObjectRefComponent.Ref,
    /// a key or mouse button and what is held with it, caught by a "press a key" box or none by its Clear
    Input: ControlInput,
};

/// Reading and writing a field of one type, as a Value
pub const Access = struct {
    Read: *const fn (field: *anyopaque) Value,
    /// `keep_allocator` is the Keep of the object the field is on (ObjectRef.Keep), for what the field owns
    Write: *const fn (engine_context: *EngineContext, keep_allocator: std.mem.Allocator, field: *anyopaque, value: Value) anyerror!void,
};

/// How a number is shown when it is kept as something else, e.g. an angle kept in radians and shown in degrees
pub const Conversion = struct {
    /// from what is kept to what is shown
    ToShown: *const fn (f64) f64,
    /// and back
    FromShown: *const fn (f64) f64,
};

/// Nanoseconds kept, seconds shown (Builder.Duration)
const NANOSECONDS_AS_SECONDS = Conversion{
    .ToShown = struct {
        fn f(ns: f64) f64 {
            return ns / std.time.ns_per_s;
        }
    }.f,
    .FromShown = struct {
        fn f(seconds: f64) f64 {
            return seconds * std.time.ns_per_s;
        }
    }.f,
};

/// Run after a field is edited, with the component it is in: e.g. working something out again from it
pub const OnChange = *const fn (component: *anyopaque) void;

/// For a number field
pub const NumberOptions = struct {
    /// how much it changes per unit dragged
    Speed: f32 = 0.1,
    Min: ?f32 = null,
    Max: ?f32 = null,
    Decimals: u8 = 3,
    Convert: ?Conversion = null,
    OnChange: ?OnChange = null,

    /// The number field's settings these make
    fn Settings(self: NumberOptions) NumberFieldComponent {
        return .{ .mSpeed = self.Speed, .mMin = self.Min, .mMax = self.Max, .mDecimals = self.Decimals };
    }
};

/// For a union: its case's own rows go under the dropdown of cases
pub const UnionOptions = struct {
    OnChange: ?OnChange = null,
    /// for a case that is a number
    Number: NumberOptions = .{},
};

/// For an asset field
pub const AssetOptions = struct {
    /// a small picture of the asset beside its name, for a texture
    Thumbnail: bool = false,
    OnChange: ?OnChange = null,
    Rebuilds: bool = false,
};

/// For a reference field
pub const RefOptions = struct {
    /// whether a drop and Clear write the field, or are left to whoever built the inspector
    Writes: bool = true,
    OnChange: ?OnChange = null,
    /// for a scene field: only an overlay scene can go in it
    OverlayOnly: bool = false,
};

/// How Bind ties a widget to its field (see FieldBindingComponent)
const BindOptions = struct {
    OnChange: ?OnChange = null,
    Convert: ?Conversion = null,
    Rebuilds: bool = false,
    WritesDrops: bool = false,
    Clear: ?Value = null,
    Copies: bool = false,
    Folds: bool = false,
};

pub const FieldOptions = struct {
    OnChange: ?OnChange = null,
    /// the inspector is built again when it is edited: a field that decides which of the others are shown
    Rebuilds: bool = false,
};

/// For a set of bits
pub const FlagsOptions = struct {
    OnChange: ?OnChange = null,
    Rebuilds: bool = false,
    /// each bit's checkbox's name, one per bit, copied when the checkboxes are made. Numbered from 0 without them
    Names: ?[]const []const u8 = null,
};

/// What UIRender is handed: makes a row for each field asked for, in order, under the component's section
pub const Builder = struct {
    mEngineContext: *EngineContext,
    /// where the rows go
    mParent: Entity,
    /// what is built again when a field that rebuilds is edited
    mRoot: Entity,
    mObject: ObjectRef,
    /// the component as it was when this was built, which field offsets are measured from
    mBase: usize,
    /// What the fields start at in a new component (or script, or union case), which clicking an X, Y, Z or W puts them
    /// back to. Null when that isn't known: they go back to 0
    mDefaults: ?Defaults = null,
    mResolve: *const fn (ObjectRef) ?*anyopaque,
    /// the Keep of the component's array (KeepOfFor), for what an edit gives a field to own
    mKeepOf: *const fn (ObjectRef) std.mem.Allocator,
    mAfterEdit: *const fn (*EngineContext, ObjectRef) anyerror!bool,
    /// What an edit of one of its fields is called in the undo history ("Edit Transform", StepNameOf)
    mStepName: []const u8 = "Edit",
    /// Which of the object's numbers layout sets, which are shown with SetBy instead of a field to edit
    mOwned: LayoutSystem.Owned = .{},

    /// `At` has the starting values of what is at the address `Base`, laid out the same
    pub const Defaults = struct {
        Base: usize,
        At: [*]const u8,
    };

    /// Has field offsets measured from `copy`, a copy of the component the builder is for: see RenderComponent
    pub fn MeasureFrom(self: *Builder, copy: *const anyopaque) void {
        self.mBase = @intFromPtr(copy);
        if (self.mDefaults) |*defaults| defaults.Base = self.mBase;
    }

    fn DefaultOf(self: *const Builder, field: *const f32) f32 {
        const defaults = self.mDefaults orelse return 0;
        const value: *const f32 = @ptrCast(@alignCast(defaults.At + (@intFromPtr(field) - defaults.Base)));
        return value.*;
    }

    pub fn Float(self: *Builder, field: *f32, label: []const u8, options: NumberOptions) !void {
        try self.Number(f32, field, label, options);
    }

    pub fn Int(self: *Builder, field: *i32, label: []const u8, options: NumberOptions) !void {
        try self.Number(i32, field, label, options);
    }

    pub fn UInt(self: *Builder, field: *u32, label: []const u8, options: NumberOptions) !void {
        try self.Number(u32, field, label, options);
    }

    pub fn UInt8(self: *Builder, field: *u8, label: []const u8, options: NumberOptions) !void {
        try self.Number(u8, field, label, options);
    }

    /// A length of time kept in nanoseconds (a Timer's), shown and edited in seconds
    pub fn Duration(self: *Builder, field: *i64, label: []const u8, options: NumberOptions) !void {
        var seconds = options;
        seconds.Convert = NANOSECONDS_AS_SECONDS;
        try self.Number(i64, field, label, seconds);
    }

    /// A number that can be left out, like a limit: a checkbox for whether there is one, and the number beside it,
    /// greyed out while there isn't. Ticking it starts the number at 0. Ticking or unticking builds the inspector again
    pub fn OptionalFloat(self: *Builder, field: *?f32, label: []const u8, options: NumberOptions) !void {
        const row = try self.Row(label);
        const checkbox = try Widgets.Checkbox(self.mEngineContext, .{ .Entity = row }, "");
        try self.Bind(Widgets.CheckboxBox(checkbox), field, &OPTIONAL_SET, .{ .OnChange = options.OnChange, .Rebuilds = true });

        const number_field = try Widgets.NumberField(self.mEngineContext, .{ .Entity = row }, .{ .float32 = field.* orelse 0 }, options.Settings());
        try self.Bind(number_field, field, &OPTIONAL_VALUE, .{ .OnChange = options.OnChange, .Convert = options.Convert });
        if (field.* == null) try WidgetActions.SetDisabled(self.mEngineContext, number_field, true);
    }

    /// A dropdown of `choices` for a field that isn't an enum, read and written by `access`, whose Read gives the
    /// .Choice shown: e.g. a preset that sets several values at once. A .Choice past the end of `choices` shows as none
    /// chosen, for a value that isn't one of them (nothing picked yet, or one that is no longer there)
    pub fn Choice(self: *Builder, field: anytype, label: []const u8, choices: []const []const u8, access: *const Access, options: FieldOptions) !void {
        const row = try self.Row(label);
        const chosen: ?usize = switch (access.Read(@ptrCast(field))) {
            .Choice => |index| if (index < choices.len) index else null,
            else => null,
        };
        const dropdown = try Widgets.Dropdown(self.mEngineContext, .{ .Entity = row }, choices, chosen);
        try self.Bind(dropdown, field, access, .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
    }

    /// A rotation, as X, Y and Z in degrees. The three numbers are what is being edited: they are only set again from
    /// the rotation when something else changed it, since a rotation can be the same for different angles, and turning
    /// it back into angles part way through a drag could jump them (Y past 90 flips X and Z)
    pub fn Rotation(self: *Builder, field: *Quat(f32), label: []const u8, options: NumberOptions) !void {
        //read before any widget is made, which can move the component when it is in the same ECS
        const degrees = field.ToDegrees();
        const row = try self.Row(label);
        const numbers = try Widgets.NumberRow(self.mEngineContext, .{ .Entity = row }, &.{ degrees.x, degrees.y, degrees.z }, options.Settings());
        //the whole row, which each number's ValueChanged reaches too
        try self.Bind(numbers, field, AccessFor(Quat(f32)), .{ .OnChange = options.OnChange });
    }

    /// A tagged union: a dropdown of its cases, named as they are in the code, then the case's own rows. A case that is
    /// a number or a bool is one field named after the case, one that is a struct shows its UIRender's rows, and one with
    /// nothing in it shows nothing. Picking another case starts it at the union's DefaultFor(tag) if it has one, else at
    /// the case's own default, and builds the inspector again
    pub fn Union(self: *Builder, field: anytype, label: []const u8, options: UnionOptions) !void {
        const U = @typeInfo(@TypeOf(field)).pointer.child;
        const names = comptime @typeInfo(U).@"union".field_names;
        const chosen = CaseOf(U, field.*);
        const row = try self.Row(label);
        var choices: [names.len][]const u8 = undefined;
        inline for (names, 0..) |name, i| choices[i] = name;
        const dropdown = try Widgets.Dropdown(self.mEngineContext, .{ .Entity = row }, &choices, chosen);
        try self.Bind(dropdown, field, UnionCaseAccess(U), .{ .OnChange = options.OnChange, .Rebuilds = true });

        //the case's own starting values: the component's may be of another case
        const outer_defaults = self.mDefaults;
        defer self.mDefaults = outer_defaults;
        switch (field.*) {
            inline else => |*payload, tag| {
                const P = @TypeOf(payload.*);
                const case_name = @tagName(tag);
                const start = CaseStart(U, tag);
                self.mDefaults = .{ .Base = @intFromPtr(payload), .At = @ptrCast(&@field(start, case_name)) };
                switch (P) {
                    void => {},
                    f32 => try self.Float(payload, case_name, MergeOnChange(options.Number, options.OnChange)),
                    i32 => try self.Int(payload, case_name, MergeOnChange(options.Number, options.OnChange)),
                    u32 => try self.UInt(payload, case_name, MergeOnChange(options.Number, options.OnChange)),
                    u8 => try self.UInt8(payload, case_name, MergeOnChange(options.Number, options.OnChange)),
                    bool => try self.Bool(payload, case_name, .{ .OnChange = options.OnChange }),
                    else => try self.Fields(payload),
                }
            },
        }
    }

    /// A struct inside the component shown in place: its UIRender's rows go with the ones around them, under no header
    /// of their own (see Struct for one under a header). A struct without a UIRender shows nothing
    pub fn Fields(self: *Builder, field: anytype) !void {
        const T = @typeInfo(@TypeOf(field)).pointer.child;
        if (comptime @typeInfo(T) != .@"struct" or !@hasDecl(T, "UIRender")) return;
        try field.UIRender(self);
    }

    /// A field shown and never edited, as `show` writes it into the buffer it is handed (at most 64 bytes), e.g. an id
    /// or a size worked out by something else. A right-click Copy puts the text on the clipboard
    pub fn Readout(self: *Builder, field: anytype, label: []const u8, comptime show: anytype) !void {
        const T = @typeInfo(@TypeOf(field)).pointer.child;
        var buffer: [READOUT_LEN]u8 = undefined;
        const text = show(field.*, &buffer);
        const row = try self.Row(label);
        const shown = try Widgets.Label(self.mEngineContext, .{ .Entity = row }, text);
        const access = ReadoutAccess(T, show);
        try self.Bind(shown, field, access, .{});

        const menu = try Widgets.ContextMenu(self.mEngineContext, shown);
        const item = try Widgets.MenuItem(self.mEngineContext, menu, "Copy", .{});
        try self.Bind(item, field, access, .{ .Copies = true });
    }

    /// Two numbers layout sets, `from` where: shown and not edited, with a note of where they come from
    pub fn SetBy(self: *Builder, field: *Vec2(f32), label: []const u8, from: LayoutSystem.Owned.From) !void {
        try self.Readout(field, label, ShowVec2);
        if (from.Note()) |note| try self.Note(note);
    }

    /// A set of bits (a std.StaticBitSet): a checkbox for each, as many to a row as fit, each named by Names or else
    /// numbered from 0
    pub fn Flags(self: *Builder, field: anytype, label: []const u8, options: FlagsOptions) !void {
        const T = @typeInfo(@TypeOf(field)).pointer.child;
        try self.BitFlags(@ptrCast(field), T.bit_length, label, options);
    }

    /// `count` bits kept as an integer, lowest bit first, starting at `field` (a std.StaticBitSet, a std.EnumSet, or a
    /// script variable of either whose type isn't known here): a checkbox for each, as Flags makes. At most MAX_FLAGS
    pub fn BitFlags(self: *Builder, field: [*]u8, count: usize, label: []const u8, options: FlagsOptions) !void {
        std.debug.assert(count <= MAX_FLAGS);
        if (options.Names) |names| std.debug.assert(names.len == count);
        const row = try self.Row(label);
        const grid = try Widgets.Grid(self.mEngineContext, .{ .Entity = row }, Widgets.PADDING / 2);
        for (0..count) |bit| {
            var number: [4]u8 = undefined;
            const name = if (options.Names) |names| names[bit] else try std.fmt.bufPrint(&number, "{d}", .{bit});
            const checkbox = try Widgets.Checkbox(self.mEngineContext, .{ .Entity = grid }, name);
            try self.Bind(Widgets.CheckboxBox(checkbox), field, BIT_ACCESSES[bit], .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
        }
    }

    /// An asset field: the asset's file name, "None" for no asset, and a file dropped on it from the Content Browser
    /// whose extension is one of `accepts` (e.g. ".png") becomes its asset. With no extensions it only shows the asset.
    /// `accepts` has to outlive the inspector, so it is a literal
    pub fn Asset(self: *Builder, field: *AssetHandle, label: []const u8, comptime accepts: []const []const u8, options: AssetOptions) !void {
        const row = try self.Row(label);
        if (options.Thumbnail) {
            const thumbnail = try Widgets.Image(self.mEngineContext, .{ .Entity = row }, .uninit, .{ .x = THUMBNAIL_SIZE, .y = THUMBNAIL_SIZE });
            try self.Bind(thumbnail, field, AccessFor(AssetHandle), .{});
        }
        const shown = if (accepts.len > 0) try Widgets.DropBox(self.mEngineContext, .{ .Entity = row }, "", DropTargetComponent.Files(accepts)) else try Widgets.Label(self.mEngineContext, .{ .Entity = row }, "");
        try self.Bind(shown, field, AccessFor(AssetHandle), .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds, .WritesDrops = accepts.len > 0 });
        if (accepts.len > 0) try self.ClearMenu(shown, field, AccessFor(AssetHandle), .{ .Asset = .uninit }, options.OnChange);
    }

    /// An object field (an entity, scene, player or game context): the object's name in a box that a row of its type
    /// from its hierarchy panel can be dropped on, which becomes the field's object, with a right-click Clear. With
    /// OverlayOnly a scene field turns down a game layer scene. With Writes off a drop writes nothing and there is no
    /// Clear: whoever built the inspector takes the drop on the returned box, for an object that has to be set some
    /// other way (a player possessing an entity)
    pub fn Ref(self: *Builder, field: anytype, label: []const u8, options: RefOptions) !Entity {
        const T = @typeInfo(@TypeOf(field)).pointer.child;
        const kind: std.meta.Tag(ObjectRefComponent.Ref) = switch (T) {
            Entity => .entity,
            Scene => .scene_layer,
            Player => .player,
            GameContext => .gamecontext,
            else => @compileError("Not a reference field type: " ++ @typeName(T)),
        };
        const access = if (T == Scene and options.OverlayOnly) NameAccess(Scene, true) else NameAccess(T, false);
        const shown_name = NameOf(field.*);
        const row = try self.Row(label);
        const box = try Widgets.DropBox(self.mEngineContext, .{ .Entity = row }, shown_name, DropTargetComponent.Objects(kind));
        try self.Bind(box, field, access, .{ .OnChange = options.OnChange, .WritesDrops = options.Writes });
        if (options.Writes) try self.ClearMenu(box, field, access, .{ .Ref = null }, options.OnChange);
        return box;
    }

    /// A right-click menu on `widget` with Clear, which writes `cleared` into the field
    fn ClearMenu(self: *Builder, widget: Entity, field: anytype, access: *const Access, cleared: Value, on_change: ?OnChange) !void {
        const menu = try Widgets.ContextMenu(self.mEngineContext, widget);
        const item = try Widgets.MenuItem(self.mEngineContext, menu, "Clear", .{});
        try self.Bind(item, field, access, .{ .OnChange = on_change, .Clear = cleared });
    }

    /// Buttons side by side, one for each of `texts`, in their own row with no label. They do nothing when clicked:
    /// whoever built the inspector handles their clicks
    pub fn Buttons(self: *Builder, comptime texts: []const []const u8) ![texts.len]Entity {
        const row = try Widgets.Row(self.mEngineContext, .{ .Entity = self.mParent });
        var buttons: [texts.len]Entity = undefined;
        inline for (texts, 0..) |text, i| buttons[i] = try Widgets.Button(self.mEngineContext, .{ .Entity = row }, text);
        return buttons;
    }

    /// The name of the entity an entity field points at, "None" when it points at none. Shown only, not edited
    pub fn EntityName(self: *Builder, field: *Entity, label: []const u8) !void {
        const shown_name = NameOf(field.*);
        const row = try self.Row(label);
        const shown = try Widgets.Label(self.mEngineContext, .{ .Entity = row }, shown_name);
        try self.Bind(shown, field, NameAccess(Entity, false), .{});
    }

    pub fn Bool(self: *Builder, field: *bool, label: []const u8, options: FieldOptions) !void {
        const row = try self.Row(label);
        const checkbox = try Widgets.Checkbox(self.mEngineContext, .{ .Entity = row }, "");
        try Widgets.AddCheckboxLabel(self.mEngineContext, checkbox, UIManager.LabelOf(row).?);
        try self.Bind(Widgets.CheckboxBox(checkbox), field, AccessFor(bool), .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
    }

    /// A dropdown of an enum's values, named as they are in the code
    pub fn Enum(self: *Builder, comptime T: type, field: *T, label: []const u8, options: FieldOptions) !void {
        const row = try self.Row(label);
        const names = comptime std.meta.fieldNames(T);
        var choices: [names.len][]const u8 = undefined;
        inline for (names, 0..) |name, i| choices[i] = name;
        const dropdown = try Widgets.Dropdown(self.mEngineContext, .{ .Entity = row }, &choices, ChoiceOf(T, field.*));
        try self.Bind(dropdown, field, AccessFor(T), .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
    }

    pub fn Vec2Field(self: *Builder, field: *Vec2(f32), label: []const u8, options: NumberOptions) !void {
        try self.Vector(2, @ptrCast(field), label, options);
    }

    pub fn Vec3Field(self: *Builder, field: *Vec3(f32), label: []const u8, options: NumberOptions) !void {
        try self.Vector(3, @ptrCast(field), label, options);
    }

    pub fn Vec4Field(self: *Builder, field: *Vec4(f32), label: []const u8, options: NumberOptions) !void {
        try self.Vector(4, @ptrCast(field), label, options);
    }

    /// Red, green, blue and alpha, each 0 to 1, and a swatch of the color
    pub fn Color(self: *Builder, field: *Vec4(f32), label: []const u8, options: FieldOptions) !void {
        const row = try self.Row(label);
        const color_field = try Widgets.ColorField(self.mEngineContext, .{ .Entity = row }, field.*);
        try self.Bind(color_field, field, AccessFor(Vec4(f32)), .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
    }

    /// A line of text typed into, kept when Enter is pressed or the field is left
    pub fn Text(self: *Builder, field: *std.ArrayList(u8), label: []const u8, options: FieldOptions) !void {
        const row = try self.Row(label);
        const text_field = try Widgets.TextField(self.mEngineContext, .{ .Entity = row }, field.items);
        //the text, which TextSubmitted is sent from
        try self.Bind(UIManager.LabelOf(text_field).?, field, AccessFor(std.ArrayList(u8)), .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
    }

    /// A key or mouse button and what has to be held with it (a control's input): a "press a key" box showing it, e.g.
    /// "Ctrl + W". Pressing the box waits for one (UI/InputCaptureSystem.zig), and a right-click Clear sets none
    pub fn Input(self: *Builder, field: *ControlInput, label: []const u8, options: FieldOptions) !void {
        var buffer: [ControlInput.SHOWN_LEN]u8 = undefined;
        const shown = field.ShownText(&buffer);
        const row = try self.Row(label);
        const box = try Widgets.InputBox(self.mEngineContext, .{ .Entity = row }, shown);
        try self.Bind(box, field, AccessFor(ControlInput), .{ .OnChange = options.OnChange, .Rebuilds = options.Rebuilds });
        try self.ClearMenu(box, field, AccessFor(ControlInput), .{ .Input = .{} }, options.OnChange);
    }

    /// A struct inside the component: its own UIRender's rows, under a header with `label` that folds them away. A struct
    /// without a UIRender shows nothing
    pub fn Struct(self: *Builder, field: anytype, label: []const u8) !void {
        const T = @typeInfo(@TypeOf(field)).pointer.child;
        if (!@hasDecl(T, "UIRender")) return;
        const section = try Widgets.CollapsingHeader(self.mEngineContext, .{ .Entity = self.mParent }, label, true);
        var inner = self.*;
        inner.mParent = section.Content.?;
        try field.UIRender(&inner);
    }

    /// A line of text that isn't a field: a note about the ones around it
    pub fn Note(self: *Builder, text: []const u8) !void {
        _ = try Widgets.Label(self.mEngineContext, .{ .Entity = self.mParent }, text);
    }

    /// A note that comes and goes with the component's values, with no need to build the rows again: `show` is handed the
    /// `component` every frame, and gives the note, or "" while there is none, which takes no room
    pub fn LiveNote(self: *Builder, component: anytype, comptime show: fn (*const @typeInfo(@TypeOf(component)).pointer.child) []const u8) !void {
        const text = show(component);
        const line = try Widgets.Label(self.mEngineContext, .{ .Entity = self.mParent }, text);
        line.GetComponentMut(LayoutComponent).?.mCollapsed = text.len == 0;
        try self.Bind(line, component, NoteAccess(@typeInfo(@TypeOf(component)).pointer.child, show), .{ .Folds = true });
    }

    pub fn Separator(self: *Builder) !void {
        _ = try Widgets.Separator(self.mEngineContext, .{ .Entity = self.mParent });
    }

    fn Number(self: *Builder, comptime T: type, field: *T, label: []const u8, options: NumberOptions) !void {
        const row = try self.Row(label);
        const kept: f64 = switch (T) {
            f32 => field.*,
            else => @floatFromInt(field.*),
        };
        const shown = if (options.Convert) |convert| convert.ToShown(kept) else kept;
        var value: EntityComponents.AttribComponent.ValueTypes = switch (T) {
            f32 => .{ .float32 = 0 },
            //nanoseconds, only ever shown converted to seconds (Duration)
            i64 => .{ .float32 = 0 },
            i32 => .{ .int32 = 0 },
            //no attribute is a byte: shown as a u32, and kept to a byte when written
            u32, u8 => .{ .uint32 = 0 },
            else => @compileError("Not a number field type: " ++ @typeName(T)),
        };
        value.SetFromFloat(shown);
        const number_field = try Widgets.NumberField(self.mEngineContext, .{ .Entity = row }, value, options.Settings());
        try self.Bind(number_field, field, AccessFor(T), .{ .OnChange = options.OnChange, .Convert = options.Convert });
    }

    fn Vector(self: *Builder, comptime count: usize, field: *[count]f32, label: []const u8, options: NumberOptions) !void {
        const row = try self.Row(label);
        const number_row = try Widgets.NumberRow(self.mEngineContext, .{ .Entity = row }, field, options.Settings());
        var resets: [count]f32 = undefined;
        for (&resets, field) |*reset, *number| {
            const kept = self.DefaultOf(number);
            reset.* = if (options.Convert) |convert| @floatCast(convert.ToShown(kept)) else kept;
        }
        Widgets.SetResets(number_row, &resets);
        //a binding for each number, to its own float of the vector
        var index: usize = 0;
        var children = number_row.GetIterator(.Child);
        while (children.next()) |child| {
            if (!child.HasComponent(EntityComponents.AttribComponent)) continue;
            try self.Bind(child, &field[index], AccessFor(f32), .{ .OnChange = options.OnChange, .Convert = options.Convert });
            index += 1;
        }
    }

    /// A row as wide as the inspector with the field's label, for the field's widget to go after
    fn Row(self: *Builder, label: []const u8) !Entity {
        const row = try Widgets.Row(self.mEngineContext, .{ .Entity = self.mParent });
        row.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fill = 1 };
        const shown_label = try Widgets.Label(self.mEngineContext, .{ .Entity = row }, label);
        shown_label.GetComponentMut(LayoutComponent).?.mWidth = .{ .Fixed = LABEL_WIDTH };
        return row;
    }

    /// Ties `widget` to `field`, which is inside the component this builds for
    fn Bind(self: *Builder, widget: Entity, field: anytype, access: *const Access, options: BindOptions) !void {
        const engine_context = self.mEngineContext;
        if (!widget.HasComponent(UIElementComponent)) _ = try widget.AddComponent(engine_context, UIElementComponent{});
        _ = try UIManager.ElementOf(widget).?.AddComponent(engine_context, FieldBindingComponent{
            .mObject = self.mObject,
            .mResolve = self.mResolve,
            .mKeepOf = self.mKeepOf,
            .mOffset = @intFromPtr(field) - self.mBase,
            .mAccess = access,
            .mAfterEdit = self.mAfterEdit,
            .mStepName = self.mStepName,
            .mOnChange = options.OnChange,
            .mConvert = options.Convert,
            .mRoot = self.mRoot,
            .mRebuilds = options.Rebuilds,
            .mWritesDrops = options.WritesDrops,
            .mClear = options.Clear,
            .mCopies = options.Copies,
            .mFolds = options.Folds,
        });
    }
};

/// Builds the UI that edits `object`'s component of type `component_type` under `parent`: a header with the component's
/// name that folds away the rows its UIRender asks for. `root` is what is built again when a field that rebuilds is
/// edited (see BindingSystem.TakeRebuild). Returns the header's content, null for a component without a UIRender, which
/// shows nothing
pub fn BuildComponent(engine_context: *EngineContext, parent: Entity, root: Entity, object: anytype, comptime component_type: type) !?Entity {
    const zone = Tracy.ZoneInit("Inspector::BuildComponent", @src());
    defer zone.Deinit();
    if (!@hasDecl(component_type, "UIRender")) return null;
    if (!object.HasComponent(component_type)) return null;

    const section = try Widgets.CollapsingHeader(engine_context, .{ .Entity = parent }, component_type.Name, true);
    try RenderComponent(engine_context, section.Content.?, root, object, component_type, null);
    return section.Content.?;
}

/// The rows `object`'s component of type `component_type` asks for (its UIRender), under `parent`, with no header,
/// and after them `extras.After(component_type, builder, component, object)` for rows that need the object rather than
/// only the component: `extras` is whoever built the inspector, or null.
/// UIRender (and After) is handed a copy of the component, which its field offsets are measured from: making widgets
/// adds components to ECSs, and when that is the ECS the component is in (a UI element's own components are in the
/// UIManager's, like the widgets' styles) it can move in memory part way through. The bindings find the real one
pub fn RenderComponent(engine_context: *EngineContext, parent: Entity, root: Entity, object: anytype, comptime component_type: type, extras: anytype) !void {
    const zone = Tracy.ZoneInit("Inspector::RenderComponent", @src());
    defer zone.Deinit();
    const component = object.GetComponent(component_type) orelse return;
    const copy = try engine_context.Scratch().create(component_type);
    copy.* = component.*;
    var builder = ForComponent(engine_context, parent, root, object, component_type);
    builder.MeasureFrom(copy);
    if (comptime @hasDecl(component_type, "UIRender")) try copy.UIRender(&builder);
    if (comptime @TypeOf(extras) != @TypeOf(null)) try extras.After(component_type, &builder, copy, object);
}

/// A Builder for `object`'s component of type `component_type`, putting its rows under `parent`, its field offsets
/// measured from the component where it is now. For calling the Builder's fields directly, when building can't move
/// the component (see RenderComponent)
pub fn ForComponent(engine_context: *EngineContext, parent: Entity, root: Entity, object: anytype, comptime component_type: type) Builder {
    const component = object.GetComponent(component_type).?;
    return .{
        .mEngineContext = engine_context,
        .mParent = parent,
        .mRoot = root,
        .mObject = ObjectRef.Of(object),
        .mBase = @intFromPtr(component),
        .mDefaults = if (comptime DefaultsOf(component_type)) |defaults| .{ .Base = @intFromPtr(component), .At = defaults } else null,
        .mResolve = ResolveFor(@TypeOf(object), component_type),
        .mKeepOf = KeepOfFor(@TypeOf(object), component_type),
        .mAfterEdit = AfterEditFor(@TypeOf(object), component_type),
        .mStepName = StepNameOf(component_type),
        .mOwned = if (comptime @TypeOf(object) == Entity) LayoutSystem.OwnedOf(object) else .{},
    };
}

/// A new component of `component_type`: its `default` if it has one, else its fields' defaults. Null when not every field
/// has one
fn DefaultsOf(comptime component_type: type) ?[*]const u8 {
    const info = @typeInfo(component_type);
    if (info != .@"struct") return null;
    const has_default = @hasDecl(component_type, "default");
    if (!has_default) {
        for (info.@"struct".field_attrs) |attrs| {
            if (attrs.default_value_ptr == null) return null;
        }
    }
    const holder = struct {
        const value: component_type = if (has_default) component_type.default else .{};
    };
    return @ptrCast(&holder.value);
}

/// What an edit of a field of `component_type` is called in the undo history: "Edit" and the type's name without
/// "Component" ("Edit Transform"), "Rename" for a name
pub fn StepNameOf(comptime component_type: type) []const u8 {
    const short = comptime ShortNameOf(component_type);
    if (comptime std.mem.eql(u8, short, "Name")) return "Rename";
    return "Edit " ++ short;
}

/// A component type's name without "Component" on the end: "Transform"
pub fn ShortNameOf(comptime component_type: type) []const u8 {
    const name: []const u8 = if (@hasDecl(component_type, "Name")) component_type.Name else @typeName(component_type);
    return comptime if (std.mem.endsWith(u8, name, "Component")) name[0 .. name.len - "Component".len] else name;
}

/// The Keep of the array an object's component of one type is in (the object's KeepFor): what a field of it owns, like
/// a name's text, is taken from it, since that is what frees it
pub fn KeepOfFor(comptime object_type: type, comptime component_type: type) *const fn (ObjectRef) std.mem.Allocator {
    return &struct {
        fn KeepOf(object: ObjectRef) std.mem.Allocator {
            return @field(object, ObjectTag(object_type)).KeepFor(component_type);
        }
    }.KeepOf;
}

/// Finds an object's component of one type again: null once the object or its component has gone
fn ResolveFor(comptime object_type: type, comptime component_type: type) *const fn (ObjectRef) ?*anyopaque {
    return &struct {
        fn Resolve(object: ObjectRef) ?*anyopaque {
            const typed = @field(object, ObjectTag(object_type));
            if (!typed.IsActive()) return null;
            return @ptrCast(typed.GetComponentMut(component_type) orelse return null);
        }
    }.Resolve;
}

/// What has to happen after a component of one type is edited, the edits going straight into its fields: a transform's
/// world transform worked out again, a layout setting laid out again, a rigid body kept in step with its mass, a text
/// sized by its box's height given one (KeepTextHeight). True when that changed what the inspector shows. What
/// going back over an edit has to do again is in Timeline.CatchUp
pub fn AfterEditFor(comptime object_type: type, comptime component_type: type) *const fn (*EngineContext, ObjectRef) anyerror!bool {
    return &struct {
        fn AfterEdit(engine_context: *EngineContext, object: ObjectRef) anyerror!bool {
            //a data file dropped on it: values for that file's fields, and what its object fields want kept in step
            if (component_type == DataComponent) {
                const owner = @field(object, ObjectTag(object_type));
                if (!owner.IsActive()) return false;
                const data = owner.GetComponentMut(DataComponent) orelse return false;
                const changed = try data.Follow(engine_context, owner.KeepFor(DataComponent));
                try ScriptValues.SyncLinksIn(DataComponent, owner);
                return changed;
            }
            //a scroll or popup setting changes how the element's entity is laid out, a style name how it looks
            if (object_type == UIElement) {
                const element = object.UIElement;
                if (!element.IsActive()) return false;
                if (component_type == StyleComponent) {
                    try element.mManager.MarkElementStyleDirty(engine_context, element);
                    return false;
                }
                if (component_type != ScrollComponent and component_type != PopupComponent) return false;
                const owner = element.GetOwner();
                if (owner.IsActive()) try owner.MarkLayoutDirty(engine_context);
                return false;
            }
            if (object_type != Entity) return false;
            const entity = object.Entity;
            if (!entity.IsActive()) return false;
            if (component_type == TransformComponent) {
                try entity.MarkTransformDirty(engine_context);
                //x and y of something layout places snap back, z stays editable
                if (LayoutSystem.IsPlacedByLayout(entity)) try entity.MarkLayoutDirty(engine_context);
            }
            if (component_type == TextComponent) try entity.MarkLayoutDirty(engine_context);
            if (component_type == LayoutComponent) try LayoutSystem.OnLayoutEdited(engine_context, entity);
            if (component_type == TextComponent) return KeepTextHeight(entity);
            if (component_type == RigidBodyComponent) try entity.SyncRigidBody(engine_context);
            //its size is layout's
            if (component_type == ShapeComponent and LayoutSystem.IsInLayout(entity)) try entity.MarkLayoutDirty(engine_context);
            return false;
        }
    }.AfterEdit;
}

/// A text was made to take its size from its box's height (TextComponent.SizeBy.FitHeight) while the box takes its height
/// from the text: neither would decide it, so the box keeps the height it has from now on, its LayoutComponent's
/// Height made Fixed. The letters stay the size they were, and the height is there to change. True when it did that,
/// which changes the fields the LayoutComponent shows
fn KeepTextHeight(entity: Entity) bool {
    const text = entity.GetComponent(TextComponent) orelse return false;
    if (text.mSizeBy != .FitHeight) return false;
    const item = entity.GetComponentMut(LayoutComponent) orelse return false;
    //not laid out yet, so it has no height to keep
    if (item.mHeight != .Fit or item.mComputedSize.y <= 0) return false;
    item.mHeight = .{ .Fixed = item.mComputedSize.y };
    return true;
}

fn ShowVec2(value: Vec2(f32), buffer: []u8) []const u8 {
    return std.fmt.bufPrint(buffer, "{d:.2}, {d:.2}", .{ value.x, value.y }) catch "?";
}

fn ObjectTag(comptime object_type: type) []const u8 {
    return switch (object_type) {
        Entity => "Entity",
        Scene => "Scene",
        Player => "Player",
        GameContext => "GameContext",
        Bus => "Bus",
        UIElement => "UIElement",
        else => @compileError("Not an object type: " ++ @typeName(object_type)),
    };
}

/// Reading and writing a field of type T, as a Value
pub fn AccessFor(comptime T: type) *const Access {
    return &struct {
        const access = Access{ .Read = Read, .Write = Write };

        fn Read(field: *anyopaque) Value {
            const value: *T = @ptrCast(@alignCast(field));
            return switch (T) {
                f32 => .{ .Number = value.* },
                i32, u32, u8, i64 => .{ .Number = @floatFromInt(value.*) },
                bool => .{ .Bool = value.* },
                Vec4(f32) => .{ .Color = value.* },
                Quat(f32) => .{ .Rotation = value.* },
                AssetHandle => .{ .Asset = value.* },
                ControlInput => .{ .Input = value.* },
                std.ArrayList(u8) => .{ .Text = value.items },
                else => .{ .Choice = ChoiceOf(T, value.*) orelse 0 },
            };
        }

        fn Write(engine_context: *EngineContext, keep_allocator: std.mem.Allocator, field: *anyopaque, written: Value) anyerror!void {
            const value: *T = @ptrCast(@alignCast(field));
            switch (T) {
                f32 => value.* = @floatCast(written.Number),
                i32 => value.* = @intFromFloat(std.math.clamp(@round(written.Number), std.math.minInt(i32), std.math.maxInt(i32))),
                u32 => value.* = @intFromFloat(std.math.clamp(@round(written.Number), 0, std.math.maxInt(u32))),
                u8 => value.* = @intFromFloat(std.math.clamp(@round(written.Number), 0, std.math.maxInt(u8))),
                //clamped short of the ends: an f64 rounds maxInt(i64) up past what fits
                i64 => value.* = @intFromFloat(std.math.clamp(@round(written.Number), -9.2e18, 9.2e18)),
                bool => value.* = written.Bool,
                Vec4(f32) => value.* = written.Color,
                Quat(f32) => value.* = written.Rotation,
                ControlInput => value.* = written.Input,
                //the written handle comes with a reference of its own, which the field takes over
                AssetHandle => {
                    value.ReleaseAsset();
                    value.* = written.Asset;
                    //one cleared still asks it for what stands in for none, as in a component just added
                    value.mManager = &engine_context.mAssetManager;
                },
                std.ArrayList(u8) => {
                    value.clearRetainingCapacity();
                    try value.appendSlice(keep_allocator, written.Text);
                },
                else => {
                    const values = comptime std.enums.values(T);
                    if (written.Choice < values.len) value.* = values[written.Choice];
                },
            }
        }
    }.access;
}

/// How big an asset field's thumbnail is, and the longest a readout's text is
const THUMBNAIL_SIZE: f32 = 32;
const READOUT_LEN = 64;

/// A number's options with OnChange set, if it isn't already
fn MergeOnChange(options: NumberOptions, on_change: ?OnChange) NumberOptions {
    var merged = options;
    if (merged.OnChange == null) merged.OnChange = on_change;
    return merged;
}

/// Which case a union is in, by its place among the cases
fn CaseOf(comptime U: type, value: U) usize {
    return @intFromEnum(std.meta.activeTag(value));
}

/// A union's case, as a Choice: picking another starts it at its default (see Builder.Union)
fn UnionCaseAccess(comptime U: type) *const Access {
    return &struct {
        const access = Access{ .Read = Read, .Write = Write };
        const Tag = std.meta.Tag(U);

        fn Read(field: *anyopaque) Value {
            const value: *U = @ptrCast(@alignCast(field));
            return .{ .Choice = CaseIndex(std.meta.activeTag(value.*)) };
        }

        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Value) anyerror!void {
            const value: *U = @ptrCast(@alignCast(field));
            if (written.Choice == CaseIndex(std.meta.activeTag(value.*))) return;
            const names = comptime @typeInfo(U).@"union".field_names;
            inline for (names, 0..) |name, i| {
                if (written.Choice == i) value.* = CaseStart(U, @field(Tag, name));
            }
        }

        fn CaseIndex(tag: Tag) usize {
            inline for (@typeInfo(U).@"union".field_names, 0..) |name, i| {
                if (tag == @field(Tag, name)) return i;
            }
            unreachable;
        }
    }.access;
}

/// What a union starts at when its case `tag` is picked: its DefaultFor(tag) if it has one
fn CaseStart(comptime U: type, comptime tag: std.meta.Tag(U)) U {
    if (@hasDecl(U, "DefaultFor")) return U.DefaultFor(tag);
    return @unionInit(U, @tagName(tag), PayloadDefault(@FieldType(U, @tagName(tag))));
}

/// What a union case starts at when it is picked, without a DefaultFor: the type's `default` if it has one, else its
/// fields' defaults (zero where they have none)
fn PayloadDefault(comptime P: type) P {
    if (P == void) return {};
    switch (@typeInfo(P)) {
        .@"struct", .@"union", .@"enum" => if (@hasDecl(P, "default")) return P.default,
        else => {},
    }
    if (@typeInfo(P) == .@"struct") return std.mem.zeroInit(P, .{});
    return std.mem.zeroes(P);
}

/// One bit of a bit set, as a Bool
/// The most checkboxes a Flags or BitFlags row has
pub const MAX_FLAGS = 64;

//bits kept as an integer, lowest bit first, so on a little endian machine bit i is in byte i / 8
comptime {
    std.debug.assert(@import("builtin").cpu.arch.endian() == .little);
}

/// Reading and writing each bit of a set of bits kept as an integer, by the bit's number
const BIT_ACCESSES = blk: {
    var accesses: [MAX_FLAGS]*const Access = undefined;
    for (&accesses, 0..) |*access, bit| access.* = BitAccess(bit);
    break :blk accesses;
};

fn BitAccess(comptime bit: usize) *const Access {
    return &struct {
        const access = Access{ .Read = Read, .Write = Write };
        const MASK: u8 = 1 << (bit % 8);

        fn Read(field: *anyopaque) Value {
            const bytes: [*]const u8 = @ptrCast(field);
            return .{ .Bool = bytes[bit / 8] & MASK != 0 };
        }

        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Value) anyerror!void {
            const bytes: [*]u8 = @ptrCast(field);
            if (written.Bool) bytes[bit / 8] |= MASK else bytes[bit / 8] &= ~MASK;
        }
    }.access;
}

/// A field shown as `show` writes it, as Text, never written. The text is in a buffer of its own, which the binding
/// system puts on the label as soon as it reads it
fn ReadoutAccess(comptime T: type, comptime show: anytype) *const Access {
    return &struct {
        const access = Access{ .Read = Read, .Write = Write };
        var buffer: [READOUT_LEN]u8 = undefined;

        fn Read(field: *anyopaque) Value {
            const value: *T = @ptrCast(@alignCast(field));
            return .{ .Text = show(value.*, &buffer) };
        }

        fn Write(_: *EngineContext, _: std.mem.Allocator, _: *anyopaque, _: Value) anyerror!void {}
    }.access;
}

/// How a LiveNote is read, from the whole component
fn NoteAccess(comptime T: type, comptime show: fn (*const T) []const u8) *const Access {
    return &struct {
        const access = Access{ .Read = Read, .Write = Write };

        fn Read(component: *anyopaque) Value {
            return .{ .Text = show(@as(*const T, @ptrCast(@alignCast(component)))) };
        }

        fn Write(_: *EngineContext, _: std.mem.Allocator, _: *anyopaque, _: Value) anyerror!void {}
    }.access;
}

/// An optional number's checkbox: whether it has a number. Ticked, it starts at 0
const OPTIONAL_SET = Access{
    .Read = struct {
        fn Read(field: *anyopaque) Value {
            const value: *?f32 = @ptrCast(@alignCast(field));
            return .{ .Bool = value.* != null };
        }
    }.Read,
    .Write = struct {
        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Value) anyerror!void {
            const value: *?f32 = @ptrCast(@alignCast(field));
            if (written.Bool == (value.* != null)) return;
            value.* = if (written.Bool) 0 else null;
        }
    }.Write,
};

/// An optional number's number, 0 while it has none. Only written while it has one
const OPTIONAL_VALUE = Access{
    .Read = struct {
        fn Read(field: *anyopaque) Value {
            const value: *?f32 = @ptrCast(@alignCast(field));
            return .{ .Number = value.* orelse 0 };
        }
    }.Read,
    .Write = struct {
        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Value) anyerror!void {
            const value: *?f32 = @ptrCast(@alignCast(field));
            if (value.* != null) value.* = @floatCast(written.Number);
        }
    }.Write,
};

/// An object field (entity, scene, player, game context), shown as its object's name. Written only by a dropped row of
/// its kind (Ref) or its Clear (a null Ref). With `overlay_only` a scene that isn't an overlay is turned down
fn NameAccess(comptime T: type, comptime overlay_only: bool) *const Access {
    return &struct {
        const access = Access{ .Read = Read, .Write = Write };

        fn Read(field: *anyopaque) Value {
            const object: *T = @ptrCast(@alignCast(field));
            return .{ .Text = NameOf(object.*) };
        }

        fn Write(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Value) anyerror!void {
            const object: *T = @ptrCast(@alignCast(field));
            const ref = switch (written) {
                .Ref => |ref| ref,
                else => return,
            } orelse {
                object.* = .uninit;
                return;
            };
            const dropped: T = switch (T) {
                Entity => if (ref == .entity) ref.entity else return,
                Scene => if (ref == .scene_layer) ref.scene_layer else return,
                Player => if (ref == .player) ref.player else return,
                GameContext => if (ref == .gamecontext) ref.gamecontext else return,
                else => @compileError("Not a reference field type: " ++ @typeName(T)),
            };
            if (comptime overlay_only) {
                if (dropped.GetLayer() != .OverlayLayer) {
                    std.log.warn("Only an overlay scene can go here, not a game layer scene", .{});
                    return;
                }
            }
            object.* = dropped;
        }
    }.access;
}

/// An entity's or scene's name: "None" for none, "Not loaded" for a handle whose object isn't there, up to the first 0 if
/// it was saved with one
fn NameOf(object: anytype) []const u8 {
    if (object.mID == @TypeOf(object).NullObject) return "None";
    if (!object.IsActive()) return "Not loaded";
    const name = (object.GetComponent(NameComponent) orelse return @typeName(@TypeOf(object))).mName.items;
    return name[0 .. std.mem.indexOfScalar(u8, name, 0) orelse name.len];
}

/// Where an enum's value is among its values
fn ChoiceOf(comptime T: type, value: T) ?usize {
    for (std.enums.values(T), 0..) |each, i| {
        if (each == value) return i;
    }
    return null;
}
