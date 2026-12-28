//! Loading everything an object uses ahead of time, instead of each asset the first time it is needed: its textures, fonts,
//! sounds, animations, themes, scripts and data files, those of its children and a scene's entities, and those of every
//! template a component, script variable or data field names. What starts a game (LoadNow), and what a loading screen waits
//! for (Load, each frame).
//! A script's variables are only known once it is compiled, so what it uses can turn up later than the script itself: Load
//! is called again until it is done, and how much there is can go up in between.
//! Not found this way, and still loaded when first needed: a file only named in a script's code, and what is in another
//! scene, player... a variable names (IM.ObjectFile), as following those from a game's menu would load all of the game. Its
//! LoadAhead does that one, and Options.mObjectFiles all of them.
//! A component that holds an asset says so with UsedAssets, a list of its fields and the type each is loaded as:
//!     pub const UsedAssets = .{.{ "mTexture", Texture2D }};
const AssetsUsed = @This();

const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Tracy = @import("../Core/Tracy.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const AComponents = @import("../ECSComponents/AComponents.zig");
const EComponents = @import("../ECSComponents/EComponents.zig");
const SComponents = @import("../ECSComponents/SComponents.zig");
const PComponents = @import("../ECSComponents/PComponents.zig");
const GCComponents = @import("../ECSComponents/GCComponents.zig");
const EntitySceneComponent = EComponents.EntitySceneComponent;
const ScriptComponent = EComponents.ScriptComponent;
const DataComponent = EComponents.DataComponent;
const TmplRefComponent = EComponents.TmplRefComponent;
const StyleComponent = @import("../ECSComponents/UIComponents.zig").StyleComponent;
const UIManager = @import("../UI/UIManager.zig");
const FieldKind = @import("../Scripts/ScriptABI.zig").FieldKind;
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const LoadOption = AssetHandle.LoadOption;

/// How far loading is: of the files found so far, how many are there. One that can't be loaded counts as there, since
/// waiting for it wouldn't help
pub const Progress = struct {
    mLoaded: usize = 0,
    mTotal: usize = 0,

    pub fn IsDone(self: Progress) bool {
        return self.mLoaded == self.mTotal;
    }

    /// From 0 to 1, for a loading bar. It can go back a little when a script turns out to use more
    pub fn Fraction(self: Progress) f32 {
        if (self.mTotal == 0) return 1;
        return @as(f32, @floatFromInt(self.mLoaded)) / @as(f32, @floatFromInt(self.mTotal));
    }
};

pub const Options = struct {
    /// Follow the object files (IM.ObjectFile) variables name too, and theirs: everything the game can get to from here
    mObjectFiles: bool = false,
};

/// Starts loading what `object` (an Entity, Scene, Player or GameContext, or a *WorldManager for all that is in it) uses and
/// isn't loaded, without waiting, and says how far it is. For once a frame until it IsDone
pub fn Load(engine_context: *EngineContext, object: anytype, options: Options) !Progress {
    return try Walk(engine_context, object, options, .WhenReady);
}

/// Load, returning once all of it is there
pub fn LoadNow(engine_context: *EngineContext, object: anytype, options: Options) !void {
    const zone = Tracy.ZoneInit("AssetsUsed::LoadNow", @src());
    defer zone.Deinit();
    //all of it started before any is waited for, and again for what the scripts turn out to use
    while (!(try Walk(engine_context, object, options, .WhenReady)).IsDone()) {
        _ = try Walk(engine_context, object, options, .Now);
    }
}

/// Load for what is in the object file `file` (a template, or a scene, player... to be loaded from it), which stays loaded
/// for as long as something holds the file
pub fn LoadFile(comptime obj_t: type, engine_context: *EngineContext, file: AssetHandle, options: Options) !Progress {
    var walker = try Walker.Init(engine_context, options, .WhenReady);
    try walker.File(obj_t, file);
    return walker.mProgress;
}

fn Walk(engine_context: *EngineContext, object: anytype, options: Options, option: LoadOption) !Progress {
    const zone = Tracy.ZoneInit("AssetsUsed::Walk", @src());
    defer zone.Deinit();
    var walker = try Walker.Init(engine_context, options, option);
    if (@TypeOf(object) == *WorldManager) try walker.World(object) else try walker.Tree(object);
    zone.Value(walker.mProgress.mTotal);
    return walker.mProgress;
}

const Walker = struct {
    /// An asset, and which type it is loaded as: one file can be used as two
    const Seen = struct { mID: AssetHandle.Type, mType: usize };

    mEngineContext: *EngineContext,
    mOptions: Options,
    mOption: LoadOption,
    mSeen: std.AutoHashMapUnmanaged(Seen, void) = .empty,
    mProgress: Progress = .{},

    fn Init(engine_context: *EngineContext, options: Options, option: LoadOption) !Walker {
        //loading changes the asset manager and the asset world, which a hook speculating in a batch mustn't: it runs again
        //on its own
        if (engine_context.mTransactions.RefuseSpeculative()) |err| return err;
        return .{ .mEngineContext = engine_context, .mOptions = options, .mOption = option };
    }

    fn World(self: *Walker, world: *WorldManager) anyerror!void {
        inline for (.{ Scene, Entity, Player, GameContext }) |ObjectType| {
            //the script children too, each an object of its own
            const ids = try world.GetManager(ObjectType).mECSManager.GetAllEntities(self.mEngineContext.Scratch());
            for (ids.items) |id| try self.Own(ObjectType{ .mID = id, .mManager = world });
        }
    }

    /// What `object` uses, and everything under it
    fn Tree(self: *Walker, object: anytype) anyerror!void {
        const Self = @TypeOf(object);
        try self.Own(object);
        var scripts = object.GetIterator(.Script);
        while (scripts.next()) |script| try self.Own(script);
        var children = object.GetIterator(.Child);
        while (children.next()) |child| try self.Tree(child);
        if (Self == Scene) {
            //every one of its entities, at any depth
            const ids = try object.GetEntityGroup(self.mEngineContext.Scratch(), .{ .Component = EntitySceneComponent });
            for (ids.items) |id| {
                const entity = object.GetEntity(id);
                try self.Own(entity);
                var entity_scripts = entity.GetIterator(.Script);
                while (entity_scripts.next()) |script| try self.Own(script);
            }
        }
    }

    /// What the components of `object` itself use, or of a script child
    fn Own(self: *Walker, object: anytype) anyerror!void {
        const Self = @TypeOf(object);
        const engine_context = self.mEngineContext;
        inline for (comptime SavedComponents(Self)) |component_type| {
            comptime CheckDeclared(component_type);
            if (@hasDecl(component_type, "UsedAssets")) {
                inline for (component_type.UsedAssets) |used| {
                    //looked up each time: loading a template can move the storage it is in
                    if (object.GetComponent(component_type)) |component| _ = try self.Asset(used[1], @field(component, used[0]));
                }
            }
        }
        if (object.GetComponent(TmplRefComponent)) |tmpl_ref| try self.File(Self, tmpl_ref.mTmpl);
        if (object.GetComponent(DataComponent)) |data| {
            if (try self.Asset(AComponents.DataAsset, data.mFile) != null) _ = try DataComponent.CatchUp(engine_context, object, .WhenReady);
            if (object.GetComponent(DataComponent).?.Values()) |values| try self.Variables(values);
        }
        if (object.GetComponent(ScriptComponent)) |script| {
            if (try self.Asset(AComponents.ScriptAsset, script.mScriptAssetHandle) != null) try ScriptsProcessor.CatchUpScript(Self, object, engine_context, false);
            if (ScriptValues.InstanceOf(object.GetComponent(ScriptComponent).?)) |variables| try self.Variables(variables);
        }
        if (Self == Entity) {
            if (UIManager.GetUIComponent(object, StyleComponent)) |style| {
                if (try self.Asset(AComponents.ThemeAsset, style.mTheme)) |theme| {
                    for (theme.mStyles.values()) |named| _ = try self.Asset(AComponents.TextAsset, named.Font);
                }
            }
        }
    }

    /// The files a script's variables or a data file's fields name
    fn Variables(self: *Walker, instance: ScriptValues.Instance) anyerror!void {
        const Named = struct { mKind: FieldKind, mFile: AssetHandle };
        var named: std.ArrayList(Named) = .empty;
        //all of them read first: loading a template can make more instances, and move them
        for (instance.mInfo.Fields()) |field| {
            switch (field.mKind) {
                inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| {
                    const file = ScriptValues.VariableAt(kind.FileVarType(), instance, field).mFile;
                    try named.append(self.mEngineContext.Scratch(), .{ .mKind = kind, .mFile = file });
                },
                else => {},
            }
        }
        for (named.items) |file| {
            switch (file.mKind) {
                inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl => |kind| try self.File(kind.FileVarType().Object, file.mFile),
                inline .EntityFile, .SceneFile, .PlayerFile, .GameContextFile => |kind| {
                    if (self.mOptions.mObjectFiles) try self.File(kind.FileVarType().Object, file.mFile);
                },
                .Texture => _ = try self.Asset(AComponents.Texture2D, file.mFile),
                .Audio => _ = try self.Asset(AComponents.AudioAsset, file.mFile),
                else => unreachable,
            }
        }
    }

    /// An object's file, read once into the asset world, and what is in it. One inside itself is only gone into once
    fn File(self: *Walker, comptime obj_t: type, file: AssetHandle) anyerror!void {
        const asset = try self.Asset(AComponents.ObjectAssetFor(obj_t), file) orelse return;
        const object = asset.mObject;
        try self.Tree(object);
    }

    /// Asks for one asset, and counts it. It, the first time it comes up if it is there by now, else null
    fn Asset(self: *Walker, comptime asset_type: type, handle: AssetHandle) anyerror!?*asset_type {
        if (!handle.IsIDValid()) return null;
        const seen = try self.mSeen.getOrPut(self.mEngineContext.Scratch(), .{ .mID = handle.mID, .mType = comptime TypeIndex(asset_type) });
        if (seen.found_existing) return null;

        const asset_manager = &self.mEngineContext.mAssetManager;
        self.mProgress.mTotal += 1;
        if (!asset_manager.HasLoadFailed(asset_type, handle.mID)) {
            const asked: anyerror!*asset_type = handle.GetAsset(self.mEngineContext, asset_type, self.mOption);
            if (asked) |_| {
                if (asset_manager.IsArriving(asset_type, handle.mID)) return null;
            } else |err| switch (err) {
                error.StillLoading => return null,
                error.OutOfMemory => return err,
                //it can't be had, which whatever uses it will find out and say
                else => {},
            }
        }
        self.mProgress.mLoaded += 1;
        return asset_manager.GetLoadedAsset(asset_type, handle.mID);
    }
};

fn TypeIndex(comptime asset_type: type) usize {
    for (AComponents.ComponentsList, 0..) |listed, i| {
        if (listed == asset_type) return i;
    }
    @compileError(@typeName(asset_type) ++ " is not an asset type");
}

fn SavedComponents(comptime obj_t: type) []const type {
    return switch (obj_t) {
        Entity => &EComponents.SerializeList,
        Scene => &SComponents.SerializeList,
        Player => &PComponents.SerializeList,
        GameContext => &GCComponents.SerializeList,
        else => @compileError(@typeName(obj_t) ++ " has no saved components"),
    };
}

/// A compile error for a component that holds an asset nothing here knows of, which would turn up late in every game
fn CheckDeclared(comptime component_type: type) void {
    if (component_type == DataComponent or component_type == TmplRefComponent or @hasDecl(component_type, "UsedAssets")) return;
    switch (@typeInfo(component_type)) {
        .@"struct" => |info| for (info.field_names, info.field_types) |name, field_type| {
            if (field_type == AssetHandle) @compileError(@typeName(component_type) ++ "." ++ name ++ " holds an asset: say which type with UsedAssets, for AssetsUsed");
        },
        else => {},
    }
}
