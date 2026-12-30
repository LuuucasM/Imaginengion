const std = @import("std");

const EngineContext = @import("../Core/EngineContext.zig");
const InputEnums = @import("../Inputs/InputEnums.zig");
const Vec2 = @import("../Math/MathTypes.zig").Vec2;
const Tracy = @import("../Core/Tracy.zig");

const AManager = @import("../ECSManagers/AManager.zig");
const EManager = @import("../ECSManagers/EManager.zig");
const GCManager = @import("../ECSManagers/GCManager.zig");
const PManager = @import("../ECSManagers/PManager.zig");
const SManager = @import("../ECSManagers/SManager.zig");

const AssetHandle = @import("AssetHandle.zig");
const Entity = @import("Entity.zig");
const GameContext = @import("GameContext.zig");
const Player = @import("Player.zig");
const Scene = @import("Scene.zig");
const Voice = @import("Voice.zig");
const Bus = @import("Bus.zig");
const UIElement = @import("UIElement.zig");
const UIManager = @import("../UI/UIManager.zig");
const WorldManager = @import("../Core/WorldManager.zig");

const AComponents = @import("../ECSComponents/AComponents.zig");
const EComponents = @import("../ECSComponents/EComponents.zig");
const GCComponents = @import("../ECSComponents/GCComponents.zig");
const PComponents = @import("../ECSComponents/PComponents.zig");
const SComponents = @import("../ECSComponents/SComponents.zig");
const VComponents = @import("../ECSComponents/VComponents.zig");
const UIComponents = @import("../ECSComponents/UIComponents.zig");

const UUIDComponent = @import("../ECSComponents/Shared/UUIDComponent.zig");
const NameComponent = @import("../ECSComponents/Shared/NameComponent.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const DataComponent = @import("../ECSComponents/Shared/DataComponent.zig");
const ScriptExport = @import("../Scripts/ScriptExport.zig");
const TmplRefComponent = @import("../ECSComponents/Shared/TmplRefComponent.zig");
const AudioComponent = @import("../ECSComponents/Shared/AudioComponent.zig");
const EntitySceneComponent = EComponents.EntitySceneComponent;

const ScriptAsset = AComponents.ScriptAsset;

const BuiltinComponents = @import("../ECS/Components.zig");
const ParentComponent = @import("../ECS/Components.zig").ParentComponent;
const ChildComponent = @import("../ECS/Components.zig").ChildComponent;
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const TextSerializer = @import("../Serializer/TextSerializer.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const ScriptValues = @import("../Scripts/ScriptValues.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const ScriptABI = @import("../Scripts/ScriptABI.zig");
const CodeTimerFns = @import("../Scripts/CodeTimerFns.zig");
const CodeTimers = @import("../Core/CodeTimers.zig");
const CodeTimer = @import("CodeTimer.zig");

/// Template object -> its copy, built by Fill while it copies a template, so that a copied component pointing at
/// another object inside the template can be pointed at that object's copy afterwards (a component's RemapRefs).
/// Only entities for now: nothing a template is loaded with references any other kind of object yet.
pub const RefMap = struct {
    mEntities: std.AutoHashMapUnmanaged(Entity.Type, Entity) = .empty,
    /// The same copies by the UUID of what each is a copy of, for a script's saved values that are still waiting for it
    /// (WaitingValues)
    mByUUID: std.AutoHashMapUnmanaged(u64, Entity) = .empty,

    /// The copy of the template entity `tmpl_entity` points at, or null if that is not part of the template.
    /// Looked up by id alone: AddComponent has already moved the reference into the copy's world by now
    pub fn Get(self: *const RefMap, tmpl_entity: Entity) ?Entity {
        if (!tmpl_entity.IsIDValid()) return null;
        return self.mEntities.get(tmpl_entity.mID);
    }
};

/// What a copy made by Core._CopyObject gets for a UUID
const CopyUUIDs = enum { None, Fresh };

/// The templates a Fill is inside of, outermost first: the chain of copies of other templates it followed to get
/// where it is. Filling a template already on it would never end
const TmplPath = std.ArrayList(AssetHandle.Type);

pub fn Core(comptime Self: type) type {
    return struct {
        comptime {
            _ValidateObject(Self);
        }

        pub const ChildType = @import("../ECS/ECSManager.zig").ChildType;
        pub const Iterator = struct {
            pub const IterType = enum {
                Child,
                Script,
            };
            _CurrentEntity: Self,
            _FirstID: Self.Type,
            _IsFirst: bool = true,

            pub fn next(self: *Iterator) ?Self {
                if (self._CurrentEntity.mID == Self.NullObject) return null;

                if (self._IsFirst) {
                    @branchHint(.cold);
                    self._IsFirst = false;
                } else {
                    if (self._CurrentEntity.mID == self._FirstID) return null;
                }

                const current = self._CurrentEntity;

                const child_component = GetComponent(current, ChildComponent(Self.Type)).?;

                self._CurrentEntity.mID = child_component.mNext;

                return current;
            }
        };
        pub const UUIDType = u64;
        pub const IDType = u32;

        pub fn AddComponent(self: Self, engine_context: *EngineContext, new_component: anytype) !*@TypeOf(new_component) {
            const component_type = @TypeOf(new_component);
            const type_info = @typeInfo(component_type);
            var component = new_component;
            _ValidateComponent(Self, component_type);
            if (component_type == ScriptComponent) @compileError(std.fmt.comptimePrint("Use AddScript instead of AddComponent for {s}", .{@typeName(Self)}));

            inline for (type_info.@"struct".field_types, type_info.@"struct".field_names) |field_type, field_name| {
                if (field_type == AssetHandle) {
                    @field(component, field_name).mManager = &engine_context.mAssetManager;
                } else if (field_type == Bus) {
                    @field(component, field_name).mManager = &engine_context.mAudioManager;
                } else if (comptime @FieldType(Self, "mManager") == *WorldManager and (field_type == Entity or
                    field_type == GameContext or
                    field_type == Player or
                    field_type == Scene))
                {
                    //only an object in a world can point its handles at its own world. An element's owner is set
                    //by the UIManager instead
                    @field(component, field_name).mManager = self.mManager;
                }
            }

            //the manager's AddComponent is what tags a new TransformComponent dirty, because that
            //is the one layer every route reaches (this one, and the ApplyConfig used by
            //CreateObj/CreateChild, which never comes through here)
            if (Self == Entity) {
                return try self.mManager.mEManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == GameContext) {
                return try self.mManager.mGCManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == Player) {
                return try self.mManager.mPManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == Scene) {
                return try self.mManager.mSManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == Bus or Self == UIElement) {
                return try self.mManager.AddComponent(engine_context, self.mID, component);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }
        pub fn RemoveComponent(self: Self, engine_context: *EngineContext, comptime component_type: type) !void {
            _ValidateComponent(Self, component_type);
            if (Self == Entity) {
                try self.mManager.mEManager.RemoveComponent(engine_context, self.mID, component_type);
            } else if (Self == GameContext) {
                try self.mManager.mGCManager.RemoveComponent(engine_context, self.mID, component_type);
            } else if (Self == Player) {
                try self.mManager.mPManager.RemoveComponent(engine_context, self.mID, component_type);
            } else if (Self == Scene) {
                try self.mManager.mSManager.RemoveComponent(engine_context, self.mID, component_type);
            } else if (Self == UIElement) {
                try self.mManager.RemoveComponent(engine_context, self.mID, component_type);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        /// RemoveComponent made right away even during a run. See
        /// ECSManager.RemoveComponentSync for when that is safe.
        pub fn RemoveComponentSync(self: Self, engine_context: *EngineContext, comptime component_type: type) !void {
            _ValidateComponent(Self, component_type);
            if (Self == Entity) {
                try self.mManager.mEManager.RemoveComponentSync(engine_context, self.mID, component_type);
            } else if (Self == GameContext) {
                try self.mManager.mGCManager.RemoveComponentSync(engine_context, self.mID, component_type);
            } else if (Self == Player) {
                try self.mManager.mPManager.RemoveComponentSync(engine_context, self.mID, component_type);
            } else if (Self == Scene) {
                try self.mManager.mSManager.RemoveComponentSync(engine_context, self.mID, component_type);
            } else if (Self == UIElement) {
                try self.mManager.RemoveComponentSync(engine_context, self.mID, component_type);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        pub fn GetComponent(self: Self, comptime component_type: type) ?*const component_type {
            return _GetComponent(self, component_type, false);
        }

        /// GetComponent for changing it
        pub fn GetComponentMut(self: Self, comptime component_type: type) ?*component_type {
            return _GetComponent(self, component_type, true);
        }

        /// The values of the object's DataComponent as T, the struct of its data file (e.g.
        /// @import("ItemLooks").ItemLooks, or @import("Stats") for one written as the whole file):
        ///     const looks = item.GetData(ItemLooks) orelse return .Failed;
        ///     try looks.InHand.Spawn(engine_context, scene);
        /// Null when it has no DataComponent, its file didn't build, or it is another file's (or a build of the file from
        /// before or after this script's, until both are built again): T's layout is checked against the file's build
        pub fn GetData(self: Self, comptime T: type) ?*const T {
            return _DataAs(T, GetComponent(self, DataComponent) orelse return null);
        }

        /// GetData for changing the values. Inside a hook the change is kept with the rest of what the hook did, and
        /// dropped with it if the hook fails (the component is copied, values and all, by the hook's transaction)
        pub fn GetDataMut(self: Self, comptime T: type) ?*T {
            return @constCast(_DataAs(T, GetComponentMut(self, DataComponent) orelse return null));
        }

        fn _DataAs(comptime T: type, component: *const DataComponent) ?*const T {
            const values = component.Values() orelse return null;
            if (values.mInfo.mLayoutHash != comptime ScriptExport.LayoutHash(T)) return null;
            return @ptrCast(@alignCast(values.mData));
        }

        fn _GetComponent(self: Self, comptime component_type: type, comptime write: bool) if (write) ?*component_type else ?*const component_type {
            _ValidateComponent(Self, component_type);
            if (!IsActive(self)) {
                std.log.err("GetComponent called for invalid entity", .{});
                return null;
            }

            const manager = if (Self == Entity)
                &self.mManager.mEManager
            else if (Self == GameContext)
                &self.mManager.mGCManager
            else if (Self == Player)
                &self.mManager.mPManager
            else if (Self == Scene)
                &self.mManager.mSManager
            else if (Self == Voice or Self == Bus or Self == UIElement)
                self.mManager
            else
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            return if (write) manager.GetComponentMut(component_type, self.mID) else manager.GetComponent(component_type, self.mID);
        }

        /// The Keep of `component_type`'s array in the ECS this object lives in: what a component of that type on it owns
        /// (a name's text, a script's links) is taken from here, since that is what frees it (the component's Deinit), so
        /// it is counted on that array's node of the memory tree
        pub fn KeepFor(self: Self, comptime component_type: type) std.mem.Allocator {
            const manager = if (Self == Entity)
                &self.mManager.mEManager
            else if (Self == GameContext)
                &self.mManager.mGCManager
            else if (Self == Player)
                &self.mManager.mPManager
            else if (Self == Scene)
                &self.mManager.mSManager
            else if (Self == Voice or Self == Bus or Self == UIElement)
                self.mManager
            else
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            return manager.mECSManager.KeepFor(component_type);
        }

        pub fn HasComponent(self: Self, comptime component_type: type) bool {
            _ValidateComponent(Self, component_type);
            if (Self == Entity) {
                return self.mManager.mEManager.HasComponent(component_type, self.mID);
            } else if (Self == GameContext) {
                return self.mManager.mGCManager.HasComponent(component_type, self.mID);
            } else if (Self == Player) {
                return self.mManager.mPManager.HasComponent(component_type, self.mID);
            } else if (Self == Scene) {
                return self.mManager.mSManager.HasComponent(component_type, self.mID);
            } else if (Self == Voice or Self == Bus or Self == UIElement) {
                return self.mManager.HasComponent(component_type, self.mID);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        pub fn GetUUID(self: Self) u64 {
            return GetComponent(self, UUIDComponent).?.*.ID;
        }

        /// The world this object lives in (game, editor or simulate). A script is handed its owner and not the world, so
        /// this is how it finds the world it is running in
        pub fn GetWorld(self: Self) *WorldManager {
            return self.mManager;
        }

        /// How long a game step is, in seconds of game time: the dt for moving gameplay in OnGameTick, always the same.
        /// In a function run by a held action port, which goes on in slow motion and while paused, it is the game time the
        /// tick covers: shorter in slow motion, 0 while paused. engine_context.mDT is how long the last pass of the loop
        /// took, which a game mustn't go by
        pub fn GameStep(self: Self) f32 {
            return self.GetWorld().mClocks.StepSeconds(.Game);
        }

        /// How long a tick is, in seconds: the dt for OnAlwaysTick, the same whether or not the game is paused or slowed
        pub fn AlwaysStep(self: Self) f32 {
            return self.GetWorld().mClocks.StepSeconds(.Always);
        }

        /// Whether a key is held for the game, by this tick's input: not one being typed into a text field, nor one the
        /// editor took. For a key the player can pick, use an action port (ActionComponent) instead. Never
        /// engine_context.mInputManager in a game: that is this machine's keyboard as it is now, which a replay hasn't got
        pub fn IsKeyHeld(self: Self, key: InputEnums.ScanCodes) bool {
            return self.GetWorld().mActionInput.IsRead(.{ .Key = key });
        }

        /// IsKeyHeld for a mouse button: not one that went down on the UI
        pub fn IsMouseHeld(self: Self, button: InputEnums.MouseCodes) bool {
            return self.GetWorld().mActionInput.IsRead(.{ .Mouse = button });
        }

        /// How far the mouse moved for this tick, in window pixels, for a mouse look. Keeps counting while the mouse is
        /// locked (engine_context.mInputManager.RequestRelativeMouse, asked for each time OnGameTick runs)
        pub fn MouseMoved(self: Self) Vec2(f32) {
            return self.GetWorld().mActionInput.mMouse.mMoved;
        }

        /// How far the wheel turned for this tick
        pub fn MouseScrolled(self: Self) Vec2(f32) {
            return self.GetWorld().mActionInput.mMouse.mScrolled;
        }

        /// Its world's random numbers for gameplay (WorldManager.Random), each script function's its own. Asked for
        /// each time, not kept for later ticks:
        ///     const gap = std.math.lerp(MIN_GAP, MAX_GAP, owner.Random(engine_context).float(f32));
        pub fn Random(self: Self, engine_context: *EngineContext) std.Random {
            return self.GetWorld().Random(engine_context);
        }

        /// Has its world's random numbers come from `seed` from here on (WorldManager.SeedRandom), for a level that is the
        /// same for everyone:
        ///     try owner.SeedRandom(engine_context, 20261228);
        pub fn SeedRandom(self: Self, engine_context: *EngineContext, seed: u64) !void {
            try self.GetWorld().SeedRandom(engine_context, seed);
        }

        pub fn GetName(self: Self) []const u8 {
            return GetComponent(self, NameComponent).?.*.mName.items;
        }

        /// Renames the object. Nothing happens for one with no NameComponent
        pub fn SetName(self: Self, _: *EngineContext, name: []const u8) !void {
            const name_component = GetComponentMut(self, NameComponent) orelse return;
            name_component.mName.clearRetainingCapacity();
            try name_component.mName.appendSlice(KeepFor(self, NameComponent), name);
        }

        /// Plays the object's AudioComponent from the start. Keep the returned voice to stop that one sound later, or
        /// ignore it for a one-shot. Null (and logged) when nothing could play, e.g. the object has no AudioComponent
        pub fn PlayAudio(self: Self, engine_context: *EngineContext) !?Voice {
            return try engine_context.mAudioManager.PlayVoice(engine_context, self);
        }

        /// Starts a timer from code that runs `function` of `script` once, `length` nanoseconds from now in game time
        /// (IM.Timer.Seconds(2)): `script` is the calling script's self, on this object, and `function` one of its
        /// functions with a hook's shape, checked when the script is built (CodeTimerFns):
        ///     self.mFuse = try owner.After(engine_context, self, IM.Timer.Seconds(2), .Explode, .{});
        /// Keep the handle to cancel it or read it, or ignore it. Starting it again starts a second one. It goes if the
        /// script does, and runs nothing if the script has no `function` any more after it is built again.
        /// error.NotThisObjectsScript (warned) when `script` isn't one of this object's
        pub fn After(self: Self, engine_context: *EngineContext, script: anytype, length: i64, comptime function: CodeTimerFns.FnName, options: CodeTimer.Options) !CodeTimer {
            return StartCodeTimer(self, engine_context, script, length, false, function, options);
        }

        /// After, but it starts over each time it ends and runs `function` every `length` until it is cancelled (or its
        /// script goes). Once a pass at most, however far a long pass takes it
        pub fn Every(self: Self, engine_context: *EngineContext, script: anytype, length: i64, comptime function: CodeTimerFns.FnName, options: CodeTimer.Options) !CodeTimer {
            return StartCodeTimer(self, engine_context, script, length, true, function, options);
        }

        fn StartCodeTimer(self: Self, engine_context: *EngineContext, script: anytype, length: i64, repeat: bool, comptime function: CodeTimerFns.FnName, options: CodeTimer.Options) !CodeTimer {
            if (Self != Entity and Self != Scene and Self != Player and Self != GameContext) @compileError("only a script's owner starts timers from code");
            const Script = switch (@typeInfo(@TypeOf(script))) {
                .pointer => |pointer| pointer.child,
                else => @compileError("After and Every take the calling script's self (a *<the script>), not a " ++ @typeName(@TypeOf(script))),
            };
            comptime CodeTimerFns.Check(Script, Self, @tagName(function));

            const script_child = FindScriptChild(self, script) orelse {
                std.log.warn("{s}: After/Every was handed a script that isn't on this object", .{@typeName(Script)});
                return error.NotThisObjectsScript;
            };
            return try CodeTimers.Start(self.mManager, engine_context, .{ .mLength = length, .mRepeat = repeat, .mClock = options.Clock }, .{
                .mKind = ScriptABI.OwnerKind.Of(Self),
                .mScript = script_child.mID,
                .mFnHash = CodeTimerFns.NameHash(@tagName(function)),
            });
        }

        /// The script child of this object whose variables are at `script`
        fn FindScriptChild(self: Self, script: *const anyopaque) ?Self {
            var scripts = GetIterator(self, .Script);
            while (scripts.next()) |script_child| {
                const component = GetComponent(script_child, ScriptComponent) orelse continue;
                const instance = ScriptValues.InstanceOf(component) orelse continue;
                if (instance.mData == script) return script_child;
            }
            return null;
        }

        /// Stops every attached voice the object's AudioComponent is playing. Detached one-shots play on, stop one of
        /// those with the Voice that PlayAudio returned
        pub fn StopAudio(self: Self) void {
            const audio_component = GetComponent(self, AudioComponent) orelse return;
            //its bus is always the audio manager's, set or not (AddComponent)
            audio_component.mBus.mManager.StopVoicesOf(self.mManager.Scratch(), .Of(self)) catch |err| {
                std.log.err("An object's sounds could not be stopped: {s}", .{@errorName(err)});
            };
        }
        pub fn CreateChild(self: Self, engine_context: *EngineContext, child_type: ChildType, config: Self.CreateConfig) !Self {
            if (Self == Entity) {
                return try self.mManager.mEManager.CreateChild(engine_context, self.mID, child_type, config);
            } else if (Self == GameContext) {
                return try self.mManager.mGCManager.CreateChild(engine_context, self.mID, child_type, config);
            } else if (Self == Player) {
                return try self.mManager.mPManager.CreateChild(engine_context, self.mID, child_type, config);
            } else if (Self == Scene) {
                return try self.mManager.mSManager.CreateChild(engine_context, self.mID, child_type, config);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        /// A copy of this object and everything under it (its scripts, children and, for a scene, its entities), next to
        /// it: under the same parent, or for a top level one in the same scene (an entity) or world. It is copied the way
        /// a template is (Fill): what it is saved with, each component hooking itself up as it does when loaded, and a
        /// reference to something inside what was copied pointing at that thing's copy. Everything copied that had a
        /// UUID gets a new one of its own. Not for a script
        pub fn Duplicate(self: Self, engine_context: *EngineContext) !Self {
            const zone = Tracy.ZoneInit("ECSObject::Duplicate", @src());
            defer zone.Deinit();
            const copy = try _NewSibling(self, engine_context);
            errdefer Delete(copy, engine_context) catch {};
            var ref_map: RefMap = .{};
            try _CopyObject(self, copy, engine_context, &ref_map, .Fresh);
            try _RemapRefs(copy, engine_context, &ref_map, .empty);
            return copy;
        }

        /// A new blank object where a copy of this one goes: under its parent, or at the top level of its scene or world
        fn _NewSibling(self: Self, engine_context: *EngineContext) !Self {
            if (GetComponent(self, ChildComponent(Self.Type))) |child_component| {
                const parent: Self = .{ .mID = child_component.mParent, .mManager = self.mManager };
                return try parent.CreateChild(engine_context, .Entity, Self.BlankConfig);
            }
            const world = self.mManager;
            if (Self == Entity) {
                return try GetComponent(self, EntitySceneComponent).?.mScene.CreateEntity(engine_context, Entity.BlankConfig);
            } else if (Self == Scene) {
                //its layer tag, copied onto it, gives it its place in the scene stack
                return try world.mSManager.CreateBlankScene(engine_context);
            } else if (Self == Player) {
                return try world.CreatePlayer(engine_context, Player.BlankConfig);
            } else if (Self == GameContext) {
                return try world.CreateGameContext(engine_context, GameContext.BlankConfig);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        pub fn Delete(self: Self, engine_context: *EngineContext) !void {
            if (Self == Entity) {
                try self.mManager.mEManager.DeleteEntity(engine_context, self.mID);
            } else if (Self == GameContext) {
                try self.mManager.mGCManager.DeleteGameContext(engine_context, self.mID);
            } else if (Self == Player) {
                try self.mManager.mPManager.DeletePlayer(engine_context, self.mID);
            } else if (Self == Scene) {
                try self.mManager.mSManager.DeleteScene(engine_context, self.mID);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        pub fn GetIterator(self: Self, comptime iter_type: Iterator.IterType) Iterator {
            const INVALID_ITER: Iterator = .{ ._CurrentEntity = .{ .mID = Self.NullObject, .mManager = self.mManager }, ._FirstID = Self.NullObject };
            if (GetComponent(self, ParentComponent(Self.Type))) |parent_component| {
                const first = switch (iter_type) {
                    .Child => parent_component.mFirstEntity,
                    .Script => parent_component.mFirstScript,
                };
                if (first == Self.NullObject) return INVALID_ITER;
                return Iterator{
                    ._CurrentEntity = .{ .mID = first, .mManager = self.mManager },
                    ._FirstID = first,
                };
            } else {
                return INVALID_ITER;
            }
        }

        /// Convenience over AddScript for callers that have a path rather than a handle.
        pub fn AddComponentScript(self: Self, engine_context: *EngineContext, rel_path: []const u8, path_type: AManager.PathType) !void {
            const script_handle = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = rel_path, .path_type = path_type } });
            try self.AddScript(engine_context, script_handle);
        }

        fn _AddScriptComponent(self: Self, engine_context: *EngineContext, component: ScriptComponent) !*ScriptComponent {
            if (Self == Entity) {
                return try self.mManager.mEManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == GameContext) {
                return try self.mManager.mGCManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == Player) {
                return try self.mManager.mPManager.AddComponent(engine_context, self.mID, component);
            } else if (Self == Scene) {
                return try self.mManager.mSManager.AddComponent(engine_context, self.mID, component);
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        pub fn AddScript(self: Self, engine_context: *EngineContext, new_script_handle: AssetHandle) !Self {
            return try AddNumberedScript(self, engine_context, new_script_handle, null);
        }

        /// AddScript, for a script read from a file: `number` is what it has from there (ScriptComponent.mNumber). Null has
        /// it get one, in a game being played
        pub fn AddNumberedScript(self: Self, engine_context: *EngineContext, new_script_handle: AssetHandle, number: ?u64) !Self {
            //call Core's CreateChild directly: Entity's wrapper takes a config, the others don't
            const new_script_entity = try CreateChild(self, engine_context, .Script, Self.ScriptConfig);
            const new_script_component = ScriptComponent{
                .mScriptAssetHandle = new_script_handle,
                .mNumber = number orelse self.GetWorld().NumberScript(engine_context),
            };
            //AddComponent deliberately rejects ScriptComponent to push callers here, so
            //this is the one place that goes straight to the manager
            _ = try _AddScriptComponent(new_script_entity, engine_context, new_script_component);
            //named after its file, scripts aren't saved with a name so this also names them on load. One with no
            //script yet keeps the name its config gave it, and has nothing to run
            if (new_script_handle.mID != AssetHandle.NullObject) {
                try SetName(new_script_entity, engine_context, std.fs.path.stem(new_script_handle.GetFileMetaData().mRelPath.items));
                //its variables and the tags for its hooks, from the script's DLL
                try ScriptsProcessor.SetUpScript(Self, new_script_entity, engine_context);
            }

            return new_script_entity;
        }

        /// Turns this object into a template: writes it and everything under it to the file at rel_path (see
        /// TextSerializer.SerializeTmpl), then deletes it (at the end of the frame), since the file is the template
        /// now: copies come from Spawn, and it is edited in its own window. A copy of a template, or the shell of one
        /// nested in another, can not be made a template.
        pub fn MakeTmpl(self: Self, engine_context: *EngineContext, rel_path: []const u8, path_type: AManager.PathType) !void {
            if (Self == AssetHandle) @compileError("an asset handle can not be made a template");
            if (HasComponent(self, TmplRefComponent)) return error.AlreadyATmplCopy;

            const abs_path = try engine_context.mAssetManager.GetAbsPath(engine_context.Scratch(), rel_path, path_type);
            try TextSerializer.SerializeTmpl(engine_context, self, abs_path);
            try Delete(self, engine_context);
        }

        /// A shell for a copy of the template `tmpl`, put under this object: one of this object's own type as its child,
        /// or an entity template's at the top of this scene. It is named after the file, linked to it, and otherwise
        /// left as a new object is (a UUID, and for an entity the transform that places the copy), so it is saved as
        /// that and filled from the template each time what it is in is spawned (Fill): how one template is put inside
        /// another. error.NotThatKindOfTmpl for a file of another kind. Takes its own reference on tmpl
        pub fn NewTmplShell(self: Self, comptime child_t: type, engine_context: *EngineContext, tmpl: AssetHandle) !child_t {
            if (Self == AssetHandle) @compileError("an asset handle has no templates under it");
            const rel_path = tmpl.GetFileMetaData().mRelPath.items;
            const extension = std.mem.span(@import("../Serializer/Serializer.zig").FileExtension(child_t));
            if (!std.ascii.eqlIgnoreCase(std.fs.path.extension(rel_path), extension)) return error.NotThatKindOfTmpl;

            //the type's own CreateChild: an entity's puts it in the scene too
            const shell = if (child_t == Self)
                try self.CreateChild(engine_context, .Entity, Self.DefaultConfig)
            else if (Self == Scene and child_t == Entity)
                try self.CreateEntity(engine_context, Entity.DefaultConfig)
            else
                @compileError("a " ++ @typeName(child_t) ++ " template can't go under a " ++ @typeName(Self));
            errdefer shell.Delete(engine_context) catch {};
            try shell.SetName(engine_context, std.fs.path.stem(rel_path));
            tmpl.RetainAsset();
            _ = shell.AddComponent(engine_context, TmplRefComponent{ .mTmpl = tmpl }) catch |err| {
                var unused_handle = tmpl;
                unused_handle.ReleaseAsset();
                return err;
            };
            return shell;
        }

        /// Links this object to the template `tmpl` and fills it from it (see Fill), taking its own reference on the handle
        pub fn SetTmpl(self: Self, engine_context: *EngineContext, tmpl: AssetHandle) !void {
            tmpl.RetainAsset();
            _ = AddComponent(self, engine_context, TmplRefComponent{ .mTmpl = tmpl }) catch |err| {
                var unused_handle = tmpl;
                unused_handle.ReleaseAsset();
                return err;
            };
            try Fill(self, engine_context);
        }

        /// Makes this object a copy of the template its TmplRefComponent points at. The loaded template's components
        /// are copied onto it, except the ones it already has (a shell keeps its own UUID, Name, Transform, ...), and
        /// so are the template's scripts, children and, for a scene, its entities. Nothing copied gets a UUID. A copied
        /// component that points at another object inside the template is pointed at that object's copy (RemapRefs).
        /// Copies of other templates inside it (their shells) are filled from their own templates in turn, and a
        /// template that ends up inside itself that way is error.TmplLoop.
        pub fn Fill(self: Self, engine_context: *EngineContext) !void {
            if (Self == AssetHandle) @compileError("an asset handle can not be filled from a template");
            var tmpl_path: TmplPath = .empty;
            try _Fill(self, engine_context, &tmpl_path);
        }

        /// Whether both are the same object of the same world
        pub fn Eq(self: Self, other: Self) bool {
            return self.mID == other.mID and self.mManager == other.mManager;
        }

        /// The object this one is a child of, null for one at the top
        pub fn GetParent(self: Self) ?Self {
            const child_component = GetComponent(self, ChildComponent(Self.Type)) orelse return null;
            return .{ .mID = child_component.mParent, .mManager = self.mManager };
        }

        /// The main object this one is part of: itself if it is a MainObject, otherwise the nearest object above it
        /// that is, otherwise the top of its hierarchy. What a part on a convenience child belongs to: a shape on a
        /// button's label (what a click on it selects), a collider (its body), a player's control (its player)
        pub fn GetMainObject(self: Self) Self {
            var current = self;
            while (!HasComponent(current, BuiltinComponents.MainObjectComponent)) {
                current = GetParent(current) orelse return current;
            }
            return current;
        }

        /// Whether this object is `container` or somewhere under it
        pub fn IsInside(self: Self, container: Self) bool {
            var current: ?Self = self;
            while (current) |object| : (current = GetParent(object)) {
                if (Eq(object, container)) return true;
            }
            return false;
        }

        /// Pushes this object's action port (its ActionComponent) down (`on`) or lets it up from code: an AI, an
        /// on-screen button, a replay, a test. It stays down until code lets it up, and its links run once this pass's
        /// OnGameTick scripts are done, for no player (ActionInput.PushAction). Nothing for an object with no port
        pub fn PushAction(self: Self, engine_context: *EngineContext, on: bool) !void {
            try ActionInput.PushAction(engine_context, self, on);
        }

        /// Moves this object to just before `before` among its parent's children, or to the end of them for null: the
        /// order a hierarchy shows them in, a row or column lays them out in (an entity's parent is laid out again),
        /// and they are saved in. It keeps its parent and everything on it. error.NoParent for an object at the top,
        /// error.NotSiblings for a `before` with another parent
        pub fn MoveBefore(self: Self, engine_context: *EngineContext, before: ?Self) !void {
            if (before) |sibling| {
                if (sibling.mManager != self.mManager) return error.NotSiblings;
            }
            const manager = if (Self == Entity)
                &self.mManager.mEManager
            else if (Self == GameContext)
                &self.mManager.mGCManager
            else if (Self == Player)
                &self.mManager.mPManager
            else if (Self == Scene)
                &self.mManager.mSManager
            else
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            try manager.mECSManager.MoveBefore(self.mID, if (before) |sibling| sibling.mID else null);
            if (Self == Entity) try GetParent(self).?.MarkLayoutDirty(engine_context);
        }

        /// Moves this object, with everything under it, to the end of `parent`'s children, or to the top level for null
        /// (of its own scene, for an entity). Its local transform is kept, so it is placed from its new parent the way
        /// it was from its old one. Nothing happens when it is already there.
        /// error.OtherWorld for a parent in another world, error.OtherScene for an entity's parent in another of its
        /// world's scenes, error.IsScript for a script or a script as the parent, error.WouldLoop for a parent that is
        /// this object or something under it
        pub fn SetParent(self: Self, engine_context: *EngineContext, parent: ?Self) !void {
            if (parent) |new_parent| {
                if (new_parent.mManager != self.mManager) return error.OtherWorld;
            }
            const manager = if (Self == Entity)
                &self.mManager.mEManager
            else if (Self == GameContext)
                &self.mManager.mGCManager
            else if (Self == Player)
                &self.mManager.mPManager
            else if (Self == Scene)
                &self.mManager.mSManager
            else
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));

            if (Self == Entity) {
                //a script child isn't in a scene itself, and the ECS turns it away
                if (GetComponent(self, EntitySceneComponent)) |own_scene| {
                    if (parent) |new_parent| {
                        const parent_scene = GetComponent(new_parent, EntitySceneComponent) orelse return error.IsScript;
                        if (parent_scene.mScene.mID != own_scene.mScene.mID) return error.OtherScene;
                    }
                }
            }

            const old_parent = GetParent(self);
            try manager.mECSManager.SetParent(engine_context, self.mID, if (parent) |new_parent| new_parent.mID else null);

            if (Self == Entity) {
                //its world transform now comes from somewhere else, and so does the layout tree it is in
                try self.MarkTransformDirty(engine_context);
                try self.MarkLayoutDirty(engine_context);
                if (old_parent) |old| try old.MarkLayoutDirty(engine_context);
            }
        }

        /// Puts the tag `tag_type` on the object, or takes it off straight away (RemoveComponentSync, which is safe
        /// for a tag), if it isn't that way already
        pub fn SetTag(self: Self, engine_context: *EngineContext, comptime tag_type: type, on: bool) !void {
            comptime std.debug.assert(@sizeOf(tag_type) == 0);
            if (on == HasComponent(self, tag_type)) return;
            if (on) {
                _ = try AddComponent(self, engine_context, tag_type{});
            } else {
                try RemoveComponentSync(self, engine_context, tag_type);
            }
        }

        /// The SerializeList components an object has, one bit per entry
        const ComponentSet = std.StaticBitSet(_SerializeList().len);

        fn _Fill(self: Self, engine_context: *EngineContext, tmpl_path: *TmplPath) anyerror!void {
            //by value: loading more assets while copying (textures, scripts, ...) can move the storage the component is in
            const tmpl_handle = (GetComponent(self, TmplRefComponent) orelse return error.NoTmplRef).mTmpl;

            //a template already being filled further up means it is inside itself, filling it again would never end
            for (tmpl_path.items) |outer_tmpl_id| {
                if (outer_tmpl_id == tmpl_handle.mID) {
                    std.log.warn("the template {s} has a copy of itself inside it, so it can not be filled", .{tmpl_handle.GetFileMetaData().mRelPath.items});
                    return error.TmplLoop;
                }
            }
            try tmpl_path.append(engine_context.Scratch(), tmpl_handle.mID);
            defer _ = tmpl_path.pop();

            const tmpl = (try tmpl_handle.GetAsset(engine_context, AComponents.ObjectAssetFor(Self), .Now)).mObject;

            //what it has before copying is its own (a shell's UUID, Name, Transform, ...) rather than the template's,
            //so any reference in it already points where it should and is not remapped
            const own_components = _OwnComponents(self);
            var ref_map: RefMap = .{};
            try _CopyObject(tmpl, self, engine_context, &ref_map, .None);
            //after everything is copied, so every copy a reference could point at exists
            try _RemapRefs(self, engine_context, &ref_map, own_components);
            //last, so this template's remap never sees what they bring in: they remap it with their own map
            try _FillNested(self, engine_context, tmpl_path);
        }

        fn _OwnComponents(self: Self) ComponentSet {
            var own_components: ComponentSet = .empty;
            inline for (comptime _SerializeList(), 0..) |component_type, i| {
                if (HasComponent(self, component_type)) own_components.set(i);
            }
            return own_components;
        }

        /// Fills every copy of another template that was just copied into `target`'s tree (a shell under it with a
        /// TmplRefComponent). Their own Fill takes care of what is under them
        fn _FillNested(target: Self, engine_context: *EngineContext, tmpl_path: *TmplPath) anyerror!void {
            var child_iter = target.GetIterator(.Child);
            while (child_iter.next()) |child| {
                try _FillNestedAt(child, engine_context, tmpl_path);
            }

            if (Self == Scene) {
                const root_entities = try _SceneRootEntities(target, engine_context);
                for (root_entities.items) |entity_id| {
                    try Core(Entity)._FillNestedAt(target.GetEntity(entity_id), engine_context, tmpl_path);
                }
            }
        }

        fn _FillNestedAt(object: Self, engine_context: *EngineContext, tmpl_path: *TmplPath) anyerror!void {
            if (HasComponent(object, TmplRefComponent)) {
                try _Fill(object, engine_context, tmpl_path);
            } else {
                try _FillNested(object, engine_context, tmpl_path);
            }
        }

        /// Copies the object `tmpl` onto `target`: its components, then its scripts, children and a scene's entities.
        /// `uuids` is what a copy of something with a UUID gets: none (a template's copy), or a new one (Duplicate)
        fn _CopyObject(tmpl: Self, target: Self, engine_context: *EngineContext, ref_map: *RefMap, uuids: CopyUUIDs) anyerror!void {
            if (Self == Entity) {
                try ref_map.mEntities.put(engine_context.Scratch(), tmpl.mID, target);
                if (GetComponent(tmpl, UUIDComponent)) |uuid| try ref_map.mByUUID.put(engine_context.Scratch(), uuid.ID, target);
            }

            inline for (comptime _SerializeList()) |component_type| {
                if (component_type == UUIDComponent) {
                    if (uuids == .Fresh and !HasComponent(target, UUIDComponent) and HasComponent(tmpl, UUIDComponent)) {
                        const new_uuid = try AddComponent(target, engine_context, UUIDComponent{ .ID = target.GetWorld().NewUUID(engine_context) });
                        try new_uuid.PostParse(engine_context, target);
                    }
                } else if (!HasComponent(target, component_type)) {
                    //what is copied has values of its own by the time the copy does
                    if (component_type == DataComponent) _ = try DataComponent.CatchUp(engine_context, tmpl, if (target.mManager.mPlayed) .Now else .WhenReady);
                    //whatever the target already has stays as it is
                    if (GetComponent(tmpl, component_type)) |tmpl_component| {
                        //a component that owns memory copies itself, anything else is a plain value copy (as DuplicateEntity does)
                        const component = if (@hasDecl(component_type, "Clone")) try tmpl_component.Clone(engine_context, KeepFor(target, component_type)) else tmpl_component.*;
                        const new_component = try AddComponent(target, engine_context, component);
                        //whatever a component hooks up when it is loaded from a file it hooks up here too, e.g. a scene's stack slot
                        if (@hasDecl(component_type, "PostParse")) try new_component.PostParse(engine_context, target);
                    }
                }
            }

            if (@hasDecl(Self, "AddScript")) {
                var script_iter = tmpl.GetIterator(.Script);
                while (script_iter.next()) |tmpl_script| {
                    //what is copied has variables of its own by the time the copy does
                    try ScriptsProcessor.CatchUpScript(Self, tmpl_script, engine_context, target.mManager.mPlayed);
                    //AddScript keeps the handle it is given, and the template keeps its own
                    var script_handle = GetComponent(tmpl_script, ScriptComponent).?.mScriptAssetHandle;
                    script_handle.RetainAsset();
                    errdefer script_handle.ReleaseAsset();
                    const script = try AddScript(target, engine_context, script_handle);
                    //the copy starts with the template's variables, its object variables pointed at copies by _RemapRefs.
                    //Both looked up again now: adding the script can move the template's (a duplicate in the same world)
                    try ScriptValues.CopyValues(KeepFor(script, ScriptComponent), GetComponent(tmpl_script, ScriptComponent).?, GetComponentMut(script, ScriptComponent).?);
                }
            }

            var child_iter = tmpl.GetIterator(.Child);
            while (child_iter.next()) |tmpl_child| {
                //a copy's caret and scrollbars are made for it (UIManager.Check)
                if (Self == Entity and UIManager.IsPart(tmpl_child)) continue;
                const child = try target.CreateChild(engine_context, .Entity, Self.BlankConfig);
                try _CopyObject(tmpl_child, child, engine_context, ref_map, uuids);
            }

            if (Self == Scene) {
                //only the top level entities, each one brings the rest of its tree along
                const tmpl_roots = try _SceneRootEntities(tmpl, engine_context);
                for (tmpl_roots.items) |tmpl_entity_id| {
                    const entity = try target.CreateEntity(engine_context, Entity.BlankConfig);
                    try Core(Entity)._CopyObject(tmpl.GetEntity(tmpl_entity_id), entity, engine_context, ref_map, uuids);
                }
            }
        }

        /// Lets each component of `target` and everything under it that references other objects point them at their
        /// copies, except `target`'s components in `skip`
        fn _RemapRefs(target: Self, engine_context: *EngineContext, ref_map: *const RefMap, skip: ComponentSet) anyerror!void {
            inline for (comptime _SerializeList(), 0..) |component_type, i| {
                if (@hasDecl(component_type, "RemapRefs") and !skip.isSet(i)) {
                    if (GetComponentMut(target, component_type)) |component| component.RemapRefs(ref_map);
                }
            }

            //a data file's object fields, which live in its DLL rather than in the component
            inline for (comptime _SerializeList(), 0..) |component_type, i| {
                if (component_type == DataComponent and !skip.isSet(i)) {
                    if (GetComponentMut(target, DataComponent)) |component| {
                        if (ScriptValues.InstanceOf(component)) |instance| {
                            ScriptValues.RemapRefs(instance, ref_map, target.mManager);
                        } else try component.mWaiting.NoteCopies(KeepFor(target, DataComponent), engine_context.Scratch(), ref_map);
                    }
                }
            }
            if (@hasDecl(Self, "AddScript")) {
                var script_iter = target.GetIterator(.Script);
                while (script_iter.next()) |script| {
                    const component = GetComponentMut(script, ScriptComponent) orelse continue;
                    if (ScriptValues.InstanceOf(component)) |instance| {
                        ScriptValues.RemapRefs(instance, ref_map, target.mManager);
                    } else try component.mWaiting.NoteCopies(KeepFor(script, ScriptComponent), engine_context.Scratch(), ref_map);
                }
            }

            var child_iter = target.GetIterator(.Child);
            while (child_iter.next()) |child| {
                try _RemapRefs(child, engine_context, ref_map, .empty);
            }

            if (Self == Scene) {
                const root_entities = try _SceneRootEntities(target, engine_context);
                for (root_entities.items) |entity_id| {
                    try Core(Entity)._RemapRefs(target.GetEntity(entity_id), engine_context, ref_map, .empty);
                }
            }
        }

        /// The scene's entities that are not children of another entity
        fn _SceneRootEntities(scene: Scene, engine_context: *EngineContext) !std.ArrayList(Entity.Type) {
            const EntitySceneQuery = GroupQuery{ .Component = EntitySceneComponent };
            const EntityChildQuery = GroupQuery{ .Component = ChildComponent(Entity.Type) };
            return try scene.GetEntityGroup(engine_context.Scratch(), .{
                .Not = .{
                    .mFirst = &EntitySceneQuery,
                    .mSecond = &EntityChildQuery,
                },
            });
        }


        /// The components an object of this type is saved with, which are also what a copy is made of
        fn _SerializeList() []const type {
            if (Self == Entity) {
                return &EComponents.SerializeList;
            } else if (Self == GameContext) {
                return &GCComponents.SerializeList;
            } else if (Self == Player) {
                return &PComponents.SerializeList;
            } else if (Self == Scene) {
                return &SComponents.SerializeList;
            } else {
                @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
            }
        }

        pub fn IsActive(self: Self) bool {
            if (!self.IsIDValid()) return false;
            return blk: {
                if (Self == AssetHandle or Self == Voice or Self == Bus or Self == UIElement) {
                    break :blk self.mManager.IsActiveObj(self.mID);
                } else if (Self == Entity) {
                    break :blk self.mManager.mEManager.IsActiveObj(self.mID);
                } else if (Self == GameContext) {
                    break :blk self.mManager.mGCManager.IsActiveObj(self.mID);
                } else if (Self == Player) {
                    break :blk self.mManager.mPManager.IsActiveObj(self.mID);
                } else if (Self == Scene) {
                    break :blk self.mManager.mSManager.IsActiveObj(self.mID);
                } else {
                    @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
                }
            };
        }

        pub fn IsIDValid(self: Self) bool {
            return if (self.mID != Self.NullObject) true else false;
        }

        pub fn Invalidate(self: *Self) void {
            self.mID = Self.NullObject;
        }

        pub fn _ValidateEntity(self: Self, label: []const u8) !void {
            if (!IsActive(self)) {
                std.log.err("Made call on invalid Entity. Call: {s}", .{label});
                return error.InvalidEntity;
            }
            return;
        }

        fn _ValidateComponent(obj_t: type, comptime component_type: type) void {
            //the ECS supplies these itself, so they are in no object's component list
            if (component_type == ParentComponent(obj_t.Type) or
                component_type == ChildComponent(obj_t.Type) or
                component_type == BuiltinComponents.MainObjectComponent or
                component_type == BuiltinComponents.EntityTagComponent or
                component_type == BuiltinComponents.ScriptTagComponent) return;

            comptime var is_valid = false;

            const components_list = blk: {
                if (obj_t == AssetHandle) {
                    break :blk AComponents.ComponentsList;
                } else if (obj_t == Entity) {
                    break :blk EComponents.ComponentsList;
                } else if (obj_t == GameContext) {
                    break :blk GCComponents.ComponentsList;
                } else if (obj_t == Player) {
                    break :blk PComponents.ComponentsList;
                } else if (obj_t == Scene) {
                    break :blk SComponents.ComponentsList;
                } else if (obj_t == Voice or obj_t == Bus) {
                    break :blk VComponents.ComponentsList;
                } else if (obj_t == UIElement) {
                    break :blk UIComponents.ComponentsList;
                } else {
                    @compileError(std.fmt.comptimePrint("This isnt implemented yet for object type: {s}", .{@typeName(Self)}));
                }
            };

            inline for (components_list) |list_type| {
                if (component_type == list_type) {
                    is_valid = true;
                }
            }
            if (!is_valid) {
                @compileError(std.fmt.comptimePrint("Component Type {s} is not a valid component for ECS Object type {s}", .{ @typeName(component_type), @typeName(obj_t) }));
            }
        }

        fn _ValidateObject(obj_t: type) void {
            comptime var is_valid = false;
            if (obj_t == AssetHandle) {
                is_valid = true;
            } else if (obj_t == Entity) {
                is_valid = true;
            } else if (obj_t == GameContext) {
                is_valid = true;
            } else if (obj_t == Player) {
                is_valid = true;
            } else if (obj_t == Scene) {
                is_valid = true;
            } else if (obj_t == Voice or obj_t == Bus) {
                is_valid = true;
            } else if (obj_t == UIElement) {
                is_valid = true;
            }

            if (!is_valid) {
                @compileError(std.fmt.comptimePrint("Type is not yet a valid ECS Object {s}", .{@typeName(obj_t)}));
            }
        }
    };
}
