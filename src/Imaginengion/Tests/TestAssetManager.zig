//! For a test whose engine builds widgets: each widget gets its stock script, a script asset, so the test's engine needs
//! the asset manager running, which knows the scripts compiled into the test exe (AManager.mCompiledScripts), and the
//! Io it opens files with. Not a test file itself
const std = @import("std");
const EngineContext = @import("../Core/EngineContext.zig");

/// Gives `engine_context` (a bare one, `.{}`) the thread pool its Io forwards to and a running asset manager
pub fn Init(engine_context: *EngineContext) !void {
    engine_context._Internal.ThreadPool = std.Io.Threaded.init(engine_context._Internal.KeepHeap.allocator(), .{
        .concurrent_limit = .nothing,
        .async_limit = .nothing,
    });
    try engine_context.mAssetManager.Init(engine_context);
}

/// Destroys every asset, after the worlds are gone (their script children give their instances back first). Not
/// AManager.Deinit, which closes the working folder's handle, the process's
pub fn Deinit(engine_context: *EngineContext) void {
    const keep_allocator = engine_context.Keep();
    const asset_manager = &engine_context.mAssetManager;
    asset_manager.mECSManager.Deinit(engine_context);
    asset_manager.mUUIDToWorldID.deinit(keep_allocator);
    asset_manager.mEventManager.Deinit(keep_allocator);
    asset_manager.mCWDPath.deinit(keep_allocator);
}
