const builtin = @import("builtin");
const ListInd = @import("../ECS/Components.zig").ListInd;
pub const AssetMetaData = @import("Asset/AssetMetaData.zig");
pub const FileMetaData = @import("Asset/FileMetaData.zig");
pub const PendingDelete = @import("Asset/PendingDelete.zig");
pub const LoadFailedComponent = @import("Asset/LoadFailedComponent.zig");
pub const LoadingComponent = @import("Asset/LoadingComponent.zig");
pub const LoadEndedComponent = @import("Asset/LoadEndedComponent.zig");
pub const FileChangedTag = @import("Asset/FileChangedTag.zig");
pub const GenMetaData = @import("Asset/GenMetaData.zig");
pub const ScriptAsset = @import("Asset/ScriptAsset.zig");
pub const DataAsset = @import("Asset/DataAsset.zig");
pub const Texture2D = @import("Asset/Texture2D.zig");
pub const TextAsset = @import("Asset/TextAsset.zig");
pub const AudioAsset = @import("Asset/AudioAsset.zig");
pub const ThemeAsset = @import("Asset/ThemeAsset.zig");
pub const EnumAsset = @import("Asset/EnumAsset.zig");
pub const SpriteAnimAsset = @import("Asset/SpriteAnimAsset.zig");

//the ECS objects loaded from their files, see ObjectAsset.zig
const ObjectAsset = @import("Asset/ObjectAsset.zig").ObjectAsset;
pub const EntityAsset = ObjectAsset(@import("../ECSObjects/Entity.zig"), "EntityAsset");
pub const SceneAsset = ObjectAsset(@import("../ECSObjects/Scene.zig"), "SceneAsset");
pub const PlayerAsset = ObjectAsset(@import("../ECSObjects/Player.zig"), "PlayerAsset");
pub const GCAsset = ObjectAsset(@import("../ECSObjects/GameContext.zig"), "GCAsset");

/// The asset an object of type obj_t is loaded as, e.g. Entity -> EntityAsset
pub fn ObjectAssetFor(comptime obj_t: type) type {
    const asset_types = [_]type{ EntityAsset, SceneAsset, PlayerAsset, GCAsset };
    inline for (asset_types) |asset_t| {
        if (@FieldType(asset_t, "mObject") == obj_t) return asset_t;
    }
    @compileError(@typeName(obj_t) ++ " has no asset type");
}

pub const ComponentsList = [_]type{
    Texture2D,
    ScriptAsset,
    DataAsset,
    TextAsset,
    AssetMetaData,
    FileMetaData,
    PendingDelete,
    LoadFailedComponent,
    LoadingComponent,
    LoadEndedComponent,
    FileChangedTag,
    GenMetaData,
    AudioAsset,
    ThemeAsset,
    EnumAsset,
    SpriteAnimAsset,
    EntityAsset,
    SceneAsset,
    PlayerAsset,
    GCAsset,
} ++ TestOnly;

/// Pretend assets in a test exe, whose loads the tests hold up and make fail (Tests/ECSManagers/AsyncLoadTests.zig)
const TestOnly = if (builtin.is_test) @import("../Tests/ECSManagers/PretendAsset.zig").ALL else [_]type{};

pub const EComponents = enum(16) {
    Texture2D = ListInd(&ComponentsList, Texture2D),
    ScriptAsset = ListInd(&ComponentsList, ScriptAsset),
    DataAsset = ListInd(&ComponentsList, DataAsset),
    TextAsset = ListInd(&ComponentsList, TextAsset),
    AssetMetaData = ListInd(&ComponentsList, AssetMetaData),
    FileMetaData = ListInd(&ComponentsList, FileMetaData),
    PendingDelete = ListInd(&ComponentsList, PendingDelete),
    LoadFailedComponent = ListInd(&ComponentsList, LoadFailedComponent),
    LoadingComponent = ListInd(&ComponentsList, LoadingComponent),
    LoadEndedComponent = ListInd(&ComponentsList, LoadEndedComponent),
    FileChangedTag = ListInd(&ComponentsList, FileChangedTag),
    GenMetaData = ListInd(&ComponentsList, GenMetaData),
    AudioAsset = ListInd(&ComponentsList, AudioAsset),
    ThemeAsset = ListInd(&ComponentsList, ThemeAsset),
    EnumAsset = ListInd(&ComponentsList, EnumAsset),
    SpriteAnimAsset = ListInd(&ComponentsList, SpriteAnimAsset),
    EntityAsset = ListInd(&ComponentsList, EntityAsset),
    SceneAsset = ListInd(&ComponentsList, SceneAsset),
    PlayerAsset = ListInd(&ComponentsList, PlayerAsset),
    GCAsset = ListInd(&ComponentsList, GCAsset),
};

/// The assets that are unloaded when their file changes, and loaded again the next time they are asked for. A script (or
/// a data file, DataAsset) is not one of them: it is swapped for its new build in place, keeping its instances (see
/// ScriptAsset.Reload)
pub const FileUpdateList = [_]type{
    Texture2D,
    TextAsset,
    AudioAsset,
    ThemeAsset,
    EnumAsset,
    SpriteAnimAsset,
    EntityAsset,
    SceneAsset,
    PlayerAsset,
    GCAsset,
};
