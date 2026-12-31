//! The Content Browser, in the editor's own UI, in the shell's Content Browser pane: the open project's files, one
//! folder at a time, as a grid of tiles (an icon and the file's name). Folders come first, then files, each by name,
//! and only the kinds the editor uses are shown: folders, textures (.png, .jpg), object files (.imen, .imsc...), scripts
//! (.zig), audio, fonts (.ttf, .otf), themes (.imtheme, for a StyleComponent's Theme) and sprite animations (.flip). Double clicking a folder goes into it, Back goes up a folder, an object file opens as a
//! template, and a theme opens in the theme editor. Every file's tile can be dragged, carrying the file (FileRefComponent), e.g. a script onto the Scripts
//! panel. At the top of the project an EngineAssets tile goes into the engine's own assets (the white texture, the
//! fonts...), browsed the same way, its files carried as engine files; Back from its top comes out to the project. Right clicking the pane offers New Folder, New Scene (a game or overlay scene), New Script: a copy of one of the engine's script
//! templates, New Enum: an enum file with the enum named after the file, New Theme: a theme file with no
//! styles yet, and Import Aseprite Sheet: a .flip file made
//! from a .json Aseprite exported (Animation/AsepriteImport.zig), each named and put where the save dialog says (the
//! folder being shown to start with). In the engine's assets the items that make a file are greyed out: they are the
//! engine's, not the project's. Every REFRESH_SECONDS, and straight away after going to another folder or
//! making a file, the folder is listed and checked against the tiles, so files added or removed on disk show up
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const Project = @import("../Core/Project.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const AManager = @import("../ECSManagers/AManager.zig");
const Serializer = @import("../Serializer/Serializer.zig");
const ThemeAsset = @import("../ECSComponents/Asset/ThemeAsset.zig");
const SpriteAnimAsset = @import("../ECSComponents/Asset/SpriteAnimAsset.zig");
const AsepriteImport = @import("../Animation/AsepriteImport.zig");
const UIManager = @import("../UI/UIManager.zig");
const TextLayout = @import("../Renderer/TextLayout.zig");
const TextAsset = @import("../ECSComponents/Asset/TextAsset.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const DragSourceComponent = EntityComponents.DragSourceComponent;
const FileRefComponent = EntityComponents.FileRefComponent;
const TextComponent = EntityComponents.TextComponent;

const ContentBrowserPanel = @This();

/// How wide a tile is, and the gap between tiles
const TILE_WIDTH: f32 = 80;
const TILE_GAP: f32 = 4;
/// How wide a line of a tile's name can be: the tile less its padding on both sides (Widgets.Tile). A wider name goes
/// on to the next line
pub const NAME_ROOM: f32 = TILE_WIDTH - Widgets.PADDING;
/// How many lines a tile's name can take: a longer one is cut on the last, with "..." in it
pub const NAME_LINES = 2;
/// The longest file type, dot included, a shortened name keeps at its end
const MAX_EXTENSION_LEN = 5;
/// The engine's assets folder, from the engine's folder (an engine file's path starts with it)
const ENGINE_ASSETS_PATH = "src/Imaginengion/EngineAssets";
/// How often the folder is listed again to catch files changed on disk. Listing it is OS calls (open, read, close), too
/// much to do every frame for something that changes this rarely
pub const REFRESH_SECONDS: f32 = 0.5;

/// What New Script makes: one of the engine's templates (Scripts/Templates/), a script for one kind of object, with
/// every hook that kind of object has written out, or a game event
pub const ScriptTemplate = struct {
    /// its item in New Script
    Name: []const u8,
    Text: []const u8,
};

pub const SCRIPT_TEMPLATES = [_]ScriptTemplate{
    .{ .Name = "Entity Script", .Text = @embedFile("../Scripts/Templates/EntityScript.zig") },
    .{ .Name = "Scene Script", .Text = @embedFile("../Scripts/Templates/SceneScript.zig") },
    .{ .Name = "Player Script", .Text = @embedFile("../Scripts/Templates/PlayerScript.zig") },
    .{ .Name = "Game Context Script", .Text = @embedFile("../Scripts/Templates/GameContextScript.zig") },
    //not a script but what scripts send each other, see Scripts/GameEvents.zig
    .{ .Name = "Game Event", .Text = @embedFile("../Scripts/Templates/GameEvent.zig") },
};

/// What New Enum writes, with ENUM_TEMPLATE_NAME swapped for the file's name, which an enum file's enum is named
/// after (see ECSComponents/Asset/EnumAsset.zig)
const ENUM_TEMPLATE = @embedFile("../Scripts/Templates/Enum.zig");
const ENUM_TEMPLATE_NAME = "EnumName";

/// What a tile is
pub const Kind = enum { Back, Folder, EngineAssets, Texture, Object, Script, Audio, Font, Theme, Animation };

/// The icon a tile shows: finer than its Kind, which says what it does. Each is ICONS_PATH/<its name>.png, drawn by
/// Tools/Icons/MakeIcons.ps1: the colour says what a file is, the symbol which (an object file's or a script's object
/// type)
pub const Icon = enum {
    Back,
    Folder,
    EngineAssets,
    Texture,
    EntityFile,
    SceneFile,
    PlayerFile,
    GameContextFile,
    /// a .zig file that doesn't look like any of the ones below (ZigIcon)
    Script,
    EntityScript,
    SceneScript,
    PlayerScript,
    GameContextScript,
    GameEvent,
    Enum,
    /// a data file written as a struct named after the file (a DataComponent's). One written as the whole file can't be
    /// told from a script by its text, so it gets Script
    Data,
    Audio,
    Font,
    Theme,
    Animation,
};

const ICONS_PATH = "src/Imaginengion/EngineAssets/textures/icons/";

/// The textures of the icons
pub const Icons = struct {
    mTextures: std.EnumArray(Icon, AssetHandle) = .initFill(.uninit),

    /// The engine's icon textures
    pub fn Load(engine_context: *EngineContext) !Icons {
        var icons = Icons{};
        errdefer icons.Release();
        inline for (comptime std.enums.values(Icon)) |icon| {
            icons.mTextures.set(icon, try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = ICONS_PATH ++ @tagName(icon) ++ ".png", .path_type = .Eng } }));
        }
        return icons;
    }

    fn Release(self: *Icons) void {
        for (&self.mTextures.values) |*texture| texture.ReleaseAsset();
    }
};

/// What clicking on the panel does
pub const Action = union(enum) {
    /// up a folder
    Up,
    /// into the folder of the tile at this place among the tiles
    Enter: usize,
    /// into the engine's assets, from the top of the project
    EnterEngineAssets,
    /// opens the object file of the tile at this place as a template
    Open: usize,
    /// opens the theme file of the tile at this place in the theme editor
    OpenTheme: usize,
    /// a new folder, named and put where the save dialog says, from the pane's right-click menu
    NewFolder,
    /// a new game scene or overlay scene, from the pane's right-click menu's New Scene
    NewGameScene,
    NewOverlayScene,
    /// a new script, a copy of the script template at this place in SCRIPT_TEMPLATES, from the pane's right-click menu
    NewScript: usize,
    /// a new enum file, from the pane's right-click menu
    NewEnum,
    /// a new theme file, from the pane's right-click menu
    NewTheme,
    /// a .flip file made from an Aseprite sheet's .json, from the pane's right-click menu
    ImportAseprite,
};

/// A file or folder in the folder being shown
const Listed = struct {
    Kind: Kind,
    Name: []const u8,
};

const Tile = struct {
    Entity: Entity,
    Kind: Kind,
    Icon: Icon,
    /// where its name is in mNames
    NameStart: usize,
    NameLen: usize,
    /// the font and size its shown name was fit to (FitNames), NullObject for not fit yet
    FitFont: AssetHandle.Type = AssetHandle.NullObject,
    FitSize: f32 = 0,
};

/// The panel's content, in its pane
mArea: Entity = .uninit,
/// Why there is nothing to show, folded away when there is
mMessage: Entity = .uninit,
/// The New Folder item of the pane's right-click menu
mNewFolder: Entity = .uninit,
/// New Scene's items in the pane's right-click menu
mNewGameScene: Entity = .uninit,
mNewOverlayScene: Entity = .uninit,
/// New Script's items, one per script template
mNewScripts: [SCRIPT_TEMPLATES.len]Entity = @splat(.uninit),
/// The New Enum item of the pane's right-click menu
mNewEnum: Entity = .uninit,
/// The New Theme item of the pane's right-click menu
mNewTheme: Entity = .uninit,
/// The Import Aseprite Sheet item of the pane's right-click menu
mImportAseprite: Entity = .uninit,
/// The grid of tiles, null while none is built
mGrid: ?Entity = null,
mTiles: std.ArrayList(Tile) = .empty,
/// The tiles' names, one after the other
mNames: std.ArrayList(u8) = .empty,
/// The project's folder, which is as far up as it goes, and the folder being shown, empty with no project open
mRoot: std.ArrayList(u8) = .empty,
mPath: std.ArrayList(u8) = .empty,
/// The engine's assets folder, and whether the folder being shown is in it rather than in the project
mEngineRoot: std.ArrayList(u8) = .empty,
mInEngine: bool = false,
/// The folder the tiles were built for, to tell when it changes (the tiles themselves say what was listed)
mBuiltPath: std.ArrayList(u8) = .empty,
/// Since the folder was last listed. Starts due, and is put back to due whenever it has to be listed straight away
mSinceListed: f32 = REFRESH_SECONDS,
mIcons: Icons = .{},

/// Builds the panel into `page`, the shell's Content Browser pane, with no project to show yet
pub fn Build(engine_context: *EngineContext, page: Entity, icons: Icons) !ContentBrowserPanel {
    const zone = Tracy.ZoneInit("ContentBrowserPanel::Build", @src());
    defer zone.Deinit();
    const area = try Widgets.ScrollArea(engine_context, .{ .Entity = page });
    //a background, so a right click on the empty part of the pane lands on the panel
    _ = try area.AddComponent(engine_context, SurfaceComponent{});
    try UIManager.Style(engine_context, area, "Window");
    const menu = try Widgets.ContextMenu(engine_context, area);
    var self: ContentBrowserPanel = .{
        .mArea = area,
        .mMessage = try Widgets.Label(engine_context, .{ .Entity = area }, ""),
        .mNewFolder = try Widgets.MenuItem(engine_context, menu, "New Folder", .{}),
        .mIcons = icons,
    };
    const new_scene = try Widgets.Submenu(engine_context, menu, "New Scene");
    self.mNewGameScene = try Widgets.MenuItem(engine_context, new_scene, "Game Scene", .{});
    self.mNewOverlayScene = try Widgets.MenuItem(engine_context, new_scene, "Overlay Scene", .{});
    //New Script, an item per template
    const new_script = try Widgets.Submenu(engine_context, menu, "New Script");
    for (SCRIPT_TEMPLATES, 0..) |template, i| {
        self.mNewScripts[i] = try Widgets.MenuItem(engine_context, new_script, template.Name, .{});
    }
    self.mNewEnum = try Widgets.MenuItem(engine_context, menu, "New Enum", .{});
    self.mNewTheme = try Widgets.MenuItem(engine_context, menu, "New Theme", .{});
    self.mImportAseprite = try Widgets.MenuItem(engine_context, menu, "Import Aseprite Sheet...", .{});
    return self;
}

pub fn Deinit(self: *ContentBrowserPanel, keep_allocator: std.mem.Allocator) void {
    self.mIcons.Release();
    self.mTiles.deinit(keep_allocator);
    self.mNames.deinit(keep_allocator);
    self.mRoot.deinit(keep_allocator);
    self.mPath.deinit(keep_allocator);
    self.mEngineRoot.deinit(keep_allocator);
    self.mBuiltPath.deinit(keep_allocator);
}

/// Whether it is shown in its pane (the Window menu's Content Browser)
pub fn IsOpen(self: ContentBrowserPanel) bool {
    return !self.mArea.GetComponent(LayoutComponent).?.mCollapsed;
}

/// Folds the panel away, or out again
pub fn Toggle(self: ContentBrowserPanel, engine_context: *EngineContext) !void {
    try WidgetActions.Fold(engine_context, self.mArea, .uninit);
}

/// Shows `root`'s files, from its top: the project just opened or made
pub fn SetRoot(self: *ContentBrowserPanel, engine_context: *EngineContext, root: []const u8) !void {
    const keep_allocator = engine_context.ProgramKeep();
    self.mRoot.clearRetainingCapacity();
    try self.mRoot.appendSlice(keep_allocator, root);
    self.mPath.clearRetainingCapacity();
    try self.mPath.appendSlice(keep_allocator, root);
    self.mEngineRoot.clearRetainingCapacity();
    try self.mEngineRoot.print(keep_allocator, "{s}/{s}", .{ engine_context.mAssetManager.mCWDPath.items, ENGINE_ASSETS_PATH });
    try self.SetInEngine(engine_context, false);
    self.mSinceListed = REFRESH_SECONDS;
}

/// The folder being shown, as an absolute path. Empty with no project open
pub fn CurrentPath(self: ContentBrowserPanel) []const u8 {
    return self.mPath.items;
}

/// What the folder being shown is in: the engine's assets or the project
pub fn CurrentPathType(self: ContentBrowserPanel) AManager.PathType {
    return if (self.mInEngine) .Eng else .Prj;
}

/// As far up as the folder being shown goes: the engine's assets folder or the project's
fn Top(self: ContentBrowserPanel) []const u8 {
    return if (self.mInEngine) self.mEngineRoot.items else self.mRoot.items;
}

/// Whether the folder being shown is in the engine's assets, where the pane's menu's items that make a file are greyed
/// out. New Scene's aren't: a new scene is only in the world until it is saved
fn SetInEngine(self: *ContentBrowserPanel, engine_context: *EngineContext, in_engine: bool) !void {
    self.mInEngine = in_engine;
    for (self.mNewScripts) |item| try WidgetActions.SetDisabled(engine_context, item, in_engine);
    for ([_]Entity{ self.mNewFolder, self.mNewEnum, self.mNewTheme, self.mImportAseprite }) |item| {
        try WidgetActions.SetDisabled(engine_context, item, in_engine);
    }
}

/// Back to the top of the project
fn GoToRoot(self: *ContentBrowserPanel, engine_context: *EngineContext) !void {
    try self.SetInEngine(engine_context, false);
    self.mPath.clearRetainingCapacity();
    try self.mPath.appendSlice(engine_context.ProgramKeep(), self.mRoot.items);
    self.mSinceListed = REFRESH_SECONDS;
}

/// Once a frame, before layout, while it is shown: every REFRESH_SECONDS (or straight away when it is due) the folder
/// listed, and the tiles built again if it changed
pub fn Update(self: *ContentBrowserPanel, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("ContentBrowserPanel::Update", @src());
    defer zone.Deinit();
    if (!self.IsOpen()) {
        //listed as soon as it is opened again
        self.mSinceListed = REFRESH_SECONDS;
        return;
    }

    if (self.mPath.items.len == 0) {
        if (self.mGrid != null) try self.Rebuild(engine_context, &.{});
        return try WidgetActions.ShowLine(engine_context, self.mMessage, "Open a project to see its files");
    }
    try self.FitNames(engine_context);
    self.mSinceListed += engine_context.mDT;
    if (self.mSinceListed < REFRESH_SECONDS and self.mGrid != null) return;
    self.mSinceListed = 0;

    const listing = ListFolder(engine_context, self.mPath.items) catch |err| {
        //gone from disk, or can't be read: back to the top of the project
        std.log.warn("The content browser can't show {s} ({s})", .{ self.mPath.items, @errorName(err) });
        return try self.GoToRoot(engine_context);
    };
    try WidgetActions.ShowLine(engine_context, self.mMessage, "");

    if (self.IsBuiltFrom(listing)) return;
    try self.Rebuild(engine_context, listing);
}

/// Whether the tiles are of this folder and show `listing`: its folder, then each tile after the first (Back or
/// EngineAssets, which only the folder decides) against each listed file, kind and name
fn IsBuiltFrom(self: ContentBrowserPanel, listing: []const Listed) bool {
    if (self.mGrid == null) return false;
    if (!std.mem.eql(u8, self.mBuiltPath.items, self.mPath.items)) return false;
    if (self.mTiles.items.len != listing.len + 1) return false;
    for (self.mTiles.items[1..], listing, 1..) |tile, listed, i| {
        if (tile.Kind != listed.Kind or !std.mem.eql(u8, self.NameOf(i), listed.Name)) return false;
    }
    return true;
}

/// What a click on `entity` does: a double click on a folder, Back, an object file or a theme, or New Folder, a New Scene
/// item, a New Script item, New Enum, New Theme or Import Aseprite Sheet from the pane's menu. Null for anything else
pub fn ActionOf(self: *const ContentBrowserPanel, entity: Entity, clicks: u8) ?Action {
    if (entity.Eq(self.mNewFolder)) return .NewFolder;
    if (entity.Eq(self.mNewGameScene)) return .NewGameScene;
    if (entity.Eq(self.mNewOverlayScene)) return .NewOverlayScene;
    for (self.mNewScripts, 0..) |item, i| {
        if (entity.Eq(item)) return .{ .NewScript = i };
    }
    if (entity.Eq(self.mNewEnum)) return .NewEnum;
    if (entity.Eq(self.mNewTheme)) return .NewTheme;
    if (entity.Eq(self.mImportAseprite)) return .ImportAseprite;
    if (clicks != 2) return null;
    for (self.mTiles.items, 0..) |tile, i| {
        if (!tile.Entity.Eq(entity)) continue;
        return switch (tile.Kind) {
            .Back => .Up,
            .Folder => .{ .Enter = i },
            .EngineAssets => .EnterEngineAssets,
            .Object => .{ .Open = i },
            .Theme => .{ .OpenTheme = i },
            .Texture, .Script, .Audio, .Font, .Animation => null,
        };
    }
    return null;
}

fn IsAny(extension: []const u8, options: []const []const u8) bool {
    for (options) |option| {
        if (std.ascii.eqlIgnoreCase(extension, option)) return true;
    }
    return false;
}

/// Does what a click asked for, other than the new scenes, which are the editor's (its menu bar's New Game Scene and
/// New Overlay Scene). A new
/// folder's tiles are built the next frame, and so is a new script's tile
pub fn Run(self: *ContentBrowserPanel, engine_context: *EngineContext, action: Action) !void {
    //another folder, or a file made in this one: listed next frame rather than at the next refresh
    self.mSinceListed = REFRESH_SECONDS;
    switch (action) {
        .Up => {
            const top = self.Top();
            if (self.mPath.items.len <= top.len) {
                //out of the engine's assets, back to the project they were entered from
                if (self.mInEngine) try self.GoToRoot(engine_context);
                return;
            }
            const last_slash = std.mem.lastIndexOfAny(u8, self.mPath.items, "/\\") orelse return;
            self.mPath.shrinkRetainingCapacity(@max(last_slash, top.len));
        },
        .Enter => |index| {
            const name = self.NameOf(index);
            try self.mPath.print(engine_context.ProgramKeep(), "/{s}", .{name});
        },
        .EnterEngineAssets => {
            try self.SetInEngine(engine_context, true);
            self.mPath.clearRetainingCapacity();
            try self.mPath.appendSlice(engine_context.ProgramKeep(), self.mEngineRoot.items);
        },
        .Open => |index| {
            const tmpl = try self.HandleOf(engine_context, index);
            try engine_context.mEditorEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .OpenTmplEvent = .{ .mTmpl = tmpl } });
        },
        .OpenTheme => |index| {
            const theme = try self.HandleOf(engine_context, index);
            try engine_context.mEditorEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{ .OpenThemeEvent = .{ .mTheme = theme } });
        },
        .NewFolder => {
            if (self.mPath.items.len == 0) return;
            //no file type: the name typed is the folder's
            const abs_path = try engine_context.mFileDialogs.SaveFile(engine_context.ProgramScratch(), "", self.mPath.items);
            if (abs_path.len == 0) return;
            std.Io.Dir.cwd().createDirPath(engine_context.Io(), abs_path) catch |err| {
                std.log.err("Can't make the folder {s}: {s}", .{ abs_path, @errorName(err) });
            };
        },
        .NewGameScene, .NewOverlayScene => {},
        .NewScript => |index| {
            if (self.mPath.items.len == 0) return;
            const abs_path = try engine_context.mFileDialogs.SaveFile(engine_context.ProgramScratch(), ".zig", self.mPath.items);
            if (abs_path.len == 0) return;
            try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = abs_path, .data = SCRIPT_TEMPLATES[index].Text });
        },
        .NewEnum => {
            if (self.mPath.items.len == 0) return;
            const scratch_allocator = engine_context.ProgramScratch();
            const abs_path = try engine_context.mFileDialogs.SaveFile(scratch_allocator, ".zig", self.mPath.items);
            if (abs_path.len == 0) return;
            const text = try EnumFileText(scratch_allocator, std.fs.path.stem(abs_path));
            try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = abs_path, .data = text });
        },
        .NewTheme => {
            if (self.mPath.items.len == 0) return;
            const abs_path = try engine_context.mFileDialogs.SaveFile(engine_context.ProgramScratch(), ".imtheme", self.mPath.items);
            if (abs_path.len == 0) return;
            try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = abs_path, .data = try (ThemeAsset{}).ToJson(engine_context.ProgramScratch()) });
        },
        .ImportAseprite => {
            if (self.mPath.items.len == 0) return;
            const scratch_allocator = engine_context.ProgramScratch();
            const source_path = try engine_context.mFileDialogs.OpenFile(scratch_allocator, ".json");
            if (source_path.len == 0) return;
            const contents = std.Io.Dir.cwd().readFileAlloc(engine_context.Io(), source_path, scratch_allocator, .unlimited) catch |err| {
                std.log.err("Can't read the Aseprite sheet {s}: {s}", .{ source_path, @errorName(err) });
                return;
            };
            //its tags are the animations, or one named for the sheet when it has none
            const text = AsepriteImport.Convert(scratch_allocator, contents, std.fs.path.stem(source_path)) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    std.log.err("{s} isn't an Aseprite sheet that can be imported: {s}", .{ source_path, @errorName(err) });
                    return;
                },
            };
            const abs_path = try engine_context.mFileDialogs.SaveFile(scratch_allocator, SpriteAnimAsset.FILE_EXTENSION, self.mPath.items);
            if (abs_path.len == 0) return;
            try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = abs_path, .data = text });
        },
    }
}

/// What New Enum writes for an enum called `enum_name`, the new file's name, in a string from `allocator`
pub fn EnumFileText(allocator: std.mem.Allocator, enum_name: []const u8) ![]const u8 {
    return try std.mem.replaceOwned(u8, allocator, ENUM_TEMPLATE, ENUM_TEMPLATE_NAME, enum_name);
}

/// The file of the tile at `index`, with a reference of its own
fn HandleOf(self: ContentBrowserPanel, engine_context: *EngineContext, index: usize) !AssetHandle {
    const rel_path = try self.RelPath(engine_context.ProgramScratch(), self.NameOf(index));
    return try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = self.CurrentPathType() } });
}

fn NameOf(self: ContentBrowserPanel, index: usize) []const u8 {
    const tile = self.mTiles.items[index];
    return self.mNames.items[tile.NameStart..][0..tile.NameLen];
}

/// A file in the folder being shown, as a path from the project's folder, or from the engine's for an engine asset
fn RelPath(self: ContentBrowserPanel, scratch_allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    const inside = std.mem.trimStart(u8, self.mPath.items[self.Top().len..], "/\\");
    if (self.mInEngine) {
        if (inside.len == 0) return try std.fmt.allocPrint(scratch_allocator, "{s}/{s}", .{ ENGINE_ASSETS_PATH, name });
        return try std.fmt.allocPrint(scratch_allocator, "{s}/{s}/{s}", .{ ENGINE_ASSETS_PATH, inside, name });
    }
    if (inside.len == 0) return name;
    return try std.fmt.allocPrint(scratch_allocator, "{s}/{s}", .{ inside, name });
}

/// The folder's folders and the files the editor uses, folders first and then files, each by name
fn ListFolder(engine_context: *EngineContext, path: []const u8) ![]Listed {
    const scratch_allocator = engine_context.ProgramScratch();
    const io = engine_context.Io();
    var dir = try std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true });
    defer dir.close(io);

    var listing: std.ArrayList(Listed) = .empty;
    const at_project_top = std.mem.eql(u8, path, engine_context.mProject.GetPath());
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        //what tools keep in a project (.zig-cache, .git, zig-out) and the editor's own build.zig aren't the game's
        if (entry.kind == .directory and (entry.name[0] == '.' or std.mem.eql(u8, entry.name, "zig-out"))) continue;
        if (at_project_top and std.mem.eql(u8, entry.name, Project.BUILD_FILE)) continue;
        const kind: Kind = if (entry.kind == .directory) .Folder else KindOf(entry.name) orelse continue;
        try listing.append(scratch_allocator, .{ .Kind = kind, .Name = try scratch_allocator.dupe(u8, entry.name) });
    }
    std.mem.sort(Listed, listing.items, {}, struct {
        fn Before(_: void, a: Listed, b: Listed) bool {
            if ((a.Kind == .Folder) != (b.Kind == .Folder)) return a.Kind == .Folder;
            return std.mem.lessThan(u8, a.Name, b.Name);
        }
    }.Before);
    return listing.items;
}

/// What kind of file the editor shows a file as, null for one it doesn't show. Extensions match in any case (.PNG, .Jpg)
fn KindOf(name: []const u8) ?Kind {
    const extension = std.fs.path.extension(name);
    if (IsAny(extension, &.{ ".png", ".jpg", ".jpeg" })) return .Texture;
    if (IsAny(extension, &.{".zig"})) return .Script;
    if (IsAny(extension, &.{ ".mp3", ".wav", ".flac" })) return .Audio;
    if (IsAny(extension, &.{ ".ttf", ".otf" })) return .Font;
    if (IsAny(extension, &.{".imtheme"})) return .Theme;
    if (IsAny(extension, &.{SpriteAnimAsset.FILE_EXTENSION})) return .Animation;
    if (Serializer.ObjectKindOf(extension) != null) return .Object;
    return null;
}

/// The old tiles hidden and deleted, and new ones built for `listing` in the folder being shown. No folder: no tiles
fn Rebuild(self: *ContentBrowserPanel, engine_context: *EngineContext, listing: []const Listed) !void {
    const zone = Tracy.ZoneInit("ContentBrowserPanel::Rebuild", @src());
    defer zone.Deinit();
    const keep_allocator = engine_context.ProgramKeep();
    if (self.mGrid) |grid| try Widgets.Remove(engine_context, grid, &.{});
    self.mGrid = null;
    self.mTiles.clearRetainingCapacity();
    self.mNames.clearRetainingCapacity();
    self.mBuiltPath.clearRetainingCapacity();
    try self.mBuiltPath.appendSlice(keep_allocator, self.mPath.items);
    try self.mArea.MarkLayoutDirty(engine_context);
    if (self.mPath.items.len == 0) return;

    const grid = try Widgets.Grid(engine_context, .{ .Entity = self.mArea }, TILE_GAP);
    self.mGrid = grid;
    if (self.mInEngine or self.mPath.items.len > self.mRoot.items.len) {
        try self.AddTile(engine_context, grid, .Back, .Back, "Back");
    } else {
        try self.AddTile(engine_context, grid, .EngineAssets, .EngineAssets, "EngineAssets");
    }
    //a .zig file's icon is read out of it: here, when the tiles are built, not at each listing
    const io = engine_context.Io();
    var dir = std.Io.Dir.openDirAbsolute(io, self.mPath.items, .{}) catch null;
    defer if (dir) |*open| open.close(io);
    for (listing) |listed| {
        const icon = IconOf(listed.Kind, listed.Name) orelse zig: {
            const opened = dir orelse break :zig Icon.Script;
            const source = opened.readFileAlloc(io, listed.Name, engine_context.ProgramScratch(), .limited(MAX_ZIG_READ)) catch break :zig Icon.Script;
            break :zig ZigIcon(source, std.fs.path.stem(listed.Name));
        };
        try self.AddTile(engine_context, grid, listed.Kind, icon, listed.Name);
    }
}

/// How much of a .zig file is read to tell what it is (ZigIcon): a bigger one is shown as a plain script
const MAX_ZIG_READ = 256 * 1024;

/// The icon of a listed file or folder, null for a .zig file, which only its text tells (ZigIcon)
fn IconOf(kind: Kind, name: []const u8) ?Icon {
    return switch (kind) {
        .Back => .Back,
        .Folder => .Folder,
        .EngineAssets => .EngineAssets,
        .Texture => .Texture,
        .Audio => .Audio,
        .Font => .Font,
        .Theme => .Theme,
        .Animation => .Animation,
        .Script => null,
        .Object => switch (Serializer.ObjectKindOf(std.fs.path.extension(name)).?) {
            .Entity => .EntityFile,
            .Scene => .SceneFile,
            .Player => .PlayerFile,
            .GameContext => .GameContextFile,
        },
    };
}

/// What a .zig file is, by what the engine's templates write in each (Scripts/Templates/), outside comments: an enum
/// file holds `pub const <its file's name> = enum` (as EnumAsset reads it), a data file written that way `pub const <its
/// file's name> = struct` (as ScriptExport.DataOf finds it), a game event a `Phase: IM.GamePhase`, and a
/// script hooks whose owner is the object type it goes on (`owner: IM.Entity`, IM.SceneLayer, IM.Player,
/// IM.GameContext, or the type's name alone). Read off the text, not compiled, so a file written some other way is
/// shown as a plain script. `stem` is the file's name without its type
pub fn ZigIcon(source: []const u8, stem: []const u8) Icon {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (std.mem.startsWith(u8, line, "//")) continue;
        if (std.mem.startsWith(u8, line, "pub const ") and std.mem.startsWith(u8, line["pub const ".len..], stem)) {
            const after = std.mem.trimStart(u8, line["pub const ".len + stem.len ..], " ");
            if (std.mem.startsWith(u8, after, "=")) {
                const value = std.mem.trimStart(u8, after[1..], " ");
                if (std.mem.startsWith(u8, value, "enum")) return .Enum;
                if (std.mem.startsWith(u8, value, "struct")) return .Data;
            }
        }
        if (std.mem.indexOf(u8, line, "GamePhase") != null) return .GameEvent;
        if (std.mem.indexOf(u8, line, "owner: ")) |at| {
            var owner_type = line[at + "owner: ".len ..];
            if (std.mem.startsWith(u8, owner_type, "IM.")) owner_type = owner_type["IM.".len..];
            const owners = [_]struct { []const u8, Icon }{
                .{ "Entity", .EntityScript },
                .{ "SceneLayer", .SceneScript },
                .{ "Player", .PlayerScript },
                .{ "GameContext", .GameContextScript },
            };
            for (owners) |owner| {
                if (!std.mem.startsWith(u8, owner_type, owner[0])) continue;
                //the whole name, not the start of a longer one (Entity, not EntityList)
                const rest = owner_type[owner[0].len..];
                if (rest.len == 0 or !(std.ascii.isAlphanumeric(rest[0]) or rest[0] == '_')) return owner[1];
            }
        }
    }
    return .Script;
}

fn AddTile(self: *ContentBrowserPanel, engine_context: *EngineContext, grid: Entity, kind: Kind, icon: Icon, name: []const u8) !void {
    const keep_allocator = engine_context.ProgramKeep();
    //shown whole until its label has a font to fit it to (FitNames)
    const tile = try Widgets.Tile(engine_context, .{ .Entity = grid }, self.mIcons.mTextures.get(icon), name, TILE_WIDTH);
    switch (kind) {
        .Back, .Folder, .EngineAssets => {},
        //a file can be dragged, carrying which file it is
        .Texture, .Object, .Script, .Audio, .Font, .Theme, .Animation => {
            _ = try tile.AddComponent(engine_context, DragSourceComponent{});
            _ = try tile.AddComponent(engine_context, try FileRefComponent.Init(tile.KeepFor(FileRefComponent), try self.RelPath(engine_context.ProgramScratch(), name), self.CurrentPathType()));
        },
    }
    try self.mTiles.append(keep_allocator, .{ .Entity = tile, .Kind = kind, .Icon = icon, .NameStart = self.mNames.items.len, .NameLen = name.len });
    try self.mNames.appendSlice(keep_allocator, name);
}

/// The font and size a tile's name is drawn in
pub const NameFont = struct {
    Font: *const TextAsset,
    Size: f32,

    /// How wide `text` is drawn in it, as layout measures it
    pub fn Width(self: NameFont, text: []const u8) f32 {
        return TextLayout.Measure(TextAsset, text, self.Font, self.Size, 0).Size().x;
    }
};

/// Fits each tile's name to the width of its tile in the font and size its label is drawn in, once it has them and
/// again whenever they change (the theme's style pass gives them, after the tile is made, so a new tile shows its
/// whole name for a frame). Two lookups a tile when nothing changed
fn FitNames(self: *ContentBrowserPanel, engine_context: *EngineContext) !void {
    for (self.mTiles.items, 0..) |*tile, i| {
        const label = UIManager.LabelOf(tile.Entity) orelse continue;
        const text = label.GetComponent(TextComponent) orelse continue;
        if (!text.mTextAssetHandle.IsIDValid()) continue;
        if (text.mTextAssetHandle.mID == tile.FitFont and text.mFontSize == tile.FitSize) continue;
        const font = text.mTextAssetHandle.GetAsset(engine_context, TextAsset, .WhenReady) catch continue;
        tile.FitFont = text.mTextAssetHandle.mID;
        tile.FitSize = text.mFontSize;
        const shown = try FitName(engine_context.ProgramScratch(), self.NameOf(i), .{ .Font = font, .Size = text.mFontSize });
        try label.SetText(engine_context, shown);
    }
}

/// `name` on up to NAME_LINES lines NAME_ROOM wide in `font`, broken wherever a line is full (layout measures text
/// unwrapped, so the breaks are line breaks in the text). What doesn't fit on the last line is cut with "..." in it,
/// keeping the file's type at the end, so files of one name are still told apart: "TacoRegular.ttf" and its atlas end
/// in "...ttf" and "...png". As it is with no font to measure it in, or if it isn't UTF-8
fn FitName(scratch_allocator: std.mem.Allocator, name: []const u8, font: ?NameFont) ![]const u8 {
    const fit = font orelse return name;
    if (!std.unicode.utf8ValidateSlice(name)) return name;
    if (fit.Width(name) <= NAME_ROOM) return name;

    var shown: std.ArrayList(u8) = .empty;
    var rest = name;
    for (0..NAME_LINES - 1) |_| {
        const line_len = try LongestStart(scratch_allocator, fit, rest, "");
        try shown.appendSlice(scratch_allocator, rest[0..line_len]);
        try shown.append(scratch_allocator, '\n');
        rest = rest[line_len..];
        if (fit.Width(rest) <= NAME_ROOM) {
            try shown.appendSlice(scratch_allocator, rest);
            return shown.items;
        }
    }
    //the last line: as much as fits with "..." and the type without its dot, if that is short enough to leave room for
    //some of the name
    const extension = std.fs.path.extension(name);
    const ending = if (extension.len > 1 and extension.len <= MAX_EXTENSION_LEN) extension[1..] else "";
    const cut = try std.fmt.allocPrint(scratch_allocator, "...{s}", .{ending});
    try shown.appendSlice(scratch_allocator, rest[0..try LongestStart(scratch_allocator, fit, rest, cut)]);
    try shown.appendSlice(scratch_allocator, cut);
    return shown.items;
}

/// How many bytes of the start of `text` fit in NAME_ROOM with `after` behind them, one more letter at a time until
/// the next would run past it. At least one letter when nothing comes after, so a full line always moves on
fn LongestStart(scratch_allocator: std.mem.Allocator, fit: NameFont, text: []const u8, after: []const u8) !usize {
    var letters = std.unicode.Utf8View.initUnchecked(text).iterator();
    var kept: usize = 0;
    while (letters.nextCodepointSlice()) |letter| {
        const longer = try std.fmt.allocPrint(scratch_allocator, "{s}{s}", .{ text[0 .. kept + letter.len], after });
        if (fit.Width(longer) > NAME_ROOM and (kept > 0 or after.len > 0)) break;
        kept += letter.len;
    }
    return kept;
}
