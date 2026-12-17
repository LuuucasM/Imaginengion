//! The world and history undo's tests share (RecordTests, ApplyTests): a game world with one scene, and a history
//! recording what is done to it
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const HistoryECS = @import("../../Undo/HistoryECS.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");
const Recorder = @import("../../Undo/Recorder.zig");
const Apply = @import("../../Undo/Apply.zig");
const NameComponent = @import("../../ECSComponents/EComponents.zig").NameComponent;

pub const TestUndo = struct {
    mEngineContext: *EngineContext,
    mHistory: HistoryECS = .empty,
    mBuffer: HistoryBuffer = undefined,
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
        try self.mHistory.Init(engine_context, engine_context.Keep());
        self.mBuffer = .Init(&self.mHistory, engine_context.Keep());
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        return self;
    }

    pub fn Deinit(self: *TestUndo) void {
        const engine_context = self.mEngineContext;
        self.mBuffer.Deinit(engine_context);
        self.mHistory.Deinit(engine_context);
        engine_context.mGameWorld.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn NewEntity(self: *TestUndo, name: []const u8) !Entity {
        const entity = try self.mScene.CreateEntity(self.mEngineContext, Entity.DefaultConfig);
        try entity.SetName(self.mEngineContext, name);
        return entity;
    }

    /// Runs `func` as one recorded step called `name`
    pub fn Record(self: *TestUndo, name: []const u8, comptime func: anytype, args: anytype) anyerror!void {
        return Recorder.RunRecorded(self.mEngineContext, &self.mBuffer, &self.mEngineContext.mGameWorld, name, null, func, args, KeepIfDone);
    }

    pub fn Undo(self: *TestUndo) !bool {
        return Apply.Undo(self.mEngineContext, &self.mBuffer, &self.mEngineContext.mGameWorld);
    }

    pub fn Redo(self: *TestUndo) !bool {
        return Apply.Redo(self.mEngineContext, &self.mBuffer, &self.mEngineContext.mGameWorld);
    }

    /// The entity with this UUID in the game world, null when there is none
    pub fn Find(self: *TestUndo, uuid: u64) ?Entity {
        return self.mEngineContext.mGameWorld.GetObjectByUUID(Entity, uuid);
    }

    /// The one row of the newest step
    pub fn OnlyRow(self: *TestUndo) !HistoryBuffer.Row {
        const step = self.mBuffer.ToUndo() orelse return error.NoStep;
        try std.testing.expectEqual(@as(usize, 1), step.mRows.len);
        return step.mRows[0];
    }

    pub fn CopiedName(self: *TestUndo, copy: ?HistoryECS.CopyID) ?[]const u8 {
        const name = self.mHistory.Get(.Entity, NameComponent, copy.?) orelse return null;
        return name.mName.items;
    }

    pub fn RowFor(self: *TestUndo, uuid: u64) ?HistoryBuffer.Row {
        const step = self.mBuffer.ToUndo() orelse return null;
        for (step.mRows) |row| {
            if (row.mUUID == uuid) return row;
        }
        return null;
    }
};

pub fn KeepIfDone(result: anyerror!void) bool {
    _ = result catch return false;
    return true;
}
