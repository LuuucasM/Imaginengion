//! Where undo keeps its copies (.claude/notes/undo-plan.md): one ECS for each of the four object types, made with the
//! same component list as the world's, so a component sits at the same index in both. A history entity holds copies
//! of one object's components as they were at one moment. It is never drawn, run or saved, and nothing else knows
//! these ECSs (no systems or transactions layer), so every change to them is made right away.
//! The main editor's history and every template window's share this one (HistoryBuffer).
const std = @import("std");
const ECSManager = @import("../ECS/ECSManager.zig").ECSManager;
const EngineContext = @import("../Core/EngineContext.zig");

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");

const HistoryECS = @This();

/// Which of the four object types a copy is of
pub const ObjectKind = enum { Entity, Scene, Player, GameContext };

/// A history entity's id, in the ECS for its object's kind
pub const CopyID = u32;

pub const EntityECS = ECSManager(Entity.Type, &EntityComponents.ComponentsList, "HistoryEntityECS");
pub const SceneECS = ECSManager(Scene.Type, &SceneComponents.ComponentsList, "HistorySceneECS");
pub const PlayerECS = ECSManager(Player.Type, &PlayerComponents.ComponentsList, "HistoryPlayerECS");
pub const GameContextECS = ECSManager(GameContext.Type, &GameContextComponents.ComponentsList, "HistoryGameContextECS");

pub fn ECSType(comptime kind: ObjectKind) type {
    return switch (kind) {
        .Entity => EntityECS,
        .Scene => SceneECS,
        .Player => PlayerECS,
        .GameContext => GameContextECS,
    };
}

pub const empty: HistoryECS = .{
    .mEntities = .empty,
    .mScenes = .empty,
    .mPlayers = .empty,
    .mGameContexts = .empty,
};

mEntities: EntityECS,
mScenes: SceneECS,
mPlayers: PlayerECS,
mGameContexts: GameContextECS,

/// `keep_allocator` is the Keep of whoever owns the history (the editor), the copies' memory is taken through it
pub fn Init(self: *HistoryECS, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) !void {
    try self.mEntities.Init(keep_allocator);
    errdefer self.mEntities.Deinit(engine_context);
    try self.mScenes.Init(keep_allocator);
    errdefer self.mScenes.Deinit(engine_context);
    try self.mPlayers.Init(keep_allocator);
    errdefer self.mPlayers.Deinit(engine_context);
    try self.mGameContexts.Init(keep_allocator);
}

pub fn Deinit(self: *HistoryECS, engine_context: *EngineContext) void {
    self.mEntities.Deinit(engine_context);
    self.mScenes.Deinit(engine_context);
    self.mPlayers.Deinit(engine_context);
    self.mGameContexts.Deinit(engine_context);
}

pub fn ECSOf(self: *HistoryECS, comptime kind: ObjectKind) *ECSType(kind) {
    return &@field(self, switch (kind) {
        .Entity => "mEntities",
        .Scene => "mScenes",
        .Player => "mPlayers",
        .GameContext => "mGameContexts",
    });
}

/// A new history entity, with no copies on it yet, for an object of `kind`
pub fn Create(self: *HistoryECS, kind: ObjectKind) !CopyID {
    switch (kind) {
        inline else => |known| return try self.ECSOf(known).CreateEntity(),
    }
}

/// Destroys a history entity and the copies on it, each component's Deinit freeing what it owns
pub fn Destroy(self: *HistoryECS, engine_context: *EngineContext, kind: ObjectKind, id: CopyID) !void {
    switch (kind) {
        inline else => |known| try self.ECSOf(known).DestroyEntity(engine_context, id),
    }
}

pub fn IsActive(self: *HistoryECS, kind: ObjectKind, id: CopyID) bool {
    switch (kind) {
        inline else => |known| return self.ECSOf(known).IsActiveEntity(id),
    }
}

/// Puts a copy of `component` on history entity `id`: a deep one for a type that owns memory (its Clone), made with
/// this ECS's Keep for that type, so it is freed with the history entity and shares nothing with the original
pub fn Put(self: *HistoryECS, engine_context: *EngineContext, comptime kind: ObjectKind, id: CopyID, component: anytype) !void {
    const component_t = @TypeOf(component.*);
    const ecs = self.ECSOf(kind);
    const has_clone = comptime @hasDecl(component_t, "Clone");
    var copy: component_t = if (has_clone) try component.Clone(engine_context, ecs.KeepFor(component_t)) else component.*;
    errdefer if (has_clone) copy.Deinit(engine_context, ecs.KeepFor(component_t));
    _ = try ecs.AddComponent(engine_context, id, copy);
}

/// Whether history entity `id` holds a copy of `component_type`: for a tag, which has no value to Get
pub fn Has(self: *HistoryECS, comptime kind: ObjectKind, comptime component_type: type, id: CopyID) bool {
    return self.ECSOf(kind).HasComponent(component_type, id);
}

/// The copy of `component_type` on history entity `id`, null when the entity holds none
pub fn Get(self: *HistoryECS, comptime kind: ObjectKind, comptime component_type: type, id: CopyID) ?*const component_type {
    return self.ECSOf(kind).GetComponent(component_type, id);
}

/// Whether every component type copied in `inner` (a before and an after copy of one object, either null) is copied
/// in `outer` too, on either side: whether a step `inner` can be merged into `outer`, `outer`'s before copy standing
/// for both (HistoryBuffer.Push)
pub fn Covers(self: *HistoryECS, kind: ObjectKind, outer: [2]?CopyID, inner: [2]?CopyID) bool {
    switch (kind) {
        inline else => |known| {
            const ecs = self.ECSOf(known);
            inline for (comptime ComponentsList(known)) |component_type| {
                if (_HasIn(ecs, component_type, inner) and !_HasIn(ecs, component_type, outer)) return false;
            }
            return true;
        },
    }
}

fn _HasIn(ecs: anytype, comptime component_type: type, copies: [2]?CopyID) bool {
    for (copies) |maybe_copy| {
        const copy = maybe_copy orelse continue;
        if (ecs.HasComponent(component_type, copy)) return true;
    }
    return false;
}

fn ComponentsList(comptime kind: ObjectKind) []const type {
    return switch (kind) {
        .Entity => &EntityComponents.ComponentsList,
        .Scene => &SceneComponents.ComponentsList,
        .Player => &PlayerComponents.ComponentsList,
        .GameContext => &GameContextComponents.ComponentsList,
    };
}
