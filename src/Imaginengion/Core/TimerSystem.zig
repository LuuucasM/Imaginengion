//! Which of a world's timers (TimerComponent) ended now: each one's EndedBetween over the stretch its clock last moved
//! (WorldClocks). Nothing is written to the timers. Run at the start of each tick, for the ones on the Unscaled clock, and
//! at the start of each game step, before the OnGameTick scripts, for the ones on the Game clock (Programs/GameTick.zig):
//!     const ended = try engine_context.mSystems.RunSystem(TimerSystem, engine_context, .{world});
//! What it hands back is in the world's Scratch, so it is gone by the next pass of the loop.
const std = @import("std");
const EngineContext = @import("EngineContext.zig");
const WorldManager = @import("WorldManager.zig");
const Tracy = @import("Tracy.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const TimerComponent = @import("../ECSComponents/Shared/TimerComponent.zig");

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");

pub const Name = "TimerSystem";

/// The object types a timer can be on, in the order everything else about them runs (scripts): the game's rules first,
/// then each player, each scene, and what is in them
pub const ObjectTypes = .{ GameContext, Player, Scene, Entity };

/// The objects whose timer ended now, by type
pub const Ended = struct {
    mGameContexts: std.ArrayList(GameContext.Type) = .empty,
    mPlayers: std.ArrayList(Player.Type) = .empty,
    mScenes: std.ArrayList(Scene.Type) = .empty,
    mEntities: std.ArrayList(Entity.Type) = .empty,

    /// The list for objects of type obj_t
    pub fn Of(self: *Ended, comptime obj_t: type) *std.ArrayList(obj_t.Type) {
        return switch (obj_t) {
            GameContext => &self.mGameContexts,
            Player => &self.mPlayers,
            Scene => &self.mScenes,
            Entity => &self.mEntities,
            else => @compileError("A timer can't be on a " ++ @typeName(obj_t)),
        };
    }

    /// The ids of the objects of type obj_t whose timer ended now
    pub fn Ids(self: *const Ended, comptime obj_t: type) []const obj_t.Type {
        return @constCast(self).Of(obj_t).items;
    }

    /// Whether no timer ended now
    pub fn IsEmpty(self: *const Ended) bool {
        return self.mGameContexts.items.len == 0 and self.mPlayers.items.len == 0 and self.mScenes.items.len == 0 and self.mEntities.items.len == 0;
    }
};

pub fn Run(_: *EngineContext, world: *WorldManager) !Ended {
    const zone = Tracy.ZoneInit("TimerSystem::Run", @src());
    defer zone.Deinit();

    var ended: Ended = .{};
    inline for (ObjectTypes) |obj_t| {
        const manager = world.GetManager(obj_t);
        const timed = try manager.GetGroup(world.Scratch(), GroupQuery{ .Component = TimerComponent });
        for (timed.items) |id| {
            if (!manager.mECSManager.IsActiveEntity(id)) continue;
            const timer = &(manager.GetComponent(TimerComponent, id) orelse continue).mTimer;
            if (timer.EndedBetween(world.mClocks.LastNow(timer.mClock), world.mClocks.Now(timer.mClock))) {
                try ended.Of(obj_t).append(world.Scratch(), id);
            }
        }
    }
    return ended;
}
