const std = @import("std");
const EngineContext = @import("../../Core/EngineContext.zig");
const LoadJob = @import("../../ECSManagers/LoadJob.zig");

/// On an asset for as long as it is being loaded in the background (LoadJob), and so what says that it is: the assets with
/// one are the ones still loading (AManager.NumLoading), those waiting for a thread among them. AManager.FinishLoads takes it
/// off once the load has ended
const LoadingComponent = @This();

pub const Name: []const u8 = "LoadingComponent";

/// The jobs, one for each kind the file is being loaded as (a .zig file as a script and as a data file, say), linked by
/// LoadJob.mNext. Never none
mFirst: ?*LoadJob = null,

/// The asset goes, or the engine closes, with it still loading: the jobs are told to stop, and waited for
pub fn Deinit(self: *LoadingComponent, engine_context: *EngineContext, _: std.mem.Allocator) void {
    while (self.mFirst) |job| {
        self.mFirst = job.mNext;
        job.Destroy(engine_context, true);
    }
}

/// A load belongs to one asset
pub fn Clone(_: *const LoadingComponent, _: *EngineContext, _: std.mem.Allocator) !LoadingComponent {
    return error.AssetNotDuplicatable;
}

/// The job loading it as `kind`, null if there is none
pub fn Find(self: *const LoadingComponent, kind: usize) ?*LoadJob {
    var next = self.mFirst;
    while (next) |job| : (next = job.mNext) {
        if (job.mKind == kind) return job;
    }
    return null;
}

/// Takes `job` off the list, which leaves it the caller's
pub fn Take(self: *LoadingComponent, job: *LoadJob) void {
    var link = &self.mFirst;
    while (link.*) |linked| : (link = &linked.mNext) {
        if (linked != job) continue;
        link.* = job.mNext;
        job.mNext = null;
        return;
    }
}
