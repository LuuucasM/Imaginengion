//! A .zig file built as a data file, a DataComponent's (DataComponent plan, .claude/notes/data-component-plan.md): a
//! struct of fields the editor shows and saves, and nothing that runs (ScriptExport.DataExports). Building, loading,
//! instances and swapping in a new build when the file changes are a script's (a ScriptAsset of kind Data, held here),
//! so its variables go through ScriptValues like a script's. Its own asset type because one file can be used both ways:
//! the same file's ScriptAsset is a separate build, of the file as a script
const std = @import("std");
const DataAsset = @This();

const EngineContext = @import("../../Core/EngineContext.zig");
const ScriptABI = @import("../../Scripts/ScriptABI.zig");
const ScriptAsset = @import("ScriptAsset.zig");
const LoadJob = @import("../../ECSManagers/LoadJob.zig");

pub const Name: []const u8 = "DataAsset";

/// With the scripts that read it, which are built with its struct (ScriptAsset)
pub const ReplacedTogether = true;

mBuild: ScriptAsset = .{ ._Kind = .Data },

pub fn Prepare(self: *DataAsset, load: *const LoadJob.Context) !void {
    try self.mBuild.Prepare(load);
}

pub fn Finish(self: *DataAsset, engine_context: *EngineContext, load: *const LoadJob.Context) !void {
    try self.mBuild.Finish(engine_context, load);
}

pub fn NothingToPrepare(engine_context: *EngineContext, rel_path: []const u8) bool {
    return ScriptAsset.IsCompiledIn(engine_context, rel_path, .Data);
}

pub fn Deinit(self: *DataAsset, engine_context: *EngineContext, keep_allocator: std.mem.Allocator) void {
    self.mBuild.Deinit(engine_context, keep_allocator);
}

/// Its new build swapped in, every instance carried over by field name (ScriptAsset.Replace)
pub fn Replace(self: *DataAsset, engine_context: *EngineContext, load: *const LoadJob.Context, failure: ?anyerror) !void {
    try self.mBuild.Replace(engine_context, load, failure);
}

/// Whether a project file it imports changed last frame
pub fn DependencyChanged(self: *const DataAsset, engine_context: *EngineContext) bool {
    return self.mBuild.DependencyChanged(engine_context);
}

/// Its fields: the variable table ScriptValues works from
pub fn GetInfo(self: *const DataAsset) *const ScriptABI.ScriptInfo {
    return self.mBuild.GetInfo();
}

/// Goes up each time a new build is swapped in, which can move the fields
pub fn Generation(self: *const DataAsset) u32 {
    return self.mBuild.mGeneration;
}

/// A new instance of the fields: a copy of instance `copy_from`'s, or the struct's defaults when null, made in
/// `keep_allocator` (the Keep of the object it is for)
pub fn NewInstance(self: *DataAsset, engine_context: *EngineContext, keep_allocator: std.mem.Allocator, copy_from: ?u32) !u32 {
    return self.mBuild.NewInstance(engine_context, keep_allocator, copy_from);
}

pub fn FreeInstance(self: *DataAsset, engine_context: *EngineContext, id: u32) void {
    self.mBuild.FreeInstance(engine_context, id);
}

/// Where instance `id`'s fields are, until it is freed or a new build is swapped in (Replace)
pub fn GetInstance(self: *const DataAsset, id: u32) ?*anyopaque {
    return self.mBuild.GetInstance(id);
}
