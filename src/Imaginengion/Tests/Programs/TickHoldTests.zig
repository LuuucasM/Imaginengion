//! What a tick does that can't be taken back, a sound heard and quitting, waits until the tick can't be either
//! (Programs/TickRerun.zig, AudioManager.HoldTick): a tick run again leaves none of it doubled and none of what didn't happen
//! after all. A real sound is mixed, with no sound card. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const GameTick = @import("../../Programs/GameTick.zig");
const TickRerun = @import("../../Programs/TickRerun.zig");
const TickInput = @import("../../Inputs/TickInput.zig");
const AudioManager = @import("../../AudioManager/AudioManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Voice = @import("../../ECSObjects/Voice.zig");
const VComponents = @import("../../ECSComponents/VComponents.zig");
const VoiceComponent = VComponents.VoiceComponent;
const VoiceFadeComponent = VComponents.VoiceFadeComponent;
const VolumeComponent = VComponents.VolumeComponent;
const BusComponent = VComponents.BusComponent;
const AudioComponent = @import("../../ECSComponents/Shared/AudioComponent.zig");
const AudioAsset = @import("../../ECSComponents/AComponents.zig").AudioAsset;
const EngineFiles = @import("../../GameBuild/EngineFiles.zig");
const TestAssetManager = @import("../TestAssetManager.zig");

/// A pass exactly a tick long, and a little over so rounding can't tip it under
const TICK: f32 = 1.0 / 60.0 + 0.00001;
const SHORT: f32 = 0.001;

/// A game with something that can sound, whose ticks do what the test gives it
const TestGame = struct {
    mEngineContext: *EngineContext,
    mWorld: *WorldManager,
    mInput: TickInput = .empty,
    mRerun: TickRerun = .empty,
    mSpeaker: Entity = .uninit,
    mVoice: Voice = .uninit,
    /// What tick number mActAt does, told whether a key was pressed in it
    mAct: ?*const fn (*TestGame, bool) anyerror!void = null,
    mActAt: u64 = 0,
    mEnds: bool = false,
    /// How loud the last pass's sound got
    mPeak: f32 = 0,

    fn Init() !*TestGame {
        const engine_context = try std.heap.page_allocator.create(EngineContext);
        engine_context.* = .{};
        try TestAssetManager.Init(engine_context);
        const world = &engine_context.mGameWorld;
        try world.Init(engine_context);
        try engine_context.mAudioManager.InitMixer(engine_context);
        world.mPlayed = true;
        world.mRandom.Start(7, &world.mClocks);
        const self = try std.heap.page_allocator.create(TestGame);
        self.* = .{ .mEngineContext = engine_context, .mWorld = world };
        const scene = try world.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mSpeaker = try scene.CreateEntity(engine_context, Entity.DefaultConfig);
        const sound = try engine_context.mAssetManager.GetAssetHandle(engine_context, .{ .File = .{ .rel_path = EngineFiles.DEFAULT_SOUND, .path_type = .Eng } });
        _ = try engine_context.mAssetManager.GetAsset(engine_context, AudioAsset, sound.mID, .Now);
        _ = try self.mSpeaker.AddComponent(engine_context, AudioComponent{ .mAudioAsset = sound });
        try world.ProcessDeletes(engine_context);
        try self.Pass(TICK);
        return self;
    }

    fn Deinit(self: *TestGame) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mInput.Deinit(keep_allocator);
        self.mRerun.Deinit(keep_allocator);
        self.mWorld.Deinit(engine_context);
        engine_context.mAudioManager.DeinitMixer(engine_context);
        engine_context.mSerializer.Deinit(keep_allocator);
        TestAssetManager.Deinit(engine_context);
        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    pub fn HandOutInput(self: *TestGame, _: *EngineContext, input: *const TickInput) !void {
        const act = self.mAct orelse return;
        if (self.mWorld.mClocks.mTick == self.mActAt) try act(self, input.HasPress());
    }

    pub fn IsPlaying(self: *const TestGame) bool {
        return !self.mEnds;
    }

    pub fn BeforeTick(self: *TestGame, engine_context: *EngineContext) !void {
        try TickRerun.BeginEntry(engine_context, self.mWorld);
    }

    pub fn AfterTick(self: *TestGame, engine_context: *EngineContext) !void {
        try TickRerun.EndEntry(engine_context, self.mWorld);
    }

    /// A pass of the loop coming `seconds` after the last one, up to the sound it mixes, all of which is then played
    fn Pass(self: *TestGame, seconds: f32) !void {
        const engine_context = self.mEngineContext;
        engine_context.mDT = seconds;
        engine_context.mScheduler.BeginLoop(engine_context, 0, &.{.Game});
        try GameTick.Run(.Game, engine_context, self, &self.mInput, &self.mRerun);
        const audio = &engine_context.mAudioManager;
        try engine_context.mSystems.RunSystem(AudioManager.Mix, engine_context, .{audio});
        var samples: [1024]f32 = undefined;
        self.mPeak = 0;
        while (audio.mOutputBuffer.AvailableRead() > 0) {
            for (samples[0..audio.mOutputBuffer.PopSlice(&samples)]) |sample| self.mPeak = @max(self.mPeak, @abs(sample));
        }
        try audio.ProcessDestroyedVoices(engine_context);
    }

    /// A tick that does `act`
    fn Do(self: *TestGame, act: *const fn (*TestGame, bool) anyerror!void) !void {
        self.mAct = act;
        self.mActAt = self.mWorld.mClocks.mTick + 1;
        try self.Pass(TICK);
    }

    /// A pass with a key pressed and no tick due, which runs the newest one again
    fn PressBetween(self: *TestGame) !void {
        const tick = self.mWorld.mClocks.mTick;
        try self.mInput.mEntries.append(self.mEngineContext.Keep(), .{ .Event = .{ .KeyboardPressed = .{ ._InputCode = .A, ._Repeat = 0 } } });
        try self.Pass(SHORT);
        try std.testing.expectEqual(tick, self.mWorld.mClocks.mTick);
        try std.testing.expectEqual(@as(usize, 0), self.mInput.mEntries.items.len);
    }

    /// The speaker playing since a tick ago
    fn StartPlaying(self: *TestGame) !Voice {
        const voice = (try self.mSpeaker.PlayAudio(self.mEngineContext)).?;
        try self.Pass(TICK);
        try std.testing.expect(Cursor(voice) > 0);
        return voice;
    }

    fn Voices(self: *TestGame) usize {
        return self.mEngineContext.mAudioManager.mECSManager.NumWithComponent(VoiceComponent);
    }

    /// How far the only voice there is has played
    fn CursorOfOnly(self: *TestGame) !f64 {
        try std.testing.expectEqual(@as(usize, 1), self.Voices());
        const ids = try self.mEngineContext.mAudioManager.GetGroup(self.mEngineContext.Scratch(), .{ .Component = VoiceComponent });
        return self.mEngineContext.mAudioManager.GetComponent(VoiceComponent, ids.items[0]).?.mCursor;
    }

    fn Quits(self: *TestGame) usize {
        return self.mWorld.mEventManager.mEventsArray.get(.EndOfFrame).items.len;
    }

    fn Cursor(voice: Voice) f64 {
        return voice.GetComponent(VoiceComponent).?.mCursor;
    }
};

const Acts = struct {
    fn Play(game: *TestGame, _: bool) !void {
        game.mVoice = (try game.mSpeaker.PlayAudio(game.mEngineContext)).?;
    }
    fn PlayUnlessPressed(game: *TestGame, pressed: bool) !void {
        if (!pressed) try Play(game, pressed);
    }
    fn PlayAndStop(game: *TestGame, pressed: bool) !void {
        try Play(game, pressed);
        game.mSpeaker.StopAudio();
    }
    fn PlayAll(game: *TestGame, pressed: bool) !void {
        for (0..AudioManager.MAX_VOICES) |_| try Play(game, pressed);
    }
    fn StopUnlessPressed(game: *TestGame, pressed: bool) !void {
        if (!pressed) game.mSpeaker.StopAudio();
    }
    fn StopVoiceUnlessPressed(game: *TestGame, pressed: bool) !void {
        if (!pressed) try game.mVoice.Stop(game.mEngineContext);
    }
    fn DeleteUnlessPressed(game: *TestGame, pressed: bool) !void {
        if (!pressed) try game.mSpeaker.Delete(game.mEngineContext);
    }
    fn SetBus(game: *TestGame, _: bool) !void {
        const master = game.mEngineContext.mAudioManager.GetMasterBus();
        master.SetPaused(!master.GetComponent(BusComponent).?.mPaused);
        master.SetVolume(master.GetComponent(VolumeComponent).?.mVolume / 2);
    }
    fn Quit(game: *TestGame, _: bool) !void {
        try game.mWorld.QuitGame(game.mEngineContext);
    }
    fn QuitUnlessPressed(game: *TestGame, pressed: bool) !void {
        if (!pressed) try Quit(game, pressed);
    }
    fn PlayAndEnd(game: *TestGame, pressed: bool) !void {
        try Play(game, pressed);
        try Quit(game, pressed);
        game.mEnds = true;
    }
};

test "a sound a tick starts is heard from the next tick on, once however often the tick is run again" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Do(Acts.Play);
    try std.testing.expectEqual(@as(f64, 0), try game.CursorOfOnly());
    for (0..3) |_| {
        try game.PressBetween();
        try std.testing.expectEqual(@as(f64, 0), try game.CursorOfOnly());
        try std.testing.expectEqual(@as(f32, 0), game.mPeak);
    }
    try std.testing.expect(game.mVoice.IsActive());
    try game.Pass(TICK);
    try std.testing.expect(try game.CursorOfOnly() > 0);
    try std.testing.expect(game.mPeak > 0);
    //and it is the one the game has
    try std.testing.expect(TestGame.Cursor(game.mVoice) > 0);
}

test "a sound that turns out never to have started is never heard" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Do(Acts.PlayUnlessPressed);
    try std.testing.expectEqual(@as(usize, 1), game.Voices());
    try game.PressBetween();
    try std.testing.expectEqual(@as(usize, 0), game.Voices());
    try game.Pass(TICK);
    try std.testing.expectEqual(@as(usize, 0), game.Voices());
}

test "a sound started and stopped in one tick makes none" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Do(Acts.PlayAndStop);
    try std.testing.expectEqual(@as(f64, 0), try game.CursorOfOnly());
    try game.Pass(TICK);
    try std.testing.expectEqual(@as(usize, 0), game.Voices());
    try std.testing.expectEqual(@as(f32, 0), game.mPeak);

    //nor does it fade out first, which can't be told from what is heard: the sound's first few ms are silent
    try game.Do(Acts.PlayAndStop);
    const audio = &game.mEngineContext.mAudioManager;
    try audio.SettleTick(game.mEngineContext);
    try audio.ProcessDestroyedVoices(game.mEngineContext);
    try std.testing.expectEqual(@as(usize, 0), game.Voices());
}

test "a tick run again has every voice to play with that it had" {
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Do(Acts.PlayAll);
    try game.PressBetween();
    try std.testing.expectEqual(@as(usize, AudioManager.MAX_VOICES), game.Voices());
}

/// A voice that `act` stops, unless a key is pressed in its tick, plays on until that is sure
fn ExpectStopWaits(act: *const fn (*TestGame, bool) anyerror!void, detached: bool) !void {
    for ([_]bool{ false, true }) |pressed| {
        const game = try TestGame.Init();
        defer game.Deinit();
        const component = game.mSpeaker.GetComponentMut(AudioComponent).?;
        component.mStopWithSource = !detached;
        component.mLoop = !detached;
        game.mVoice = try game.StartPlaying();
        const voice = game.mVoice;
        //a mix from the end of the sound: one that loops goes on from its beginning, stopped or not
        const frames = (try game.mEngineContext.mAssetManager.GetAsset(game.mEngineContext, AudioAsset, component.mAudioAsset.mID, .Now)).GetSamples().len / AudioManager.AUDIO_CHANNELS;
        if (!detached) voice.GetComponentMut(VoiceComponent).?.mCursor = @floatFromInt(frames - 10);

        const before = TestGame.Cursor(voice);
        try game.Do(act);
        try std.testing.expect(voice.IsActive());
        try std.testing.expect(TestGame.Cursor(voice) != before);
        try std.testing.expect(!voice.HasComponent(VoiceFadeComponent));
        if (pressed) try game.PressBetween();
        //a whole tick's sound is longer than the fade
        try game.Pass(TICK);
        try std.testing.expectEqual(pressed, voice.IsActive());
        if (!pressed) continue;
        try std.testing.expect(!voice.HasComponent(VoiceFadeComponent));
        try std.testing.expectEqual(!detached, voice.GetComponent(VoiceComponent).?.mSource != null);
        //the same object is there again, and stops it as ever
        game.mSpeaker.StopAudio();
        try voice.Stop(game.mEngineContext);
        try game.Pass(TICK);
        try std.testing.expect(!voice.IsActive());
    }
}

test "a sound a tick stops plays on until that is sure" {
    try ExpectStopWaits(Acts.StopUnlessPressed, false);
}

test "so does one stopped by its voice" {
    try ExpectStopWaits(Acts.StopVoiceUnlessPressed, true);
    try ExpectStopWaits(Acts.StopVoiceUnlessPressed, false);
}

test "and one whose object the tick deleted" {
    try ExpectStopWaits(Acts.DeleteUnlessPressed, false);
}

test "a bus a tick changed is changed once, and one changed from outside since is left" {
    const game = try TestGame.Init();
    defer game.Deinit();
    const master = game.mEngineContext.mAudioManager.GetMasterBus();
    try game.Do(Acts.SetBus);
    try std.testing.expect(master.GetComponent(BusComponent).?.mPaused);
    try game.PressBetween();
    try game.PressBetween();
    try std.testing.expect(master.GetComponent(BusComponent).?.mPaused);
    try std.testing.expectEqual(@as(f32, 0.5), master.GetComponent(VolumeComponent).?.mVolume);

    //the editor's volume slider moved after the tick, which paused and halved it: the pause is put back, the volume isn't
    try game.Do(Acts.SetBus);
    try std.testing.expect(!master.GetComponent(BusComponent).?.mPaused);
    master.SetVolume(0.8);
    try game.PressBetween();
    try std.testing.expect(!master.GetComponent(BusComponent).?.mPaused);
    try std.testing.expectEqual(@as(f32, 0.4), master.GetComponent(VolumeComponent).?.mVolume);
}

test "quitting waits until its tick is over, and doesn't happen if the tick turns out otherwise" {
    {
        const game = try TestGame.Init();
        defer game.Deinit();
        try game.Do(Acts.Quit);
        try game.PressBetween();
        try std.testing.expectEqual(@as(usize, 0), game.Quits());
        try game.Pass(TICK);
        try std.testing.expectEqual(@as(usize, 1), game.Quits());
    }
    const game = try TestGame.Init();
    defer game.Deinit();
    try game.Do(Acts.QuitUnlessPressed);
    try game.PressBetween();
    for (0..2) |_| try game.Pass(TICK);
    try std.testing.expectEqual(@as(usize, 0), game.Quits());
}

test "nothing waits once the tick isn't run again, nor when it ended the game, nor with Instant Presses off" {
    {
        const game = try TestGame.Init();
        defer game.Deinit();
        try game.Do(Acts.Play);
        game.mRerun.Forget();
        try game.Pass(SHORT);
        try std.testing.expect(try game.CursorOfOnly() > 0);
    }
    {
        const game = try TestGame.Init();
        defer game.Deinit();
        try game.Do(Acts.PlayAndEnd);
        try std.testing.expect(try game.CursorOfOnly() > 0);
        try std.testing.expectEqual(@as(usize, 1), game.Quits());
    }
    const game = try TestGame.Init();
    defer game.Deinit();
    game.mWorld.mClocks.mRates.?.mInstantPresses = false;
    try game.Do(Acts.Play);
    try std.testing.expect(try game.CursorOfOnly() > 0);
    try game.Do(Acts.Quit);
    try std.testing.expectEqual(@as(usize, 1), game.Quits());
}
