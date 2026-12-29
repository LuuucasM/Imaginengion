//! One thing an object can be told to do: a port, which anything can push into. A player's key bindings, an AI script,
//! a UI button, later replays and tests, all the same way (Push), and whoever reads it never knows which. More than one
//! action on an object = child entities, one each. On any of the four kinds of object.
//!
//! Which action it is comes from a game enum in a project .zig file, kept by name (EnumValue):
//!     //BirdActions.zig
//!     pub const BirdActions = enum { Jump, Dive };
//! A player's binding that says BirdActions.Jump pushes into every Jump port that player reaches, so a bird and a frog
//! both with a BirdActions.Jump port share one binding. It holds no keys (those are the player's) and no script (a
//! script reaches it through a link to its object).
//!
//! It says when it counts as having fired (FiresOn): when it was pressed, when it was released, or every tick
//! it is held. Whatever that is set to, anything can still read whether it is held and for how long.
//!
//! Only which action it is and when it fires are saved. Whether it is held, and since when, is only while running.
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Player = @import("../../ECSObjects/Player.zig");
const EnumValue = @import("EnumValue.zig");

const ActionComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "ActionComponent";

/// Which action a port is, or a binding drives, as one number: the enum value's names hashed (EnumValue.Hash), never
/// its text. `none` for a port with no action picked yet
pub const ActionId = enum(u64) {
    none = 0,
    _,

    /// The id of an action known when the code is built: `ActionId.Of(BirdActions.Jump)`
    pub fn Of(comptime value: anytype) ActionId {
        return @enumFromInt(comptime EnumValue.HashOf(value));
    }

    /// The id of the value `value_name` of the enum `enum_name`, as read from a file
    pub fn FromNames(enum_name: []const u8, value_name: []const u8) ActionId {
        return @enumFromInt(EnumValue.HashOfNames(enum_name, value_name));
    }
};

/// When it counts as having fired
pub const FiresOn = enum {
    /// when it went down
    Pressed,
    /// when it came up
    Released,
    /// every tick it is down, and once for a tap that went down and up inside one
    WhileHeld,
};

/// Which action it is
mAction: EnumValue = .{},
mFiresOn: FiresOn = .Pressed,

//while running, never saved
/// Whether it is held now
mOn: bool = false,
/// Whether it went down since the scripts last ran (OnGameTick, for a game's): a press between two game steps waits for the
/// next, and is over once that has run
mStarted: bool = false,
/// Whether it came up since then
mEnded: bool = false,
/// Whether it went down in this tick: its links have run for it already (ActionInput.RunHeldLinks)
mDownThisTick: bool = false,
/// When it last went down, on its world's Unscaled clock (WorldClocks, ns), so input keeps time while the game is paused
mStartTime: i64 = 0,
/// The player whose input pushed it last, none when it was something else (an AI, a UI button)
mDriver: Player = .uninit,

pub fn Deinit(self: *ActionComponent, _: *EngineContext, _: std.mem.Allocator) void {
    self.mAction.Deinit();
}

/// A copy starts let go of: what is held is the original's
pub fn Clone(self: *const ActionComponent, _: *EngineContext, _: std.mem.Allocator) !ActionComponent {
    return .{ .mAction = self.mAction.Clone(), .mFiresOn = self.mFiresOn };
}

/// A copy to go on as this port, held or not: a hook's own while it changes it (Transaction), or what it was (Timeline)
pub fn CloneExact(self: *const ActionComponent, _: *EngineContext, _: std.mem.Allocator) !ActionComponent {
    var copy = self.*;
    copy.mAction = self.mAction.Clone();
    return copy;
}

/// Which action it is, `none` while none is picked
pub fn Id(self: *const ActionComponent) ActionId {
    return @enumFromInt(self.mAction.Hash());
}

/// Whether it is the action `value`: `port.Is(BirdActions.Jump)`
pub fn Is(self: *const ActionComponent, comptime value: anytype) bool {
    return self.Id() == ActionId.Of(value);
}

/// Pushes it down (`on`) or lets it up, at `now` on its world's Unscaled clock, by `driver` (a player, or .uninit for
/// anything else). Pushing it the way it already is changes nothing but who drove it
pub fn Push(self: *ActionComponent, on: bool, now: i64, driver: Player) void {
    self.mDriver = driver;
    if (on == self.mOn) return;
    self.mOn = on;
    if (on) {
        self.mStarted = true;
        self.mDownThisTick = true;
        self.mStartTime = now;
    } else {
        self.mEnded = true;
    }
}

/// Forgets that it went down or came up, once the scripts have had their chance to read it. Held stays held
pub fn Forget(self: *ActionComponent) void {
    self.mStarted = false;
    self.mEnded = false;
}

/// Whether it fired this pass, by when it fires (mFiresOn)
pub fn Fired(self: *const ActionComponent) bool {
    return switch (self.mFiresOn) {
        .Pressed => self.mStarted,
        .Released => self.mEnded,
        .WhileHeld => self.mOn or self.mStarted,
    };
}

/// Whether it is held now
pub fn IsHeld(self: *const ActionComponent) bool {
    return self.mOn;
}

/// How long it has been held at `now` on its world's Unscaled clock, in ns. 0 while it isn't held
pub fn HeldFor(self: *const ActionComponent, now: i64) i64 {
    return if (self.mOn) now - self.mStartTime else 0;
}

pub fn UIRender(self: *ActionComponent, ui: *Inspector.Builder) !void {
    try self.mAction.UIRender(ui, "Actions", OnActionFileChanged);
    try ui.Enum(FiresOn, &self.mFiresOn, "Fires On", .{});
}

fn OnActionFileChanged(component: *anyopaque) void {
    const self: *ActionComponent = @ptrCast(@alignCast(component));
    self.mAction.FileChanged();
}

const Saved = struct {
    EnumFile: AssetHandle = .uninit,
    Enum: []const u8 = "",
    Value: []const u8 = "",
    FiresOn: FiresOn = .Pressed,
};

pub fn jsonStringify(self: *const ActionComponent, jw: anytype) !void {
    try jw.write(Saved{
        .EnumFile = self.mAction.mFile,
        .Enum = self.mAction.GetEnumName(),
        .Value = self.mAction.GetName(),
        .FiresOn = self.mFiresOn,
    });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!ActionComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    return .{ .mAction = .FromNames(saved.EnumFile, saved.Enum, saved.Value), .mFiresOn = saved.FiresOn };
}
