//! The engine's side of a script's variables: they live in the script's DLL (one instance per script child, see
//! ScriptExport), and everything else about them is done here from the script's variable table (ScriptABI.FieldDesc),
//! without knowing the script's type: shown in the editor, saved and loaded, copied with their object, pointed at the
//! right world, and carried over to a new build of the script.
//! An object variable (Entity, SceneLayer, Player, GameContext) is a handle into the same world as the script, saved as
//! the object's UUID. A timer or action link (TimerLink, ActionLink) is one too: its table entry is its object handle's. It keeps to ObjectLink, with what it wants kept on its script child (ScriptComponent.mLinks). A file
//! variable holds a reference on its file's asset that follows the variable around: a template (IM.Tmpl) is only the
//! file, an object's file (IM.ObjectFile) adds the object loaded from it, and an asset (IM.Texture, IM.Audio, see
//! AssetVar) is only the file too.
//! A data file's fields (a DataComponent's, see DataAsset) are the same kind of table and instance, held by the object
//! itself rather than a script child: the functions that find them take which component holds them (`Holder`,
//! ScriptComponent or DataComponent), and the ones named for scripts are those with ScriptComponent
const std = @import("std");
const ScriptABI = @import("ScriptABI.zig");
const ObjectFile = @import("ObjectFile.zig");
const RemapObject = ObjectFile.RemapObject;
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ObjectLink = @import("../ECSObjects/ObjectLink.zig");
const CodeTimer = @import("../ECSObjects/CodeTimer.zig");
const RefMap = @import("../ECSObjects/ECSObject.zig").RefMap;
const Serializer = @import("../Serializer/Serializer.zig");
const Inspector = @import("../UI/Inspector.zig");
const Widgets = @import("../UI/Widgets.zig");
const MathTypes = @import("../Math/MathTypes.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const DataComponent = @import("../ECSComponents/Shared/DataComponent.zig");
const UUIDComponent = @import("../ECSComponents/EComponents.zig").UUIDComponent;
const WaitingValues = @import("WaitingValues.zig");
const ScriptAsset = @import("../ECSComponents/Asset/ScriptAsset.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const Tracy = @import("../Core/Tracy.zig");
const Transaction = @import("../ECS/Transaction.zig");

const ScriptInfo = ScriptABI.ScriptInfo;
const FieldDesc = ScriptABI.FieldDesc;
const Vec2 = MathTypes.Vec2(f32);
const Vec3 = MathTypes.Vec3(f32);
const Vec4 = MathTypes.Vec4(f32);

/// A script child's variables, and the table that says what is in them
pub const Instance = struct {
    mInfo: *const ScriptInfo,
    mData: *anyopaque,
};

/// The script asset a script child runs, if it is loaded. Never loads it
pub fn AssetOf(component: *const ScriptComponent) ?*ScriptAsset {
    const handle = component.mScriptAssetHandle;
    if (handle.mID == AssetHandle.NullObject) return null;
    return handle.mManager.GetLoadedAsset(ScriptAsset, handle.mID);
}

/// A script child's variables (or a DataComponent's fields), null for one with none yet (its file never loaded)
pub fn InstanceOf(component: anytype) ?Instance {
    if (@TypeOf(component.*) == DataComponent) return component.Values();
    const id = component.mInstance orelse return null;
    const asset = AssetOf(component) orelse return null;
    return .{ .mInfo = asset.GetInfo(), .mData = asset.GetInstance(id) orelse return null };
}

/// Sets the variable called `name` of `script` (a script child, any of the four object types) to `value`: for code that
/// puts a script on an object and fills it in, the way a widget builder does its stock script's. Nothing for a script
/// that never loaded (why is already logged). error.NoSuchVariable if it has no variable of that name of value's kind.
/// An enum variable is set by its value's name, so the caller needn't have the script's enum type: `.Wait` does.
/// error.NoSuchValue if the variable's enum has no value of that name. An enum set is set by its values' names the same
/// way (error.NoSuchValue for one the variable's hasn't), and a bit set has to have as many bits as the variable. A
/// CollisionMask is set as it is, and a file variable takes a reference of its own
pub fn Set(script: anytype, name: []const u8, value: anytype) !void {
    const T = @TypeOf(value);
    const kind: ScriptABI.FieldKind = comptime switch (@typeInfo(T)) {
        .enum_literal, .@"enum" => .Enum,
        else => ScriptABI.FieldKind.Of(T) orelse @compileError(@typeName(T) ++ " is not something a script variable can be"),
    };
    const component = script.GetComponent(ScriptComponent) orelse return;
    const instance = InstanceOf(component) orelse return;
    KeepOld(ScriptComponent, script);
    for (instance.mInfo.Fields()) |field| {
        if (field.mKind != kind or !std.mem.eql(u8, field.Name(), name)) continue;
        const data = instance.mData;
        switch (kind) {
            .Enum => return SetEnumIndex(field, data, ValueIndex(field, @tagName(value)) orelse return error.NoSuchValue),
            .Bits => {
                if (field.mCount != T.bit_length) continue;
                for (0..T.bit_length) |bit| SetBit(field, data, bit, value.isSet(bit));
            },
            .EnumSet => {
                //every name checked before any bit is set, so a wrong one changes nothing
                var keys = value.iterator();
                while (keys.next()) |key| _ = ValueIndex(field, @tagName(key)) orelse return error.NoSuchValue;
                ClearBits(field, data);
                keys = value.iterator();
                while (keys.next()) |key| SetBit(field, data, ValueIndex(field, @tagName(key)).?, true);
            },
            .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => {
                const file_ref = At(T, data, field);
                value.Retain();
                file_ref.Release();
                file_ref.* = value;
            },
            //set by code, so it no longer wants what it was saved with
            .Entity, .Scene, .Player, .GameContext => {
                At(T, data, field).* = value;
                script.GetComponentMut(ScriptComponent).?.RemoveLink(field.Name());
            },
            //only which timer or port: the function it runs is the variable's own, and the same for any value
            .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => {
                At(T.Object, data, field).* = value.mObject;
                script.GetComponentMut(ScriptComponent).?.RemoveLink(field.Name());
            },
            else => At(T, data, field).* = value,
        }
        return;
    }
    return error.NoSuchVariable;
}

/// The variable `field` of `instance`, as a T: an object variable or a timer link as its object type
pub fn VariableAt(comptime T: type, instance: Instance, field: FieldDesc) *T {
    return At(T, instance.mData, field);
}

/// The variable `field` in `data`, as a T
fn At(comptime T: type, data: *anyopaque, field: FieldDesc) *T {
    return @ptrCast(@alignCast(@as([*]u8, @ptrCast(data)) + field.mOffset));
}

/// Writes the variables of `component`'s `instance` as a JSON object, by name. An object variable is written as its
/// object's UUID, or the one it is waiting for, and left out when it is empty (or points at something with no UUID, which
/// could not be found again). A hidden variable (FieldDesc.IsHidden) is never written
pub fn Write(component: anytype, instance: Instance, jw: anytype) !void {
    const info = instance.mInfo;
    const data = instance.mData;
    try jw.beginObject();
    for (info.Fields()) |field| {
        if (field.IsHidden()) continue;
        switch (field.mKind) {
            .F32 => try WriteField(jw, field, At(f32, data, field).*),
            .I32 => try WriteField(jw, field, At(i32, data, field).*),
            .U32 => try WriteField(jw, field, At(u32, data, field).*),
            .Bool => try WriteField(jw, field, At(bool, data, field).*),
            .Enum => {
                const index = EnumIndex(field, data);
                if (index < field.mCount) try WriteField(jw, field, field.ValueName(index));
            },
            //the bits that are set: an enum set's by name, the others' by number. A collision layer's name can be changed
            //in the editor, so its number is what it is
            .Bits, .EnumSet, .CollisionMask => {
                try jw.objectField(field.Name());
                try jw.beginArray();
                for (0..field.mCount) |bit| {
                    if (!IsBitSet(field, data, bit)) continue;
                    if (field.mKind == .EnumSet) try jw.write(field.ValueName(bit)) else try jw.write(bit);
                }
                try jw.endArray();
            },
            .Vec2 => {
                const v = At(Vec2, data, field).*;
                try WriteField(jw, field, [2]f32{ v.x, v.y });
            },
            .Vec3 => {
                const v = At(Vec3, data, field).*;
                try WriteField(jw, field, [3]f32{ v.x, v.y, v.z });
            },
            .Vec4 => {
                const v = At(Vec4, data, field).*;
                try WriteField(jw, field, [4]f32{ v.x, v.y, v.z, v.w });
            },
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| {
                const object = At(kind.ObjectType(), data, field).*;
                if (ObjectLink.WantedNow(object, component.GetLink(field.Name()))) |uuid| try WriteField(jw, field, uuid);
            },
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| {
                const file_ref = At(kind.FileVarType(), data, field).*;
                if (file_ref.IsSet()) try WriteField(jw, field, file_ref);
            },
            //its timer only lives while the game runs
            .CodeTimer => {},
        }
    }
    try jw.endObject();
}

fn WriteField(jw: anytype, field: FieldDesc, value: anytype) !void {
    try jw.objectField(field.Name());
    try jw.write(value);
}

/// Sets the variables of `script` (a script child, any of the four object types) from `values`, a JSON object Write
/// made. A variable that isn't in it, or is of another kind there (the script was changed since), keeps what it has.
/// An object variable waits for its object, see Relink. An object file's object is set once it is loaded, see ResolveObjectFile
pub fn Read(engine_context: *EngineContext, script: anytype, values: std.json.Value) !void {
    try ReadInto(ScriptComponent, engine_context, script, values);
}

/// Read for the variables `Holder` (ScriptComponent or DataComponent) of `script` holds: a script child's, or an
/// object's data fields
pub fn ReadInto(comptime Holder: type, engine_context: *EngineContext, script: anytype, values: std.json.Value) !void {
    const component = script.GetComponentMut(Holder) orelse return;
    const instance = InstanceOf(component) orelse return;
    if (values != .object) return;
    for (instance.mInfo.Fields(), 0..) |field, index| {
        //never saved: one in the file is from before it was hidden
        if (field.IsHidden()) continue;
        const value = values.object.get(field.Name()) orelse continue;
        const data = instance.mData;
        switch (field.mKind) {
            .F32 => At(f32, data, field).* = Float(value) orelse continue,
            .I32 => At(i32, data, field).* = std.math.lossyCast(i32, Float(value) orelse continue),
            .U32 => At(u32, data, field).* = std.math.lossyCast(u32, Float(value) orelse continue),
            .Bool => At(bool, data, field).* = if (value == .bool) value.bool else continue,
            .Enum => {
                if (value != .string) continue;
                SetEnumIndex(field, data, ValueIndex(field, value.string) orelse continue);
            },
            //a bit number past the variable's bits, or a name its enum no longer has, is left out
            .Bits, .EnumSet, .CollisionMask => {
                if (value != .array) continue;
                ClearBits(field, data);
                for (value.array.items) |item| {
                    const bit = if (field.mKind == .EnumSet) switch (item) {
                        .string => |item_name| ValueIndex(field, item_name) orelse continue,
                        else => continue,
                    } else switch (item) {
                        .integer => |n| if (n >= 0 and n < field.mCount) @as(usize, @intCast(n)) else continue,
                        else => continue,
                    };
                    SetBit(field, data, bit, true);
                }
            },
            .Vec2 => {
                const n = Floats(2, value) orelse continue;
                At(Vec2, data, field).* = .{ .x = n[0], .y = n[1] };
            },
            .Vec3 => {
                const n = Floats(3, value) orelse continue;
                At(Vec3, data, field).* = .{ .x = n[0], .y = n[1], .z = n[2] };
            },
            .Vec4 => {
                const n = Floats(4, value) orelse continue;
                At(Vec4, data, field).* = .{ .x = n[0], .y = n[1], .z = n[2], .w = n[3] };
            },
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| {
                const uuid = UUIDOf(value) orelse continue;
                try component.SetLink(script.KeepFor(Holder), field.Name(), uuid);
                At(kind.ObjectType(), data, field).* = ObjectLink.Waiting(kind.ObjectType(), script.mManager);
            },
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| {
                if (value != .object) continue;
                try At(kind.FileVarType(), data, field).ReadFile(engine_context, value);
                //a template holds no object of its own
                if (comptime !ObjectFile.IsObjectFile(kind.FileVarType())) continue;
                const uuid = UUIDOf(value.object.get("Object") orelse continue) orelse continue;
                try engine_context.mSerializer.AddResolveReq(engine_context.Keep(), .{
                    .Requester = Serializer.Requester.Init(script),
                    .UUID = uuid,
                    .Resolve = ResolveObjectFileFor(Holder),
                    .Field = @intCast(index),
                });
            },
            .CodeTimer => {},
        }
    }
}

/// Read, or for a script that is still compiling or doesn't compile, has `values` wait for it (WaitingValues)
pub fn ReadOrWait(engine_context: *EngineContext, script: anytype, values: std.json.Value) !void {
    const component = script.GetComponentMut(ScriptComponent) orelse return;
    if (InstanceOf(component) != null) return try Read(engine_context, script, values);
    try component.mWaiting.Set(script.KeepFor(ScriptComponent), values);
}

/// Sets the variables of `script`'s `Holder` (ScriptComponent or DataComponent) that has just got them from the values
/// waiting for it, if any are. In a copy, an object variable that pointed at an entity copied along with it points at that
/// entity's copy. Its other object variables wait for their objects as after any Read
pub fn TakeWaiting(comptime Holder: type, engine_context: *EngineContext, script: anytype) !void {
    const holding = script.GetComponentMut(Holder) orelse return;
    if (!holding.mWaiting.IsSet() or InstanceOf(holding) == null) return;
    var waiting = holding.mWaiting;
    holding.mWaiting = .{};
    defer waiting.Deinit(script.KeepFor(Holder));
    try ReadInto(Holder, engine_context, script, try waiting.Parse(engine_context.Scratch()));

    const component = script.GetComponentMut(Holder).?;
    //what is loaded already, last, so whatever copies the script next copies it pointing at its objects
    defer RelinkOne(component);
    if (waiting.mCopies.items.len == 0) return;
    const instance = InstanceOf(component).?;
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .Entity, .EntityTimerLink, .EntityActionLink => |kind| {
                const uuid = component.GetLink(field.Name()) orelse continue;
                const copy = Entity{ .mID = waiting.CopyOf(uuid) orelse continue, .mManager = script.mManager };
                component.RemoveLink(field.Name());
                if (!copy.IsActive()) continue;
                At(kind.ObjectType(), instance.mData, field).* = copy;
                if (copy.GetComponent(UUIDComponent)) |own| try component.SetLink(script.KeepFor(Holder), field.Name(), own.ID);
            },
            else => {},
        }
    }
}

/// Links every waiting object variable of every script in `world` whose object is loaded now, see ObjectLink.Relink
pub fn Relink(_: *EngineContext, world: *WorldManager) !void {
    const zone = Tracy.ZoneInit("ScriptValues::Relink", @src());
    defer zone.Deinit();

    inline for (.{ Entity, Scene, Player, GameContext }) |ObjectType| {
        inline for (.{ ScriptComponent, DataComponent }) |Holder| try RelinkHeld(Holder, world, ObjectType);
    }
}

fn RelinkHeld(comptime Holder: type, world: *WorldManager, comptime ObjectType: type) !void {
    const manager = world.GetManager(ObjectType);
    const script_ids = try manager.GetGroup(world.Scratch(), GroupQuery{ .Component = Holder });
    for (script_ids.items) |script_id| {
        const component = manager.GetComponent(Holder, script_id) orelse continue;
        if (component.mLinks.items.len == 0) continue;
        KeepOld(Holder, ObjectType{ .mID = script_id, .mManager = world });
        RelinkOne(component);
    }
}

fn RelinkOne(component: anytype) void {
    if (component.mLinks.items.len == 0) return;
    const instance = InstanceOf(component) orelse return;
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| {
                ObjectLink.Relink(At(kind.ObjectType(), instance.mData, field), component.GetLink(field.Name()));
            },
            else => {},
        }
    }
}

/// Makes what `script`'s object variables want match what they point at, after one is edited, see ObjectLink.WantedNow
pub fn SyncLinks(script: anytype) !void {
    try SyncLinksIn(ScriptComponent, script);
}

/// SyncLinks for the variables `Holder` (ScriptComponent or DataComponent) of `script` holds
pub fn SyncLinksIn(comptime Holder: type, script: anytype) !void {
    const component = script.GetComponentMut(Holder) orelse return;
    const instance = InstanceOf(component) orelse return;
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| {
                const object = At(kind.ObjectType(), instance.mData, field).*;
                if (ObjectLink.WantedNow(object, component.GetLink(field.Name()))) |uuid| {
                    try component.SetLink(script.KeepFor(Holder), field.Name(), uuid);
                } else {
                    component.RemoveLink(field.Name());
                }
            },
            else => {},
        }
    }
}

/// Points object file variable number `field_index` of `requester`'s script (or data fields, for a DataComponent) at the
/// object with UUID `uuid` in its world, false if that isn't loaded yet
fn ResolveObjectFileFor(comptime Holder: type) *const fn (Serializer.Requester, u64, u32) bool {
    return &struct {
        fn Resolve(requester: Serializer.Requester, uuid: u64, field_index: u32) bool {
            return ResolveObjectFile(Holder, requester, uuid, field_index);
        }
    }.Resolve;
}

fn ResolveObjectFile(comptime Holder: type, requester: Serializer.Requester, uuid: u64, field_index: u32) bool {
    switch (requester) {
        .Bus => return true,
        inline else => |script| {
            //the script may have been removed or broken since the request was made, nothing left to resolve
            const component = script.GetComponent(Holder) orelse return true;
            const instance = InstanceOf(component) orelse return true;
            if (field_index >= instance.mInfo.mFieldCount) return true;
            const field = instance.mInfo.mFields[field_index];
            switch (field.mKind) {
                inline .EntityFile, .SceneFile, .PlayerFile, .GameContextFile => |kind| {
                    const Ref = kind.FileVarType();
                    const object = script.mManager.GetObjectByUUID(Ref.Object, uuid) orelse return false;
                    KeepOld(Holder, script);
                    At(Ref, instance.mData, field).mObject = object;
                },
                else => {},
            }
            return true;
        },
    }
}

/// Gives the script child `to` the variables of `from`, which runs the same script: a copy of an object starting as
/// its template is (ECSObject.Core._CopyObject). Its object variables still point where `from`'s do, see RemapRefs
/// `keep_allocator` is the Keep of the script `to` is on, which frees what it is given
pub fn CopyValues(keep_allocator: std.mem.Allocator, from: *const ScriptComponent, to: *ScriptComponent) !void {
    const source = InstanceOf(from) orelse {
        //still waiting for the script, as the copy is
        const waiting = try from.mWaiting.Clone(keep_allocator);
        to.mWaiting.Deinit(keep_allocator);
        to.mWaiting = waiting;
        return;
    };
    const dest = InstanceOf(to) orelse return;
    if (source.mInfo != dest.mInfo) return;
    const size = source.mInfo.mDataSize;
    ReleaseRefs(dest);
    @memcpy(@as([*]u8, @ptrCast(dest.mData))[0..size], @as([*]const u8, @ptrCast(source.mData))[0..size]);
    RetainRefs(dest);
    try to.CopyLinks(keep_allocator, from);
}

/// Before `script`'s variables, or its data fields (`Holder` is the component that has them), are changed where they are: a
/// Timeline recording its world keeps them as they were. What a script's own functions change is kept by KeepForDiscard
fn KeepOld(comptime Holder: type, script: anytype) void {
    script.mManager.GetManager(@TypeOf(script)).mECSManager.mComponentManager.KeepOld(Holder, script.mID);
}

/// Has the variables of `script`, in `instance`, put back as they are now if `transaction` is dropped: run before a hook, so
/// one that fails leaves its script's variables as it found them, but for which file a file variable has: a script never
/// assigns one. If it is kept, a Timeline recording
/// the script's world has them as they are now
pub fn KeepForDiscard(transaction: *Transaction, script: anytype, instance: Instance) !void {
    const size = instance.mInfo.mDataSize;
    if (size == 0) return;
    const saved = try transaction.Dupe(BytesOf(instance));
    try transaction.OnDiscard(SavedValues{ .mInstance = instance, .mBytes = saved }, SavedValues.PutBack);

    const ecs = &script.mManager.GetManager(@TypeOf(script)).mECSManager;
    if (!ecs.mComponentManager.IsRecorded(ScriptComponent)) return;
    const Changed = ChangedValues(@TypeOf(script));
    try transaction.BeforeCommit(Changed{ .mScript = script, .mInstance = instance, .mBytes = saved }, Changed.Keep);
}

/// A script's variables as they were before one of its functions, which is kept (KeepForDiscard). Hooks run on several
/// threads and write straight into them, so what they were is only given to the Timeline here, on the main thread
fn ChangedValues(comptime ObjectType: type) type {
    return struct {
        mScript: ObjectType,
        mInstance: Instance,
        mBytes: []u8,

        fn Keep(_: *EngineContext, self: *@This()) void {
            const now = BytesOf(self.mInstance);
            if (std.mem.eql(u8, now, self.mBytes) or !self.mScript.IsActive()) return;
            //the Timeline copies what is there: so that is what was, for a moment
            SwapSlices(now, self.mBytes);
            KeepOld(ScriptComponent, self.mScript);
            SwapSlices(now, self.mBytes);
        }
    };
}

fn BytesOf(instance: Instance) []u8 {
    return @as([*]u8, @ptrCast(instance.mData))[0..instance.mInfo.mDataSize];
}

fn SwapSlices(a: []u8, b: []u8) void {
    for (a, b) |*a_byte, *b_byte| std.mem.swap(u8, a_byte, b_byte);
}

/// Swaps two instances' variables, the references their file variables hold with them. Both of the same build
pub fn SwapBytes(a: Instance, b: Instance) void {
    std.debug.assert(a.mInfo == b.mInfo);
    SwapSlices(BytesOf(a), BytesOf(b));
}

/// Whether two instances have the same variables, or there is neither
pub fn IsSame(a: ?Instance, b: ?Instance) bool {
    if (a == null or b == null) return a == null and b == null;
    if (a.?.mInfo != b.?.mInfo) return false;
    //by the variables: what is between them in memory means nothing
    for (a.?.mInfo.Fields()) |field| {
        if (!std.mem.eql(u8, BytesOf(a.?)[field.mOffset..][0..field.mSize], BytesOf(b.?)[field.mOffset..][0..field.mSize])) return false;
    }
    return true;
}

/// An instance's variables as they were before a hook (KeepForDiscard)
const SavedValues = struct {
    mInstance: Instance,
    mBytes: []const u8,

    fn PutBack(_: *EngineContext, self: *SavedValues) void {
        const data: [*]u8 = @ptrCast(self.mInstance.mData);
        for (self.mInstance.mInfo.Fields()) |field| {
            switch (field.mKind) {
                .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .Texture, .Audio => continue,
                //its file as it is, and the object it had
                inline .EntityFile, .SceneFile, .PlayerFile, .GameContextFile => |kind| {
                    const Ref = kind.FileVarType();
                    var before: Ref = undefined;
                    @memcpy(std.mem.asBytes(&before), self.mBytes[field.mOffset..][0..@sizeOf(Ref)]);
                    At(Ref, self.mInstance.mData, field).mObject = before.mObject;
                    continue;
                },
                else => {},
            }
            @memcpy(data[field.mOffset..][0..field.mSize], self.mBytes[field.mOffset..][0..field.mSize]);
        }
    }
};

/// Takes a reference for every file variable in `instance`: for variables just copied from another instance byte for byte
pub fn RetainRefs(instance: Instance) void {
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| At(kind.FileVarType(), instance.mData, field).Retain(),
            else => {},
        }
    }
}

/// Gives back the reference of every file variable in `instance`: for variables about to be freed or overwritten
pub fn ReleaseRefs(instance: Instance) void {
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| At(kind.FileVarType(), instance.mData, field).Release(),
            else => {},
        }
    }
}

/// Points every object variable at `world`: for a copy of a whole world, where ids carry over (WorldManager.Copy)
pub fn Retarget(instance: Instance, world: *WorldManager) void {
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| At(kind.ObjectType(), instance.mData, field).mManager = world,
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| At(kind.FileVarType(), instance.mData, field).Retarget(world),
            //the copy starts with no timers from code (WorldManager.Copy)
            .CodeTimer => At(CodeTimer, instance.mData, field).Invalidate(),
            else => {},
        }
    }
}

/// For a copy of an object put in `world` (a template's copy, a duplicate): an entity variable pointing into what was
/// copied points at its copy instead, one pointing elsewhere in `world` stays, and one pointing into another world (a
/// template's own) is cleared
pub fn RemapRefs(instance: Instance, ref_map: *const RefMap, world: *WorldManager) void {
    for (instance.mInfo.Fields()) |field| {
        switch (field.mKind) {
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| RemapObject(At(kind.ObjectType(), instance.mData, field), ref_map, world),
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| At(kind.FileVarType(), instance.mData, field).RemapRefs(ref_map, world),
            //the timer is the original's: a copy hasn't started one
            .CodeTimer => At(CodeTimer, instance.mData, field).Invalidate(),
            else => {},
        }
    }
}

/// Copies variables from an old build's instance into a new build's, by name: one that is still there with the same
/// kind keeps its value (an enum by its value's name, an enum set by its values' names, a bit set by its bits' numbers),
/// anything else keeps the new build's default. A file variable's reference moves with it, see ReleaseDropped
pub fn CarryOver(old_info: *const ScriptInfo, old_data: *anyopaque, new_info: *const ScriptInfo, new_data: *anyopaque) void {
    for (new_info.Fields()) |new_field| {
        const old_field = for (old_info.Fields()) |old_field| {
            if (std.mem.eql(u8, old_field.Name(), new_field.Name())) break old_field;
        } else continue;
        if (old_field.mKind != new_field.mKind) continue;

        switch (new_field.mKind) {
            .Enum => {
                const old_index = EnumIndex(old_field, old_data);
                if (old_index >= old_field.mCount) continue;
                SetEnumIndex(new_field, new_data, ValueIndex(new_field, old_field.ValueName(old_index)) orelse continue);
                continue;
            },
            .Bits, .CollisionMask => {
                ClearBits(new_field, new_data);
                for (0..@min(old_field.mCount, new_field.mCount)) |bit| SetBit(new_field, new_data, bit, IsBitSet(old_field, old_data, bit));
                continue;
            },
            .EnumSet => {
                ClearBits(new_field, new_data);
                for (0..old_field.mCount) |old_bit| {
                    if (!IsBitSet(old_field, old_data, old_bit)) continue;
                    SetBit(new_field, new_data, ValueIndex(new_field, old_field.ValueName(old_bit)) orelse continue, true);
                }
                continue;
            },
            else => {},
        }
        if (old_field.mSize != new_field.mSize) continue;
        const from = @as([*]const u8, @ptrCast(old_data)) + old_field.mOffset;
        const to = @as([*]u8, @ptrCast(new_data)) + new_field.mOffset;
        @memcpy(to[0..new_field.mSize], from[0..new_field.mSize]);
    }
}

/// Once a new build has taken over an old build's instance: gives back the reference of every file variable CarryOver didn't
/// move to the new build, because it is gone or isn't the same kind of variable any more
pub fn ReleaseDropped(old_info: *const ScriptInfo, old_data: *anyopaque, new_info: *const ScriptInfo) void {
    for (old_info.Fields()) |old_field| {
        switch (old_field.mKind) {
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| {
                const carried = for (new_info.Fields()) |new_field| {
                    if (!std.mem.eql(u8, old_field.Name(), new_field.Name())) continue;
                    break new_field.mKind == old_field.mKind and new_field.mSize == old_field.mSize;
                } else false;
                if (!carried) At(kind.FileVarType(), old_data, old_field).Release();
            },
            else => {},
        }
    }
}

/// The rows that edit `script`'s variables (a script child, any of the four object types), under `parent`. `root` is
/// what is built again when a field that rebuilds is edited (see Inspector.Builder). Nothing for a script with no
/// variables, or that never loaded, and nothing for a hidden variable (FieldDesc.IsHidden)
pub fn BuildFields(engine_context: *EngineContext, parent: Entity, root: Entity, script: anytype) !void {
    try BuildFieldsFor(ScriptComponent, engine_context, parent, root, script);
}

/// BuildFields for the variables `Holder` (ScriptComponent or DataComponent) of `script` holds
pub fn BuildFieldsFor(comptime Holder: type, engine_context: *EngineContext, parent: Entity, root: Entity, script: anytype) !void {
    const component = script.GetComponent(Holder) orelse return;
    const instance = InstanceOf(component) orelse return;
    const info = instance.mInfo;
    if (info.mFieldCount == 0) return;

    //the rows are measured from a copy, as RenderComponent does: building them can't move it
    const scratch_allocator = engine_context.Scratch();
    const copy = try scratch_allocator.alignedAlloc(u8, .@"16", info.mDataSize);
    @memcpy(copy, @as([*]const u8, @ptrCast(instance.mData))[0..info.mDataSize]);
    const data: *anyopaque = @ptrCast(copy.ptr);

    var builder = Inspector.Builder{
        .mEngineContext = engine_context,
        .mParent = parent,
        .mRoot = root,
        .mObject = Inspector.ObjectRef.Of(script),
        .mBase = @intFromPtr(copy.ptr),
        .mResolve = ResolveFor(Holder, @TypeOf(script)),
        .mKeepOf = Inspector.KeepOfFor(@TypeOf(script), Holder),
        .mAfterEdit = AfterEditFor(Holder, @TypeOf(script)),
    };
    for (info.Fields()) |field| {
        if (field.IsHidden()) continue;
        const label = Label(field.Name());
        switch (field.mKind) {
            .F32 => try builder.Float(At(f32, data, field), label, .{}),
            .I32 => try builder.Int(At(i32, data, field), label, .{}),
            .U32 => try builder.UInt(At(u32, data, field), label, .{}),
            .Bool => try builder.Bool(At(bool, data, field), label, .{}),
            .Enum => {
                const choices = try scratch_allocator.alloc([]const u8, field.mCount);
                for (choices, 0..) |*choice, i| choice.* = field.ValueName(i);
                const field_ptr: *u8 = @ptrCast(@as([*]u8, @ptrCast(data)) + field.mOffset);
                try builder.Choice(field_ptr, label, choices, EnumAccess(field.mSize), .{});
            },
            .Bits => try builder.BitFlags(@as([*]u8, @ptrCast(data)) + field.mOffset, field.mCount, label, .{}),
            .EnumSet => {
                const names = try scratch_allocator.alloc([]const u8, field.mCount);
                for (names, 0..) |*name, i| name.* = field.ValueName(i);
                try builder.BitFlags(@as([*]u8, @ptrCast(data)) + field.mOffset, field.mCount, label, .{ .Names = names });
            },
            .CollisionMask => {
                const layers = &engine_context.mCollisionLayers;
                const names = try scratch_allocator.alloc([]const u8, field.mCount);
                for (names, 0..) |*name, layer| name.* = layers.GetName(layer);
                try builder.BitFlags(@as([*]u8, @ptrCast(data)) + field.mOffset, field.mCount, label, .{ .Names = names });
            },
            .Vec2 => try builder.Vec2Field(At(Vec2, data, field), label, .{}),
            .Vec3 => try builder.Vec3Field(At(Vec3, data, field), label, .{}),
            .Vec4 => try builder.Vec4Field(At(Vec4, data, field), label, .{}),
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| _ = try builder.Ref(At(kind.ObjectType(), data, field), label, .{}),
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| try builder.Struct(At(kind.FileVarType(), data, field), label),
            .CodeTimer => {},
        }
    }
}

/// A variable's name as it is shown: mSpeed as Speed
fn Label(name: []const u8) []const u8 {
    if (name.len > 1 and name[0] == 'm' and std.ascii.isUpper(name[1])) return name[1..];
    return name;
}

/// Finds a script child's variables again, for the rows that edit them: null once it, its script or its instance has gone.
/// Inside a transaction (an edit being recorded for undo) what they are now is written down first, as GetComponentMut
/// copies a component before it is changed (Transaction.NoteScriptValues). A DataComponent's fields need nothing written
/// down: GetComponentMut copies the component, and its Clone copies the fields into an instance of their own, which the
/// edit goes into
fn ResolveFor(comptime Holder: type, comptime object_type: type) *const fn (Inspector.ObjectRef) ?*anyopaque {
    return &struct {
        fn Resolve(object: Inspector.ObjectRef) ?*anyopaque {
            const script = @field(object, @tagName(ScriptABI.OwnerKind.Of(object_type)));
            if (!script.IsActive()) return null;
            if (Holder == DataComponent) {
                const component = script.GetComponentMut(DataComponent) orelse return null;
                return (InstanceOf(component) orelse return null).mData;
            }
            const instance = ForEdit(script) orelse return null;
            return instance.mData;
        }
    }.Resolve;
}

/// `script`'s variables, about to be changed by an edit: inside a transaction what they are now is written down first
/// (Transaction.NoteScriptValues), for undo. Null for a script with none
pub fn ForEdit(script: anytype) ?Instance {
    const component = script.GetComponent(ScriptComponent) orelse return null;
    const instance = InstanceOf(component) orelse return null;
    NoteForTransaction(script, instance);
    KeepOld(ScriptComponent, script);
    return instance;
}

// writes down `script`'s variables in the open transaction, if there is one. Can't stop the edit: a failure is logged
fn NoteForTransaction(script: anytype, instance: Instance) void {
    const ecs = &script.mManager.GetManager(@TypeOf(script)).mECSManager;
    const transaction = ecs.OpenTransaction() orelse return;
    const bytes = @as([*]const u8, @ptrCast(instance.mData))[0..instance.mInfo.mDataSize];
    transaction.NoteScriptValues(ecs, script.mID, bytes) catch |err| {
        std.log.err("A script variable's edit couldn't be written down for undo: {s}", .{@errorName(err)});
    };
}

/// Sets the variables of `script` the way Read does, and empties every object and file variable `values` leaves out,
/// which is how Write leaves out an empty one: puts back variables Write wrote, as undo does
pub fn Restore(engine_context: *EngineContext, script: anytype, values: std.json.Value) !void {
    const component = script.GetComponentMut(ScriptComponent) orelse return;
    const instance = InstanceOf(component) orelse return try ReadOrWait(engine_context, script, values);
    const data = instance.mData;
    for (instance.mInfo.Fields()) |field| {
        if (field.IsHidden()) continue;
        if (values == .object and values.object.get(field.Name()) != null) continue;
        switch (field.mKind) {
            inline .Entity, .Scene, .Player, .GameContext, .EntityTimerLink, .SceneTimerLink, .PlayerTimerLink, .GameContextTimerLink, .EntityActionLink, .SceneActionLink, .PlayerActionLink, .GameContextActionLink => |kind| {
                const T = kind.ObjectType();
                At(T, data, field).* = .{ .mID = T.NullObject, .mManager = script.mManager };
                component.RemoveLink(field.Name());
            },
            inline .EntityTmpl, .SceneTmpl, .PlayerTmpl, .GameContextTmpl, .EntityFile, .SceneFile, .PlayerFile, .GameContextFile, .Texture, .Audio => |kind| {
                const file_ref = At(kind.FileVarType(), data, field);
                file_ref.Release();
                file_ref.* = .{};
            },
            else => {},
        }
    }
    try Read(engine_context, script, values);
}

/// A script's variables only matter to the script, all that has to catch up when one is edited is what it wants
fn AfterEditFor(comptime Holder: type, comptime object_type: type) *const fn (*EngineContext, Inspector.ObjectRef) anyerror!bool {
    return &struct {
        fn AfterEdit(_: *EngineContext, object: Inspector.ObjectRef) anyerror!bool {
            try SyncLinksIn(Holder, @field(object, @tagName(ScriptABI.OwnerKind.Of(object_type))));
            return false;
        }
    }.AfterEdit;
}

/// An enum variable `size` bytes big, as the index of its value (its values are numbered 0, 1, 2... in order)
fn EnumAccess(size: u32) *const Inspector.Access {
    return switch (size) {
        1 => EnumAccessOf(u8),
        2 => EnumAccessOf(u16),
        else => EnumAccessOf(u32),
    };
}

fn EnumAccessOf(comptime Int: type) *const Inspector.Access {
    return &struct {
        const access = Inspector.Access{ .Read = ReadChoice, .Write = WriteChoice };

        fn ReadChoice(field: *anyopaque) Inspector.Value {
            return .{ .Choice = @as(*Int, @ptrCast(@alignCast(field))).* };
        }

        fn WriteChoice(_: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Inspector.Value) anyerror!void {
            if (written != .Choice) return;
            @as(*Int, @ptrCast(@alignCast(field))).* = @intCast(written.Choice);
        }
    }.access;
}

/// Which of an enum variable's values it has. Only the bits its values need are read: an enum with a 1 bit tag is kept
/// in a byte whose other bits mean nothing
fn EnumIndex(field: FieldDesc, data: *anyopaque) usize {
    const bytes = @as([*]const u8, @ptrCast(data)) + field.mOffset;
    var raw: u32 = 0;
    for (0..field.mSize) |i| raw |= @as(u32, bytes[i]) << @intCast(i * 8);
    const bits = std.math.log2_int_ceil(u32, @max(field.mCount, 1));
    const mask: u32 = if (bits >= 32) std.math.maxInt(u32) else (@as(u32, 1) << @intCast(bits)) - 1;
    return raw & mask;
}

fn SetEnumIndex(field: FieldDesc, data: *anyopaque, index: usize) void {
    const bytes = @as([*]u8, @ptrCast(data)) + field.mOffset;
    const value: u32 = @intCast(index);
    for (0..field.mSize) |i| bytes[i] = @truncate(value >> @intCast(i * 8));
}

/// Where the value called `name` is among an enum's values or an enum set's bits, null if it has none of that name
fn ValueIndex(field: FieldDesc, name: []const u8) ?usize {
    for (0..field.mCount) |i| {
        if (std.mem.eql(u8, field.ValueName(i), name)) return i;
    }
    return null;
}

//a Bits or EnumSet variable's bits are an integer, lowest bit first, so on a little endian machine bit i is in byte i / 8
comptime {
    std.debug.assert(@import("builtin").cpu.arch.endian() == .little);
}

fn IsBitSet(field: FieldDesc, data: *anyopaque, bit: usize) bool {
    const bytes = @as([*]const u8, @ptrCast(data)) + field.mOffset;
    return bytes[bit / 8] & (@as(u8, 1) << @intCast(bit % 8)) != 0;
}

fn SetBit(field: FieldDesc, data: *anyopaque, bit: usize, on: bool) void {
    const bytes = @as([*]u8, @ptrCast(data)) + field.mOffset;
    const mask = @as(u8, 1) << @intCast(bit % 8);
    if (on) bytes[bit / 8] |= mask else bytes[bit / 8] &= ~mask;
}

fn ClearBits(field: FieldDesc, data: *anyopaque) void {
    const bytes = @as([*]u8, @ptrCast(data)) + field.mOffset;
    @memset(bytes[0..field.mSize], 0);
}

fn Float(value: std.json.Value) ?f32 {
    return switch (value) {
        .float => |f| @floatCast(f),
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}

fn Floats(comptime n: usize, value: std.json.Value) ?[n]f32 {
    if (value != .array or value.array.items.len != n) return null;
    var floats: [n]f32 = undefined;
    for (value.array.items, 0..) |item, i| floats[i] = Float(item) orelse return null;
    return floats;
}

/// A UUID as JSON has it: a u64 too big for an i64 comes as a number string
const UUIDOf = WaitingValues.UUIDOf;
