const std = @import("std");
const Components = @import("../ECSComponents/EComponents.zig");
const UUIDComponent = Components.UUIDComponent;
const EntitySceneComponent = Components.EntitySceneComponent;
const NameComponent = Components.NameComponent;
const ScriptComponent = Components.ScriptComponent;
const TransformComponent = Components.TransformComponent;
const TextComponent = Components.TextComponent;
const TransformDirtyTag = Components.TransformDirtyTag;
const RigidBodyComponent = Components.RigidBodyComponent;
const StaticBodyTag = Components.StaticBodyTag;
const DynamicBodyTag = Components.DynamicBodyTag;
const KinematicBodyTag = Components.KinematicBodyTag;
const LayoutDirtyTag = Components.LayoutDirtyTag;
const LayoutSystem = @import("../UI/LayoutSystem.zig");
const GameLayerTag = Components.GameLayerTag;
const OverlayLayerTag = Components.OverlayLayerTag;
const LayerType = @import("../ECSComponents/Shared/TagComponents.zig").LayerType;
const EntityParentComponent = @import("../ECS/Components.zig").ParentComponent(Type);
const EntityChildComponent = @import("../ECS/Components.zig").ChildComponent(Type);
const ScreenComponent = Components.ScreenComponent;
const ViewComponent = Components.ViewComponent;
const OnGameTickScript = Components.OnGameTickScript;
const OnCollisionBeginScript = Components.OnCollisionBeginScript;
const MainObjectComponent = @import("../ECS/Components.zig").MainObjectComponent;
const PathType = @import("../ECSManagers/AManager.zig").PathType;
const ScriptAsset = @import("../ECSComponents/AComponents.zig").ScriptAsset;
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const ChildType = @import("../ECS/ECSManager.zig").ChildType;
const Player = @import("Player.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const AssetHandle = @import("AssetHandle.zig");
const ECSCore = @import("ECSObject.zig").Core;
const MathTypes = @import("../Math/MathTypes.zig");
const MathUtils = @import("../Math/MathUtils.zig");
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;

const Core = ECSCore(Entity);

pub const Iterator = Core.Iterator;

pub const CreateConfig = struct {
    bAddUUID: bool,
    bAddName: bool,
    bAddTransform: bool,
};

pub const DefaultConfig: CreateConfig = .{
    .bAddUUID = true,
    .bAddName = true,
    .bAddTransform = true,
};

/// Nothing added, for objects whose components all come from somewhere else (e.g. a file)
pub const BlankConfig: CreateConfig = .{
    .bAddUUID = false,
    .bAddName = false,
    .bAddTransform = false,
};

/// A script child (see Core.AddScript): no UUID, nothing looks one up and it is saved as its ScriptComponent alone
pub const ScriptConfig: CreateConfig = .{
    .bAddUUID = false,
    .bAddName = true,
    .bAddTransform = true,
};

pub const Type = u32;
pub const NullObject: Type = std.math.maxInt(Type);
const Entity = @This();

pub const uninit: Entity = .{
    .mID = NullObject,
    .mManager = undefined,
};

mID: Type,
mManager: *WorldManager,

pub const AddComponent = Core.AddComponent;

pub const RemoveComponent = Core.RemoveComponent;
pub const RemoveComponentSync = Core.RemoveComponentSync;

pub const GetComponent = Core.GetComponent;
pub const GetComponentMut = Core.GetComponentMut;
/// Its DataComponent's values as the data file's struct, null if it has none of that struct (see Core.GetData)
pub const GetData = Core.GetData;
pub const GetDataMut = Core.GetDataMut;

pub const HasComponent = Core.HasComponent;
pub const KeepFor = Core.KeepFor;

pub const GetUUID = Core.GetUUID;

pub const GetWorld = Core.GetWorld;

pub const GetName = Core.GetName;
pub const SetName = Core.SetName;

pub const PlayAudio = Core.PlayAudio;
pub const StopAudio = Core.StopAudio;
pub const GameStep = Core.GameStep;
pub const IsKeyHeld = Core.IsKeyHeld;
pub const IsMouseHeld = Core.IsMouseHeld;
pub const MouseMoved = Core.MouseMoved;
pub const MouseScrolled = Core.MouseScrolled;
pub const Random = Core.Random;
pub const SeedRandom = Core.SeedRandom;
pub const After = Core.After;
pub const Every = Core.Every;

pub fn CreateChild(self: Entity, engine_context: *EngineContext, child_type: ChildType, config: CreateConfig) !Entity {
    const child_entity = try Core.CreateChild(self, engine_context, child_type, config);
    //a child entity belongs to the same scene as its parent, so it is in the same layer too
    _ = try child_entity.AddComponent(engine_context, self.GetComponent(EntitySceneComponent).?.*);
    switch (self.GetLayer()) {
        .GameLayer => _ = try child_entity.AddComponent(engine_context, GameLayerTag{}),
        .OverlayLayer => _ = try child_entity.AddComponent(engine_context, OverlayLayerTag{}),
    }
    return child_entity;
}

/// The layer this entity is drawn in, from the layer tag it took from its scene (see GameLayerTag)
pub fn GetLayer(self: Entity) LayerType {
    if (self.HasComponent(OverlayLayerTag)) return .OverlayLayer;
    std.debug.assert(self.HasComponent(GameLayerTag));
    return .GameLayer;
}

pub const Duplicate = Core.Duplicate;

pub const Delete = Core.Delete;

pub const SetTmpl = Core.SetTmpl;
pub const NewTmplShell = Core.NewTmplShell;

pub const Fill = Core.Fill;

pub const MakeTmpl = Core.MakeTmpl;

pub fn GetViewComponent(self: Entity) ?*ViewComponent {
    const viewpoint_entity = self.GetViewEntity() orelse return null;
    return viewpoint_entity.GetComponent(ViewComponent);
}

/// The entity that actually holds this main object's viewpoint: itself, or a convenience child.
/// Anything that needs the camera's transform should read it from here rather than from self.
pub fn GetViewEntity(self: Entity) ?Entity {
    if (self.HasComponent(ViewComponent)) return self;

    //the viewpoint may live on a convenience child instead of on the main object itself.
    //a child that is its own MainObject is a nested main object, so its viewpoint is not ours.
    var iter = self.GetIterator(.Child);
    while (iter.next()) |child_entity| {
        if (child_entity.HasComponent(MainObjectComponent)) continue;
        if (child_entity.HasComponent(ViewComponent)) return child_entity;
    }
    return null;
}

pub const GetMainObject = Core.GetMainObject;
pub const PushAction = Core.PushAction;

pub const GetIterator = Core.GetIterator;

/// Adds a script child running the script `new_script_handle`, with its own variables and the tags for its hooks
/// (see Core.AddScript)
pub fn AddScript(self: Entity, engine_context: *EngineContext, new_script_handle: AssetHandle) !void {
    _ = try Core.AddScript(self, engine_context, new_script_handle);
}

/// The only supported way to write an entity's local transform. Each one tags the entity so the
/// next TransformSystem pass picks it up; that is why TransformComponent's local fields are
/// private. An entity with no TransformComponent is a no-op, matching GetComponent returning null.
pub fn SetTranslation(self: Entity, engine_context: *EngineContext, translation: Vec3(f32)) !void {
    const transform = self.GetComponentMut(TransformComponent) orelse return;
    transform._SetLocalUntagged(translation, transform.GetRotation(), transform.GetScale());
    try self.MarkTransformDirty(engine_context);
    try self._SnapBackIfPlacedByLayout(engine_context);
}

/// SetTranslation for a jump rather than a move, e.g. through a portal or back to a start: it and everything under it are
/// drawn there at once, where SetTranslation has a move in a game step drawn sliding to its new place until the next
pub fn TeleportTo(self: Entity, engine_context: *EngineContext, translation: Vec3(f32)) !void {
    const transform = self.GetComponentMut(TransformComponent) orelse return;
    transform._MarkJumped();
    try self.SetTranslation(engine_context, translation);
}

pub fn SetRotation(self: Entity, engine_context: *EngineContext, rotation: Quat(f32)) !void {
    const transform = self.GetComponentMut(TransformComponent) orelse return;
    transform._SetLocalUntagged(transform.GetTranslation(), rotation, transform.GetScale());
    try self.MarkTransformDirty(engine_context);
}

pub fn SetScale(self: Entity, engine_context: *EngineContext, scale: Vec3(f32)) !void {
    const transform = self.GetComponentMut(TransformComponent) orelse return;
    transform._SetLocalUntagged(transform.GetTranslation(), transform.GetRotation(), scale);
    try self.MarkTransformDirty(engine_context);
}

/// Writes all three at once, tagging only once. Prefer this over three separate setters when a
/// caller changes more than one part of the transform.
pub fn SetTransform(self: Entity, engine_context: *EngineContext, translation: Vec3(f32), rotation: Quat(f32), scale: Vec3(f32)) !void {
    const transform = self.GetComponentMut(TransformComponent) orelse return;
    transform._SetLocalUntagged(translation, rotation, scale);
    try self.MarkTransformDirty(engine_context);
    try self._SnapBackIfPlacedByLayout(engine_context);
}

/// The change to this entity's local translation (SetTranslation) that moves it by `world_move` in the world: undone
/// by the nearest ancestor with a transform, the one its translation is measured in (_CalculateWorldTransform skips
/// the others too). With none, local is world. Reads that ancestor's world transform from the last transform pass
pub fn WorldMoveToLocal(self: Entity, world_move: Vec3(f32)) Vec3(f32) {
    var child_component = self.GetComponent(EntityChildComponent);
    while (child_component) |child| {
        const parent = Entity{ .mID = child.mParent, .mManager = self.mManager };
        if (parent.GetComponent(TransformComponent)) |parent_transform| {
            return MathUtils.WorldMoveToLocal(world_move, parent_transform.GetWorldRotation(), parent_transform.GetWorldScale());
        }
        child_component = parent.GetComponent(EntityChildComponent);
    }
    return world_move;
}

/// Layout owns the x and y of what it places, so a translation set by hand on one is put back by the next layout
/// pass, every time, rather than sticking until something unrelated relays the tree out. Z is never layout's
fn _SnapBackIfPlacedByLayout(self: Entity, engine_context: *EngineContext) !void {
    if (LayoutSystem.IsPlacedByLayout(self)) try self.MarkLayoutDirty(engine_context);
}

/// Adding the tag twice would trip AddComponent's assert, so this is the only way it goes on.
pub fn MarkTransformDirty(self: Entity, engine_context: *EngineContext) !void {
    if (self.HasComponent(TransformDirtyTag)) return;
    _ = try self.AddComponent(engine_context, TransformDirtyTag{});
}

/// Removed synchronously, not queued. A deferred removal would leave the tag readable for the
/// rest of the frame, so every later transform pass in that frame would walk this entity's subtree
/// again and MarkTransformDirty would see the tag still present and skip re-tagging a genuinely
/// new change. The tag is zero-sized, so applying the removal now moves no component storage and
/// invalidates no pointer.
pub fn ClearTransformDirty(self: Entity, engine_context: *EngineContext) !void {
    if (!self.HasComponent(TransformDirtyTag)) return;
    try self.RemoveComponentSync(engine_context, TransformDirtyTag);
}

/// Asks for the layout tree this entity is in to be worked out again (UI/LayoutSystem.zig). Tagging any entity of a
/// tree relays out the whole tree, once, but only a tagged text is measured again: after changing a text, tag the
/// text's own entity. Adding the tag twice would trip AddComponent's assert, so this is the only way it goes on
pub fn MarkLayoutDirty(self: Entity, engine_context: *EngineContext) !void {
    if (self.HasComponent(LayoutDirtyTag)) return;
    _ = try self.AddComponent(engine_context, LayoutDirtyTag{});
}

/// The way to change an entity's text from code: replaces its TextComponent's text and marks it for layout
/// (MarkLayoutDirty), since a new text can be another size. Text that says that already is left alone, so it isn't
/// laid out again for nothing. An entity with no TextComponent is a no-op, like SetTranslation
pub fn SetText(self: Entity, engine_context: *EngineContext, text: []const u8) !void {
    const text_component = self.GetComponentMut(TextComponent) orelse return;
    if (std.mem.eql(u8, text_component.mText.items, text)) return;
    try text_component.SetText(self.KeepFor(TextComponent), text);
    try self.MarkLayoutDirty(engine_context);
}

/// Removed synchronously, like ClearTransformDirty: a change after the layout pass then tags again instead of being
/// swallowed by a tag still waiting for the end of the frame
pub fn ClearLayoutDirty(self: Entity, engine_context: *EngineContext) !void {
    if (!self.HasComponent(LayoutDirtyTag)) return;
    try self.RemoveComponentSync(engine_context, LayoutDirtyTag);
}

/// The tags a rigid body carries exactly one of. The tag is the record of the body's type: changing the
/// type is adding the new tag, which takes the others off (see OnBodyTypeTagAdded)
pub const BodyTypeTags = [_]type{ StaticBodyTag, KinematicBodyTag, DynamicBodyTag };

/// Brings a rigid body in step with its type tag. One with no tag yet is made dynamic. Then its mass is kept
/// at RigidBodyComponent.MIN_MASS or above, and the inverse mass the solver divides by is worked out, 0
/// unless it is dynamic. A static body also loses any velocity it was given, it never moves.
///
/// Runs whenever a rigid body or a type tag is added (Manager.AddComponent) and after the mass is edited in
/// the components panel, so every way a body comes into being goes through it: code, a file, a template.
/// An entity with a type tag and no rigid body is left alone, it is a tag loaded ahead of its rigid body.
//anyerror: it adds a type tag, whose add hook calls back in here, so the error set can not be inferred
pub fn SyncRigidBody(self: Entity, engine_context: *EngineContext) anyerror!void {
    const rigid_body = self.GetComponentMut(RigidBodyComponent) orelse return;

    if (!self.HasBodyTypeTag()) {
        //adding the tag comes back through here (OnBodyTypeTagAdded), which does the rest
        _ = try self.AddComponent(engine_context, DynamicBodyTag{});
        return;
    }

    rigid_body._Mass = @max(rigid_body._Mass, RigidBodyComponent.MIN_MASS);
    rigid_body._InvMass = if (self.HasComponent(DynamicBodyTag)) 1.0 / rigid_body._Mass else 0.0;

    if (self.HasComponent(StaticBodyTag)) {
        rigid_body._Velocity = std.mem.zeroes(Vec3(f32));
        rigid_body._Force = std.mem.zeroes(Vec3(f32));
    }
}

/// Called by Manager.AddComponent for any of BodyTypeTags. The new tag replaces whichever type the body
/// had. The removals are synchronous on purpose: a deferred one would leave two type tags on the entity until
/// end of frame, and a physics step before then would find the body in two type queries at once.
pub fn OnBodyTypeTagAdded(self: Entity, engine_context: *EngineContext, comptime added_tag: type) !void {
    inline for (BodyTypeTags) |tag_type| {
        if (tag_type != added_tag and self.HasComponent(tag_type)) try self.RemoveComponentSync(engine_context, tag_type);
    }
    //a MoveTo asked of the old type isn't carried over to the new one
    if (self.GetComponentMut(RigidBodyComponent)) |rigid_body| rigid_body._MoveTarget = null;
    try self.SyncRigidBody(engine_context);
}

/// Makes a rigid body the type of the given tag (one of BodyTypeTags). The way to change a type from code:
/// adding the tag directly works as well, but not when the body already has it, the same as adding any
/// component an entity already carries
pub fn SetBodyType(self: Entity, engine_context: *EngineContext, comptime body_type_tag: type) !void {
    if (self.HasComponent(body_type_tag)) return;
    _ = try self.AddComponent(engine_context, body_type_tag{});
}

/// Sets a rigid body's mass, kept at RigidBodyComponent.MIN_MASS or above, and the inverse mass with it.
/// The way to change a mass from code. Does nothing on an entity with no rigid body
pub fn SetMass(self: Entity, engine_context: *EngineContext, mass: f32) !void {
    const rigid_body = self.GetComponentMut(RigidBodyComponent) orelse return;
    rigid_body._Mass = @max(mass, RigidBodyComponent.MIN_MASS);
    try self.SyncRigidBody(engine_context);
}

pub fn HasBodyTypeTag(self: Entity) bool {
    inline for (BodyTypeTags) |tag_type| {
        if (self.HasComponent(tag_type)) return true;
    }
    return false;
}

/// Takes the body type tag off, for when the RigidBodyComponent is going away (Manager.OnComponentRemoved runs it
/// just before the body comes off).
pub fn ClearBodyTags(self: Entity, engine_context: *EngineContext) !void {
    inline for (BodyTypeTags) |tag_type| {
        if (self.HasComponent(tag_type)) try self.RemoveComponentSync(engine_context, tag_type);
    }
}

pub fn _CalculateWorldTransform(self: Entity) void {
    if (self.GetComponentMut(TransformComponent)) |transform| {
        var translation_out = transform.GetTranslation();
        var rotation_out = transform.GetRotation();
        var scale_out = transform.GetScale();

        var child_component = self.GetComponent(EntityChildComponent);

        //walk all the way to the root. an ancestor without a TransformComponent (a convenience
        //entity that only carries a bundle of components) contributes nothing, but it never stops
        //the walk: the whole chain still has to propagate through it.
        while (child_component != null) {
            const parent_entity = Entity{ .mID = child_component.?.mParent, .mManager = self.mManager };

            if (parent_entity.GetComponent(TransformComponent)) |parent_transform| {
                //the same three rules PhysicsManager.CalculateEntityTransform uses, in the same
                //order: the position so far is an offset in this parent's space, so it is scaled and
                //turned by the parent before the parent's own translation is added; rotations multiply
                //parent-first; scales multiply. Applying every ancestor's local transform in turn,
                //nearest first, gives the same answer that pass gets from the parent's cached world
                //transform.
                translation_out = parent_transform.GetTranslation().AddVec(translation_out.MulVec(parent_transform.GetScale()).QuatRotate(parent_transform.GetRotation()));
                rotation_out = parent_transform.GetRotation().MulQuat(rotation_out);
                scale_out = scale_out.MulVec(parent_transform.GetScale());
            }

            child_component = parent_entity.GetComponent(EntityChildComponent);
        }

        transform._InternalData.WorldPosition = translation_out;
        transform._InternalData.WorldRotation = rotation_out;
        transform._InternalData.WorldScale = scale_out;
        transform._KeepLast();
    }
}

pub fn CreateEntityConfig(self: Entity, engine_context: *EngineContext, config: CreateConfig) !void {
    if (config.bAddUUID) {
        const io_source = std.Random.IoSource{ .io = engine_context.Io() };
        const new_random = io_source.interface();
        const new_uuid_component = try self.AddComponent(engine_context, UUIDComponent{ .ID = new_random.int(u64) });
        try self.mManager.mEManager.AddUUID(self.mManager.mEManager.mECSManager.Keep(), new_uuid_component.ID, self.mID);
    }
    if (config.bAddName) {
        var new_name_component: NameComponent = .empty;
        _ = try new_name_component.mName.print(self.KeepFor(NameComponent), "New Entity", .{});
        _ = try self.AddComponent(engine_context, new_name_component);
    }
    if (config.bAddTransform) {
        _ = try self.AddComponent(engine_context, TransformComponent{});
    }
}

pub const AddComponentScript = Core.AddComponentScript;

pub const IsActive = Core.IsActive;

pub const Invalidate = Core.Invalidate;

pub const IsIDValid = Core.IsIDValid;

pub const Eq = Core.Eq;
pub const MoveBefore = Core.MoveBefore;
pub const SetParent = Core.SetParent;
pub const GetParent = Core.GetParent;
pub const IsInside = Core.IsInside;
pub const SetTag = Core.SetTag;
