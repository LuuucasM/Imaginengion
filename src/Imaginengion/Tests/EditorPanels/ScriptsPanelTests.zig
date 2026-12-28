//! The Scripts panel in the editor's own UI (EditorPanels/ScriptsPanel.zig): the lines saying what is selected and why
//! there is nothing to list, a row per script, built again when the selection or its scripts change, Delete through a
//! row's menu, and hiding it from the Window menu. Script children are made directly, since adding a real script
//! compiles it. No window needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const UIManager = @import("../../UI/UIManager.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptsProcessor = @import("../../Scripts/ScriptsProcessor.zig");
const ScriptAsset = @import("../../ECSComponents/AComponents.zig").ScriptAsset;
const Compiling = @import("../Scripts/Compiling.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const ScriptsPanel = @import("../../EditorPanels/ScriptsPanel.zig");
const SelectedObject = @import("../../Programs/EditorProgram.zig").SelectedObject;
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TextComponent = EntityComponents.TextComponent;
const LayoutComponent = EntityComponents.LayoutComponent;

const TestPanel = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = undefined,
    mPanel: ScriptsPanel = .{},

    fn Init() !*TestPanel {
        const self = try std.heap.page_allocator.create(TestPanel);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try engine_context.mUIManager.Init(engine_context);
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        //the shell's tab page
        const page = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
        self.mPanel = try ScriptsPanel.Build(engine_context, page);
        return self;
    }

    fn Deinit(self: *TestPanel) void {
        const engine_context = self.mEngineContext;
        self.mPanel.Deinit(engine_context.ProgramKeep());
        engine_context.mEditorWorld.Deinit(engine_context);
        engine_context.mUIManager.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    /// A script child of `entity`, named `name`, the way AddScript makes one but without a script asset
    fn AddScript(self: *TestPanel, entity: Entity, name: []const u8) !Entity {
        const script = try entity.CreateChild(self.mEngineContext, .Script, Entity.ScriptConfig);
        try script.SetName(self.mEngineContext, name);
        return script;
    }

    fn Update(self: *TestPanel, selected: ?SelectedObject) !void {
        try self.mPanel.Update(self.mEngineContext, selected);
    }

    /// The text of every line there is: each script's name, and what is said under it
    fn RowTexts(self: *TestPanel, out: [][]const u8) usize {
        const rows = self.mPanel.mRows orelse return 0;
        var count: usize = 0;
        var children = rows.GetIterator(.Child);
        while (children.next()) |row| : (count += 1) {
            if (count >= out.len) continue;
            const label = UIManager.LabelOf(row) orelse {
                out[count] = "";
                continue;
            };
            out[count] = label.GetComponent(TextComponent).?.mText.items;
        }
        return count;
    }

    fn RowNames(self: *TestPanel, out: [][]const u8) usize {
        const rows = self.mPanel.mRows orelse return 0;
        var count: usize = 0;
        var children = rows.GetIterator(.Child);
        while (children.next()) |row| {
            //the line under each, for what there is to say about it
            const is_note = for (self.mPanel.mNotes.items) |note| {
                if (note.Eq(row)) break true;
            } else false;
            if (is_note) continue;
            defer count += 1;
            var parts = row.GetIterator(.Child);
            if (count < out.len) out[count] = parts.next().?.GetComponent(TextComponent).?.mText.items;
        }
        return count;
    }
};

fn TextOf(line: Entity) []const u8 {
    return line.GetComponent(TextComponent).?.mText.items;
}

fn IsFolded(line: Entity) bool {
    return line.GetComponent(LayoutComponent).?.mCollapsed;
}

test "the lines say what is selected and why there is nothing to list" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;

    try test_panel.Update(null);
    try std.testing.expectEqualStrings("Select an object to see its scripts", TextOf(panel.mMessage));
    try std.testing.expect(IsFolded(panel.mTitle));

    const player = try engine_context.mEditorWorld.CreatePlayer(engine_context, Player.DefaultConfig);
    try player.SetName(engine_context, "One");
    try test_panel.Update(.{ .player = player });
    try std.testing.expectEqualStrings("One", TextOf(panel.mTitle));
    try std.testing.expectEqualStrings("No scripts yet", TextOf(panel.mMessage));

    const entity = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try entity.SetName(engine_context, "Hero");
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expectEqualStrings("Hero", TextOf(panel.mTitle));
    try std.testing.expectEqualStrings("No scripts yet", TextOf(panel.mMessage));

    //with a script, there is nothing to explain
    _ = try test_panel.AddScript(entity, "Mover");
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expect(IsFolded(panel.mMessage));
}

test "a row per script, built again when the scripts or the selection change, and Delete through a row's menu" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    const entity = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    const mover = try test_panel.AddScript(entity, "Mover");
    _ = try test_panel.AddScript(entity, "Jumper");
    try test_panel.Update(.{ .entity = entity });

    var names: [8][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), test_panel.RowNames(&names));
    try std.testing.expectEqualStrings("Mover", names[0]);
    try std.testing.expectEqualStrings("Jumper", names[1]);

    //nothing changed: not built again
    const rows = panel.mRows.?;
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expectEqual(rows.mID, panel.mRows.?.mID);

    //a row's Delete is that script
    try std.testing.expectEqual(@as(usize, 2), panel.mItems.items.len);
    const to_delete = panel.ActionOf(panel.mItems.items[0].Item).?;
    try std.testing.expectEqual(mover.mID, to_delete.entity.mID);
    try std.testing.expect(panel.ActionOf(rows) == null);

    //a third script: built again with it, the old rows hidden until they are deleted
    _ = try test_panel.AddScript(entity, "Spinner");
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expect(panel.mRows.?.mID != rows.mID);
    try std.testing.expect(!rows.IsActive());
    try std.testing.expectEqual(@as(usize, 3), test_panel.RowNames(&names));

    //another entity, with none
    const other = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try test_panel.Update(.{ .entity = other });
    try std.testing.expect(panel.mRows == null);
    try std.testing.expectEqual(@as(usize, 0), panel.mItems.items.len);
}

test "the Window menu hides and shows it, and hidden it isn't updated" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const panel = &test_panel.mPanel;
    try std.testing.expect(panel.IsOpen());

    try panel.Toggle(engine_context);
    try std.testing.expect(!panel.IsOpen());
    try test_panel.Update(null);
    try std.testing.expectEqualStrings("", TextOf(panel.mMessage));

    try panel.Toggle(engine_context);
    try test_panel.Update(null);
    try std.testing.expectEqualStrings("Select an object to see its scripts", TextOf(panel.mMessage));
}

/// A script that goes on a scene
const SceneRule = struct {
    mRounds: u32 = 3,
    pub fn OnSceneStart(_: *SceneRule, _: *EngineContext, _: Scene) ScriptABI.ScriptResult {
        return .Continue;
    }
};

test "a script's row says it is compiling, doesn't compile, or is for another kind of object" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var compiling = try Compiling.Begin(engine_context);
    defer compiling.End();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const entity = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    var handles: [2]AssetHandle = undefined;
    for (&handles, [_][]const u8{ "Broken.zig", "Rule.zig" }) |*handle, name| {
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = "//only named, never compiled" });
        const path = try std.fmt.allocPrint(engine_context.Scratch(), ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, name });
        handle.* = try asset_manager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = path, .path_type = .Eng } });
        //the script child's reference
        _ = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle.*);
    }
    var names: [8][]const u8 = undefined;
    try test_panel.Update(.{ .entity = entity });
    try std.testing.expectEqual(@as(usize, 4), test_panel.RowTexts(&names));
    try std.testing.expectEqualStrings("Broken", names[0]);
    try std.testing.expectEqualStrings("compiling...", names[1]);
    try std.testing.expectEqualStrings("Rule", names[2]);
    try std.testing.expectEqualStrings("compiling...", names[3]);

    try compiling.DidNotCompile(ScriptAsset, handles[0]);
    try compiling.Compiled(ScriptAsset, handles[1], &ScriptExport.Exports(SceneRule, "Rule", &.{}).info);
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    try ScriptsProcessor.SyncScripts(engine_context, &.{&engine_context.mEditorWorld});
    try test_panel.Update(.{ .entity = entity });
    _ = test_panel.RowTexts(&names);
    try std.testing.expectEqualStrings("doesn't compile, the log says why", names[1]);
    try std.testing.expectEqualStrings("is a script for a scene, so it doesn't run here", names[3]);
}

/// A script that goes on an entity
const Mover = struct {
    mSpeed: f32 = 3,
    pub fn OnGameTick(_: *Mover, _: *EngineContext, _: Entity) ScriptABI.ScriptResult {
        return .Continue;
    }
};

test "a script's row says its change is compiling or didn't, without its variables' rows being built again" {
    const test_panel = try TestPanel.Init();
    defer test_panel.Deinit();
    const engine_context = test_panel.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Mover.zig", .data = "//only named, never compiled" });
    const handle = try asset_manager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = try std.fmt.allocPrint(engine_context.Scratch(), ".zig-cache/tmp/{s}/Mover.zig", .{tmp.sub_path}), .path_type = .Eng } });
    _ = try asset_manager.mECSManager.AddComponentSync(engine_context, handle.mID, ScriptAsset{ ._Info = &ScriptExport.Exports(Mover, "Mover", &.{}).info });
    const entity = try test_panel.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try ECSObject.Core(Entity).AddScript(entity, engine_context, handle);
    var compiling = try Compiling.Begin(engine_context);
    defer compiling.End();

    var names: [8][]const u8 = undefined;
    try test_panel.Update(.{ .entity = entity });
    _ = test_panel.RowTexts(&names);
    try std.testing.expectEqualStrings("", names[1]);
    const rows = test_panel.mPanel.mRows.?;

    const asset = asset_manager.GetLoadedAsset(ScriptAsset, handle.mID).?;
    try asset_manager.Reload(engine_context, ScriptAsset, handle.mID, false);
    try test_panel.Update(.{ .entity = entity });
    _ = test_panel.RowTexts(&names);
    try std.testing.expect(std.mem.startsWith(u8, names[1], "compiling the change"));

    asset.mChangeFailed = true;
    try std.testing.expect(std.mem.startsWith(u8, asset.ChangeNote(false), "the change doesn't compile"));
    asset.mStopped = true;
    try std.testing.expect(std.mem.startsWith(u8, asset.ChangeNote(false), "stopped"));
    //the same rows all along, so a value being typed isn't interrupted
    try std.testing.expect(rows.Eq(test_panel.mPanel.mRows.?));
}
