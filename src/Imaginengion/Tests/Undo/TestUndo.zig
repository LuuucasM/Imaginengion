//! The world undo's tests share (RecordTests, ApplyTests, RandomTests): a game world with one scene, and the editor's
//! histories recording what is done to it
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Histories = @import("../../Undo/Histories.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");

pub const TestUndo = struct {
    mEngineContext: *EngineContext,
    mHistories: Histories = .{},
    mScene: Scene = undefined,

    pub fn Init() !*TestUndo {
        const self = try std.heap.page_allocator.create(TestUndo);
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        //UUIDs are drawn from the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        self.* = .{ .mEngineContext = engine_context };
        try engine_context.mGameWorld.Init(engine_context);
        self.mHistories.Init(engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    /// Everything has to have been given back by then
    pub fn Deinit(self: *TestUndo) void {
        const engine_context = self.mEngineContext;
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        const leaks = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
        if (leaks != .ok) @panic("undo kept some memory");
    }

    pub fn World(self: *TestUndo) *WorldManager {
        return &self.mEngineContext.mGameWorld;
    }

    pub fn Buffer(self: *TestUndo) *HistoryBuffer {
        return self.mHistories.Main(self.mEngineContext).mBuffer;
    }

    pub fn Steps(self: *TestUndo) usize {
        return self.Buffer().mSteps.items.len;
    }

    pub fn NewEntity(self: *TestUndo, name: []const u8) !Entity {
        const entity = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        try entity.SetName(self.mEngineContext, name);
        return entity;
    }

    /// Runs `func` as one recorded step called `name`
    pub fn Record(self: *TestUndo, name: []const u8, comptime func: anytype, args: anytype) anyerror!void {
        return Histories.Record(self.mEngineContext, self.World(), name, func, args);
    }

    pub fn Undo(self: *TestUndo) !bool {
        return Histories.Undo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    pub fn Redo(self: *TestUndo) !bool {
        return Histories.Redo(self.mEngineContext, self.mHistories.Main(self.mEngineContext));
    }

    /// The entity with this UUID in the game world, null when there is none
    pub fn Find(self: *TestUndo, uuid: u64) ?Entity {
        return self.World().GetObjectByUUID(Entity, uuid);
    }
};
