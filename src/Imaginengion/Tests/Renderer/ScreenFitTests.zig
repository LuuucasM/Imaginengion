//! How a game's cameras fit the window (Renderer/ScreenFit.zig): the whole of the game's screen shape always shows,
//! with more of the world or black bars filling the rest, and the setting's file. Run with `zig build test-engine`.
const std = @import("std");

const EngineContext = @import("../../Core/EngineContext.zig");
const ScreenFit = @import("../../Renderer/ScreenFit.zig");

const eps = 0.0001;

test "a window the game's shape shows exactly the game's shape, either way" {
    for ([_]ScreenFit.ExtraSpace{ .ShowMoreWorld, .BlackBars }) |extra_space| {
        const fit = ScreenFit{ .mExtraSpace = extra_space };
        const fitted = fit.Fit(1920, 1080);
        try std.testing.expectEqual(1920, fitted.Width);
        try std.testing.expectEqual(1080, fitted.Height);
        try std.testing.expectApproxEqAbs(1, fitted.FovScale, eps);
    }
}

test "showing more world: a wider window keeps the FOV and shows more to the sides" {
    const fitted = (ScreenFit{}).Fit(2560, 1080);
    try std.testing.expectEqual(2560, fitted.Width);
    try std.testing.expectApproxEqAbs(1, fitted.FovScale, eps);
}

test "showing more world: a narrower window widens the FOV so the game's whole width still fits" {
    //a square window: 16:9's width only fits if it sees 16/9 as far up and down
    const fitted = (ScreenFit{}).Fit(1000, 1000);
    try std.testing.expectEqual(1000, fitted.Width);
    try std.testing.expectEqual(1000, fitted.Height);
    try std.testing.expectApproxEqAbs(16.0 / 9.0, fitted.FovScale, eps);

    //the width it sees at the edge, tan(half fov) * scale * aspect, is the game shape's
    const tan_half: f32 = 0.5;
    const seen_across = tan_half * fitted.FovScale * 1.0;
    try std.testing.expectApproxEqAbs(tan_half * 16.0 / 9.0, seen_across, eps);
}

test "black bars: the picture is the game's shape, as big as fits, and the FOV is kept" {
    const fit = ScreenFit{ .mExtraSpace = .BlackBars };
    //wider: bars on the sides
    const wide = fit.Fit(2560, 1080);
    try std.testing.expectEqual(1920, wide.Width);
    try std.testing.expectEqual(1080, wide.Height);
    try std.testing.expectApproxEqAbs(1, wide.FovScale, eps);
    //narrower: bars above and below
    const tall = fit.Fit(1080, 1920);
    try std.testing.expectEqual(1080, tall.Width);
    try std.testing.expectEqual(608, tall.Height);
    try std.testing.expectApproxEqAbs(1, tall.FovScale, eps);
}

test "a picture placed in an area is centered and as big as fits" {
    const sides = ScreenFit.Place(1920, 1080, 2560, 1080);
    try std.testing.expectApproxEqAbs(320, sides.X, eps);
    try std.testing.expectApproxEqAbs(0, sides.Y, eps);
    try std.testing.expectApproxEqAbs(1, sides.Scale, eps);

    //a picture of other units than its area: scaled to it
    const scaled = ScreenFit.Place(16, 9, 1600, 1200);
    try std.testing.expectApproxEqAbs(100, scaled.Scale, eps);
    try std.testing.expectApproxEqAbs(0, scaled.X, eps);
    try std.testing.expectApproxEqAbs(150, scaled.Y, eps);
}

test "the game's shape is kept to whole sides from 1 to MAX_SIDE" {
    var fit = ScreenFit{};
    const version = fit.mVersion;
    fit.SetShape(0, 5000);
    try std.testing.expectEqual(1, fit.mShapeWidth);
    try std.testing.expectEqual(ScreenFit.MAX_SIDE, fit.mShapeHeight);
    try std.testing.expect(fit.mVersion != version);
    //the same shape again changes nothing
    const after = fit.mVersion;
    fit.SetShape(1, ScreenFit.MAX_SIDE);
    try std.testing.expectEqual(after, fit.mVersion);
}

test "the setting is saved to its file and read back, and a file without it is a new project's" {
    const engine_context = try std.heap.page_allocator.create(EngineContext);
    defer std.heap.page_allocator.destroy(engine_context);
    engine_context.* = .{};
    defer _ = engine_context._Internal.KeepHeap.deinit();

    var fit = ScreenFit{};
    fit.SetShape(21, 9);
    fit.SetExtraSpace(.BlackBars);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var write_stream: std.json.Stringify = .{ .writer = &out.writer };
    try fit.SaveProjectSettings(engine_context, &write_stream);

    var loaded = ScreenFit{};
    var scanner = std.json.Scanner.initCompleteInput(engine_context.Scratch(), out.written());
    defer scanner.deinit();
    try loaded.LoadProjectSettings(engine_context, &scanner);
    try std.testing.expectEqual(21, loaded.mShapeWidth);
    try std.testing.expectEqual(9, loaded.mShapeHeight);
    try std.testing.expectEqual(.BlackBars, loaded.mExtraSpace);

    var scanner_empty = std.json.Scanner.initCompleteInput(engine_context.Scratch(), "{}");
    defer scanner_empty.deinit();
    try loaded.LoadProjectSettings(engine_context, &scanner_empty);
    try std.testing.expectEqual(16, loaded.mShapeWidth);
    try std.testing.expectEqual(9, loaded.mShapeHeight);
    try std.testing.expectEqual(.ShowMoreWorld, loaded.mExtraSpace);
}
