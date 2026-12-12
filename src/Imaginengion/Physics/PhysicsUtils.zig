//! How game code moves a body, by the type of body it is: Dyn for a dynamic one, Kin for a kinematic one. They are the
//! RigidBodyComponent's own helpers reached from the entity, grouped so a type only lists what moves it. A static body
//! has no group, it never moves. They don't check the body's type, so what one does on the other type is what its
//! RigidBodyComponent helper does there. They do nothing on an entity with no rigid body.
//! Each one looks the rigid body up, so there is none for velocity: reading it and then setting it would look the body
//! up twice. Get the RigidBodyComponent once and read or write its velocity there:
//!     const body = owner.GetComponentMut(IM.EntityComponents.RigidBodyComponent) orelse return .Continue;
//!     body._Velocity.y = self.JumpSpeed;
const Entity = @import("../ECSObjects/Entity.zig");
const RigidBodyComponent = @import("../ECSComponents/EComponents.zig").RigidBodyComponent;
const Vec3 = @import("../Math/MathTypes.zig").Vec3;

/// A dynamic body: moved by forces, gravity and its velocity, and pushed by what it hits
pub const Dyn = struct {
    /// See RigidBodyComponent.ApplyForce: it pushes for one physics step
    pub fn ApplyForce(entity: Entity, force: Vec3(f32)) void {
        const rigid_body = entity.GetComponentMut(RigidBodyComponent) orelse return;
        rigid_body.ApplyForce(force);
    }

    /// See RigidBodyComponent.ApplyImpulse
    pub fn ApplyImpulse(entity: Entity, impulse: Vec3(f32)) void {
        const rigid_body = entity.GetComponentMut(RigidBodyComponent) orelse return;
        rigid_body.ApplyImpulse(impulse);
    }
};

/// A kinematic body: moved by its velocity alone, which code sets. Nothing pushes it, and static and kinematic bodies
/// its collision filter blocks stop it
pub const Kin = struct {
    /// See RigidBodyComponent.MoveTo: it arrives by the end of the next physics step, then stops
    pub fn MoveTo(entity: Entity, target: Vec3(f32)) void {
        const rigid_body = entity.GetComponentMut(RigidBodyComponent) orelse return;
        rigid_body.MoveTo(target);
    }
};
