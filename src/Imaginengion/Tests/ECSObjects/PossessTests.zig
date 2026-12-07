//! A player's three links (PossessComponent): View, Control and Hear set and cleared on their own by Player.Possess and
//! Player.Unpossess, any number of players looking through one camera, and only the View link deciding whether a player
//! can be drawn (GetRenderView). No window or renderer needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const Entity = @import("../../ECSObjects/Entity.zig");

const PossessComponent = @import("../../ECSComponents/PComponents.zig").PossessComponent;
const ViewComponent = @import("../../ECSComponents/EComponents.zig").ViewComponent;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mEditorWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mEditorWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A player with a screen to be drawn on and the links
    fn NewPlayer(self: *TestWorld) !Player {
        var config = Player.DefaultConfig;
        config.bAddPossessComponent = true;
        config.bAddScreenComponent = true;
        return try self.mEngineContext.mEditorWorld.CreatePlayer(self.mEngineContext, config);
    }

    fn NewEntity(self: *TestWorld) !Entity {
        return try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
    }

    fn NewCamera(self: *TestWorld) !Entity {
        const camera = try self.NewEntity();
        _ = try camera.AddComponent(self.mEngineContext, ViewComponent{});
        return camera;
    }
};

test "Possess sets only the links it is asked for, and Unpossess clears only those" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer();
    const camera = try world.NewCamera();
    const paddle = try world.NewEntity();

    player.Possess(camera, .{ .View = true, .Hear = true });
    player.Possess(paddle, .{ .Control = true });
    var possess = player.GetComponent(PossessComponent).?;
    try std.testing.expectEqual(camera.mID, possess.mView.mID);
    try std.testing.expectEqual(paddle.mID, possess.mControl.mID);
    try std.testing.expectEqual(camera.mID, possess.mHear.mID);

    player.Unpossess(.{ .Hear = true });
    possess = player.GetComponent(PossessComponent).?;
    try std.testing.expectEqual(camera.mID, possess.mView.mID);
    try std.testing.expectEqual(paddle.mID, possess.mControl.mID);
    try std.testing.expectEqual(Entity.NullObject, possess.mHear.mID);

    player.Unpossess(.all);
    possess = player.GetComponent(PossessComponent).?;
    try std.testing.expectEqual(Entity.NullObject, possess.mView.mID);
    try std.testing.expectEqual(Entity.NullObject, possess.mControl.mID);
}

test "two players look through one camera, each controlling something of its own (two player Pong)" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player_1 = try world.NewPlayer();
    const player_2 = try world.NewPlayer();
    const camera = try world.NewCamera();
    const paddle_1 = try world.NewEntity();
    const paddle_2 = try world.NewEntity();

    player_1.Possess(camera, .{ .View = true });
    player_2.Possess(camera, .{ .View = true });
    player_1.Possess(paddle_1, .{ .Control = true });
    player_2.Possess(paddle_2, .{ .Control = true });

    //possessing it a second time takes nothing from the first player
    const view_1 = player_1.GetRenderView().?;
    const view_2 = player_2.GetRenderView().?;
    try std.testing.expectEqual(view_1.mView, view_2.mView);
    try std.testing.expect(view_1.mScreen != view_2.mScreen);
    try std.testing.expectEqual(paddle_1.mID, player_1.GetComponent(PossessComponent).?.mControl.mID);
    try std.testing.expectEqual(paddle_2.mID, player_2.GetComponent(PossessComponent).?.mControl.mID);
}

test "only the View link makes a player drawable" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer();
    const camera = try world.NewCamera();

    player.Possess(camera, .{ .Control = true, .Hear = true });
    try std.testing.expect(player.GetRenderView() == null);

    player.Possess(camera, .{ .View = true });
    try std.testing.expect(player.GetRenderView() != null);
}

test "a viewed entity's camera can sit on a convenience child" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer();
    const bird = try world.NewEntity();
    const lens = try bird.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
    _ = try lens.AddComponent(engine_context, ViewComponent{});

    player.Possess(bird, .{ .View = true });
    const view = player.GetRenderView().?;
    try std.testing.expectEqual(lens.GetComponentMut(ViewComponent).?, view.mView);
}

test "a player viewing an entity with no camera is not drawn" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer();
    const paddle = try world.NewEntity();

    player.Possess(paddle, .{ .View = true });
    try std.testing.expectEqual(paddle.mID, player.GetComponent(PossessComponent).?.mView.mID);
    try std.testing.expect(player.GetRenderView() == null);
}
