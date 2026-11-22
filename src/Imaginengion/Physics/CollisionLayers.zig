//! The names of the collision layers, the bits of a collider's CollisionFilter masks (Core/LayerNames.zig). Physics only
//! ever sees the bits: the names are shown on a collider's checkboxes and renamed in the Collision Layer Names panel.
//! Kept per project, in ProjectSettings/CollisionLayers.json
pub const CollisionLayers = @import("../Core/LayerNames.zig").LayerNames(32, "CollisionLayers");
