//! The Content Browser in the editor's own UI (EditorPanels/ContentBrowserPanel.zig), on a temporary folder: a tile per
//! folder and shown file, folders first and each by name, other files left out, long names shortened, going into a
//! folder and back up by double clicking, a new file showing up once the folder is listed again, files' tiles carrying their path when dragged, going
//! into the engine's assets from the top of the project and back out, no making files while in them, New Scene Layer, New Script, New Enum and New Theme from the pane's menu, the enum file New Enum writes, and a theme opening in the theme editor. Also the Scripts panel taking a drop: which object a script type goes on, and a
//! file that isn't a script ignored (adding a real script compiles it, so that part isn't run here). No window or
//! renderer needed. Run with `zig build test-engine`.
const std = @import("std");
const TestAssetManager = @import("../TestAssetManager.zig");

const EngineContext = @import("../../Core/EngineContext.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const ContentBrowserPanel = @import("../../EditorPanels/ContentBrowserPanel.zig");
const ScriptsPanel = @import("../../EditorPanels/ScriptsPanel.zig");
const EnumAsset = @import("../../ECSComponents/Asset/EnumAsset.zig");
const PointerSystem = @import("../../Pointer/PointerSystem.zig");
const EntityComponents = @import("../../ECSComponents/EComponents.zig");
const TextComponent = EntityComponents.TextComponent;
const LayoutComponent = EntityComponents.LayoutComponent;
const DragSourceComponent = EntityComponents.DragSourceComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const DisabledTag = EntityComponents.DisabledTag;
const EngineFiles = @import("../../GameBuild/EngineFiles.zig");

const TestBrowser = struct {
    mEngineContext: *EngineContext,
    mTmpDir: std.testing.TmpDir,
    mScene: Scene = undefined,
    mPanel: ContentBrowserPanel = .{},

    fn Init() !*TestBrowser {
        const self = try std.heap.page_allocator.create(TestBrowser);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext), .mTmpDir = std.testing.tmpDir(.{}) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        try engine_context.mEditorWorld.Init(engine_context);
        self.mScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
        //the shell's pane
        const page = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
        self.mPanel = try ContentBrowserPanel.Build(engine_context, page, .{});
        return self;
    }

    fn Deinit(self: *TestBrowser) void {
        const engine_context = self.mEngineContext;
        self.mPanel.Deinit(engine_context.ProgramKeep());
        engine_context.mEditorWorld.Deinit(engine_context);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        self.mTmpDir.cleanup();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn Io(self: *TestBrowser) std.Io {
        return self.mEngineContext._Internal.ThreadPool.io();
    }

    fn WriteFile(self: *TestBrowser, sub_path: []const u8) !void {
        try self.mTmpDir.dir.writeFile(self.Io(), .{ .sub_path = sub_path, .data = "" });
    }

    /// Shows the temporary folder as the project
    fn Open(self: *TestBrowser) !void {
        const root = try self.mTmpDir.dir.realPathFileAlloc(self.Io(), ".", self.mEngineContext.Scratch());
        try self.mPanel.SetRoot(self.mEngineContext, root);
    }

    fn Update(self: *TestBrowser) !void {
        try self.mPanel.Update(self.mEngineContext);
    }

    /// A frame long enough for the folder to be due a listing again
    fn UpdateAfterRefresh(self: *TestBrowser) !void {
        const dt = self.mEngineContext.mDT;
        defer self.mEngineContext.mDT = dt;
        self.mEngineContext.mDT = ContentBrowserPanel.REFRESH_SECONDS;
        try self.mPanel.Update(self.mEngineContext);
    }

    /// Each tile's shown name
    fn Names(self: *TestBrowser, out: [][]const u8) usize {
        for (self.mPanel.mTiles.items, 0..) |tile, i| {
            var parts = tile.Entity.GetIterator(.Child);
            _ = parts.next().?; //the icon
            if (i < out.len) out[i] = parts.next().?.GetComponent(TextComponent).?.mText.items;
        }
        return self.mPanel.mTiles.items.len;
    }

    fn Tile(self: *TestBrowser, index: usize) Entity {
        return self.mPanel.mTiles.items[index].Entity;
    }

    /// Whether the pane's menu's items that make a file are all greyed out, or none are. New Scene's never are
    fn ExpectCanMakeFiles(self: *TestBrowser, can: bool) !void {
        const panel = self.mPanel;
        for (panel.mNewScripts ++ [_]Entity{ panel.mNewFolder, panel.mNewEnum, panel.mNewTheme, panel.mImportAseprite }) |item| {
            try std.testing.expectEqual(!can, item.HasComponent(DisabledTag));
        }
        for ([_]Entity{ panel.mNewGameScene, panel.mNewOverlayScene }) |item| {
            try std.testing.expect(!item.HasComponent(DisabledTag));
        }
    }
};

test "a .zig file's icon is read off what the engine's templates write in it" {
    const ZigIcon = ContentBrowserPanel.ZigIcon;
    //every template as the editor's New Script / New Enum writes it
    for (ContentBrowserPanel.SCRIPT_TEMPLATES, [_]ContentBrowserPanel.Icon{ .EntityScript, .SceneScript, .PlayerScript, .GameContextScript, .GameEvent }) |template, icon| {
        try std.testing.expectEqual(icon, ZigIcon(template.Text, "Mover"));
    }
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Enum, ZigIcon("const IM = @import(\"IM\");\npub const Color = enum {\n    Red,\n};\n", "Color"));
    //a data file written as a struct named after the file; the whole file as the struct reads as a plain script
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Data, ZigIcon("const IM = @import(\"IM\");\npub const ItemLooks = struct {\n    Damage: f32 = 5,\n};\n", "ItemLooks"));
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Script, ZigIcon("Damage: f32 = 5,\n", "ItemLooks"));

    //an enum named after another file is not this file's enum, and comments don't count
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Script, ZigIcon("pub const Other = enum { A };\n", "Color"));
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Script, ZigIcon("// fn OnGameTick(owner: IM.Entity)\nconst x = 1;\n", "Mover"));
    //the owner type alone, and only its whole name
    try std.testing.expectEqual(ContentBrowserPanel.Icon.PlayerScript, ZigIcon("pub fn OnGameTick(self: *S, ec: *EC, owner: Player) !R {}\n", "Mover"));
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Script, ZigIcon("pub fn Run(owner: EntityList) void {}\n", "Mover"));
    try std.testing.expectEqual(ContentBrowserPanel.Icon.Script, ZigIcon("", "Empty"));
}

test "object files and the engine's .zig files get their own icons" {
    const browser = try TestBrowser.Init();
    defer browser.Deinit();
    try browser.WriteFile("Hero.imen");
    try browser.WriteFile("Level.imsc");
    try browser.WriteFile("One.impl");
    try browser.WriteFile("Game.imgc");
    try browser.mTmpDir.dir.writeFile(browser.Io(), .{ .sub_path = "Mover.zig", .data = ContentBrowserPanel.SCRIPT_TEMPLATES[0].Text });
    try browser.mTmpDir.dir.writeFile(browser.Io(), .{ .sub_path = "Color.zig", .data = "pub const Color = enum { Red };\n" });
    try browser.Open();
    try browser.Update();

    //the tiles in name order after EngineAssets: Color, Game, Hero, Level, Mover, One
    const want = [_]ContentBrowserPanel.Icon{ .Enum, .GameContextFile, .EntityFile, .SceneFile, .EntityScript, .PlayerFile };
    try std.testing.expectEqual(want.len + 1, browser.mPanel.mTiles.items.len);
    for (want, browser.mPanel.mTiles.items[1..]) |icon, tile| {
        try std.testing.expectEqual(icon, tile.Icon);
    }
}

/// A stand-in font whose letters are all `advance` wide at font size 1, put on every tile's name as the style pass
/// would. The real fonts need the GPU, so the font is an asset whose load has failed, which hands back the default
/// font, filled in here. Its kernings are freed by FreeStandInFont
fn GiveNamesStandInFont(browser: *TestBrowser, advance: f32, size: f32) !void {
    const engine_context = browser.mEngineContext;
    const asset_manager = &engine_context.mAssetManager;
    for (&asset_manager._internal.DefaultTextAsset.mGlyphs) |*glyph| glyph.* = .{
        .mPlaneMin = .{ .x = 0, .y = 0.7 },
        .mPlaneMax = .{ .x = advance, .y = 0 },
        .mAdvance = advance,
        .mKernings = .init(engine_context.Keep()),
    };
    asset_manager._internal.DefaultTextAsset.mHasGlyphs = true;
    //a font file that is there, as making a handle opens it, marked as failed so it is never read
    const font = try asset_manager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = EngineFiles.DEFAULT_FONT, .path_type = .Eng } });
    defer {
        var handle = font;
        handle.ReleaseAsset();
    }
    try asset_manager.MarkLoadFailed(engine_context, @import("../../ECSComponents/AComponents.zig").TextAsset, font.mID);
    for (browser.mPanel.mTiles.items) |tile| {
        var parts = tile.Entity.GetIterator(.Child);
        _ = parts.next().?; //the icon
        const text = parts.next().?.GetComponentMut(TextComponent).?;
        font.RetainAsset();
        text.mTextAssetHandle = font;
        text.mFontSize = size;
    }
}

fn FreeStandInFont(engine_context: *EngineContext) void {
    for (&engine_context.mAssetManager._internal.DefaultTextAsset.mGlyphs) |*glyph| glyph.mKernings.deinit();
    engine_context.mAssetManager._internal.DefaultTextAsset.mHasGlyphs = false;
}

test "a long name goes on to a second line once it has a font, and is cut on that one, keeping its type" {
    const browser = try TestBrowser.Init();
    defer browser.Deinit();
    const engine_context = browser.mEngineContext;
    defer FreeStandInFont(engine_context);
    try browser.WriteFile("Short.png");
    try browser.WriteFile("MediumLengthy.png");
    try browser.WriteFile("AVeryLongFileNameThatGoesOn.png");
    try browser.Open();
    try browser.Update();

    //shown whole while the names have no font
    var names: [8][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), browser.Names(&names));
    try std.testing.expectEqualStrings("AVeryLongFileNameThatGoesOn.png", names[1]);

    //every letter 8 wide: 9 to a line
    try std.testing.expectEqual(@as(f32, 9), @floor(ContentBrowserPanel.NAME_ROOM / 8));
    try GiveNamesStandInFont(browser, 0.5, 16);
    try browser.Update();
    _ = browser.Names(&names);
    try std.testing.expectEqualStrings("AVeryLong\nFil...png", names[1]);
    try std.testing.expectEqualStrings("MediumLen\ngthy.png", names[2]);
    try std.testing.expectEqualStrings("Short.png", names[3]);

    //a smaller font fits more of it: 18 to a line
    for (browser.mPanel.mTiles.items) |tile| {
        var parts = tile.Entity.GetIterator(.Child);
        _ = parts.next().?;
        parts.next().?.GetComponentMut(TextComponent).?.mFontSize = 8;
    }
    try browser.Update();
    _ = browser.Names(&names);
    try std.testing.expectEqualStrings("AVeryLongFileNameT\nhatGoesOn.png", names[1]);
    try std.testing.expectEqualStrings("MediumLengthy.png", names[2]);
}
test "a tile per folder and shown file, folders first, each by name, others left out and long names shortened" {
    const browser = try TestBrowser.Init();
    defer browser.Deinit();

    //nothing open yet
    try browser.Update();
    try std.testing.expectEqualStrings("Open a project to see its files", browser.mPanel.mMessage.GetComponent(TextComponent).?.mText.items);

    try browser.mTmpDir.dir.createDirPath(browser.Io(), "Sprites");
    try browser.WriteFile("Mover.zig");
    try browser.WriteFile("Level.imsc");
    try browser.WriteFile("hero.png");
    try browser.WriteFile("sky.jpg");
    try browser.WriteFile("PHOTO.JPG");
    try browser.WriteFile("notes.txt");
    try browser.WriteFile("AVeryLongFileName.png");
    try browser.Open();
    try browser.Update();

    //the engine's assets first, at the top of the project
    var names: [16][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 8), browser.Names(&names));
    try std.testing.expectEqualStrings("EngineAssets", names[0]);
    try std.testing.expectEqualStrings("Sprites", names[1]);
    //as much of the start of the name as fits the tile with "..." and its type, measured in the font it is drawn in
    try std.testing.expectEqualStrings("AVeryLongFileName.png", names[2]);
    try std.testing.expectEqualStrings("Level.imsc", names[3]);
    try std.testing.expectEqualStrings("Mover.zig", names[4]);
    try std.testing.expectEqualStrings("PHOTO.JPG", names[5]);
    try std.testing.expectEqualStrings("hero.png", names[6]);
    try std.testing.expectEqualStrings("sky.jpg", names[7]);
    try std.testing.expect(browser.mPanel.mMessage.GetComponent(LayoutComponent).?.mCollapsed);

    //a file's tile carries its path when dragged, a folder's isn't dragged at all
    try std.testing.expect(!browser.Tile(0).HasComponent(DragSourceComponent));
    try std.testing.expect(!browser.Tile(1).HasComponent(DragSourceComponent));
    try std.testing.expect(browser.Tile(4).HasComponent(DragSourceComponent));
    try std.testing.expectEqualStrings("Mover.zig", browser.Tile(4).GetComponent(FileRefComponent).?.mRelPath.items);
    try std.testing.expectEqual(.Prj, browser.Tile(4).GetComponent(FileRefComponent).?.mPathType);

    //nothing changed: not built again, even once the folder is listed again
    const grid = browser.mPanel.mGrid.?;
    try browser.Update();
    try browser.UpdateAfterRefresh();
    try std.testing.expectEqual(grid.mID, browser.mPanel.mGrid.?.mID);
    //a new file: not seen until the folder is listed again, then built again with it
    try browser.WriteFile("Jump.wav");
    try browser.Update();
    try std.testing.expectEqual(grid.mID, browser.mPanel.mGrid.?.mID);
    try browser.UpdateAfterRefresh();
    try std.testing.expect(browser.mPanel.mGrid.?.mID != grid.mID);
    try std.testing.expectEqual(@as(usize, 9), browser.Names(&names));
    //a theme file too, for a style to name
    try browser.WriteFile("Look.imtheme");
    try browser.UpdateAfterRefresh();
    try std.testing.expectEqual(@as(usize, 10), browser.Names(&names));
}

test "double clicking a folder goes into it, Back comes up again, and a single click does nothing" {
    const browser = try TestBrowser.Init();
    defer browser.Deinit();
    const engine_context = browser.mEngineContext;
    try browser.mTmpDir.dir.createDirPath(browser.Io(), "Sprites");
    try browser.WriteFile("Sprites/hero.png");
    try browser.Open();
    try browser.Update();
    const root_len = browser.mPanel.CurrentPath().len;

    try std.testing.expect(browser.mPanel.ActionOf(browser.Tile(1), 1) == null);
    const enter = browser.mPanel.ActionOf(browser.Tile(1), 2).?;
    try browser.mPanel.Run(engine_context, enter);
    try browser.Update();
    try std.testing.expect(std.mem.endsWith(u8, browser.mPanel.CurrentPath(), "/Sprites"));

    //Back first, then the folder's file, whose path is from the project's folder
    var names: [8][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), browser.Names(&names));
    try std.testing.expectEqualStrings("Back", names[0]);
    try std.testing.expectEqualStrings("Sprites/hero.png", browser.Tile(1).GetComponent(FileRefComponent).?.mRelPath.items);

    try browser.mPanel.Run(engine_context, browser.mPanel.ActionOf(browser.Tile(0), 2).?);
    try browser.Update();
    try std.testing.expectEqual(root_len, browser.mPanel.CurrentPath().len);
    try std.testing.expectEqualStrings("Sprites", (blk: {
        _ = browser.Names(&names);
        break :blk names[1];
    }));

    //the pane's menu
    try std.testing.expect(browser.mPanel.ActionOf(browser.mPanel.mNewFolder, 1).? == .NewFolder);
    try std.testing.expect(browser.mPanel.ActionOf(browser.mPanel.mNewGameScene, 1).? == .NewGameScene);
    try std.testing.expect(browser.mPanel.ActionOf(browser.mPanel.mNewOverlayScene, 1).? == .NewOverlayScene);
    for (browser.mPanel.mNewScripts, 0..) |item, i| {
        try std.testing.expectEqual(i, browser.mPanel.ActionOf(item, 1).?.NewScript);
    }
    try std.testing.expect(browser.mPanel.ActionOf(browser.mPanel.mNewEnum, 1).? == .NewEnum);
    try std.testing.expect(browser.mPanel.ActionOf(browser.mPanel.mNewTheme, 1).? == .NewTheme);
}

test "double clicking a theme opens it in the theme editor" {
    const browser = try TestBrowser.Init();
    defer browser.Deinit();
    try browser.WriteFile("Menu.imtheme");
    try browser.Open();
    try browser.Update();
    try std.testing.expect(browser.mPanel.ActionOf(browser.Tile(1), 1) == null);
    try std.testing.expectEqual(1, browser.mPanel.ActionOf(browser.Tile(1), 2).?.OpenTheme);
}

test "New Enum writes an enum named after its file, which the editor can read the values of" {
    const allocator = std.testing.allocator;
    const text = try ContentBrowserPanel.EnumFileText(allocator, "GameState");
    defer allocator.free(text);
    const source = try allocator.dupeSentinel(u8, text, 0);
    defer allocator.free(source);
    const names = try EnumAsset.ParseNames(allocator, source, "GameState");
    defer allocator.free(names);
    try std.testing.expectEqual(@as(usize, 2), names.len);
    try std.testing.expectEqualStrings("First", names[0]);
    try std.testing.expectEqualStrings("Second", names[1]);
}

test "EngineAssets goes into the engine's assets, whose files are engine files, and Back from its top comes out to the project" {
    const browser = try TestBrowser.Init();
    defer browser.Deinit();
    const engine_context = browser.mEngineContext;
    //the temporary folder is the engine's folder as well as the project's
    const cwd = try browser.mTmpDir.dir.realPathFileAlloc(browser.Io(), ".", engine_context.Scratch());
    engine_context.mAssetManager.mCWDPath.clearRetainingCapacity();
    try engine_context.mAssetManager.mCWDPath.appendSlice(engine_context.Keep(), cwd);
    try browser.mTmpDir.dir.createDirPath(browser.Io(), "src/Imaginengion/EngineAssets/textures");
    try browser.WriteFile("src/Imaginengion/EngineAssets/textures/White.png");
    try browser.WriteFile("hero.png");
    try browser.Open();
    try browser.Update();
    const root_len = browser.mPanel.CurrentPath().len;
    try browser.ExpectCanMakeFiles(true);

    try browser.mPanel.Run(engine_context, browser.mPanel.ActionOf(browser.Tile(0), 2).?);
    try browser.Update();
    try std.testing.expect(std.mem.endsWith(u8, browser.mPanel.CurrentPath(), "src/Imaginengion/EngineAssets"));
    try browser.ExpectCanMakeFiles(false);
    try std.testing.expectEqual(.Eng, browser.mPanel.CurrentPathType());
    var names: [8][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), browser.Names(&names));
    try std.testing.expectEqualStrings("Back", names[0]);
    try std.testing.expectEqualStrings("textures", names[1]);

    //a file in it: its path is from the engine's folder
    try browser.mPanel.Run(engine_context, browser.mPanel.ActionOf(browser.Tile(1), 2).?);
    try browser.Update();
    const white = browser.Tile(1).GetComponent(FileRefComponent).?;
    try std.testing.expectEqualStrings("src/Imaginengion/EngineAssets/textures/White.png", white.mRelPath.items);
    try std.testing.expectEqual(.Eng, white.mPathType);
    try browser.ExpectCanMakeFiles(false);

    //Back up to its top, then out to the top of the project
    try browser.mPanel.Run(engine_context, .Up);
    try browser.Update();
    try std.testing.expect(std.mem.endsWith(u8, browser.mPanel.CurrentPath(), "src/Imaginengion/EngineAssets"));
    try browser.mPanel.Run(engine_context, .Up);
    try browser.Update();
    try std.testing.expectEqual(root_len, browser.mPanel.CurrentPath().len);
    try std.testing.expectEqual(.Prj, browser.mPanel.CurrentPathType());
    try std.testing.expectEqualStrings("EngineAssets", (blk: {
        _ = browser.Names(&names);
        break :blk names[0];
    }));
    try browser.ExpectCanMakeFiles(true);

    //a project opened while in the engine's assets starts at its own top
    try browser.mPanel.Run(engine_context, .EnterEngineAssets);
    try browser.ExpectCanMakeFiles(false);
    try browser.Open();
    try browser.ExpectCanMakeFiles(true);
}

test "the Scripts panel takes each kind of script onto its kind of object, and nothing else" {
    //the turned-down drop's warning is expected; kept off the build runner's output (see TmplTests)
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    try std.testing.expectEqual(.entity, ScriptsPanel.ScriptOwnerOf(.Entity));
    try std.testing.expectEqual(.scene_layer, ScriptsPanel.ScriptOwnerOf(.Scene));
    try std.testing.expectEqual(.player, ScriptsPanel.ScriptOwnerOf(.Player));
    try std.testing.expectEqual(.gamecontext, ScriptsPanel.ScriptOwnerOf(.GameContext));

    //a texture carried over it: not taken, so it never gets a drop
    const browser = try TestBrowser.Init();
    defer browser.Deinit();
    const engine_context = browser.mEngineContext;
    const page = try browser.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try page.AddComponent(engine_context, LayoutComponent{ .mArrange = .Column });
    var scripts = try ScriptsPanel.Build(engine_context, page);
    defer scripts.Deinit(engine_context.ProgramKeep());
    const texture = try browser.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try texture.AddComponent(engine_context, try FileRefComponent.Init(texture.KeepFor(FileRefComponent), "hero.png", .Prj));
    const script = try browser.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try script.AddComponent(engine_context, try FileRefComponent.Init(script.KeepFor(FileRefComponent), "Mover.zig", .Prj));

    const drop_target = scripts.mArea.GetComponent(EntityComponents.DropTargetComponent).?.*;
    try std.testing.expect(!PointerSystem.Takes(drop_target, texture));
    try std.testing.expect(PointerSystem.Takes(drop_target, script));
}
