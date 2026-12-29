//! The open template windows (TmplEditPanel), one for each template being edited, and undo in them. They share the template
//! editing world, and so one history (Histories.Tmpls): undo takes back the newest edit in any of them, and the window it was
//! in comes to the front. Opening and closing a window are steps too, as they make and delete the template's objects: undoing
//! a close opens the window again on what came back, undoing an open closes it.
//!
//! A window closing always saves its template, also when undo or redo closes it. The first window to open isn't a step, and
//! the last one to close clears the history: there would be no window left to undo in.
const std = @import("std");
const Tracy = @import("../Core/Tracy.zig");
const EngineContext = @import("../Core/EngineContext.zig");
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Histories = @import("../Undo/Histories.zig");
const TmplWindow = Histories.TmplWindow;
const TmplEditPanel = @import("TmplEditPanel.zig");

const TmplWindows = @This();

mPanels: std.ArrayList(TmplEditPanel) = .empty,
/// Where the previews' cameras go, and the windows
mCameraScene: Scene = .uninit,
mUIScene: Scene = .uninit,
/// Steps asked for and not gone over yet: below 0 to undo, above it to redo
mWanted: i32 = 0,

/// Every open window saves and is taken away, as closing it does
pub fn Deinit(self: *TmplWindows, engine_context: *EngineContext) void {
    for (self.mPanels.items) |*panel| {
        panel.Close(engine_context) catch |err| {
            std.log.err("Failed to save a template window while closing the editor: {s}", .{@errorName(err)});
        };
    }
    self.mPanels.deinit(engine_context.ProgramKeep());
    self.mPanels = .empty;
}

/// Opens the template in a window of its own, or brings its window forward if it is already open. Takes over the caller's
/// reference on the handle
pub fn Open(self: *TmplWindows, engine_context: *EngineContext, tmpl: AssetHandle) !void {
    var handle = tmpl;
    for (self.mPanels.items) |panel| {
        if (!panel.IsTmpl(handle)) continue;
        handle.ReleaseAsset();
        return try panel.BringForward(engine_context);
    }
    try self.mPanels.ensureUnusedCapacity(engine_context.ProgramKeep(), 1);

    var window: ?TmplWindow = null;
    defer if (window) |*left| left.Drop();
    //the first isn't a step: there is no history yet, the last window having cleared it
    if (self.mPanels.items.len == 0) {
        return self.mPanels.appendAssumeCapacity(TmplEditPanel.Open(engine_context, handle, self.mCameraScene, self.mUIScene) catch |err| {
            handle.ReleaseAsset();
            return err;
        });
    }
    const name = StepName(engine_context, "Open Template", handle);
    const objects = Histories.RecordTmplWindow(engine_context, name, &window, Load, .{ engine_context, handle, &window }) catch |err| {
        handle.ReleaseAsset();
        return err;
    };
    self.mPanels.appendAssumeCapacity(TmplEditPanel.Build(engine_context, handle, objects, self.mCameraScene, self.mUIScene) catch |err| {
        handle.ReleaseAsset();
        //its objects are there with no window
        if (engine_context.mHistories) |histories| _ = try Histories.Undo(engine_context, histories.Tmpls(engine_context));
        return err;
    });
}

fn Load(engine_context: *EngineContext, tmpl: AssetHandle, window: *?TmplWindow) !TmplWindow.Objects {
    const objects = try TmplEditPanel.LoadObjects(engine_context, tmpl);
    tmpl.RetainAsset();
    window.* = .{ .mTmpl = tmpl, .mObjects = objects, .mOpens = true };
    return objects;
}

/// Asks for `steps` steps to be gone over: undone below 0, redone above it. Done by Update, as it can take windows away
pub fn Ask(self: *TmplWindows, steps: i32) void {
    self.mWanted += steps;
}

/// Once a frame, before layout: goes over the steps asked for, saves and takes away the windows that were closed, and updates
/// the open ones. `notice` says what was saved (SaveNotice)
pub fn Update(self: *TmplWindows, engine_context: *EngineContext, notice: anytype) !void {
    const zone = Tracy.ZoneInit("TmplWindows::Update", @src());
    defer zone.Deinit();
    while (self.mWanted != 0) {
        const redo = self.mWanted > 0;
        self.mWanted -= if (redo) 1 else -1;
        try self.GoOver(engine_context, redo, notice);
    }
    var i: usize = 0;
    while (i < self.mPanels.items.len) {
        const panel = &self.mPanels.items[i];
        if (panel.IsOpen()) {
            try panel.Update(engine_context);
            i += 1;
        } else if (!try self.Close(engine_context, i, notice)) i += 1;
    }
}

// a window its X was clicked on. False when its template couldn't be saved: it stays open
fn Close(self: *TmplWindows, engine_context: *EngineContext, index: usize, notice: anytype) !bool {
    const panel = &self.mPanels.items[index];
    if (!try Save(engine_context, panel, notice)) return false;
    if (self.mPanels.items.len == 1) {
        panel.DeleteObjects(engine_context) catch |err| std.log.err("Failed to delete a closed template: {s}", .{@errorName(err)});
        Clear(engine_context);
    } else {
        var window: ?TmplWindow = .{ .mTmpl = panel.mTmpl, .mObjects = .{ .mRoot = panel.mRoot, .mEntityScene = panel.mEntityScene }, .mOpens = false };
        window.?.mTmpl.RetainAsset();
        defer if (window) |*left| left.Drop();
        const name = StepName(engine_context, "Close Template", panel.mTmpl);
        Histories.RecordTmplWindow(engine_context, name, &window, TmplEditPanel.DeleteObjects, .{ panel.*, engine_context }) catch |err| {
            std.log.err("Failed to delete a closed template, so its window stays open: {s}", .{@errorName(err)});
            try panel.BringForward(engine_context);
            return false;
        };
    }
    try self.TakeAway(engine_context, index);
    return true;
}

fn TakeAway(self: *TmplWindows, engine_context: *EngineContext, index: usize) !void {
    var panel = self.mPanels.orderedRemove(index);
    try panel.TakeAway(engine_context);
}

fn Save(engine_context: *EngineContext, panel: *TmplEditPanel, notice: anytype) !bool {
    panel.Save(engine_context) catch |err| {
        //nothing is lost: the window opens again with the edits still in it
        std.log.err("Failed to save template, so its window stays open: {s}", .{@errorName(err)});
        try notice.Show(engine_context, "Failed to save {s}", .{panel.Name()});
        try panel.BringForward(engine_context);
        return false;
    };
    try notice.Show(engine_context, "Saved {s}", .{panel.Name()});
    return true;
}

// undoes or redoes a step, with the window it opened or closed
fn GoOver(self: *TmplWindows, engine_context: *EngineContext, redo: bool, notice: anytype) !void {
    const histories = engine_context.mHistories orelse return;
    const target = histories.Tmpls(engine_context);
    const step = (if (redo) target.mBuffer.ToRedo() else target.mBuffer.ToUndo()) orelse return;
    const window = step.mWindow;
    const root = step.mRoot;

    const closes: ?usize = if (window) |w| (if (w.mOpens != redo) self.IndexOf(w.mObjects) else null) else null;
    //while its objects are still there
    if (closes) |index| if (!try Save(engine_context, &self.mPanels.items[index], notice)) return;
    _ = if (redo) try Histories.Redo(engine_context, target) else try Histories.Undo(engine_context, target);
    try target.mWorld.BuildBVH(engine_context);

    if (closes) |index| {
        try self.TakeAway(engine_context, index);
    } else if (window) |w| {
        try self.mPanels.ensureUnusedCapacity(engine_context.ProgramKeep(), 1);
        w.mTmpl.RetainAsset();
        self.mPanels.appendAssumeCapacity(TmplEditPanel.Build(engine_context, w.mTmpl, w.mObjects, self.mCameraScene, self.mUIScene) catch |err| {
            var handle = w.mTmpl;
            handle.ReleaseAsset();
            //its objects would be there with no window: as it was
            std.log.err("Failed to open the window of a template again: {s}", .{@errorName(err)});
            _ = if (redo) try Histories.Undo(engine_context, target) else try Histories.Redo(engine_context, target);
            return try target.mWorld.BuildBVH(engine_context);
        });
    } else if (root) |changed| {
        for (self.mPanels.items) |panel| {
            if (std.meta.eql(panel.Root(), changed)) return try panel.BringForward(engine_context);
        }
    }
}

fn IndexOf(self: *const TmplWindows, objects: TmplWindow.Objects) ?usize {
    for (self.mPanels.items, 0..) |panel, i| {
        if (panel.mRoot.Eq(objects.mRoot)) return i;
    }
    return null;
}

fn Clear(engine_context: *EngineContext) void {
    if (engine_context.mHistories) |histories| histories.ClearTmpls(engine_context);
}

// "Open Template Coin"
fn StepName(engine_context: *EngineContext, verb: []const u8, tmpl: AssetHandle) []const u8 {
    return std.fmt.allocPrint(engine_context.ProgramScratch(), "{s} {s}", .{ verb, std.fs.path.stem(tmpl.GetFileMetaData().mRelPath.items) }) catch verb;
}
