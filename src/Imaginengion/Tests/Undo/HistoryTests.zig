//! Undo's history (Undo/HistoryECS.zig, Undo/HistoryBuffer.zig): copies kept apart from what they were copied from,
//! steps walked back and forth in order, and a dropped step taking its copies with it. Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const HistoryECS = @import("../../Undo/HistoryECS.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");
const NameComponent = @import("../../ECSComponents/EComponents.zig").NameComponent;
const AttribComponent = @import("../../ECSComponents/EComponents.zig").AttribComponent;

/// A history and one buffer on it, with the minimal EngineContext they need. Deinit fails the test on a leak
const TestHistory = struct {
    mEngineContext: *EngineContext,
    mHistory: HistoryECS = .empty,
    mBuffer: HistoryBuffer = undefined,

    fn Init() !*TestHistory {
        const self = try std.heap.page_allocator.create(TestHistory);
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        self.* = .{ .mEngineContext = engine_context };
        try self.mHistory.Init(engine_context, engine_context.Keep());
        self.mBuffer = .Init(&self.mHistory, engine_context.Keep());
        return self;
    }

    fn Deinit(self: *TestHistory) !void {
        const engine_context = self.mEngineContext;
        self.mBuffer.Deinit(engine_context);
        self.mHistory.Deinit(engine_context);
        const leak_check = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
        try std.testing.expect(leak_check == .ok);
    }

    /// A history entity holding a copy of a name
    fn NamedCopy(self: *TestHistory, text: []const u8) !HistoryECS.CopyID {
        const engine_context = self.mEngineContext;
        var name: NameComponent = .empty;
        defer name.Deinit(engine_context, engine_context.Keep());
        try name.mName.appendSlice(engine_context.Keep(), text);

        const copy = try self.mHistory.Create(.Entity);
        try self.mHistory.Put(engine_context, .Entity, copy, &name);
        return copy;
    }

    /// A step renaming one entity from `before` to `after`
    fn PushRename(self: *TestHistory, step_name: []const u8, before: []const u8, after: []const u8) !HistoryBuffer.Row {
        return self.PushRenameIn(step_name, before, after, null);
    }

    /// PushRename, made in `press` (HistoryBuffer.Step.mPress)
    fn PushRenameIn(self: *TestHistory, step_name: []const u8, before: []const u8, after: []const u8, press: ?u32) !HistoryBuffer.Row {
        const row: HistoryBuffer.Row = .{
            .mKind = .Entity,
            .mUUID = 7,
            .mBefore = try self.NamedCopy(before),
            .mAfter = try self.NamedCopy(after),
        };
        try self.mBuffer.Push(self.mEngineContext, step_name, &.{row}, press);
        return row;
    }

    fn CopiedName(self: *TestHistory, copy: HistoryECS.CopyID) []const u8 {
        return self.mHistory.Get(.Entity, NameComponent, copy).?.mName.items;
    }
};

test "a copy put in the history shares nothing with the original" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const engine_context = fixture.mEngineContext;

    var original: NameComponent = .empty;
    defer original.Deinit(engine_context, engine_context.Keep());
    try original.mName.appendSlice(engine_context.Keep(), "Player");

    const copy = try fixture.mHistory.Create(.Entity);
    try fixture.mHistory.Put(engine_context, .Entity, copy, &original);

    try original.mName.appendSlice(engine_context.Keep(), " 2");
    try std.testing.expectEqualStrings("Player", fixture.CopiedName(copy));

    try fixture.mHistory.Destroy(engine_context, .Entity, copy);
    try std.testing.expect(!fixture.mHistory.IsActive(.Entity, copy));
}

test "undo and redo walk the steps in order" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;

    try std.testing.expect(buffer.Undo() == null);
    _ = try fixture.PushRename("Rename A", "a", "b");
    const second = try fixture.PushRename("Rename B", "b", "c");

    try std.testing.expectEqualStrings("Rename B", buffer.ToUndo().?.mName);
    try std.testing.expect(buffer.ToRedo() == null);

    const undone = buffer.Undo().?;
    try std.testing.expectEqualStrings("Rename B", undone.mName);
    try std.testing.expectEqualStrings("b", fixture.CopiedName(undone.mRows[0].mBefore.?));
    try std.testing.expectEqual(second.mAfter, undone.mRows[0].mAfter);

    try std.testing.expectEqualStrings("Rename A", buffer.Undo().?.mName);
    try std.testing.expect(buffer.Undo() == null);

    try std.testing.expectEqualStrings("Rename A", buffer.Redo().?.mName);
    try std.testing.expectEqualStrings("Rename B", buffer.ToRedo().?.mName);
    try std.testing.expectEqualStrings("Rename B", buffer.Redo().?.mName);
    try std.testing.expect(buffer.Redo() == null);
}

test "a new step after an undo drops the redo steps and their copies" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;

    const first = try fixture.PushRename("Rename A", "a", "b");
    const dropped = try fixture.PushRename("Rename B", "b", "c");
    _ = buffer.Undo();
    _ = try fixture.PushRename("Rename C", "b", "d");

    try std.testing.expect(buffer.ToRedo() == null);
    try std.testing.expect(!fixture.mHistory.IsActive(.Entity, dropped.mBefore.?));
    try std.testing.expect(!fixture.mHistory.IsActive(.Entity, dropped.mAfter.?));
    try std.testing.expect(fixture.mHistory.IsActive(.Entity, first.mBefore.?));

    try std.testing.expectEqualStrings("Rename C", buffer.Undo().?.mName);
    try std.testing.expectEqualStrings("Rename A", buffer.Undo().?.mName);
    try std.testing.expect(buffer.Undo() == null);
}

test "past the limit the oldest step is dropped with its copies" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;
    buffer.mLimit = 3;

    const oldest = try fixture.PushRename("Rename 1", "a", "b");
    _ = try fixture.PushRename("Rename 2", "b", "c");
    _ = try fixture.PushRename("Rename 3", "c", "d");
    _ = try fixture.PushRename("Rename 4", "d", "e");

    try std.testing.expect(!fixture.mHistory.IsActive(.Entity, oldest.mBefore.?));
    try std.testing.expect(!fixture.mHistory.IsActive(.Entity, oldest.mAfter.?));
    try std.testing.expectEqualStrings("Rename 4", buffer.Undo().?.mName);
    try std.testing.expectEqualStrings("Rename 3", buffer.Undo().?.mName);
    try std.testing.expectEqualStrings("Rename 2", buffer.Undo().?.mName);
    try std.testing.expect(buffer.Undo() == null);
}

test "a step that changed nothing is not added and keeps the redo steps" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;

    _ = try fixture.PushRename("Rename A", "a", "b");
    _ = buffer.Undo();
    try buffer.Push(fixture.mEngineContext, "Nothing", &.{}, null);

    try std.testing.expectEqualStrings("Rename A", buffer.ToRedo().?.mName);
    try std.testing.expect(buffer.ToUndo() == null);
}

test "a step that made or deleted an object keeps only one side, of any object type" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const history = &fixture.mHistory;
    const buffer = &fixture.mBuffer;

    const made_scene = try history.Create(.Scene);
    const deleted_player = try history.Create(.Player);
    try buffer.Push(fixture.mEngineContext, "Make Scene, Delete Player", &.{
        .{ .mKind = .Scene, .mUUID = 1, .mBefore = null, .mAfter = made_scene },
        .{ .mKind = .Player, .mUUID = 2, .mBefore = deleted_player, .mAfter = null },
    }, null);
    try std.testing.expect(history.IsActive(.Scene, made_scene));
    try std.testing.expect(history.IsActive(.Player, deleted_player));

    _ = buffer.Undo();
    _ = try fixture.PushRename("Rename", "a", "b");
    try std.testing.expect(!history.IsActive(.Scene, made_scene));
    try std.testing.expect(!history.IsActive(.Player, deleted_player));
}

test "the steps of one press with the same name and object merge, from the first before to the last after" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const history = &fixture.mHistory;
    const buffer = &fixture.mBuffer;

    const first = try fixture.PushRenameIn("Drag", "a", "b", 1);
    const second = try fixture.PushRenameIn("Drag", "b", "c", 1);
    try std.testing.expectEqual(@as(usize, 1), buffer.mSteps.items.len);
    const row = buffer.ToUndo().?.mRows[0];
    try std.testing.expectEqualStrings("a", fixture.CopiedName(row.mBefore.?));
    try std.testing.expectEqualStrings("c", fixture.CopiedName(row.mAfter.?));
    // the copies in between are gone
    try std.testing.expect(!history.IsActive(.Entity, first.mAfter.?));
    try std.testing.expect(!history.IsActive(.Entity, second.mBefore.?));
}

test "steps of another press, with another name, or that never merge are steps of their own" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const buffer = &fixture.mBuffer;

    _ = try fixture.PushRenameIn("Drag", "a", "b", 1);
    _ = try fixture.PushRenameIn("Drag", "b", "c", 2);
    _ = try fixture.PushRenameIn("Other", "c", "d", 2);
    _ = try fixture.PushRenameIn("Other", "d", "e", null);
    _ = try fixture.PushRenameIn("Other", "e", "f", null);
    try std.testing.expectEqual(@as(usize, 5), buffer.mSteps.items.len);
}

test "a step touching a component the newest step didn't, or after an undo, doesn't merge into it" {
    const fixture = try TestHistory.Init();
    defer fixture.Deinit() catch unreachable;
    const engine_context = fixture.mEngineContext;
    const history = &fixture.mHistory;
    const buffer = &fixture.mBuffer;

    _ = try fixture.PushRenameIn("Drag", "a", "b", 1);
    // an attrib as well as the name: merged, undo would take the attrib off rather than put it back
    const before = try fixture.NamedCopy("b");
    try history.Put(engine_context, .Entity, before, &AttribComponent{ .mData = .{ .int32 = 1 } });
    const after = try fixture.NamedCopy("c");
    try history.Put(engine_context, .Entity, after, &AttribComponent{ .mData = .{ .int32 = 2 } });
    try buffer.Push(engine_context, "Drag", &.{.{ .mKind = .Entity, .mUUID = 7, .mBefore = before, .mAfter = after }}, 1);
    try std.testing.expectEqual(@as(usize, 2), buffer.mSteps.items.len);

    _ = buffer.Undo();
    _ = try fixture.PushRenameIn("Drag", "b", "d", 1);
    try std.testing.expectEqual(@as(usize, 2), buffer.mSteps.items.len);
    try std.testing.expectEqualStrings("d", fixture.CopiedName(buffer.ToUndo().?.mRows[0].mAfter.?));
}
