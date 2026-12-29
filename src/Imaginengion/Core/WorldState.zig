//! What is part of a world's game but in none of its ECSs: its clocks and random numbers, what the player holds down, which
//! bodies touch, the events still waiting for the next tick, what is open, typed into, dragged and hovered. For a Timeline
//! (Core/Timeline.zig), which copies all of it as an entry begins and keeps, of each part that is another by its end, how it
//! was. Going over the entry swaps those with the world's.
//!
//! Not in here is what is only this machine's (the real time that hasn't made up a tick yet) and what is worked out from the
//! rest each pass (the tree, what is drawn on its way between two steps).
const std = @import("std");
const WorldManager = @import("WorldManager.zig");
const WorldClocks = @import("WorldClocks.zig");
const WorldRandom = @import("WorldRandom.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const CollisionManager = @import("../Physics/CollisionManager.zig");
const GameEventManager = @import("../Scripts/GameEvents.zig").GameEventManager;
const UIEventData = @import("../Events/UIEventData.zig");
const PopupSystem = @import("../UI/PopupSystem.zig");
const FocusSystem = @import("../UI/FocusSystem.zig");
const NumberFieldSystem = @import("../UI/NumberFieldSystem.zig");
const RectPickerSystem = @import("../UI/RectPickerSystem.zig");
const InputCaptureSystem = @import("../UI/InputCaptureSystem.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const Same = @import("../ECS/ECSTimeline.zig").Same;

const WorldState = @This();

const Part = enum { Clocks, Random, Input, Touching, GameEvents, UIEvents, Popups, Focus, NumberFields, RectPickers, InputCapture, Pointer };

/// What a part is. Named here rather than looked up in WorldManager, which holds these through its Timeline
fn TypeOf(comptime part: Part) type {
    return switch (part) {
        .Clocks => WorldClocks,
        .Random => WorldRandom,
        .Input => ActionInput,
        .Touching => @FieldType(CollisionManager, "_TouchingLast"),
        .GameEvents => GameEventManager,
        .UIEvents => std.ArrayList(UIEventData.EventT),
        .Popups => PopupSystem,
        .Focus => FocusSystem,
        .NumberFields => NumberFieldSystem,
        .RectPickers => RectPickerSystem,
        .InputCapture => InputCaptureSystem,
        .Pointer => PointerSystem,
    };
}

/// A part of `world`, where it is
fn PartOf(world: *WorldManager, comptime part: Part) *TypeOf(part) {
    return switch (part) {
        .Clocks => &world.mClocks,
        .Random => &world.mRandom,
        .Input => &world.mActionInput,
        .Touching => &world.mPhysicsManager._CollisionManager._TouchingLast,
        .GameEvents => &world.mGameEventManager,
        .UIEvents => world.mUIManager.mEventManager.mEventsArray.getPtr(.UI),
        .Popups => &world.mUIManager.mPopupSystem,
        .Focus => &world.mUIManager.mFocusSystem,
        .NumberFields => &world.mUIManager.mNumberFieldSystem,
        .RectPickers => &world.mUIManager.mRectPickerSystem,
        .InputCapture => &world.mUIManager.mInputCaptureSystem,
        .Pointer => &world.mPointerSystem,
    };
}

/// What a part's lists are taken from, and freed with
fn KeepOf(world: *WorldManager, comptime part: Part) std.mem.Allocator {
    return switch (part) {
        .UIEvents, .Popups, .Focus, .NumberFields, .RectPickers, .InputCapture => world.mUIManager.Keep(),
        else => world.Keep(),
    };
}

const PARTS = std.enums.values(Part);

/// All of it, as it was at some point
pub const Copy = blk: {
    var types: [PARTS.len]type = undefined;
    for (PARTS, 0..) |part, i| types[i] = TypeOf(part);
    break :blk @Tuple(&types);
};

/// The parts an entry changed, as they are on its other side. Null for one it didn't
pub const Changed = blk: {
    var types: [PARTS.len]type = undefined;
    for (PARTS, 0..) |part, i| types[i] = ?*TypeOf(part);
    break :blk @Tuple(&types);
};

pub fn Take(world: *WorldManager) !Copy {
    var copy: Copy = undefined;
    var taken: usize = 0;
    errdefer inline for (PARTS, 0..) |part, i| {
        if (i < taken) FreeDeep(TypeOf(part), KeepOf(world, part), &copy[i]);
    };
    inline for (PARTS, 0..) |part, i| {
        copy[i] = try CopyPart(part, KeepOf(world, part), PartOf(world, part));
        taken = i + 1;
    }
    return copy;
}

/// Of `before`, what isn't as it is in `world` now, in `keep_allocator`. The rest of it is freed
pub fn KeepChanged(before: *Copy, world: *WorldManager, keep_allocator: std.mem.Allocator) !Changed {
    var changed: Changed = undefined;
    inline for (PARTS, 0..) |part, i| {
        changed[i] = null;
        //these always are
        const is_changed = part == .Clocks or part == .Random or !Same(@as(*const TypeOf(part), PartOf(world, part)), &before[i]);
        if (is_changed) {
            changed[i] = try keep_allocator.create(TypeOf(part));
            changed[i].?.* = before[i];
        } else FreeDeep(TypeOf(part), KeepOf(world, part), &before[i]);
    }
    return changed;
}

/// Swaps what an entry changed with what `world` has now
pub fn Swap(changed: *Changed, world: *WorldManager) void {
    inline for (PARTS, 0..) |part, i| {
        if (changed[i]) |other| {
            const live = PartOf(world, part);
            std.mem.swap(TypeOf(part), live, other);
            switch (part) {
                //real time goes on whichever way the world goes
                .Clocks => std.mem.swap(i64, &live.mTickLeftover, &other.mTickLeftover),
                //only counted within a tick (CopyPart)
                .Random => {
                    std.mem.swap(@TypeOf(live.mRuns), &live.mRuns, &other.mRuns);
                    live.mRuns.clearRetainingCapacity();
                },
                else => {},
            }
        }
    }
}

pub fn Free(changed: *Changed, world: *WorldManager, keep_allocator: std.mem.Allocator) void {
    inline for (PARTS, 0..) |part, i| {
        if (changed[i]) |part_copy| {
            FreeDeep(TypeOf(part), KeepOf(world, part), part_copy);
            keep_allocator.destroy(part_copy);
        }
    }
}

/// Frees a copy that isn't kept
pub fn FreeCopy(copy: *Copy, world: *WorldManager) void {
    inline for (PARTS, 0..) |part, i| FreeDeep(TypeOf(part), KeepOf(world, part), &copy[i]);
}

fn CopyPart(comptime part: Part, keep_allocator: std.mem.Allocator, source: *const TypeOf(part)) !TypeOf(part) {
    if (part == .Random) {
        //how often each function ran is counted from the start of a tick, and what is in between ticks starts none
        var copy = source.*;
        copy.mRuns = .empty;
        return copy;
    }
    return try CopyDeep(TypeOf(part), keep_allocator, source);
}

//----------------copying what holds lists----------------

fn IsList(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasField(T, "items") and @hasField(T, "capacity");
}

fn HoldsList(comptime T: type) bool {
    if (IsList(T)) return true;
    return switch (@typeInfo(T)) {
        .@"struct" => |info| for (info.field_types) |field_type| {
            if (HoldsList(field_type)) break true;
        } else false,
        .@"union" => |info| for (info.field_types) |field_type| {
            if (HoldsList(field_type)) break true;
        } else false,
        .array => |info| HoldsList(info.child),
        .optional => |info| HoldsList(info.child),
        else => false,
    };
}

/// A copy of `source` whose lists are its own. What a pointer points at is shared
fn CopyDeep(comptime T: type, keep_allocator: std.mem.Allocator, source: *const T) !T {
    if (comptime !HoldsList(T)) return source.*;
    if (comptime IsList(T)) {
        var copy = try T.initCapacity(keep_allocator, source.items.len);
        errdefer FreeDeep(T, keep_allocator, &copy);
        const Item = @typeInfo(@TypeOf(source.items)).pointer.child;
        for (source.items) |*item| copy.appendAssumeCapacity(try CopyDeep(Item, keep_allocator, item));
        return copy;
    }
    var copy = source.*;
    switch (@typeInfo(T)) {
        //out of memory part way through panics where this is called (Timeline), so nothing is freed again here
        .@"struct" => |info| inline for (info.field_names, info.field_types) |name, field_type| {
            if (comptime HoldsList(field_type)) @field(copy, name) = try CopyDeep(field_type, keep_allocator, &@field(source, name));
        },
        .array => |info| for (&copy, source) |*item, *source_item| {
            item.* = try CopyDeep(info.child, keep_allocator, source_item);
        },
        .optional => |info| if (source.*) |*inner| {
            copy = try CopyDeep(info.child, keep_allocator, inner);
        },
        else => @compileError("WorldState can't copy a " ++ @typeName(T) ++ ", which holds a list"),
    }
    return copy;
}

fn FreeDeep(comptime T: type, keep_allocator: std.mem.Allocator, value: *T) void {
    if (comptime !HoldsList(T)) return;
    if (comptime IsList(T)) {
        for (value.items) |*item| FreeDeep(@TypeOf(item.*), keep_allocator, item);
        value.deinit(keep_allocator);
        return;
    }
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names, info.field_types) |name, field_type| {
            if (comptime HoldsList(field_type)) FreeDeep(field_type, keep_allocator, &@field(value, name));
        },
        .array => |info| for (value) |*item| FreeDeep(info.child, keep_allocator, item),
        .optional => |info| if (value.*) |*inner| FreeDeep(info.child, keep_allocator, inner),
        else => comptime unreachable,
    }
}
