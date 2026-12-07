//! On a "press a key" box's UI element (Widgets.InputBox): a left press on it starts waiting for an input, and the
//! input caught (UI/InputCaptureSystem.zig) is put in mCaptured, then the box and everything it is inside get a
//! ValueChanged, so whoever built it reads mCaptured (the inspector's binding writes it into its field)
const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");

const InputCaptureComponent = @This();

pub const Editable: bool = false;
pub const Name: []const u8 = "InputCaptureComponent";

/// The last input caught, none until one has been
mCaptured: ControlInput = .{},

pub fn Deinit(_: *InputCaptureComponent, _: *EngineContext, _: std.mem.Allocator) void {}
