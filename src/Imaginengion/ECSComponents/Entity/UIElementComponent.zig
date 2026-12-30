const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const UIElement = @import("../../ECSObjects/UIElement.zig");
const UIManager = @import("../../UI/UIManager.zig");
const UIComponents = @import("../UIComponents.zig");
const LeaveHow = @import("../../ECS/InternalComponentArray.zig").LeaveHow;
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const RefMap = @import("../../ECSObjects/ECSObject.zig").RefMap;
const UIElementComponent = @This();

pub const Editable: bool = true;
/// Only which UI element is the entity's, which never changes: the element's own components are gone back over
pub const InTimeline = false;
pub const Name: []const u8 = "UIElementComponent";

/// Gives the entity a UI element: the UI-only side of it, kept in its world's UIManager (see UIElement.zig), which holds
/// what the entity does as UI, such as being typed into or opening as a popup. Edited in the Components
/// panel, which shows the element's components among the entity's own and gives it this with the first of them. The
/// element is made for it when the component is added, and every copy of the entity (duplicate, template, a copied
/// world) gets an element of its own. Saved with the element's components inside it
mElement: UIElement = .uninit,
/// For a component just copied from another: that one's element, which this one gets a copy of once it is on an entity
/// (UIManager.Adopt), in that entity's world. uninit from then on
mCopyOf: UIElement = .uninit,

/// The element goes with the component, with its world's next deletes. The ECS deinits a component however it goes: removed,
/// its entity deleted (or a parent of it), or its whole world cleared, as stopping play does. Nothing else holds an
/// element, so this is the only place one is let go of
pub fn Deinit(self: *UIElementComponent, engine_context: *EngineContext, _: std.mem.Allocator) void {
    if (!self.mElement.IsActive()) return;
    self.mElement.Delete(engine_context) catch |err| {
        std.log.err("A UI element could not be deleted with its entity's UIElementComponent: {s}", .{@errorName(err)});
    };
}

/// It goes to a Timeline's graveyard rather than being deinitialized. The element goes too when it is taken off, as in Deinit:
/// the Timeline has it back for itself, under the same id. Going back and forward moves the element there and back too
pub fn LeaveWorld(self: *UIElementComponent, engine_context: *EngineContext, how: LeaveHow) void {
    if (how == .TakenOff) self.Deinit(engine_context, undefined);
}

/// It is forgotten by a Timeline, and so is its element, which is in the graveyard on its own. The element's id may be a new
/// one's in the world by now, which this has nothing to do with
pub fn ForgetWorld(self: *UIElementComponent) void {
    self.mElement = .uninit;
}

/// A copy gets an element of its own with the same settings once it is on an entity (UIManager.Adopt): which world it goes
/// in isn't known before
pub fn Clone(self: *const UIElementComponent, _: *EngineContext, _: std.mem.Allocator) !UIElementComponent {
    return .{ .mCopyOf = if (self.mElement.IsActive()) self.mElement else self.mCopyOf };
}

/// A copy in a template's copy: what its element's components point at in the template is pointed at the copies
pub fn RemapRefs(self: *UIElementComponent, ref_map: *const RefMap) void {
    if (!self.mElement.IsActive()) return;
    inline for (UIComponents.SerializeList) |component_type| {
        if (@hasDecl(component_type, "RemapRefs")) {
            if (self.mElement.GetComponentMut(component_type)) |component| component.RemapRefs(ref_map);
        }
    }
}

/// The element's components, as an object of component name -> component
pub fn jsonStringify(self: *const UIElementComponent, jw: anytype) !void {
    try jw.beginObject();
    if (self.mElement.IsActive()) {
        inline for (UIComponents.SerializeList) |component_type| {
            if (self.mElement.GetComponent(component_type)) |component| {
                try jw.objectField(component_type.Name);
                try jw.write(component);
            }
        }
    }
    try jw.endObject();
}

/// Makes the element as it reads it, so its components have somewhere to go: in the world of the entity being read. That it
/// belongs to that entity is set once the component is on it
pub fn jsonParse(scratch_allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(source.*))!UIElementComponent {
    const engine_context = JsonUtils.EngineContextFromAllocator(scratch_allocator);
    const entity = engine_context.mSerializer.mCurrDeserialize.requester.Entity;
    const element = UIManager.Of(entity).NewElement(engine_context) catch return error.OutOfMemory;
    //a file that fails to read part way leaves no element behind that nothing would ever delete
    errdefer element.Delete(engine_context) catch {};

    //what each of its components owns is that component's array's in the UIManager's ECS (JsonUtils.KeepFromAllocator)
    const outer_keep = engine_context.mSerializer.mCurrDeserialize.keep;
    defer engine_context.mSerializer.mCurrDeserialize.keep = outer_keep;

    if (.object_begin != try source.next()) return error.UnexpectedToken;
    while (true) {
        const key = switch (try source.nextAllocMax(scratch_allocator, .alloc_if_needed, options.max_value_len.?)) {
            .object_end => break,
            inline .string, .allocated_string => |slice| slice,
            else => return error.UnexpectedToken,
        };
        inline for (UIComponents.SerializeList) |component_type| {
            if (std.mem.eql(u8, key, component_type.Name)) {
                engine_context.mSerializer.mCurrDeserialize.keep = element.KeepFor(component_type);
                const component = try std.json.innerParse(component_type, scratch_allocator, source, options);
                _ = element.AddComponent(engine_context, component) catch return error.OutOfMemory;
                break;
            }
        } else {
            return error.UnknownField;
        }
    }
    return .{ .mElement = element };
}
