//! The scene stack's order (SManager, StackPosComponent): a scene goes in by its layer and then its priority, on top of
//! those with the same one, moving it gives it a priority that keeps it there, and the priority is saved, so scenes from
//! different files come out in the same order whichever is loaded first. No window needed. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const StackPosComponent = @import("../../ECSComponents/SComponents.zig").StackPosComponent;

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mTmpDir = std.testing.tmpDir(.{}) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs and file reads/writes go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mEditorWorld.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn World(self: *TestWorld) *WorldManager {
        return &self.mEngineContext.mEditorWorld;
    }

    fn New(self: *TestWorld, layer: Scene.LayerType, name: []const u8) !Scene {
        const scene = try self.World().NewScene(self.mEngineContext, layer, Scene.DefaultConfig);
        try scene.SetName(self.mEngineContext, name);
        return scene;
    }

    /// Moves it to the place `at` has
    fn MoveTo(self: *TestWorld, scene: Scene, at: Scene) !void {
        try self.World().MoveScene(self.mEngineContext.Scratch(), scene, at.GetComponent(StackPosComponent).?.mPosition);
    }

    fn Save(self: *TestWorld, scene: Scene, file_name: []const u8) ![]const u8 {
        const path = try std.fmt.allocPrint(self.mEngineContext.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ self.mTmpDir.sub_path, file_name });
        try TextSerializer.SerializeECSObject(self.mEngineContext, scene, path);
        return path;
    }

    /// `world`'s stack from the top, each scene's name with its priority
    fn Expect(self: *TestWorld, world: *WorldManager, names: []const []const u8, priorities: []const i32) !void {
        const stack = (try world.GetSceneStackIDs(self.mEngineContext.Scratch())).items;
        try std.testing.expectEqual(names.len, stack.len);
        for (stack, names, priorities, 0..) |id, name, priority, i| {
            const scene = world.GetScene(id);
            try std.testing.expectEqualStrings(name, scene.GetName());
            const place = scene.GetComponent(StackPosComponent).?;
            try std.testing.expectEqual(priority, place.mPriority);
            try std.testing.expectEqual(stack.len - 1 - i, place.mPosition);
        }
    }
};

test "a new scene goes on top of its layer's with the same priority, and under a higher one" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const world = fixture.World();
    const hud = try fixture.New(.OverlayLayer, "HUD");
    const pause = try fixture.New(.OverlayLayer, "Pause");
    _ = try fixture.New(.GameLayer, "Level");
    try fixture.Expect(world, &.{ "Pause", "HUD", "Level" }, &.{ 0, 0, 0 });

    try fixture.MoveTo(hud, pause);
    try fixture.Expect(world, &.{ "HUD", "Pause", "Level" }, &.{ 1, 0, 0 });
    _ = try fixture.New(.OverlayLayer, "Map");
    _ = try fixture.New(.GameLayer, "Cave");
    try fixture.Expect(world, &.{ "HUD", "Map", "Pause", "Cave", "Level" }, &.{ 1, 0, 0, 0, 0 });
}

test "a moved scene takes a priority between its new neighbours, and moves the ones above up only if none is free" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const world = fixture.World();
    const level = try fixture.New(.GameLayer, "Level");
    const a = try fixture.New(.OverlayLayer, "A");
    const b = try fixture.New(.OverlayLayer, "B");
    const c = try fixture.New(.OverlayLayer, "C");
    const top = try fixture.New(.OverlayLayer, "Top");
    top.GetComponentMut(StackPosComponent).?.mPriority = 100;

    //to the bottom, under the rest
    try fixture.MoveTo(c, a);
    try fixture.Expect(world, &.{ "Top", "B", "A", "C", "Level" }, &.{ 100, 0, 0, -1, 0 });
    //between two with the same: the one above goes up, Top needn't
    try fixture.MoveTo(c, a);
    try fixture.Expect(world, &.{ "Top", "B", "C", "A", "Level" }, &.{ 100, 2, 1, 0, 0 });
    //between two with room between them
    try fixture.MoveTo(a, b);
    try fixture.Expect(world, &.{ "Top", "A", "B", "C", "Level" }, &.{ 100, 3, 2, 1, 0 });
    //one that fits where it goes keeps its own
    try fixture.MoveTo(a, a);
    try fixture.Expect(world, &.{ "Top", "A", "B", "C", "Level" }, &.{ 100, 3, 2, 1, 0 });
    //never out of its layer
    try fixture.MoveTo(level, top);
    try fixture.Expect(world, &.{ "Top", "A", "B", "C", "Level" }, &.{ 100, 3, 2, 1, 0 });
}

test "scenes from different files come out in the same order whichever is loaded first, children among them" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const world = fixture.World();
    const level = try fixture.New(.GameLayer, "Level");
    const dialog = try level.CreateStackedChild(engine_context, .OverlayLayer, Scene.DefaultConfig);
    try dialog.SetName(engine_context, "Dialog");
    const hud = try level.CreateStackedChild(engine_context, .OverlayLayer, Scene.DefaultConfig);
    try hud.SetName(engine_context, "HUD");
    const pause = try fixture.New(.OverlayLayer, "Pause");
    //the dialog over the HUD, though it is the first child, and the pause menu, from another file, between them
    try fixture.MoveTo(dialog, hud);
    try fixture.MoveTo(pause, dialog);
    const names = [_][]const u8{ "Dialog", "Pause", "HUD", "Level" };
    const stack = (try world.GetSceneStackIDs(engine_context.Scratch())).items;
    var priorities: [names.len]i32 = undefined;
    for (stack, &priorities) |id, *priority| priority.* = world.GetScene(id).GetComponent(StackPosComponent).?.mPriority;
    try fixture.Expect(world, &names, &priorities);

    const files = [_][]const u8{ try fixture.Save(level, "level.imsc"), try fixture.Save(pause, "pause.imsc") };
    const game_world = &engine_context.mGameWorld;
    for ([_][2]usize{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
        var loaded: [2]Scene = undefined;
        for (order, &loaded) |file, *scene| {
            scene.* = try game_world.mSManager.CreateBlankScene(engine_context);
            try TextSerializer.DeserializeECSObj(engine_context, scene.*, files[file]);
        }
        try fixture.Expect(game_world, &names, &priorities);
        for (loaded) |scene| try scene.Delete(engine_context);
        try fixture.Expect(game_world, &.{}, &.{});
    }
}

test "a duplicate has its original's priority, and goes on top of it" {
    const fixture = try TestWorld.Init();
    defer fixture.Deinit();
    const world = fixture.World();
    const hud = try fixture.New(.OverlayLayer, "HUD");
    const pause = try fixture.New(.OverlayLayer, "Pause");
    try fixture.MoveTo(hud, pause);
    try fixture.MoveTo(hud, pause);
    const copy = try pause.Duplicate(fixture.mEngineContext);
    try copy.SetName(fixture.mEngineContext, "Copy");
    const top = pause.GetComponent(StackPosComponent).?.mPriority;
    try fixture.Expect(world, &.{ "Copy", "Pause", "HUD" }, &.{ top, top, hud.GetComponent(StackPosComponent).?.mPriority });
}
