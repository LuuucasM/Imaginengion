//! Sprite animation: reading a .flip file (ECSComponents/Asset/SpriteAnimAsset.zig) and which frame shows when,
//! SpriteAnimComponent's timer on its world's clocks (Update), its playing by name hash and saving, and turning an Aseprite sheet into a .flip file (Animation/AsepriteImport.zig).
//! Run with `zig build test-engine`.
const std = @import("std");
const TestClocks = @import("../Core/TestClocks.zig");

const SpriteAnimAsset = @import("../../ECSComponents/Asset/SpriteAnimAsset.zig");
const SpriteAnimComponent = @import("../../ECSComponents/Entity/SpriteAnimComponent.zig");
const WorldClocks = @import("../../Core/WorldClocks.zig");
const AsepriteImport = @import("../../Animation/AsepriteImport.zig");

/// A bird: Flap, three frames along the top half of a texture (100, 50 and 150 ms), and Die, one frame
const BIRD =
    \\{ "Animations": [
    \\    { "Name": "Flap", "Rects": [ [0.0, 0.5, 0.25, 1.0], [0.25, 0.5, 0.5, 1.0], [0.5, 0.5, 1.0, 1.0] ], "Ends": [ 100, 150, 300 ] },
    \\    { "Name": "Die", "Rects": [ [0.0, 0.0, 0.25, 0.5] ], "Ends": [ 400 ] }
    \\] }
;

fn ParseText(text: []const u8) !SpriteAnimAsset {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    return try SpriteAnimAsset.Parse(std.testing.allocator, arena.allocator(), text);
}

fn Free(file: *SpriteAnimAsset) void {
    file.Deinit(undefined, std.testing.allocator);
}

test "a .flip file's animations: names, rects as UVs, ends as their frames' times" {
    var file = try ParseText(BIRD);
    defer Free(&file);

    try std.testing.expectEqual(2, file.mAnims.len);
    try std.testing.expectEqual(4, file.mFrames.len);
    try std.testing.expectEqualStrings("Flap", file.AnimName(0));
    try std.testing.expectEqualStrings("Die", file.AnimName(1));
    try std.testing.expectEqual(@as(?u32, 1), file.AnimIndex(SpriteAnimAsset.NameHash("Die")));
    try std.testing.expectEqual(@as(?u32, null), file.AnimIndex(SpriteAnimAsset.NameHash("Swim")));

    const third = file.mFrames.get(2);
    try std.testing.expectEqual(@as(f32, 0.5), third.mUV0.x);
    try std.testing.expectEqual(@as(f32, 0.5), third.mUV0.y);
    try std.testing.expectEqual(@as(f32, 1.0), third.mUV1.x);
    try std.testing.expectEqual(@as(f32, 1.0), third.mUV1.y);
    try std.testing.expectEqual(300, file.Length(0));
    try std.testing.expectEqual(400, file.Length(1));
}

test "a .flip file that can't be played isn't read" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const keep = std.testing.allocator;
    const Anim = struct {
        fn Of(comptime body: []const u8) []const u8 {
            return "{ \"Animations\": [ " ++ body ++ " ] }";
        }
    };
    try std.testing.expectError(error.NotAnAnimation, SpriteAnimAsset.Parse(keep, a, "not json"));
    try std.testing.expectError(error.NotAnAnimation, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"A\", \"Rects\": [ [0, 0, 1] ], \"Ends\": [ 100 ] }")));
    try std.testing.expectError(error.NoAnimations, SpriteAnimAsset.Parse(keep, a, Anim.Of("")));
    try std.testing.expectError(error.NoName, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"\", \"Rects\": [ [0, 0, 1, 1] ], \"Ends\": [ 100 ] }")));
    try std.testing.expectError(error.DuplicateName, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"A\", \"Rects\": [ [0, 0, 1, 1] ], \"Ends\": [ 100 ] }, { \"Name\": \"A\", \"Rects\": [ [0, 0, 1, 1] ], \"Ends\": [ 100 ] }")));
    try std.testing.expectError(error.NoFrames, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"A\", \"Rects\": [], \"Ends\": [] }")));
    try std.testing.expectError(error.CountMismatch, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"A\", \"Rects\": [ [0, 0, 1, 1] ], \"Ends\": [ 100, 200 ] }")));
    try std.testing.expectError(error.EndsNotIncreasing, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"A\", \"Rects\": [ [0, 0, 1, 1], [0, 0, 1, 1] ], \"Ends\": [ 100, 100 ] }")));
    try std.testing.expectError(error.EndsNotIncreasing, SpriteAnimAsset.Parse(keep, a, Anim.Of("{ \"Name\": \"A\", \"Rects\": [ [0, 0, 1, 1] ], \"Ends\": [ 0 ] }")));
}

test "each frame shows until its end, and the last past its animation's end" {
    var file = try ParseText(BIRD);
    defer Free(&file);

    try std.testing.expectEqual(0, file.FrameAt(0, 0));
    try std.testing.expectEqual(0, file.FrameAt(0, 99));
    try std.testing.expectEqual(1, file.FrameAt(0, 100));
    try std.testing.expectEqual(1, file.FrameAt(0, 149));
    try std.testing.expectEqual(2, file.FrameAt(0, 150));
    try std.testing.expectEqual(2, file.FrameAt(0, 5000));
    //the second animation's frames come after the first's
    try std.testing.expectEqual(3, file.FrameAt(1, 0));
    try std.testing.expectEqual(3, file.FrameAt(1, 5000));
}

const ms = std.time.ns_per_ms;

test "an animation goes by its world's clock: one that loops wraps round, one that plays once stops at its end" {
    var clocks: WorldClocks = .{};
    var looping: SpriteAnimComponent = .{};
    //starts the first pass it is seen
    try std.testing.expectEqual(@as(u32, 0), looping.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 250 * ms);
    try std.testing.expectEqual(@as(u32, 250), looping.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 50), looping.Update(&clocks, 300));
    try std.testing.expect(!looping.IsStopped());

    var once: SpriteAnimComponent = .{ .mLoop = false, .mSpeed = 2 };
    try std.testing.expectEqual(@as(u32, 0), once.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 200 * ms);
    try std.testing.expectEqual(@as(u32, 300), once.Update(&clocks, 300));
    try std.testing.expect(once.IsStopped());
    //stopped: stays on its last frame
    TestClocks.Advance(&clocks, 200 * ms);
    try std.testing.expectEqual(@as(u32, 300), once.Update(&clocks, 300));

    once.Restart();
    try std.testing.expectEqual(@as(u32, 0), once.Update(&clocks, 300));
    try std.testing.expect(!once.IsStopped());
}

test "pausing the game holds an animation on the Game clock, one on the Unscaled clock goes on" {
    var clocks: WorldClocks = .{};
    var game: SpriteAnimComponent = .{};
    var unscaled: SpriteAnimComponent = .{ .mClock = .Unscaled };
    _ = game.Update(&clocks, 1000);
    _ = unscaled.Update(&clocks, 1000);

    clocks.SetPaused(true);
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 0), game.Update(&clocks, 1000));
    try std.testing.expectEqual(@as(u32, 100), unscaled.Update(&clocks, 1000));

    //slow motion
    clocks.SetPaused(false);
    clocks.SetScale(0.5);
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 50), game.Update(&clocks, 1000));
    try std.testing.expectEqual(@as(u32, 200), unscaled.Update(&clocks, 1000));
}

test "a speed change, a stop or another clock carries on from the frame it is on" {
    var clocks: WorldClocks = .{};
    var anim: SpriteAnimComponent = .{};
    _ = anim.Update(&clocks, 1000);
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 100), anim.Update(&clocks, 1000));

    anim.mSpeed = 2;
    try std.testing.expectEqual(@as(u32, 100), anim.Update(&clocks, 1000));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 300), anim.Update(&clocks, 1000));

    //stopped by a script, then the pass the same frame
    anim.Stop();
    try std.testing.expectEqual(@as(u32, 300), anim.Update(&clocks, 1000));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 300), anim.Update(&clocks, 1000));
    anim.mPlaying = true;
    try std.testing.expectEqual(@as(u32, 300), anim.Update(&clocks, 1000));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 500), anim.Update(&clocks, 1000));

    //the game paused, so the two clocks read differently: onto the Unscaled one, from the same point
    clocks.SetPaused(true);
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 500), anim.Update(&clocks, 1000));
    anim.mClock = .Unscaled;
    try std.testing.expectEqual(@as(u32, 500), anim.Update(&clocks, 1000));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 700), anim.Update(&clocks, 1000));
}

test "played backwards, it starts at its end: one that loops wraps round to its end, one that plays once stops at its start" {
    var clocks: WorldClocks = .{};
    var looping: SpriteAnimComponent = .{ .mSpeed = -1 };
    try std.testing.expectEqual(@as(u32, 300), looping.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 200), looping.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 250 * ms);
    try std.testing.expectEqual(@as(u32, 250), looping.Update(&clocks, 300));

    var once: SpriteAnimComponent = .{ .mSpeed = -1, .mLoop = false };
    try std.testing.expectEqual(@as(u32, 300), once.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 250 * ms);
    try std.testing.expectEqual(@as(u32, 50), once.Update(&clocks, 300));
    TestClocks.Advance(&clocks, 100 * ms);
    try std.testing.expectEqual(@as(u32, 0), once.Update(&clocks, 300));
    try std.testing.expect(once.IsStopped());
}

test "Play finds animations by a hash made when it compiles, and leaves the one it has alone" {
    var file = try ParseText(BIRD);
    defer Free(&file);
    var anim: SpriteAnimComponent = .{};

    //no name: the file's first
    try std.testing.expectEqual(@as(?u32, 0), anim.AnimIndexIn(&file));

    anim.Play("Die");
    try std.testing.expectEqual(comptime SpriteAnimAsset.NameHash("Die"), anim.mHash);
    try std.testing.expectEqual(@as(?u32, 1), anim.AnimIndexIn(&file));
    try std.testing.expectEqual(1, anim.mIndex);
    try std.testing.expectEqualStrings("Die", anim.GetAnimName());

    //asked again every frame: carries on, and a one-shot that ended stays ended
    anim.mRestart = false;
    anim.mPlaying = false;
    anim.Play("Die");
    try std.testing.expect(!anim.mRestart);
    try std.testing.expect(anim.IsStopped());

    //by a name only known running, the same: another one starts over
    try anim.PlayByName("Flap");
    try std.testing.expect(!anim.IsStopped());
    try std.testing.expect(anim.mRestart);
    try std.testing.expectEqual(@as(?u32, 0), anim.AnimIndexIn(&file));
    const too_long: [SpriteAnimComponent.MAX_NAME_LEN + 1]u8 = @splat('x');
    try std.testing.expectError(error.NameTooLong, anim.PlayByName(&too_long));

    //one the file hasn't
    anim.Play("Swim");
    try std.testing.expectEqual(@as(?u32, null), anim.AnimIndexIn(&file));
}

test "an animation's place is looked for again when its file is read with them moved" {
    var file = try ParseText(BIRD);
    defer Free(&file);
    var anim: SpriteAnimComponent = .{};
    anim.Play("Die");
    try std.testing.expectEqual(@as(?u32, 1), anim.AnimIndexIn(&file));

    var reordered = try ParseText(
        \\{ "Animations": [ { "Name": "Die", "Rects": [ [0, 0, 1, 1] ], "Ends": [ 400 ] },
        \\                  { "Name": "Flap", "Rects": [ [0, 0, 1, 1] ], "Ends": [ 100 ] } ] }
    );
    defer Free(&reordered);
    try std.testing.expectEqual(@as(?u32, 0), anim.AnimIndexIn(&reordered));
}

test "a sprite animation is saved with its animation by name and read back" {
    var anim: SpriteAnimComponent = .{};
    anim.Play("Flap");
    anim.mSpeed = -1.5;
    anim.mLoop = false;
    anim.mClock = .Unscaled;

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    try write_stream.write(anim);
    try std.testing.expectEqualStrings("{\"File\":null,\"Anim\":\"Flap\",\"Speed\":-1.5,\"Loop\":false,\"Playing\":true,\"Clock\":\"Unscaled\"}", out.written());

    const parsed = try std.json.parseFromSlice(SpriteAnimComponent, std.testing.allocator, out.written(), .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("Flap", parsed.value.GetAnimName());
    try std.testing.expectEqual(SpriteAnimAsset.NameHash("Flap"), parsed.value.mHash);
    try std.testing.expectEqual(@as(f32, -1.5), parsed.value.mSpeed);
    try std.testing.expect(!parsed.value.mLoop);
    try std.testing.expectEqual(WorldClocks.Clock.Unscaled, parsed.value.mClock);
    //a loaded one starts over when it is first seen
    try std.testing.expect(parsed.value.mRestart);
    try std.testing.expect(!parsed.value.mFile.IsIDValid());
}

/// What Aseprite writes for a 3-frame bird on a 64x24 sheet, frames as a hash, with a tag in each direction
const ASEPRITE_HASH =
    \\{ "frames": {
    \\    "bird 0.aseprite": { "frame": { "x": 0, "y": 0, "w": 16, "h": 12 }, "rotated": false, "trimmed": false, "duration": 100 },
    \\    "bird 1.aseprite": { "frame": { "x": 16, "y": 0, "w": 16, "h": 12 }, "rotated": false, "trimmed": false, "duration": 50 },
    \\    "bird 2.aseprite": { "frame": { "x": 32, "y": 0, "w": 32, "h": 12 }, "rotated": false, "trimmed": false, "duration": 150 }
    \\  },
    \\  "meta": { "app": "https://www.aseprite.org/", "image": "bird.png", "format": "RGBA8888", "size": { "w": 64, "h": 24 },
    \\    "frameTags": [
    \\      { "name": "Flap", "from": 0, "to": 2, "direction": "forward" },
    \\      { "name": "Back", "from": 0, "to": 2, "direction": "reverse" },
    \\      { "name": "Bob", "from": 0, "to": 2, "direction": "pingpong" },
    \\      { "name": "Dead", "from": 2, "to": 2 }
    \\    ] } }
;

/// Aseprite's `contents` imported and read back as a .flip file
fn Import(arena: *std.heap.ArenaAllocator, contents: []const u8, untagged_name: []const u8) !SpriteAnimAsset {
    const text = try AsepriteImport.Convert(arena.allocator(), contents, untagged_name);
    return try SpriteAnimAsset.Parse(std.testing.allocator, arena.allocator(), text);
}

test "an Aseprite sheet names its image, or doesn't" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("bird.png", (try AsepriteImport.ImageOf(a, ASEPRITE_HASH)).?);
    try std.testing.expect(try AsepriteImport.ImageOf(a, "{ \"frames\": [], \"meta\": { \"size\": { \"w\": 1, \"h\": 1 } } }") == null);
    try std.testing.expect(try AsepriteImport.ImageOf(a, "{ \"meta\": { \"image\": \"\" } }") == null);
    try std.testing.expect(try AsepriteImport.ImageOf(a, "not json") == null);
}

fn ExpectEnds(file: *const SpriteAnimAsset, anim_index: u32, expected: []const u32) !void {
    const anim = file.mAnims.get(anim_index);
    try std.testing.expectEqualSlices(u32, expected, file.mFrames.items(.mEnd)[anim.mFirst..][0..anim.mCount]);
}

test "an Aseprite sheet imports as a .flip file, a tag an animation in its direction" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var file = try Import(&arena, ASEPRITE_HASH, "bird");
    defer Free(&file);

    try std.testing.expectEqual(4, file.mAnims.len);
    try std.testing.expectEqualStrings("Flap", file.AnimName(0));
    try std.testing.expectEqualStrings("Dead", file.AnimName(3));
    //each frame's own duration, added up in the order played
    try ExpectEnds(&file, 0, &.{ 100, 150, 300 });
    try ExpectEnds(&file, 1, &.{ 150, 200, 300 });
    //there and back: 0 1 2 1
    try ExpectEnds(&file, 2, &.{ 100, 150, 300, 350 });
    try ExpectEnds(&file, 3, &.{150});

    //the third frame: pixels 32..64 across, the top 12 of 24 rows, as UVs from the bottom left
    const flap = file.mAnims.get(0);
    const third = file.mFrames.get(flap.mFirst + 2);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), third.mUV0.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), third.mUV0.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), third.mUV1.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), third.mUV1.y, 1e-6);
    //Back starts on the third frame
    const back_first = file.mFrames.get(file.mAnims.get(1).mFirst);
    try std.testing.expectEqual(third.mUV0, back_first.mUV0);
    try std.testing.expectEqual(third.mUV1, back_first.mUV1);
}

test "an Aseprite sheet with no tags imports as one animation named for it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var file = try Import(&arena,
        \\{ "frames": [ { "frame": { "x": 0, "y": 0, "w": 8, "h": 8 } }, { "frame": { "x": 8, "y": 0, "w": 8, "h": 8 } } ],
        \\  "meta": { "size": { "w": 16, "h": 8 } } }
    , "coin");
    defer Free(&file);
    try std.testing.expectEqual(1, file.mAnims.len);
    try std.testing.expectEqualStrings("coin", file.AnimName(0));
    try ExpectEnds(&file, 0, &.{ AsepriteImport.DEFAULT_FRAME_MS, 2 * AsepriteImport.DEFAULT_FRAME_MS });
}

test "an Aseprite sheet that can't be imported isn't" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frame = "{ \"frame\": { \"x\": 0, \"y\": 0, \"w\": 8, \"h\": 8 } }";
    const size = "\"size\": { \"w\": 8, \"h\": 8 }";
    try std.testing.expectError(error.NotJson, AsepriteImport.Convert(a, "not json", "x"));
    try std.testing.expectError(error.NoFrames, AsepriteImport.Convert(a, "{ \"frames\": [], \"meta\": { " ++ size ++ " } }", "x"));
    try std.testing.expectError(error.BadFrame, AsepriteImport.Convert(a, "{ \"frames\": [ { \"frame\": { \"x\": 0 } } ], \"meta\": { " ++ size ++ " } }", "x"));
    try std.testing.expectError(error.RotatedFrame, AsepriteImport.Convert(a, "{ \"frames\": [ { \"rotated\": true, \"frame\": { \"x\": 0, \"y\": 0, \"w\": 8, \"h\": 8 } } ], \"meta\": { " ++ size ++ " } }", "x"));
    try std.testing.expectError(error.NoSize, AsepriteImport.Convert(a, "{ \"frames\": [ " ++ frame ++ " ] }", "x"));
    try std.testing.expectError(error.BadTag, AsepriteImport.Convert(a, "{ \"frames\": [ " ++ frame ++ " ], \"meta\": { " ++ size ++ ", \"frameTags\": [ { \"name\": \"X\", \"from\": 0, \"to\": 1 } ] } }", "x"));
    try std.testing.expectError(error.DuplicateTag, AsepriteImport.Convert(a, "{ \"frames\": [ " ++ frame ++ " ], \"meta\": { " ++ size ++ ", \"frameTags\": [ { \"name\": \"X\", \"from\": 0, \"to\": 0 }, { \"name\": \"X\", \"from\": 0, \"to\": 0 } ] } }", "x"));
}
