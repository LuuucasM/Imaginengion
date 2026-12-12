pub const CodeTimerComponent = @import("CodeTimer/CodeTimerComponent.zig");

/// The components of a world's code timers (Core/CodeTimers.zig), which have an ECS of their own
pub const ComponentsList = [_]type{
    CodeTimerComponent,
};
