//! A world's Timeline (Core/Timeline.zig) with an entry for each tick of a game: boxes falling and touching, made and deleted
//! at random places, a menu, a text field and a number field used with the mouse and keyboard, a port held by a key and by
//! code, timers, pauses and slow motion, and a frame laid out between ticks. What is compared is the whole world
//! (WorldHash), the parts outside its components included (Core/WorldState.zig). No window or GPU. Run with
//! `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const DrawBlend = @import("../../Core/DrawBlend.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const PlayerInput = @import("../../Programs/PlayerInput.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const LayoutSystem = @import("../../UI/LayoutSystem.zig");
const PopupSystem = @import("../../UI/PopupSystem.zig");
const ScrollSystem = @import("../../UI/ScrollSystem.zig");
const FocusSystem = @import("../../UI/FocusSystem.zig");
const UIManager = @import("../../UI/UIManager.zig");
const Widgets = @import("../../UI/Widgets.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Player = @import("../../ECSObjects/Player.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const UIComponents = @import("../../ECSComponents/UIComponents.zig");
const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const TimerComponent = @import("../../ECSComponents/Shared/TimerComponent.zig");
const ControlComponent = @import("../../ECSComponents/PComponents.zig").ControlComponent;
const ScenePhysicsComponent = @import("../../ECSComponents/SComponents.zig").PhysicsComponent;
const SceneComponent = @import("../../ECSComponents/SComponents.zig").SceneComponent;
const RigidBodyComponent = EntityComponents.RigidBodyComponent;
const ColliderComponent = EntityComponents.ColliderComponent;
const TransformComponent = EntityComponents.TransformComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const LayoutDirtyTag = EntityComponents.LayoutDirtyTag;
const TransformSystem = @import("../../Physics/TransformSystem.zig");
const BVHBuildSystem = @import("../../Core/BVHBuildSystem.zig");
const TestFonts = @import("WorldBVHTests.zig").TestFonts;
const Snapshot = @import("TimelineTests.zig").Snapshot;

const TICKS = 300;

/// A game being played. What the player does in a tick goes by the tick's number and nothing else, so playing one again is
/// the same
pub const Game = struct {
    mEngineContext: *EngineContext,
    mWorld: *WorldManager,
    mInput: TickInput = .empty,
    mScene: Scene = undefined,
    mMenu: Entity = undefined,
    mText: Entity = undefined,
    mNumber: Entity = undefined,
    mPort: Entity = undefined,

    pub fn Init() !*Game {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        const world = &engine_context.mGameWorld;
        try world.Init(engine_context);
        world.mPlayed = true;
        world.mRandom.Start(1234, &world.mClocks);
        const self = try std.heap.page_allocator.create(Game);
        self.* = .{ .mEngineContext = engine_context, .mWorld = world };

        self.mScene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        _ = try self.mScene.AddComponent(engine_context, ScenePhysicsComponent{});
        const floor = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        var floor_collider = Collider();
        floor_collider.mBoxSize = .{ .x = 50, .y = 1, .z = 50 };
        _ = try floor.AddComponent(engine_context, floor_collider);
        for (0..6) |i| try self.NewBox(@floatFromInt(i % 2), 1.5 + @as(f32, @floatFromInt(i)));

        const overlay = try world.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        overlay.GetComponentMut(SceneComponent).?.mLayoutArea = .{ .x = 1920, .y = 1080 };
        const panel = try overlay.CreateEntity(engine_context, Entity.DefaultConfig);
        self.mText = UIManager.LabelOf(try Widgets.TextField(engine_context, .{ .Entity = panel }, "")).?;
        self.mNumber = try Widgets.NumberField(engine_context, .{ .Entity = panel }, .{ .float32 = 0 }, .{ .mSpeed = 1 });
        self.mMenu = try overlay.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try self.mMenu.AddComponent(engine_context, EntityComponents.UIElementComponent{});
        _ = try UIManager.ElementOf(self.mMenu).?.AddComponent(engine_context, UIComponents.PopupComponent{});
        _ = try self.mMenu.AddComponent(engine_context, LayoutComponent{ .mCollapsed = true });

        var config = Player.DefaultConfig;
        config.bAddPossessComponent = true;
        const player = try world.CreatePlayer(engine_context, config);
        self.mPort = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try self.mPort.AddComponent(engine_context, ActionComponent{ .mAction = .FromNames(.uninit, "Actions", "Jump") });
        player.Possess(self.mPort, .{ .Control = true });
        const control = try player.CreateChild(engine_context, .Entity, Player.DefaultConfig);
        _ = try control.AddComponent(engine_context, ControlComponent{
            .mAction = .FromNames(.uninit, "Actions", "Jump"),
            .mInput = ControlInput.Of(.{ .Key = .SPACE }, &.{}),
        });
        try world.ProcessDeletes(engine_context);
        return self;
    }

    pub fn Deinit(self: *Game) void {
        const engine_context = self.mEngineContext;
        self.mInput.Deinit(engine_context.Keep());
        self.mWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn Collider() ColliderComponent {
        var collider: ColliderComponent = .{ .mShape = .Box };
        collider.mCollisionFilter.CategoryMask.set(0);
        collider.mCollisionFilter.RespondMask.set(0);
        return collider;
    }

    fn NewBox(self: *Game, x: f32, y: f32) !void {
        const box = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        _ = try box.AddComponent(self.mEngineContext, Collider());
        _ = try box.AddComponent(self.mEngineContext, RigidBodyComponent{});
        try box.SetTranslation(self.mEngineContext, .{ .x = x, .y = y, .z = 0 });
    }

    fn Event(self: *Game, event: @FieldType(TickInput.Entry, "Event")) !void {
        try self.mInput.mEntries.append(self.mEngineContext.Keep(), .{ .Event = event });
    }

    fn Key(self: *Game, key: @import("../../Inputs/InputEnums.zig").ScanCodes, down: bool) !void {
        try self.Event(if (down) .{ .KeyboardPressed = .{ ._InputCode = key, ._Repeat = 0 } } else .{ .KeyboardReleased = .{ ._InputCode = key } });
    }

    /// The input of tick `number`
    pub fn AddInput(self: *Game, number: u64) !void {
        var prng = std.Random.DefaultPrng.init(number);
        const random = prng.random();
        const pixel: @FieldType(@import("../../Pointer/PointerSystem.zig").Input, "Pixel") = .{ .x = random.float(f32) * 200, .y = random.float(f32) * 200 };
        const target: ?Entity = switch (random.uintLessThan(u8, 4)) {
            0 => self.mText,
            1 => self.mNumber,
            2 => self.mMenu,
            else => null,
        };
        try self.mInput.AddPointer(self.mEngineContext.Keep(), .{ .mAt = .{ .Target = target, .Pixel = pixel }, .mOverGame = true });
        switch (random.uintLessThan(u8, 9)) {
            0, 1 => try self.Event(.{ .MousePressed = .{ ._ButtonCode = .BUTTON_LEFT } }),
            2 => try self.Event(.{ .MouseReleased = .{ ._ButtonCode = .BUTTON_LEFT } }),
            3, 4 => {
                var bytes: [16]u8 = undefined;
                bytes[0] = random.intRangeAtMost(u8, 'a', 'z');
                try self.Event(.{ .TextTyped = .{ ._Bytes = bytes, ._Len = 1 } });
            },
            5 => try self.Key(.SPACE, true),
            6 => try self.Key(.SPACE, false),
            7 => try self.Key(.ESCAPE, true),
            else => {},
        }
    }

    pub fn HandOutInput(self: *Game, engine_context: *EngineContext, input: *const TickInput) !void {
        try PlayerInput.HandOut(engine_context, self.mWorld, self, input);

        //and what its scripts would do
        const world = self.mWorld;
        const random = world.Random(engine_context);
        switch (random.uintLessThan(u8, 14)) {
            0, 1 => try self.NewBox(random.float(f32) * 2, 4 + random.float(f32) * 3),
            2 => {
                const boxes = try world.GetEntityGroup(engine_context.Scratch(), .{ .Component = RigidBodyComponent });
                if (boxes.items.len > 2) try world.GetEntity(boxes.items[random.uintLessThan(usize, boxes.items.len)]).Delete(engine_context);
            },
            3, 4 => if (!world.mUIManager.mPopupSystem.IsOpen(self.mMenu)) try world.mUIManager.mPopupSystem.Open(engine_context, self.mMenu, .{ .Opener = self.mText }),
            5 => try self.mPort.PushAction(engine_context, true),
            6 => try self.mPort.PushAction(engine_context, false),
            7 => world.mClocks.SetPaused(!world.mClocks.mPaused),
            8 => world.mClocks.SetScale(if (world.mClocks.mScale == 1) 0.4 else 1),
            9 => try world.SeedRandom(engine_context, random.int(u64)),
            else => {},
        }
    }

    pub fn IsPlaying(_: *const Game) bool {
        return true;
    }

    /// GameTick.BuildTree, with a stand in font
    pub fn BuildTree(self: *Game) !void {
        const engine_context = self.mEngineContext;
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{self.mWorld});
        try engine_context.mSystems.RunSystem(BVHBuildSystem, engine_context, .{ self.mWorld, TestFonts{} });
    }

    fn Tick(self: *Game, number: u64) !void {
        const engine_context = self.mEngineContext;
        try self.BuildTree();
        try self.AddInput(number);
        const timeline = &self.mWorld.mTimeline;
        if (timeline.mIsOn) timeline.Begin(engine_context);
        try GameTick.Tick(.Game, engine_context, self, &self.mInput);
        self.mInput.Clear();
        if (timeline.mIsOn) try timeline.End(engine_context);
    }

    /// What a pass does after its ticks: layout, and the drawn places in place of the exact ones
    pub fn Frame(self: *Game) !void {
        const engine_context = self.mEngineContext;
        const world = self.mWorld;
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{world});
        try engine_context.mSystems.RunSystem(PopupSystem.Update, engine_context, .{&world.mUIManager.mPopupSystem});
        try engine_context.mSystems.RunSystem(ScrollSystem.Update, engine_context, .{&world.mUIManager});
        try engine_context.mSystems.RunSystem(FocusSystem.Update, engine_context, .{&world.mUIManager.mFocusSystem});
        world.mClocks.mTickLeftover = 7;
        try DrawBlend.Blend(engine_context, world);
    }
};

test "a game that went back, forward and on again is at every tick what one that never did is" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    //after each tick, the first being how it starts
    var straight: [TICKS + 1]Snapshot = undefined;
    {
        const game = try Game.Init();
        defer game.Deinit();
        straight[0] = try .Of(arena.allocator(), game.mWorld);
        for (1..TICKS + 1) |number| {
            try game.Tick(number);
            straight[number] = try .Of(arena.allocator(), game.mWorld);
            try game.Frame();
        }
        try std.testing.expect(game.mWorld.mClocks.mGameStep > 60);
    }

    const game = try Game.Init();
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    const world = game.mWorld;
    const timeline = &world.mTimeline;
    try timeline.Start(engine_context);
    var prng = std.Random.DefaultPrng.init(99);
    const random = prng.random();
    var number: usize = 0;
    var gone_back: usize = 0;
    var seen = Seen{};
    while (number < TICKS) {
        number += 1;
        try game.Tick(number);
        try ExpectAt(&straight, number, arena.allocator(), world);
        seen.Look(world);
        try game.Frame();
        timeline.DropOldest(engine_context, timeline.mDone -| 30);

        if (random.uintLessThan(u8, 8) != 0) continue;
        const back = random.intRangeAtMost(usize, 1, @min(25, timeline.mDone));
        for (0..back) |_| {
            try std.testing.expect(timeline.Back(engine_context));
            number -= 1;
            try ExpectAt(&straight, number, arena.allocator(), world);
        }
        for (0..random.uintAtMost(usize, back)) |_| {
            try std.testing.expect(timeline.Forward(engine_context));
            number += 1;
            try ExpectAt(&straight, number, arena.allocator(), world);
        }
        gone_back += back;
        //on from here with the same input, or nothing would ever get further
        if (random.boolean()) try game.Frame();
    }
    try std.testing.expect(gone_back > 100);
    //or the test shows nothing about them
    inline for (@typeInfo(Seen).@"struct".field_names) |field| {
        if (!@field(seen, field)) {
            std.debug.print("It never came to {s}\n", .{field});
            return error.TestNotSeen;
        }
    }
}

const Seen = struct {
    mTouching: bool = false,
    mOpen: bool = false,
    mTypedInto: bool = false,
    mPressed: bool = false,
    mHeldByCode: bool = false,
    mPointerHeld: bool = false,
    mPaused: bool = false,

    fn Look(self: *Seen, world: *WorldManager) void {
        self.mTouching = self.mTouching or world.mPhysicsManager._CollisionManager._TouchingLast.items.len > 0;
        self.mOpen = self.mOpen or world.mUIManager.mPopupSystem.OpenPopups().len > 0;
        self.mTypedInto = self.mTypedInto or world.mUIManager.mFocusSystem.Focused() != null;
        self.mPressed = self.mPressed or world.mActionInput.mPresses.items.len > 0;
        self.mHeldByCode = self.mHeldByCode or world.mActionInput.mCodeHeld.items.len > 0;
        self.mPointerHeld = self.mPointerHeld or world.mPointerSystem.IsHolding();
        self.mPaused = self.mPaused or world.mClocks.mPaused;
    }
};

fn ExpectAt(straight: []const Snapshot, number: usize, arena: std.mem.Allocator, world: *WorldManager) !void {
    straight[number].ExpectNow(arena, world) catch |err| {
        std.debug.print("At tick {d}\n", .{number});
        return err;
    };
}

test "events waiting for the next tick go back and forward with their bytes" {
    const game = try Game.Init();
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    const world = game.mWorld;
    const queue = world.mGameEventManager.GetQueue(.AfterUpdate);
    try world.mTimeline.Start(engine_context);

    world.mTimeline.Begin(engine_context);
    try world.mGameEventManager.Insert(world.Keep(), .AfterUpdate, 7, "first");
    try world.mTimeline.End(engine_context);
    world.mTimeline.Begin(engine_context);
    world.mGameEventManager.Clear(.AfterUpdate);
    try world.mGameEventManager.Insert(world.Keep(), .AfterUpdate, 8, "second one");
    try world.mTimeline.End(engine_context);

    try std.testing.expect(world.mTimeline.Back(engine_context));
    try std.testing.expectEqualStrings("first", queue.BytesOf(0));
    try std.testing.expect(world.mTimeline.Back(engine_context));
    try std.testing.expectEqual(@as(usize, 0), queue.mEntries.items.len);
    try std.testing.expect(world.mTimeline.Forward(engine_context));
    try std.testing.expect(world.mTimeline.Forward(engine_context));
    try std.testing.expectEqual(@as(usize, 1), queue.mEntries.items.len);
    try std.testing.expectEqual(@as(u64, 8), queue.mEntries.items[0].mId);
    try std.testing.expectEqualStrings("second one", queue.BytesOf(0));
}

test "going back leaves the real time still to be made up, draws nothing on its way, and has the layout done again" {
    const game = try Game.Init();
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    const world = game.mWorld;
    try world.mTimeline.Start(engine_context);
    //up to a tick that things moved in
    var last: u64 = 1;
    try game.Tick(last);
    while (last < 5 or !IsAnyMoving(world)) {
        last += 1;
        try game.Tick(last);
    }
    world.mTimeline.Begin(engine_context);
    game.mMenu.GetComponentMut(LayoutComponent).?.mCollapsed = false;
    try std.testing.expect(try world.mUIManager.mFocusSystem.Focus(engine_context, game.mText));
    try world.mTimeline.End(engine_context);
    try game.Frame();
    try std.testing.expect(!game.mMenu.HasComponent(LayoutDirtyTag));
    try std.testing.expect(engine_context.mInputManager.mKeyboardTaken);

    world.mClocks.mTickLeftover = 12345;
    try std.testing.expect(world.mTimeline.Back(engine_context));
    try std.testing.expect(world.mTimeline.Back(engine_context));
    try std.testing.expectEqual(@as(i64, 12345), world.mClocks.mTickLeftover);
    try std.testing.expectEqual(last - 1, world.mClocks.mTick);
    try std.testing.expect(game.mMenu.HasComponent(LayoutDirtyTag));
    try std.testing.expect(!engine_context.mInputManager.mKeyboardTaken);
    try std.testing.expect(!IsAnyMoving(world));
    try std.testing.expect(world.mTimeline.Forward(engine_context));
    try std.testing.expectEqual(last, world.mClocks.mTick);
    try std.testing.expect(!IsAnyMoving(world));
}

/// Whether anything would be drawn on its way from somewhere else
fn IsAnyMoving(world: *WorldManager) bool {
    for (world.mEManager.mECSManager.GetComponentSliceMut(TransformComponent)) |*transform| {
        if (transform._HasMoved()) return true;
    }
    return false;
}

test "a rect picker being dragged and a box waiting for a key are let go of going back, and held again going forward" {
    const game = try Game.Init();
    defer game.Deinit();
    const engine_context = game.mEngineContext;
    const world = game.mWorld;
    const ui = &world.mUIManager;
    try world.mTimeline.Start(engine_context);
    world.mTimeline.Begin(engine_context);
    ui.mRectPickerSystem.mDragged = game.mText;
    ui.mInputCaptureSystem.mWaiting = game.mNumber;
    try world.mTimeline.End(engine_context);

    try std.testing.expect(world.mTimeline.Back(engine_context));
    try std.testing.expect(ui.mRectPickerSystem.mDragged == null);
    try std.testing.expect(ui.mInputCaptureSystem.mWaiting == null);
    try std.testing.expect(world.mTimeline.Forward(engine_context));
    try std.testing.expectEqual(game.mText.mID, ui.mRectPickerSystem.mDragged.?.mID);
    try std.testing.expectEqual(game.mNumber.mID, ui.mInputCaptureSystem.mWaiting.?.mID);
}
