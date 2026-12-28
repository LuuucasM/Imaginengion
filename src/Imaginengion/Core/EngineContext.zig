const std = @import("std");
const Window = @import("../Windows/Window.zig");
const AssetManager = @import("../ECSManagers/AManager.zig");
const Project = @import("Project.zig");
const AudioManager = @import("../AudioManager/AudioManager.zig");
const CollisionLayers = @import("../Physics/CollisionLayers.zig").CollisionLayers;
const LightComponent = @import("../ECSComponents/Entity/LightComponent.zig");
const TargetPlatforms = @import("TargetPlatforms.zig");
const ScreenFit = @import("../Renderer/ScreenFit.zig");
const TickRates = @import("TickRates.zig");
const PlayKeyboard = @import("../Inputs/PlayKeyboard.zig");
const MemoryLimits = @import("MemoryLimits.zig");
const InputManager = @import("../Inputs/Input.zig");
const Renderer = @import("../Renderer/Renderer.zig");
const Program = @import("../Programs/Program.zig");
const Application = @import("../Core/Application.zig");
const Tracy = @import("Tracy.zig");
const Profiler = @import("Profiler.zig");
const WorldManager = @import("../Core/WorldManager.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const EngineContext = @This();
const EngineStats = @import("EngineStats.zig");
const Serializer = @import("../Serializer/Serializer.zig");
const Systems = @import("../ECS/Systems.zig");
const Transactions = @import("../ECS/Transactions.zig");
const Scheduler = @import("Scheduler.zig");

const WindowEventData = @import("../Events/WindowEventData.zig");
const WindowEventManager = @import("../Events/EventManager.zig").EventManager(WindowEventData);
pub const WindowEventCallback = WindowEventManager.EventCallback;

const EditorEventData = @import("../Events/EditorEventData.zig");
const EditorEventManager = @import("../Events/EventManager.zig").EventManager(EditorEventData);
pub const EditorEventCallback = EditorEventManager.EventCallback;
const Histories = @import("../Undo/Histories.zig");

const UIManager = @import("../UI/UIManager.zig");
pub const UIEventCallback = UIManager.EventManagerT.EventCallback;
const PointerEventData = @import("../Events/PointerEventData.zig");
const PointerEventManager = @import("../Events/EventManager.zig").EventManager(PointerEventData);
pub const PointerEventCallback = PointerEventManager.EventCallback;
const PointerSystem = @import("../Pointer/PointerSystem.zig");

pub const WorldEventCallback = WorldManager.EventManagerT.EventCallback;

const Allocators = @import("Allocators.zig");
const GPUCounts = @import("GPUCounts.zig");
const MakeIoVTable = @import("Ios.zig").MakeIoVTable;
const JobGroup = @import("JobGroup.zig");
const JobQueue = @import("JobQueue.zig");
const FileDialogs = @import("../PlatformUtils/FileDialogs.zig");
const PlatformUtils = @import("../PlatformUtils/PlatformUtils.zig");

const InternalData = struct {
    /// Where Keep's memory comes from, picked by build mode (Allocators.KeepHeap)
    KeepHeap: Allocators.KeepHeap = .{},
    /// The main thread's scratch arena, emptied at the end of every pass of the loop
    ScratchArena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    /// The job pool's threads' own scratch arenas (Allocators.ScratchArenaOf), emptied with ScratchArena
    ThreadScratchArenas: Allocators.ThreadScratchArenas = .{},
    /// The engine's node of the memory tree (Allocators.MemoryNode): what is taken through Keep and Scratch is counted on
    /// it, and every world, manager and ECS of the engine has its node under it
    Memory: Allocators.MemoryNode = .{ .mName = "Engine" },
    /// The program's node of the memory tree (Program.mMemory), set by Application: what the editor's panels or a game's
    /// stats window keep for themselves is taken through it (ProgramKeep). Null without an Application, in a test
    ProgramMemory: ?*Allocators.MemoryNode = null,


    /// The engine's thread pool, under both its Ios (Io, AriaIo): the file calls they pass on run on the thread that
    /// makes them, and its workers (one fewer than the machine has cores) run their groups' tasks (mJobPool)
    ThreadPool: std.Io.Threaded = undefined,
    /// The jobs waiting for one of those threads: everything queued through the Ios goes in, however many there are
    /// (Core/JobQueue.zig)
    JobQueue: JobQueue = .{},
};

/// The engine's Ios, each the same file, time and other calls passed on to its thread pool, with groups of their own:
///   - Job (Io): a job (io.async) or a group's tasks go on the engine's job queue, run by its threads and whichever thread waits
///     for them. Any number can be queued, whatever the number of threads. For work
///     whose parts can't get in each other's way, like building the BVH
///   - Aria (AriaIo): a group's tasks are run as a batch of transactions, Aria's way (Transactions.RunTasks). For work
///     the engine can't see into, like script hooks
///   - Evented: not yet
pub const IoType = enum {
    Job,
    Evented,
    Aria,
};

/// The engine's allocators, each named for what its memory is for (see Allocators.zig):
///   - Keep (Keep()): memory that lasts until it is freed, like an ECS's storage or a loaded asset
///   - Scratch (Scratch()): memory for the current pass of the loop only, all of it emptied at the end of the pass, so
///     nothing taken from it is freed by hand. Each thread has its own
pub const AllocType = enum {
    Keep,
    Scratch,
};

pub const WorldType = enum {
    Game,
    Editor,
    Simulate,
};

mDT: f32 = 1.0 / 60.0,

/// The systems layer: runs the engine's passes, holding structural changes in every ECS it knows while they run (see
/// ECS/Systems.zig). Each world registers its own four in its Init, the UI and audio theirs. Registered ECSs point into
/// it, so it stays here
mSystems: Systems = .empty,

/// The transactions layer: runs code so its changes to the ECSs can be kept or dropped as one, and batches of hooks the
/// way Aria does (see ECS/Transactions.zig). Registered ECSs point into it too, so it stays here
mTransactions: Transactions = .empty,

/// Decides at the start of each pass of the loop which of its timed work runs this pass (physics steps, rendering,
/// audio, stats), and the loop's parts ask it (see Core/Scheduler.zig)
mScheduler: Scheduler = .{},

/// The engine's one set of threads, and how many there are besides the main one. Empty until Init, which runs everything on
/// the calling thread
mJobPool: JobGroup.Pool = .{},

mAppWindow: Window = .{},
/// The system's open, save and folder dialogs, which scripts can call (see PlatformUtils/FileDialogs.zig)
mFileDialogs: FileDialogs = .{},

/// The open project, if any: its folder and the settings kept per project
mProject: Project = .{},
mAssetManager: AssetManager = .empty,
mAudioManager: AudioManager = .{},
/// The names of the collision layers, kept per project
mCollisionLayers: CollisionLayers = .{},
/// The names of the light channels, kept per project
mLightChannels: LightComponent.ChannelNames = .{},
/// The platforms the game is made for and their memory budgets, kept per project
mTargetPlatforms: TargetPlatforms = .{},
/// The screen shape the game is made for and what fills a window of another shape, kept per project
mScreenFit: ScreenFit = .{},
/// How often the game ticks and how finely its physics steps, kept per project
mTickRates: TickRates = .{},
/// The combo that takes the keyboard back from a game played in the editor, kept per project
mPlayKeyboard: PlayKeyboard = .{},
mInputManager: InputManager = .empty,
mRenderer: Renderer = .{},
/// What every GPU texture, buffer and sampler the engine makes takes, counted per owner by the backend that made it
/// (GPUCounts)
mGPUCounts: GPUCounts = .{},

mSystemEventManager: WindowEventManager = .empty,
/// What the pointer does to entities, sent by mPointerSystem (see Events/PointerEventData.zig)
mPointerEventManager: PointerEventManager = .empty,
/// What the mouse is over and holding down, as tags and events on entities. Any entity, not just UI
mPointerSystem: PointerSystem = .empty,
/// UI land: the UI-only side of entities that have UI, and what the UI does (see UI/UIManager.zig)
mUIManager: UIManager = .empty,

mGameWorld: WorldManager = .{},
mEditorWorld: WorldManager = .{},
mSimulateWorld: WorldManager = .{},

/// Where loaded ECS object assets live (EntityAsset, SceneAsset, PlayerAsset, GCAsset), so a file is parsed once and copied from after that.
/// Nothing renders, simulates or scripts it, and it is deliberately left out of SetSyncCallbacks: nothing
/// should react to what happens in here. Not a WorldType for the same reason.
mAssetWorld: WorldManager = .{},
/// The scene every EntityAsset's entity tree is created in, since an entity has to belong to a scene
mAssetEntityScene: Scene = .uninit,

/// Where templates are opened for editing (see TmplEditPanel). Like mAssetWorld nothing runs on it, so a template's
/// scripts don't run while it is being edited, and it is its own world so an open template never shares a UUID map
/// with the loaded copy of the same file in mAssetWorld. Each open template gets a scene of its own in here.
mTmplEditWorld: WorldManager = .{},

/// What the editor's panels ask the editor to do (Events/EditorEventData.zig)
mEditorEventManager: EditorEventManager = .empty,
/// The editor's undo histories, which its actions are recorded into (Undo/Histories.zig). Null outside the editor, where
/// nothing is recorded
mHistories: ?*Histories = null,

mSerializer: Serializer = .empty,

mEngineStats: EngineStats = .{},

mIsRunning: bool = true,

mEnviron: std.process.Environ = undefined,

_Internal: InternalData = .{},

pub fn Init(self: *EngineContext, environ: std.process.Environ) !void {
    const zone = Tracy.ZoneInit("EngineContext::Init", @src());
    defer zone.Deinit();
    self.mEnviron = environ;
    //one worker fewer than the machine has cores, the main thread being the last. One set of threads for everything, which
    //the Ios' job queue has for as long as the engine runs (JobQueue.TakeJobs)
    const cores = std.Thread.getCpuCount() catch 1;
    const workers = cores -| 1;
    self._Internal.ThreadPool = std.Io.Threaded.init(self._Internal.KeepHeap.allocator(), .{
        .async_limit = .nothing,
        .concurrent_limit = .limited(workers),
    });
    self._Internal.ThreadScratchArenas.mMainThread = std.Thread.getCurrentId();
    self.mJobPool = .{ .mIo = self._Internal.ThreadPool.io(), .mWorkers = workers };

    self.mEngineStats.AppTimer = .now(self._Internal.ThreadPool.io(), .awake);
    //the exe's dialogs: a script DLL's copy of the engine can't link nativefiledialog, so it calls these
    self.mFileDialogs = PlatformUtils.FILE_DIALOGS;

    self.mAppWindow.Init(self);

    //before anything is loaded: an entity with UI gets its element as it is read
    try self.mUIManager.Init(self);
    try self.mAssetManager.Init(self);
    try self.mRenderer.Init(self);
    try self.mAssetManager.Setup(self);
    try self.mAudioManager.Init(self);

    try self.mGameWorld.Init(self);
    try self.mEditorWorld.Init(self);
    try self.mSimulateWorld.Init(self);
    //only ever has the game played in the editor in it
    self.mSimulateWorld.mPlayed = true;

    try self.mAssetWorld.Init(self);
    self.mAssetEntityScene = try self.mAssetWorld.NewScene(self, .GameLayer, .{ .bAddSceneUUID = false, .bAddSceneName = false });

    try self.mTmplEditWorld.Init(self);
}

/// Points every event manager in the engine at Program.OnEvent, the single synchronous entry
/// point. Called once from Application.Init, after both the context and the program are
/// initialized. The program is a member of Application, so it outlives every manager that points
/// at it and nothing ever needs to unregister.
pub fn SetSyncCallbacks(self: *EngineContext, program: *Program) void {
    self.mSystemEventManager.SetSyncCallback(program, Program.OnEvent);
    self.mEditorEventManager.SetSyncCallback(program, Program.OnEvent);
    self.mPointerEventManager.SetSyncCallback(program, Program.OnEvent);
    self.mUIManager.SetSyncCallback(program, Program.OnEvent);

    self.mAssetManager.SetSyncCallback(program, Program.OnEvent);
    self.mAudioManager.SetSyncCallback(program, Program.OnEvent);

    self.mGameWorld.SetSyncCallback(program, Program.OnEvent);
    self.mEditorWorld.SetSyncCallback(program, Program.OnEvent);
    self.mSimulateWorld.SetSyncCallback(program, Program.OnEvent);
}

pub fn DeInit(self: *EngineContext) void {
    const zone = Tracy.ZoneInit("EngineContext::Deinit", @src());
    defer zone.Deinit();

    self.mGameWorld.Deinit(self);
    self.mEditorWorld.Deinit(self);
    self.mSimulateWorld.Deinit(self);
    self.mTmplEditWorld.Deinit(self);

    //the objects in here hold asset handles, so they are destroyed while the asset manager is still alive.
    //the world itself is freed after the asset manager, whose object assets look at it on their way out
    self.mAssetWorld.clearAndFree(self, .All);
    //holds handles to the files objects were saved to / loaded from
    self.mSerializer.Deinit(self.Keep());

    self.mEditorEventManager.Deinit(self.Keep());
    self.mSystemEventManager.Deinit(self.Keep());
    self.mPointerEventManager.Deinit(self.Keep());
    self.mUIManager.Deinit(self);
    self.mPointerSystem.Deinit(self.Keep());

    self.mAudioManager.Deinit(self);
    self.mAssetManager.Deinit(self);
    self.mProject.Deinit(self);
    self.mAssetWorld.Deinit(self);

    self.mRenderer.Deinit(self);
    //after everything that holds GPU resources has let go of them
    self.mGPUCounts.Deinit(self.Keep());

    self.mAppWindow.Deinit();

    //empty already once every ECS has unregistered in its Deinit, this is for any left registered
    self.mSystems.Deinit(self.Keep());
    self.mTransactions.Deinit(self.Keep());
    self._Internal.JobQueue.Deinit(self);
    self.mJobPool = .{};
    self._Internal.ThreadPool.deinit();
    self._Internal.ThreadScratchArenas.Deinit();

    //anything still live in the Keep pool here is a real leak and is left for Tracy to show as one
    _ = self._Internal.KeepHeap.deinit();
    Tracy.MemDiscard(.Scratch);
    self._Internal.ScratchArena.deinit();
}

/// Memory that lasts until it is freed (AllocType.Keep), for what every world shares: UI land, assets, audio, the
/// renderer, the editor's own state. What belongs to one world is taken from that world's (WorldManager.Keep)
/// The program's own Keep: what the editor's panels, its menu bar and the like hold for themselves, or a game's stats
/// window, counted on the Program node of the memory tree. The engine's node without an Application (a test)
pub fn ProgramKeep(self: *EngineContext) std.mem.Allocator {
    return (self._Internal.ProgramMemory orelse &self._Internal.Memory).Keep();
}

/// The program's own Scratch, see ProgramKeep
pub fn ProgramScratch(self: *EngineContext) std.mem.Allocator {
    return (self._Internal.ProgramMemory orelse &self._Internal.Memory).Scratch();
}

pub fn Keep(self: *EngineContext) std.mem.Allocator {
    return self._Internal.Memory.Keep();
}

/// Memory for this pass of the loop only, emptied at its end (AllocType.Scratch). Never freed by hand. Work on one world
/// takes from that world's (WorldManager.Scratch)
pub fn Scratch(self: *EngineContext) std.mem.Allocator {
    return self._Internal.Memory.Scratch();
}

/// Ends the pass of the loop for Scratch: every scratch arena is emptied, and what each node of the memory tree took of
/// it becomes its last pass's count (Allocators.Counts.EndPass). While no task is running
pub fn EndScratchPass(self: *EngineContext) void {
    //the arena empties all at once, so Tracy is told the whole Scratch pool is gone rather than each allocation
    Tracy.MemDiscard(.Scratch);
    _ = self._Internal.ScratchArena.reset(.retain_capacity);
    self._Internal.ThreadScratchArenas.Reset();
    //from the top of the tree, so a node outside the engine's (the program's) has its pass ended too
    const root = self._Internal.Memory.Root();
    root.EndPass();
    //a game's hard limit: Scratch is emptied every pass, so it is measured once, as what the whole pass took
    if (MemoryLimits.CPU_LIMIT != 0) {
        MemoryLimits.gLastPassScratch = root.Totals().Scratch;
        MemoryLimits.CheckCPU(MemoryLimits.gHeldBytes.load(.monotonic), 0);
    }
}

/// Every world, each with allocators of its own
pub fn Worlds(self: *EngineContext) [5]*WorldManager {
    return .{ &self.mGameWorld, &self.mSimulateWorld, &self.mEditorWorld, &self.mAssetWorld, &self.mTmplEditWorld };
}

pub fn World(self: *EngineContext, world_type: WorldType) *WorldManager {
    return switch (world_type) {
        .Game => &self.mGameWorld,
        .Editor => &self.mEditorWorld,
        .Simulate => &self.mSimulateWorld,
    };
}

/// Which of the WorldTypes `world` is, null for a world that isn't one (the asset and template editing worlds)
pub fn TypeOfWorld(self: *EngineContext, world: *const WorldManager) ?WorldType {
    for (std.enums.values(WorldType)) |world_type| {
        if (self.World(world_type) == world) return world_type;
    }
    return null;
}

/// What each world is called where it is shown (the Profiler and Stats panels), in Worlds' order
pub const WORLD_NAMES = [_][]const u8{ "Game", "Playing", "Editor", "Loaded objects", "Template editing" };

/// `world` to the profiler (Profiler.World): its place in Worlds, from 1. Profiler.NO_WORLD for one that isn't the engine's
pub fn WorldTag(self: *EngineContext, world: *const WorldManager) Profiler.World {
    for (self.Worlds(), 1..) |candidate, tag| {
        if (candidate == world) return @intCast(tag);
    }
    return Profiler.NO_WORLD;
}

/// The name of the world the profiler knows as `tag` (WorldTag)
pub fn WorldName(tag: Profiler.World) []const u8 {
    if (tag == Profiler.NO_WORLD or tag > WORLD_NAMES.len) return "";
    return WORLD_NAMES[tag - 1];
}

/// The engine's Io for jobs (IoType.Job): its groups run on the thread pool, the waiting thread helping
pub fn Io(self: *EngineContext) std.Io {
    return .{
        .userdata = self,
        .vtable = &MakeIoVTable(.Job).vtable,
    };
}

/// The engine's Io for transactions (IoType.Aria): the same as Io, except that a group's tasks run as a batch of
/// transactions, Aria's way, so tasks the engine can't see into can run side by side safely. A task that fails says so
/// with Transactions.MarkFailed
pub fn AriaIo(self: *EngineContext) std.Io {
    return .{
        .userdata = self,
        .vtable = &MakeIoVTable(.Aria).vtable,
    };
}
