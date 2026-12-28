const std = @import("std");

const EngineContext = @import("../Core/EngineContext.zig");
const Tracy = @import("../Core/Tracy.zig");

const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const Bus = @import("../ECSObjects/Bus.zig");
const VComponents = @import("../ECSComponents/VComponents.zig");

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const UUIDComponent = EntityComponents.UUIDComponent;
const WorldRandom = @import("../Core/WorldRandom.zig");
const TransformComponent = EntityComponents.TransformComponent;
const EntityChildComponent = @import("../ECS/Components.zig").ChildComponent(Entity.Type);
const SceneComponents = @import("../ECSComponents/SComponents.zig");
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const GameContextComponents = @import("../ECSComponents/GCComponents.zig");
const ScriptComponent = @import("../ECSComponents/Shared/ScriptComponent.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../ECSObjects/ECSObject.zig");
const ScriptValues = @import("../Scripts/ScriptValues.zig");

const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;

const STRINGIFY_OPTIONS: std.json.Stringify.Options = .{ .whitespace = .indent_2 };
const PARSE_OPTIONS: std.json.ParseOptions = .{
    .allocate = .alloc_if_needed,
    .max_value_len = std.json.default_max_value_len,
};

// File layout, the same for every object type (entity, scene, player, game context):
// {
//   "<Component.Name>": { component json }, ...
//   "Scripts": [ { "Script": script file, "Values": { variable name: value, ... } }, ... ],
//   "Children": [ { object of the same type }, ... ],
//   "Entities": [ { entity }, ... ]    (scenes only, the scene's top level entities)
// }
// Objects read from a file are created with their type's BlankConfig, since every component comes from the file

//==================================SERIALIZING ==================================================
/// What is written differently for the root of a template file (see SerializeTmpl)
const TmplRoot = struct {
    mUUID: u64,
};

pub fn SerializeECSObject(engine_context: *EngineContext, object: anytype, abs_path: []const u8) !void {
    try WriteObjectFile(engine_context, object, abs_path, null);
}

/// Writes the object and everything under it as a template file. The root gets a new UUID, so the file never shares
/// one with the object it was made from, and a reset transform, so the template sits at the origin (a copy is placed
/// by its own transform). Everything under the root is written as it is.
pub fn SerializeTmpl(engine_context: *EngineContext, object: anytype, abs_path: []const u8) !void {
    const io_source = std.Random.IoSource{ .io = engine_context.Io() };
    try WriteObjectFile(engine_context, object, abs_path, .{ .mUUID = io_source.interface().int(u64) });
}

fn WriteObjectFile(engine_context: *EngineContext, object: anytype, abs_path: []const u8, tmpl_root: ?TmplRoot) !void {
    const zone = Tracy.ZoneInit("TextSerializer::SerializeECSObject(" ++ Tracy.ShortTypeName(@TypeOf(object)) ++ ")", @src());
    defer zone.Deinit();
    zone.Text(abs_path);

    const scratch_allocator = engine_context.Scratch();

    var out: std.Io.Writer.Allocating = .init(scratch_allocator);
    defer out.deinit();

    var write_stream: std.json.Stringify = .{ .writer = &out.writer, .options = STRINGIFY_OPTIONS };
    try SerializeObject(&write_stream, scratch_allocator, object, tmpl_root);

    //write the whole file at once so a failed serialize never leaves a half written file behind
    try std.Io.Dir.cwd().writeFile(engine_context.Io(), .{ .sub_path = abs_path, .data = out.written() });
}

/// Writes object and everything under it as one value into a stream the caller owns, for objects that are saved as
/// part of another file rather than in one of their own (e.g. the bus tree in the project's audio settings)
pub fn WriteObject(write_stream: *std.json.Stringify, scratch_allocator: std.mem.Allocator, object: anytype) !void {
    try SerializeObject(write_stream, scratch_allocator, object, null);
}

/// tmpl_root is only set for the root of a template file, never for what is under it
fn SerializeObject(write_stream: *std.json.Stringify, scratch_allocator: std.mem.Allocator, object: anytype, tmpl_root: ?TmplRoot) anyerror!void {
    const obj_t = @TypeOf(object);

    try write_stream.beginObject();

    inline for (comptime SerializeList(obj_t)) |component_type| {
        if (object.GetComponent(component_type)) |component| {
            try write_stream.objectField(component_type.Name);
            if (tmpl_root != null and component_type == UUIDComponent) {
                try write_stream.write(UUIDComponent{ .ID = tmpl_root.?.mUUID });
            } else if (tmpl_root != null and component_type == TransformComponent) {
                try write_stream.write(TransformComponent.empty);
            } else {
                try write_stream.write(component);
            }
        }
    }

    //script children only hold their ScriptComponent (the script and its variables) + hook tags AddScript recreates.
    //object types that scripts can't be added to (e.g. a bus) have none to write, the same check DeserializeObject makes
    if (comptime @hasDecl(obj_t, "AddScript")) {
        var script_iter = object.GetIterator(.Script);
        if (script_iter.next()) |first_script| {
            try write_stream.objectField("Scripts");
            try write_stream.beginArray();
            try write_stream.write(first_script.GetComponent(ScriptComponent).?);
            while (script_iter.next()) |script| {
                try write_stream.write(script.GetComponent(ScriptComponent).?);
            }
            try write_stream.endArray();
        }
    }

    var child_iter = object.GetIterator(.Child);
    if (child_iter.next()) |first_child| {
        try write_stream.objectField("Children");
        try write_stream.beginArray();
        try SerializeObject(write_stream, scratch_allocator, first_child, null);
        while (child_iter.next()) |child| {
            try SerializeObject(write_stream, scratch_allocator, child, null);
        }
        try write_stream.endArray();
    }

    if (obj_t == Scene) {
        try SerializeSceneEntities(write_stream, scratch_allocator, object);
    }

    try write_stream.endObject();
}

fn SerializeSceneEntities(write_stream: *std.json.Stringify, scratch_allocator: std.mem.Allocator, scene: Scene) !void {
    //only the top level entities, children are written by their parent
    const EntitySceneQuery = GroupQuery{ .Component = EntitySceneComponent };
    const EntityChildQuery = GroupQuery{ .Component = EntityChildComponent };
    const entity_list = try scene.GetEntityGroup(scratch_allocator, .{
        .Not = .{
            .mFirst = &EntitySceneQuery,
            .mSecond = &EntityChildQuery,
        },
    });

    if (entity_list.items.len == 0) return;

    try write_stream.objectField("Entities");
    try write_stream.beginArray();
    for (entity_list.items) |entity_id| {
        try SerializeObject(write_stream, scratch_allocator, scene.GetEntity(entity_id), null);
    }
    try write_stream.endArray();
}
//========================================= END SERIALIZING ===============================================

//====================================== DESRIALIZING ========================================================
pub fn DeserializeECSObj(engine_context: *EngineContext, object: anytype, abs_path: []const u8) !void {
    const zone = Tracy.ZoneInit("TextSerializer::DeserializeECSObj(" ++ Tracy.ShortTypeName(@TypeOf(object)) ++ ")", @src());
    defer zone.Deinit();
    zone.Text(abs_path);

    const scratch_allocator = engine_context.Scratch();

    const contents = try std.Io.Dir.cwd().readFileAlloc(engine_context.Io(), abs_path, scratch_allocator, .unlimited);

    var scanner = std.json.Scanner.initCompleteInput(scratch_allocator, contents);
    defer scanner.deinit();

    try DeserializeObject(engine_context, &scanner, object);

    if (.end_of_document != try scanner.next()) return error.UnexpectedToken;

    //what the file brought in, and what the file or the world already has that has been waiting for it
    if (comptime @hasDecl(@TypeOf(object), "AddScript")) try object.mManager.RelinkRefs(engine_context);
}

/// Reads one object written by WriteObject from a stream the caller owns into object, which should be blank
pub fn ReadObject(engine_context: *EngineContext, scanner: *std.json.Scanner, object: anytype) !void {
    try DeserializeObject(engine_context, scanner, object);
}

fn DeserializeObject(engine_context: *EngineContext, scanner: *std.json.Scanner, object: anytype) anyerror!void {
    const obj_t = @TypeOf(object);

    if (.object_begin != try scanner.next()) return error.UnexpectedToken;

    while (true) {
        const key = switch (try scanner.nextAlloc(engine_context.Scratch(), .alloc_if_needed)) {
            .object_end => return,
            inline .string, .allocated_string => |slice| slice,
            else => return error.UnexpectedToken,
        };

        if (try DeserializeComponent(engine_context, scanner, object, key)) continue;

        if (std.mem.eql(u8, key, "Scripts")) {
            //object types that scripts can't be added to yet have nothing that could have written these
            if (comptime @hasDecl(obj_t, "AddScript")) {
                try DeserializeScripts(engine_context, scanner, object);
            } else {
                std.log.warn("Skipping scripts while deserializing {s}, it can not have scripts yet", .{@typeName(obj_t)});
                try scanner.skipValue();
            }
        } else if (std.mem.eql(u8, key, "Children")) {
            try DeserializeChildren(engine_context, scanner, object);
        } else if (obj_t == Scene and std.mem.eql(u8, key, "Entities")) {
            try DeserializeSceneEntities(engine_context, scanner, object);
        } else {
            std.log.err("Unknown key '{s}' while deserializing {s}", .{ key, @typeName(obj_t) });
            return error.UnknownField;
        }
    }
}

/// Returns false if key is not the name of a serializable component for this object type
fn DeserializeComponent(engine_context: *EngineContext, scanner: *std.json.Scanner, object: anytype, key: []const u8) !bool {
    inline for (comptime SerializeList(@TypeOf(object))) |component_type| {
        if (std.mem.eql(u8, key, component_type.Name)) {
            //components that need to know their owner while parsing (e.g. to request UUID resolves) read it from here, and
            //what they own is taken from the object's Keep, which frees it. Put back after, for the object this is inside of
            const outer = engine_context.mSerializer.mCurrDeserialize;
            engine_context.mSerializer.mCurrDeserialize = .{ .requester = .Init(object), .keep = object.KeepFor(component_type) };
            defer engine_context.mSerializer.mCurrDeserialize = outer;

            //parse first then add, so AddComponent can hook up the manager pointers of the parsed value
            const parsed = try std.json.innerParse(component_type, engine_context.Scratch(), scanner, PARSE_OPTIONS);
            const new_component = try object.AddComponent(engine_context, parsed);
            if (@hasDecl(component_type, "PostParse")) {
                try new_component.PostParse(engine_context, object);
            }
            return true;
        }
    }
    return false;
}

/// One of an object's "Scripts", as ScriptComponent.jsonStringify writes it
const ScriptEntry = struct {
    Script: AssetHandle = .uninit,
    /// the script's variables by name, set once the script is added and has them, or waiting for it to
    Values: ?std.json.Value = null,
};

fn DeserializeScripts(engine_context: *EngineContext, scanner: *std.json.Scanner, object: anytype) !void {
    if (.array_begin != try scanner.next()) return error.UnexpectedToken;
    //the components come first in the file, so it has its UUID already
    const uuid: ?u64 = if (object.GetComponent(UUIDComponent)) |saved| saved.ID else null;
    var nth: u64 = 0;
    while (try scanner.peekNextTokenType() != .array_end) : (nth += 1) {
        const entry = try std.json.innerParse(ScriptEntry, engine_context.Scratch(), scanner, PARSE_OPTIONS);
        if (!entry.Script.IsIDValid()) continue; //the script asset could not be found
        //AddScript creates the script child, its variables and the tags for its hooks from the asset
        const script = try ECSObject.Core(@TypeOf(object)).AddNumberedScript(object, engine_context, entry.Script, if (uuid) |id| WorldRandom.SavedNumber(id, nth) else null);
        if (entry.Values) |values| try ScriptValues.ReadOrWait(engine_context, script, values);
    }
    _ = try scanner.next();
}

/// Reads an array of objects, creating each one as a child of parent, of the same type as parent
fn DeserializeChildren(engine_context: *EngineContext, scanner: *std.json.Scanner, parent: anytype) !void {
    if (.array_begin != try scanner.next()) return error.UnexpectedToken;
    while (try scanner.peekNextTokenType() != .array_end) {
        const new_child = try parent.CreateChild(engine_context, .Entity, @TypeOf(parent).BlankConfig);
        try DeserializeObject(engine_context, scanner, new_child);
    }
    _ = try scanner.next();
}

/// Reads an array of entities, creating each one as a top level entity of the scene
fn DeserializeSceneEntities(engine_context: *EngineContext, scanner: *std.json.Scanner, scene: Scene) !void {
    if (.array_begin != try scanner.next()) return error.UnexpectedToken;
    while (try scanner.peekNextTokenType() != .array_end) {
        const new_entity = try scene.CreateEntity(engine_context, Entity.BlankConfig);
        try DeserializeObject(engine_context, scanner, new_entity);
    }
    _ = try scanner.next();
}
//======================================================= END DESERIALIZING ==============================================================

fn SerializeList(comptime obj_t: type) []const type {
    if (obj_t == Entity) {
        return &EntityComponents.SerializeList;
    } else if (obj_t == Scene) {
        return &SceneComponents.SerializeList;
    } else if (obj_t == Player) {
        return &PlayerComponents.SerializeList;
    } else if (obj_t == GameContext) {
        return &GameContextComponents.SerializeList;
    } else if (obj_t == Bus) {
        return &VComponents.SerializeList;
    } else {
        @compileError(std.fmt.comptimePrint("Serializing {s} is not supported yet", .{@typeName(obj_t)}));
    }
}
