//! Action links (Scripts/ActionLink.zig): a script variable naming one of the script's functions, listed in the script's
//! table with a callable wrapper that also takes the player, and run when the port it points at fires: Pressed at its
//! turn in the walk (where .Handled keeps the press from the ports after it), While Held on the press and then each later
//! pass, Released when it comes up; and for pushes from code (PushAction) after the OnGameTick scripts, for no player. No
//! DLL is built: the script here is exported in-process (ScriptExport.Exports) and put straight onto an asset, as in
//! TimerLinkTests. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const WorldManager = @import("../../Core/WorldManager.zig");
const Entity = @import("../../ECSObjects/Entity.zig");
const Scene = @import("../../ECSObjects/Scene.zig");
const Player = @import("../../ECSObjects/Player.zig");
const GameContext = @import("../../ECSObjects/GameContext.zig");
const AssetHandle = @import("../../ECSObjects/AssetHandle.zig");
const ECSObject = @import("../../ECSObjects/ECSObject.zig");
const Assets = @import("../../ECSComponents/AComponents.zig");
const ScriptComponent = @import("../../ECSComponents/EComponents.zig").ScriptComponent;
const ActionLinkScript = @import("../../ECSComponents/EComponents.zig").ActionLinkScript;
const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const ControlComponent = @import("../../ECSComponents/PComponents.zig").ControlComponent;
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptExport = @import("../../Scripts/ScriptExport.zig");
const ScriptValues = @import("../../Scripts/ScriptValues.zig");
const ActionLink = @import("../../Scripts/ActionLink.zig").ActionLink;
const ActionInput = @import("../../Inputs/ActionInput.zig");
const ControlInput = @import("../../Inputs/ControlInput.zig");
const ScanCodes = @import("../../Inputs/InputEnums.zig").ScanCodes;

const PongActions = enum { Up, Fire };

/// A paddle's script: a link for each of its ports, counting runs and keeping the player of the last one. Up hands back
/// .Handled when told to, and Fire pushes mTarget's port from inside the link when it has one, then fails when told to
const Paddle = struct {
    mUp: ActionLink(Entity, .MoveUp) = .{},
    mFire: ActionLink(Entity, .OnFire) = .{},
    mTarget: Entity = .uninit,
    mUps: u32 = 0,
    mFires: u32 = 0,
    mPlayer: Player = .uninit,
    mHandle: bool = false,
    mFail: bool = false,

    pub fn MoveUp(self: *Paddle, _: *EngineContext, _: Entity, player: Player) ScriptABI.ScriptResult {
        self.mUps += 1;
        self.mPlayer = player;
        return if (self.mHandle) .Handled else .Continue;
    }

    pub fn OnFire(self: *Paddle, engine_context: *EngineContext, _: Entity, player: Player) !ScriptABI.ScriptResult {
        self.mFires += 1;
        self.mPlayer = player;
        if (self.mTarget.mID != Entity.NullObject) try self.mTarget.PushAction(engine_context, true);
        return if (self.mFail) .Failed else .Continue;
    }
};
const PaddleExports = ScriptExport.Exports(Paddle, "Paddle", &.{});

const TestWorld = struct {
    mEngineContext: *EngineContext,
    mScene: Scene = .uninit,
    mScript: AssetHandle = undefined,

    fn Init() !*TestWorld {
        const self = try std.heap.page_allocator.create(TestWorld);
        self.* = .{ .mEngineContext = try std.heap.page_allocator.create(EngineContext) };
        const engine_context = self.mEngineContext;
        engine_context.* = .{};
        engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
            .concurrent_limit = .nothing,
            .async_limit = .nothing,
        });
        try engine_context.mAssetManager.Init(engine_context);
        try engine_context.mGameWorld.Init(engine_context);
        self.mScene = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
        self.mScript = try self.ScriptAssetFor(&PaddleExports.info);
        return self;
    }

    fn Deinit(self: *TestWorld) void {
        const engine_context = self.mEngineContext;
        const keep_allocator = engine_context.Keep();
        self.mScript.ReleaseAsset();
        //the scripts give their variables back to the asset first
        engine_context.mGameWorld.Deinit(engine_context);
        engine_context.mSerializer.Deinit(keep_allocator);

        const asset_manager = &engine_context.mAssetManager;
        asset_manager.mECSManager.Deinit(engine_context);
        asset_manager.mUUIDToWorldID.deinit(keep_allocator);
        asset_manager.mEventManager.Deinit(keep_allocator);
        asset_manager.mCWDPath.deinit(keep_allocator);

        _ = engine_context._Internal.KeepHeap.deinit();
        std.heap.page_allocator.destroy(engine_context);
        std.heap.page_allocator.destroy(self);
    }

    fn World(self: *TestWorld) *WorldManager {
        return &self.mEngineContext.mGameWorld;
    }

    /// A loaded script asset running `info`, as if its DLL had handed it over. The handle is the caller's reference
    fn ScriptAssetFor(self: *TestWorld, info: *const ScriptABI.ScriptInfo) !AssetHandle {
        const engine_context = self.mEngineContext;
        const asset_manager = &engine_context.mAssetManager;
        const asset_id = try asset_manager.mECSManager.CreateEntity();
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.AssetMetaData{ .mRefs = 1 });
        var file_meta_data = Assets.FileMetaData{ .mPathType = .Prj };
        _ = try file_meta_data.mRelPath.print(engine_context.Keep(), "scripts/Paddle.zig", .{});
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, file_meta_data);
        _ = try asset_manager.mECSManager.AddComponentSync(engine_context, asset_id, Assets.ScriptAsset{ ._Info = info });
        return .{ .mID = asset_id, .mManager = asset_manager };
    }

    /// A player with one control: `button` presses `action`
    fn NewPlayer(self: *TestWorld, action: PongActions, button: ScanCodes) !Player {
        const engine_context = self.mEngineContext;
        var config = Player.DefaultConfig;
        config.bAddPossessComponent = true;
        const player = try self.World().CreatePlayer(engine_context, config);
        const child = try player.CreateChild(engine_context, .Entity, Player.DefaultConfig);
        _ = try child.AddComponent(engine_context, ControlComponent{
            .mAction = .FromNames(.uninit, "PongActions", @tagName(action)),
            .mInput = ControlInput.Of(.{ .Key = button }, &.{}),
        });
        return player;
    }

    /// A port for `action` on a new child of `object`, firing on `fires_on`. The child, since the port moves in memory
    fn Port(self: *TestWorld, object: anytype, action: PongActions, fires_on: ActionComponent.FiresOn) !@TypeOf(object) {
        const child = try object.CreateChild(self.mEngineContext, .Entity, @TypeOf(object).DefaultConfig);
        _ = try child.AddComponent(self.mEngineContext, ActionComponent{ .mAction = .FromNames(.uninit, "PongActions", @tagName(action)), .mFiresOn = fires_on });
        return child;
    }

    /// A paddle the player controls, with a Paddle script on it whose links point at its ports for Up and Fire
    fn NewPaddle(self: *TestWorld, player: Player, up_fires_on: ActionComponent.FiresOn, fire_fires_on: ActionComponent.FiresOn) !struct { Entity, Entity, Entity, Entity } {
        const engine_context = self.mEngineContext;
        const paddle = try self.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
        player.Possess(paddle, .{ .Control = true });
        const up = try self.Port(paddle, .Up, up_fires_on);
        const fire = try self.Port(paddle, .Fire, fire_fires_on);
        self.mScript.RetainAsset();
        const script = try ECSObject.Core(Entity).AddScript(paddle, engine_context, self.mScript);
        try ScriptValues.Set(script, "mUp", ActionLink(Entity, .MoveUp){ .mObject = up });
        try ScriptValues.Set(script, "mFire", ActionLink(Entity, .OnFire){ .mObject = fire });
        return .{ paddle, up, fire, script };
    }

    fn NewPass(self: *TestWorld) !void {
        try self.mEngineContext.mSystems.RunSystem(ActionInput.Forget, self.mEngineContext, .{self.World()});
        try self.mEngineContext.mSystems.RunSystem(ActionInput.NewTick, self.mEngineContext, .{self.World()});
    }

    fn Key(self: *TestWorld, key: ScanCodes, down: bool) !void {
        _ = try self.mEngineContext.mSystems.RunSystem(ActionInput.OnButton, self.mEngineContext, .{ self.World(), ActionInput.Button{ .Key = key }, down, ActionInput.Reach.All });
    }

    fn HeldLinks(self: *TestWorld) !void {
        try self.mEngineContext.mSystems.RunSystem(ActionInput.RunHeldLinks, self.mEngineContext, .{self.World()});
    }

    fn PushedLinks(self: *TestWorld) !void {
        try self.mEngineContext.mSystems.RunSystem(ActionInput.RunPushedLinks, self.mEngineContext, .{self.World()});
    }

    /// A pass the way the game loop runs one with no keys: new pass, held links, (OnGameTick), pushed links
    fn Pass(self: *TestWorld) !void {
        try self.NewPass();
        try self.HeldLinks();
        try self.PushedLinks();
    }
};

fn PaddleOf(script: Entity) *Paddle {
    const instance = ScriptValues.InstanceOf(script.GetComponent(ScriptComponent).?).?;
    return @ptrCast(@alignCast(instance.mData));
}

fn A(object: anytype) *ActionComponent {
    return object.GetComponentMut(ActionComponent).?;
}

test "a script's action links are listed with their functions, kept like object variables, and handed the player" {
    const info = &PaddleExports.info;
    try std.testing.expect(comptime ScriptExport.IsScript(Paddle));
    try std.testing.expectEqual(ScriptABI.OwnerKind.Entity, info.mOwner);
    try std.testing.expectEqual(@as(usize, 0), info.TimerLinks().len);

    const links = info.ActionLinks();
    try std.testing.expectEqual(@as(usize, 2), links.len);
    const up_field = info.Fields()[links[0].mField];
    try std.testing.expectEqualStrings("mUp", up_field.Name());
    try std.testing.expectEqual(ScriptABI.FieldKind.EntityActionLink, up_field.mKind);
    try std.testing.expectEqual(@offsetOf(Paddle, "mUp") + @offsetOf(@TypeOf(@as(Paddle, .{}).mUp), "mObject"), up_field.mOffset);
    try std.testing.expectEqual(@as(u32, @sizeOf(Entity)), up_field.mSize);
    try std.testing.expectEqualStrings("mFire", info.Fields()[links[1].mField].Name());

    var paddle: Paddle = .{ .mHandle = true };
    const owner: Entity = .uninit;
    const player = Player{ .mID = 7, .mManager = undefined };
    const Run = ScriptABI.ActionFn(Entity);
    try std.testing.expectEqual(ScriptABI.ScriptResult.Handled, @as(Run, @ptrCast(links[0].mFn))(undefined, &owner, &paddle, &player));
    try std.testing.expectEqual(@as(u32, 1), paddle.mUps);
    try std.testing.expectEqual(@as(Player.Type, 7), paddle.mPlayer.mID);
}

test "a Pressed port's link runs once, at the press, for the player whose key it was" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer(.Up, .W);
    _, const up, _, const script = try world.NewPaddle(player, .Pressed, .Released);
    try std.testing.expect(script.HasComponent(ActionLinkScript));
    try std.testing.expect(PaddleOf(script).mUp.Get() != null);

    try world.NewPass();
    try world.Key(.W, true);
    try std.testing.expectEqual(@as(u32, 1), PaddleOf(script).mUps);
    try std.testing.expectEqual(player.mID, PaddleOf(script).mPlayer.mID);
    try world.HeldLinks();
    try world.PushedLinks();
    //held on, the OS repeating it, and letting go: nothing more for a Pressed port
    try world.NewPass();
    try world.Key(.W, true);
    try world.HeldLinks();
    try world.Key(.W, false);
    try std.testing.expect(!A(up).IsHeld());
    try std.testing.expectEqual(@as(u32, 1), PaddleOf(script).mUps);
}

test ".Handled keeps the press from the ports after it, and from the UI that took the key; its release goes back only where it went" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer(.Up, .W);
    _, const up, _, const script = try world.NewPaddle(player, .Pressed, .Released);
    const game_context = try world.World().CreateGameContext(engine_context, GameContext.DefaultConfig);
    const shortcut = try world.Port(game_context, .Up, .Pressed);

    //the paddle's port is first in the walk, the game context's last. The press says it was kept, so the UI that set
    //its reach doesn't act on the key
    PaddleOf(script).mHandle = true;
    try world.NewPass();
    const kept = try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ world.World(), ActionInput.Button{ .Key = .W }, true, ActionInput.Reach.All });
    try std.testing.expectEqual(ScriptABI.ScriptResult.Handled, kept);
    try std.testing.expect(A(up).IsHeld());
    try std.testing.expect(!A(shortcut).IsHeld());
    try std.testing.expectEqual(@as(usize, 1), world.World().mActionInput.Changed().len);
    try world.NewPass();
    try world.Key(.W, false);
    try std.testing.expect(!A(up).IsHeld() and !A(shortcut).mEnded);

    //handing back .Continue, the press goes on down
    PaddleOf(script).mHandle = false;
    try world.NewPass();
    const went_on = try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ world.World(), ActionInput.Button{ .Key = .W }, true, ActionInput.Reach.All });
    try std.testing.expectEqual(ScriptABI.ScriptResult.Continue, went_on);
    try std.testing.expect(A(up).IsHeld() and A(shortcut).IsHeld());
    try std.testing.expectEqual(@as(u32, 2), PaddleOf(script).mUps);
}

test "a Released port's link runs when it comes up, a While Held one on the press and each later pass it is held" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer(.Up, .W);
    const fire_key = try world.NewPlayer(.Fire, .SPACE);
    const paddle_object, _, _, const script = try world.NewPaddle(player, .WhileHeld, .Released);
    //the second player presses Fire on the first one's paddle: controlling it too
    fire_key.Possess(paddle_object, .{ .Control = true });
    const paddle = PaddleOf(script);

    //down: run in the walk, not again by the held links the same pass
    try world.NewPass();
    try world.Key(.W, true);
    try world.HeldLinks();
    try std.testing.expectEqual(@as(u32, 1), paddle.mUps);
    try world.Pass();
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 3), paddle.mUps);
    try std.testing.expectEqual(player.mID, paddle.mPlayer.mID);
    try world.NewPass();
    try world.Key(.W, false);
    try world.HeldLinks();
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 3), paddle.mUps);

    //a tap inside one pass runs it once
    try world.NewPass();
    try world.Key(.W, true);
    try world.Key(.W, false);
    try world.HeldLinks();
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 4), paddle.mUps);

    //Released: nothing on the press, once on the release
    try world.NewPass();
    try world.Key(.SPACE, true);
    try world.HeldLinks();
    try std.testing.expectEqual(@as(u32, 0), paddle.mFires);
    try world.Pass();
    try world.NewPass();
    try world.Key(.SPACE, false);
    try std.testing.expectEqual(@as(u32, 1), paddle.mFires);
    try std.testing.expectEqual(fire_key.mID, paddle.mPlayer.mID);
}

test "a push from code holds the port until code lets it up, its links running after the OnGameTick scripts for no player" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer(.Up, .W);
    _, const up, const fire, const script = try world.NewPaddle(player, .WhileHeld, .Released);
    const paddle = PaddleOf(script);

    //held at once, its links waiting for the pushed links' turn
    try world.NewPass();
    try up.PushAction(engine_context, true);
    try std.testing.expect(A(up).IsHeld() and A(up).mStarted);
    try std.testing.expectEqual(@as(u32, 0), paddle.mUps);
    try world.PushedLinks();
    try std.testing.expectEqual(@as(u32, 1), paddle.mUps);
    try std.testing.expectEqual(Player.NullObject, paddle.mPlayer.mID);
    //held on: once each pass after
    try world.Pass();
    try std.testing.expectEqual(@as(u32, 2), paddle.mUps);

    //a key can't let go of what code holds, and code letting go lets go only of its own hold
    try world.NewPass();
    try world.Key(.W, true);
    try world.Key(.W, false);
    try std.testing.expect(A(up).IsHeld());
    try world.Key(.W, true);
    try up.PushAction(engine_context, false);
    try std.testing.expect(A(up).IsHeld());
    try world.Key(.W, false);
    try std.testing.expect(!A(up).IsHeld());

    //a Released port pushed up runs its link with the pushes; pushed down then up in one pass, once
    try world.Pass();
    const fires = paddle.mFires;
    try fire.PushAction(engine_context, true);
    try fire.PushAction(engine_context, false);
    try std.testing.expect(!A(fire).IsHeld());
    try world.PushedLinks();
    try std.testing.expectEqual(fires + 1, paddle.mFires);
}

test "a push made after the pushed links ran waits for the next pass's, and isn't run by the held links before them" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const engine_context = world.mEngineContext;
    const player = try world.NewPlayer(.Up, .W);
    _, const up, _, const script = try world.NewPaddle(player, .WhileHeld, .Released);

    try world.Pass();
    //during physics, say
    try up.PushAction(engine_context, true);
    try world.NewPass();
    try world.HeldLinks();
    try std.testing.expectEqual(@as(u32, 0), PaddleOf(script).mUps);
    try world.PushedLinks();
    try std.testing.expectEqual(@as(u32, 1), PaddleOf(script).mUps);
}

test "a push inside a link waits for its transaction: kept, it holds the port; failed, it never happened, like the rest of the link" {
    const world = try TestWorld.Init();
    defer world.Deinit();
    const player = try world.NewPlayer(.Fire, .SPACE);
    _, _, _, const script = try world.NewPaddle(player, .Pressed, .Pressed);
    const engine_context = world.mEngineContext;
    const target = try world.mScene.CreateEntity(engine_context, Entity.DefaultConfig);
    _ = try target.AddComponent(engine_context, ActionComponent{ .mAction = .FromNames(.uninit, "PongActions", "Up") });
    try ScriptValues.Set(script, "mTarget", target);

    PaddleOf(script).mFail = true;
    try world.NewPass();
    try world.Key(.SPACE, true);
    //its variables are put back too
    try std.testing.expectEqual(@as(u32, 0), PaddleOf(script).mFires);
    try std.testing.expect(!A(target).IsHeld());
    try std.testing.expectEqual(@as(usize, 0), world.World().mActionInput.mPushed.items.len);
    try world.Key(.SPACE, false);

    PaddleOf(script).mFail = false;
    try world.NewPass();
    try world.Key(.SPACE, true);
    try std.testing.expectEqual(@as(u32, 1), PaddleOf(script).mFires);
    try std.testing.expect(A(target).IsHeld());
    try std.testing.expectEqual(@as(usize, 1), world.World().mActionInput.mPushed.items.len);
}
