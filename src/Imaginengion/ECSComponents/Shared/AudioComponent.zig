const std = @import("std");
const Inspector = @import("../../UI/Inspector.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const JsonUtils = @import("../../Serializer/JsonUtils.zig");
const Assets = @import("../AComponents.zig");
const FileMetaData = Assets.FileMetaData;
const Bus = @import("../../ECSObjects/Bus.zig");
const Voice = @import("../../ECSObjects/Voice.zig");
const BusNameComponent = @import("../VComponents.zig").NameComponent;
const UUIDComponent = @import("../Shared/UUIDComponent.zig");
const Serializer = @import("../../Serializer/Serializer.zig");
const EngineContext = @import("../../Core/EngineContext.zig");
const LeaveHow = @import("../../ECS/InternalComponentArray.zig").LeaveHow;


const AudioComponent = @This();

pub const AudioType = enum(u8) {
    Audio2D = 0,
    Audio3D = 1,
};

pub const Editable: bool = true;
/// Not yet: it holds the first of the voices playing it (timeline plan, step 4)
pub const InTimeline = false;
pub const Name: []const u8 = "AudioComponent";

/// What it holds, and what as (AssetsUsed)
pub const UsedAssets = .{.{ "mAudioAsset", @import("../AComponents.zig").AudioAsset }};

//how the sound should be played. The playing itself is done by voices in the AudioManager (see PlayVoice). Attached
//voices read these live, so one component can be playing any number of voices at once and editing it changes them all
mAudioType: AudioType = .Audio2D,
mAudioAsset: AssetHandle = .uninit,
mVolume: f32 = 1.0,
mPitch: f32 = 1.0,
mLoop: bool = false,
/// The bus its voices play into. Uninit means Master, and so does a bus that has since been deleted
mBus: Bus = .uninit,
/// The UUID read for mBus while that bus isn't loaded, so saving before it is doesn't lose it. A bus deleted once it was
/// loaded is gone: that plays into Master, and saves as Master
mWaitingBusUUID: ?u64 = null,

/// true: the voices this plays are attached. They read the settings above live and stop with the component (its
/// entity destroyed, it removed, or StopVoices). For sounds that belong to something: an engine hum, dialogue.
/// false: they are detached one-shots. They take a copy of the asset and volume when they start and play to the end
/// even if the entity is gone. For death screams, pickups, impacts. Can not loop, since nothing could stop them
mStopWithSource: bool = true,

/// The first of the attached voices this component is playing, listed on from there through VoiceComponent.mNextVoice.
/// Uninit while it plays none. Not saved, and a copy starts with none, since the voices are the original's
mFirstVoice: Voice = .uninit,

/// Stops every attached voice this component started. They fade out from the next mix on
pub fn StopVoices(self: *AudioComponent) void {
    if (self.mFirstVoice.IsIDValid()) self.mFirstVoice.mManager.OrphanVoices(self);
}

/// The ECS deinits a component however it goes: removed, its object deleted, or its whole world cleared, so this is
/// where its attached voices find out
pub fn Deinit(self: *AudioComponent, _: *EngineContext, _: std.mem.Allocator) void {
    self.StopVoices();
    self.mAudioAsset.ReleaseAsset();
}

/// It goes to a Timeline's graveyard rather than being deinitialized: its attached voices stop all the same
pub fn LeaveWorld(self: *AudioComponent, _: *EngineContext, _: LeaveHow) void {
    self.StopVoices();
}

pub fn Clone(self: *const AudioComponent, _: *EngineContext, _: std.mem.Allocator) !AudioComponent {
    var new_component = self.*;

    // the copy releases the asset itself, so it needs its own reference
    new_component.mAudioAsset.RetainAsset();

    //the original's voices are not the copy's
    new_component.mFirstVoice = .uninit;

    return new_component;
}
pub fn UIRender(self: *AudioComponent, ui: *Inspector.Builder) !void {
    try ui.Float(&self.mVolume, "Volume", .{ .Speed = 0.01, .Min = 0, .Max = 1, .Decimals = 2 });
    try ui.Float(&self.mPitch, "Pitch", .{ .Speed = 0.01, .Min = 0.1, .Max = 4, .Decimals = 2 });
    try ui.Bool(&self.mLoop, "Looping", .{});
    try ui.Bool(&self.mStopWithSource, "Stop With Source", .{});
    try ui.Enum(AudioType, &self.mAudioType, "Audio Type", .{});
    try ui.Separator();
    try ui.Asset(&self.mAudioAsset, "Audio", &.{ ".mp3", ".wav", ".flac" }, .{});

    //the buses as they are now: one added while this is shown appears the next time it is built
    var buses: std.ArrayList(Bus) = .empty;
    try BusesInOrder(ui.mEngineContext.Scratch(), ui.mEngineContext.mAudioManager.GetMasterBus(), &buses);
    const names = try ui.mEngineContext.Scratch().alloc([]const u8, buses.items.len);
    for (buses.items, names) |bus, *name| name.* = if (bus.GetComponent(BusNameComponent)) |bus_name| bus_name.mName.items else "Bus";
    try ui.Choice(&self.mBus, "Bus", names, &BUS_ACCESS, .{});
}

/// `bus` and every bus under it, each before the ones under it: the order the Bus dropdown lists them in
fn BusesInOrder(scratch_allocator: std.mem.Allocator, bus: Bus, buses: *std.ArrayList(Bus)) !void {
    try buses.append(scratch_allocator, bus);
    var children = bus.GetIterator(.Child);
    while (children.next()) |child| try BusesInOrder(scratch_allocator, child, buses);
}

/// Where `target` comes in BusesInOrder from `bus`, counting on from `next`
fn BusIndex(bus: Bus, target: Bus.Type, next: *usize) ?usize {
    if (bus.mID == target) return next.*;
    next.* += 1;
    var children = bus.GetIterator(.Child);
    while (children.next()) |child| {
        if (BusIndex(child, target, next)) |index| return index;
    }
    return null;
}

/// The bus at `index` in BusesInOrder from `bus`, counting on from `next`
fn BusAt(bus: Bus, index: usize, next: *usize) ?Bus {
    if (next.* == index) return bus;
    next.* += 1;
    var children = bus.GetIterator(.Child);
    while (children.next()) |child| {
        if (BusAt(child, index, next)) |found| return found;
    }
    return null;
}

/// The bus as its place in the Bus dropdown. No bus picked (uninit) plays through Master, the first
const BUS_ACCESS = Inspector.Access{
    .Read = struct {
        fn Read(field: *anyopaque) Inspector.Value {
            const bus: *Bus = @ptrCast(@alignCast(field));
            if (bus.mID == Bus.NullObject) return .{ .Choice = 0 };
            var next: usize = 0;
            return .{ .Choice = BusIndex(bus.mManager.GetMasterBus(), bus.mID, &next) orelse 0 };
        }
    }.Read,
    .Write = struct {
        fn Write(engine_context: *EngineContext, _: std.mem.Allocator, field: *anyopaque, written: Inspector.Value) anyerror!void {
            const bus: *Bus = @ptrCast(@alignCast(field));
            var next: usize = 0;
            if (BusAt(engine_context.mAudioManager.GetMasterBus(), written.Choice, &next)) |picked| bus.* = picked;
        }
    }.Write,
};

pub fn jsonStringify(self: *const AudioComponent, jw: anytype) !void {
    try jw.beginObject();

    try jw.objectField("AudioType");
    try jw.write(self.mAudioType);
    try jw.objectField("Audio");
    try jw.write(self.mAudioAsset);
    try jw.objectField("Volume");
    try jw.write(self.mVolume);
    try jw.objectField("Pitch");
    try jw.write(self.mPitch);
    try jw.objectField("Loop");
    try jw.write(self.mLoop);
    try jw.objectField("StopWithSource");
    try jw.write(self.mStopWithSource);

    //a bus is saved as its UUID, and turned back into the bus once the project's buses are loaded. Master is left out,
    //since a bus that is not set plays into Master anyway
    if (self.mBus.IsActive() and self.mBus.mID != self.mBus.mManager.GetMasterBus().mID) {
        if (self.mBus.GetComponent(UUIDComponent)) |uuid_component| {
            try jw.objectField("Bus");
            try jw.write(uuid_component.ID);
        }
    } else if (self.mBus.mID == Bus.NullObject) {
        if (self.mWaitingBusUUID) |bus_uuid| {
            try jw.objectField("Bus");
            try jw.write(bus_uuid);
        }
    }

    try jw.endObject();
}

pub fn jsonParse(scratch_allocator: std.mem.Allocator, reader: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(reader.*))!AudioComponent {
    //a key a file does not have keeps the component's default
    const FileData = struct {
        AudioType: AudioType = .Audio2D,
        Audio: AssetHandle = .uninit,
        Volume: f32 = 1.0,
        Pitch: f32 = 1.0,
        Loop: bool = false,
        StopWithSource: bool = true,
        Bus: ?u64 = null,
    };
    const file_data = try std.json.innerParse(FileData, scratch_allocator, reader, options);

    if (file_data.Bus) |bus_uuid| {
        const engine_context = JsonUtils.EngineContextFromAllocator(scratch_allocator);
        const serializer = &engine_context.mSerializer;
        std.debug.assert(serializer.mCurrDeserialize.requester != .Bus);
        try serializer.AddResolveReq(engine_context.Keep(), .{
            .Requester = serializer.mCurrDeserialize.requester,
            .UUID = bus_uuid,
            .Resolve = ResolveBusRef,
        });
    }

    return .{
        .mAudioType = file_data.AudioType,
        .mAudioAsset = file_data.Audio,
        .mVolume = file_data.Volume,
        .mPitch = file_data.Pitch,
        .mLoop = file_data.Loop,
        .mStopWithSource = file_data.StopWithSource,
        .mWaitingBusUUID = file_data.Bus,
    };
}

fn ResolveBusRef(requester: Serializer.Requester, bus_uuid: u64, _: u32) bool {
    //the component may have been removed since the request was made, nothing left to resolve
    const audio_component = switch (requester) {
        inline .Entity, .Scene, .Player, .GameContext => |object| object.GetComponentMut(AudioComponent),
        .Bus => unreachable,
    } orelse return true;
    //AddComponent pointed mBus at the AudioManager when the parsed component was added
    const bus = audio_component.mBus.mManager.GetBusByUUID(bus_uuid) orelse return false;
    audio_component.mBus = bus;
    audio_component.mWaitingBusUUID = null;
    return true;
}
