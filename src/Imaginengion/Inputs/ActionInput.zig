//! A world's players pressing its action ports (ActionComponent) with their controls (ControlComponent). Each key or
//! mouse button going down or up is handed over in the order it happened (OnButton), matched against every player's
//! controls, and walked through the ports that player reaches, most specific first:
//!   - each scene, the top of the stack first: the ports under the entity the player controls (a port goes to the player
//!     controlling the nearest entity above it: a tank's turret to whoever controls the turret), then the scene's own
//!     ports (an overlay's go only to the players it is an overlay of)
//!   - the player's own ports: on it or anything under it that has it as its main object
//!   - the game context's ports, last: game-wide shortcuts, for a key nothing above wanted
//! Which controls a press matches: those whose button it is with their modifiers already held (as a modifier a left/right
//! key counts either side). The ones with the most modifiers win (Ctrl + W over W), and equal ones all press; when none
//! of the winners' actions reaches a port, the next most specific get it instead.
//! Who gets a press is decided when it goes down: its release goes back to exactly the ports it reached, wherever the
//! player's control and the scenes have moved since. A port comes up once no press is left holding it, so two inputs, or
//! two players, holding one port keep it down. A press the UI takes at its scene's turn (a focused text field's keys, a
//! click on a widget) goes only to the scenes above that one (Reach).
//! The script functions linked to a port (Scripts/ActionLink.zig) run when it fires, by its Fires On: Pressed at its
//! turn in the walk, where one handing back .Handled keeps the press from the ports after it (they are neither pushed
//! nor held by it); While Held the same, then once each later tick while it is held (RunHeldLinks); Released when it
//! comes up, in the order the press reached the ports, where .Handled changes nothing. Only when the port changes: a port
//! another press already holds doesn't run its links again, nor keep the press from going on.
//! Code pushes a port too (PushAction: AI, an on-screen button), holding it until code lets it up; its links run once
//! the OnGameTick scripts are done (RunPushedLinks), for no player.
//! Run for each world whose scripts run, in its inputs, before the timers and OnGameTick scripts that read the ports:
//!     try engine_context.mSystems.RunSystem(ActionInput.NewTick, engine_context, .{world});
//!     //then for each key or mouse button that went down or up, in order (only the world being played)
//!     try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ world, button, down, reach });
//!     try engine_context.mSystems.RunSystem(ActionInput.RunHeldLinks, engine_context, .{world});
//!     //after the OnGameTick scripts, before the game events handled after them
//!     try engine_context.mSystems.RunSystem(ActionInput.RunPushedLinks, engine_context, .{world});
//!     //once the scripts that could read what was pressed have run
//!     try engine_context.mSystems.RunSystem(ActionInput.Forget, engine_context, .{world});
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Player = @import("../ECSObjects/Player.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");
const InputEnums = @import("InputEnums.zig");
const ScanCodes = InputEnums.ScanCodes;
const MouseCodes = InputEnums.MouseCodes;
const ControlInput = @import("ControlInput.zig");
pub const Button = ControlInput.Button;
const ActionComponent = @import("../ECSComponents/Shared/ActionComponent.zig");
const ActionId = ActionComponent.ActionId;
const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const ControlComponent = PlayerComponents.ControlComponent;
const PossessComponent = PlayerComponents.PossessComponent;
const OverlayComponent = PlayerComponents.OverlayComponent;
const EntitySceneComponent = @import("../ECSComponents/EComponents.zig").EntitySceneComponent;
const StackPosComponent = @import("../ECSComponents/SComponents.zig").StackPosComponent;
const UIElementComponent = @import("../ECSComponents/EComponents.zig").UIElementComponent;
const UIManager = @import("../UI/UIManager.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const ScriptResult = @import("../Scripts/ScriptABI.zig").ScriptResult;

const Mouse = @import("TickInput.zig").Mouse;

const ActionInput = @This();

/// One port, by its object: looked up again whenever it is needed, since it may have gone
pub const PortRef = union(enum) {
    Entity: Entity.Type,
    Scene: Scene.Type,
    Player: Player.Type,
    GameContext: GameContext.Type,

    /// The port in `world`, null once its object or its ActionComponent has gone
    pub fn Port(self: PortRef, world: *WorldManager) ?*ActionComponent {
        return switch (self) {
            inline else => |id, tag| blk: {
                const object = ObjectOf(@field(ObjectKind, @tagName(tag)), id, world);
                if (!object.IsActive()) break :blk null;
                break :blk object.GetComponentMut(ActionComponent);
            },
        };
    }

    pub fn Eql(a: PortRef, b: PortRef) bool {
        return std.meta.eql(a, b);
    }

    /// The port of `object`, an Entity, SceneLayer, Player or GameContext
    pub fn Of(object: anytype) PortRef {
        return switch (@TypeOf(object)) {
            Entity => .{ .Entity = object.mID },
            Scene => .{ .Scene = object.mID },
            Player => .{ .Player = object.mID },
            GameContext => .{ .GameContext = object.mID },
            else => @compileError("an action port is on an Entity, SceneLayer, Player or GameContext, not a " ++ @typeName(@TypeOf(object))),
        };
    }
};

/// How far down the walk a press goes
pub const Reach = union(enum) {
    /// every port the player reaches
    All,
    /// only the scenes above this place in the scene stack: the UI took the press at that scene's turn (a focused text
    /// field's key, a click on a widget), so that scene, those under it, the players' and the game context's never hear it
    Above: usize,
    /// none: something outside the world took it (the editor's own UI). Still kept as held, for modifiers
    None,
};

/// How far a key going down goes, from what in its world's UI takes it (UIManager.FindKeyTaker): a focused text field or a
/// popup's Escape takes it at its scene's turn
pub fn KeyReach(taker: ?UIManager.KeyTaker) Reach {
    const key_taker = taker orelse return .All;
    return .{ .Above = key_taker.StackPos };
}

/// How far a mouse button going down goes in the world `pointer` is of: anything the pointer is over with a UI element (any widget, a
/// panel's background too) takes it at its scene's turn, so a click on a pause button doesn't also fire the gun
pub fn ClickReach(pointer: *const PointerSystem) Reach {
    for (pointer.mHovered.items) |entity| {
        if (!entity.IsActive()) continue;
        if (entity.HasComponent(UIElementComponent)) return .{ .Above = UIManager.StackPosOf(entity) };
    }
    return .All;
}

/// A press that reached ports, held until its button comes up
const Press = struct {
    mPlayer: Player.Type,
    mButton: Button,
    mPorts: std.ArrayList(PortRef),
};

const KeySet = std.StaticBitSet(@intFromEnum(ScanCodes.COUNT));
const MouseSet = std.StaticBitSet(@intFromEnum(MouseCodes.BUTTON_X2) + 1);

pub const empty: ActionInput = .{};

/// The keys and mouse buttons down, as handed over: what a control's modifiers are checked against
mKeysHeld: KeySet = .empty,
mMouseHeld: MouseSet = .empty,
/// Of those, the ones that are the game's scripts' to read (Core.IsKeyHeld, Core.IsMouseHeld): not one the UI took, or
/// something outside the world
mKeysRead: KeySet = .empty,
mMouseRead: MouseSet = .empty,
/// How the mouse moved since the scripts last ran (Core.MouseMoved, Core.MouseScrolled)
mMouse: Mouse = .{},
/// The game wants the mouse locked, for a mouse look (InputManager.RequestRelativeMouse), as its scripts asked the last
/// time they ran. The program has the window do it, each pass
mLocksMouse: bool = false,
/// Each press that reached ports and hasn't come up
mPresses: std.ArrayList(Press) = .empty,
/// The ports that went down or came up since the scripts last ran (Forget), each once
mChanged: std.ArrayList(PortRef) = .empty,
/// The ports that went down in this tick (NewTick)
mDownThisTick: std.ArrayList(PortRef) = .empty,
/// The ports code holds down (PushAction), until it lets them up
mCodeHeld: std.ArrayList(PortRef) = .empty,
/// The ports code pushed down or let up whose links haven't run yet, in the order it did (RunPushedLinks)
mPushed: std.ArrayList(Pushed) = .empty,

/// A port code pushed down (`mDown`) or let up
const Pushed = struct {
    mRef: PortRef,
    mDown: bool,
};

pub fn Deinit(self: *ActionInput, keep_allocator: std.mem.Allocator) void {
    for (self.mPresses.items) |*press| press.mPorts.deinit(keep_allocator);
    self.mPresses.deinit(keep_allocator);
    self.mChanged.deinit(keep_allocator);
    self.mDownThisTick.deinit(keep_allocator);
    self.mCodeHeld.deinit(keep_allocator);
    self.mPushed.deinit(keep_allocator);
    self.* = .empty;
}

/// Forgets every press, for a world whose game starts over (a copy made for Play)
pub fn Reset(self: *ActionInput, keep_allocator: std.mem.Allocator) void {
    for (self.mPresses.items) |*press| press.mPorts.deinit(keep_allocator);
    self.mPresses.clearRetainingCapacity();
    self.mChanged.clearRetainingCapacity();
    self.mDownThisTick.clearRetainingCapacity();
    self.mCodeHeld.clearRetainingCapacity();
    self.mPushed.clearRetainingCapacity();
    self.mKeysHeld = .empty;
    self.mMouseHeld = .empty;
    self.mKeysRead = .empty;
    self.mMouseRead = .empty;
    self.mMouse = .{};
    self.mLocksMouse = false;
}

/// The ports that went down or came up since the scripts last ran, for what reacts to them
pub fn Changed(self: *const ActionInput) []const PortRef {
    return self.mChanged.items;
}

/// Whether `button` is down, as handed over
pub fn IsHeld(self: *const ActionInput, button: Button) bool {
    return switch (button) {
        .None => false,
        .Key => |key| self.mKeysHeld.isSet(@intFromEnum(key)),
        .Mouse => |mouse| self.mMouseHeld.isSet(@intFromEnum(mouse)),
    };
}

/// Whether `button` is down and the game's scripts' to read (mKeysRead)
pub fn IsRead(self: *const ActionInput, button: Button) bool {
    return switch (button) {
        .None => false,
        .Key => |key| self.mKeysRead.isSet(@intFromEnum(key)),
        .Mouse => |mouse| self.mMouseRead.isSet(@intFromEnum(mouse)),
    };
}

fn SetRead(self: *ActionInput, button: Button, read: bool) void {
    switch (button) {
        .None => {},
        .Key => |key| self.mKeysRead.setValue(@intFromEnum(key), read),
        .Mouse => |mouse| self.mMouseRead.setValue(@intFromEnum(mouse), read),
    }
}

/// Adds how the mouse moved for this tick, for the scripts to read
pub fn AddMouse(self: *ActionInput, mouse: Mouse) void {
    self.mMouse.Add(mouse);
}

/// The start of a tick, before its presses: the ports that went down in the last one were pressed in an earlier tick now,
/// so the links of the ones still held run each tick from here (RunHeldLinks)
pub const NewTick = struct {
    pub const Name = "ActionInputNewTick";

    pub fn Run(_: *EngineContext, world: *WorldManager) !void {
        const zone = Tracy.ZoneInit("ActionInput::NewTick", @src());
        defer zone.Deinit();
        const self = &world.mActionInput;
        for (self.mDownThisTick.items) |ref| {
            const port = ref.Port(world) orelse continue;
            port.mDownThisTick = false;
        }
        self.mDownThisTick.clearRetainingCapacity();
        //code can't let go of a port that has gone
        var i: usize = 0;
        while (i < self.mCodeHeld.items.len) {
            if (self.mCodeHeld.items[i].Port(world) == null) {
                _ = self.mCodeHeld.swapRemove(i);
            } else i += 1;
        }
    }
};

/// The scripts have run, so what they could read is over: the ports that went down or came up forget it, and the mouse
/// hasn't moved. Held stays held. After each game step rather than each tick, since in slow motion a tick may have none, and
/// sped up it may have two
pub const Forget = struct {
    pub const Name = "ActionInputForget";

    pub fn Run(_: *EngineContext, world: *WorldManager) !void {
        const zone = Tracy.ZoneInit("ActionInput::Forget", @src());
        defer zone.Deinit();
        const self = &world.mActionInput;
        for (self.mChanged.items) |ref| {
            const port = ref.Port(world) orelse continue;
            port.Forget();
        }
        self.mChanged.clearRetainingCapacity();
        self.mMouse = .{};
    }
};

/// `button` went down (`down`) or came up, `reach` saying how far a press goes. A button already down going down again
/// (the OS repeating it) changes nothing. .Handled when a link the press ran handed it back: what takes the key after
/// the walk (the UI that set the reach) doesn't get it either, the way a scene above a focused text field keeps a key
pub const OnButton = struct {
    pub const Name = "ActionInputOnButton";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager, button: Button, down: bool, reach: Reach) !ScriptResult {
        const zone = Tracy.ZoneInit("ActionInput::OnButton", @src());
        defer zone.Deinit();
        const self = &world.mActionInput;
        if (button == .None) return .Continue;
        if (down) {
            if (self.IsHeld(button)) return .Continue;
            defer self.SetHeld(button, true);
            self.SetRead(button, reach == .All);
            if (reach == .None) return .Continue;
            return try self.Pressed(engine_context, world, button, reach);
        } else {
            self.SetHeld(button, false);
            self.SetRead(button, false);
            try self.Released(engine_context, world, button);
            return .Continue;
        }
    }
};

/// The links of the While Held ports held down, each once a pass after it went down (the pass it went down they ran in
/// its walk, or run with the pushes), for the player who pushed it last. After this pass's presses, before the timers and
/// OnGameTick scripts
pub const RunHeldLinks = struct {
    pub const Name = "ActionInputRunHeldLinks";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager) !void {
        const zone = Tracy.ZoneInit("ActionInput::RunHeldLinks", @src());
        defer zone.Deinit();
        _ = try ScriptsProcessor.RunActionLinks(engine_context, world, HeldLinks{ .mWorld = world, .mInput = &world.mActionInput });
    }
};

/// The links of the ports code pushed down or let up (PushAction) since the last run, by their Fires On, for no player:
/// once a pass, after the OnGameTick scripts. A push their links make waits for the next pass's
pub const RunPushedLinks = struct {
    pub const Name = "ActionInputRunPushedLinks";

    pub fn Run(engine_context: *EngineContext, world: *WorldManager) !void {
        const zone = Tracy.ZoneInit("ActionInput::RunPushedLinks", @src());
        defer zone.Deinit();
        const self = &world.mActionInput;
        if (self.mPushed.items.len == 0) return;
        const pushed = try world.Scratch().dupe(Pushed, self.mPushed.items);
        self.mPushed.clearRetainingCapacity();
        for (pushed) |entry| {
            const port = entry.mRef.Port(world) orelse continue;
            const fires = if (entry.mDown) port.mFiresOn != .Released else port.mFiresOn == .Released;
            if (fires) _ = try RunLinks(engine_context, world, entry.mRef, .uninit);
        }
    }
};

/// Pushes `object`'s port (its ActionComponent) down (`on`) or lets it up, from code rather than a player's input. Held
/// down until code lets it up; letting it up only lets go of code's hold, not a key's. Its links run with the other
/// pushes (RunPushedLinks). Inside a hook it waits for the hook to be kept, like a game event. Nothing for an object
/// with no port. Core.PushAction on each object type
pub fn PushAction(engine_context: *EngineContext, object: anytype, on: bool) !void {
    const world: *WorldManager = object.mManager;
    const ref = PortRef.Of(object);
    if (engine_context.mTransactions.OpenTransaction()) |transaction| {
        try transaction.OnCommit(HeldPush{ .mWorld = world, .mRef = ref, .mOn = on }, HeldPush.Push);
        return;
    }
    try world.mActionInput.CodePush(world, ref, on);
}

/// A push from code inside a transaction, waiting for it to be kept (PushAction)
const HeldPush = struct {
    mWorld: *WorldManager,
    mRef: PortRef,
    mOn: bool,

    fn Push(_: *EngineContext, self: *HeldPush) void {
        self.mWorld.mActionInput.CodePush(self.mWorld, self.mRef, self.mOn) catch |err| {
            std.log.err("A push of an action port that a kept transaction made was lost: {s}", .{@errorName(err)});
        };
    }
};

fn CodePush(self: *ActionInput, world: *WorldManager, ref: PortRef, on: bool) !void {
    const port = ref.Port(world) orelse return;
    const held_at = IndexOf(self.mCodeHeld.items, ref);
    if (on) {
        if (held_at != null) return;
        try self.mCodeHeld.append(world.Keep(), ref);
    } else {
        _ = self.mCodeHeld.swapRemove(held_at orelse return);
        if (self.StillHeld(ref)) return;
    }
    const was_on = port.mOn;
    port.Push(on, world.mClocks.Now(.Unscaled), .uninit);
    if (port.mOn == was_on) return;
    try self.MarkChanged(world, ref);
    try self.mPushed.append(world.Keep(), .{ .mRef = ref, .mDown = on });
}

/// Whether code pushed `ref` down and its links haven't run yet
fn PushedDown(self: *const ActionInput, ref: PortRef) bool {
    for (self.mPushed.items) |entry| {
        if (entry.mDown and entry.mRef.Eql(ref)) return true;
    }
    return false;
}

fn IndexOf(refs: []const PortRef, ref: PortRef) ?usize {
    for (refs, 0..) |held, i| {
        if (held.Eql(ref)) return i;
    }
    return null;
}

/// Runs the links of the port `ref` for `player`
fn RunLinks(engine_context: *EngineContext, world: *WorldManager, ref: PortRef, player: Player) !ScriptResult {
    return ScriptsProcessor.RunActionLinks(engine_context, world, PortLinks{ .mRef = ref, .mPlayer = player });
}

/// Picks the links pointing at one port (ScriptsProcessor.RunActionLinks)
const PortLinks = struct {
    mRef: PortRef,
    mPlayer: Player,

    pub fn PlayerFor(self: PortLinks, _: u32, port: PortRef) ?Player {
        return if (port.Eql(self.mRef)) self.mPlayer else null;
    }
};

/// Picks the links pointing at a While Held port held from an earlier pass (RunHeldLinks)
const HeldLinks = struct {
    mWorld: *WorldManager,
    mInput: *const ActionInput,

    pub fn PlayerFor(self: HeldLinks, _: u32, ref: PortRef) ?Player {
        const port = ref.Port(self.mWorld) orelse return null;
        if (port.mFiresOn != .WhileHeld or !port.mOn or port.mDownThisTick) return null;
        //pushed down by code after last pass's pushed links ran: they run with this pass's
        if (self.mInput.PushedDown(ref)) return null;
        return port.mDriver;
    }
};

/// A control `button` matched, and the player it belongs to
const Match = struct {
    mOwner: Player,
    mModifiers: usize,
    mAction: ActionId,
};

/// .Handled when a link handed it back, for any of the players
fn Pressed(self: *ActionInput, engine_context: *EngineContext, world: *WorldManager, button: Button, reach: Reach) !ScriptResult {
    const scratch_allocator = world.Scratch();
    var matches: std.ArrayList(Match) = .empty;
    const control_ids = try world.GetPlayerGroup(scratch_allocator, GroupQuery{ .Component = ControlComponent });
    for (control_ids.items) |control_id| {
        const control_object = Player{ .mID = control_id, .mManager = world };
        const control = control_object.GetComponent(ControlComponent).?;
        if (!control.mInput.mButton.Eql(button) or control.Id() == .none) continue;
        if (!self.ModifiersHeld(control.mInput)) continue;
        try matches.append(scratch_allocator, .{ .mOwner = control_object.GetMainObject(), .mModifiers = control.mInput.Modifiers().len, .mAction = control.Id() });
    }
    if (matches.items.len == 0) return .Continue;

    const table = try PortTable.Build(world, scratch_allocator);
    const now = world.mClocks.Now(.Unscaled);
    var result: ScriptResult = .Continue;
    for (matches.items, 0..) |match, i| {
        //each player once, at its first match
        const owner = match.mOwner;
        const seen = for (matches.items[0..i]) |earlier| {
            if (earlier.mOwner.Eq(owner)) break true;
        } else false;
        if (seen) continue;

        const walk = try table.Walk(scratch_allocator, owner, reach);
        //the most specific first, falling back while none of a level's actions reaches a port
        var level: usize = ControlInput.MAX_MODIFIERS + 1;
        while (level > 0) {
            level -= 1;
            const reached = for (walk) |entry| {
                if (PressesAt(matches.items, owner, level, entry.mAction)) break true;
            } else false;
            if (!reached) continue;

            //held from the start, so a push the links make while it walks sees it
            const press_at = self.mPresses.items.len;
            try self.mPresses.append(world.Keep(), .{ .mPlayer = owner.mID, .mButton = button, .mPorts = .empty });
            for (walk) |entry| {
                if (!PressesAt(matches.items, owner, level, entry.mAction)) continue;
                const port = entry.mRef.Port(world) orelse continue;
                try self.mPresses.items[press_at].mPorts.append(world.Keep(), entry.mRef);
                const was_on = port.mOn;
                port.Push(true, now, owner);
                if (port.mOn == was_on) continue;
                const fires = port.mFiresOn != .Released;
                try self.MarkChanged(world, entry.mRef);
                //at its turn: one handing back .Handled keeps the press from the ports after it
                if (fires and try RunLinks(engine_context, world, entry.mRef, owner) == .Handled) {
                    result = .Handled;
                    break;
                }
            }
            break;
        }
    }
    return result;
}

/// Every port a press of `button` can reach in `world` as it is now, in the order they would hear it, whichever modifiers are held
/// and whatever keeps it from the ports after (a link, the UI): to tell whether it is for the same ones at another time
/// (Programs/TickRerun.zig)
pub fn CouldReach(world: *WorldManager, scratch_allocator: std.mem.Allocator, button: Button) ![]const PortRef {
    const zone = Tracy.ZoneInit("ActionInput::CouldReach", @src());
    defer zone.Deinit();
    var ports: std.ArrayList(PortRef) = .empty;
    if (button == .None) return ports.items;
    var table: ?PortTable = null;
    const control_ids = try world.GetPlayerGroup(scratch_allocator, GroupQuery{ .Component = ControlComponent });
    for (control_ids.items) |control_id| {
        const control_object = Player{ .mID = control_id, .mManager = world };
        const control = control_object.GetComponent(ControlComponent).?;
        if (!control.mInput.mButton.Eql(button) or control.Id() == .none) continue;
        if (table == null) table = try PortTable.Build(world, scratch_allocator);
        for (try table.?.Walk(scratch_allocator, control_object.GetMainObject(), .All)) |entry| {
            if (entry.mAction == control.Id()) try ports.append(scratch_allocator, entry.mRef);
        }
    }
    return ports.items;
}

/// Whether one of `owner`'s matches with `level` modifiers presses `action`
fn PressesAt(matches: []const Match, owner: Player, level: usize, action: ActionId) bool {
    for (matches) |match| {
        if (match.mModifiers == level and match.mAction == action and match.mOwner.Eq(owner)) return true;
    }
    return false;
}

fn Released(self: *ActionInput, engine_context: *EngineContext, world: *WorldManager, button: Button) !void {
    const now = world.mClocks.Now(.Unscaled);
    var i: usize = 0;
    while (i < self.mPresses.items.len) {
        if (!self.mPresses.items[i].mButton.Eql(button)) {
            i += 1;
            continue;
        }
        var press = self.mPresses.orderedRemove(i);
        defer press.mPorts.deinit(world.Keep());
        const driver = Player{ .mID = press.mPlayer, .mManager = world };
        for (press.mPorts.items) |ref| {
            if (self.StillHeld(ref)) continue;
            const port = ref.Port(world) orelse continue;
            const was_on = port.mOn;
            port.Push(false, now, driver);
            if (port.mOn == was_on) continue;
            const fires = port.mFiresOn == .Released;
            try self.MarkChanged(world, ref);
            //a release can't be stopped, or the ports after it would stay held: .Handled changes nothing
            if (fires) _ = try RunLinks(engine_context, world, ref, driver);
        }
    }
}

/// Whether a press still down, or code, holds `ref`
fn StillHeld(self: *const ActionInput, ref: PortRef) bool {
    for (self.mPresses.items) |press| {
        for (press.mPorts.items) |held| {
            if (held.Eql(ref)) return true;
        }
    }
    return IndexOf(self.mCodeHeld.items, ref) != null;
}

fn MarkChanged(self: *ActionInput, world: *WorldManager, ref: PortRef) !void {
    if (ref.Port(world)) |port| {
        if (port.mDownThisTick) try self.mDownThisTick.append(world.Keep(), ref);
    }
    for (self.mChanged.items) |changed| {
        if (changed.Eql(ref)) return;
    }
    try self.mChanged.append(world.Keep(), ref);
}

fn SetHeld(self: *ActionInput, button: Button, held: bool) void {
    switch (button) {
        .None => {},
        .Key => |key| self.mKeysHeld.setValue(@intFromEnum(key), held),
        .Mouse => |mouse| self.mMouseHeld.setValue(@intFromEnum(mouse), held),
    }
}

/// Whether every modifier of `input` is down. One kept as a left key (ControlInput.Button.AsModifier) is met by either
fn ModifiersHeld(self: *const ActionInput, input: ControlInput) bool {
    for (input.Modifiers()) |modifier| {
        if (self.IsHeld(modifier)) continue;
        const right: ?ScanCodes = switch (modifier) {
            .Key => |key| switch (key) {
                .LCTRL => .RCTRL,
                .LSHIFT => .RSHIFT,
                .LALT => .RALT,
                .LGUI => .RGUI,
                else => null,
            },
            else => null,
        };
        if (right) |other_side| {
            if (self.IsHeld(.{ .Key = other_side })) continue;
        }
        return false;
    }
    return true;
}

//------------------------------which ports a player reaches------------------------------

const ObjectKind = enum { Entity, Scene, Player, GameContext };

fn ObjectOf(comptime kind: ObjectKind, id: anytype, world: *WorldManager) switch (kind) {
    .Entity => Entity,
    .Scene => Scene,
    .Player => Player,
    .GameContext => GameContext,
} {
    return .{ .mID = id, .mManager = world };
}

/// A port in walk order, with which action it is
const WalkEntry = struct {
    mRef: PortRef,
    mAction: ActionId,
};

/// Every port of a world sorted out once for a press, for walking each player's share of them
const PortTable = struct {
    mWorld: *WorldManager,
    /// the scenes in the stack, the top first
    mStack: []const Scene.Type,
    /// an entity a player controls (PossessComponent.mControl), and that player's main object, one pair per player
    mControlled: []const struct { Entity.Type, Player.Type },
    /// an overlay scene and a player whose overlay it is
    mOverlays: []const struct { Scene.Type, Player.Type },
    mEntityPorts: []const Entity.Type,
    mScenePorts: []const Scene.Type,
    mPlayerPorts: []const Player.Type,
    mGameContextPorts: []const GameContext.Type,

    fn Build(world: *WorldManager, scratch_allocator: std.mem.Allocator) !PortTable {
        const zone = Tracy.ZoneInit("ActionInput::PortTable::Build", @src());
        defer zone.Deinit();
        var controlled: std.ArrayList(struct { Entity.Type, Player.Type }) = .empty;
        const possessors = try world.GetPlayerGroup(scratch_allocator, GroupQuery{ .Component = PossessComponent });
        for (possessors.items) |id| {
            const player = Player{ .mID = id, .mManager = world };
            const control = player.GetComponent(PossessComponent).?.mControl;
            if (!control.IsActive()) continue;
            try controlled.append(scratch_allocator, .{ control.mID, player.GetMainObject().mID });
        }
        var overlays: std.ArrayList(struct { Scene.Type, Player.Type }) = .empty;
        const overlay_players = try world.GetPlayerGroup(scratch_allocator, GroupQuery{ .Component = OverlayComponent });
        for (overlay_players.items) |id| {
            const player = Player{ .mID = id, .mManager = world };
            const scene = player.GetComponent(OverlayComponent).?.GetScene() orelse continue;
            try overlays.append(scratch_allocator, .{ scene.mID, player.GetMainObject().mID });
        }
        return .{
            .mWorld = world,
            .mStack = (try world.GetSceneStackIDs(scratch_allocator)).items,
            .mControlled = controlled.items,
            .mOverlays = overlays.items,
            .mEntityPorts = (try world.GetManager(Entity).GetGroup(scratch_allocator, GroupQuery{ .Component = ActionComponent })).items,
            .mScenePorts = (try world.GetManager(Scene).GetGroup(scratch_allocator, GroupQuery{ .Component = ActionComponent })).items,
            .mPlayerPorts = (try world.GetManager(Player).GetGroup(scratch_allocator, GroupQuery{ .Component = ActionComponent })).items,
            .mGameContextPorts = (try world.GetManager(GameContext).GetGroup(scratch_allocator, GroupQuery{ .Component = ActionComponent })).items,
        };
    }

    /// The ports `player` reaches, in walk order, as far as `reach` lets the press go. Ports with no action picked are
    /// left out
    fn Walk(self: PortTable, scratch_allocator: std.mem.Allocator, player: Player, reach: Reach) ![]const WalkEntry {
        const world = self.mWorld;
        var walk: std.ArrayList(WalkEntry) = .empty;
        for (self.mStack) |scene_id| {
            const scene = Scene{ .mID = scene_id, .mManager = world };
            if (reach == .Above and StackPosOf(scene) <= reach.Above) break;
            for (self.mEntityPorts) |id| {
                const entity = Entity{ .mID = id, .mManager = world };
                const entity_scene = entity.GetComponent(EntitySceneComponent) orelse continue;
                if (entity_scene.mScene.mID != scene_id) continue;
                if (!self.ControlledBy(entity, player)) continue;
                try Add(scratch_allocator, &walk, .{ .Entity = id }, world);
            }
            if (!self.OverlayFor(scene_id, player)) continue;
            for (self.mScenePorts) |id| {
                const port_scene = Scene{ .mID = id, .mManager = world };
                if (StackedSceneOf(port_scene).mID != scene_id) continue;
                try Add(scratch_allocator, &walk, .{ .Scene = id }, world);
            }
        }
        //taken by the UI in a scene: what comes after every scene never hears it
        if (reach == .Above) return walk.items;
        for (self.mPlayerPorts) |id| {
            const port_player = Player{ .mID = id, .mManager = world };
            if (!port_player.GetMainObject().Eq(player)) continue;
            try Add(scratch_allocator, &walk, .{ .Player = id }, world);
        }
        for (self.mGameContextPorts) |id| try Add(scratch_allocator, &walk, .{ .GameContext = id }, world);
        return walk.items;
    }

    /// Whether the nearest entity at or above `entity` that some player controls is controlled by `player`
    fn ControlledBy(self: PortTable, entity: Entity, player: Player) bool {
        var current: ?Entity = entity;
        while (current) |at| : (current = at.GetParent()) {
            var controlled = false;
            for (self.mControlled) |pair| {
                if (pair[0] != at.mID) continue;
                controlled = true;
                if (pair[1] == player.mID) return true;
            }
            if (controlled) return false;
        }
        return false;
    }

    /// Whether `player` hears the scene's own ports: any player for a scene that is nobody's overlay, otherwise only the
    /// players it is an overlay of
    fn OverlayFor(self: PortTable, scene_id: Scene.Type, player: Player) bool {
        var nobodys = true;
        for (self.mOverlays) |pair| {
            if (pair[0] != scene_id) continue;
            if (pair[1] == player.mID) return true;
            nobodys = false;
        }
        return nobodys;
    }
};

fn Add(scratch_allocator: std.mem.Allocator, walk: *std.ArrayList(WalkEntry), ref: PortRef, world: *WorldManager) !void {
    const port = ref.Port(world) orelse return;
    if (port.Id() == .none) return;
    try walk.append(scratch_allocator, .{ .mRef = ref, .mAction = port.Id() });
}

/// The scene in the scene stack that `scene`'s ports belong to: itself, or for one that isn't in the stack the nearest
/// above it that is
fn StackedSceneOf(scene: Scene) Scene {
    var current = scene;
    while (!current.IsInStack()) current = current.GetParent() orelse return current;
    return current;
}

fn StackPosOf(scene: Scene) usize {
    const stack_pos = scene.GetComponent(StackPosComponent) orelse return 0;
    return stack_pos.mPosition;
}
