const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const ObjectRef = @import("../Entity/ObjectRefComponent.zig").Ref;
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const Bus = @import("../../ECSObjects/Bus.zig");
const Voice = @import("../../ECSObjects/Voice.zig");
const VoiceComponent = @This();

pub const Name: []const u8 = "VoiceComponent";

//what every voice has. How it should sound is a modifier read from somewhere else: an attached voice reads its
//source's AudioComponent live, a detached voice reads its own copies (VoiceAssetComponent, VolumeComponent, ...)

/// The object (entity, scene, player or game context) whose AudioComponent this voice plays, if it is attached. Cleared as
/// the component goes (AudioManager.StopVoicesOf); one that isn't there for another reason, its world having gone back to
/// before it was, counts as gone too. Null for a detached voice, which does not care what happens to the object that
/// started it, and for an orphaned one
mSource: ?ObjectRef = null,
/// Was attached, and has lost its source (mSource is null). Fades out what it played last
mOrphaned: bool = false,

//what a tick of the game did to it that may still be taken back (AudioManager.HoldTick). Both over once the tick is settled
/// It was started: it isn't heard yet
mStartWaits: bool = false,
/// It was stopped, or its source's component went: it plays on as it did
mStopWaits: bool = false,

/// Frames into the asset this voice has played. Fractional, since a pitch other than 1 moves it by part of a frame
mCursor: f64 = 0.0,

//what the voice played in the last mix. An orphaned voice has lost its source, so it fades out on these instead, and
//a changed volume slides over from mLastVolume rather than jumping. Nothing here holds the asset: an orphaned voice
//only reads it for the few ms of its fade, and the asset manager keeps an asset around longer than that

/// The asset it read from
mAssetID: AssetHandle.Type = AssetHandle.NullObject,
/// The volume the last mix ended on
mLastVolume: f32 = 1.0,
/// The pitch it read at
mLastPitch: f32 = 1.0,
/// Whether it looped
mLastLoop: bool = false,
/// The bus it played into, or NullObject for Master. Set once for a detached voice, which keeps the bus its source
/// had when it started
mBusID: Bus.Type = Bus.NullObject,

pub fn Deinit(_: *VoiceComponent, _: *EngineContext, _: std.mem.Allocator) void {}
