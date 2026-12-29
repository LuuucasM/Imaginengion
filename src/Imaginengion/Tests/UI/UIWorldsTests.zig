//! Every world has UI land and a pointer of its own (WorldManager.mUIManager, mPointerSystem): what is open, typed into, hovered
//! and held in a game being played and in the editor's own UI never mixes, while the one keyboard is shared. Input reaches the
//! played world the way its tick hands it out (Programs/PlayerInput.zig). No window or GPU. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const WorldHash = @import("../../Core/WorldHash.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const PlayerInput = @import("../../Programs/PlayerInput.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const PopupSystem = @import("../../UI/PopupSystem.zig");
const ScrollSystem = @import("../../UI/ScrollSystem.zig");
const FocusSystem = @import("../../UI/FocusSystem.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const ScanCodes = @import("../../Inputs/InputEnums.zig").ScanCodes;
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const PointerEvent = @import("../../Events/PointerEventData.zig").EventT;
const UIManager = @import("../../UI/UIManager.zig");

const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const PlayerComponents = @import("../../ECSComponents/PComponents.zig");
const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const UIElementComponent = EntityComponents.UIElementComponent;
const TextComponent = EntityComponents.TextComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const HoveredTag = EntityComponents.HoveredTag;

/// The UI of one world: a button, a menu it opens and a text field, none of them inside another
const UI = struct {
    mWorld: *WorldManager,
    mButton: Entity,
    mMenu: Entity,
    mField: Entity,

    fn Init(engine_context: *EngineContext, world: *WorldManager) !UI {
        const scene = try world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        const self = UI{
            .mWorld = world,
            .mButton = try scene.CreateEntity(engine_context, Entity.DefaultConfig),
            .mMenu = try scene.CreateEntity(engine_context, Entity.DefaultConfig),
            .mField = try scene.CreateEntity(engine_context, Entity.DefaultConfig),
        };
        for ([_]Entity{ self.mButton, self.mMenu, self.mField }) |entity| _ = try entity.AddComponent(engine_context, UIElementComponent{});
        _ = try UIManager.ElementOf(self.mMenu).?.AddComponent(engine_context, UIComponents.PopupComponent{});
        _ = try self.mMenu.AddComponent(engine_context, LayoutComponent{ .mCollapsed = true });
        _ = try self.mField.AddComponent(engine_context, TextComponent{});
        _ = try UIManager.ElementOf(self.mField).?.AddComponent(engine_context, UIComponents.TextInputComponent{});
        return self;
    }

    fn Open(self: UI, engine_context: *EngineContext) !void {
        try self.mWorld.mUIManager.mPopupSystem.Open(engine_context, self.mMenu, .{ .Opener = self.mButton });
    }

    fn IsOpen(self: UI) bool {
        return self.mWorld.mUIManager.mPopupSystem.IsOpen(self.mMenu);
    }

    fn Type(self: UI, engine_context: *EngineContext) !void {
        try std.testing.expect(try self.mWorld.mUIManager.mFocusSystem.Focus(engine_context, self.mField));
    }

    fn IsTyping(self: UI) bool {
        return self.mWorld.mUIManager.mFocusSystem.Focused() != null;
    }

    fn Text(self: UI) []const u8 {
        return self.mField.GetComponent(TextComponent).?.mText.items;
    }
};

/// The editor's own UI and the game's being played, and the input of the game's next tick
const TestWorlds = struct {
    mEngineContext: *EngineContext,
    mEditor: UI,
    mGame: UI,
    mInput: TickInput = .empty,
    /// How many pointer events of the played game the program was shown (PlayerInput)
    mSeen: usize = 0,

    fn Init() !*TestWorlds {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        //UUIDs go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mSimulateWorld.Init(engine_context);
        const self = try std.heap.page_allocator.create(TestWorlds);
        self.* = .{
            .mEngineContext = engine_context,
            .mEditor = try UI.Init(engine_context, &engine_context.mEditorWorld),
            .mGame = try UI.Init(engine_context, &engine_context.mSimulateWorld),
        };
        return self;
    }

    fn Deinit(self: *TestWorlds) void {
        const engine_context = self.mEngineContext;
        self.mInput.Deinit(engine_context.Keep());
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn SeePointerEvent(self: *TestWorlds, _: PointerEvent) void {
        self.mSeen += 1;
    }

    fn Add(self: *TestWorlds, entry: TickInput.Entry) !void {
        try self.mInput.mEntries.append(self.mEngineContext.Keep(), entry);
    }

    /// The pointer over `target` in the game, or over the editor's UI for null
    fn PointAt(self: *TestWorlds, target: ?Entity) !void {
        try self.Add(.{ .Pointer = .{ .mAt = .{ .Target = target }, .mOverGame = target != null } });
    }

    fn Press(self: *TestWorlds) !void {
        try self.Add(.{ .Event = .{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } } });
        try self.Add(.{ .Event = .{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } } });
    }

    /// It stands in for the program too (GameTick.Tick)
    pub fn HandOutInput(self: *TestWorlds, engine_context: *EngineContext, input: *const TickInput) !void {
        try PlayerInput.HandOut(engine_context, self.mGame.mWorld, self, input);
    }

    pub fn IsPlaying(_: *const TestWorlds) bool {
        return true;
    }

    /// One tick of the game, then a frame drawn after it, which mustn't make or delete anything
    fn TickAndFrame(self: *TestWorlds) !void {
        const engine_context = self.mEngineContext;
        const world = self.mGame.mWorld;
        try GameTick.Tick(.Simulate, engine_context, self, &self.mInput);
        self.mInput.Clear();
        const after_tick = try WorldHash.HashIDs(engine_context.Scratch(), world);
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{world});
        try engine_context.mSystems.RunSystem(PopupSystem.Update, engine_context, .{&world.mUIManager.mPopupSystem});
        try engine_context.mSystems.RunSystem(ScrollSystem.Update, engine_context, .{&world.mUIManager});
        try engine_context.mSystems.RunSystem(FocusSystem.Update, engine_context, .{&world.mUIManager.mFocusSystem});
        try world.ProcessDeletes(engine_context);
        try std.testing.expectEqual(after_tick, try WorldHash.HashIDs(engine_context.Scratch(), world));
    }

    /// The game's tick takes the input
    fn HandOut(self: *TestWorlds) !void {
        defer self.mInput.Clear();
        try PlayerInput.HandOut(self.mEngineContext, self.mGame.mWorld, self, &self.mInput);
    }
};

test "a menu opened in one world leaves the other world's open, and so does closing it" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    try worlds.mEditor.Open(engine_context);
    try worlds.mGame.Open(engine_context);
    try std.testing.expect(worlds.mEditor.IsOpen() and worlds.mGame.IsOpen());

    try worlds.mGame.mWorld.mUIManager.mPopupSystem.CloseAll(engine_context);
    try std.testing.expect(worlds.mEditor.IsOpen() and !worlds.mGame.IsOpen());
}

test "the keyboard counts as taken until no world has it" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const input_manager = &engine_context.mInputManager;

    try worlds.mEditor.Type(engine_context);
    try worlds.mGame.Type(engine_context);
    try std.testing.expect(input_manager.mKeyboardTaken);
    //the game's ends, as it does a tick after a press on the editor's field: the editor's typing goes on
    try worlds.mGame.mWorld.mUIManager.mFocusSystem.EndEdit(engine_context, .Submit);
    try std.testing.expect(worlds.mEditor.IsTyping() and input_manager.mKeyboardTaken);
    try worlds.mEditor.mWorld.mUIManager.mFocusSystem.EndEdit(engine_context, .Submit);
    try std.testing.expect(!input_manager.mKeyboardTaken);
}

test "clearing a played world takes its UI along and leaves the editor's" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    for ([_]UI{ worlds.mEditor, worlds.mGame }) |ui| {
        try ui.Open(engine_context);
        try ui.Type(engine_context);
        try ui.mWorld.mPointerSystem.Update(engine_context, .{ .Target = ui.mButton });
        try ui.mWorld.mPointerSystem.OnPressed(engine_context, .BUTTON_LEFT);
    }

    engine_context.mSimulateWorld.clearAndFree(engine_context, .All);
    const game = &engine_context.mSimulateWorld;
    try std.testing.expectEqual(@as(usize, 0), game.mUIManager.mPopupSystem.OpenPopups().len);
    try std.testing.expect(!worlds.mGame.IsTyping() and !game.mPointerSystem.IsHolding());
    try std.testing.expectEqual(@as(usize, 0), game.mUIManager.mECSManager.NumWithComponent(UIComponents.ElementOwnerComponent));

    try std.testing.expect(worlds.mEditor.IsOpen() and worlds.mEditor.IsTyping());
    try std.testing.expect(worlds.mEditor.mWorld.mPointerSystem.IsHolding());
    try std.testing.expect(engine_context.mInputManager.mKeyboardTaken);
}

test "a tick's input reaches the played world's UI and never the editor's" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    try worlds.mEditor.Open(engine_context);

    try worlds.PointAt(worlds.mGame.mField);
    try worlds.Press();
    try worlds.mInput.AddPaste(engine_context.Keep(), "pasted");
    try worlds.HandOut();
    try std.testing.expect(worlds.mGame.mField.HasComponent(HoveredTag));
    try std.testing.expect(worlds.mGame.IsTyping() and !worlds.mEditor.IsTyping());
    try std.testing.expectEqualStrings("pasted", worlds.mGame.Text());
    try std.testing.expectEqualStrings("", worlds.mEditor.Text());
    //a press in the game isn't one in the editor's UI: that gets its own from the editor
    try std.testing.expect(worlds.mEditor.IsOpen());
    try std.testing.expect(worlds.mSeen > 0);
}

test "a press on the editor's UI is one on nothing in the game: its menu closes and its typing ends" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;

    try worlds.PointAt(worlds.mGame.mButton);
    try worlds.HandOut();
    try worlds.mGame.Open(engine_context);
    try worlds.mGame.Type(engine_context);

    try worlds.PointAt(null);
    try worlds.Press();
    try worlds.HandOut();
    try std.testing.expect(!worlds.mGame.mButton.HasComponent(HoveredTag));
    try std.testing.expect(!worlds.mGame.IsOpen() and !worlds.mGame.IsTyping());
}

test "a key the editor took is held in the game but presses none of its ports" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const world = worlds.mGame.mWorld;

    const player = try world.CreatePlayer(engine_context, Player.DefaultConfig);
    const port = try player.CreateChild(engine_context, .Entity, Player.DefaultConfig);
    _ = try port.AddComponent(engine_context, ActionComponent{ .mAction = .FromNames(.uninit, "Actions", "Jump") });
    const control = try player.CreateChild(engine_context, .Entity, Player.DefaultConfig);
    _ = try control.AddComponent(engine_context, PlayerComponents.ControlComponent{
        .mAction = .FromNames(.uninit, "Actions", "Jump"),
        .mInput = ControlInput.Of(.{ .Key = .SPACE }, &.{}),
    });

    try worlds.Add(.{ .Taken = .{ ._InputCode = .SPACE, ._Repeat = 0 } });
    try worlds.HandOut();
    try std.testing.expectEqual(@as(usize, 0), world.mActionInput.Changed().len);
    try std.testing.expect(world.mActionInput.mKeysHeld.isSet(@backingInt(ScanCodes.SPACE)));
    try worlds.Add(.{ .Event = .{ .KeyboardReleased = .{ ._InputCode = .SPACE } } });
    try worlds.HandOut();

    //the same key, the game's this time
    try worlds.Add(.{ .Event = .{ .KeyboardPressed = .{ ._InputCode = .SPACE, ._Repeat = 0 } } });
    try worlds.HandOut();
    try std.testing.expectEqual(@as(usize, 1), world.mActionInput.Changed().len);
}

test "an open menu and a text field being typed into are part of what a world is compared by" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const scratch_allocator = engine_context.Scratch();
    const world = worlds.mGame.mWorld;

    const before = CountUI(try WorldHash.Gather(scratch_allocator, world));
    try worlds.mGame.Open(engine_context);
    try worlds.mGame.Type(engine_context);
    //the menu, the field, its caret and the text it had
    try std.testing.expectEqual(before + 4, CountUI(try WorldHash.Gather(scratch_allocator, world)));
    //the editor's never are
    try worlds.mEditor.Open(engine_context);
    try std.testing.expectEqual(before + 4, CountUI(try WorldHash.Gather(scratch_allocator, world)));
}

/// Typing into a field, then deleting it, beside a list `height` high with 100 of rows in it: the id the game's next object gets
fn NextIDWithList(height: f32) !struct { ID: Entity.Type, Shown: bool } {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const scene = worlds.mGame.mButton.GetComponent(EntityComponents.EntitySceneComponent).?.mScene;
    scene.GetComponentMut(@import("../../ECSComponents/SComponents.zig").SceneComponent).?.mLayoutArea = .{ .x = 1920, .y = 1080 };
    const list = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try list.AddComponent(engine_context, LayoutComponent{ .mWidth = .{ .Fixed = 50 }, .mHeight = .{ .Fixed = height }, .mArrange = .Column });
    _ = try list.AddComponent(engine_context, UIElementComponent{});
    _ = try UIManager.ElementOf(list).?.AddComponent(engine_context, UIComponents.ScrollComponent{ .mScroll = .Vertical });
    const row = try list.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try row.AddComponent(engine_context, LayoutComponent{ .mWidth = .{ .Fixed = 50 }, .mHeight = .{ .Fixed = 100 } });

    try worlds.TickAndFrame();
    const thumb = UIManager.GetUIComponent(list, UIComponents.ScrollStateComponent).?.mThumbY.?;
    const shown = thumb.GetComponent(EntityComponents.SurfaceComponent).?.mShouldRender;
    try std.testing.expect(UIManager.IsPart(thumb) and !UIManager.IsPart(row));

    //pressed in its tick, the field has its caret by the end of it
    try worlds.PointAt(worlds.mGame.mField);
    try worlds.Press();
    try worlds.TickAndFrame();
    const caret = worlds.mGame.mWorld.mUIManager.mFocusSystem.mCaretEntity.?;
    try std.testing.expect(caret.IsActive() and UIManager.IsPart(caret));
    try worlds.mGame.mField.Delete(engine_context);
    try worlds.TickAndFrame();
    try std.testing.expect(!caret.IsActive() and !worlds.mGame.IsTyping());

    return .{ .ID = (try scene.CreateEntity(engine_context, Entity.DefaultConfig)).mID, .Shown = shown };
}

test "the caret and scrollbars are made in ticks: what is made next gets the same id whether a list fits or not" {
    const fits = try NextIDWithList(200);
    const overflows = try NextIDWithList(30);
    try std.testing.expect(!fits.Shown and overflows.Shown);
    try std.testing.expectEqual(fits.ID, overflows.ID);
}

test "a copied list gets a scrollbar of its own, and none of the original's" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const engine_context = worlds.mEngineContext;
    const list = worlds.mGame.mButton;
    _ = try UIManager.ElementOf(list).?.AddComponent(engine_context, UIComponents.ScrollComponent{ .mScroll = .Both });
    const world = worlds.mGame.mWorld;
    try world.mUIManager.Check(engine_context);
    const copy = try list.Duplicate(engine_context);
    try world.mUIManager.Check(engine_context);
    try world.mUIManager.Check(engine_context);

    for ([_]Entity{ list, copy }) |region| {
        var count: usize = 0;
        var children = region.GetIterator(.Child);
        while (children.next()) |child| : (count += 1) try std.testing.expect(UIManager.IsPart(child));
        try std.testing.expectEqual(@as(usize, 2), count);
    }
}

fn CountUI(entries: []const WorldHash.Entry) usize {
    var count: usize = 0;
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.mComponent, "UI")) count += 1;
    }
    return count;
}

test "a pointer event for what an earlier one in the tick deleted is dropped, with nothing logged" {
    const worlds = try TestWorlds.Init();
    defer worlds.Deinit();
    const world = worlds.mGame.mWorld;
    const scene = try world.NewScene(worlds.mEngineContext, .OverlayLayer, Scene.DefaultConfig);
    const button = try scene.CreateEntity(worlds.mEngineContext, Entity.DefaultConfig);
    try button.Delete(worlds.mEngineContext);
    try world.ProcessDeletes(worlds.mEngineContext);
    try std.testing.expect(!button.IsActive());
    //an error logged fails the test
    for ([_]@FieldType(PointerEvent, "mEvent"){ .{ .PointerExit = .{} }, .{ .PointerClicked = .{ .mButton = .BUTTON_LEFT, .mPosition = .{ .x = 0, .y = 0, .z = 0 }, .mTarget = button, .mClicks = 1 } } }) |event| {
        try world.mUIManager.OnPointerEvent(worlds.mEngineContext, .{ .mEntity = button, .mEvent = event });
    }
}
