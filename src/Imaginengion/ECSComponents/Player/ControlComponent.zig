//! One of a player's controls: when its input is pressed, its action is pressed in the ports the player reaches (see
//! ActionComponent). The player's end of an action, the way the port is the object's.
//!     W -> PongActions.Up
//! One input to one action, like a port holds one action: more ways to press an action, or more actions, are more
//! controls, each on its own child of the player (and those can sit under plain empty children, "Keyboard & Mouse",
//! just to keep them tidy). A control belongs to the player that is its main object (Player.GetMainObject): the root
//! of its hierarchy, unless a child is marked as a main object of its own.
//!
//! The action is kept by name like a port's (EnumValue), so a control and a port agree on it with no list in between.
//! The input is a key or mouse button and what has to be held with it (ControlInput). Everything here is saved.
const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const EnumValue = @import("../Shared/EnumValue.zig");
const ActionComponent = @import("../Shared/ActionComponent.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");

const ControlComponent = @This();

pub const Editable: bool = true;
pub const Name: []const u8 = "ControlComponent";

/// Which action it presses
mAction: EnumValue = .{},
/// What presses it
mInput: ControlInput = .{},

pub fn Deinit(self: *ControlComponent, _: *EngineContext, _: std.mem.Allocator) void {
    self.mAction.Deinit();
}

pub fn Clone(self: *const ControlComponent, _: *EngineContext, _: std.mem.Allocator) !ControlComponent {
    return .{ .mAction = self.mAction.Clone(), .mInput = self.mInput };
}

/// Which action it presses, `none` while none is picked
pub fn Id(self: *const ControlComponent) ActionComponent.ActionId {
    return @enumFromInt(self.mAction.Hash());
}

/// Whether it presses the action `value`: `control.Is(PongActions.Up)`
pub fn Is(self: *const ControlComponent, comptime value: anytype) bool {
    return self.Id() == ActionComponent.ActionId.Of(value);
}

pub fn UIRender(self: *ControlComponent, ui: *Inspector.Builder) !void {
    try self.mAction.UIRender(ui, "Actions", OnActionFileChanged);
    //rebuilds, so the warning about another control with the same input is worked out again
    try ui.Input(&self.mInput, "Input", .{ .Rebuilds = true });
}

fn OnActionFileChanged(component: *anyopaque) void {
    const self: *ControlComponent = @ptrCast(@alignCast(component));
    self.mAction.FileChanged();
}

const Saved = struct {
    EnumFile: AssetHandle = .uninit,
    Enum: []const u8 = "",
    Value: []const u8 = "",
    Input: ControlInput = .{},
};

pub fn jsonStringify(self: *const ControlComponent, jw: anytype) !void {
    try jw.write(Saved{
        .EnumFile = self.mAction.mFile,
        .Enum = self.mAction.GetEnumName(),
        .Value = self.mAction.GetName(),
        .Input = self.mInput,
    });
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!ControlComponent {
    const saved = try std.json.innerParse(Saved, scratch_allocator, reader, options);
    return .{ .mAction = .FromNames(saved.EnumFile, saved.Enum, saved.Value), .mInput = saved.Input };
}
