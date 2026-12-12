//! The Profiler panel: a floating window, in the editor's own UI and in a game built with -Dstats (Programs/GameStats.zig),
//! of folded sections. Nothing folded is there: what is in a section, and the rows under a tree's row, are made when it
//! is opened and deleted when it is folded (and every section's content while the window is closed), so only what can
//! be seen has entities. Only that is refreshed, when the scheduler says the stats are due
//! (Scheduler.STATS_REFRESH_SECONDS), and a line that changes is laid out and drawn again.
//!
//! Time: the engine profiler's tree (Core/Profiler.zig), a node per zone per place it was called from, each titled with
//! how long it takes a pass of the loop over the passes the profiler remembers: on average, the 99th percentile, the
//! worst, its own time without the zones inside it, and how many times it runs. A node that starts a world's part of the
//! tree (Profiler.StartsWorld) has the world's name in front, and the line above the tree adds up each world's time.
//! Under it, the same for the GPU's work (Profiler.gGPU), a rendered frame a pass, on a backend that times it
//! (Backend.GPUTimes).
//!
//! CPU memory: the memory tree (Allocators.MemoryNode): Application at the top, then the engine and the program, then
//! the worlds and the engine's managers, then their ECSs and each ECS's component arrays, each row with what it and
//! everything under it holds now. It doesn't need the profiler running, and is built again whenever a node comes or goes.
//!
//! Video memory: the driver's count of all of it at the top (Backend.DriverVideo), then what the engine made
//! (GPUCounts), by owner and then by what each resource is for (GPUCounts.Group), and what it didn't (the swapchain,
//! pipelines, the driver's own). Built again whenever a group is met for the first time. Beside it, how much of the
//! texture atlas is in use, by size of texture (Backend.AtlasUsage), when the backend has one.
//!
//! World contents: the last rendered frame's stats for each world (EngineStats): what was drawn, the BVHs and how many
//! entities there are, a folded section per world, the editor's three worlds in the editor and the Game world's in a
//! game. Conflicts: whether hooks would conflict if each system run's hooks ran in parallel (ConflictReport), with the
//! checkbox that turns measuring on. Above every section, frames and passes of the loop a second.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const Profiler = @import("../Core/Profiler.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const UIManager = @import("../UI/UIManager.zig");
const LayoutItemComponent = @import("../ECSComponents/EComponents.zig").LayoutItemComponent;
const Vec2 = @import("../Math/MathTypes.zig").Vec2;
const MemoryNode = @import("../Core/Allocators.zig").MemoryNode;
const GPUCounts = @import("../Core/GPUCounts.zig");
const Bytes = @import("../Core/Allocators.zig").Bytes;
const TargetPlatforms = @import("../Core/TargetPlatforms.zig");
const EngineStats = @import("../Core/EngineStats.zig");
const BVH = @import("../Core/BVH.zig");
const ConflictReport = @import("../ECS/ConflictReport.zig");
const SelectedTag = @import("../ECSComponents/EComponents.zig").SelectedTag;
const AtlasSlots = @import("../TextureManager/AtlasSlots.zig");

const ProfilerPanel = @This();

/// Where the window opens, from the middle of the editor UI, and how big it is
const AT = Vec2(f32){ .x = 0, .y = 50 };
const SIZE = Vec2(f32){ .x = 900, .y = 620 };

/// How many systems the Conflicts section shows, those with the most hooks
const CONFLICT_LINES = 8;

/// Which program it is in, which decides the worlds whose rendering it shows
pub const Shows = enum {
    /// the Game, Editor and Simulate worlds
    Editor,
    /// the Game world only, the one a game has
    Game,
};

/// One world's rendering section: a line for each stat
const WorldLines = struct {
    Objects: Entity,
    Quads: Entity,
    Glyphs: Entity,
    Shadings: Entity,
    /// the BVH over each layer's shapes: how deep a ray walks down it
    OverlayBVH: Entity,
    GameBVH: Entity,
    /// how good each tree is (BVH.TreeStats.Cost): lower is better for the same shapes
    BVHCosts: Entity,
    /// the world's own trees (WorldBVH), every scene in them, built once a frame
    WorldBVH: Entity,
    Entities: Entity,
};

/// A world's folded section in the World contents section, with its lines while it is open
const WorldSection = struct {
    Section: Section = .{},
    Lines: ?WorldLines = null,

    fn Make(engine_context: *EngineContext, parent: Entity, title: []const u8) !WorldSection {
        return .{ .Section = try Section.Make(engine_context, parent, title) };
    }

    /// Its lines made if it was opened, deleted if it was folded. Only while World contents is open, which only is
    /// while the window is. Whether they came or went
    fn Sync(self: *WorldSection, engine_context: *EngineContext) !bool {
        switch (self.Section.Change(true)) {
            .None => return false,
            .Wanted => {
                const lines: Widgets.Parent = .{ .Entity = self.Section.Content() };
                self.Lines = .{
                    .Objects = try Widgets.Label(engine_context, lines, ""),
                    .Quads = try Widgets.Label(engine_context, lines, ""),
                    .Glyphs = try Widgets.Label(engine_context, lines, ""),
                    .Shadings = try Widgets.Label(engine_context, lines, ""),
                    .OverlayBVH = try Widgets.Label(engine_context, lines, ""),
                    .GameBVH = try Widgets.Label(engine_context, lines, ""),
                    .BVHCosts = try Widgets.Label(engine_context, lines, ""),
                    .WorldBVH = try Widgets.Label(engine_context, lines, ""),
                    .Entities = try Widgets.Label(engine_context, lines, ""),
                };
                self.Section.Built = true;
                return true;
            },
            .Unwanted => {
                try self.Section.Empty(engine_context);
                self.Lines = null;
                return true;
            },
        }
    }
};

/// A profiler node's row
const Row = struct {
    Node: Widgets.Fold,
    /// its title, the line its numbers are on
    Title: Entity,
};

/// One profiler's tree in the Time section, a row per node, added as the profiler meets them
const ZoneTree = struct {
    /// where the tree goes, made with the window so the tree's place in the section is kept for it
    Content: Entity = .uninit,
    /// made the first time it's refreshed with the profiler running
    Tree: ?Entity = null,
    /// a row per profiler node, at the node's index, null until the row above it is open. The root's is never used: its
    /// children go straight in the tree
    Rows: std.ArrayList(?Row) = .empty,

    fn Update(self: *ZoneTree, engine_context: *EngineContext, profiler: *const Profiler) !void {
        _ = try self.SyncRows(engine_context, profiler);
        try self.Refresh(engine_context, profiler);
    }

    /// Rows only while their parent's row is open: the row of each node that has none whose parent's row is there and
    /// open is made under it, folded, and a row whose parent's row was folded is deleted with everything in it. Nodes
    /// come after their parents, so a parent's row is settled before its children's. Whether any row came or went
    fn SyncRows(self: *ZoneTree, engine_context: *EngineContext, profiler: *const Profiler) !bool {
        const keep_allocator = engine_context.ProgramKeep();
        if (self.Tree == null) {
            //the root's row is the tree itself, so the top nodes go in it like any other node goes in its parent's content
            const tree = try Widgets.Tree(engine_context, .{ .Entity = self.Content });
            self.Tree = tree;
            try self.Rows.append(keep_allocator, .{ .Node = .{ .Node = tree, .Header = tree, .Content = tree }, .Title = .uninit });
        }
        try self.Rows.appendNTimes(keep_allocator, null, profiler.NodeCount() - self.Rows.items.len);
        var changed = false;
        for (self.Rows.items[1..], 1..) |*row, node_ind| {
            const node: Profiler.NodeIndex = @intCast(node_ind);
            const parent = profiler.GetNode(node).mParent;
            const parent_row = self.Rows.items[parent];
            const parent_open = parent_row != null and (parent == Profiler.ROOT or !IsFolded(parent_row.?.Node));
            if (row.*) |made| {
                if (parent_open) continue;
                //a parent's row deleted on this pass took this one's entities with it
                if (parent_row != null) try Widgets.Remove(engine_context, made.Node.Node, &.{});
                row.* = null;
                changed = true;
                continue;
            }
            if (!parent_open) continue;
            const fold = try Widgets.TreeNode(engine_context, .{ .Entity = parent_row.?.Node.Content.? }, try Title(engine_context, profiler, node), .{
                .Open = false,
            });
            row.* = .{ .Node = fold, .Title = UIManager.LabelOf(fold.Header).? };
            changed = true;
        }
        return changed;
    }

    /// The numbers on every row whose parents are all open
    fn Refresh(self: *ZoneTree, engine_context: *EngineContext, profiler: *const Profiler) !void {
        const rows = self.Rows.items;
        const shown = try engine_context.ProgramScratch().alloc(bool, rows.len);
        shown[Profiler.ROOT] = true;
        for (rows[1..], 1..) |maybe_row, node_ind| {
            const parent = profiler.GetNode(@intCast(node_ind)).mParent;
            shown[node_ind] = maybe_row != null and shown[parent] and (parent == Profiler.ROOT or !IsFolded(rows[parent].?.Node));
            if (!shown[node_ind]) continue;
            const row = maybe_row.?;

            const node: Profiler.NodeIndex = @intCast(node_ind);
            const summary = profiler.Summarize(node);
            var inside: i96 = 0;
            var children = profiler.Children(node);
            while (children.next()) |child| inside += profiler.Average(child).toNanoseconds();
            const own: std.Io.Duration = .fromNanoseconds(@max(0, summary.Avg.toNanoseconds() - inside));
            try SetLine(engine_context, row.Title, "{s}   {f} / {f} / {f}   own {f}   x{d:.1}", .{
                try Title(engine_context, profiler, node),
                Profiler.Time{ .mDuration = summary.Avg },
                Profiler.Time{ .mDuration = summary.P99 },
                Profiler.Time{ .mDuration = summary.Max },
                Profiler.Time{ .mDuration = own },
                summary.Calls,
            });
        }
    }

    /// After its section's content was deleted, with the tree in it
    fn Forget(self: *ZoneTree) void {
        self.Content = .uninit;
        self.Tree = null;
        self.Rows.clearRetainingCapacity();
    }

    fn Deinit(self: *ZoneTree, keep_allocator: std.mem.Allocator) void {
        self.Rows.deinit(keep_allocator);
    }
};

/// What a row of the video memory tree is for
const VideoRowOf = union(enum) {
    /// everything, as the driver counts it
    All,
    /// what the engine made
    Ours,
    /// what it didn't: the driver's count less the engine's
    Rest,
    /// the chunks a backend takes from the driver and hands out pieces of itself (GPUCounts.Chunks)
    Chunks,
    Owner: GPUCounts.Owner,
    /// a GPUCounts.Group, by its index
    Group: u32,
    /// how much of the texture atlas is in use
    Atlas,
    /// one size class's use of it (AtlasHandle), by the class
    AtlasBin: u8,
    /// what one owner's slots take of it
    AtlasOwner: GPUCounts.Owner,
};

/// A video memory tree node's row
const VideoRow = struct {
    Of: VideoRowOf,
    Fold: Widgets.Fold,
    Title: Entity,
    /// the row of the node above it, null for the top ones
    Parent: ?usize,
    /// whether the rows under it are there: while it is open
    Filled: bool = false,
};

/// A memory tree node's row
const MemoryRow = struct {
    Node: *MemoryNode,
    Fold: Widgets.Fold,
    Title: Entity,
    /// the row of the node above it, null for the top
    Parent: ?usize,
    /// whether the rows of the nodes under it are there: while it is open
    Filled: bool = false,
};

/// A folded section of the window: its header is always there, what is in it only while it is open (and the window is)
const Section = struct {
    Fold: Widgets.Fold = .{ .Node = .uninit, .Header = .uninit, .Content = null },
    Built: bool = false,

    fn Make(engine_context: *EngineContext, parent: Entity, title: []const u8) !Section {
        return .{ .Fold = try Widgets.CollapsingHeader(engine_context, .{ .Entity = parent }, title, false) };
    }

    fn Content(self: Section) Entity {
        return self.Fold.Content.?;
    }

    /// Whether it should have what is in it, and doesn't (Wanted) or does and shouldn't (Unwanted)
    fn Change(self: Section, window_open: bool) enum { None, Wanted, Unwanted } {
        const want = window_open and !IsFolded(self.Fold);
        if (want and !self.Built) return .Wanted;
        if (!want and self.Built) return .Unwanted;
        return .None;
    }

    /// Deletes what is in it
    fn Empty(self: *Section, engine_context: *EngineContext) !void {
        try RemoveChildren(engine_context, self.Content());
        self.Built = false;
    }
};

mWindow: Entity = .uninit,
/// Above the sections: frames drawn and passes of the loop a second
mRates: Entity = .uninit,
mTime: Section = .{},
mMemory: Section = .{},
mVideo: Section = .{},
mContents: Section = .{},
mConflicts: Section = .{},
/// The CPU memory section's note
mMemoryNote: Entity = .uninit,
/// The game's memory against the target platform's budgets (TargetPlatforms), under each memory section's note
mCPUBudget: Entity = .uninit,
mVideoBudget: Entity = .uninit,
/// The game's GPU Scratch against the target platform's Scratch MB, under the video budget
mScratchBudget: Entity = .uninit,
/// Which program it is in: what the budget lines are of, and the worlds whose contents it shows
mShows: Shows = .Editor,
/// Made when the Video memory section is opened, and again when a GPU resource group is met for the first time
mVideoTree: ?Entity = null,
/// A row per video tree node that is there, parents before their children
mVideoRows: std.ArrayList(VideoRow) = .empty,
/// How many groups GPUCounts had when the video rows were built
mVideoGroups: usize = 0,
/// Which owners had atlas slots when the video rows were built, a bit each
mVideoAtlasOwners: u32 = 0,
/// Made when the CPU memory section is opened, and again when the tree changes (mMemoryVersion)
mMemoryTree: ?Entity = null,
/// A row per memory node that is there, parents before their children
mMemoryRows: std.ArrayList(MemoryRow) = .empty,
/// Allocators.gTreeVersion when the memory rows were built
mMemoryVersion: u32 = 0,
/// The line above the loop's tree saying what the numbers are
mNote: Entity = .uninit,
/// Under it, how long each world takes a pass (Profiler.WorldAverage)
mWorlds: Entity = .uninit,
/// The loop's tree (Profiler.gMain, or the profiler Update is given)
mLoop: ZoneTree = .{},
/// The line above the GPU's tree saying what its numbers are, or why there are none
mGPUNote: Entity = .uninit,
/// The GPU's tree, a rendered frame a pass
mGPU: ZoneTree = .{},
/// The profiler the GPU's tree shows (tests give their own)
mGPUProfiler: *const Profiler = &Profiler.gGPU,
/// The World contents section: a folded section for each world it shows (Shows), with its lines while it is open. The
/// sections are there while World contents is open
mGame: WorldSection = .{},
mEditor: ?WorldSection = null,
mSimulate: ?WorldSection = null,
/// The Conflicts section: the Measure checkbox's box (checked is SelectedTag on it), a total, and a line for each of
/// the systems with the most hooks, see ConflictReport
mMeasureBox: Entity = .uninit,
mConflictTotal: Entity = .uninit,
mConflictLines: [CONFLICT_LINES]Entity = undefined,
/// Refreshed on the next Update whether or not the stats are due (Scheduler), so the rows show as soon as it opens
mRefreshNow: bool = true,

/// Builds the window, closed, at the top of `scene`: the line above the sections and their headers. What is in a
/// section is made while it is open (Update)
pub fn Build(engine_context: *EngineContext, scene: Scene, shows: Shows) !ProfilerPanel {
    const zone = Tracy.ZoneInit("ProfilerPanel::Build", @src());
    defer zone.Deinit();
    const window = try Widgets.FloatingWindow(engine_context, scene, "Profiler", SIZE, AT);
    const self = ProfilerPanel{
        .mWindow = window.Window,
        .mRates = try Widgets.Label(engine_context, .{ .Entity = window.Content }, ""),
        .mTime = try Section.Make(engine_context, window.Content, "Time"),
        .mMemory = try Section.Make(engine_context, window.Content, "CPU memory"),
        .mVideo = try Section.Make(engine_context, window.Content, "Video memory"),
        .mContents = try Section.Make(engine_context, window.Content, "World contents (the last rendered frame)"),
        .mConflicts = try Section.Make(engine_context, window.Content, "Conflicts (if hooks ran in parallel)"),
        .mShows = shows,
    };
    try WidgetActions.CloseWindow(engine_context, self.mWindow);
    return self;
}

pub fn Deinit(self: *ProfilerPanel, keep_allocator: std.mem.Allocator) void {
    self.mLoop.Deinit(keep_allocator);
    self.mGPU.Deinit(keep_allocator);
    self.mMemoryRows.deinit(keep_allocator);
    self.mVideoRows.deinit(keep_allocator);
}

pub fn IsOpen(self: ProfilerPanel) bool {
    return WidgetActions.IsWindowOpen(self.mWindow);
}

/// Opens the window in front of the others, or closes it
pub fn Toggle(self: ProfilerPanel, engine_context: *EngineContext) !void {
    try WidgetActions.ToggleWindow(engine_context, self.mWindow);
}

/// Once a frame, before layout: what is in each section and tree row opened since made, and what is in each folded
/// since deleted (all of it while the window is closed). Then while it is open, when the scheduler says the stats are
/// due, rows for the nodes `profiler` has met since, and the numbers on everything that is there
pub fn Update(self: *ProfilerPanel, engine_context: *EngineContext, profiler: *const Profiler) !void {
    const zone = Tracy.ZoneInit("ProfilerPanel::Update", @src());
    defer zone.Deinit();
    const open = self.IsOpen();
    //made now, not at the next refresh, so nothing opens empty
    if (try self.SyncOpen(engine_context, profiler, open)) self.mRefreshNow = true;
    if (!open) {
        self.mRefreshNow = true;
        return;
    }
    if (self.mConflicts.Built) try self.SyncMeasuring(engine_context);
    if (!self.mRefreshNow and !engine_context.mScheduler.CanRun(.StatsRefresh)) return;
    self.mRefreshNow = false;

    //a pass of the loop can skip rendering when the GPU is behind, so frames drawn are counted apart from it
    const stats = &engine_context.mEngineStats;
    try SetLine(engine_context, self.mRates, "{d:.0} FPS   {d:.0} passes of the loop a second", .{ stats.FrameRate.mRate, stats.LoopRate.mRate });
    if (self.mMemory.Built) try self.UpdateMemory(engine_context);
    if (self.mVideo.Built) try self.UpdateVideo(engine_context);
    if (self.mContents.Built) {
        try SetWorld(engine_context, self.mGame, stats.LastGameWorldStats);
        if (self.mEditor) |world| try SetWorld(engine_context, world, stats.LastEditorWorldStats);
        if (self.mSimulate) |world| try SetWorld(engine_context, world, stats.LastSimulateWorldStats);
    }
    if (self.mConflicts.Built) try self.SetConflicts(engine_context, &engine_context.mTransactions.mConflicts);

    if (!self.mTime.Built) return;
    if (profiler.IsRunning()) {
        try SetLine(engine_context, self.mNote, "A pass of the loop, over the last {d}: average, 99th percentile, worst, own time (without the zones inside), times run", .{profiler.LoopsKept()});
        try self.SetWorlds(engine_context, profiler);
        try self.mLoop.Update(engine_context, profiler);
    } else try WidgetActions.SetText(engine_context, self.mNote, "Not measuring");
    try self.UpdateGPU(engine_context);
}

/// Each pass of the loop: each section's content made if it was opened, deleted if it was folded or the window closed;
/// then in each tree that is there, the rows under any row opened since made and those under any row folded since
/// deleted. Whether anything came or went
fn SyncOpen(self: *ProfilerPanel, engine_context: *EngineContext, profiler: *const Profiler, window_open: bool) !bool {
    const zone = Tracy.ZoneInit("ProfilerPanel::SyncOpen", @src());
    defer zone.Deinit();
    var changed = false;

    switch (self.mTime.Change(window_open)) {
        .None => {},
        .Wanted => {
            const content: Widgets.Parent = .{ .Entity = self.mTime.Content() };
            self.mNote = try Widgets.Label(engine_context, content, "");
            self.mWorlds = try Widgets.Label(engine_context, content, "");
            self.mLoop.Content = try Widgets.Column(engine_context, content);
            self.mGPUNote = try Widgets.Label(engine_context, content, "");
            self.mGPU.Content = try Widgets.Column(engine_context, content);
            self.mTime.Built = true;
            changed = true;
        },
        .Unwanted => {
            try self.mTime.Empty(engine_context);
            self.mLoop.Forget();
            self.mGPU.Forget();
            changed = true;
        },
    }
    switch (self.mMemory.Change(window_open)) {
        .None => {},
        .Wanted => {
            const content: Widgets.Parent = .{ .Entity = self.mMemory.Content() };
            self.mMemoryNote = try Widgets.Label(engine_context, content, "Held now, everything under each included: total (structs and what they hold), held, of it its own, the structs' own bytes, allocations, Scratch taken the last pass");
            self.mCPUBudget = try Widgets.Label(engine_context, content, "");
            self.mMemory.Built = true;
            changed = true;
        },
        .Unwanted => {
            try self.mMemory.Empty(engine_context);
            self.mMemoryTree = null;
            self.mMemoryRows.clearRetainingCapacity();
            changed = true;
        },
    }
    switch (self.mVideo.Change(window_open)) {
        .None => {},
        .Wanted => {
            const content: Widgets.Parent = .{ .Entity = self.mVideo.Content() };
            self.mVideoBudget = try Widgets.Label(engine_context, content, "");
            self.mScratchBudget = try Widgets.Label(engine_context, content, "");
            self.mVideo.Built = true;
            changed = true;
        },
        .Unwanted => {
            try self.mVideo.Empty(engine_context);
            self.mVideoTree = null;
            self.mVideoRows.clearRetainingCapacity();
            changed = true;
        },
    }
    switch (self.mContents.Change(window_open)) {
        .None => {},
        .Wanted => {
            const content = self.mContents.Content();
            self.mGame = try WorldSection.Make(engine_context, content, "Game World");
            if (self.mShows == .Editor) {
                self.mEditor = try WorldSection.Make(engine_context, content, "Editor World");
                self.mSimulate = try WorldSection.Make(engine_context, content, "Simulate World");
            }
            self.mContents.Built = true;
            changed = true;
        },
        .Unwanted => {
            try self.mContents.Empty(engine_context);
            self.mGame = .{};
            self.mEditor = null;
            self.mSimulate = null;
            changed = true;
        },
    }
    if (self.mContents.Built) {
        changed = try self.mGame.Sync(engine_context) or changed;
        if (self.mEditor) |*world| changed = try world.Sync(engine_context) or changed;
        if (self.mSimulate) |*world| changed = try world.Sync(engine_context) or changed;
    }
    switch (self.mConflicts.Change(window_open)) {
        .None => {},
        .Wanted => {
            try self.BuildConflicts(engine_context);
            self.mConflicts.Built = true;
            changed = true;
        },
        .Unwanted => {
            try self.mConflicts.Empty(engine_context);
            changed = true;
        },
    }

    //a stale memory tree's nodes may be gone: it is built again at the next refresh
    if (self.mMemoryTree != null and self.mMemoryVersion == @import("../Core/Allocators.zig").gTreeVersion) {
        changed = try self.SyncMemoryRows(engine_context) or changed;
    }
    if (self.mVideoTree != null) changed = try self.SyncVideoRows(engine_context) or changed;
    if (self.mLoop.Tree != null and profiler.IsRunning()) changed = try self.mLoop.SyncRows(engine_context, profiler) or changed;
    if (self.mGPU.Tree != null and self.mGPUProfiler.IsRunning()) changed = try self.mGPU.SyncRows(engine_context, self.mGPUProfiler) or changed;
    return changed;
}

/// Deletes everything in `entity`, keeping it
fn RemoveChildren(engine_context: *EngineContext, entity: Entity) !void {
    var children: std.ArrayList(Entity) = .empty;
    var iter = entity.GetIterator(.Child);
    while (iter.next()) |child| try children.append(engine_context.ProgramScratch(), child);
    for (children.items) |child| try Widgets.Remove(engine_context, child, &.{});
}

/// Rows of a tree whose rows say which is above them (Parent) and whether theirs are there (Filled): the rows under
/// folded ones deleted, everything in them with them, and the rest moved up to keep the list without gaps. Parents
/// come before their children, so whether a row's parent went is known by the time it is reached; a row's entities are
/// deleted only under a row still there, else they went with it. Whether any went
fn PruneFolded(comptime RowType: type, engine_context: *EngineContext, rows: *std.ArrayList(RowType)) !bool {
    var changed = false;
    const moved_to = try engine_context.ProgramScratch().alloc(?usize, rows.items.len);
    var kept: usize = 0;
    for (rows.items, 0..) |row, row_ind| {
        //a kept parent is already at its new place, before this row's, and nothing is written over it after
        const goes = if (row.Parent) |parent| moved_to[parent] == null or IsFolded(rows.items[moved_to[parent].?].Fold) else false;
        if (goes) {
            if (row.Parent) |parent| if (moved_to[parent] != null) try Widgets.Remove(engine_context, row.Fold.Node, &.{});
            moved_to[row_ind] = null;
            changed = true;
            continue;
        }
        moved_to[row_ind] = kept;
        var moved = row;
        if (row.Parent) |parent| moved.Parent = moved_to[parent].?;
        rows.items[kept] = moved;
        kept += 1;
    }
    rows.shrinkRetainingCapacity(kept);
    for (rows.items) |*row| {
        if (IsFolded(row.Fold)) row.Filled = false;
    }
    return changed;
}

/// The GPU's tree: how long its work takes a rendered frame, on a backend that times it
fn UpdateGPU(self: *ProfilerPanel, engine_context: *EngineContext) !void {
    const gpu = self.mGPUProfiler;
    const timing = engine_context.mRenderer.mBackend.GPUTimes() orelse {
        try WidgetActions.SetText(engine_context, self.mGPUNote, "The GPU: not measured, this GPU has no clock for it");
        return;
    };
    if (!gpu.IsRunning()) {
        try WidgetActions.SetText(engine_context, self.mGPUNote, "The GPU: not measuring");
        return;
    }
    var line: std.Io.Writer.Allocating = .init(engine_context.ProgramScratch());
    try line.writer.print("The GPU, a rendered frame over the last {d}: average, 99th percentile, worst, own time (without the pieces inside), times run", .{gpu.LoopsKept()});
    if (timing.Missed > 0) try line.writer.print(". The last frame ran out of timestamps: {d} pieces not timed", .{timing.Missed});
    try WidgetActions.SetText(engine_context, self.mGPUNote, line.written());
    try self.mGPU.Update(engine_context, gpu);
}

/// The memory tree's rows: built again, the top one folded, if a node came or went, then the numbers on every row that
/// can be seen
fn UpdateMemory(self: *ProfilerPanel, engine_context: *EngineContext) !void {
    const platforms = &engine_context.mTargetPlatforms;
    try self.SetBudgetLine(engine_context, self.mCPUBudget, .CPU, platforms.mLastUsage, platforms.Target().mCPUMemoryMB);
    const root = engine_context._Internal.Memory.Root();
    const version = @import("../Core/Allocators.zig").gTreeVersion;
    if (self.mMemoryTree == null or self.mMemoryVersion != version) {
        if (self.mMemoryTree) |tree| try Widgets.Remove(engine_context, tree, &.{});
        self.mMemoryRows.clearRetainingCapacity();
        const tree = try Widgets.Tree(engine_context, .{ .Entity = self.mMemory.Content() });
        self.mMemoryTree = tree;
        try self.AddMemoryRow(engine_context, root, tree, null);
        self.mMemoryVersion = version;
    }

    //parents come before their children, so whether a parent's row can be seen is known by the time its children's are
    const rows = self.mMemoryRows.items;
    const shown = try engine_context.ProgramScratch().alloc(bool, rows.len);
    for (rows, 0..) |row, row_ind| {
        shown[row_ind] = if (row.Parent) |parent| shown[parent] and !IsFolded(rows[parent].Fold) else true;
        if (!shown[row_ind]) continue;
        const total = row.Node.Totals();
        const own = row.Node.mCounts.Read();
        try SetLine(engine_context, row.Title, "{s}   {f}   held {f} ({f} its own)   structs {f}   {d} allocs   Scratch {f}", .{
            row.Node.mName,
            Bytes{ .mBytes = total.Bytes() },
            Bytes{ .mBytes = total.Held },
            Bytes{ .mBytes = own.KeepBytes },
            Bytes{ .mBytes = @intCast(total.Size) },
            total.Allocs,
            Bytes{ .mBytes = total.Scratch },
        });
    }
}

/// A row for `node` under `parent`, folded, with nothing under it until it is opened (SyncMemoryRows)
fn AddMemoryRow(self: *ProfilerPanel, engine_context: *EngineContext, node: *MemoryNode, parent: Entity, parent_row: ?usize) !void {
    const fold = try Widgets.TreeNode(engine_context, .{ .Entity = parent }, node.mName, .{
        .Open = false,
    });
    try self.mMemoryRows.append(engine_context.ProgramKeep(), .{ .Node = node, .Fold = fold, .Title = UIManager.LabelOf(fold.Header).?, .Parent = parent_row });
}

/// The rows under each memory row opened since made, and those under each row folded since deleted, everything in them
/// with them. Whether any came or went
fn SyncMemoryRows(self: *ProfilerPanel, engine_context: *EngineContext) !bool {
    var changed = try PruneFolded(MemoryRow, engine_context, &self.mMemoryRows);
    //the rows under each open one that has none. Rows made here go at the end, folded, so they are passed over
    const rows = &self.mMemoryRows;
    var row_ind: usize = 0;
    while (row_ind < rows.items.len) : (row_ind += 1) {
        const row = rows.items[row_ind];
        if (row.Filled or IsFolded(row.Fold)) continue;
        rows.items[row_ind].Filled = true;
        var children = row.Node.Children();
        while (children.next()) |child| {
            try self.AddMemoryRow(engine_context, child, row.Fold.Content.?, row_ind);
            changed = true;
        }
    }
    return changed;
}

/// What the game is using of one of the target platform's budgets, and what that is of: in the editor only as near as
/// it can tell what is the game's, in a game all of it
fn SetBudgetLine(self: *ProfilerPanel, engine_context: *EngineContext, label: Entity, kind: BudgetKind, usage: TargetPlatforms.Usage, budget_mb: u32) !void {
    const platforms = &engine_context.mTargetPlatforms;
    const bytes = switch (kind) {
        .CPU => usage.CPU,
        .Video => usage.Video,
    };
    const budget: u64 = @as(u64, budget_mb) * 1024 * 1024;
    const percent = if (budget == 0) 0 else 100 * bytes / budget;
    var line: std.Io.Writer.Allocating = .init(engine_context.ProgramScratch());
    const writer = &line.writer;
    try writer.print("Budget ({s}): {f} of {f}, {d}%{s}   =", .{
        platforms.GetName(platforms.mTarget),
        Bytes{ .mBytes = @intCast(bytes) },
        Bytes{ .mBytes = @intCast(budget) },
        percent,
        if (bytes > budget) ", over" else "",
    });
    //what it is made of: the game's own parts, then the engine's
    const parts = usage.Parts;
    switch (kind) {
        .CPU => try writer.print(" world {f} + loaded objects {f} + assets {f}", .{ Bytes{ .mBytes = @intCast(parts.WorldCPU) }, Bytes{ .mBytes = @intCast(parts.ObjectsCPU) }, Bytes{ .mBytes = @intCast(parts.AssetsCPU) } }),
        .Video => try writer.print(" world {f} + assets {f}", .{ Bytes{ .mBytes = @intCast(parts.WorldVideo) }, Bytes{ .mBytes = @intCast(parts.AssetsVideo) } }),
    }
    if (usage.Baseline) |baseline| {
        const engine_bytes = switch (kind) {
            .CPU => baseline.CPU,
            .Video => baseline.Video,
        };
        switch (self.mShows) {
            .Editor => try writer.print(" + engine {f} (measured in the game, {s})", .{ Bytes{ .mBytes = @intCast(engine_bytes) }, platforms.RecordedOn() }),
            .Game => try writer.print(" + engine {f} (the rest)", .{Bytes{ .mBytes = @intCast(engine_bytes) }}),
        }
    } else try writer.writeAll(" + engine not measured yet: run the game built with -Dstats once");
    try WidgetActions.SetText(engine_context, label, line.written());
}

const BudgetKind = enum { CPU, Video };

/// The most GPU Scratch one of the game's frames took, against what a frame of a game gets with the target platform's
/// Scratch MB
fn SetScratchLine(engine_context: *EngineContext, label: Entity) !void {
    const platforms = &engine_context.mTargetPlatforms;
    const scratch = platforms.mLastUsage.Scratch;
    const percent = if (scratch.Room == 0) 0 else 100 * scratch.Peak / scratch.Room;
    try SetLine(engine_context, label, "GPU scratch ({s}): the most a frame took {f} of the {f} a frame gets ({d} MB Scratch MB), {d}%{s}", .{
        platforms.GetName(platforms.mTarget),
        Bytes{ .mBytes = @intCast(scratch.Peak) },
        Bytes{ .mBytes = @intCast(scratch.Room) },
        platforms.Target().mScratchMB,
        percent,
        if (scratch.Peak > scratch.Room) ", over" else "",
    });
}

/// The video memory tree's rows: built again, the top ones folded, if a group was met since, then the numbers on each
/// row that is there
fn UpdateVideo(self: *ProfilerPanel, engine_context: *EngineContext) !void {
    const platforms = &engine_context.mTargetPlatforms;
    try self.SetBudgetLine(engine_context, self.mVideoBudget, .Video, platforms.mLastUsage, platforms.Target().mVideoMemoryMB);
    try SetScratchLine(engine_context, self.mScratchBudget);
    const gpu = &engine_context.mGPUCounts;
    if (self.mVideoTree == null or self.mVideoGroups != gpu.mGroups.items.len or self.mVideoAtlasOwners != AtlasOwners(gpu)) try self.BuildVideoRows(engine_context);

    const driver = engine_context.mRenderer.mBackend.DriverVideo();
    const ours = gpu.TotalBytes();
    const atlas = engine_context.mRenderer.mBackend.AtlasUsage() orelse AtlasSlots.AtlasUsage{};
    for (self.mVideoRows.items) |row| {
        switch (row.Of) {
            .All => if (driver) |usage| {
                try SetLine(engine_context, row.Title, "Video memory   {f}   {f} on the GPU (of a {f} budget), {f} shared", .{
                    Bytes{ .mBytes = @intCast(usage.Used + usage.Shared) },
                    Bytes{ .mBytes = @intCast(usage.Used) },
                    Bytes{ .mBytes = @intCast(usage.Budget) },
                    Bytes{ .mBytes = @intCast(usage.Shared) },
                });
            } else try SetLine(engine_context, row.Title, "Video memory   {f}   (the driver's count can't be read here)", .{Bytes{ .mBytes = @intCast(ours) }}),
            .Ours => try SetLine(engine_context, row.Title, "Made by the engine   {f}", .{Bytes{ .mBytes = @intCast(ours) }}),
            .Chunks => {
                const chunks = gpu.mChunks orelse GPUCounts.Chunks{};
                try SetLine(engine_context, row.Title, "GPU memory chunks   {f} held, {f} of it handed out", .{ Bytes{ .mBytes = @intCast(chunks.Held) }, Bytes{ .mBytes = @intCast(chunks.HandedOut) } });
            },
            .Rest => if (driver) |usage| {
                try SetLine(engine_context, row.Title, "Not made by the engine: the swapchain, pipelines, the driver's own   {f}", .{
                    Bytes{ .mBytes = @as(i64, @intCast(usage.Used + usage.Shared)) - @as(i64, @intCast(ours)) },
                });
            } else try SetLine(engine_context, row.Title, "Not made by the engine: the swapchain, pipelines, the driver's own   can't be read here", .{}),
            .Owner => |owner| {
                const counts = gpu.CountsOf(owner);
                try SetLine(engine_context, row.Title, "{s}   {f}   peak {f}", .{ OwnerName(owner), Bytes{ .mBytes = @intCast(counts.Bytes) }, Bytes{ .mBytes = @intCast(counts.Peak) } });
            },
            .Group => |group_ind| {
                const group = gpu.mGroups.items[group_ind];
                try SetLine(engine_context, row.Title, "{s}   {f}   peak {f}   {s} x{d}", .{ group.Name, Bytes{ .mBytes = @intCast(group.Bytes) }, Bytes{ .mBytes = @intCast(group.Peak) }, group.Kind.Title(), group.Count });
            },
            .AtlasOwner => |owner| try SetLine(engine_context, row.Title, "{s}   {f}", .{ OwnerName(owner), Bytes{ .mBytes = @intCast(gpu.AtlasBytesOf(owner)) } }),
            .Atlas => try SetLine(engine_context, row.Title, "Texture atlas in use   {f} in slots holding a texture   the array {d} layers ({f})", .{
                Bytes{ .mBytes = @intCast(atlas.UsedBytes) },
                atlas.Layers,
                Bytes{ .mBytes = @intCast(atlas.Layers * atlas.LayerBytes) },
            }),
            .AtlasBin => |class_ind| {
                const class = atlas.Classes[class_ind];
                try SetLine(engine_context, row.Title, "Up to {d} px   {f} in {d} slots   {d} free in {d} pages of 8 x 8", .{ class.MaxSize, Bytes{ .mBytes = @intCast(class.Used * class.SlotBytes) }, class.Used, class.Capacity - class.Used, class.Pages });
            },
        }
    }
}

/// The tree with its top rows, folded: everything, and the texture atlas when the backend has one
fn BuildVideoRows(self: *ProfilerPanel, engine_context: *EngineContext) !void {
    const gpu = &engine_context.mGPUCounts;
    if (self.mVideoTree) |tree| try Widgets.Remove(engine_context, tree, &.{});
    self.mVideoRows.clearRetainingCapacity();
    const tree = try Widgets.Tree(engine_context, .{ .Entity = self.mVideo.Content() });
    self.mVideoTree = tree;
    self.mVideoGroups = gpu.mGroups.items.len;
    self.mVideoAtlasOwners = AtlasOwners(gpu);
    try self.AddVideoRow(engine_context, tree, .All, null);
    if (engine_context.mRenderer.mBackend.AtlasUsage() != null) try self.AddVideoRow(engine_context, tree, .Atlas, null);
}

/// The rows under each video row opened since made, and those under each row folded since deleted. Whether any came or
/// went
fn SyncVideoRows(self: *ProfilerPanel, engine_context: *EngineContext) !bool {
    var changed = try PruneFolded(VideoRow, engine_context, &self.mVideoRows);
    const rows = &self.mVideoRows;
    //rows made here go at the end, folded, so they are passed over
    var row_ind: usize = 0;
    while (row_ind < rows.items.len) : (row_ind += 1) {
        const row = rows.items[row_ind];
        if (row.Filled or IsFolded(row.Fold)) continue;
        rows.items[row_ind].Filled = true;
        try self.AddVideoChildren(engine_context, row.Of, row.Fold.Content.?, row_ind);
        changed = true;
    }
    return changed;
}

/// The rows under a video row: under everything what the engine made and what it didn't; under what it made each owner
/// with groups, and the chunks; under an owner its groups; under the atlas its size classes, then each owner with slots
/// in it. Which texture is where is the Asset Handles panel's
fn AddVideoChildren(self: *ProfilerPanel, engine_context: *EngineContext, of: VideoRowOf, content: Entity, row: usize) !void {
    const gpu = &engine_context.mGPUCounts;
    switch (of) {
        .All => {
            try self.AddVideoRow(engine_context, content, .Ours, row);
            try self.AddVideoRow(engine_context, content, .Rest, row);
        },
        .Ours => {
            for (0..GPUCounts.OWNER_COUNT) |owner_ind| {
                const owner: GPUCounts.Owner = @intCast(owner_ind);
                for (gpu.mGroups.items) |group| {
                    if (group.Owner != owner) continue;
                    try self.AddVideoRow(engine_context, content, .{ .Owner = owner }, row);
                    break;
                }
            }
            if (gpu.mChunks != null) try self.AddVideoRow(engine_context, content, .Chunks, row);
        },
        .Owner => |owner| {
            for (gpu.mGroups.items, 0..) |group, group_ind| {
                if (group.Owner == owner) try self.AddVideoRow(engine_context, content, .{ .Group = @intCast(group_ind) }, row);
            }
        },
        .Atlas => {
            for (0..@typeInfo(@FieldType(AtlasSlots.AtlasUsage, "Classes")).array.len) |class_ind| {
                try self.AddVideoRow(engine_context, content, .{ .AtlasBin = @intCast(class_ind) }, row);
            }
            for (0..GPUCounts.OWNER_COUNT) |owner_ind| {
                if (self.mVideoAtlasOwners & (@as(u32, 1) << @intCast(owner_ind)) == 0) continue;
                try self.AddVideoRow(engine_context, content, .{ .AtlasOwner = @intCast(owner_ind) }, row);
            }
        },
        .Rest, .Chunks, .Group, .AtlasBin, .AtlasOwner => {},
    }
}

/// The owners with slots in the texture atlas, a bit each
fn AtlasOwners(gpu: *const GPUCounts) u32 {
    var owners: u32 = 0;
    for (0..GPUCounts.OWNER_COUNT) |owner_ind| {
        if (gpu.AtlasBytesOf(@intCast(owner_ind)) > 0) owners |= @as(u32, 1) << @intCast(owner_ind);
    }
    return owners;
}

/// A row of the video memory tree under `parent`, folded; a leaf when nothing ever goes under it
fn AddVideoRow(self: *ProfilerPanel, engine_context: *EngineContext, parent: Entity, of: VideoRowOf, parent_row: ?usize) !void {
    const leaf = switch (of) {
        .All, .Ours, .Owner, .Atlas => false,
        .Rest, .Chunks, .Group, .AtlasBin, .AtlasOwner => true,
    };
    const fold = try Widgets.TreeNode(engine_context, .{ .Entity = parent }, "", .{
        .Open = false,
        .Leaf = leaf,
    });
    try self.mVideoRows.append(engine_context.ProgramKeep(), .{ .Of = of, .Fold = fold, .Title = UIManager.LabelOf(fold.Header).?, .Parent = parent_row });
}

fn OwnerName(owner: GPUCounts.Owner) []const u8 {
    if (owner == GPUCounts.ENGINE) return "Engine (shared)";
    return EngineContext.WorldName(owner);
}

/// Each world that ran anything, and its time a pass on average
fn SetWorlds(self: *ProfilerPanel, engine_context: *EngineContext, profiler: *const Profiler) !void {
    var line: std.Io.Writer.Allocating = .init(engine_context.ProgramScratch());
    try line.writer.writeAll("Each world, a pass on average:");
    var any = false;
    for (1..EngineContext.WORLD_NAMES.len + 1) |tag| {
        const world: Profiler.World = @intCast(tag);
        if (!RanOn(profiler, world)) continue;
        try line.writer.print("{s} {s} {f}", .{ if (any) "," else "", EngineContext.WorldName(world), Profiler.Time{ .mDuration = profiler.WorldAverage(world) } });
        any = true;
    }
    if (!any) try line.writer.writeAll(" none measured yet");
    try WidgetActions.SetText(engine_context, self.mWorlds, line.written());
}

fn RanOn(profiler: *const Profiler, world: Profiler.World) bool {
    for (1..profiler.NodeCount()) |node_ind| {
        if (profiler.GetNode(@intCast(node_ind)).mWorld == world) return true;
    }
    return false;
}

/// A node's name, with its world's in front when it starts that world's part of the tree
fn Title(engine_context: *EngineContext, profiler: *const Profiler, node: Profiler.NodeIndex) ![]const u8 {
    if (!profiler.StartsWorld(node)) return profiler.Name(node);
    return try std.fmt.allocPrint(engine_context.ProgramScratch(), "[{s}] {s}", .{ EngineContext.WorldName(profiler.GetNode(node).mWorld), profiler.Name(node) });
}

fn IsFolded(fold: Widgets.Fold) bool {
    const content = fold.Content orelse return true;
    const item = content.GetComponent(LayoutItemComponent) orelse return false;
    return item.mCollapsed;
}


/// One layer's BVH as a line: how deep its deepest and its average leaf are, then its size
fn SetTreeLine(engine_context: *EngineContext, label: Entity, layer: []const u8, tree: BVH.TreeStats) !void {
    try SetLine(engine_context, label, "{s} BVH: depth {d} (avg {d:.1}), {d} nodes, {d} leaves of {d:.1}", .{
        layer,
        tree.Depth,
        tree.AverageLeafDepth(),
        tree.Nodes,
        tree.Leaves,
        tree.AverageLeafItems(),
    });
}

/// A world's lines, from the last rendered frame's stats: kept when a pass of the loop skips rendering
fn SetWorld(engine_context: *EngineContext, world: WorldSection, stats: EngineStats.WorldStats) !void {
    const lines = world.Lines orelse return;
    const render = stats.mRenderStats;
    try SetLine(engine_context, lines.Objects, "Objects: {d}", .{render.TotalObjects});
    try SetLine(engine_context, lines.Quads, "Quads: {d}", .{render.OutputQuadNum});
    try SetLine(engine_context, lines.Glyphs, "Glyphs: {d}", .{render.OutputGlyphNum});
    try SetLine(engine_context, lines.Shadings, "Shadings: {d} (surface {d}, medium {d})", .{ render.Shadings.TotalShadings, render.Shadings.SurfShadings, render.Shadings.MedShadings });
    try SetTreeLine(engine_context, lines.OverlayBVH, "Overlay", render.OverlayBVH);
    try SetTreeLine(engine_context, lines.GameBVH, "Game", render.GameBVH);
    try SetLine(engine_context, lines.BVHCosts, "BVH cost: overlay {d:.1}, game {d:.1}", .{ render.OverlayBVH.Cost, render.GameBVH.Cost });
    const world_bvh = stats.mBVHStats;
    try SetLine(engine_context, lines.WorldBVH, "World BVH: overlay {d} items (depth {d}), game {d} items (depth {d}), {d} letter trees ({d} nodes)", .{
        world_bvh.Overlay.Items,
        world_bvh.Overlay.Depth,
        world_bvh.Game.Items,
        world_bvh.Game.Depth,
        world_bvh.LetterTrees,
        world_bvh.LetterNodes,
    });
    try SetLine(engine_context, lines.Entities, "Entities: {d}", .{stats.mECSStats.TotalEntities});
}

/// What is in the Conflicts section, made when it is opened: the box ticked if measuring is on
fn BuildConflicts(self: *ProfilerPanel, engine_context: *EngineContext) !void {
    const lines: Widgets.Parent = .{ .Entity = self.mConflicts.Content() };
    const measure_row = try Widgets.Checkbox(engine_context, lines, "Measure (ticking it starts fresh counts)");
    self.mMeasureBox = Widgets.CheckboxBox(measure_row);
    try self.mMeasureBox.SetTag(engine_context, SelectedTag, engine_context.mTransactions.mConflicts.mOn);
    self.mConflictTotal = try Widgets.Label(engine_context, lines, "");
    for (&self.mConflictLines) |*line| line.* = try Widgets.Label(engine_context, lines, "");
}

/// Measuring follows the checkbox, and starts from nothing each time it is ticked
fn SyncMeasuring(self: *ProfilerPanel, engine_context: *EngineContext) !void {
    const conflicts = &engine_context.mTransactions.mConflicts;
    const ticked = self.mMeasureBox.HasComponent(SelectedTag);
    if (ticked == conflicts.mOn) return;
    if (ticked) conflicts.Clear(engine_context.Keep());
    conflicts.mOn = ticked;
}

/// The total and a line for each of the systems with the most hooks: how many of its hooks would conflict, how many
/// would run on their own, and the type most of its conflicts were on
fn SetConflicts(self: *ProfilerPanel, engine_context: *EngineContext, conflicts: *const ConflictReport) !void {
    var hooks: u64 = 0;
    var conflicting: u64 = 0;
    var serial: u64 = 0;
    for (conflicts.mSystems.values()) |counts| {
        hooks += counts.mHooks;
        conflicting += counts.mConflicts;
        serial += counts.mSerial;
    }
    if (hooks == 0) {
        try SetLine(engine_context, self.mConflictTotal, "{s}", .{if (conflicts.mOn) "Measuring: no hooks have run yet" else "Not measuring"});
    } else {
        const percent = 100 * @as(f64, @floatFromInt(conflicting)) / @as(f64, @floatFromInt(hooks));
        try SetLine(engine_context, self.mConflictTotal, "{d} of {d} hooks would conflict ({d:.1}%), {d} would run on their own", .{ conflicting, hooks, percent, serial });
    }

    //the systems with the most hooks first
    const order = try engine_context.ProgramScratch().alloc(usize, conflicts.mSystems.count());
    for (order, 0..) |*index, i| index.* = i;
    const values = conflicts.mSystems.values();
    std.mem.sort(usize, order, values, struct {
        fn MoreHooks(all: []const ConflictReport.Counts, a: usize, b: usize) bool {
            return all[a].mHooks > all[b].mHooks;
        }
    }.MoreHooks);

    for (self.mConflictLines, 0..) |line, line_ind| {
        if (line_ind >= order.len) {
            try SetLine(engine_context, line, "", .{});
            continue;
        }
        const name = conflicts.mSystems.keys()[order[line_ind]];
        const counts = values[order[line_ind]];
        try SetLine(engine_context, line, "{s}: {d} of {d} would conflict, {d} on their own, {d} runs{s}{s}", .{
            ShortName(name),
            counts.mConflicts,
            counts.mHooks,
            counts.mSerial,
            counts.mBatches,
            if (counts.mTypes.count() > 0) ", mostly on " else "",
            MostCounted(counts),
        });
    }
}

/// A system's or type's name without what is in front of its last '.' or "::"
fn ShortName(name: []const u8) []const u8 {
    const after_colons = if (std.mem.lastIndexOf(u8, name, "::")) |at| name[at + 2 ..] else name;
    // a type name's dots, but not those inside the brackets of a script loop's name
    if (std.mem.indexOfScalar(u8, after_colons, '(') != null) return after_colons;
    return if (std.mem.lastIndexOfScalar(u8, after_colons, '.')) |at| after_colons[at + 1 ..] else after_colons;
}

/// The type most of a system's conflicts were on, "" if none
fn MostCounted(counts: ConflictReport.Counts) []const u8 {
    var best: []const u8 = "";
    var best_count: u64 = 0;
    for (counts.mTypes.keys(), counts.mTypes.values()) |type_name, count| {
        if (count > best_count) {
            best = ShortName(type_name);
            best_count = count;
        }
    }
    return best;
}

/// Puts a formatted line on a label, if it doesn't say that already
fn SetLine(engine_context: *EngineContext, label: Entity, comptime format: []const u8, args: anytype) !void {
    try WidgetActions.SetText(engine_context, label, try std.fmt.allocPrint(label.mManager.Scratch(), format, args));
}
