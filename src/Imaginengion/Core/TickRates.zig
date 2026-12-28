//! How often a game ticks, and how finely its physics steps (.claude/notes/timeline-plan.md). Part of the game's result,
//! unlike the frame rate: the same game at another rate plays out differently, so it is the project's to set and never the
//! player's, and a world keeps the rates its game started with (WorldClocks.Start).
//!
//! Kept per project, in ProjectSettings/Ticks.json (see Project.zig)
const std = @import("std");
const EngineContext = @import("EngineContext.zig");

const TickRates = @This();

pub const MIN_TICKS_PER_SECOND: u32 = 10;
pub const MAX_TICKS_PER_SECOND: u32 = 240;
pub const MIN_SUB_STEPS: u32 = 1;
pub const MAX_SUB_STEPS: u32 = 16;

pub const Rates = struct {
    /// How many ticks a second of real time has, and how many game steps a second of game time
    mTicksPerSecond: u32 = 60,
    /// How many substeps one physics step is split into, each doing the whole of the physics' work: more is more precise
    /// and costs more (PhysicsStepSystem)
    mSubSteps: u32 = 2,

    /// How long one step of the game is, in seconds of game time. The physics' step too
    pub fn StepSeconds(self: Rates) f32 {
        return 1.0 / @as(f32, @floatFromInt(self.mTicksPerSecond));
    }

    /// How long one of the physics' substeps is, in seconds of game time
    pub fn SubStepSeconds(self: Rates) f32 {
        return self.StepSeconds() / @as(f32, @floatFromInt(self.mSubSteps));
    }
};

mRates: Rates = .{},
/// Goes up whenever a setting changes, so what shows the settings can tell it has to show them again
mVersion: u32 = 0,

/// Sets how often the game ticks, kept between MIN_TICKS_PER_SECOND and MAX_TICKS_PER_SECOND. A game already playing
/// keeps the rate it started with
pub fn SetTicksPerSecond(self: *TickRates, ticks_per_second: u32) void {
    self.Set(.{ .mTicksPerSecond = ticks_per_second, .mSubSteps = self.mRates.mSubSteps });
}

/// Sets the physics' substeps, kept between MIN_SUB_STEPS and MAX_SUB_STEPS. A game already playing keeps the ones it
/// started with
pub fn SetSubSteps(self: *TickRates, sub_steps: u32) void {
    self.Set(.{ .mTicksPerSecond = self.mRates.mTicksPerSecond, .mSubSteps = sub_steps });
}

fn Set(self: *TickRates, rates: Rates) void {
    const kept = Rates{
        .mTicksPerSecond = std.math.clamp(rates.mTicksPerSecond, MIN_TICKS_PER_SECOND, MAX_TICKS_PER_SECOND),
        .mSubSteps = std.math.clamp(rates.mSubSteps, MIN_SUB_STEPS, MAX_SUB_STEPS),
    };
    if (std.meta.eql(kept, self.mRates)) return;
    self.mRates = kept;
    self.mVersion +%= 1;
}

//=========================================== PROJECT SETTINGS ===========================================

pub const ProjectSettingsName = "Ticks";

const SettingsFile = struct {
    TicksPerSecond: u32 = (Rates{}).mTicksPerSecond,
    PhysicsSubsteps: u32 = (Rates{}).mSubSteps,
};

pub fn SaveProjectSettings(self: *TickRates, _: *EngineContext, write_stream: *std.json.Stringify) !void {
    try write_stream.write(SettingsFile{ .TicksPerSecond = self.mRates.mTicksPerSecond, .PhysicsSubsteps = self.mRates.mSubSteps });
}

/// The settings in the file. What the file doesn't have is a new project's
pub fn LoadProjectSettings(self: *TickRates, engine_context: *EngineContext, scanner: *std.json.Scanner) !void {
    try self.ResetProjectSettings(engine_context);
    const settings = try std.json.innerParse(SettingsFile, engine_context.Scratch(), scanner, .{
        .allocate = .alloc_always,
        .max_value_len = std.json.default_max_value_len,
        .ignore_unknown_fields = true,
    });
    self.Set(.{ .mTicksPerSecond = settings.TicksPerSecond, .mSubSteps = settings.PhysicsSubsteps });
}

/// Back to a new project's: 60 ticks a second, 2 physics substeps
pub fn ResetProjectSettings(self: *TickRates, _: *EngineContext) !void {
    const version = self.mVersion;
    self.* = .{};
    self.mVersion = version +% 1;
}
//========================================= END PROJECT SETTINGS =========================================
