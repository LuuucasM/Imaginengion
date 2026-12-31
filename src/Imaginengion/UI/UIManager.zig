//! A world's UI land: everything about its entities' UI that only the UI uses. Every world has one of its own, so what is
//! open, focused, dragged or scrolled in a game never mixes with the editor's own UI, and goes with its world. Entities stay the drivers of the game and keep what
//! other systems also use (layout, clips, pointer tags); what is UI and nothing else lives here instead, the way the
//! audio manager keeps voices apart from the AudioComponents that start them:
//!   - an ECS of UI elements (UIElement.zig), each the UI side of one entity, which holds the UI-only components
//!     (UIComponents.zig). An entity has one through its UIElementComponent, and its element points back at it
//!   - an event manager for what the UI does (Events/UIEventData.zig)
//!   - the parts that do the UI: typing into text inputs (FocusSystem), popups (PopupSystem), scrolling
//!     (ScrollSystem), number fields (NumberFieldSystem), rectangle pickers (RectPickerSystem), "press a key" boxes
//!     (InputCaptureSystem) and how things look (StyleSystem, out of the current theme, which is the engine's: UITheme.zig)
//!
//! An element is never left without its entity, or shared by two. Every way an entity gets its component goes through
//! Adopt, which hands it a fresh element if it has none and points the element back at it: added in the panel or from
//! code, read from a file, copied from a template (Manager.AddComponent), duplicated (Manager.Duplicate) and copied
//! with its whole world (WorldManager.Copy). The other way round, an element goes with its entity's component: however
//! the component goes (removed, its entity deleted, its world cleared), its Deinit deletes the element, with the world's
//! next deletes (WorldManager.ProcessDeletes).
//!
//! The program running the frame only talks to the UI through here, at these points of the frame:
//!   - OnInputEvent for the input events of what is done to this world, after its pointer system has had them; key presses
//!     go through FindKeyTaker and OnKeyTaken instead, since they are handed out scene by scene
//!   - OnPointerEvent for each of the world's pointer events, then ProcessUIEvents for what the UI did with it all
//!   - Check at the end of each of the world's ticks, for what the UI makes and deletes itself
//!   - UpdateBeforeLayout once game logic has run, and UpdateAfterLayout once layout has, before world transforms: for all
//!     the worlds whose UI is shown at once
//! The keyboard is the one thing worlds share, there being one: a press in one is a press elsewhere for the others, which
//! ends their typing (EditorProgram), and it counts as taken while any of them has it (SyncKeyboardTaken).
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const UIElement = @import("../ECSObjects/UIElement.zig");
const UIComponents = @import("../ECSComponents/UIComponents.zig");
const ElementOwnerComponent = UIComponents.ElementOwnerComponent;
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const UIElementComponent = EntityComponents.UIElementComponent;
const TextComponent = EntityComponents.TextComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const StackPosComponent = @import("../ECSComponents/SComponents.zig").StackPosComponent;
const UIEventData = @import("../Events/UIEventData.zig");
const ECSManager = @import("../ECS/ECSManager.zig").ECSManager;
const EventManager = @import("../Events/EventManager.zig");
const EventResult = EventManager.EventResult;
const Tracy = @import("../Core/Tracy.zig");
const FocusSystem = @import("FocusSystem.zig");
const PopupSystem = @import("PopupSystem.zig");
const ScrollSystem = @import("ScrollSystem.zig");
const StyleSystem = @import("StyleSystem.zig");
const NumberFieldSystem = @import("NumberFieldSystem.zig");
const RectPickerSystem = @import("RectPickerSystem.zig");
const InputCaptureSystem = @import("InputCaptureSystem.zig");
const BindingSystem = @import("BindingSystem.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const StyleComponent = UIComponents.StyleComponent;
const StyleDirtyTag = UIComponents.StyleDirtyTag;
const ScrollComponent = UIComponents.ScrollComponent;
const ScrollStateComponent = UIComponents.ScrollStateComponent;
const WindowEventData = @import("../Events/WindowEventData.zig");
const EntityPointerEvent = @import("../Events/PointerEventData.zig").EntityEvent;
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const ScanCodes = @import("../Inputs/InputEnums.zig").ScanCodes;

const UIManager = @This();

pub const ECSManagerT = ECSManager(UIElement.Type, &UIComponents.ComponentsList, "UIECS");
pub const EventManagerT = EventManager.EventManager(UIEventData);

const Core = @import("../ECSManagers/Manager.zig").Core(UIManager);

pub const empty: UIManager = .{};

mECSManager: ECSManagerT = .empty,
/// What the UI does (focus, typing, popups), and its own end of frame deletes
mEventManager: EventManagerT = .empty,
/// Which text input the keyboard is typing into, and the typing
mFocusSystem: FocusSystem = .empty,
/// Which popups are open, stacked
mPopupSystem: PopupSystem = .empty,
/// The mouse wheel and scrollbars of the elements that scroll
mScrollSystem: ScrollSystem = .empty,
/// How styled elements look
mStyleSystem: StyleSystem = .empty,
/// Dragging and typing number fields, and keeping their text showing their value
mNumberFieldSystem: NumberFieldSystem = .empty,
mRectPickerSystem: RectPickerSystem = .empty,
/// The "press a key" box waiting for an input, and what has been pressed for it
mInputCaptureSystem: InputCaptureSystem = .empty,
/// Widgets tied to fields of objects' components, kept showing them and writing edits back
mBindingSystem: BindingSystem = .empty,
/// The theme every styled element last took its style from, null before the first. Another one, or this one read
/// again after its file changed, restyles everything
mStyledTheme: ?AssetHandle.Type = null,
/// And the one that was laid over it (UITheme.mOver), NullObject for none
mStyledOver: AssetHandle.Type = AssetHandle.NullObject,

/// Part of its world's Init, which makes its ECS known to the systems and transactions layers. `keep_allocator` is the
/// world's Keep
pub fn Init(self: *UIManager, keep_allocator: std.mem.Allocator) !void {
    try self.mECSManager.Init(keep_allocator);
}

pub fn Deinit(self: *UIManager, engine_context: *EngineContext) void {
    const keep_allocator = self.Keep();
    self.mFocusSystem.Deinit(keep_allocator);
    self.mPopupSystem.Deinit(keep_allocator);
    self.mStyleSystem.Deinit(keep_allocator);
    self.mBindingSystem.Deinit(keep_allocator);
    self.mECSManager.Deinit(engine_context);
    self.mEventManager.Deinit(keep_allocator);
}

/// Forgets everything, for a world cleared out: its entities are gone already, and their elements go here
pub fn clearAndFree(self: *UIManager, engine_context: *EngineContext) void {
    self.mFocusSystem.Reset(engine_context);
    self.mInputCaptureSystem.Reset(engine_context);
    self.mPopupSystem.Reset();
    self.mNumberFieldSystem = .empty;
    self.mRectPickerSystem = .empty;
    self.mBindingSystem.Reset();
    self.mStyledTheme = null;
    self.mEventManager.EventsReset(self.Keep(), .ClearAndFree);
    self.mECSManager.clearAndFree(engine_context);
}

/// The world's Keep
pub fn Keep(self: *const UIManager) std.mem.Allocator {
    return self.mECSManager.Keep();
}

/// The world this is the UI of
pub fn World(self: *UIManager) *WorldManager {
    return @fieldParentPtr("mUIManager", self);
}

/// The UI of the world `entity` is in
pub fn Of(entity: Entity) *UIManager {
    return &entity.mManager.mUIManager;
}

pub const SetSyncCallback = Core.SetSyncCallback;
pub const GetComponent = Core.GetComponent;
pub const GetComponentMut = Core.GetComponentMut;
pub const HasComponent = Core.HasComponent;
pub const IsActiveObj = Core.IsActiveObj;
pub const GetGroup = Core.GetGroup;
pub const AddComponent = Core.AddComponent;
pub const RemoveComponent = Core.RemoveComponent;
pub const RemoveComponentSync = Core.RemoveComponentSync;
const DeleteObj = Core.DeleteObj;

//-----------------------------the frame-----------------------------

/// One of the window's input events, once the pointer system has had it, so a press lands on what the pointer is over.
/// A press closes the popups it is outside and moves the keyboard to what it landed on, typed text goes into the text
/// input that has the keyboard, and the wheel scrolls what is under the pointer
pub fn OnInputEvent(self: *UIManager, engine_context: *EngineContext, pointer: *const PointerSystem, event: WindowEventData.EventT) !void {
    const zone = Tracy.ZoneInit("UIManager::OnInputEvent", @src());
    defer zone.Deinit();
    switch (event) {
        .MousePressed => |e| {
            //popups first, so a text input in one that closes ends its edit before the keyboard moves on
            try engine_context.mSystems.RunSystem(PopupSystem.OnPressed, engine_context, .{ &self.mPopupSystem, pointer });
            try engine_context.mSystems.RunSystem(FocusSystem.OnPressed, engine_context, .{ &self.mFocusSystem, pointer, e._ButtonCode });
            try engine_context.mSystems.RunSystem(InputCaptureSystem.OnPressed, engine_context, .{ &self.mInputCaptureSystem, pointer, e._ButtonCode });
        },
        .MouseReleased => |e| try engine_context.mSystems.RunSystem(InputCaptureSystem.OnMouseReleased, engine_context, .{ &self.mInputCaptureSystem, e._ButtonCode }),
        .KeyboardReleased => |e| try engine_context.mSystems.RunSystem(InputCaptureSystem.OnKeyReleased, engine_context, .{ &self.mInputCaptureSystem, e._InputCode }),
        .TextTyped => |e| try engine_context.mSystems.RunSystem(FocusSystem.OnTextTyped, engine_context, .{ &self.mFocusSystem, e.Text() }),
        .MouseScrolled => |e| try engine_context.mSystems.RunSystem(ScrollSystem.OnWheel, engine_context, .{ &self.mScrollSystem, pointer, e._XOffset, e._YOffset }),
        else => {},
    }
}

/// Text was pasted (TickInput): it goes into the text input that has the keyboard, if one does
pub fn OnPasted(self: *UIManager, engine_context: *EngineContext, text: []const u8) !void {
    try engine_context.mSystems.RunSystem(FocusSystem.OnTextTyped, engine_context, .{ &self.mFocusSystem, text });
}

/// Which part of the UI takes a key, and at which turn in its world's scene stack: its scene's place
pub const KeyTaker = struct {
    StackPos: usize,
    Kind: enum {
        /// the text input with the keyboard: every key
        Focus,
        /// the top popup: Escape, which closes it
        Popup,
        /// the "press a key" box waiting for an input: every key
        Capture,
    },
};

/// Whether the UI takes `key`, and at which scene's turn. Keys are handed out scene by scene from the top of the stack:
/// whoever does that runs the scenes above the taker's first, and if none of them kept the key, hands it to OnKeyTaken.
/// The scenes below never hear it. A text input with the keyboard takes every key, the top popup takes Escape; the one
/// whose scene is higher goes first, and in the same scene the text input does, since it has the keyboard
/// A system:
///
///     const taker = try engine_context.mSystems.RunSystem(UIManager.FindKeyTaker, engine_context, .{ ui, key });
pub const FindKeyTaker = struct {
    pub const Name = "FindKeyTaker";

    pub fn Run(_: *EngineContext, self: *const UIManager, key: ScanCodes) ?KeyTaker {
        //a press elsewhere stops a wait, so it never waits while a text input or a popup's Escape is in its way
        if (self.mInputCaptureSystem.WaitingStackPos()) |pos| return .{ .StackPos = pos, .Kind = .Capture };
        const focus_pos = self.mFocusSystem.FocusedStackPos();
        const popup_pos = if (key == .ESCAPE) self.mPopupSystem.TopStackPos() else null;
        if (popup_pos) |pos| {
            if (focus_pos == null or pos > focus_pos.?) return .{ .StackPos = pos, .Kind = .Popup };
        }
        if (focus_pos) |pos| return .{ .StackPos = pos, .Kind = .Focus };
        return null;
    }
};

/// The key reached the UI's turn and nothing above it kept it
pub fn OnKeyTaken(self: *UIManager, engine_context: *EngineContext, taker: KeyTaker, event: WindowEventData.KeyboardPressedEvent) !void {
    const zone = Tracy.ZoneInit("UIManager::OnKeyTaken", @src());
    defer zone.Deinit();
    switch (taker.Kind) {
        .Focus => try engine_context.mSystems.RunSystem(FocusSystem.OnKeyPressed, engine_context, .{ &self.mFocusSystem, event }),
        .Popup => try engine_context.mSystems.RunSystem(PopupSystem.OnEscape, engine_context, .{&self.mPopupSystem}),
        .Capture => try engine_context.mSystems.RunSystem(InputCaptureSystem.OnKeyPressed, engine_context, .{ &self.mInputCaptureSystem, event._InputCode, event._Repeat != 0 }),
    }
}

/// One of the frame's pointer events: a dragged scrollbar scrolls its region, a dragged number field changes its value,
/// a drag on a rectangle picker picks, and a double click can start typing
pub fn OnPointerEvent(self: *UIManager, engine_context: *EngineContext, event: EntityPointerEvent) !void {
    const zone = Tracy.ZoneInit("UIManager::OnPointerEvent", @src());
    defer zone.Deinit();
    //an event before it deleted what this one is for: a click that closed its menu, then the pointer leaving the button.
    //The end of a drag or press still lets go of it
    if (!event.mEntity.IsActive() and event.mEvent != .PointerDragEnd and event.mEvent != .PointerReleased) return;
    try engine_context.mSystems.RunSystem(ScrollSystem.OnPointerEvent, engine_context, .{ &self.mScrollSystem, event });
    try engine_context.mSystems.RunSystem(NumberFieldSystem.OnPointerEvent, engine_context, .{ &self.mNumberFieldSystem, event });
    try engine_context.mSystems.RunSystem(RectPickerSystem.OnPointerEvent, engine_context, .{ &self.mRectPickerSystem, event });
    //a file dropped on an asset field
    try self.mBindingSystem.OnPointerEvent(engine_context, event);
    switch (event.mEvent) {
        .PointerClicked => |e| try engine_context.mSystems.RunSystem(FocusSystem.OnClicked, engine_context, .{ &self.mFocusSystem, event.mEntity, e }),
        else => {},
    }
}

/// Whether the inspector `root` was asked to be built again by a field edit (BindingSystem.TakeRebuild), which it no
/// longer is once this has said so. Not while a number field is being dragged: building it again would take the field
/// out from under the drag, so it waits for the drag to end
pub fn TakeRebuild(self: *UIManager, root: Entity) bool {
    if (self.mNumberFieldSystem.mDragged != null) return false;
    return self.mBindingSystem.TakeRebuild(root);
}

/// Hands out what the UI did this frame (typing, popups, values) to `callback_list`, then empties it. The UI's own
/// parts have each event first (a number field takes the number typed into it), and what they send in turn is handed
/// out in the same pass
pub fn ProcessUIEvents(self: *UIManager, engine_context: *EngineContext, callback_list: std.DoublyLinkedList) !void {
    const zone = Tracy.ZoneInit("UIManager::ProcessUIEvents", @src());
    defer zone.Deinit();
    var own_callback = EventManagerT.MakeCallback(UIManager, OnOwnUIEvent, self);
    var callbacks = callback_list;
    callbacks.prepend(&own_callback.mNode);
    try self.mEventManager.ProcessCategory(.UI, engine_context, callbacks);
    self.mEventManager.ClearCategory(self.Keep(), .UI, .ClearRetainingCapacity);
}

fn OnOwnUIEvent(self: *UIManager, engine_context: *EngineContext, event: *const UIEventData.EventT) !EventResult {
    const entity_event = switch (event.*) {
        .Entity => |e| e,
        else => return .Continue,
    };
    try engine_context.mSystems.RunSystem(NumberFieldSystem.OnUIEvent, engine_context, .{ &self.mNumberFieldSystem, entity_event });
    try self.mBindingSystem.OnUIEvent(engine_context, entity_event);
    return .Continue;
}

/// Whether something in this world is being typed into, or waits for a key
pub fn HasKeyboard(self: *const UIManager) bool {
    return self.mFocusSystem.Focused() != null or self.mInputCaptureSystem.Waiting() != null;
}

/// Whether a text input has the keyboard, in any world
pub fn IsTyping(engine_context: *EngineContext) bool {
    for (engine_context.Worlds()) |world| {
        if (world.mUIManager.mFocusSystem.Focused() != null) return true;
    }
    return false;
}

/// The input manager told whether the UI has the keyboard, in any world, after one got it or gave it back: while it has,
/// a key reads as not pressed (InputManager.IsKeyPressed)
pub fn SyncKeyboardTaken(engine_context: *EngineContext) void {
    engine_context.mInputManager.mKeyboardTaken = for (engine_context.Worlds()) |world| {
        if (world.mUIManager.HasKeyboard()) break true;
    } else false;
}

/// What is open, typed into and waited for lets go of what has gone, and what the UI makes for itself is made and deleted:
/// the caret of the text input with the keyboard and the thumbs of what scrolls, both hidden until UpdateAfterLayout has
/// placed them. All of it here, at the end of each tick of a played world (GameTick.Tick) and as its game starts: what is
/// made or deleted takes an id or frees one, which has to come out the same whatever the frame rate and the window's size.
/// The editor's own UI, which has no ticks, each pass before layout
pub fn Check(self: *UIManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("UIManager::Check", @src());
    defer zone.Deinit();
    const systems = &engine_context.mSystems;
    try systems.RunSystem(InputCaptureSystem.Check, engine_context, .{&self.mInputCaptureSystem});
    //popups before the text input: one closing ends the edit in it
    try systems.RunSystem(PopupSystem.Check, engine_context, .{&self.mPopupSystem});
    try systems.RunSystem(FocusSystem.Check, engine_context, .{&self.mFocusSystem});
    try systems.RunSystem(ScrollSystem.Check, engine_context, .{self});
    //the elements of what went here, not after the tick
    try self.ProcessDeletes(engine_context);
}

/// Whether `entity` is one the UI made for itself (Check): a caret or a scrollbar's thumb. Nobody else's to save or copy, and
/// where it is and whether it shows goes by the window's size
pub fn IsPart(entity: Entity) bool {
    if (Of(entity).mFocusSystem.mCaretEntity) |caret| {
        if (caret.Eq(entity)) return true;
    }
    const parent = entity.GetParent() orelse return false;
    const state = GetUIComponent(parent, ScrollStateComponent) orelse return false;
    for ([_]?Entity{ state.mThumbX, state.mThumbY }) |thumb| {
        if (thumb != null and thumb.?.Eq(entity)) return true;
    }
    return false;
}

/// Once a frame, after game logic and before layout (a font or a text can change sizes), for `worlds`, the ones being used
/// or worked on: the styled elements marked dirty take their style out of the current theme (all of them when the theme is
/// new), and every number field shows its value
pub fn UpdateBeforeLayout(engine_context: *EngineContext, worlds: []const *WorldManager) !void {
    const zone = Tracy.ZoneInit("UIManager::UpdateBeforeLayout", @src());
    defer zone.Deinit();
    const systems = &engine_context.mSystems;
    for (worlds) |world| {
        const self = &world.mUIManager;
        //fields' values onto their widgets first, which the number fields then show
        try systems.RunSystem(BindingSystem.Update, engine_context, .{&self.mBindingSystem});
        try systems.RunSystem(NumberFieldSystem.Update, engine_context, .{&self.mNumberFieldSystem});
    }

    //which themes were read again is asked for every world before the first styling reads them in
    const ui_theme = &engine_context.mUITheme;
    //not loaded before Current: read for the first time, or again after its file changed
    const was_loaded = ui_theme.IsLoaded(engine_context);
    const was_over_loaded = ui_theme.IsOverLoaded(engine_context);
    for (worlds) |world| {
        const self = &world.mUIManager;
        if (!was_loaded or self.mStyleSystem.ThemesReread(engine_context)) self.mStyledTheme = null;
    }
    //read in before the current theme is asked for: reading one can move the others
    _ = ui_theme.CurrentOver(engine_context);
    const theme = ui_theme.Current(engine_context) orelse return;
    const over_theme = ui_theme.CurrentOver(engine_context);
    const plain_texture = ui_theme.PlainTexture(engine_context);
    for (worlds) |world| {
        const self = &world.mUIManager;
        const over = if (world == &engine_context.mEditorWorld) over_theme else null;
        const over_id = if (over != null) ui_theme.mOver.mID else AssetHandle.NullObject;
        const restyle_all = self.mStyledTheme != ui_theme.mTheme.mID or self.mStyledOver != over_id or (over != null and !was_over_loaded);
        //another theme may have the styles the last one missed
        if (restyle_all) self.mStyleSystem.ClearWarnings(self.Keep());
        self.mStyledTheme = ui_theme.mTheme.mID;
        self.mStyledOver = over_id;
        try systems.RunSystem(StyleSystem.Update, engine_context, .{ &self.mStyleSystem, theme, over, plain_texture, restyle_all });
    }
}

/// Once a frame, after layout and before world transforms, for `worlds`, the ones whose UI is in use (the world being
/// played, the editor's own): open popups are placed against what opened them, scrollbars put where their regions are
/// scrolled to, and the caret where the laid out text puts it
pub fn UpdateAfterLayout(engine_context: *EngineContext, worlds: []const *WorldManager) !void {
    const zone = Tracy.ZoneInit("UIManager::UpdateAfterLayout", @src());
    defer zone.Deinit();
    for (worlds) |world| {
        const self = &world.mUIManager;
        try engine_context.mSystems.RunSystem(PopupSystem.Update, engine_context, .{&self.mPopupSystem});
        try engine_context.mSystems.RunSystem(ScrollSystem.Update, engine_context, .{self});
        try engine_context.mSystems.RunSystem(FocusSystem.Update, engine_context, .{&self.mFocusSystem});
    }
    SyncTextInput(engine_context);
}

/// The window's typed text on while a text input has the keyboard, and off again once none does. Only here: a script calls
/// into its own copy of the engine, which can't reach the window's library
fn SyncTextInput(engine_context: *EngineContext) void {
    const input_manager = &engine_context.mInputManager;
    const typing = IsTyping(engine_context);
    if (typing == input_manager.mTextInputOn) return;
    if (typing) engine_context.mAppWindow.StartTextInput() else engine_context.mAppWindow.StopTextInput();
    input_manager.mTextInputOn = typing;
}

//------------------------------elements------------------------------

/// The manager an object of type obj_t is kept in. Lets code written for any object type reach this one the same way
pub fn GetManager(self: *UIManager, comptime obj_t: type) *UIManager {
    comptime std.debug.assert(obj_t == UIElement);
    return self;
}

/// A new element with no components of its own and no entity yet. Usually made through Adopt instead
pub fn NewElement(self: *UIManager, engine_context: *EngineContext) !UIElement {
    const element_id = try self.mECSManager.CreateEntity();
    //not AddComponentSync: an element made inside a system that reads owners (a scrollbar's, during the scroll pass)
    //would move what that system holds. Waiting is still readable, so Adopt can set the owner straight away
    _ = try self.mECSManager.AddComponent(engine_context, element_id, ElementOwnerComponent{});
    return .{ .mID = element_id, .mManager = self };
}

/// A new element with copies of `original`'s settings (its saved components), for a copied entity. A fresh, empty one
/// if there is no original
pub fn CopyElement(self: *UIManager, engine_context: *EngineContext, original: UIElement) !UIElement {
    const copy = try self.NewElement(engine_context);
    errdefer copy.Delete(engine_context) catch {};
    if (!original.IsActive()) return copy;
    inline for (UIComponents.SerializeList) |component_type| {
        if (original.GetComponent(component_type)) |component| {
            const value = if (@hasDecl(component_type, "Clone")) try component.Clone(engine_context, copy.KeepFor(component_type)) else component.*;
            _ = try copy.AddComponent(engine_context, value);
        }
    }
    return copy;
}

/// Deletes an element with its world's next deletes
pub fn DeleteElement(self: *UIManager, engine_context: *EngineContext, element: UIElement) !void {
    try DeleteObj(self, engine_context, element.mID);
}

/// Makes `owner`, an entity of this world, the one its UIElementComponent's element belongs to, first giving it an element
/// if it has none: a new one, or for a copied component a copy of the original's, which can be in another world (a
/// template's). Every way an entity gets the component ends here
pub fn Adopt(self: *UIManager, engine_context: *EngineContext, owner: Entity) !void {
    const component = owner.GetComponentMut(UIElementComponent) orelse return;
    //a new element goes in this manager's ECS, so the entity's component stays where it is
    if (!component.mElement.IsActive()) component.mElement = try self.CopyElement(engine_context, component.mCopyOf);
    component.mCopyOf = .uninit;
    const element = component.mElement;
    element.GetComponentMut(ElementOwnerComponent).?.mOwner = owner;
    //styled for the entity it now belongs to: one read from a file or copied hasn't been yet
    try self.MarkElementStyleDirty(engine_context, element);
    //what its components point at is in its entity's world: a copied world's ids carry over, so only the world changes
    if (element.GetComponentMut(UIComponents.PopupRefComponent)) |popup_ref| {
        if (popup_ref.mPopup.IsIDValid()) popup_ref.mPopup.mManager = owner.mManager;
    }
}

/// Adopt for every entity in this world, for one that has just been copied from another: its components still have to get
/// their own copy of the original's element
pub fn AdoptAll(self: *UIManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("UIManager::AdoptAll", @src());
    defer zone.Deinit();
    const world = self.World();
    const entity_ids = try world.GetEntityGroup(world.Scratch(), .{ .Component = UIElementComponent });
    for (entity_ids.items) |entity_id| try self.Adopt(engine_context, world.GetEntity(entity_id));
}

/// The UI element of an entity, null if it has none
pub fn ElementOf(entity: Entity) ?UIElement {
    const component = entity.GetComponent(UIElementComponent) orelse return null;
    return if (component.mElement.IsActive()) component.mElement else null;
}

/// One of an entity's UI components (UIComponents.zig), from its element. Null if it has no element, or its element
/// hasn't that component
pub fn GetUIComponent(entity: Entity, comptime component_type: type) ?*const component_type {
    const element = ElementOf(entity) orelse return null;
    return element.GetComponent(component_type);
}

/// GetUIComponent for changing it
pub fn GetUIComponentMut(entity: Entity, comptime component_type: type) ?*component_type {
    const element = ElementOf(entity) orelse return null;
    return element.GetComponentMut(component_type);
}

pub fn HasUIComponent(entity: Entity, comptime component_type: type) bool {
    const element = ElementOf(entity) orelse return false;
    return element.HasComponent(component_type);
}

/// Queues `event` for `entity`'s UI event scripts, and whatever else hears the UI's events
pub fn Send(self: *UIManager, engine_context: *EngineContext, entity: Entity, event: UIEventData.UIEvent) !void {
    //sent from a hook, it waits for the hook to be kept: one that fails never sent it
    if (engine_context.mTransactions.OpenTransaction()) |transaction| {
        try transaction.OnCommit(HeldUIEvent{ .mManager = self, .mEntity = entity, .mEvent = event }, HeldUIEvent.Send);
        return;
    }
    try self.mEventManager.Insert(self.Keep(), .UI, .{ .Entity = .{ .mEntity = entity, .mEvent = event } });
}

/// A UI event sent inside a transaction, waiting for it to be kept (Send)
const HeldUIEvent = struct {
    mManager: *UIManager,
    mEntity: Entity,
    mEvent: UIEventData.UIEvent,

    fn Send(_: *EngineContext, self: *HeldUIEvent) void {
        self.mManager.mEventManager.Insert(self.mManager.Keep(), .UI, .{ .Entity = .{ .mEntity = self.mEntity, .mEvent = self.mEvent } }) catch |err| {
            std.log.err("A UI event a kept transaction sent was lost: {s}", .{@errorName(err)});
        };
    }
};

/// One `kind` of UI event, about `target`, to it and to everything it is inside. For the events that are only a
/// target (ValueChanged, TextChanged, ...)
pub fn SendToChain(self: *UIManager, engine_context: *EngineContext, target: Entity, comptime kind: std.meta.Tag(UIEventData.UIEvent)) !void {
    try self.SendEventToChain(engine_context, target, @unionInit(UIEventData.UIEvent, @tagName(kind), .{ .mTarget = target }));
}

/// `event` to `target` and to everything it is inside. Nothing for a target that is gone
pub fn SendEventToChain(self: *UIManager, engine_context: *EngineContext, target: Entity, event: UIEventData.UIEvent) !void {
    if (!target.IsActive()) return;
    var current: ?Entity = target;
    while (current) |entity| : (current = entity.GetParent()) try self.Send(engine_context, entity, event);
}

/// Where `entity`'s scene sits in the scene stack, which is its turn at key events. 0 for a scene with no place in it
pub fn StackPosOf(entity: Entity) usize {
    const scene = entity.GetComponent(EntitySceneComponent).?.mScene;
    const stack_pos = scene.GetComponent(StackPosComponent) orelse return 0;
    return stack_pos.mPosition;
}

/// A UI element and the entity it belongs to
pub const Owned = struct {
    Element: UIElement,
    Owner: Entity,
};

/// The UI elements with a `component_type` and the entities they belong to, skipping elements no entity has taken yet
/// and entities that are gone:
///
///     var elements = try ui.Elements(engine_context.Scratch(), ScrollComponent);
///     while (elements.Next()) |owned| ...
pub fn Elements(self: *UIManager, scratch_allocator: std.mem.Allocator, comptime component_type: type) !ElementIterator {
    const element_ids = try self.GetGroup(scratch_allocator, .{ .Component = component_type });
    return .{ .mManager = self, .mIDs = element_ids.items };
}

pub const ElementIterator = struct {
    mManager: *UIManager,
    mIDs: []const UIElement.Type,
    mIndex: usize = 0,

    pub fn Next(self: *ElementIterator) ?Owned {
        while (self.mIndex < self.mIDs.len) {
            const element = UIElement{ .mID = self.mIDs[self.mIndex], .mManager = self.mManager };
            self.mIndex += 1;
            const owner = element.GetOwner();
            if (!owner.IsActive()) continue;
            return .{ .Element = element, .Owner = owner };
        }
        return null;
    }
};

/// The entity showing an entity's text: the entity itself if it has a TextComponent, otherwise its first child that
/// does. A number field's value, a button's or a row's label
pub fn LabelOf(entity: Entity) ?Entity {
    if (entity.HasComponent(TextComponent)) return entity;
    var children = entity.GetIterator(.Child);
    while (children.next()) |child| {
        if (child.HasComponent(TextComponent)) return child;
    }
    return null;
}

/// Gives `entity` the style called `style_name`, and a UI element to hold it if it has none
pub fn Style(engine_context: *EngineContext, entity: Entity, style_name: []const u8) !void {
    if (!entity.HasComponent(UIElementComponent)) _ = try entity.AddComponent(engine_context, UIElementComponent{});
    const element = ElementOf(entity).?;
    //the style's name is its array's, which frees it
    const keep_allocator = element.KeepFor(UIComponents.StyleComponent);
    var style = try UIComponents.StyleComponent.Init(keep_allocator, style_name);
    errdefer style.Deinit(engine_context, keep_allocator);
    if (element.GetComponentMut(UIComponents.StyleComponent)) |existing| {
        existing.Deinit(engine_context, keep_allocator);
        existing.* = style;
        try element.mManager.MarkElementStyleDirty(engine_context, element);
    } else {
        _ = try element.AddComponent(engine_context, style);
    }
}

/// Everything in `root`'s tree that has a style takes it once, at the next style pass, and is then no longer styled:
/// its colors, corners and font are its own from then on, kept as they are set and saved. For UI made in a game,
/// which has no theme: only the editor's own UI follows one
pub fn StyleOnce(root: Entity) void {
    if (GetUIComponentMut(root, StyleComponent)) |style| style.mOnce = true;
    var children = root.GetIterator(.Child);
    while (children.next()) |child| StyleOnce(child);
}

/// Called by Manager.AddComponent for every component an element gets: one that scrolls gets somewhere to keep how far
/// it is scrolled
pub fn OnElementComponentAdded(self: *UIManager, engine_context: *EngineContext, element_id: UIElement.Type, component_ind: usize) !void {
    if (component_ind == ECSManagerT.ComponentInd(ScrollComponent) and !self.mECSManager.HasComponent(ScrollStateComponent, element_id)) {
        _ = try self.mECSManager.AddComponent(engine_context, element_id, ScrollStateComponent{});
    }
    if (component_ind == ECSManagerT.ComponentInd(StyleComponent)) try self.MarkElementStyleDirty(engine_context, .{ .mID = element_id, .mManager = self });
}

/// Asks for `entity` to take its style again at the next style pass, because something its style depends on changed:
/// its state (hovered, pressed, focused, selected, disabled) or a part the style colors. Nothing for an entity that
/// isn't styled. Called from Manager.AddComponent and RemoveComponent, which every change of those goes through
pub fn MarkStyleDirty(self: *UIManager, engine_context: *EngineContext, entity: Entity) !void {
    const element = ElementOf(entity) orelse return;
    try self.MarkElementStyleDirty(engine_context, element);
}

/// MarkStyleDirty for `entity` and everything inside it, for a change they all show: disabling it disables them too
pub fn MarkStyleDirtyTree(self: *UIManager, engine_context: *EngineContext, entity: Entity) !void {
    try self.MarkStyleDirty(engine_context, entity);
    var children = entity.GetIterator(.Child);
    while (children.next()) |child| try self.MarkStyleDirtyTree(engine_context, child);
}

/// The element's StyleDirtyTag, if it is styled and hasn't one already
pub fn MarkElementStyleDirty(self: *UIManager, engine_context: *EngineContext, element: UIElement) !void {
    if (!self.mECSManager.HasComponent(StyleComponent, element.mID)) return;
    if (self.mECSManager.HasComponent(StyleDirtyTag, element.mID)) return;
    _ = try self.mECSManager.AddComponentSync(engine_context, element.mID, StyleDirtyTag{});
}

/// Asks for every entity that takes its style from the theme file `theme_id` to take it again: what is in the theme was
/// changed while it is loaded (the theme window)
pub fn MarkThemeDirty(self: *UIManager, engine_context: *EngineContext, theme_id: AssetHandle.Type) !void {
    const ui_theme = &engine_context.mUITheme;
    const styled = try self.GetGroup(engine_context.Scratch(), .{ .Component = StyleComponent });
    for (styled.items) |element_id| {
        const element = UIElement{ .mID = element_id, .mManager = self };
        const theme = element.GetComponent(StyleComponent).?.mTheme;
        const uses = if (theme.IsIDValid()) theme.mID == theme_id else ui_theme.mTheme.mID == theme_id or ui_theme.mOver.mID == theme_id;
        if (uses) try self.MarkElementStyleDirty(engine_context, element);
    }
}

/// Deletes the elements asked to be deleted, among them those whose UIElementComponent went (see
/// UIElementComponent.Deinit): the last of its world's deletes (WorldManager.ProcessDeletes)
pub fn ProcessDeletes(self: *UIManager, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("UIManager::ProcessDeletes", @src());
    defer zone.Deinit();

    var callback_list: std.DoublyLinkedList = .{};
    var callback = EventManagerT.EventCallback{
        .mCtx = self,
        .mCallbackFn = struct {
            fn thunk(ctx: *anyopaque, ec: *EngineContext, event: *const UIEventData.EventT) anyerror!EventResult {
                return @as(*UIManager, @ptrCast(@alignCast(ctx))).OnManagerEvents(ec, event.*);
            }
        }.thunk,
    };
    callback_list.append(&callback.mNode);
    try self.mEventManager.ProcessCategory(.EndOfFrame, engine_context, callback_list);
    self.mEventManager.ClearCategory(self.Keep(), .EndOfFrame, .ClearRetainingCapacity);

    try self.mECSManager.ProcessEvents(engine_context);
}

fn OnManagerEvents(self: *UIManager, engine_context: *EngineContext, event: UIEventData.EventT) anyerror!EventResult {
    switch (event) {
        .DestroyUIElement => |e| {
            if (self.mECSManager.IsActiveEntity(e.Element.mID)) try self.mECSManager.DestroyEntity(engine_context, e.Element.mID);
        },
        else => {},
    }
    return .Continue;
}
