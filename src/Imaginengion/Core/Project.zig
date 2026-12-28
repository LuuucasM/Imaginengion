const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const Tracy = @import("Tracy.zig");
const Serializer = @import("../Serializer/Serializer.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const ProjectWalk = @import("../GameBuild/ProjectWalk.zig");
const Project = @This();

//the project that is open, if any: its folder, its project file, and the settings the engine keeps per project.
//A project is a folder holding a <name>.imprj project file, and a ProjectSettings folder with one file per owner:
//
//    MyGame/
//        MyGame.imprj
//        ProjectSettings/
//            Audio.json
//            ...

pub const FILE_EXTENSION = ".imprj";
pub const SETTINGS_FOLDER = ProjectWalk.SETTINGS_FOLDER;

/// The engine level systems that keep settings per project, by their EngineContext field. Each one's type declares:
///     pub const ProjectSettingsName: []const u8, so its file is ProjectSettings/<ProjectSettingsName>.json
///     pub fn SaveProjectSettings(self, engine_context: *EngineContext, write_stream: *std.json.Stringify) !void
///     pub fn LoadProjectSettings(self, engine_context: *EngineContext, scanner: *std.json.Scanner) !void
///     pub fn ResetProjectSettings(self, engine_context: *EngineContext) !void, back to what a new project starts with
/// Each owner only ever sees its own settings, never the file they are in, and gets a file to itself so saving one
/// never rewrites another's and version control shows a change against the system it belongs to
const SETTINGS_OWNERS = [_][]const u8{
    "mAudioManager",
    "mCollisionLayers",
    "mLightChannels",
    "mTargetPlatforms",
    "mScreenFit",
    "mTickRates",
    "mPlayKeyboard",
};

const STRINGIFY_OPTIONS: std.json.Stringify.Options = .{ .whitespace = .indent_2 };

/// The project's build.zig, see WriteBuildFiles
pub const BUILD_FILE = "build.zig";
const BUILD_ZON_FILE = "build.zig.zon";
/// How a build.zig starts when it's the editor's. One that doesn't is left alone
const BUILD_FILE_MARK = "//Written by the editor";
const BUILD_FILE_TEXT = BUILD_FILE_MARK ++
    \\. Run from this folder: `zig build game` builds the game into zig-out/<name>/,
    \\//`zig build rungame` builds and runs it, `zig build check` checks every .zig file compiles. Delete this comment to
    \\//keep your own build.zig
    \\const std = @import("std");
    \\
    \\pub fn build(b: *std.Build) void {
    \\    @import("GameEngine").ProjectBuild(b);
    \\}
    \\
;
const BUILD_ZON_BEFORE_PATH =
    \\//Written by the editor, and written again when the engine's path changes
    \\.{
    \\    .name = .game,
    \\    .version = "0.0.0",
    \\    .fingerprint = 0x232b318ccdcf85dd,
    \\    .paths = .{""},
    \\    .dependencies = .{
    \\        .GameEngine = .{ .path = "
;
const BUILD_ZON_AFTER_PATH =
    \\" },
    \\    },
    \\}
    \\
;

/// What a built game starts from: the scene it opens, the player that views it and the game context it runs. Each one is
/// an object file in the project
pub const Entry = enum {
    Scene,
    Player,
    GameContext,

    /// The kind of object file it has to be
    pub fn FileExtension(self: Entry) [*c]const u8 {
        return switch (self) {
            .Scene => Serializer.FileExtension(Scene),
            .Player => Serializer.FileExtension(Player),
            .GameContext => Serializer.FileExtension(GameContext),
        };
    }

    /// Its field in the project file
    fn FieldName(comptime self: Entry) []const u8 {
        return "Entry" ++ @tagName(self);
    }
};

/// What the project file holds: it marks the folder as a project, and has the settings that are the whole project's
/// rather than one engine system's
const ProjectFile = struct {
    /// The game's name, see mName
    Name: []const u8,
    /// The game window's icon, see mWindowIcon
    WindowIcon: []const u8 = "",
    /// The game's entries, see mEntries. Empty while one isn't set
    EntryScene: []const u8 = "",
    EntryPlayer: []const u8 = "",
    EntryGameContext: []const u8 = "",
};

mDirectory: ?std.Io.Dir = null,
/// The project folder's absolute path, empty while no project is open
mPath: std.ArrayList(u8) = .empty,
/// The project file's name inside the folder, <name>.imprj
mFileName: std.ArrayList(u8) = .empty,
/// The files the game starts from, each as a path from the project folder with / between folders. What building the
/// game starts from. Empty while one isn't set
mEntries: std.EnumArray(Entry, std.ArrayList(u8)) = .initFill(.empty),
/// The game's name, which its window's title shows. Its own setting, not the project file's name: a new project starts
/// with its folder's name
mName: std.ArrayList(u8) = .empty,
/// The image the game's window shows as its icon (title bar, taskbar), as a path from the project folder with / between
/// folders. Empty while it isn't set, and the window keeps the one it has
mWindowIcon: std.ArrayList(u8) = .empty,
/// Goes up whenever what the project holds changes (opened, closed, a setting set), so what shows it can tell it is
/// out of date
mVersion: u32 = 0,

/// Frees what the project holds without saving. The editor saves when it closes, before this runs
pub fn Deinit(self: *Project, engine_context: *EngineContext) void {
    self.CloseFolder(engine_context);
    self.mPath.deinit(engine_context.Keep());
    self.mFileName.deinit(engine_context.Keep());
    for (&self.mEntries.values) |*entry| entry.deinit(engine_context.Keep());
    self.mName.deinit(engine_context.Keep());
    self.mWindowIcon.deinit(engine_context.Keep());
}

pub fn IsOpen(self: Project) bool {
    return self.mDirectory != null;
}

/// The project folder. Only valid while a project is open
pub fn GetDirectory(self: Project) std.Io.Dir {
    return self.mDirectory.?;
}

/// The project folder's absolute path, empty while no project is open
pub fn GetPath(self: *const Project) []const u8 {
    return self.mPath.items;
}

/// A path inside the project folder, made absolute
pub fn GetAbsPath(self: *const Project, allocator: std.mem.Allocator, rel_path: []const u8) ![]const u8 {
    return try std.fs.path.join(allocator, &[_][]const u8{ self.mPath.items, rel_path });
}

/// An absolute path inside the project folder, made relative to it
pub fn GetRelPath(self: *const Project, abs_path: []const u8) []const u8 {
    return abs_path[self.mPath.items.len + 1 ..];
}

/// The file the game starts from for `entry`, from the project folder. Empty while it isn't set
pub fn GetEntry(self: *const Project, entry: Entry) []const u8 {
    return self.mEntries.getPtrConst(entry).items;
}

/// Makes the file at abs_path the game's `entry`, and writes the project file. The file has to be the entry's kind
/// of object file, inside the project folder
pub fn SetEntry(self: *Project, engine_context: *EngineContext, entry: Entry, abs_path: []const u8) !void {
    try self.SetFileSetting(engine_context, self.mEntries.getPtr(entry), abs_path, std.mem.span(entry.FileExtension()));
}

/// The game's name, which its window's title shows
pub fn GetName(self: *const Project) []const u8 {
    return self.mName.items;
}

/// Gives the game the name `name`, and writes the project file
pub fn SetName(self: *Project, engine_context: *EngineContext, name: []const u8) !void {
    if (!self.IsOpen()) return error.NoProjectOpen;
    self.mName.clearRetainingCapacity();
    try self.mName.appendSlice(engine_context.Keep(), name);
    self.mVersion +%= 1;
    try self.SaveProjectFile(engine_context);
}

/// The image the game's window shows as its icon, from the project folder. Empty while it isn't set
pub fn GetWindowIcon(self: *const Project) []const u8 {
    return self.mWindowIcon.items;
}

/// Makes the image at abs_path the game window's icon, and writes the project file. It has to be a PNG inside the
/// project folder. An empty abs_path takes the icon away, so the game's window keeps the one it has
pub fn SetWindowIcon(self: *Project, engine_context: *EngineContext, abs_path: []const u8) !void {
    if (abs_path.len > 0) return try self.SetFileSetting(engine_context, &self.mWindowIcon, abs_path, ".png");
    if (!self.IsOpen()) return error.NoProjectOpen;
    self.mWindowIcon.clearRetainingCapacity();
    self.mVersion +%= 1;
    try self.SaveProjectFile(engine_context);
}

/// Makes `setting` the path from the project folder of the file at abs_path, and writes the project file. The file
/// has to end in `extension`, and be inside the project folder
fn SetFileSetting(self: *Project, engine_context: *EngineContext, setting: *std.ArrayList(u8), abs_path: []const u8, extension: []const u8) !void {
    if (!self.IsOpen()) return error.NoProjectOpen;
    if (!std.ascii.eqlIgnoreCase(std.fs.path.extension(abs_path), extension)) return error.WrongFileKind;
    const inside = abs_path.len > self.mPath.items.len + 1 and
        std.mem.startsWith(u8, abs_path, self.mPath.items) and
        std.fs.path.isSep(abs_path[self.mPath.items.len]);
    if (!inside) return error.NotInProject;

    setting.clearRetainingCapacity();
    try setting.appendSlice(engine_context.Keep(), self.GetRelPath(abs_path));
    //the same path on every platform
    std.mem.replaceScalar(u8, setting.items, '\\', '/');
    self.mVersion +%= 1;

    try self.SaveProjectFile(engine_context);
}

/// Makes folder_abs_path a new project: a <folder name>.imprj project file, and every owner's default settings.
/// The project that was open is saved and closed first
pub fn New(self: *Project, engine_context: *EngineContext, folder_abs_path: []const u8) !void {
    const zone = Tracy.ZoneInit("Project::New", @src());
    defer zone.Deinit();

    try self.Close(engine_context);

    const file_name = try std.fmt.allocPrint(engine_context.Scratch(), "{s}{s}", .{ std.fs.path.basename(folder_abs_path), FILE_EXTENSION });
    try self.OpenFolder(engine_context, folder_abs_path, file_name);
    try self.mName.appendSlice(engine_context.Keep(), std.fs.path.basename(folder_abs_path));

    inline for (SETTINGS_OWNERS) |owner_field| {
        try @field(engine_context, owner_field).ResetProjectSettings(engine_context);
    }

    try self.Save(engine_context);
}

/// Opens the project whose project file is project_file_abs_path, reads the project file and loads every owner's settings.
/// The project that was open is saved and closed first
pub fn Open(self: *Project, engine_context: *EngineContext, project_file_abs_path: []const u8) !void {
    const zone = Tracy.ZoneInit("Project::Open", @src());
    defer zone.Deinit();

    try self.Close(engine_context);

    try self.OpenFolder(engine_context, std.fs.path.dirname(project_file_abs_path).?, std.fs.path.basename(project_file_abs_path));
    try self.LoadProjectFile(engine_context);

    inline for (SETTINGS_OWNERS) |owner_field| {
        try self.LoadOwnerSettings(engine_context, owner_field);
    }

    //references into the settings that were waiting on them (e.g. an AudioComponent's bus) can be resolved now
    engine_context.mSerializer.ResolveUUIDs();
}

/// Writes the project file and every owner's settings file. Does nothing while no project is open
pub fn Save(self: *Project, engine_context: *EngineContext) !void {
    if (!self.IsOpen()) return;

    const zone = Tracy.ZoneInit("Project::Save", @src());
    defer zone.Deinit();

    try self.SaveProjectFile(engine_context);

    try self.GetDirectory().createDirPath(engine_context.Io(), SETTINGS_FOLDER);
    inline for (SETTINGS_OWNERS) |owner_field| {
        try self.SaveOwnerSettings(engine_context, owner_field);
    }
}

/// Gives the project the build.zig and build.zig.zon that build its game and let ZLS see what its scripts import
/// (build_script.zig's ProjectBuild). For the editor, which like building a script needs the engine's folder to be the
/// one it runs in. Called on every open, so an engine or project that moved is picked up
pub fn WriteBuildFiles(self: *Project, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("Project::WriteBuildFiles", @src());
    defer zone.Deinit();

    const io = engine_context.Io();
    const scratch_allocator = engine_context.Scratch();

    const current = try self.ReadIfThere(engine_context, BUILD_FILE);
    if (current) |text| {
        if (!std.mem.startsWith(u8, text, BUILD_FILE_MARK)) return;
    }

    const engine_path = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", scratch_allocator);
    const relative = try std.fs.path.relativeAlloc(scratch_allocator, engine_path, null, self.mPath.items, engine_path);
    //a dependency's path can't be absolute, and there is no relative one to another drive
    if (std.fs.path.isAbsolute(relative)) return error.EngineOnAnotherDrive;
    std.mem.replaceScalar(u8, relative, '\\', '/');
    const zon = try std.fmt.allocPrint(scratch_allocator, "{s}{f}{s}", .{ BUILD_ZON_BEFORE_PATH, std.zig.fmtString(relative), BUILD_ZON_AFTER_PATH });

    //only when different: ZLS loads the build again when one changes
    if (current == null or !std.mem.eql(u8, current.?, BUILD_FILE_TEXT)) {
        try self.GetDirectory().writeFile(io, .{ .sub_path = BUILD_FILE, .data = BUILD_FILE_TEXT });
    }
    const current_zon = try self.ReadIfThere(engine_context, BUILD_ZON_FILE);
    if (current_zon == null or !std.mem.eql(u8, current_zon.?, zon)) {
        try self.GetDirectory().writeFile(io, .{ .sub_path = BUILD_ZON_FILE, .data = zon });
    }
}

/// A file in the project folder's text for this frame, null if it isn't there
fn ReadIfThere(self: *Project, engine_context: *EngineContext, rel_path: []const u8) !?[]const u8 {
    return self.GetDirectory().readFileAlloc(engine_context.Io(), rel_path, engine_context.Scratch(), .unlimited) catch |err| switch (err) {
        error.FileNotFound => null,
        else => |e| return e,
    };
}

/// Saves and closes the open project, if there is one. What the owners hold stays as it is until the next New or Open
pub fn Close(self: *Project, engine_context: *EngineContext) !void {
    if (!self.IsOpen()) return;
    try self.Save(engine_context);
    self.CloseFolder(engine_context);
}

fn OpenFolder(self: *Project, engine_context: *EngineContext, folder_abs_path: []const u8, file_name: []const u8) !void {
    const keep_allocator = engine_context.Keep();

    self.mDirectory = try std.Io.Dir.openDirAbsolute(engine_context.Io(), folder_abs_path, .{});
    errdefer self.CloseFolder(engine_context);

    try self.mPath.appendSlice(keep_allocator, folder_abs_path);
    try self.mFileName.appendSlice(keep_allocator, file_name);
}

fn CloseFolder(self: *Project, engine_context: *EngineContext) void {
    if (self.mDirectory) |dir| dir.close(engine_context.Io());
    self.mDirectory = null;
    self.mPath.clearRetainingCapacity();
    self.mFileName.clearRetainingCapacity();
    for (&self.mEntries.values) |*entry| entry.clearRetainingCapacity();
    self.mName.clearRetainingCapacity();
    self.mWindowIcon.clearRetainingCapacity();
    self.mVersion +%= 1;
}

fn SaveProjectFile(self: *Project, engine_context: *EngineContext) !void {
    var project_file: ProjectFile = .{ .Name = self.GetName(), .WindowIcon = self.GetWindowIcon() };
    inline for (comptime std.enums.values(Entry)) |entry| @field(project_file, entry.FieldName()) = self.GetEntry(entry);
    try self.WriteJson(engine_context, self.mFileName.items, project_file);
}

fn LoadProjectFile(self: *Project, engine_context: *EngineContext) !void {
    const scratch_allocator = engine_context.Scratch();
    const contents = try self.GetDirectory().readFileAlloc(engine_context.Io(), self.mFileName.items, scratch_allocator, .unlimited);
    const project_file = try std.json.parseFromSliceLeaky(ProjectFile, scratch_allocator, contents, .{});
    inline for (comptime std.enums.values(Entry)) |entry| {
        try self.mEntries.getPtr(entry).appendSlice(engine_context.Keep(), @field(project_file, entry.FieldName()));
    }
    try self.mName.appendSlice(engine_context.Keep(), project_file.Name);
    try self.mWindowIcon.appendSlice(engine_context.Keep(), project_file.WindowIcon);
    self.mVersion +%= 1;
}

fn SettingsPath(comptime owner_field: []const u8) []const u8 {
    return SETTINGS_FOLDER ++ "/" ++ @FieldType(EngineContext, owner_field).ProjectSettingsName ++ ".json";
}

fn SaveOwnerSettings(self: *Project, engine_context: *EngineContext, comptime owner_field: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(engine_context.Scratch());
    defer out.deinit();

    var write_stream: std.json.Stringify = .{ .writer = &out.writer, .options = STRINGIFY_OPTIONS };
    try @field(engine_context, owner_field).SaveProjectSettings(engine_context, &write_stream);

    //the whole file at once, so a failed save never leaves a half written one behind
    try self.GetDirectory().writeFile(engine_context.Io(), .{ .sub_path = comptime SettingsPath(owner_field), .data = out.written() });
}

fn LoadOwnerSettings(self: *Project, engine_context: *EngineContext, comptime owner_field: []const u8) !void {
    const owner = &@field(engine_context, owner_field);

    //a project from before the owner kept settings has no file for it: it gets a new project's
    const contents = self.GetDirectory().readFileAlloc(engine_context.Io(), comptime SettingsPath(owner_field), engine_context.Scratch(), .unlimited) catch |err| switch (err) {
        error.FileNotFound => return try owner.ResetProjectSettings(engine_context),
        else => return err,
    };

    var scanner = std.json.Scanner.initCompleteInput(engine_context.Scratch(), contents);
    defer scanner.deinit();
    try owner.LoadProjectSettings(engine_context, &scanner);
}

fn WriteJson(self: *Project, engine_context: *EngineContext, rel_path: []const u8, value: anytype) !void {
    var out: std.Io.Writer.Allocating = .init(engine_context.Scratch());
    defer out.deinit();

    var write_stream: std.json.Stringify = .{ .writer = &out.writer, .options = STRINGIFY_OPTIONS };
    try write_stream.write(value);

    try self.GetDirectory().writeFile(engine_context.Io(), .{ .sub_path = rel_path, .data = out.written() });
}
