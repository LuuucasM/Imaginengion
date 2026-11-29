//Written by the editor. Run from this folder: `zig build game` builds the game into zig-out/<name>/,
//`zig build rungame` builds and runs it, `zig build check` checks every .zig file compiles. Delete this comment to
//keep your own build.zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    @import("GameEngine").ProjectBuild(b);
}
