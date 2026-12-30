const ListInd = @import("../ECS/Components.zig").ListInd;
pub const AttribComponent = @import("Shared/AttribComponent.zig");
pub const TimerComponent = @import("Shared/TimerComponent.zig");
pub const ActionComponent = @import("Shared/ActionComponent.zig");
pub const EnumComponent = @import("Shared/EnumComponent.zig");
pub const DataComponent = @import("Shared/DataComponent.zig");
pub const AudioComponent = @import("Shared/AudioComponent.zig");
pub const NameComponent = @import("Shared/NameComponent.zig");
pub const UUIDComponent = @import("Shared/UUIDComponent.zig");
pub const ScriptComponent = @import("Shared/ScriptComponent.zig");
pub const TmplRefComponent = @import("Shared/TmplRefComponent.zig");
const This = @This();

const ScriptTags = @import("Shared/ScriptTags.zig");
pub const OnGameStartScript = ScriptTags.OnGameStartScript;
pub const OnGameTickScript = ScriptTags.GameContextOnGameTickScript;
pub const OnLateGameTickScript = ScriptTags.GameContextOnLateGameTickScript;
pub const OnAlwaysTickScript = ScriptTags.GameContextOnAlwaysTickScript;
pub const UntypedScriptTag = ScriptTags.UntypedScriptTag;
pub const GameEventScript = ScriptTags.GameEventScript;
pub const TimerLinkScript = ScriptTags.TimerLinkScript;
pub const ActionLinkScript = ScriptTags.ActionLinkScript;

pub const ComponentsList = [_]type{
    AttribComponent,
    TimerComponent,
    ActionComponent,
    EnumComponent,
    DataComponent,
    AudioComponent,
    NameComponent,
    UUIDComponent,
    ScriptComponent,
    TmplRefComponent,

    //Scripts
    OnGameStartScript,
    OnGameTickScript,
    OnLateGameTickScript,
    OnAlwaysTickScript,
    UntypedScriptTag,
    GameEventScript,
    TimerLinkScript,
    ActionLinkScript,
};

pub const ComponentsPanelList = [_]type{
    AttribComponent,
    TimerComponent,
    ActionComponent,
    EnumComponent,
    DataComponent,
    AudioComponent,
    NameComponent,
    UUIDComponent,
    TmplRefComponent,
};

/// ScriptComponent is not listed, scripts are saved separately and recreated with AddScript
pub const SerializeList = [_]type{
    UUIDComponent,
    NameComponent,
    AttribComponent,
    TimerComponent,
    ActionComponent,
    EnumComponent,
    DataComponent,
    AudioComponent,
    TmplRefComponent,
};

pub const ScriptsList = [_]type{
    OnGameStartScript,
    OnGameTickScript,
    OnLateGameTickScript,
    OnAlwaysTickScript,
};

pub const EComponents = enum(u16) {
    AttribComponent = ListInd(&ComponentsList, AttribComponent),
    TimerComponent = ListInd(&ComponentsList, TimerComponent),
    ActionComponent = ListInd(&ComponentsList, ActionComponent),
    EnumComponent = ListInd(&ComponentsList, EnumComponent),
    DataComponent = ListInd(&ComponentsList, DataComponent),
    AudioComponent = ListInd(&ComponentsList, AudioComponent),
    NameComponent = ListInd(&ComponentsList, NameComponent),
    UUIDComponent = ListInd(&ComponentsList, UUIDComponent),
    TmplRefComponent = ListInd(&ComponentsList, TmplRefComponent),
    ScriptComponent = ListInd(&ComponentsList, ScriptComponent),
    OnGameStartScript = ListInd(&ComponentsList, OnGameStartScript),
    OnGameTickScript = ListInd(&ComponentsList, OnGameTickScript),
    OnLateGameTickScript = ListInd(&ComponentsList, OnLateGameTickScript),
    OnAlwaysTickScript = ListInd(&ComponentsList, OnAlwaysTickScript),
    UntypedScriptTag = ListInd(&ComponentsList, UntypedScriptTag),
    GameEventScript = ListInd(&ComponentsList, GameEventScript),
    TimerLinkScript = ListInd(&ComponentsList, TimerLinkScript),
    ActionLinkScript = ListInd(&ComponentsList, ActionLinkScript),
};
