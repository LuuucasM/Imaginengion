//! The functions of a script a timer started from code (owner.After, owner.Every) can run: any with a hook's shape,
//!     pub fn Explode(self: *Bomb, engine_context: *EngineContext, owner: Entity) !ScriptResult
//! The function is named in the code that starts the timer and checked when the script is built (Check). The timer
//! remembers its name's hash rather than the function itself, and finds it in its script's table (ScriptInfo
//! .CodeTimerFns, made by ScriptExport) when it ends, so one started before its script was built again runs the new
//! build's function of that name, like a variable carried over by name. A build with no such function any more drops it
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const ScriptResult = @import("ScriptABI.zig").ScriptResult;

/// What the function to run is named by: `.Explode`
pub const FnName = @TypeOf(.enum_literal);

/// The hash a function is found by
pub fn NameHash(comptime name: []const u8) u64 {
    @setEvalBranchQuota(10_000);
    return comptime std.hash.Wyhash.hash(0, name);
}

/// Whether the declaration `name` of `Script` is a function a code timer can run on a script on an `Owner`
pub fn Fits(comptime Script: type, comptime Owner: type, comptime name: []const u8) bool {
    if (!@hasDecl(Script, name)) return false;
    const fn_info = switch (@typeInfo(@TypeOf(@field(Script, name)))) {
        .@"fn" => |fn_info| fn_info,
        else => return false,
    };
    if (fn_info.param_types.len != 3) return false;
    const expected = [_]type{ *Script, *EngineContext, Owner };
    for (fn_info.param_types, expected) |param, want| {
        if (param != want) return false;
    }
    const return_type = fn_info.return_type orelse return false;
    const result = switch (@typeInfo(return_type)) {
        .error_union => |error_union| error_union.payload,
        else => return_type,
    };
    return result == ScriptResult;
}

/// A compile error unless `name` is a function a code timer started by `Script` on an `Owner` can run
pub fn Check(comptime Script: type, comptime Owner: type, comptime name: []const u8) void {
    if (Fits(Script, Owner, name)) return;
    @compileError(@typeName(Script) ++ ": a timer started from code runs " ++ name ++ " when it ends, so the script needs pub fn " ++ name ++
        "(self: *" ++ @typeName(Script) ++ ", engine_context: *EngineContext, owner: " ++ @typeName(Owner) ++ ") ScriptResult (or !ScriptResult)");
}

/// The names of `Script`'s functions a code timer can run, in the order it declares them
pub fn NamesOf(comptime Script: type, comptime Owner: type) []const []const u8 {
    @setEvalBranchQuota(100_000);
    comptime var names: []const []const u8 = &.{};
    for (@typeInfo(Script).@"struct".decl_names) |name| {
        if (Fits(Script, Owner, name)) names = names ++ [_][]const u8{name};
    }
    return names;
}
