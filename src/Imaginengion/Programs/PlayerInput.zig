//! What the player did to a world being played, handed out as part of its tick (GameTick.Tick): the same for a built game
//! (GameProgram) and for the editor's Play (EditorProgram). Goes by the world and the tick's input only, nothing of the
//! program's: the editor's own UI has its input handed out by the editor, outside ticks.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const TickInput = @import("../Inputs/TickInput.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const UIManager = @import("../UI/UIManager.zig");
const WindowEventData = @import("../Events/WindowEventData.zig");
const EventResult = @import("../Events/EventManager.zig").EventResult;
const UIEvent = @import("../Events/UIEventData.zig").EventT;
const PointerEvent = @import("../Events/PointerEventData.zig").EventT;

/// Hands `input` to `world`, in the order it happened: where the pointer is and the buttons and keys, to its action ports
/// and its UI, then what the pointer and the UI made of them to the entities' event scripts. `program` can have
/// SeePointerEvent(event) and SeeUIEvent(event), shown each before its scripts have it
pub fn HandOut(engine_context: *EngineContext, world: *WorldManager, program: anytype, input: *const TickInput) !void {
    const zone = Tracy.ZoneInit("PlayerInput::HandOut", @src());
    defer zone.Deinit();

    //a button going down outside the world (on the editor's own UI) reaches none of its ports
    var over_world = true;
    for (input.mEntries.items) |*entry| switch (entry.*) {
        .Pointer => |pointer| {
            over_world = pointer.mOverGame;
            try world.mPointerSystem.Update(engine_context, pointer.mAt);
        },
        .Event => |*event| try OnEvent(engine_context, world, event, over_world),
        .Taken => |key| if (key._Repeat == 0) {
            _ = try OnButton(engine_context, world, .{ .Key = key._InputCode }, true, .None);
        },
        .Paste => |paste| try world.mUIManager.OnPasted(engine_context, input.TextOf(paste)),
    };

    //what that did to entities: enter, exit, pressed, released, clicked, dragged, dropped. Before game logic, which
    //reacts to it
    var listener = Listener(@TypeOf(program)){ .mWorld = world, .mProgram = program };
    var callback_list: std.DoublyLinkedList = .{};
    var pointer_event_callback = EngineContext.PointerEventCallback{ .mCtx = &listener, .mCallbackFn = @TypeOf(listener).OnPointerEvent };
    callback_list.append(&pointer_event_callback.mNode);
    try world.mPointerEventManager.ProcessCategory(.Pointer, engine_context, callback_list);
    world.mPointerEventManager.ClearCategory(world.Keep(), .Pointer, .ClearRetainingCapacity);
    callback_list = .{};

    //and what the UI did with it: typing, popups
    listener.mScripts.Reset();
    var ui_event_callback = EngineContext.UIEventCallback{ .mCtx = &listener, .mCallbackFn = @TypeOf(listener).OnUIEvent };
    callback_list.append(&ui_event_callback.mNode);
    try world.mUIManager.ProcessUIEvents(engine_context, callback_list);
}

fn Listener(comptime Program: type) type {
    return struct {
        const Self = @This();

        mWorld: *WorldManager,
        mProgram: Program,
        mScripts: ScriptsProcessor.EventScripts = .{},

        fn OnPointerEvent(ctx: *anyopaque, engine_context: *EngineContext, event: *const PointerEvent) anyerror!EventResult {
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (comptime @hasDecl(std.meta.Child(Program), "SeePointerEvent")) self.mProgram.SeePointerEvent(event.*);
            //e.g. a dragged scrollbar scrolls its region
            try self.mWorld.mUIManager.OnPointerEvent(engine_context, event.*);
            try self.mScripts.OnPointerEvent(engine_context, event.*);
            return .Continue;
        }

        fn OnUIEvent(ctx: *anyopaque, engine_context: *EngineContext, event: *const UIEvent) anyerror!EventResult {
            const self: *Self = @ptrCast(@alignCast(ctx));
            switch (event.*) {
                .Entity => |entity_event| {
                    if (comptime @hasDecl(std.meta.Child(Program), "SeeUIEvent")) self.mProgram.SeeUIEvent(entity_event);
                    try self.mScripts.OnUIEvent(engine_context, entity_event);
                },
                else => {},
            }
            return .Continue;
        }
    };
}

fn OnEvent(engine_context: *EngineContext, world: *WorldManager, event: *const WindowEventData.EventT, over_world: bool) !void {
    const pointer = &world.mPointerSystem;
    switch (event.*) {
        .KeyboardPressed => |e| try OnKeyPressed(engine_context, world, e),
        .KeyboardReleased => |e| _ = try OnButton(engine_context, world, .{ .Key = e._InputCode }, false, .All),
        .MousePressed => |e| {
            try pointer.OnPressed(engine_context, e._ButtonCode);
            //what the pointer is over decides whether the UI takes it
            _ = try OnButton(engine_context, world, .{ .Mouse = e._ButtonCode }, true, if (over_world) ActionInput.ClickReach(pointer) else .None);
        },
        .MouseReleased => |e| {
            try pointer.OnReleased(engine_context, e._ButtonCode);
            _ = try OnButton(engine_context, world, .{ .Mouse = e._ButtonCode }, false, .All);
        },
        .MouseClicked => |e| try pointer.OnClicked(engine_context, e._ButtonCode, e._Clicks),
        else => {},
    }
    //and then the UI, which works from what the pointer system made of it: presses, typing, the wheel
    try world.mUIManager.OnInputEvent(engine_context, pointer, event.*);
}

/// The action ports first (ActionInput), then the UI. When the UI takes the key (a text input with the keyboard, the top
/// popup's Escape) it does at its own scene's turn: only the ports in the scenes above hear it, and a link of theirs
/// handing back .Handled keeps it from the UI too
fn OnKeyPressed(engine_context: *EngineContext, world: *WorldManager, e: WindowEventData.KeyboardPressedEvent) !void {
    const ui_manager = &world.mUIManager;
    const key_taker = try engine_context.mSystems.RunSystem(UIManager.FindKeyTaker, engine_context, .{ ui_manager, e._InputCode });
    //before the UI acts on the key (Enter ends a text field's edit). A key held down repeating is the same press
    var result: ScriptsProcessor.ScriptResult = .Continue;
    if (e._Repeat == 0) result = try OnButton(engine_context, world, .{ .Key = e._InputCode }, true, ActionInput.KeyReach(key_taker));
    if (key_taker) |taker| {
        if (result == .Continue) try ui_manager.OnKeyTaken(engine_context, taker, e);
    }
}

fn OnButton(engine_context: *EngineContext, world: *WorldManager, button: ActionInput.Button, down: bool, reach: ActionInput.Reach) !ScriptsProcessor.ScriptResult {
    return try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ world, button, down, reach });
}
