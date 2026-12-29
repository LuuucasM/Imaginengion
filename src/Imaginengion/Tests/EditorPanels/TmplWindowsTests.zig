//! The template windows' undo (EditorPanels/TmplWindows.zig): opening and closing a window as steps, on the template's own
//! objects each time, the window an undone edit was in coming to the front, closing always saving, and the history starting with
//! the first window and ending with the last. Whole windows are built, with nothing drawn. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const Histories = @import("../../Undo/Histories.zig");
const HistoryBuffer = @import("../../Undo/HistoryBuffer.zig");
const TmplWindows = @import("../../EditorPanels/TmplWindows.zig");
const TmplEditPanel = @import("../../EditorPanels/TmplEditPanel.zig");
const TextSerializer = @import("../../Serializer/TextSerializer.zig");
const WidgetActions = @import("../../UI/WidgetActions.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const AssetMetaData = @import("../../ECSComponents/AComponents.zig").AssetMetaData;

/// In place of the save notice: how often it said something
const Notice = struct {
    mShown: usize = 0,

    pub fn Show(self: *Notice, _: *EngineContext, comptime _: []const u8, _: anytype) !void {
        self.mShown += 1;
    }
};

const TestWindows = struct {
    mEngineContext: *EngineContext,
    mHistories: Histories = .{},
    mTmpDir: std.testing.TmpDir,
    mWindows: TmplWindows = .{},
    mNotice: Notice = .{},

    fn Init() !*TestWindows {
        const self = try std.heap.page_allocator.create(TestWindows);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mTmpDir = std.testing.tmpDir(.{}) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        //UUIDs and file reads/writes go through the context's Io, which forwards to this
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mTmplEditWorld.Init(engine_context);
        //where what goes in the files is made
        try engine_context.mSimulateWorld.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mHistories.Init(engine_context.Keep());
        engine_context.mHistories = &self.mHistories;
        self.mWindows.mCameraScene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mWindows.mUIScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        return self;
    }

    fn Deinit(self: *TestWindows) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mWindows.Deinit(engine_context);
        engine_context.mHistories = null;
        self.mHistories.Deinit(engine_context);
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mSimulateWorld.Deinit(engine_context);
        engine_context.mTmplEditWorld.Deinit(engine_context);
        engine_context.mSerializer.Deinit(keep_allocator);
        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// Writes `object` to a template file and hands back a handle to it, the caller's
    fn Write(self: *TestWindows, object: anytype, name: []const u8) !AssetHandle {
        const engine_context = self.mEngineContext;
        const path = try std.fmt.allocPrint(engine_context.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ self.mTmpDir.sub_path, name });
        try TextSerializer.SerializeECSObject(engine_context, object, path);
        return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = path, .path_type = .Eng } });
    }

    /// An entity template called `name`, with a child
    fn EntityTmpl(self: *TestWindows, name: []const u8) !AssetHandle {
        const engine_context = self.mEngineContext;
        const scene = try engine_context.mSimulateWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        const entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        try entity.SetName(engine_context, name);
        _ = try entity.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
        return try self.Write(entity, try std.fmt.allocPrint(engine_context.Scratch(), "{s}.imen", .{name}));
    }

    /// Opens a window as double clicking the file does, which hands over a reference of its own
    fn Open(self: *TestWindows, tmpl: AssetHandle) !void {
        tmpl.RetainAsset();
        try self.mWindows.Open(self.mEngineContext, tmpl);
        try self.Frame();
    }

    /// Clicks the X of `tmpl`'s window
    fn Close(self: *TestWindows, tmpl: AssetHandle) !void {
        try WidgetActions.CloseWindow(self.mEngineContext, self.PanelOf(tmpl).?.mWindow);
        try self.Frame();
    }

    fn GoOver(self: *TestWindows, steps: i32) !void {
        self.mWindows.Ask(steps);
        try self.Frame();
    }

    /// A pass of the editor's loop, as far as the windows go
    fn Frame(self: *TestWindows) !void {
        const engine_context = self.mEngineContext;
        try self.mWindows.Update(engine_context, &self.mNotice);
        try engine_context.mTmplEditWorld.ProcessDeletes(engine_context);
        try engine_context.mEditorWorld.ProcessDeletes(engine_context);
    }

    fn PanelOf(self: *TestWindows, tmpl: AssetHandle) ?*TmplEditPanel {
        for (self.mWindows.mPanels.items) |*panel| {
            if (panel.IsTmpl(tmpl)) return panel;
        }
        return null;
    }

    fn RootOf(self: *TestWindows, tmpl: AssetHandle) Entity {
        return self.PanelOf(tmpl).?.mRoot.entity;
    }

    fn Rename(self: *TestWindows, tmpl: AssetHandle, name: []const u8) !void {
        const root = self.RootOf(tmpl);
        try Histories.Record(self.mEngineContext, root, "Rename", SetName, .{ self.mEngineContext, root, name });
    }

    /// Whether `tmpl`'s file has `text` in it
    fn IsInFile(self: *TestWindows, tmpl: AssetHandle, text: []const u8) !bool {
        const engine_context = self.mEngineContext;
        const contents = try std.Io.Dir.cwd().readFileAlloc(engine_context.Io(), tmpl.GetFileMetaData().mRelPath.items, engine_context.Scratch(), .unlimited);
        return std.mem.indexOf(u8, contents, text) != null;
    }

    fn Buffer(self: *TestWindows) *HistoryBuffer {
        return self.mHistories.Tmpls(self.mEngineContext).mBuffer;
    }

    fn DepthOf(self: *TestWindows, tmpl: AssetHandle) f32 {
        return self.PanelOf(tmpl).?.mWindow.GetComponent(EntityComponents.TransformComponent).?.GetTranslation().z;
    }

    fn Refs(self: *TestWindows, tmpl: AssetHandle) usize {
        return @intCast(self.mEngineContext.mAssetManager.mECSManager.GetComponent(AssetMetaData, tmpl.mID).?.mRefs);
    }
};

fn SetName(engine_context: *EngineContext, entity: Entity, name: []const u8) !void {
    try entity.SetName(engine_context, name);
}

test "a window opened, edited in and closed comes back, loses its edit and closes, one undo each, and all of it again by redo" {
    const fixture = try TestWindows.Init();
    defer fixture.Deinit();
    var a = try fixture.EntityTmpl("Goblin");
    defer a.ReleaseAsset();
    var b = try fixture.EntityTmpl("Coin");
    defer b.ReleaseAsset();

    try fixture.Open(a);
    //there is nothing to undo in the first window but what is done in it
    try std.testing.expect(fixture.Buffer().ToUndo() == null);
    try fixture.Rename(a, "Orc");
    try fixture.Open(b);
    const coin = fixture.RootOf(b);
    try fixture.Rename(b, "Gem");
    try fixture.Close(b);
    try std.testing.expect(fixture.PanelOf(b) == null and !coin.IsActive());
    try std.testing.expect(try fixture.IsInFile(b, "Gem"));
    for ([_][]const u8{ "Rename", "Open Template Coin", "Rename", "Close Template Coin" }, fixture.Buffer().mSteps.items) |name, step| {
        try std.testing.expectEqualStrings(name, step.mName);
    }

    for (0..2) |_| {
        try fixture.GoOver(-1);
        //on the same objects as before
        try std.testing.expect(fixture.RootOf(b).Eq(coin));
        try std.testing.expectEqualStrings("Gem", coin.GetName());
        try std.testing.expect(fixture.PanelOf(b).?.IsOpen());
        try fixture.GoOver(-1);
        try std.testing.expectEqualStrings("Coin", coin.GetName());
        try fixture.GoOver(-1);
        try std.testing.expect(fixture.PanelOf(b) == null and !coin.IsActive());
        //closing saves, however it closes
        try std.testing.expect(!try fixture.IsInFile(b, "Gem"));
        try std.testing.expectEqualStrings("Orc", fixture.RootOf(a).GetName());
        try fixture.GoOver(-1);
        try std.testing.expectEqualStrings("Goblin", fixture.RootOf(a).GetName());
        //nothing before that, the first window stays
        try fixture.GoOver(-1);
        try std.testing.expect(fixture.PanelOf(a) != null);

        try fixture.GoOver(1);
        try std.testing.expectEqualStrings("Orc", fixture.RootOf(a).GetName());
        try fixture.GoOver(1);
        try std.testing.expectEqualStrings("Coin", fixture.RootOf(b).GetName());
        //two at once
        try fixture.GoOver(2);
        try std.testing.expect(fixture.PanelOf(b) == null);
        try std.testing.expect(try fixture.IsInFile(b, "Gem"));
    }
}

test "the window an undone or redone edit was in comes to the front" {
    const fixture = try TestWindows.Init();
    defer fixture.Deinit();
    var a = try fixture.EntityTmpl("Goblin");
    defer a.ReleaseAsset();
    var b = try fixture.EntityTmpl("Coin");
    defer b.ReleaseAsset();
    try fixture.Open(a);
    try fixture.Open(b);
    try fixture.Rename(a, "Orc");
    try fixture.Rename(b, "Gem");
    try std.testing.expect(fixture.DepthOf(b) > fixture.DepthOf(a));

    try fixture.GoOver(-2);
    try std.testing.expect(fixture.DepthOf(a) > fixture.DepthOf(b));
    try fixture.GoOver(2);
    try std.testing.expect(fixture.DepthOf(b) > fixture.DepthOf(a));
    //what is on something inside the template is in its window too
    var children = fixture.RootOf(a).GetIterator(.Child);
    const child = children.next().?;
    try Histories.Record(fixture.mEngineContext, child, "Rename", SetName, .{ fixture.mEngineContext, child, "Sword" });
    try WidgetActions.OpenWindow(fixture.mEngineContext, fixture.PanelOf(b).?.mWindow);
    try fixture.GoOver(-1);
    try std.testing.expect(fixture.DepthOf(a) > fixture.DepthOf(b));
}

test "closing the last window clears the history, and the first one closed can still come back while another is open" {
    const fixture = try TestWindows.Init();
    defer fixture.Deinit();
    var a = try fixture.EntityTmpl("Goblin");
    defer a.ReleaseAsset();
    var b = try fixture.EntityTmpl("Coin");
    defer b.ReleaseAsset();
    const refs = fixture.Refs(a);
    try fixture.Open(a);
    try fixture.Rename(a, "Orc");
    try fixture.Open(b);
    try fixture.Close(a);
    try fixture.GoOver(-1);
    try std.testing.expectEqualStrings("Orc", fixture.RootOf(a).GetName());
    try fixture.GoOver(1);

    try fixture.Close(b);
    try std.testing.expectEqual(@as(usize, 0), fixture.mWindows.mPanels.items.len);
    try std.testing.expect(fixture.Buffer().ToUndo() == null and fixture.Buffer().ToRedo() == null);
    try fixture.GoOver(-1);
    try std.testing.expectEqual(@as(usize, 0), fixture.mWindows.mPanels.items.len);
    //nothing holds on to the templates any more
    try std.testing.expectEqual(refs, fixture.Refs(a));
    try std.testing.expectEqual(refs, fixture.Refs(b));
    try std.testing.expectEqual(@as(usize, 0), fixture.mEngineContext.mTmplEditWorld.NumEntitiesWith(EntityComponents.TransformComponent));
}

test "a window of every kind of template closes, comes back and goes again" {
    const fixture = try TestWindows.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    const source = &engine_context.mSimulateWorld;
    var first = try fixture.EntityTmpl("Goblin");
    defer first.ReleaseAsset();
    try fixture.Open(first);

    const hud = try source.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    _ = try hud.CreateEntity(engine_context, Entity.DefaultConfig);
    var tmpls = [_]AssetHandle{
        try fixture.Write(hud, "Hud.imsc"),
        try fixture.Write(try source.CreatePlayer(engine_context, Player.DefaultConfig), "Hero.impl"),
        try fixture.Write(try source.CreateGameContext(engine_context, GameContext.DefaultConfig), "Rules.imgc"),
        try fixture.EntityTmpl("Coin"),
    };
    defer for (&tmpls) |*tmpl| tmpl.ReleaseAsset();
    for (tmpls) |tmpl| {
        try fixture.Open(tmpl);
        const root = fixture.PanelOf(tmpl).?.mRoot;
        const windows = fixture.mWindows.mPanels.items.len;
        try fixture.Close(tmpl);
        try fixture.GoOver(-1);
        try std.testing.expect(fixture.PanelOf(tmpl).?.mRoot.Eq(root) and root.IsActive());
        try std.testing.expectEqual(windows, fixture.mWindows.mPanels.items.len);
        try fixture.GoOver(-1);
        try std.testing.expect(fixture.PanelOf(tmpl) == null and !root.IsActive());
        try fixture.GoOver(1);
        try std.testing.expect(root.IsActive());
    }
    try std.testing.expectEqual(@as(usize, 5), fixture.mWindows.mPanels.items.len);
}

test "putting a template in another is a step, and one that can't go there is none" {
    const fixture = try TestWindows.Init();
    defer fixture.Deinit();
    const engine_context = fixture.mEngineContext;
    var goblin = try fixture.EntityTmpl("Goblin");
    defer goblin.ReleaseAsset();
    var coin = try fixture.EntityTmpl("Coin");
    defer coin.ReleaseAsset();
    var hero = try fixture.Write(try engine_context.mSimulateWorld.CreatePlayer(engine_context, Player.DefaultConfig), "Hero.impl");
    defer hero.ReleaseAsset();
    try fixture.Open(goblin);
    const refs = fixture.Refs(coin);

    //a player's file does nothing on an entity's row
    for ([_]AssetHandle{ hero, coin }) |tmpl| {
        const row = try fixture.mWindows.mUIScene.CreateEntity(engine_context, Entity.BlankConfig);
        var ref = EntityComponents.FileRefComponent{ .mPathType = .Eng };
        try ref.mRelPath.appendSlice(row.KeepFor(EntityComponents.FileRefComponent), tmpl.GetFileMetaData().mRelPath.items);
        _ = try row.AddComponent(engine_context, ref);
        const panel = fixture.PanelOf(goblin).?;
        try panel.OnDrop(engine_context, panel.mTrees.entity.mRows.items[0].Header, .{ .mSource = row, .mPosition = .{ .x = 0, .y = 0, .z = 0 } });
        try fixture.Frame();
    }
    try std.testing.expectEqual(@as(usize, 1), fixture.Buffer().mSteps.items.len);
    try std.testing.expectEqualStrings("Put Coin in Goblin", fixture.Buffer().ToUndo().?.mName);
    const nested = fixture.PanelOf(goblin).?.mSelected.?.entity;
    try std.testing.expect(nested.GetParent().?.Eq(fixture.RootOf(goblin)));
    //in the template's scene as anything else in it, which something put under it goes in too
    try std.testing.expect(nested.GetComponent(EntityComponents.EntitySceneComponent).?.mScene.Eq(fixture.PanelOf(goblin).?.mEntityScene.?));
    _ = try Histories.Record(engine_context, nested, "New Child", Entity.CreateChild, .{ nested, engine_context, .Entity, Entity.DefaultConfig });
    try fixture.GoOver(-1);

    try fixture.GoOver(-1);
    try std.testing.expect(!nested.IsActive());
    try std.testing.expect(fixture.PanelOf(goblin) != null);
    try fixture.GoOver(1);
    try std.testing.expectEqual(coin.mID, nested.GetComponent(EntityComponents.TmplRefComponent).?.mTmpl.mID);
    try fixture.GoOver(-1);
    //the step that could be redone has it still, until something else is done
    try fixture.Rename(goblin, "Orc");
    try std.testing.expectEqual(refs, fixture.Refs(coin));
}
