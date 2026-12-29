//! One undo history on its own (Undo/HistoryBuffer.zig): its steps walked back and forth in order, dropped off either end, and
//! merged. Its Timeline is only counted here: how many of its entries the steps are. Run with `zig build test-engine`.
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");

/// A history with no world. Everything has to have been given back when it is done
pub const TestBuffer = struct {
    mEngineContext: *EngineContext,
    mBuffer: HistoryBuffer,

    pub fn Init() !*TestBuffer {
        const self = try std.heap.page_allocator.create(TestBuffer);
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        self.* = .{ .mEngineContext = engine_context, .mBuffer = .Init(engine_context.Keep()) };
        return self;
    }

    pub fn Deinit(self: *TestBuffer) void {
        const engine_context = self.mEngineContext;
        self.mBuffer.Deinit(engine_context);
        const leaks = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
        if (leaks != .ok) @panic("the history kept some memory");
    }

    /// A step called `name` that changed `file`, or part of the newest one if it was made in the same `press`. How many of
    /// the Timeline's oldest entries go
    pub fn Push(self: *TestBuffer, name: []const u8, file: u64, press: ?u32) !usize {
        if (self.mBuffer.MergeTarget(name, press)) |step| {
            try self.mBuffer.Merge(step, &.{file});
            return 0;
        }
        return try self.mBuffer.Push(self.mEngineContext, name, &.{file}, press, null);
    }

    pub fn Undo(self: *TestBuffer) void {
        std.debug.assert(self.mBuffer.ToUndo() != null);
        self.mBuffer.mDone -= 1;
    }

    pub fn Redo(self: *TestBuffer) void {
        std.debug.assert(self.mBuffer.ToRedo() != null);
        self.mBuffer.mDone += 1;
    }
};

fn ExpectNames(buffer: *const HistoryBuffer, undo: ?[]const u8, redo: ?[]const u8) !void {
    try std.testing.expectEqualDeep(undo, if (buffer.ToUndo()) |step| step.mName else null);
    try std.testing.expectEqualDeep(redo, if (buffer.ToRedo()) |step| step.mName else null);
}

test "undo and redo walk the steps in order" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    try ExpectNames(buffer, null, null);
    _ = try fixture.Push("Rename A", 1, null);
    _ = try fixture.Push("Rename B", 1, null);
    try ExpectNames(buffer, "Rename B", null);
    fixture.Undo();
    try ExpectNames(buffer, "Rename A", "Rename B");
    fixture.Undo();
    try ExpectNames(buffer, null, "Rename A");
    fixture.Redo();
    fixture.Redo();
    try ExpectNames(buffer, "Rename B", null);
}

test "a new step after an undo drops the redo steps, with the entries they were" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Rename A", 1, null);
    for (0..3) |_| _ = try fixture.Push("Drag", 1, 1);
    try std.testing.expectEqual(@as(usize, 4), buffer.mEntries);
    fixture.Undo();
    _ = try fixture.Push("Rename C", 1, null);
    try ExpectNames(buffer, "Rename C", null);
    try std.testing.expectEqual(@as(usize, 2), buffer.mSteps.items.len);
    try std.testing.expectEqual(@as(usize, 2), buffer.mEntries);
}

test "past the limit the oldest step goes, all of its entries with it" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    buffer.mLimit = 3;
    for (0..5) |_| try std.testing.expectEqual(@as(usize, 0), try fixture.Push("Drag", 1, 1));
    _ = try fixture.Push("Rename 2", 1, null);
    _ = try fixture.Push("Rename 3", 1, null);
    try std.testing.expectEqual(@as(usize, 5), try fixture.Push("Rename 4", 1, null));
    try std.testing.expectEqual(@as(usize, 3), buffer.mEntries);
    for ([_][]const u8{ "Rename 4", "Rename 3", "Rename 2" }) |name| {
        try std.testing.expectEqualStrings(name, buffer.ToUndo().?.mName);
        fixture.Undo();
    }
    try std.testing.expect(buffer.ToUndo() == null);
}

test "what is done in one press under the same name is one step, and in another, under another name, or after an undo it isn't" {
    const fixture = try TestBuffer.Init();
    defer fixture.Deinit();
    const buffer = &fixture.mBuffer;
    _ = try fixture.Push("Drag", 1, 1);
    _ = try fixture.Push("Drag", 1, 1);
    try std.testing.expectEqual(@as(usize, 1), buffer.mSteps.items.len);
    _ = try fixture.Push("Drag", 1, 2);
    _ = try fixture.Push("Other", 1, 2);
    _ = try fixture.Push("Other", 1, null);
    _ = try fixture.Push("Other", 1, null);
    try std.testing.expectEqual(@as(usize, 5), buffer.mSteps.items.len);

    fixture.Undo();
    fixture.Undo();
    //the newest done one is of the same press, but there is something to redo after it
    try std.testing.expect(buffer.MergeTarget("Other", 2) == null);
}
