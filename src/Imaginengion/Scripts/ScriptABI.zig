//! What the engine and a script's DLL agree on. A script is a plain struct (its variables) with hook functions
//! (OnGameTick, OnCollisionBegin, ...). Its DLL is built around it by ScriptExport.Exports, which hands the engine one
//! ScriptInfo: which object type the script goes on, its hooks, and a table of its variables (FieldDesc) that the
//! engine shows in the editor, saves and copies without knowing the script's type. Everything here crosses the DLL
//! boundary, so it is extern or a pointer
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const CollisionMask = @import("../Physics/CollisionMask.zig");
const PointerEvent = @import("../Events/PointerEventData.zig").PointerEvent;
const UIEvent = @import("../Events/UIEventData.zig").UIEvent;
const CollisionInfo = @import("../Physics/Collisions.zig").CollisionInfo;
const PreSolveInfo = @import("../Physics/Collisions.zig").PreSolveInfo;
const ObjectFile = @import("ObjectFile.zig");
const Tmpl = @import("Tmpl.zig");
const AssetVar = @import("AssetVar.zig");
const TimerLink = @import("TimerLink.zig");
const ActionLink = @import("ActionLink.zig");
const CodeTimer = @import("../ECSObjects/CodeTimer.zig");

/// What a hook hands back: whether what it ran for goes on to the next one in line, or stops with it
pub const ScriptResult = enum(u8) {
    /// this script dealt with it: nothing after it in line gets it
    Handled = 0,
    /// on to the next: the object's other scripts with this hook, the scenes below for a key, the parents for a click
    Continue = 1,
    /// what the script was for couldn't happen, which games run into all the time and isn't an error (taking an item
    /// the inventory doesn't have): a script hands this back itself. What the hook changed is dropped, as if it never
    /// ran, and the next one in line gets its turn the same as .Continue
    Failed = 2,
    /// something went wrong in the script: a hook that returns an error hands this back, and it is logged. What the hook
    /// changed is dropped the same as .Failed, and the next one in line gets its turn
    Error = 3,
};

/// Which of the four object types a script goes on, from the type of its hooks' owner parameter
pub const OwnerKind = enum(u8) {
    Entity,
    Scene,
    Player,
    GameContext,

    pub fn Of(comptime object_type: type) OwnerKind {
        return switch (object_type) {
            Entity => .Entity,
            Scene => .Scene,
            Player => .Player,
            GameContext => .GameContext,
            else => @compileError(@typeName(object_type) ++ " is not an object type a script can go on"),
        };
    }

    pub fn Type(comptime self: OwnerKind) type {
        return switch (self) {
            .Entity => Entity,
            .Scene => Scene,
            .Player => Player,
            .GameContext => GameContext,
        };
    }
};

/// The functions a script can have, each run by the engine at its own time. A script has any of them its owner type
/// takes (see Takes): the name is what says when it runs
pub const Hook = enum(u8) {
    /// once a game step, before the physics: 60 times a second of game time (TickRates), less often in slow motion and never
    /// while the game is paused
    OnGameTick,
    /// once a game step, after the physics and the animations: where everything ended up
    OnLateGameTick,
    /// once a tick, 60 times a second of real time (TickRates), also while the game is paused, and as often in slow motion: for
    /// what has to keep moving then, a menu or a loading screen. After the tick's input, before its game step
    OnAlwaysTick,
    /// the owner's collider started touching another
    OnCollisionBegin,
    /// the owner's collider stopped touching another
    OnCollisionEnd,
    /// from the middle of the physics step, before the solver acts on a solid contact
    OnPreSolve,
    /// every pointer event sent to the owner
    OnPointerEvent,
    /// every UI event sent to the owner
    OnUIEvent,
    /// once, when the owning scene is loaded and the game is running
    OnSceneStart,
    /// once, when the game starts
    OnGameStart,
    /// once, when the owner comes into the running game: spawned, or already in the scene when the game starts. Before
    /// its first OnGameTick
    OnSpawn,

    /// Whether a script on an object of type `owner` can have this hook
    pub fn Takes(self: Hook, owner: OwnerKind) bool {
        return switch (owner) {
            .Entity => switch (self) {
                .OnGameTick, .OnLateGameTick, .OnAlwaysTick, .OnCollisionBegin, .OnCollisionEnd, .OnPreSolve, .OnPointerEvent, .OnUIEvent, .OnSpawn => true,
                else => false,
            },
            .Scene => switch (self) {
                .OnGameTick, .OnLateGameTick, .OnAlwaysTick, .OnSceneStart => true,
                else => false,
            },
            .Player => switch (self) {
                .OnGameTick, .OnLateGameTick, .OnAlwaysTick => true,
                else => false,
            },
            .GameContext => switch (self) {
                .OnGameTick, .OnLateGameTick, .OnAlwaysTick, .OnGameStart => true,
                else => false,
            },
        };
    }

    /// What the hook is handed after (self, engine context, owner), as the script writes it
    pub fn Params(comptime self: Hook) []const type {
        return switch (self) {
            .OnGameTick, .OnLateGameTick, .OnAlwaysTick, .OnSceneStart, .OnGameStart, .OnSpawn => &.{},
            //the other entity, and the contact as the owner sees it
            .OnCollisionBegin, .OnCollisionEnd => &.{ Entity, *const CollisionInfo },
            //the contact can be switched off through the info
            .OnPreSolve => &.{ Entity, *PreSolveInfo },
            .OnPointerEvent => &.{*const PointerEvent},
            .OnUIEvent => &.{*const UIEvent},
        };
    }
};

pub const HOOK_COUNT = std.enums.values(Hook).len;

/// One of a hook's parameters as it crosses into the DLL: an object handle goes by pointer, it is not extern
fn AbiParam(comptime T: type) type {
    return if (T == Entity) *const Entity else T;
}

/// The function a script's DLL hands the engine for `hook` on an owner of type `owner_type`: the engine context, the
/// owner, the script's variables (the instance), then the hook's own parameters
pub fn HookFn(comptime owner_type: type, comptime hook: Hook) type {
    const params = hook.Params();
    var types: [3 + params.len]type = undefined;
    types[0] = *EngineContext;
    types[1] = *const owner_type;
    types[2] = *anyopaque;
    for (params, 0..) |param, i| types[3 + i] = AbiParam(param);
    const final_types = types;
    const attrs: [final_types.len]std.builtin.Type.Fn.ParamAttributes = @splat(.{});
    return *const @Fn(&final_types, &attrs, ScriptResult, .{ .@"callconv" = .c });
}

/// The kinds of variable a script can have. Anything else is a compile error naming the variable
pub const FieldKind = enum(u8) {
    F32,
    I32,
    U32,
    Bool,
    /// an enum whose values are 0, 1, 2... in order, 8, 16 or 32 bits
    Enum,
    /// a std.StaticBitSet of up to MAX_BITS bits, each shown by its number
    Bits,
    /// a std.EnumSet of an enum with up to MAX_BITS values, each bit named after its value
    EnumSet,
    /// a set of collision layers, each bit shown by its layer's name (CollisionLayers)
    CollisionMask,
    Vec2,
    Vec3,
    Vec4,
    Entity,
    Scene,
    Player,
    GameContext,
    /// a template's file, which makes copies (Tmpl)
    EntityTmpl,
    SceneTmpl,
    PlayerTmpl,
    GameContextTmpl,
    /// an object's file and the one object loaded from it (ObjectFile)
    EntityFile,
    SceneFile,
    PlayerFile,
    GameContextFile,
    /// an asset's file used as it is: a picture (IM.Texture) or a sound (IM.Audio), see AssetVar
    Texture,
    Audio,
    /// a link to an object's timer, and the script's function run when it ends (TimerLink). Its offset and size are its
    /// object handle's, so it is kept, saved and edited like an object variable
    EntityTimerLink,
    SceneTimerLink,
    PlayerTimerLink,
    GameContextTimerLink,
    /// a link to an object's action port, and the script's function run when it fires (ActionLink). Kept like a timer
    /// link
    EntityActionLink,
    SceneActionLink,
    PlayerActionLink,
    GameContextActionLink,
    /// a handle to a timer started from code (IM.CodeTimer). Not saved, and not shown in the editor: there is never one
    /// outside a running game
    CodeTimer,

    /// The kind of a variable of type T, null for a type a variable can't be
    pub fn Of(comptime T: type) ?FieldKind {
        return switch (T) {
            f32 => .F32,
            i32 => .I32,
            u32 => .U32,
            bool => .Bool,
            MathTypes.Vec2(f32) => .Vec2,
            MathTypes.Vec3(f32) => .Vec3,
            MathTypes.Vec4(f32) => .Vec4,
            Entity => .Entity,
            Scene => .Scene,
            Player => .Player,
            GameContext => .GameContext,
            CollisionMask => .CollisionMask,
            CodeTimer => .CodeTimer,
            else => if (TimerLink.IsTimerLink(T)) switch (T.Object) {
                Entity => .EntityTimerLink,
                Scene => .SceneTimerLink,
                Player => .PlayerTimerLink,
                GameContext => .GameContextTimerLink,
                else => null,
            } else if (ActionLink.IsActionLink(T)) switch (T.Object) {
                Entity => .EntityActionLink,
                Scene => .SceneActionLink,
                Player => .PlayerActionLink,
                GameContext => .GameContextActionLink,
                else => null,
            } else if (Tmpl.IsTmpl(T)) switch (T.Object) {
                Entity => .EntityTmpl,
                Scene => .SceneTmpl,
                Player => .PlayerTmpl,
                GameContext => .GameContextTmpl,
                else => null,
            } else if (ObjectFile.IsObjectFile(T)) switch (T.Object) {
                Entity => .EntityFile,
                Scene => .SceneFile,
                Player => .PlayerFile,
                GameContext => .GameContextFile,
                else => null,
            } else if (T == AssetVar.Texture) .Texture else if (T == AssetVar.Audio) .Audio else if (IsStaticBitSet(T)) .Bits else if (IsEnumSet(T)) .EnumSet else if (@typeInfo(T) == .@"enum" and switch (@sizeOf(T)) {
                1, 2, 4 => true,
                else => false,
            }) .Enum else null,
        };
    }

    /// The most bits a Bits or EnumSet variable can have: each is a checkbox
    pub const MAX_BITS = 64;

    fn IsStaticBitSet(comptime T: type) bool {
        if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "bit_length")) return false;
        return T.bit_length > 0 and T.bit_length <= MAX_BITS and T == std.StaticBitSet(T.bit_length);
    }

    fn IsEnumSet(comptime T: type) bool {
        if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "Key")) return false;
        if (@typeInfo(T.Key) != .@"enum") return false;
        return T == std.EnumSet(T.Key) and T.len > 0 and T.len <= MAX_BITS;
    }

    /// The object type of an object variable: a handle to an object in the same world, saved as the object's UUID. A
    /// timer or action link is one too
    pub fn ObjectType(comptime self: FieldKind) type {
        return switch (self) {
            .Entity, .EntityTimerLink, .EntityActionLink => Entity,
            .Scene, .SceneTimerLink, .SceneActionLink => Scene,
            .Player, .PlayerTimerLink, .PlayerActionLink => Player,
            .GameContext, .GameContextTimerLink, .GameContextActionLink => GameContext,
            else => @compileError(@tagName(self) ++ " is not an object variable"),
        };
    }

    /// The type of a variable holding a file: a template (Tmpl), an object's file (ObjectFile) or an asset (AssetVar)
    pub fn FileVarType(comptime self: FieldKind) type {
        return switch (self) {
            .EntityTmpl => Tmpl.Tmpl(Entity),
            .SceneTmpl => Tmpl.Tmpl(Scene),
            .PlayerTmpl => Tmpl.Tmpl(Player),
            .GameContextTmpl => Tmpl.Tmpl(GameContext),
            .EntityFile => ObjectFile.ObjectFile(Entity),
            .SceneFile => ObjectFile.ObjectFile(Scene),
            .PlayerFile => ObjectFile.ObjectFile(Player),
            .GameContextFile => ObjectFile.ObjectFile(GameContext),
            .Texture => AssetVar.Texture,
            .Audio => AssetVar.Audio,
            else => @compileError(@tagName(self) ++ " is not a file variable"),
        };
    }
};

/// One of a script's variables
pub const FieldDesc = extern struct {
    mName: [*:0]const u8,
    mKind: FieldKind,
    /// where it is in the script's struct, and how many bytes it takes
    mOffset: u32,
    mSize: u32,
    /// an enum's value names, in value order, or an enum set's, in the order of its bits. Null for anything else
    mNames: ?[*]const [*:0]const u8 = null,
    /// how many values an enum has, or bits a Bits, EnumSet or CollisionMask has. Those keep their bits as an integer,
    /// lowest first, so bit i is in byte i / 8 (the engine is little endian)
    mCount: u32 = 0,

    pub fn Name(self: FieldDesc) []const u8 {
        return std.mem.span(self.mName);
    }

    /// A variable whose name starts with _ is the script's own, set while the game runs: not shown in the editor and
    /// not saved, but copied, pointed at the right world, put back after a failed hook and kept across a new build
    /// like any other
    pub fn IsHidden(self: FieldDesc) bool {
        return self.mName[0] == '_';
    }

    /// The name of an enum's value, or an enum set's bit, by its place among them
    pub fn ValueName(self: FieldDesc, index: usize) []const u8 {
        return std.mem.span(self.mNames.?[index]);
    }
};

/// What a script's DLL hands the engine (its exported IM_GetScriptInfo). The DLL keeps every instance of the script's
/// variables itself, one per script child, by an instance id the engine picks
pub const ScriptInfo = extern struct {
    mOwner: OwnerKind,
    /// a HookFn for each hook the script has, null for the rest
    mHooks: [HOOK_COUNT]?*const anyopaque,
    mFields: [*]const FieldDesc,
    mFieldCount: u32,
    mDataSize: u32,
    /// the variables as a new script starts with them, mDataSize of them
    mDefaults: ?*const anyopaque = null,
    /// makes instance `id`, a copy of `copy_from` (another instance's variables) or the script's defaults when null, in
    /// `keep_allocator`: the Keep of the script child it is for, its world's. False if there was no memory for it
    mNewInstance: *const fn (engine_context: *EngineContext, keep_allocator: *const std.mem.Allocator, id: u32, copy_from: ?*const anyopaque) callconv(.c) bool,
    /// frees instance `id`, given the Keep it was made in
    mFreeInstance: *const fn (engine_context: *EngineContext, keep_allocator: *const std.mem.Allocator, id: u32) callconv(.c) void,
    /// null for an id that has no instance. Stays where it is until it is freed, or the script is swapped for a new build
    mGetInstance: *const fn (id: u32) callconv(.c) ?*anyopaque,
    /// frees what the DLL keeps the instances in, before it is unloaded. Every instance is freed by then
    mDeinit: *const fn (engine_context: *EngineContext) callconv(.c) void,
    /// the game events it handles (see GameEvents), one handler each
    mHandlers: [*]const EventHandler,
    mHandlerCount: u32,
    /// its timer links (see TimerLink), in the order of its variables
    mTimerLinks: [*]const LinkDesc,
    mTimerLinkCount: u32,
    /// its action links (see ActionLink), in the order of its variables
    mActionLinks: [*]const LinkDesc,
    mActionLinkCount: u32,
    /// every function a timer started from code can run (CodeTimerFns), by its name's hash, so one started on an old
    /// build finds its function again in a new one
    mCodeTimerFns: [*]const CodeTimerFn,
    mCodeTimerFnCount: u32,
    /// the absolute paths of the project files it imports (found by build_script.zig), which it is built again for
    /// when one changes. Not the script's own file
    mDependencies: [*]const [*:0]const u8,
    mDependencyCount: u32,
    /// A data file's layout (ScriptExport.LayoutHash of its struct), which GetData checks the struct a script asks for
    /// against: a script built before the file changed gets null rather than the wrong bytes. 0 for a script
    mLayoutHash: u64 = 0,

    pub fn Fields(self: *const ScriptInfo) []const FieldDesc {
        return self.mFields[0..self.mFieldCount];
    }

    pub fn Handlers(self: *const ScriptInfo) []const EventHandler {
        return self.mHandlers[0..self.mHandlerCount];
    }

    /// The handler for the game event with id `id`, null if it handles none
    pub fn HandlerFor(self: *const ScriptInfo, id: u64) ?*const EventHandler {
        for (self.Handlers()) |*handler| {
            if (handler.mId == id) return handler;
        }
        return null;
    }

    pub fn TimerLinks(self: *const ScriptInfo) []const LinkDesc {
        return self.mTimerLinks[0..self.mTimerLinkCount];
    }

    pub fn ActionLinks(self: *const ScriptInfo) []const LinkDesc {
        return self.mActionLinks[0..self.mActionLinkCount];
    }

    pub fn CodeTimerFns(self: *const ScriptInfo) []const CodeTimerFn {
        return self.mCodeTimerFns[0..self.mCodeTimerFnCount];
    }

    /// The function called `name_hash` (CodeTimerFns.NameHash) a code timer can run, null if this build has none
    pub fn CodeTimerFnFor(self: *const ScriptInfo, name_hash: u64) ?*const CodeTimerFn {
        for (self.CodeTimerFns()) |*code_timer_fn| {
            if (code_timer_fn.mNameHash == name_hash) return code_timer_fn;
        }
        return null;
    }

    pub fn Dependencies(self: *const ScriptInfo) []const [*:0]const u8 {
        return self.mDependencies[0..self.mDependencyCount];
    }

    pub fn HasHook(self: *const ScriptInfo, hook: Hook) bool {
        return self.mHooks[@intFromEnum(hook)] != null;
    }
};

/// A script's function for one game event (any function whose last parameter is the event, see ScriptExport)
pub const EventHandler = extern struct {
    /// the event's id (GameEvents.IdOf)
    mId: u64,
    /// the event's name, for messages
    mName: [*:0]const u8,
    /// a HandlerFn for the script's owner type
    mFn: *const anyopaque,
};

/// The function a script's DLL hands the engine for one of its event handlers: the engine context, the owner, the
/// script's variables (the instance), and the event's bytes
pub fn HandlerFn(comptime owner_type: type) type {
    return *const fn (engine_context: *EngineContext, owner: *const owner_type, instance: *anyopaque, event: *const anyopaque) callconv(.c) ScriptResult;
}

/// One of a script's timer or action links (TimerLink, ActionLink): which of its variables it is, and the function run
/// when its timer ends or its port fires
pub const LinkDesc = extern struct {
    /// its place among the script's variables (ScriptInfo.Fields), where the object it points at is
    mField: u32,
    /// a TimerFn or ActionFn for the script's owner type
    mFn: *const anyopaque,
};

/// One of a script's functions a timer started from code can run (see CodeTimerFns)
pub const CodeTimerFn = extern struct {
    /// its name's hash (CodeTimerFns.NameHash)
    mNameHash: u64,
    /// a TimerFn for the script's owner type
    mFn: *const anyopaque,
};

/// The function a script's DLL hands the engine for one of its timer links: the engine context, the owner and the
/// script's variables (the instance), like a hook with nothing of its own
pub fn TimerFn(comptime owner_type: type) type {
    return *const fn (engine_context: *EngineContext, owner: *const owner_type, instance: *anyopaque) callconv(.c) ScriptResult;
}

/// The function a script's DLL hands the engine for one of its action links: a TimerFn's, and the player whose input it
/// was (.uninit for a push from code)
pub fn ActionFn(comptime owner_type: type) type {
    return *const fn (engine_context: *EngineContext, owner: *const owner_type, instance: *anyopaque, player: *const Player) callconv(.c) ScriptResult;
}

/// The symbol a script's DLL exports its ScriptInfo through
pub const INFO_SYMBOL = "IM_GetScriptInfo";
pub const GetInfoFn = *const fn () callconv(.c) *const ScriptInfo;

/// A script compiled into the exe rather than built into a DLL, one row of the table its build makes
/// (build_script.AddScriptTable, AManager.mCompiledScripts): the ScriptInfo it would export from a DLL, and its
/// path the way ScriptAsset is asked for it, from the engine's or the project's folder with `/` separators
pub const CompiledScript = struct {
    mPath: []const u8,
    mInfo: *const ScriptInfo,
    /// what the file is compiled as: a file used both ways has a row for each
    mKind: BuildKind = .Script,
};

/// What a .zig file is built as: a script, or a data file (ScriptExport.DataExports). One file can be built both ways,
/// as two assets (ScriptAsset, DataAsset), since how it is used is what it is
pub const BuildKind = enum { Script, Data };
