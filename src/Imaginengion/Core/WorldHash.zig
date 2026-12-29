//! A played world's state as a list of hashes, one for each field of each component of each object: what two runs of the
//! same game are compared by (Core/RunLog.zig), so a difference can be named rather than only noticed. Also the state a
//! world has outside its components: its clocks, random numbers, timers from code, input, which bodies touch, the events still
//! waiting, what the pointer holds, and in its UI what is open, typed into, dragged and scrolled.
//!
//! What a pointer points at isn't followed, only lists and text are: a handle counts as its object's id, an asset as its
//! file. Left out is what is worked out again from the rest, and what is only this machine's (Skipped, IsSkippedField,
//! IsLayouts): what it draws into, and what layout works out, which goes by the window's size. A script's variables go in
//! by name as they are saved (ScriptValues.Write), and besides those the ones never saved (a name starting with _) and which
//! object an object's file variable has loaded.
const std = @import("std");
const Tracy = @import("Tracy.zig");
const WorldManager = @import("WorldManager.zig");
const WorldRandom = @import("WorldRandom.zig");
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const ScriptABI = @import("../Scripts/ScriptABI.zig");
const CodeTimer = @import("../ECSObjects/CodeTimer.zig");
const GameEvents = @import("../Scripts/GameEvents.zig");

const LayoutSystem = @import("../UI/LayoutSystem.zig");
const UIManager = @import("../UI/UIManager.zig");
const ScrollStateComponent = @import("../ECSComponents/UIComponents.zig").ScrollStateComponent;

const Entity = @import("../ECSObjects/Entity.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const UIElement = @import("../ECSObjects/UIElement.zig");
const EntityComponents = @import("../ECSComponents/EComponents.zig");
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");
const CodeTimerComponents = @import("../ECSComponents/CTComponents.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const DataComponent = @import("../ECSComponents/Shared/DataComponent.zig");

/// What an entry is about
pub const Kind = enum(u8) { Entity, Scene, Player, GameContext, CodeTimer, World };

pub const Key = struct {
    mKind: Kind,
    /// the component's place in its kind's list, or which part of the world's own state
    mComponent: u8,
    /// its field's name hashed, 0 for a tag
    mField: u32,
    /// the object's id
    mID: u32,
};

pub const Entry = struct {
    mKey: Key,
    mHash: u64,
    /// the names behind mKey. mField's is empty for a tag
    mComponent: []const u8,
    mField: []const u8,
};

/// Not part of the game's result: what is still to be worked out again after a change, which depends on when the loop's
/// passes fall, and what this machine draws into
const Skipped = [_]type{
    EntityComponents.TransformDirtyTag,
    EntityComponents.LayoutDirtyTag,
    EntityComponents.LayoutHiddenTag,
    EntityComponents.ScreenComponent,
    EntityComponents.DisplayComponent,
};

/// Fields left out for the same reasons, or because they are gone into another way
fn IsSkippedField(comptime T: type, comptime field: []const u8) bool {
    const skipped: []const []const u8 = switch (T) {
        //AddVariables
        ScriptComponent => &.{ "mInstance", "mLinks", "mWaiting" },
        DataComponent => &.{ "mInstance", "mLinks", "mWaiting", "mWaitingFor", "_LoadValues" },
        //the world transform, from the local ones
        EntityComponents.TransformComponent => &.{"_InternalData"},
        EntityComponents.LayoutComponent => &.{ "mComputedSize", "mFitsNothing", "mMeasuredText" },
        EntityComponents.ViewComponent => &.{ "mViewportWidth", "mViewportHeight", "mAspectRatio", "mProjection", "mFovScale", "mScreenShape" },
        SceneComponents.SceneComponent => &.{"mLayoutArea"},
        WorldRandom => &.{"mRuns"},
        //their own bytes, which hold pointers: which events they are and how big, not what is in them
        GameEvents.GameEventManager.Queue => &.{"mBytes"},
        else => return false,
    };
    for (skipped) |name| {
        if (std.mem.eql(u8, name, field)) return true;
    }
    return false;
}

/// Whether layout works out this field of `entity`'s component (LayoutSystem.OwnedOf)
fn IsLayouts(entity: Entity, comptime T: type, comptime field: []const u8) bool {
    const owned = LayoutSystem.OwnedOf(entity);
    return switch (T) {
        EntityComponents.TransformComponent => (comptime std.mem.eql(u8, field, "_Translation")) and owned.Position != .Hand,
        EntityComponents.ShapeComponent => owned.Size != .Hand,
        EntityComponents.TextComponent => (comptime std.mem.eql(u8, field, "mBounds") or std.mem.eql(u8, field, "mFontSize")) and owned.Size != .Hand,
        else => false,
    };
}

/// The components that say where an entity is and how it looks
fn IsPlacedOrShown(comptime T: type) bool {
    return T == EntityComponents.TransformComponent or T == EntityComponents.ShapeComponent or T == EntityComponents.SurfaceComponent;
}

const HIERARCHY = "hierarchy";

fn NameOf(comptime component_type: type) []const u8 {
    return if (@hasDecl(component_type, "Name")) component_type.Name else Tracy.ShortTypeName(component_type);
}

/// What the component `key` is about is called, for one no entry at hand has the name of
pub fn ComponentName(key: Key) []const u8 {
    switch (key.mKind) {
        .World => return "",
        inline else => |kind| {
            const names = comptime blk: {
                const components: []const type = switch (kind) {
                    .Entity => &EntityComponents.ComponentsList,
                    .Scene => &SceneComponents.ComponentsList,
                    .Player => &PlayerComponents.ComponentsList,
                    .GameContext => &GameContextComponents.ComponentsList,
                    .CodeTimer => &CodeTimerComponents.ComponentsList,
                    .World => unreachable,
                };
                var list: [components.len + 1][]const u8 = undefined;
                for (components, 0..) |component_type, i| list[i] = NameOf(component_type);
                list[components.len] = HIERARCHY;
                break :blk list;
            };
            return if (key.mComponent < names.len) names[key.mComponent] else "";
        },
    }
}

const Gatherer = struct {
    mScratch: std.mem.Allocator,
    mEntries: std.ArrayList(Entry) = .empty,

    fn Add(self: *Gatherer, kind: Kind, component_ind: usize, id: u32, component: []const u8, field: []const u8, hash: u64) !void {
        try self.mEntries.append(self.mScratch, .{
            .mKey = .{ .mKind = kind, .mComponent = @intCast(component_ind), .mField = if (field.len == 0) 0 else NameHash(field), .mID = id },
            .mHash = hash,
            .mComponent = component,
            .mField = field,
        });
    }

    fn AddECS(self: *Gatherer, world: *WorldManager, comptime kind: Kind, ecs: anytype, comptime components: []const type) !void {
        inline for (components, 0..) |component_type, component_ind| {
            if (comptime std.mem.indexOfScalar(type, &Skipped, component_type) != null) continue;
            const name = comptime NameOf(component_type);
            const ids = try ecs.GetGroup(self.mScratch, .{ .Component = component_type });
            for (ids.items) |id| {
                if (@sizeOf(component_type) == 0) {
                    try self.Add(kind, component_ind, id, name, "", 1);
                    continue;
                }
                //what the UI made for itself is placed and shown after layout
                if (kind == .Entity and comptime IsPlacedOrShown(component_type)) {
                    if (UIManager.IsPart(world.GetEntity(id))) continue;
                }
                const component = ecs.GetComponent(component_type, id) orelse continue;
                inline for (@typeInfo(component_type).@"struct".field_names) |field| {
                    if (comptime IsSkippedField(component_type, field)) continue;
                    const is_layouts = kind == .Entity and IsLayouts(world.GetEntity(id), component_type, field);
                    if (!is_layouts) try self.Add(kind, component_ind, id, name, field, HashOf(&@field(component, field)));
                }
                if (component_type == ScriptComponent or component_type == DataComponent) try self.AddVariables(kind, component_ind, id, component);
            }
        }
        //what it is under, and where among the others there
        const ChildComponent = @TypeOf(ecs.*).ChildComponent;
        const children = try ecs.GetGroup(self.mScratch, .{ .Component = ChildComponent });
        for (children.items) |id| {
            const child = ecs.GetComponent(ChildComponent, id) orelse continue;
            try self.Add(kind, components.len, id, HIERARCHY, "parent", HashOf(&child.mParent));
            try self.Add(kind, components.len, id, HIERARCHY, "next sibling", HashOf(&child.mNext));
        }
    }

    /// The popups open, bottom of the stack first, the text input with the keyboard, and how far each list is scrolled. By
    /// the entities: an element's own id is nothing to the game
    fn AddUI(self: *Gatherer, world: *WorldManager) !void {
        const ui_manager = &world.mUIManager;
        for (ui_manager.mPopupSystem.OpenPopups(), 0..) |open, i| {
            try self.Add(.World, 4, @intCast(i), "UI", "open popups", HashOf(&open));
        }
        if (ui_manager.mFocusSystem.Focused()) |focused| {
            try self.Add(.World, 5, 0, "UI", "typed into", HashOf(&focused));
            try self.Add(.World, 5, 0, "UI", "caret", HashOf(&ui_manager.mFocusSystem.mCaret));
            try self.Add(.World, 5, 0, "UI", "text before", HashOf(&ui_manager.mFocusSystem.mOriginal));
        }
        try self.Add(.World, 9, 0, "UI", "number field dragged", HashOf(&ui_manager.mNumberFieldSystem));
        try self.Add(.World, 9, 0, "UI", "rect picker dragged", HashOf(&ui_manager.mRectPickerSystem));
        try self.Add(.World, 9, 0, "UI", "key waited for", HashOf(&ui_manager.mInputCaptureSystem));
        try self.Add(.World, 9, 0, "UI", "events waiting", HashOf(ui_manager.mEventManager.mEventsArray.getPtr(.UI)));
        var scrolled = try ui_manager.Elements(self.mScratch, ScrollStateComponent);
        while (scrolled.Next()) |owned| {
            try self.Add(.World, 6, owned.Owner.mID, "UI", "scrolled", HashOf(&owned.Element.GetComponent(ScrollStateComponent).?.mOffset));
        }
    }

    /// A script's or data file's variables, each by its name
    fn AddVariables(self: *Gatherer, kind: Kind, component_ind: usize, id: u32, component: anytype) !void {
        const instance = ScriptValues.InstanceOf(component) orelse return;
        const handle = if (@TypeOf(component.*) == ScriptComponent) component.mScriptAssetHandle else component.mFile;
        var out: std.Io.Writer.Allocating = .init(self.mScratch);
        var jw: std.json.Stringify = .{ .writer = &out.writer };
        try ScriptValues.Write(component, instance, &jw);
        const variables = try std.json.parseFromSliceLeaky(std.json.Value, self.mScratch, out.written(), .{});
        var iter = variables.object.iterator();
        while (iter.next()) |variable| {
            const text = try std.json.Stringify.valueAlloc(self.mScratch, variable.value_ptr.*, .{});
            try self.Add(kind, component_ind, id, std.fs.path.basename(handle.GetFileMetaData().mRelPath.items), variable.key_ptr.*, HashOf(&text));
        }
        for (instance.mInfo.Fields()) |field| {
            const name = std.fs.path.basename(handle.GetFileMetaData().mRelPath.items);
            const data = @as([*]const u8, @ptrCast(instance.mData)) + field.mOffset;
            switch (field.mKind) {
                inline .EntityFile, .SceneFile, .PlayerFile, .GameContextFile => |file_kind| {
                    const variable: *const file_kind.FileVarType() = @ptrCast(@alignCast(data));
                    try self.Add(kind, component_ind, id, name, try std.fmt.allocPrint(self.mScratch, "{s}'s loaded object", .{field.Name()}), HashOf(&variable.mObject));
                },
                else => if (field.IsHidden()) try self.Add(kind, component_ind, id, name, field.Name(), HashOfHidden(field, data)),
            }
        }
    }

    fn HashOfHidden(field: ScriptABI.FieldDesc, data: [*]const u8) u64 {
        switch (field.mKind) {
            .F32, .I32, .U32, .Bool, .Enum, .Bits, .EnumSet, .CollisionMask, .Vec2, .Vec3, .Vec4 => {
                const bytes: []const u8 = data[0..field.mSize];
                return HashOf(&bytes);
            },
            .CodeTimer => return HashOf(@as(*const CodeTimer, @ptrCast(@alignCast(data)))),
            //a link is its object
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |object_kind| {
                return HashOf(@as(*const object_kind.ObjectType(), @ptrCast(@alignCast(data))));
            },
            //no hidden variable is a file (ScriptExport)
            else => return 0,
        }
    }
};

/// Every hash of `world` as it is now, in `scratch_allocator`. The names are only good as long as the world's assets
pub fn Gather(scratch_allocator: std.mem.Allocator, world: *WorldManager) ![]const Entry {
    const zone = Tracy.ZoneInit("WorldHash::Gather", @src());
    defer zone.Deinit();
    @setEvalBranchQuota(100_000);
    var gatherer = Gatherer{ .mScratch = scratch_allocator };
    try gatherer.AddECS(world, .Entity, &world.mEManager.mECSManager, &EntityComponents.ComponentsList);
    try gatherer.AddECS(world, .Scene, &world.mSManager.mECSManager, &SceneComponents.ComponentsList);
    try gatherer.AddECS(world, .Player, &world.mPManager.mECSManager, &PlayerComponents.ComponentsList);
    try gatherer.AddECS(world, .GameContext, &world.mGCManager.mECSManager, &GameContextComponents.ComponentsList);
    try gatherer.AddECS(world, .CodeTimer, &world.mCodeTimers.mECSManager, &CodeTimerComponents.ComponentsList);

    const clocks = &world.mClocks;
    try gatherer.Add(.World, 0, 0, "clocks", "ticks", HashOf(&clocks.mTick));
    try gatherer.Add(.World, 0, 0, "clocks", "game steps", HashOf(&clocks.mGameStep));
    try gatherer.Add(.World, 0, 0, "clocks", "pause and speed", HashOf(&.{ clocks.mPaused, clocks.mScale, clocks.mStepLeftover }));
    try gatherer.Add(.World, 1, 0, "random numbers", "state", HashOf(&world.mRandom));
    inline for (@typeInfo(@FieldType(WorldManager, "mActionInput")).@"struct".field_names) |field| {
        try gatherer.Add(.World, 2, 0, "input", field, HashOf(&@field(world.mActionInput, field)));
    }
    try gatherer.Add(.World, 3, 0, "physics", "touching pairs", HashOf(&world.mPhysicsManager._CollisionManager._TouchingLast));
    try gatherer.AddUI(world);
    inline for (@typeInfo(@FieldType(WorldManager, "mPointerSystem")).@"struct".field_names) |field| {
        try gatherer.Add(.World, 7, 0, "pointer", field, HashOf(&@field(world.mPointerSystem, field)));
    }
    try gatherer.Add(.World, 8, 0, "game events", "waiting", HashOf(&world.mGameEventManager));
    zone.Value(gatherer.mEntries.items.len);
    return gatherer.mEntries.items;
}

/// One number for which objects `world` has, of every kind and its UI elements: another once anything is made or deleted
pub fn HashIDs(scratch_allocator: std.mem.Allocator, world: *WorldManager) !u64 {
    var hasher = std.hash.Wyhash.init(0);
    inline for (world.ECSs()) |ecs| {
        const slots: u64 = ecs.SlotCount();
        hasher.update(std.mem.asBytes(&slots));
        const ids = try ecs.GetAllEntities(scratch_allocator);
        hasher.update(std.mem.sliceAsBytes(ids.items));
    }
    return hasher.final();
}

pub fn NameHash(name: []const u8) u32 {
    return @max(std.hash.Fnv1a_32.hash(name), 1);
}

/// `value`'s hash, by what is in it: the same for two equal values wherever they are in memory
pub fn HashOf(value: anytype) u64 {
    var hasher = std.hash.Wyhash.init(0);
    Feed(&hasher, value);
    return hasher.final();
}

fn Feed(hasher: *std.hash.Wyhash, value: anytype) void {
    const T = @TypeOf(value.*);
    //an asset is its file: which id it got depends on what was loaded first
    if (T == AssetHandle) {
        if (value.mID == AssetHandle.NullObject) return hasher.update("no asset");
        const file = value.GetFileMetaData();
        hasher.update(file.mRelPath.items);
        return hasher.update(@tagName(file.mPathType));
    }
    //made by the UI, which isn't the game's
    if (T == UIElement) return;
    switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum" => hasher.update(std.mem.asBytes(value)),
        .optional => {
            hasher.update(&.{@intFromBool(value.* != null)});
            if (value.*) |*inner| Feed(hasher, inner);
        },
        .array => for (value) |*item| Feed(hasher, item),
        .vector => |info| {
            const items: [info.len]info.child = value.*;
            Feed(hasher, &items);
        },
        .@"union" => |info| {
            if (info.tag_type == null) return;
            hasher.update(@tagName(value.*));
            switch (value.*) {
                inline else => |*inner| Feed(hasher, inner),
            }
        },
        .@"struct" => |info| {
            //a handle: its object, whichever world it is in
            if (@hasField(T, "mID") and (@hasField(T, "mManager") or @hasField(T, "mWorld"))) return Feed(hasher, &value.mID);
            //a list: what is in it, not where it is or how much room it has
            if (@hasField(T, "items") and @hasField(T, "capacity")) return Feed(hasher, &value.items);
            if (info.layout == .@"packed") return hasher.update(std.mem.asBytes(value)[0 .. (@bitSizeOf(T) + 7) / 8]);
            inline for (info.field_names) |field| {
                if (comptime IsSkippedField(T, field)) continue;
                Feed(hasher, &@field(value, field));
            }
        },
        .pointer => |info| if (info.size == .slice) {
            hasher.update(std.mem.asBytes(&value.len));
            for (value.*) |*item| Feed(hasher, item);
        },
        else => {},
    }
}
