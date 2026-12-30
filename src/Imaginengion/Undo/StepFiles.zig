//! Which files an entry of a world's Timeline changed, for saying which have changes not saved yet (HistoryBuffer): the
//! scene of an entity, and for a player or game context the one at the top of its hierarchy, by UUID. Only what a save writes
//! counts: a component the files have (each object type's SerializeList), and of one with SameSaved only the part that is
//! saved, a script's variables, and where an object sits. An
//! object that moved from one file to another changed both, so each is looked for as it was before the entry and as it is
//! after. For the newest entry, right after it is ended: after it is then how the world is now.
const std = @import("std");
const WorldManager = @import("../Core/WorldManager.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const UUIDComponent = EntityComponents.UUIDComponent;
const ScriptComponent = EntityComponents.ScriptComponent;
const UIComponents = @import("../ECSComponents/UIComponents.zig");

/// Where each of the world's ECSs is among its Timeline's tracks (WorldManager.ECSs)
const ENTITIES = 0;
const GAME_CONTEXTS = 1;
const PLAYERS = 2;
const SCENES = 3;
const ELEMENTS = 5;

const NULL_ID = Entity.NullObject;

/// The files entry `index` of `world`'s Timeline changed, each once, in `scratch_allocator`
pub fn Of(scratch_allocator: std.mem.Allocator, world: *WorldManager, index: usize) ![]const u64 {
    var files: std.AutoArrayHashMapUnmanaged(u64, void) = .empty;
    inline for (.{ Side.Before, Side.After }) |side| {
        var reader = Reader(side){ .mWorld = world, .mIndex = index };
        inline for (.{ ENTITIES, GAME_CONTEXTS, PLAYERS, SCENES }) |ecs| {
            for (world.mTimeline.mTracks[ecs].RowsOf(index)) |row| {
                if (!IsSaved(world, ecs, row)) continue;
                if (reader.FileOf(ecs, row)) |file| try files.put(scratch_allocator, file, {});
            }
        }
        for (world.mTimeline.mTracks[ELEMENTS].RowsOf(index)) |row| {
            if (!IsSaved(world, ELEMENTS, row)) continue;
            const owner = (reader.GetIn(ELEMENTS, UIComponents.ElementOwnerComponent, row) orelse continue).mOwner;
            if (owner.mID == NULL_ID) continue;
            if (reader.FileOfID(ENTITIES, owner.mID)) |file| try files.put(scratch_allocator, file, {});
        }
    }
    return files.keys();
}

fn ECSOf(comptime ecs: usize) type {
    return @typeInfo(@typeInfo(@typeInfo(@TypeOf(WorldManager.ECSs)).@"fn".return_type.?).@"struct".field_types[ecs]).pointer.child;
}

fn SaveListOf(comptime ecs: usize) []const type {
    return switch (ecs) {
        ENTITIES => &EntityComponents.SerializeList,
        GAME_CONTEXTS => &@import("../ECSComponents/GCComponents.zig").SerializeList,
        PLAYERS => &@import("../ECSComponents/PComponents.zig").SerializeList,
        SCENES => &@import("../ECSComponents/SComponents.zig").SerializeList,
        ELEMENTS => &UIComponents.SerializeList,
        else => unreachable,
    };
}

// whether what the row's object had changed is any of what a save writes
fn IsSaved(world: *WorldManager, comptime ecs: usize, row: anytype) bool {
    if (row.mBefore != row.mAfter) return true;
    const ECS = ECSOf(ecs);
    inline for (comptime SaveListOf(ecs)) |component_type| {
        if (row.mTouched.isSet(ECS.ComponentInd(component_type)) and !IsSavedTheSame(world, ecs, component_type, row)) return true;
    }
    if (ecs == ELEMENTS) return false;
    return row.mTouched.isSet(ECS.ComponentInd(ScriptComponent)) or
        row.mTouched.isSet(ECS.ComponentInd(ECS.ParentComponent)) or row.mTouched.isSet(ECS.ComponentInd(ECS.ChildComponent));
}

// whether the entry changed the component only in what isn't saved. Not known, so false, for one with no SameSaved
fn IsSavedTheSame(world: *WorldManager, comptime ecs: usize, comptime component_type: type, row: anytype) bool {
    if (comptime !@hasDecl(component_type, "SameSaved")) return false;
    var before = Reader(.Before){ .mWorld = world, .mIndex = 0 };
    var after = Reader(.After){ .mWorld = world, .mIndex = 0 };
    const was = before.GetIn(ecs, component_type, row) orelse return false;
    return was.SameSaved(after.GetIn(ecs, component_type, row) orelse return false);
}

const Side = enum { Before, After };

/// Reads the world as it was on one side of the entry
fn Reader(comptime side: Side) type {
    return struct {
        const Self = @This();

        mWorld: *WorldManager,
        mIndex: usize,
        /// the last scene looked up, most entities being in the same one as the one before them
        mScene: u32 = NULL_ID,
        mSceneFile: ?u64 = null,

        /// The component of an object the entry has a row for, null if it had none, or wasn't there
        fn GetIn(self: *Self, comptime ecs: usize, comptime component_type: type, row: anytype) ?*const component_type {
            const live = self.mWorld.ECSs()[ecs];
            if (side == .After) return if (row.mAfter) live.GetComponent(component_type, row.mEntity) else null;
            if (!row.mBefore) return null;
            if (row.mAfter and !row.mTouched.isSet(ECSOf(ecs).ComponentInd(component_type))) return live.GetComponent(component_type, row.mEntity);
            return self.mWorld.mTimeline.mTracks[ecs].OtherSideOf(component_type, row);
        }

        /// The component of any object
        fn Get(self: *Self, comptime ecs: usize, comptime component_type: type, id: u32) ?*const component_type {
            if (side == .Before) {
                for (self.mWorld.mTimeline.mTracks[ecs].RowsOf(self.mIndex)) |row| {
                    if (row.mEntity == id) return self.GetIn(ecs, component_type, row);
                }
            }
            const live = self.mWorld.ECSs()[ecs];
            return if (live.IsActiveEntity(id)) live.GetComponent(component_type, id) else null;
        }

        /// The file the row's object is in: its scene's for an entity, else that of the object at the top of its hierarchy (a
        /// script is under what it is on)
        fn FileOf(self: *Self, comptime ecs: usize, row: anytype) ?u64 {
            if (ecs == ENTITIES) {
                if (self.GetIn(ecs, EntitySceneComponent, row)) |in_scene| return self.FileOfScene(in_scene.mScene.mID);
            }
            if (self.GetIn(ecs, ECSOf(ecs).ChildComponent, row)) |child| return self.FileOfID(ecs, child.mParent);
            return if (self.GetIn(ecs, UUIDComponent, row)) |uuid| uuid.ID else null;
        }

        fn FileOfID(self: *Self, comptime ecs: usize, id: u32) ?u64 {
            var top = id;
            while (true) {
                if (ecs == ENTITIES) {
                    if (self.Get(ecs, EntitySceneComponent, top)) |in_scene| return self.FileOfScene(in_scene.mScene.mID);
                }
                const child = self.Get(ecs, ECSOf(ecs).ChildComponent, top) orelse break;
                top = child.mParent;
            }
            return if (self.Get(ecs, UUIDComponent, top)) |uuid| uuid.ID else null;
        }

        fn FileOfScene(self: *Self, id: u32) ?u64 {
            if (id != self.mScene) {
                self.mScene = id;
                self.mSceneFile = if (self.Get(SCENES, UUIDComponent, id)) |uuid| uuid.ID else null;
            }
            return self.mSceneFile;
        }
    };
}
