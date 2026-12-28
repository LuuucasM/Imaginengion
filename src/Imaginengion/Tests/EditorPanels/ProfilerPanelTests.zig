//! The Profiler panel in the editor's own UI (EditorPanels/ProfilerPanel.zig): a floating window, closed to start with,
//! with a row per profiler node under its parent's row, numbers on the rows that can be seen, and nodes met later added
//! as they come. Measures into a profiler of its own, not the engine's. No window or renderer needed. Run with
//! `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Profiler = @import("../../Core/Profiler.zig");
const ProfilerPanel = @import("../../EditorPanels/ProfilerPanel.zig");
const Scheduler = @import("../../Core/Scheduler.zig");
const TextComponent = @import("../../ECSComponents/EComponents.zig").TextComponent;
const GPUCounts = @import("../../Core/GPUCounts.zig");
const EditorShell = @import("../../Programs/EditorShell.zig");
const SelectedTag = @import("../../ECSComponents/EComponents.zig").SelectedTag;
const WidgetActions = @import("../../UI/WidgetActions.zig");
const MemoryNode = @import("../../Core/Allocators.zig").MemoryNode;
const EntityTagComponent = @import("../../ECS/Components.zig").EntityTagComponent;

fn TextOf(label: Entity) []const u8 {
    return label.GetComponent(TextComponent).?.mText.items;
}

/// What clicking a fold's arrow or header does: opens it if it is folded, folds it if it is open
fn OpenFold(engine_context: *EngineContext, fold: anytype) !void {
    try WidgetActions.Fold(engine_context, fold.Content.?, .uninit);
}

fn ExpectNothingNegative(node: *const MemoryNode) !void {
    const own = node.mCounts.Read();
    if (own.KeepBytes < 0) std.debug.print("{s} holds {d} bytes\n", .{ node.mName, own.KeepBytes });
    try std.testing.expect(own.KeepBytes >= 0);
    var children = node.Children();
    while (children.next()) |child| try ExpectNothingNegative(child);
}

test "the profiler window shows a row per node under its parent's, with numbers on the rows that can be seen" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    try engine_context.mUIManager.Init(engine_context);
    try TestAssetManager.Init(engine_context);
    try engine_context.mEditorWorld.Init(engine_context);
    var panel: ProfilerPanel = .{};
    defer {
        panel.Deinit(engine_context.ProgramKeep());
        engine_context.mGPUCounts.Deinit(engine_context.Keep());
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
    }
    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);

    var profiler: Profiler = .{};
    panel = try ProfilerPanel.Build(engine_context, scene, .Editor);
    try std.testing.expect(!panel.IsOpen());
    const closed_entities = engine_context.mEditorWorld.NumEntitiesWith(EntityTagComponent);
    try panel.Toggle(engine_context);
    //the sections start folded with nothing in them; opened, what is in them is made on the next pass
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(!panel.mTime.Built and !panel.mMemory.Built and !panel.mVideo.Built and !panel.mContents.Built and !panel.mConflicts.Built);
    try std.testing.expectEqual(closed_entities, engine_context.mEditorWorld.NumEntitiesWith(EntityTagComponent));
    try OpenFold(engine_context, panel.mTime.Fold);
    try OpenFold(engine_context, panel.mMemory.Fold);
    try OpenFold(engine_context, panel.mVideo.Fold);

    //not running: it says so, and has no tree
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqualStrings("Not measuring", TextOf(panel.mNote));
    try std.testing.expect(panel.mLoop.Tree == null);
    //the memory tree shows all the same: the engine's node at the top here (no Application), the editor world under it
    try std.testing.expect(panel.mMemoryTree != null);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mMemoryRows.items[0].Title), "Engine   "));
    //every row starts folded, and the rows under one are only made once it is opened
    try std.testing.expectEqual(@as(usize, 1), panel.mMemoryRows.items.len);
    const folded_entities = engine_context.mEditorWorld.NumEntitiesWith(EntityTagComponent);
    try WidgetActions.Fold(engine_context, panel.mMemoryRows.items[0].Fold.Content.?, .uninit);
    //made on the next pass, with their numbers, whether or not the stats are due
    try panel.Update(engine_context, &profiler);
    var editor_row: ?usize = null;
    for (panel.mMemoryRows.items, 0..) |row, row_ind| {
        if (row.Node == &engine_context.mEditorWorld.mMemory) editor_row = row_ind;
        //only the top row's children: nothing under them until they are opened too
        try std.testing.expect(row_ind == 0 or row.Parent == 0);
    }
    try std.testing.expectEqual(@as(?usize, 0), panel.mMemoryRows.items[editor_row.?].Parent);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mMemoryRows.items[editor_row.?].Title), "Editor   "));
    //every node's own count is at or above nothing: what is taken through a node is freed through it (styles included)
    try ExpectNothingNegative(panel.mMemoryRows.items[0].Node);
    //the editor world's row opened too, then the top one folded: every row under it goes, those two levels down as
    //well, and their entities with them
    const top_rows = panel.mMemoryRows.items.len;
    try WidgetActions.Fold(engine_context, panel.mMemoryRows.items[editor_row.?].Fold.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mMemoryRows.items.len > top_rows);
    try WidgetActions.Fold(engine_context, panel.mMemoryRows.items[0].Fold.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqual(@as(usize, 1), panel.mMemoryRows.items.len);
    try std.testing.expect(!panel.mMemoryRows.items[0].Filled);
    try std.testing.expectEqual(folded_entities, engine_context.mEditorWorld.NumEntitiesWith(EntityTagComponent));
    //opened again, they are made again
    try WidgetActions.Fold(engine_context, panel.mMemoryRows.items[0].Fold.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqual(top_rows, panel.mMemoryRows.items.len);

    //the video memory tree: everything at the top, opened, what the engine made and what it didn't under it. No texture
    //atlas row: it is only for a backend with an atlas (Backend.AtlasUsage), and the Vulkan one has none
    try std.testing.expectEqual(@as(usize, 1), panel.mVideoRows.items.len);
    try OpenFold(engine_context, panel.mVideoRows.items[0].Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqual(@as(usize, 3), panel.mVideoRows.items.len);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mVideoRows.items[0].Title), "Video memory   "));
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mVideoRows.items[1].Title), "Made by the engine   "));
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mVideoRows.items[2].Title), "Not made by the engine"));
    //a group met since: the tree is built again on the next refresh, and opened down to it, its owner's row is under
    //what the engine made and its own under that
    const group = try engine_context.mGPUCounts.GroupOf(engine_context.Keep(), GPUCounts.ENGINE, "Textures", .Texture);
    engine_context.mGPUCounts.Took(group, 4096);
    engine_context.mGPUCounts.Shrank(group, 2048);
    engine_context.mDT = Scheduler.STATS_REFRESH_SECONDS;
    engine_context.mScheduler.BeginLoop(engine_context, 0, &.{});
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqual(@as(usize, 1), panel.mVideoRows.items.len);
    try OpenFold(engine_context, panel.mVideoRows.items[0].Fold);
    try panel.Update(engine_context, &profiler);
    try OpenFold(engine_context, panel.mVideoRows.items[1].Fold);
    try panel.Update(engine_context, &profiler);
    try OpenFold(engine_context, panel.mVideoRows.items[3].Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqual(@as(usize, 5), panel.mVideoRows.items.len);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mVideoRows.items[3].Title), "Engine (shared)   "));
    try std.testing.expectEqualStrings("Textures   2.0 KB   peak 4.0 KB   texture x1", TextOf(panel.mVideoRows.items[4].Title));
    //let go of, so nothing is left held at the end
    engine_context.mGPUCounts.Gave(group, 2048);

    try profiler.Start(engine_context.Keep(), std.testing.io);
    defer profiler.Stop();
    var loop: Profiler.Site = .{ .mName = "Loop" };
    var inner: Profiler.Site = .{ .mName = "Inner" };
    _ = profiler.Begin(&loop);
    _ = profiler.Begin(&inner);
    profiler.End();
    profiler.End();
    profiler.EndLoop();

    engine_context.mDT = Scheduler.STATS_REFRESH_SECONDS;

    engine_context.mScheduler.BeginLoop(engine_context, 0, &.{});
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mNote), "A pass of the loop, over the last 1:"));
    //the root's row and one for each node
    try std.testing.expectEqual(@as(usize, 3), panel.mLoop.Rows.items.len);
    //the top node's row always has numbers; called once a pass. It starts folded, so the one under it has none yet
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mLoop.Rows.items[1].?.Title), "Loop   "));
    try std.testing.expect(std.mem.endsWith(u8, TextOf(panel.mLoop.Rows.items[1].?.Title), "x1.0"));
    try std.testing.expect(panel.mLoop.Rows.items[2] == null);
    //opened, the row under it is made with its numbers on the next pass
    try WidgetActions.Fold(engine_context, panel.mLoop.Rows.items[1].?.Node.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mLoop.Rows.items[2].?.Title), "Inner   "));

    //a node met later gets its row on the next refresh, under its parent's
    var later: Profiler.Site = .{ .mName = "Later" };
    _ = profiler.Begin(&loop);
    _ = profiler.Begin(&inner);
    _ = profiler.Begin(&later);
    profiler.End();
    profiler.End();
    profiler.End();
    profiler.EndLoop();
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqual(@as(usize, 4), panel.mLoop.Rows.items.len);
    //Inner starts folded, so the row under it isn't made yet
    try std.testing.expect(panel.mLoop.Rows.items[3] == null);
    //Inner opened, then Loop folded: both rows under Loop go
    try WidgetActions.Fold(engine_context, panel.mLoop.Rows.items[2].?.Node.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mLoop.Rows.items[3] != null);
    try WidgetActions.Fold(engine_context, panel.mLoop.Rows.items[1].?.Node.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mLoop.Rows.items[2] == null and panel.mLoop.Rows.items[3] == null);
    try WidgetActions.Fold(engine_context, panel.mLoop.Rows.items[1].?.Node.Content.?, .uninit);
    try panel.Update(engine_context, &profiler);

    //a zone run on a world has the world's name in front, and the line above the tree adds up its time
    var run: Profiler.Site = .{ .mName = "Run" };
    _ = profiler.Begin(&loop);
    const outer = profiler.EnterWorld(engine_context.WorldTag(&engine_context.mGameWorld));
    _ = profiler.Begin(&run);
    profiler.End();
    profiler.LeaveWorld(outer);
    profiler.End();
    profiler.EndLoop();
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mLoop.Rows.items[4].?.Title), "[Game] Run   "));
    try std.testing.expect(std.mem.startsWith(u8, TextOf(panel.mWorlds), "Each world, a pass on average: Game "));

    //a section folded deletes what is in it, its trees with it
    try OpenFold(engine_context, panel.mMemory.Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(!panel.mMemory.Built and panel.mMemoryTree == null and panel.mMemoryRows.items.len == 0);
    //and the window closed deletes everything in every section, back to what it was built with
    try panel.Toggle(engine_context);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(!panel.mTime.Built and !panel.mVideo.Built and panel.mLoop.Tree == null and panel.mVideoTree == null);
    try std.testing.expectEqual(closed_entities, engine_context.mEditorWorld.NumEntitiesWith(EntityTagComponent));
    //opened again, the sections still open have theirs again
    try panel.Toggle(engine_context);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mTime.Built and panel.mVideo.Built and !panel.mMemory.Built);
}

test "above the sections, frames and passes of the loop a second; then each world's last rendered frame, the editor's three or a game's one" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    try engine_context.mUIManager.Init(engine_context);
    try TestAssetManager.Init(engine_context);
    try engine_context.mEditorWorld.Init(engine_context);
    var panel: ProfilerPanel = .{};
    var game_panel: ProfilerPanel = .{};
    defer {
        panel.Deinit(engine_context.ProgramKeep());
        game_panel.Deinit(engine_context.ProgramKeep());
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
    }
    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    panel = try ProfilerPanel.Build(engine_context, scene, .Editor);
    try panel.Toggle(engine_context);
    var profiler: Profiler = .{};
    //World contents opened makes a folded section per world; the Editor world's opened makes its lines
    try OpenFold(engine_context, panel.mContents.Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mGame.Lines == null and panel.mEditor.?.Lines == null);
    try OpenFold(engine_context, panel.mEditor.?.Section.Fold);

    //a second of 64 passes of the loop (a power of two, which adds up to exactly a second), half of them drawn, the
    //last of which drew 42 glyphs
    engine_context.mDT = 1.0 / 64.0;
    for (0..64) |i| {
        if (i % 2 == 1) engine_context.mEngineStats.FrameAcquired();
        engine_context.mEngineStats.EditorWorldStats.mRenderStats.OutputGlyphNum = 42;
        engine_context.mEngineStats.EditorWorldStats.mRenderStats.OverlayBVH = .{ .Nodes = 7, .Leaves = 4, .Depth = 3, .LeafDepths = 10, .Items = 14, .Cost = 6.5 };
        engine_context.mEngineStats.ResetStats();
        engine_context.mEngineStats.CountLoop(engine_context.mDT);
    }
    engine_context.mDT = Scheduler.STATS_REFRESH_SECONDS;
    engine_context.mScheduler.BeginLoop(engine_context, 0, &.{});
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqualStrings("32 FPS   64 passes of the loop a second", TextOf(panel.mRates));
    //the last rendered frame's, kept when the frame's were reset
    const editor = panel.mEditor.?.Lines.?;
    try std.testing.expectEqualStrings("Glyphs: 42", TextOf(editor.Glyphs));
    //each layer's BVH: its deepest and average leaf, then its size; a layer with no tree is all 0. Then both trees' costs
    try std.testing.expectEqualStrings("Overlay BVH: depth 3 (avg 2.5), 7 nodes, 4 leaves of 3.5", TextOf(editor.OverlayBVH));
    try std.testing.expectEqualStrings("Game BVH: depth 0 (avg 0.0), 0 nodes, 0 leaves of 0.0", TextOf(editor.GameBVH));
    try std.testing.expectEqualStrings("BVH cost: overlay 6.5, game 0.0", TextOf(editor.BVHCosts));
    try std.testing.expectEqual(@as(usize, 0), engine_context.mEngineStats.EditorWorldStats.mRenderStats.OutputGlyphNum);
    //the other worlds' sections are still folded, so they have no lines
    try std.testing.expect(panel.mGame.Lines == null and panel.mSimulate.?.Lines == null);
    try std.testing.expect(EditorShell.IsShown(panel.mRates));
    //folded, the Editor world's lines go
    try OpenFold(engine_context, panel.mEditor.?.Section.Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mEditor.?.Lines == null);

    //a game's has only the Game world's
    game_panel = try ProfilerPanel.Build(engine_context, scene, .Game);
    try game_panel.Toggle(engine_context);
    try OpenFold(engine_context, game_panel.mContents.Fold);
    try game_panel.Update(engine_context, &profiler);
    try std.testing.expect(game_panel.mContents.Built);
    try std.testing.expect(game_panel.mEditor == null);
    try std.testing.expect(game_panel.mSimulate == null);
}

test "ticking Measure turns conflict measuring on from fresh counts, and the section shows what it found" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    try engine_context.mUIManager.Init(engine_context);
    try TestAssetManager.Init(engine_context);
    try engine_context.mEditorWorld.Init(engine_context);
    var panel: ProfilerPanel = .{};
    defer {
        panel.Deinit(engine_context.ProgramKeep());
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
    }
    const scene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    const conflicts = &engine_context.mTransactions.mConflicts;
    var profiler: Profiler = .{};

    panel = try ProfilerPanel.Build(engine_context, scene, .Editor);
    try panel.Toggle(engine_context);
    try OpenFold(engine_context, panel.mConflicts.Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(!conflicts.mOn);
    try std.testing.expectEqualStrings("Not measuring", TextOf(panel.mConflictTotal));

    //what the stock Toggle script does when the box is clicked
    _ = try panel.mMeasureBox.AddComponent(engine_context, SelectedTag{});
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(conflicts.mOn);

    //a batch found by measuring: 4 hooks of a loop, 1 of which would conflict, on a transform
    {
        const allocator = engine_context.Keep();
        const entry = try conflicts.mSystems.getOrPut(allocator, "ScriptsProcessor::RunScript(Entity, OnGameTickScript, Game)");
        entry.key_ptr.* = try allocator.dupe(u8, entry.key_ptr.*);
        entry.value_ptr.* = .{ .mBatches = 2, .mHooks = 4, .mConflicts = 1 };
        try entry.value_ptr.mTypes.put(allocator, try allocator.dupe(u8, "ECSComponents.Shared.TransformComponent"), 1);
    }
    engine_context.mDT = Scheduler.STATS_REFRESH_SECONDS;
    engine_context.mScheduler.BeginLoop(engine_context, 0, &.{});
    try panel.Update(engine_context, &profiler);
    try std.testing.expectEqualStrings("1 of 4 hooks would conflict (25.0%), 0 would run on their own", TextOf(panel.mConflictTotal));
    try std.testing.expectEqualStrings("RunScript(Entity, OnGameTickScript, Game): 1 of 4 would conflict, 0 on their own, 2 runs, mostly on TransformComponent", TextOf(panel.mConflictLines[0]));

    //folded, the box goes but measuring stays on; opened again, the box is made ticked
    try OpenFold(engine_context, panel.mConflicts.Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(!panel.mConflicts.Built and conflicts.mOn);
    try OpenFold(engine_context, panel.mConflicts.Fold);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(panel.mMeasureBox.HasComponent(SelectedTag) and conflicts.mOn);

    try panel.mMeasureBox.RemoveComponentSync(engine_context, SelectedTag);
    try panel.Update(engine_context, &profiler);
    try std.testing.expect(!conflicts.mOn);
}
