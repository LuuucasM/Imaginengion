//! Which platform's budgets a game is held to (GameBuild/PlatformBudgets.zig), as a project's build picks it from the
//! project's Platforms.json. Run with `zig build test`.
const std = @import("std");

const PlatformBudgets = @import("../../GameBuild/PlatformBudgets.zig");

const FILE =
    \\{"Platforms": [
    \\  {"Name": "PC", "CPUMemoryMB": 8192, "VideoMemoryMB": 4096},
    \\  {"Name": "Switch 2", "CPUMemoryMB": 3072, "VideoMemoryMB": 1024}
    \\], "Target": "Switch 2"}
;

test "the game is held to the project's target, or the platform asked for by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const target = try PlatformBudgets.Pick(allocator, FILE, null);
    try std.testing.expectEqualStrings("Switch 2", target.Name);
    try std.testing.expectEqual(3072, target.CPUMemoryMB);
    try std.testing.expectEqual(1024, target.VideoMemoryMB);

    const pc = try PlatformBudgets.Pick(allocator, FILE, "PC");
    try std.testing.expectEqual(8192, pc.CPUMemoryMB);
    try std.testing.expectError(error.UnknownPlatform, PlatformBudgets.Pick(allocator, FILE, "Toaster"));
}

test "a project with no Platforms.json, or none named as its target, has a new project's" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const none = try PlatformBudgets.Pick(allocator, null, null);
    try std.testing.expectEqualStrings(PlatformBudgets.DEFAULT_NAME, none.Name);
    try std.testing.expectEqual(PlatformBudgets.DEFAULT_CPU_MB, none.CPUMemoryMB);

    const untargeted = try PlatformBudgets.Pick(allocator, "{\"Platforms\": [{\"Name\": \"Phone\", \"CPUMemoryMB\": 2048, \"VideoMemoryMB\": 512}]}", null);
    try std.testing.expectEqualStrings("Phone", untargeted.Name);
}
