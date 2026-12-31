//! The half of a script's DLL nobody writes. `zig build script` builds a script around a small generated root that
//! exports `&Exports(Script, name).info` (see build_script.zig), and everything the engine needs comes from looking at
//! the script's struct at compile time:
//! - its variables, as a table of names, kinds and offsets (FieldDesc) the engine edits, saves and copies them with.
//!   One whose name starts with _ is hidden: in the table, so it is copied like the rest, but not shown or saved
//! - its hooks: any of ScriptABI.Hook it has a function for, each wrapped in a C-callable function that finds the
//!   variables for the instance it is run on
//! - its game event handlers: any function whose last parameter is a game event (see GameEvents), whatever it is
//!   called, each wrapped the same way and listed by the event's id
//! - its timer and action links (TimerLink, ActionLink): each variable's function, named in its type, wrapped the same
//!   way
//! - where the instances are kept: one sparse set per DLL, by the instance id the engine hands it, each instance in an
//!   allocation of its own so it stays put
//! - the project files it imports, which build_script.zig found and hands in, for the engine to watch
//! A script that doesn't fit (a variable with no default, a hook with the wrong parameters) is a compile error saying
//! what to change.
//!
const std = @import("std");
const ScriptABI = @import("ScriptABI.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const SparseSet = @import("../Core/SparseSet.zig").SparseSet;
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const GameEvents = @import("GameEvents.zig");
const TimerLink = @import("TimerLink.zig");
const ActionLink = @import("ActionLink.zig");
const CodeTimerFns = @import("CodeTimerFns.zig");
const Tracy = @import("../Core/Tracy.zig");

const Hook = ScriptABI.Hook;
const OwnerKind = ScriptABI.OwnerKind;
const FieldKind = ScriptABI.FieldKind;
const FieldDesc = ScriptABI.FieldDesc;
const ScriptInfo = ScriptABI.ScriptInfo;
const ScriptResult = ScriptABI.ScriptResult;

/// Everything the DLL of `Script` (a script file's struct) exports. `script_name` is only for messages. `dependencies`
/// are the absolute paths of the project files it imports
pub fn Exports(comptime Script: type, comptime script_name: []const u8, comptime dependencies: []const [*:0]const u8) type {
    const owner_kind = comptime OwnerOf(Script, script_name);
    const Owner = owner_kind.Type();
    const fields = comptime FieldsOf(Script, script_name);
    const handler_names = comptime HandlerNames(Script, script_name);
    const timer_links = comptime LinksOf(Script, .Timer);
    const action_links = comptime LinksOf(Script, .Action);
    const code_timer_fn_names = comptime CodeTimerFns.NamesOf(Script, Owner);

    return struct {
        const instances = Instances(Script, .Script);
        const defaults: Script = .{};

        pub const info: ScriptInfo = .{
            .mOwner = owner_kind,
            .mHooks = Hooks(),
            .mFields = &fields,
            .mFieldCount = fields.len,
            .mDataSize = @sizeOf(Script),
            .mDefaults = @ptrCast(&defaults),
            .mNewInstance = &instances.NewInstance,
            .mFreeInstance = &instances.FreeInstance,
            .mGetInstance = &instances.GetInstance,
            .mDeinit = &instances.Deinit,
            .mHandlers = &handlers,
            .mHandlerCount = handlers.len,
            .mTimerLinks = &timer_link_table,
            .mTimerLinkCount = timer_link_table.len,
            .mActionLinks = &action_link_table,
            .mActionLinkCount = action_link_table.len,
            .mCodeTimerFns = &code_timer_fn_table,
            .mCodeTimerFnCount = code_timer_fn_table.len,
            .mDependencies = dependencies.ptr,
            .mDependencyCount = dependencies.len,
        };

        const handlers = Handlers();
        const timer_link_table = TimerLinkTable();
        const action_link_table = ActionLinkTable();
        const code_timer_fn_table = CodeTimerFnTable();

        fn TimerLinkTable() [timer_links.len]ScriptABI.LinkDesc {
            var table: [timer_links.len]ScriptABI.LinkDesc = undefined;
            for (timer_links, 0..) |link, i| table[i] = .{ .mField = link.mField, .mFn = @ptrCast(TimerWrapper(link.mHandler)) };
            return table;
        }

        fn CodeTimerFnTable() [code_timer_fn_names.len]ScriptABI.CodeTimerFn {
            var table: [code_timer_fn_names.len]ScriptABI.CodeTimerFn = undefined;
            for (code_timer_fn_names, 0..) |name, i| table[i] = .{ .mNameHash = CodeTimerFns.NameHash(name), .mFn = @ptrCast(TimerWrapper(name)) };
            return table;
        }

        fn ActionLinkTable() [action_links.len]ScriptABI.LinkDesc {
            var table: [action_links.len]ScriptABI.LinkDesc = undefined;
            for (action_links, 0..) |link, i| table[i] = .{ .mField = link.mField, .mFn = @ptrCast(ActionWrapper(link.mHandler)) };
            return table;
        }

        /// The C-callable function for the action link function `name`
        fn ActionWrapper(comptime name: []const u8) ScriptABI.ActionFn(Owner) {
            return &struct {
                fn Run(ec: *EngineContext, owner: *const Owner, data: *anyopaque, player: *const Player) callconv(.c) ScriptResult {
                    const self: *Script = @ptrCast(@alignCast(data));
                    return RunHook(name, ec, owner.*, self, .{player.*});
                }
            }.Run;
        }

        /// The C-callable function for the timer link function `name`, or a code timer's
        fn TimerWrapper(comptime name: []const u8) ScriptABI.TimerFn(Owner) {
            return &struct {
                fn Run(ec: *EngineContext, owner: *const Owner, data: *anyopaque) callconv(.c) ScriptResult {
                    const self: *Script = @ptrCast(@alignCast(data));
                    return RunHook(name, ec, owner.*, self, .{});
                }
            }.Run;
        }

        fn Handlers() [handler_names.len]ScriptABI.EventHandler {
            @setEvalBranchQuota(100_000);
            var table: [handler_names.len]ScriptABI.EventHandler = undefined;
            for (handler_names, 0..) |name, i| {
                const Event = EventOf(Script, name).?;
                table[i] = .{
                    .mId = GameEvents.IdOf(Event),
                    .mName = GameEvents.NameOf(Event).ptr,
                    .mFn = @ptrCast(HandlerWrapper(name, Event)),
                };
            }
            return table;
        }

        /// The C-callable function for the handler `name` of `Event`: the event's bytes back into an Event
        fn HandlerWrapper(comptime name: []const u8, comptime Event: type) ScriptABI.HandlerFn(Owner) {
            return &struct {
                fn Run(ec: *EngineContext, owner: *const Owner, data: *anyopaque, event: *const anyopaque) callconv(.c) ScriptResult {
                    const self: *Script = @ptrCast(@alignCast(data));
                    return RunHook(name, ec, owner.*, self, .{@as(*const Event, @ptrCast(@alignCast(event)))});
                }
            }.Run;
        }

        fn Hooks() [ScriptABI.HOOK_COUNT]?*const anyopaque {
            @setEvalBranchQuota(100_000);
            var hooks: [ScriptABI.HOOK_COUNT]?*const anyopaque = @splat(null);
            for (std.enums.values(Hook)) |hook| {
                if (@hasDecl(Script, @tagName(hook))) hooks[@intFromEnum(hook)] = @ptrCast(Wrapper(hook));
            }
            return hooks;
        }

        /// The C-callable function for `hook`, with the parameters ScriptABI.HookFn gives it
        fn Wrapper(comptime hook: Hook) ScriptABI.HookFn(Owner, hook) {
            const P = AbiParams(hook);
            return switch (P.len) {
                0 => &struct {
                    fn Run(ec: *EngineContext, owner: *const Owner, data: *anyopaque) callconv(.c) ScriptResult {
                        return Call(hook, ec, owner, data, .{});
                    }
                }.Run,
                1 => &struct {
                    fn Run(ec: *EngineContext, owner: *const Owner, data: *anyopaque, a: P[0]) callconv(.c) ScriptResult {
                        return Call(hook, ec, owner, data, .{FromAbi(a)});
                    }
                }.Run,
                2 => &struct {
                    fn Run(ec: *EngineContext, owner: *const Owner, data: *anyopaque, a: P[0], b: P[1]) callconv(.c) ScriptResult {
                        return Call(hook, ec, owner, data, .{ FromAbi(a), FromAbi(b) });
                    }
                }.Run,
                else => @compileError("no wrapper for a hook with this many parameters"),
            };
        }

        fn AbiParams(comptime hook: Hook) []const type {
            const fn_info = @typeInfo(@typeInfo(ScriptABI.HookFn(Owner, hook)).pointer.child).@"fn";
            var types: [fn_info.param_types.len - 3]type = undefined;
            for (fn_info.param_types[3..], 0..) |param, i| types[i] = param.?;
            const final = types;
            return &final;
        }

        fn Call(comptime hook: Hook, engine_context: *EngineContext, owner: *const Owner, data: *anyopaque, args: anytype) ScriptResult {
            const self: *Script = @ptrCast(@alignCast(data));
            return RunHook(@tagName(hook), engine_context, owner.*, self, args);
        }

        /// Runs the hook or handler `name`, which goes on inside the run of the script loop that got here
        /// (ScriptsProcessor). What it hands back is the result, an error logged with the script's name and handed back as
        /// .Error
        fn RunHook(comptime name: []const u8, engine_context: *EngineContext, owner: Owner, self: *Script, args: anytype) ScriptResult {
            const zone = Tracy.ZoneInit(std.fmt.comptimePrint("{s}.{s}", .{ script_name, name }), @src());
            defer zone.Deinit();
            return Finish(script_name, name, @call(.auto, @field(Script, name), .{ self, engine_context, owner } ++ args));
        }
    };
}

/// Where a script's or a data file's variables are kept in its DLL: one instance per script child or DataComponent, by
/// the instance id the engine hands out. `kind` keeps a script's apart from a data file's of the same struct, which only
/// a test builds both of into one exe
fn Instances(comptime T: type, comptime kind: enum { Script, Data }) type {
    _ = kind;
    return struct {
        /// the instances, by the ids the engine hands out (u20 for the index, as the ECS does). Each is allocated on its
        /// own so it never moves: a hook can make another instance (spawn a copy of its object) while its self is in use
        var gInstances: SparseSet(u32, u20, *T, false) = .empty;

        //the instance is its script child's (or DataComponent's object's), so its world's; the list of them is the
        //asset's, so the engine's
        pub fn NewInstance(engine_context: *EngineContext, keep_allocator: *const std.mem.Allocator, id: u32, copy_from: ?*const anyopaque) callconv(.c) bool {
            const instance = keep_allocator.create(T) catch return false;
            instance.* = if (copy_from) |from| @as(*const T, @ptrCast(@alignCast(from))).* else .{};
            _ = gInstances.AddValue(engine_context.Keep(), id, instance) catch {
                keep_allocator.destroy(instance);
                return false;
            };
            return true;
        }

        pub fn FreeInstance(_: *EngineContext, keep_allocator: *const std.mem.Allocator, id: u32) callconv(.c) void {
            if (!gInstances.HasSparse(id)) return;
            keep_allocator.destroy(gInstances.GetValueBySparse(id).*);
            gInstances.Remove(id);
        }

        pub fn GetInstance(id: u32) callconv(.c) ?*anyopaque {
            if (!gInstances.HasSparse(id)) return null;
            return @ptrCast(gInstances.GetValueBySparse(id).*);
        }

        //every instance has been freed through FreeInstance by now (ScriptAsset.Reload, ScriptComponent.Deinit), each in
        //the Keep it was made in, which only the engine knows
        pub fn Deinit(engine_context: *EngineContext) callconv(.c) void {
            //one still here was never given back, and is left for the leak check to report
            if (gInstances.mValues.items.len > 0) std.log.err("{d} instance(s) of a script's variables were never freed", .{gInstances.mValues.items.len});
            gInstances.Deinit(engine_context.Keep());
            gInstances = .empty;
        }
    };
}

/// The struct a data file holds: the one named after the file (`pub const ItemLooks = struct {...}` in ItemLooks.zig), or
/// the whole file when it has none, the way a script is. `data_name` is the file's name without .zig
pub fn DataOf(comptime File: type, comptime data_name: []const u8) type {
    if (@hasDecl(File, data_name) and @TypeOf(@field(File, data_name)) == type and @typeInfo(@field(File, data_name)) == .@"struct") {
        return @field(File, data_name);
    }
    return File;
}

/// Everything the DLL of a data file exports (`zig build script -Dscript_kind=data`): a ScriptInfo with its struct's
/// fields (DataOf) and nothing that runs, since a data file is only values a DataComponent holds. Its functions are
/// helpers for whoever reads it, and none is a hook, a game event handler or a timer or action link's: those are a compile
/// error, as is a variable that only a running script can use. mOwner means nothing for it. `data_name` is the file's
/// name without .zig. `dependencies` are the absolute paths of the project files it imports
pub fn DataExports(comptime File: type, comptime data_name: []const u8, comptime dependencies: []const [*:0]const u8) type {
    const Data = DataOf(File, data_name);
    comptime CheckData(Data, data_name);
    const fields = comptime FieldsOf(Data, data_name);

    return struct {
        const instances = Instances(Data, .Data);
        const defaults: Data = .{};
        const no_handlers = [0]ScriptABI.EventHandler{};
        const no_links = [0]ScriptABI.LinkDesc{};
        const no_code_timer_fns = [0]ScriptABI.CodeTimerFn{};

        pub const info: ScriptInfo = .{
            .mOwner = .Entity,
            .mHooks = @splat(null),
            .mFields = &fields,
            .mFieldCount = fields.len,
            .mDataSize = @sizeOf(Data),
            .mDefaults = @ptrCast(&defaults),
            .mNewInstance = &instances.NewInstance,
            .mFreeInstance = &instances.FreeInstance,
            .mGetInstance = &instances.GetInstance,
            .mDeinit = &instances.Deinit,
            .mHandlers = &no_handlers,
            .mHandlerCount = 0,
            .mTimerLinks = &no_links,
            .mTimerLinkCount = 0,
            .mActionLinks = &no_links,
            .mActionLinkCount = 0,
            .mCodeTimerFns = &no_code_timer_fns,
            .mCodeTimerFnCount = 0,
            .mDependencies = dependencies.ptr,
            .mDependencyCount = dependencies.len,
            .mLayoutHash = LayoutHash(Data),
        };
    };
}

/// A fingerprint of a data struct's layout as its fields' table has it: each field's name, kind, place and size, an
/// enum's or enum set's value names, and the struct's size. The data file's DLL and a script's compile the struct
/// separately (each from the file), so this is how GetData knows they agree: the same file built by the same compiler
/// gives the same layout, and any change to the fields shows up here. Not its name, which each build sees differently
pub fn LayoutHash(comptime Data: type) u64 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        const fields = FieldsOf(Data, @typeName(Data));
        var hasher = std.hash.Fnv1a_64.init();
        hasher.update(std.mem.asBytes(&@as(u64, @sizeOf(Data))));
        for (fields) |field| {
            hasher.update(std.mem.span(field.mName));
            hasher.update(&.{@intFromEnum(field.mKind)});
            hasher.update(std.mem.asBytes(&field.mOffset));
            hasher.update(std.mem.asBytes(&field.mSize));
            hasher.update(std.mem.asBytes(&field.mCount));
            if (field.mNames) |names| {
                for (0..field.mCount) |i| hasher.update(std.mem.span(names[i]));
            }
        }
        break :blk hasher.final();
    };
}

/// A compile error for a data struct with anything that runs code, or a variable only a running script can use
fn CheckData(comptime Data: type, comptime data_name: []const u8) void {
    @setEvalBranchQuota(100_000);
    if (@typeInfo(Data) != .@"struct") @compileError(data_name ++ ": a data file is a struct: its fields, and any helper functions");
    for (std.enums.values(Hook)) |hook| {
        if (@hasDecl(Data, @tagName(hook))) @compileError(data_name ++ ": has " ++ @tagName(hook) ++ ", but a data file runs no code. Add it as a script instead, or rename the function");
    }
    for (HandlerNames(Data, data_name)) |name| {
        @compileError(data_name ++ ": " ++ name ++ " handles a game event, but a data file runs no code. Add it as a script instead");
    }
    const struct_info = @typeInfo(Data).@"struct";
    for (struct_info.field_names, struct_info.field_types) |name, T| {
        const kind = FieldKind.Of(T) orelse continue;
        switch (kind) {
            .CodeTimer, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => @compileError(data_name ++ ": " ++ name ++ " runs a script's function, but a data file has none to run. Keep it in a script"),
            else => {},
        }
    }
}

/// Whether a file's struct is a script: it has a hook, a game event handler, or a timer or action link. A project's other
/// .zig files (its events, its enums, its helpers) have none
pub fn IsScript(comptime File: type) bool {
    for (std.enums.values(Hook)) |hook| {
        if (@hasDecl(File, @tagName(hook))) return true;
    }
    return HandlerNames(File, @typeName(File)).len != 0 or LinksOf(File, .Timer).len != 0 or LinksOf(File, .Action).len != 0;
}

/// What a hook or handler handed back, an error logged with the script's name and handed back as .Error
fn Finish(comptime script_name: []const u8, comptime function_name: []const u8, result: anytype) ScriptResult {
    if (@typeInfo(@TypeOf(result)) == .error_union) {
        return result catch |err| {
            //refused while speculating in a batch, to be run again on its own: not something the script did wrong
            if (err == error.RunSerially) return .Error;
            std.log.err("{s}.{s}: {s}", .{ script_name, function_name, @errorName(err) });
            return .Error;
        };
    }
    return result;
}

/// The function the hook `name` of `Script` is, or a compile error for a declaration by that name that isn't one
fn HookFn(comptime Script: type, comptime script_name: []const u8, comptime name: []const u8) std.builtin.Type.Fn {
    return switch (@typeInfo(@TypeOf(@field(Script, name)))) {
        .@"fn" => |fn_info| fn_info,
        else => @compileError(script_name ++ ": " ++ name ++ " has to be a function: pub fn " ++ name ++ "(self: *<the script>, engine_context: *EngineContext, owner: ...) ..."),
    };
}

/// An object handle comes over the DLL boundary by pointer, the hook gets it as a value
fn FromAbi(value: anytype) if (@TypeOf(value) == *const Entity) Entity else @TypeOf(value) {
    return if (@TypeOf(value) == *const Entity) value.* else value;
}

/// The object type the script goes on, from its hooks' and event handlers' third parameter: every one has to agree, and
/// each hook has to be one that object type has
fn OwnerOf(comptime Script: type, comptime script_name: []const u8) OwnerKind {
    //looking over every declaration and hook takes more compile-time steps than Zig allows by default
    @setEvalBranchQuota(100_000);
    if (@typeInfo(Script) != .@"struct") @compileError(script_name ++ ": a script is a struct file: its variables at the top, then its hooks");
    CheckNoMisspeltHooks(Script, script_name);

    var owner: ?OwnerKind = null;
    var first_hook: []const u8 = "";
    for (std.enums.values(Hook)) |hook| {
        if (!@hasDecl(Script, @tagName(hook))) continue;
        const fn_info = HookFn(Script, script_name, @tagName(hook));
        if (fn_info.param_types.len < 3 or fn_info.param_types[2] == null) {
            @compileError(script_name ++ ": " ++ @tagName(hook) ++ " has to start (self: *<the script>, engine_context: *EngineContext, owner: <Entity, SceneLayer, Player or GameContext>, ...)");
        }
        const this_owner = OwnerKind.Of(fn_info.param_types[2].?);
        if (owner) |kind| {
            if (kind != this_owner) @compileError(script_name ++ ": " ++ first_hook ++ "'s owner is " ++ @tagName(kind) ++ " but " ++ @tagName(hook) ++ "'s is " ++ @tagName(this_owner) ++ ": a script goes on one kind of object");
        } else {
            owner = this_owner;
            first_hook = @tagName(hook);
        }
        if (!hook.Takes(this_owner)) @compileError(script_name ++ ": a script whose owner is " ++ @tagName(this_owner) ++ " can't have " ++ @tagName(hook));
        CheckSignature(Script, script_name, hook, this_owner.Type(), fn_info);
    }
    for (HandlerNames(Script, script_name)) |name| {
        const fn_info = HookFn(Script, script_name, name);
        if (fn_info.param_types.len != 4 or fn_info.param_types[2] == null) {
            @compileError(script_name ++ ": " ++ name ++ " handles a game event, so it has to be (self: *<the script>, engine_context: *EngineContext, owner: <Entity, SceneLayer, Player or GameContext>, event: *const <the event>) ScriptResult (or !ScriptResult)");
        }
        const this_owner = OwnerKind.Of(fn_info.param_types[2].?);
        if (owner) |kind| {
            if (kind != this_owner) @compileError(script_name ++ ": " ++ first_hook ++ "'s owner is " ++ @tagName(kind) ++ " but " ++ name ++ "'s is " ++ @tagName(this_owner) ++ ": a script goes on one kind of object");
        } else {
            owner = this_owner;
            first_hook = name;
        }
        CheckHandlerSignature(Script, script_name, name, this_owner.Type(), fn_info);
    }
    inline for (comptime std.enums.values(LinkKind)) |link_kind| {
        for (LinksOf(Script, link_kind)) |link| {
            const message = LinkMessage(script_name, link_kind, link);
            if (!@hasDecl(Script, link.mHandler)) @compileError(message);
            const fn_info = switch (@typeInfo(@TypeOf(@field(Script, link.mHandler)))) {
                .@"fn" => |fn_info| fn_info,
                else => @compileError(message),
            };
            const extra = link_kind.Params();
            if (fn_info.param_types.len != 3 + extra.len or fn_info.param_types[2] == null) @compileError(message);
            const this_owner = OwnerKind.Of(fn_info.param_types[2].?);
            if (owner) |kind| {
                if (kind != this_owner) @compileError(script_name ++ ": " ++ first_hook ++ "'s owner is " ++ @tagName(kind) ++ " but " ++ link.mHandler ++ "'s is " ++ @tagName(this_owner) ++ ": a script goes on one kind of object");
            } else {
                owner = this_owner;
                first_hook = link.mHandler;
            }
            const expected = [_]type{ *Script, *EngineContext, this_owner.Type() } ++ extra[0..extra.len].*;
            for (fn_info.param_types, expected) |param, want| {
                if (param != want) @compileError(message);
            }
            const return_type = fn_info.return_type orelse @compileError(message);
            const result = switch (@typeInfo(return_type)) {
                .error_union => |error_union| error_union.payload,
                else => return_type,
            };
            if (result != ScriptResult) @compileError(message);
        }
    }
    return owner orelse @compileError(script_name ++ ": has none of the hooks or game event handlers, so nothing would ever run it. Add one, e.g. pub fn OnGameTick(self: *<the script>, engine_context: *EngineContext, owner: Entity) !ScriptResult { ... }");
}

/// The kinds of link variable: an object handle and the script's function it runs
const LinkKind = enum {
    /// TimerLink: runs when the timer ends
    Timer,
    /// ActionLink: runs when the port fires
    Action,

    fn IsLink(comptime self: LinkKind, comptime T: type) bool {
        return switch (self) {
            .Timer => TimerLink.IsTimerLink(T),
            .Action => ActionLink.IsActionLink(T),
        };
    }

    /// What its function takes after (self, engine_context, owner)
    fn Params(comptime self: LinkKind) []const type {
        return switch (self) {
            .Timer => &.{},
            .Action => &.{Player},
        };
    }
};

/// One of a script's links: its place among the script's variables, and the name of the function it runs
const LinkField = struct {
    mField: u32,
    mVariable: []const u8,
    mHandler: []const u8,
};

/// The script's link variables of `kind`, in the order it declares its variables
fn LinksOf(comptime Script: type, comptime kind: LinkKind) []const LinkField {
    @setEvalBranchQuota(100_000);
    if (@typeInfo(Script) != .@"struct") return &.{};
    const struct_info = @typeInfo(Script).@"struct";
    comptime var links: []const LinkField = &.{};
    for (struct_info.field_names, struct_info.field_types, 0..) |name, T, i| {
        if (!kind.IsLink(T)) continue;
        links = links ++ [_]LinkField{.{ .mField = i, .mVariable = name, .mHandler = T.handler_name }};
    }
    return links;
}

/// Whether the declaration `name` of the script is the function one of its links runs
fn IsLinkHandler(comptime Script: type, comptime name: []const u8) bool {
    for (std.enums.values(LinkKind)) |kind| {
        for (LinksOf(Script, kind)) |link| {
            if (std.mem.eql(u8, link.mHandler, name)) return true;
        }
    }
    return false;
}

/// What is wrong with a link whose function is missing or doesn't fit
fn LinkMessage(comptime script_name: []const u8, comptime kind: LinkKind, comptime link: LinkField) []const u8 {
    const when, const extra = switch (kind) {
        .Timer => .{ "when its timer ends", "" },
        .Action => .{ "when its port fires", ", player: Player" },
    };
    return script_name ++ ": " ++ link.mVariable ++ " runs " ++ link.mHandler ++ " " ++ when ++ ", so the script needs pub fn " ++ link.mHandler ++
        "(self: *<the script>, engine_context: *EngineContext, owner: <Entity, SceneLayer, Player or GameContext>" ++ extra ++ ") ScriptResult (or !ScriptResult)";
}

/// The game event the declaration `name` of the script handles: the event its last parameter points at, null for one
/// that isn't a handler. Only a function taking the script's self first, so a helper isn't taken for one
fn EventOf(comptime Script: type, comptime name: []const u8) ?type {
    const fn_info = switch (@typeInfo(@TypeOf(@field(Script, name)))) {
        .@"fn" => |fn_info| fn_info,
        else => return null,
    };
    if (fn_info.param_types.len < 2 or fn_info.param_types[0] != *Script) return null;
    const last = fn_info.param_types[fn_info.param_types.len - 1] orelse return null;
    const pointer = switch (@typeInfo(last)) {
        .pointer => |pointer| pointer,
        else => return null,
    };
    if (pointer.size != .one or !GameEvents.IsEvent(pointer.child)) return null;
    return pointer.child;
}

/// The names of the script's game event handlers, in the order it declares them. Two for one event is an error
fn HandlerNames(comptime Script: type, comptime script_name: []const u8) []const []const u8 {
    //looking over every declaration and hook takes more compile-time steps than Zig allows by default
    @setEvalBranchQuota(100_000);
    comptime var names: []const []const u8 = &.{};
    for (@typeInfo(Script).@"struct".decl_names) |name| {
        const Event = EventOf(Script, name) orelse continue;
        GameEvents.Check(Event);
        for (names) |other| {
            if (EventOf(Script, other).? == Event) {
                @compileError(script_name ++ ": " ++ other ++ " and " ++ name ++ " both handle " ++ GameEvents.NameOf(Event) ++ ": a script handles an event with one function");
            }
        }
        names = names ++ [_][]const u8{name};
    }
    return names;
}

fn CheckHandlerSignature(comptime Script: type, comptime script_name: []const u8, comptime name: []const u8, comptime Owner: type, comptime fn_info: std.builtin.Type.Fn) void {
    const Event = EventOf(Script, name).?;
    const message = script_name ++ ": " ++ name ++ " handles " ++ GameEvents.NameOf(Event) ++ ", so it has to be (self: *<the script>, engine_context: *EngineContext, owner: " ++
        @typeName(Owner) ++ ", event: *const " ++ GameEvents.NameOf(Event) ++ ") ScriptResult (or !ScriptResult)";
    const expected = [_]type{ *Script, *EngineContext, Owner, *const Event };
    for (fn_info.param_types, expected) |param, want| {
        if (param != want) @compileError(message);
    }
    const return_type = fn_info.return_type orelse @compileError(message);
    const result = switch (@typeInfo(return_type)) {
        .error_union => |error_union| error_union.payload,
        else => return_type,
    };
    if (result != ScriptResult) @compileError(message);
}

fn CheckSignature(comptime Script: type, comptime script_name: []const u8, comptime hook: Hook, comptime Owner: type, comptime fn_info: std.builtin.Type.Fn) void {
    const expected = [_]type{ *Script, *EngineContext, Owner } ++ hook.Params()[0..hook.Params().len].*;
    comptime var wanted: []const u8 = "(self: *<the script>, engine_context: *EngineContext, owner: " ++ @typeName(Owner);
    inline for (hook.Params()) |param| wanted = wanted ++ ", " ++ @typeName(param);
    wanted = wanted ++ ") ScriptResult (or !ScriptResult)";

    const message = script_name ++ ": " ++ @tagName(hook) ++ " has to be " ++ wanted;
    if (fn_info.param_types.len != expected.len) @compileError(message);
    for (fn_info.param_types, expected) |param, want| {
        if (param != want) @compileError(message);
    }
    const return_type = fn_info.return_type orelse @compileError(message);
    const result = switch (@typeInfo(return_type)) {
        .error_union => |error_union| error_union.payload,
        else => return_type,
    };
    if (result != ScriptResult) @compileError(message);
}

/// A function named like a hook that isn't one (OnUpate) would never run, so it is an error
fn CheckNoMisspeltHooks(comptime Script: type, comptime script_name: []const u8) void {
    //looking over every declaration and hook takes more compile-time steps than Zig allows by default
    @setEvalBranchQuota(100_000);
    for (@typeInfo(Script).@"struct".decl_names) |name| {
        if (name.len < 3 or !std.mem.startsWith(u8, name, "On") or !std.ascii.isUpper(name[2])) continue;
        if (@typeInfo(@TypeOf(@field(Script, name))) != .@"fn") continue;
        if (std.meta.stringToEnum(Hook, name) != null) continue;
        //a game event handler can be called anything, and so can what a link runs
        if (EventOf(Script, name) != null) continue;
        if (IsLinkHandler(Script, name)) continue;
        if (std.mem.eql(u8, name, "OnKeyPressed")) @compileError(script_name ++ ": OnKeyPressed is gone: keys reach scripts through action ports. Put an ActionComponent on an object, a ControlComponent on the player binding the key to it, and give the script an IM.ActionLink(<object type>, .<function>) variable pointing at the port");
        comptime var hooks: []const u8 = "";
        inline for (std.enums.values(Hook)) |hook| hooks = hooks ++ " " ++ @tagName(hook);
        @compileError(script_name ++ ": " ++ name ++ " is not a hook, so it would never run. The hooks are:" ++ hooks);
    }
}

/// The script's variables as a table. Every one needs a default (what a new script starts with) and has to be one of
/// ScriptABI.FieldKind, since every one is shown in the editor and saved
fn FieldsOf(comptime Script: type, comptime script_name: []const u8) [@typeInfo(Script).@"struct".field_names.len]FieldDesc {
    const struct_info = @typeInfo(Script).@"struct";
    var fields: [struct_info.field_names.len]FieldDesc = undefined;
    for (struct_info.field_names, struct_info.field_types, struct_info.field_attrs, 0..) |name, T, attrs, i| {
        if (attrs.default_value_ptr == null) {
            @compileError(script_name ++ ": " ++ name ++ " needs a default value, what a new script starts with, e.g. " ++ name ++ ": " ++ @typeName(T) ++ " = ...");
        }
        const kind = FieldKind.Of(T) orelse @compileError(script_name ++ ": " ++ name ++ " is a " ++ @typeName(T) ++
            ", which a script variable can't be. It can be f32, i32, u32, bool, an enum, a std.StaticBitSet or std.EnumSet (up to 64 bits), IM.CollisionMask, Vec2/Vec3/Vec4(f32), Entity, SceneLayer, Player, GameContext, IM.Tmpl(<object type>), IM.ObjectFile(<object type>), IM.Texture, IM.Audio, IM.TimerLink(<object type>, .<function>), IM.ActionLink(<object type>, .<function>) or IM.CodeTimer");
        //hidden (FieldDesc.IsHidden): a file is only ever set in the editor, which doesn't show it
        if (name[0] == '_') switch (kind) {
            .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => @compileError(script_name ++ ": " ++ name ++ " starts with _, which hides it from the editor, but its file can only be set there. Name it without the _"),
            else => {},
        };
        fields[i] = .{
            .mName = name.ptr,
            .mKind = kind,
            .mOffset = @offsetOf(Script, name),
            .mSize = @sizeOf(T),
        };
        switch (kind) {
            .Enum => {
                const enum_info = @typeInfo(T).@"enum";
                for (enum_info.field_values, 0..) |value, index| {
                    if (value != index) @compileError(script_name ++ ": " ++ name ++ "'s enum has to number its values 0, 1, 2... in order");
                }
                const names = EnumNames(T);
                fields[i].mNames = &names;
                fields[i].mCount = names.len;
            },
            //where its object handle is, so it is kept like an object variable
            .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => {
                fields[i].mOffset += @offsetOf(T, "mObject");
                fields[i].mSize = @sizeOf(T.Object);
            },
            .Bits => fields[i].mCount = T.bit_length,
            .CollisionMask => fields[i].mCount = T.Bits.bit_length,
            .EnumSet => {
                //its only field is its bits, so they are where it is
                if (@sizeOf(T) != @sizeOf(std.StaticBitSet(T.len))) @compileError(script_name ++ ": " ++ name ++ "'s enum set isn't only its bits");
                const names = EnumSetNames(T);
                fields[i].mNames = &names;
                fields[i].mCount = names.len;
            },
            else => {},
        }
    }
    return fields;
}

fn EnumNames(comptime T: type) [@typeInfo(T).@"enum".field_names.len][*:0]const u8 {
    const enum_info = @typeInfo(T).@"enum";
    var names: [enum_info.field_names.len][*:0]const u8 = undefined;
    for (enum_info.field_names, 0..) |name, i| names[i] = name.ptr;
    return names;
}

/// An enum set's value names, in the order of its bits (which is its Indexer's, not always the enum's)
fn EnumSetNames(comptime T: type) [T.len][*:0]const u8 {
    var names: [T.len][*:0]const u8 = undefined;
    for (0..T.len) |i| names[i] = @tagName(T.Indexer.keyForIndex(i)).ptr;
    return names;
}
