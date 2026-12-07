//! An action port (ECSComponents/Shared/ActionComponent.zig): pushing it down and up, when it counts as fired for each
//! Fires On setting (a tap inside one pass included), how long it has been held, which action it is as one number the
//! same from a script's enum value as from saved names, and saving which action + when it fires but never whether it is
//! held. Run with `zig build test-engine`.
const std = @import("std");

const ActionComponent = @import("../../ECSComponents/Shared/ActionComponent.zig");
const ActionId = ActionComponent.ActionId;
const Player = @import("../../ECSObjects/Player.zig");

/// What BirdActions.zig would hold: the last part of its type's name is BirdActions, as @import("BirdActions")'s is
const BirdActions = enum { Jump, Dive };
const FrogActions = enum { Jump };

/// A player handle to tell drivers apart by; nothing reads through it
const player_1: Player = .{ .mID = 1, .mManager = undefined };

/// A port for BirdActions' `value`, read from what a save would have, with no file (only the editor needs it)
fn Port(value: []const u8, fires_on: []const u8) !ActionComponent {
    var text_buffer: [160]u8 = undefined;
    const text = try std.fmt.bufPrint(&text_buffer, "{{\"EnumFile\":null,\"Enum\":\"BirdActions\",\"Value\":\"{s}\",\"FiresOn\":\"{s}\"}}", .{ value, fires_on });
    const parsed = try std.json.parseFromSlice(ActionComponent, std.testing.allocator, text, .{});
    defer parsed.deinit();
    return parsed.value;
}

test "pushing down and up marks when it went down and came up, and who pushed it" {
    var port = try Port("Jump", "Pressed");
    port.Push(true, 100, player_1);
    try std.testing.expect(port.IsHeld());
    try std.testing.expect(port.mStarted);
    try std.testing.expect(!port.mEnded);
    try std.testing.expectEqual(player_1.mID, port.mDriver.mID);

    //down again changes nothing but who pushed it: an AI now
    port.NewPass();
    port.Push(true, 200, .uninit);
    try std.testing.expect(!port.mStarted);
    try std.testing.expectEqual(@as(i64, 100), port.mStartTime);
    try std.testing.expectEqual(Player.NullObject, port.mDriver.mID);

    port.NewPass();
    port.Push(false, 300, player_1);
    try std.testing.expect(!port.IsHeld());
    try std.testing.expect(port.mEnded);
    try std.testing.expect(!port.mStarted);
}

test "a new pass forgets going down and coming up, but held stays held" {
    var port = try Port("Jump", "Pressed");
    port.Push(true, 0, player_1);
    port.NewPass();
    try std.testing.expect(!port.mStarted);
    try std.testing.expect(!port.mEnded);
    try std.testing.expect(port.IsHeld());
}

test "Pressed fires the pass it went down, Released the pass it came up, While Held every pass it is down" {
    var pressed = try Port("Jump", "Pressed");
    var released = try Port("Jump", "Released");
    var held = try Port("Jump", "WhileHeld");
    const ports = [_]*ActionComponent{ &pressed, &released, &held };

    //nothing pushed
    for (ports) |port| try std.testing.expect(!port.Fired());

    //pass 1: down
    for (ports) |port| port.Push(true, 0, player_1);
    try std.testing.expect(pressed.Fired());
    try std.testing.expect(!released.Fired());
    try std.testing.expect(held.Fired());

    //pass 2: still down
    for (ports) |port| port.NewPass();
    try std.testing.expect(!pressed.Fired());
    try std.testing.expect(!released.Fired());
    try std.testing.expect(held.Fired());

    //pass 3: up
    for (ports) |port| {
        port.NewPass();
        port.Push(false, 10, player_1);
    }
    try std.testing.expect(!pressed.Fired());
    try std.testing.expect(released.Fired());
    try std.testing.expect(!held.Fired());

    //pass 4: nothing
    for (ports) |port| port.NewPass();
    for (ports) |port| try std.testing.expect(!port.Fired());
}

test "a tap that goes down and up inside one pass still fires, whatever it fires on" {
    var pressed = try Port("Jump", "Pressed");
    var released = try Port("Jump", "Released");
    var held = try Port("Jump", "WhileHeld");
    for ([_]*ActionComponent{ &pressed, &released, &held }) |port| {
        port.Push(true, 0, player_1);
        port.Push(false, 1, player_1);
        try std.testing.expect(!port.IsHeld());
        try std.testing.expect(port.Fired());
    }
}

test "held for counts from when it went down, and is 0 once it is up" {
    var port = try Port("Jump", "WhileHeld");
    try std.testing.expectEqual(@as(i64, 0), port.HeldFor(50));
    port.Push(true, 1_000, player_1);
    try std.testing.expectEqual(@as(i64, 500), port.HeldFor(1_500));
    port.Push(true, 1_200, player_1);
    try std.testing.expectEqual(@as(i64, 1_000), port.HeldFor(2_000));
    port.Push(false, 2_500, player_1);
    try std.testing.expectEqual(@as(i64, 0), port.HeldFor(3_000));
}

test "which action it is: the same number from a script's enum value as from the saved names" {
    const jump = try Port("Jump", "Pressed");
    try std.testing.expectEqual(ActionId.Of(BirdActions.Jump), jump.Id());
    try std.testing.expectEqual(ActionId.FromNames("BirdActions", "Jump"), jump.Id());
    try std.testing.expect(jump.Is(BirdActions.Jump));
    try std.testing.expect(!jump.Is(BirdActions.Dive));

    //same value name in another enum is another action
    try std.testing.expect(!jump.Is(FrogActions.Jump));
    try std.testing.expect(ActionId.Of(BirdActions.Jump) != ActionId.Of(FrogActions.Jump));

    //nothing picked yet
    const empty = try Port("", "Pressed");
    try std.testing.expectEqual(ActionId.none, empty.Id());
    try std.testing.expectEqual(ActionId.none, (ActionComponent{}).Id());
}

test "which action and when it fires are saved and read back, whether it is held is not" {
    var port = try Port("Dive", "WhileHeld");
    port.Push(true, 100, player_1);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    try write_stream.write(port);
    try std.testing.expectEqualStrings("{\"EnumFile\":null,\"Enum\":\"BirdActions\",\"Value\":\"Dive\",\"FiresOn\":\"WhileHeld\"}", out.written());

    const parsed = try std.json.parseFromSlice(ActionComponent, std.testing.allocator, out.written(), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.Is(BirdActions.Dive));
    try std.testing.expectEqual(ActionComponent.FiresOn.WhileHeld, parsed.value.mFiresOn);
    try std.testing.expect(!parsed.value.IsHeld());
}

test "a save with no Fires On fires when pressed" {
    const text = "{\"EnumFile\":null,\"Enum\":\"BirdActions\",\"Value\":\"Jump\"}";
    const parsed = try std.json.parseFromSlice(ActionComponent, std.testing.allocator, text, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(ActionComponent.FiresOn.Pressed, parsed.value.mFiresOn);
}

test "a copy is the same action, let go of" {
    var port = try Port("Jump", "Released");
    port.Push(true, 100, player_1);
    const copy = try port.Clone(undefined, std.testing.allocator);
    try std.testing.expectEqual(port.Id(), copy.Id());
    try std.testing.expectEqual(ActionComponent.FiresOn.Released, copy.mFiresOn);
    try std.testing.expect(!copy.IsHeld());
    try std.testing.expect(!copy.mStarted);
    try std.testing.expectEqual(Player.NullObject, copy.mDriver.mID);
}
