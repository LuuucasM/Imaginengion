const std = @import("std");
const BVHRefitSystem = @import("../Core/BVHRefitSystem.zig");

const Window = @import("../Windows/Window.zig");
const ScriptsProcessor = @import("../Scripts/ScriptsProcessor.zig");
const Renderer = @import("../Renderer/Renderer.zig");
const PushConstants = @import("../Renderer/RenderPipeline.zig").SDFPushConstants;
const RenderStats = @import("../Core/EngineStats.zig").RenderStats;
const EngineContext = @import("../Core/EngineContext.zig");
const Entity = @import("../ECSObjects/Entity.zig");
const Player = @import("../ECSObjects/Player.zig");
const GroupQuery = @import("../ECS/ECSManager.zig").GroupQuery;
const AssetHandle = @import("../ECSObjects/AssetHandle.zig");
const GameContext = @import("../ECSObjects/GameContext.zig");

const PhysicsManager = @import("../Physics/PhysicsManager.zig");
const TransformSystem = @import("../Physics/TransformSystem.zig");
const SpriteAnimSystem = @import("../Animation/SpriteAnimSystem.zig");
const TimerSystem = @import("../Core/TimerSystem.zig");
const ActionInput = @import("../Inputs/ActionInput.zig");
const EditorShortcuts = @import("EditorShortcuts.zig");
const ControlInput = @import("../Inputs/ControlInput.zig");
const RayCast = @import("../Physics/RayCast.zig");

const Assets = @import("../ECSComponents/AComponents.zig");
const AudioAsset = Assets.AudioAsset;

const MathTypes = @import("../Math/MathTypes.zig");
const Vec3 = MathTypes.Vec3;
const Quat = MathTypes.Quat;
const Vec4 = MathTypes.Vec4;
const Vec2 = MathTypes.Vec2;

const EntityComponents = @import("../ECSComponents/EComponents.zig");
const TransformComponent = EntityComponents.TransformComponent;
const EntityUUIDComponent = EntityComponents.UUIDComponent;
const OnUpdateScript = EntityComponents.OnUpdateScript;
const DisplayComponent = EntityComponents.DisplayComponent;
const SurfaceComponent = EntityComponents.SurfaceComponent;
const EntitySceneComponent = EntityComponents.EntitySceneComponent;
const Viewports = @import("../Renderer/Viewports.zig");
const TransformGizmo = @import("../EditorPanels/TransformGizmo.zig");
const CameraRay = @import("../Math/CameraRay.zig");
const ShapeGeometry = @import("../Renderer/ShapeGeometry.zig");
const ScreenFit = @import("../Renderer/ScreenFit.zig");
const Widgets = @import("../UI/Widgets.zig");
const WidgetActions = @import("../UI/WidgetActions.zig");
const OverlayCanvas = @import("../Math/OverlayCanvas.zig");
const Layout = @import("../UI/Layout.zig");
const LayoutComponent = EntityComponents.LayoutComponent;
const ViewComponent = EntityComponents.ViewComponent;
const Aabb = @import("../Math/Aabb.zig");

const WindowEventData = @import("../Events/WindowEventData.zig");
const WindowEvent = WindowEventData.EventT;

const WorldEventData = @import("../Events/WorldEventData.zig");
const WorldEvent = WorldEventData.EventT;
const UIEvent = @import("../Events/UIEventData.zig").EventT;
const PointerEvent = @import("../Events/PointerEventData.zig").EventT;
const PhysicsEventData = @import("../Events/PhysicsEventData.zig");
const PhysicsEvent = PhysicsEventData.EventT;

const EditorEvent = @import("../Events/EditorEventData.zig").EventT;

const EEventData = @import("../Events/EManagerData.zig");
const GCEventData = @import("../Events/GCManagerData.zig");
const PEventData = @import("../Events/PManagerData.zig");
const SEventData = @import("../Events/SManagerData.zig");
const ECSEventData = @import("../Events/ECSEventData.zig");

const AManager = @import("../ECSManagers/AManager.zig");
const AssetsUsed = @import("../ECSManagers/AssetsUsed.zig");
const EManager = @import("../ECSManagers/EManager.zig");
const GCManager = @import("../ECSManagers/GCManager.zig");
const PManager = @import("../ECSManagers/PManager.zig");
const SManager = @import("../ECSManagers/SManager.zig");

const AManagerEvent = AManager.EventManagerT.EventType;
const AudioManagerEvent = @import("../AudioManager/AudioManager.zig").EventManagerT.EventType;
const EManagerEvent = EManager.EventManagerT.EventType;
const GCManagerEvent = GCManager.EventManagerT.EventType;
const PManagerEvent = PManager.EventManagerT.EventType;
const SManagerEvent = SManager.EventManagerT.EventType;

/// Shared by every ECS manager: Entity/Player/Scene/GameContext/AssetHandle ids are all u32, so
/// ECSEventData.EventT(u32) is a single memoized type covering all five.
const ECSEvent = EManager.ECSManagerT.ECSEventManager.EventType;

const SceneComponents = @import("../ECSComponents/SComponents.zig");
const SceneComponent = SceneComponents.SceneComponent;
const OverlayLayerTag = SceneComponents.OverlayLayerTag;
const OnSceneStartScript = SceneComponents.OnSceneStartScript;
const PlayerOnUpdateScript = @import("../ECSComponents/PComponents.zig").OnUpdateScript;
const OnGameStartScript = @import("../ECSComponents/GCComponents.zig").OnGameStartScript;
const GameContextOnUpdateScript = @import("../ECSComponents/GCComponents.zig").OnUpdateScript;
const SceneOnUpdateScript = @import("../ECSComponents/SComponents.zig").OnUpdateScript;
const OnLateUpdateScript = EntityComponents.OnLateUpdateScript;
const PlayerOnLateUpdateScript = @import("../ECSComponents/PComponents.zig").OnLateUpdateScript;
const GameContextOnLateUpdateScript = @import("../ECSComponents/GCComponents.zig").OnLateUpdateScript;
const SceneOnLateUpdateScript = @import("../ECSComponents/SComponents.zig").OnLateUpdateScript;

const PlayerComponents = @import("../ECSComponents/PComponents.zig");
const PossessComponent = PlayerComponents.PossessComponent;
const ScreenComponent = PlayerComponents.ScreenComponent;
const PlayerNameComponent = PlayerComponents.NameComponent;
const OverlayComponent = PlayerComponents.OverlayComponent;

const EditorShell = @import("EditorShell.zig");
const EditorMenuBar = @import("EditorMenuBar.zig");
const Histories = @import("../Undo/Histories.zig");
const GameExport = @import("GameExport.zig");
const AssetHandlesPanel = @import("../EditorPanels/AssetHandlesPanel.zig");
const GameMemory = @import("../Core/GameMemory.zig");
const AudioBusesPanel = @import("../EditorPanels/AudioBusesPanel.zig");
const CollisionLayersPanel = @import("../EditorPanels/LayerNamesPanel.zig").CollisionLayersPanel;
const LightChannelsPanel = @import("../EditorPanels/LayerNamesPanel.zig").LightChannelsPanel;
const ProjectSettingsPanel = @import("../EditorPanels/ProjectSettingsPanel.zig");
const ComponentsPanel = @import("../EditorPanels/ComponentsPanel.zig");
const ContentBrowserPanel = @import("../EditorPanels/ContentBrowserPanel.zig");
const TmplEditPanel = @import("../EditorPanels/TmplEditPanel.zig");
const ScriptsPanel = @import("../EditorPanels/ScriptsPanel.zig");
const ProfilerPanel = @import("../EditorPanels/ProfilerPanel.zig");
const Profiler = @import("../Core/Profiler.zig");
const SaveNotice = @import("../EditorPanels/SaveNotice.zig");
const AddMenu = @import("../EditorPanels/AddMenu.zig");
const HierarchyParts = @import("../EditorPanels/HierarchyPanel.zig");
const PickingDebugPanel = @import("../EditorPanels/PickingDebugPanel.zig");
const UIElementPanel = @import("../EditorPanels/UIElementPanel.zig");
const UVEditorPanel = @import("../EditorPanels/UVEditorPanel.zig");
const UIManager = @import("../UI/UIManager.zig");
const UIECSEvent = UIManager.ECSManagerT.ECSEventManager.EventType;
const HierarchyPanel = @import("../EditorPanels/HierarchyPanel.zig").HierarchyPanel;

const WorldManager = @import("../Core/WorldManager.zig");
const WorldBVH = @import("../Core/WorldBVH.zig");
const LayoutSystem = @import("../UI/LayoutSystem.zig");
const PointerSystem = @import("../Pointer/PointerSystem.zig");
const ScreenRect = @import("../Math/ScreenRect.zig");
const Scene = @import("../ECSObjects/Scene.zig");
const Serializer = @import("../Serializer/Serializer.zig");
const EventResult = @import("../Events/EventManager.zig").EventResult;

const EditorProgram = @This();
const Tracy = @import("../Core/Tracy.zig");


pub const SelectedObject = union(enum) {
    entity: Entity,
    scene_layer: Scene,
    player: Player,
    gamecontext: GameContext,

    /// Whether both are the same object of the same world
    pub fn Eq(self: SelectedObject, other: SelectedObject) bool {
        if (std.meta.activeTag(self) != std.meta.activeTag(other)) return false;
        return switch (self) {
            inline else => |object, tag| object.Eq(@field(other, @tagName(tag))),
        };
    }

    pub fn IsActive(self: SelectedObject) bool {
        return switch (self) {
            inline else => |object| object.IsActive(),
        };
    }

    /// Its name, up to the first 0 if it was saved with one
    pub fn Name(self: SelectedObject) []const u8 {
        const name = switch (self) {
            inline else => |object| object.GetName(),
        };
        return name[0 .. std.mem.indexOfScalar(u8, name, 0) orelse name.len];
    }

    pub fn Kind(self: SelectedObject) Serializer.ObjectKind {
        return switch (self) {
            .entity => .Entity,
            .scene_layer => .Scene,
            .player => .Player,
            .gamecontext => .GameContext,
        };
    }
};

pub const ViewportType = enum {
    ViewportPanel,
    PlayPanel,
};

/// A handle dragged, and the entity it moves, scales or turns
const HandleDrag = struct {
    Entity: Entity,
    Kind: union(enum) {
        /// a move arrow: the drag along its axis, and the entity's own translation when grabbed
        Move: struct {
            Drag: TransformGizmo.Drag,
            StartLocal: Vec3(f32),
            /// for an entity layout pins, its offset from there when grabbed, which the drag changes instead of its x
            /// and y (LayoutSystem.MovePinned)
            StartOffset: ?Vec2(f32),
            /// for an overlay entity, the canvas it was on when grabbed, which turns the drag's world moves into its units
            Canvas: ?OverlayCanvas.CanvasTransform,
        },
        /// a scale handle: the drag, the entity's own scale when grabbed, and how far it's scaled now, which stretches
        /// the handles
        Scale: struct {
            Drag: TransformGizmo.ScaleDrag,
            StartScale: Vec3(f32),
            Factor: f32 = 1,
        },
        /// a ring: the drag, and the entity's own rotation when grabbed
        Rotate: struct {
            Drag: TransformGizmo.RotateDrag,
            StartRotation: Quat(f32),
        },
    },

    /// The part grabbed, drawn lightened
    fn Part(self: HandleDrag) TransformGizmo.Part {
        return switch (self.Kind) {
            .Move => |move| .Of(move.Drag.Axis),
            .Scale => |scale| scale.Drag.Part,
            .Rotate => |rotate| .Of(rotate.Drag.Axis),
        };
    }
};

pub const EditorState = enum(u2) {
    Play = 0,
    Stop = 1,
};

//editor panels
/// The Asset Handles window, in the editor UI
mAssetHandlesPanel: AssetHandlesPanel = .{},
/// The Audio Buses window, in the editor UI
mAudioBusesPanel: AudioBusesPanel = .{},
/// The Collision Layer Names window, in the editor UI, opened from the Project menu
mCollisionLayersPanel: CollisionLayersPanel = .{},
mLightChannelsPanel: LightChannelsPanel = .{},
/// The Project Settings window, in the editor UI, opened from the Project menu: the game's name, window icon and entries
mProjectSettingsPanel: ProjectSettingsPanel = .{},
/// The Components tab, in the editor UI
mComponentsPanel: ComponentsPanel = .{},
/// The Content Browser pane, in the editor UI
mContentBrowserPanel: ContentBrowserPanel = .{},
/// One per template open for editing, see OpenTmpl
mTmplEditPanels: std.ArrayList(TmplEditPanel) = .empty,
/// The Scripts tab, in the editor UI
mScriptsPanel: ScriptsPanel = .{},
/// The Profiler window, in the editor UI: how long each zone takes, as a tree of where it was called from
mProfilerPanel: ProfilerPanel = .{},
/// The box in the editor UI's bottom right corner saying what was just saved, or how a game export went
mSaveNotice: SaveNotice = .{},
/// What can be made for the selected object, opened where the mouse is (Shift+A)
mAddMenu: AddMenu = .{},
/// The scene last worked in: the selected scene, or the selected entity's. Where the Add menu's New Entity goes with
/// nothing selected
mWorkingScene: ?Scene = null,
/// Project > Export Game's build while it runs
mGameExport: GameExport = .{},
/// The Picking Debug window, in the editor UI
mPickingDebugPanel: PickingDebugPanel = .{},
/// The UI Element window, in the editor UI
mUIElementPanel: UIElementPanel = .{},
/// The Edit UVs window, in the editor UI, opened from a textured SurfaceComponent
mUVEditorPanel: UVEditorPanel = .{},
/// Hands the pointer's and the UI's events to entities' event scripts
mEventScripts: ScriptsProcessor.EventScripts = .{},
/// Whether the play preview is shown under the viewport (the menu bar's Play Preview)
mShowPlayPreview: bool = true,

/// The hierarchy tabs, in the editor UI
mScenePanel: HierarchyPanel(Scene) = .{},
mEntityPanel: HierarchyPanel(Entity) = .{},
mPlayerPanel: HierarchyPanel(Player) = .{},
mGameContextPanel: HierarchyPanel(GameContext) = .{},

mSelectedObj: ?SelectedObject = null,

/// Which handles are over the selected entity (TransformGizmo): W picks move, E rotate, R scale, Q none at all, which
/// is what the editor starts with
mHandleMode: ?TransformGizmo.Mode = null,
/// The handle being dragged (TransformGizmo), from a left press on it to the release
mHandleDrag: ?HandleDrag = null,
/// The handle under the mouse, drawn lightened
mHoveredPart: ?TransformGizmo.Part = null,
/// The last left press landed on a handle, so its click doesn't also select what is behind it
mPressOnHandle: bool = false,

mEditorState: EditorState = .Stop,
/// Play was pressed and starts once everything the game uses is loaded (StartPlay)
mPlayWhenLoaded: bool = false,
/// Since the game's memory was last set against the target platform's budgets (TargetPlatforms.Check)
mSinceBudgetCheck: f32 = 0,
/// Since the engine's baseline a game recorded was last read (TargetPlatforms.RefreshBaseline). Starts due
mSinceBaselineRead: f32 = BASELINE_READ_SECONDS,
//the player whose view the pointer was last over, which a drag keeps following the mouse through once it leaves
mPointerCamera: ?Player = null,
/// Whether the pointer is over a view of the game being played this frame, rather than the editor's own UI: only then
/// does a mouse button reach the game's action ports
mPointerOverGame: bool = false,
/// While playing: whether the game has the keyboard and mouse, every key but the take-back combo (PlayKeyboard),
/// rather than the editor. Given by a click in a view of the game or the game locking the mouse, taken back by the combo
/// or a click on the editor's UI while the mouse isn't locked
mGameHasKeys: bool = false,
/// Whether the game's scripts asked for the mouse locked (InputManager.RequestRelativeMouse) this pass, and the pass
/// before: a new ask gives the game the keyboard
mGameLocksMouse: bool = false,
mGameLockedMouseBefore: bool = false,
/// F2 was pressed: the Components panel's Name field gets the keyboard once the panel is built for the selection
mRenameWanted: bool = false,
mRunPlayer: ?Player = null,

//editor UI stuff: the editor's own UI, an overlay only the editor UI player sees, drawn to the whole window
mEditorUIScene: Scene = .uninit,
mEditorUIEntity: Entity = .uninit,
mEditorUIPlayer: Player = .uninit,
/// The editor UI's root: the whole window, which everything else in it goes inside
mEditorUIRoot: Entity = .uninit,
/// How the window is split up: the menu bar, the viewport, the panels' panes (see EditorShell.zig)
mShell: EditorShell = .{},
/// The menus along the top, and which item does what (see EditorMenuBar.zig)
mMenuBar: EditorMenuBar = .{},
/// The undo histories: the main editor's, for the scenes being edited (the game world), and one per template window
/// (.claude/notes/undo-plan.md). engine_context.mHistories points here
mHistories: Histories = .{},
/// The template window Ctrl+Z and the Edit menu work on, by its window: the one last pressed in. Null for the main
/// editor's history, pressing anywhere outside the template windows
mUndoWindow: ?Entity = null,
/// One viewport quad per view the main viewport shows, in mViewportArea, in the order of the views
mViewportQuads: std.ArrayList(Entity) = .empty,
/// The play preview's viewport quads, one per view it shows
mPlayQuads: std.ArrayList(Entity) = .empty,
/// Whether the main viewport is shown (the Window menu's Viewport)
mShowViewport: bool = true,
/// The light grey outline of the game's screen over the editor camera's view (GameScreenShape), in mViewportArea in
/// front of its viewport quad: made the first time it is needed. A press on it is a press on the view (ViewOfHit)
mScreenFrame: ?Entity = null,
/// Whether mScreenFrame is drawn (Editor > Show Game Screen). The editor camera's HUD is laid out for the game's
/// screen whether or not it is
mShowGameScreen: bool = false,
/// F7 was pressed: the editor UI's next render dumps its BVH (Renderer.mDumpOverlayBVH)
mDumpBVH: bool = false,

//Editor viewport stuff
mEditorViewportScene: Scene = .uninit,
mEditorViewportEntity: Entity = .uninit,
mEditorViewportPlayer: Player = .uninit,

//misc stuff
mEditorFont: AssetHandle = .uninit,
mActiveWorld: *WorldManager = undefined,
mActiveWorldType: EngineContext.WorldType = .Game,

pub fn Init(self: *EditorProgram, engine_context: *EngineContext, _: std.process.Args) !void {
    const zone = Tracy.ZoneInit("EditorProgram::Init", @src());
    defer zone.Deinit();
    //first, so the Deinit of an Init that fails part way finds it whole
    try self.mHistories.Init(engine_context, engine_context.ProgramKeep());
    engine_context.mHistories = &self.mHistories;
    engine_context.mAppWindow.SetIcon(@embedFile("../EngineAssets/textures/Cloud.png")) catch |err| {
        std.log.err("could not set the editor window icon: {s}", .{@errorName(err)});
    };

    //EDITOR UI STUFF================================================
    //the theme and its fonts now, rather than in the middle of the first frame
    engine_context.mUIManager.LoadTheme(engine_context);

    //editor UI keeps its pixel size when the window grows instead of scaling up: the editor world's
    //overlays all measure the screen in pixels
    engine_context.mEditorWorld.mOverlayScaleMode = .ConstantPixelSize;
    self.mEditorUIScene = try engine_context.mEditorWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig);
    self.mEditorUIEntity = try self.mEditorUIScene.CreateEntity(engine_context, Entity.DefaultConfig);
    self.mEditorUIPlayer = try engine_context.mEditorWorld.CreatePlayer(engine_context, .{
        .bAddNameComponent = true,
        .bAddUUIDComponent = true,
        .bAddScreenComponent = true,
        .bAddPossessComponent = true,
        .bAddSpeakerComponent = false,
    });
    try self.mEditorUIEntity.SetTranslation(engine_context, Vec3(f32){ .x = 0.0, .y = 0.0, .z = 15.0 });
    try self.mEditorUIPlayer.GetComponentMut(ScreenComponent).?.SetViewportSize(engine_context, engine_context.WorldTag(self.mEditorUIPlayer.mManager), engine_context.mAppWindow.GetWidth(), engine_context.mAppWindow.GetHeight());
    _ = try self.mEditorUIEntity.AddComponent(engine_context, ViewComponent{});
    self.mEditorUIPlayer.Possess(self.mEditorUIEntity, .{ .View = true });
    //the editor's own UI is an overlay only the editor UI player sees
    _ = try self.mEditorUIPlayer.AddComponent(engine_context, OverlayComponent{ .mScene = self.mEditorUIScene });
    try self.mEditorUIScene.SetName(engine_context, "Editor UI");
    try self.mEditorUIEntity.SetName(engine_context, "Editor UI Camera");
    try self.mEditorUIPlayer.SetName(engine_context, "Editor UI Player");
    //the whole window, in the window's background color
    self.mEditorUIRoot = try self.mEditorUIScene.CreateEntity(engine_context, Entity.DefaultConfig);
    try self.mEditorUIRoot.SetName(engine_context, "Editor UI Root");
    try Widgets.AddQuad(engine_context, self.mEditorUIRoot, .{}, .{});
    _ = try self.mEditorUIRoot.AddComponent(engine_context, LayoutComponent{
        .mArrange = .Column,
        .mWidth = .{ .Percent = 1 },
        .mHeight = .{ .Percent = 1 },
        .mPlacement = .{ .Anchored = .{} },
    });
    try UIManager.Style(engine_context, self.mEditorUIRoot, "Window");
    //the shell: the menu bar's space, the viewport, the panels' panes
    self.mShell = try EditorShell.Build(engine_context, self.mEditorUIRoot);
    self.mMenuBar = try EditorMenuBar.Build(engine_context, self.mShell.mMenuBar);
    self.mProfilerPanel = try ProfilerPanel.Build(engine_context, self.mEditorUIScene, .Editor);
    self.mSaveNotice = try SaveNotice.Build(engine_context, self.mEditorUIScene);
    self.mAddMenu = try AddMenu.Build(engine_context, self.mEditorUIRoot);
    self.mAssetHandlesPanel = try AssetHandlesPanel.Build(engine_context, self.mEditorUIScene);
    self.mAudioBusesPanel = try AudioBusesPanel.Build(engine_context, self.mEditorUIScene);
    self.mCollisionLayersPanel = try CollisionLayersPanel.Build(engine_context, self.mEditorUIScene);
    self.mLightChannelsPanel = try LightChannelsPanel.Build(engine_context, self.mEditorUIScene);
    self.mProjectSettingsPanel = try ProjectSettingsPanel.Build(engine_context, self.mEditorUIScene);
    self.mUIElementPanel = try UIElementPanel.Build(engine_context, self.mEditorUIScene);
    self.mUVEditorPanel = try UVEditorPanel.Build(engine_context, self.mEditorUIScene);
    self.mPickingDebugPanel = try PickingDebugPanel.Build(engine_context, self.mEditorUIScene);
    //the move handles' pass, which only the editor draws
    try engine_context.mRenderer.mBackend.InitHandles(engine_context);
    self.mScriptsPanel = try ScriptsPanel.Build(engine_context, self.mShell.mScriptsPage);
    self.mComponentsPanel = try ComponentsPanel.Build(engine_context, self.mShell.mComponentsPage);
    self.mScenePanel = try HierarchyPanel(Scene).Build(engine_context, self.mShell.mScenesPage);
    self.mEntityPanel = try HierarchyPanel(Entity).Build(engine_context, self.mShell.mEntitiesPage);
    self.mPlayerPanel = try HierarchyPanel(Player).Build(engine_context, self.mShell.mPlayersPage);
    self.mGameContextPanel = try HierarchyPanel(GameContext).Build(engine_context, self.mShell.mGameContextsPage);
    self.mContentBrowserPanel = try ContentBrowserPanel.Build(engine_context, self.mShell.mContentBrowserPane, try ContentBrowserPanel.Icons.Load(engine_context));
    //=================================================================

    //EDITOR VIEWPORT STUFF==================================================
    self.mEditorViewportScene = try engine_context.mEditorWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig);
    self.mEditorViewportEntity = try self.mEditorViewportScene.CreateEntity(engine_context, Entity.DefaultConfig);
    self.mEditorViewportPlayer = try engine_context.mEditorWorld.CreatePlayer(engine_context, .{
        .bAddNameComponent = true,
        .bAddUUIDComponent = true,
        .bAddScreenComponent = true,
        .bAddPossessComponent = true,
        .bAddSpeakerComponent = false,
    });
    try self.mEditorViewportEntity.SetTranslation(engine_context, Vec3(f32){ .x = 0.0, .y = 0.0, .z = 15.0 });
    try self.mEditorViewportEntity.AddComponentScript(engine_context, "src/Imaginengion/EngineAssets/scripts/EditorCameraInput.zig", .Eng);
    try self.mEditorViewportPlayer.GetComponentMut(ScreenComponent).?.SetViewportSize(engine_context, engine_context.WorldTag(self.mEditorViewportPlayer.mManager), engine_context.mAppWindow.GetWidth(), engine_context.mAppWindow.GetHeight());
    _ = try self.mEditorViewportEntity.AddComponent(engine_context, ViewComponent{});
    self.mEditorViewportPlayer.Possess(self.mEditorViewportEntity, .{ .View = true });
    //================================================================================

    self.mActiveWorld = &engine_context.mGameWorld;
    self.mActiveWorldType = .Game;


    //from the first pass of the loop on, for the Profiler window, and the GPU's work from the first frame on
    try Profiler.gMain.Start(engine_context.ProgramKeep(), engine_context.Io());
    try Profiler.gGPU.Start(engine_context.ProgramKeep(), engine_context.Io());
}

pub fn Deinit(self: *EditorProgram, engine_context: *EngineContext) void {
    const zone = Tracy.ZoneInit("EditorProgram::Deinit", @src());
    defer zone.Deinit();
    Profiler.gMain.Stop();
    Profiler.gGPU.Stop();
    self.mProfilerPanel.Deinit(engine_context.ProgramKeep());
    self.mAssetHandlesPanel.Deinit(engine_context.ProgramKeep());
    //open template windows save on the way out, the same as their X does
    for (self.mTmplEditPanels.items) |*panel| {
        panel.Close(engine_context) catch |err| {
            std.log.err("Failed to save a template window while closing the editor: {s}", .{@errorName(err)});
        };
    }
    self.mTmplEditPanels.deinit(engine_context.ProgramKeep());
    self.mContentBrowserPanel.Deinit(engine_context.ProgramKeep());
    self.mPlayQuads.deinit(engine_context.ProgramKeep());
    self.mViewportQuads.deinit(engine_context.ProgramKeep());
    self.mMenuBar.Deinit(engine_context.ProgramKeep());
    self.mGameExport.Deinit(engine_context.ProgramKeep());
    self.mAudioBusesPanel.Deinit(engine_context.ProgramKeep());
    self.mUIElementPanel.Deinit(engine_context.ProgramKeep());
    self.mScriptsPanel.Deinit(engine_context.ProgramKeep());
    self.mComponentsPanel.Deinit(engine_context.ProgramKeep());
    self.mScenePanel.Deinit(engine_context.ProgramKeep());
    self.mEntityPanel.Deinit(engine_context.ProgramKeep());
    self.mPlayerPanel.Deinit(engine_context.ProgramKeep());
    self.mGameContextPanel.Deinit(engine_context.ProgramKeep());
    engine_context.mHistories = null;
    self.mHistories.Deinit(engine_context);
}

//Note other systems to consider in the on update loop
//that isnt there already:
//particles
//handling the loading and unloading of assets and scene transitions
//debug/profiling
pub fn OnUpdate(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::OnUpdate", @src());
    defer zone.Deinit();

    var callback_list: std.DoublyLinkedList = .{};

    const keep_allocator = engine_context.Keep();

    //changes asked for last pass that can only be made between frames, before this pass takes its frame (BeginLoop)
    var frame_start_callback = EngineContext.WindowEventCallback{ .mCtx = self, .mCallbackFn = OnSystemEvent };
    callback_list.append(&frame_start_callback.mNode);
    try engine_context.mSystemEventManager.ProcessCategory(.FrameStart, engine_context, callback_list);
    engine_context.mSystemEventManager.ClearCategory(keep_allocator, .FrameStart, .ClearRetainingCapacity);
    callback_list.first = null;
    callback_list.last = null;

    //what of the timed work runs this pass, asked by each part where it runs. Only the played world's game runs: the
    //world being edited stands still
    const running_worlds: []const EngineContext.WorldType = if (self.mEditorState == .Play) &.{.Simulate} else &.{};
    engine_context.mScheduler.BeginLoop(engine_context, std.Io.Timestamp.now(engine_context.Io(), .awake).toNanoseconds(), running_worlds);

    //--------------Incoming network packets
    {
        const incoming_zone = Tracy.ZoneInit("Incoming Network Section", @src());
        defer incoming_zone.Deinit();
    }
    //==============End Incoming Network packets

    //----------------Start Build BVH------------------
    //before the inputs: picking (UpdatePointer) walks it. Right after last frame's commit, so what is in each world
    //can't change until the next one
    {
        const build_bvh_zone = Tracy.ZoneInit("Build BVH", @src());
        defer build_bvh_zone.Deinit();
        const stats = &engine_context.mEngineStats;
        try engine_context.mGameWorld.BuildBVH(engine_context);
        stats.GameWorldStats.mBVHStats.Collect(engine_context.mGameWorld.mBVH);
        try engine_context.mEditorWorld.BuildBVH(engine_context);
        stats.EditorWorldStats.mBVHStats.Collect(engine_context.mEditorWorld.mBVH);
        try engine_context.mTmplEditWorld.BuildBVH(engine_context);
        if (self.mEditorState == .Play) {
            try engine_context.mSimulateWorld.BuildBVH(engine_context);
            stats.SimulateWorldStats.mBVHStats.Collect(engine_context.mSimulateWorld.mBVH);
        }
    }
    //------------------END BUild BVH

    //-------------Inputs Begin------------------
    {
        const input_zone = Tracy.ZoneInit("Inputs Section", @src());
        defer input_zone.Deinit();

        //Human Inputs
        try engine_context.mAppWindow.PollInputEvents(engine_context);

        //the action ports pressed last pass forget it, before this pass's presses: the played game's, and the editor's
        //own, which only code pushes
        if (self.mEditorState == .Play) try engine_context.mSystems.RunSystem(ActionInput.NewPass, engine_context, .{&engine_context.mSimulateWorld});
        try engine_context.mSystems.RunSystem(ActionInput.NewPass, engine_context, .{&engine_context.mEditorWorld});

        //where the mouse is and what it is over, before the presses and clicks below that land on it
        try self.UpdatePointer(engine_context);
        try self.UpdateEditorCameraState(engine_context);

        var window_event_callback = EngineContext.WindowEventCallback{ .mCtx = self, .mCallbackFn = OnSystemEvent };
        callback_list.append(&window_event_callback.mNode);
        try engine_context.mSystemEventManager.ProcessCategory(.InputEvent, engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //what that did to entities: enter, exit, pressed, released, clicked, dragged, dropped. Before game logic, which
        //reacts to it
        var pointer_event_callback = EngineContext.PointerEventCallback{ .mCtx = self, .mCallbackFn = OnPointerEvent };
        callback_list.append(&pointer_event_callback.mNode);
        self.mEventScripts.Reset();
        try engine_context.mPointerEventManager.ProcessCategory(.Pointer, engine_context, callback_list);
        engine_context.mPointerEventManager.ClearCategory(keep_allocator, .Pointer, .ClearRetainingCapacity);
        callback_list.first = null;
        callback_list.last = null;

        //the move handles: the one dragged follows the mouse, or the one under it lights up
        try self.UpdateTransformHandles(engine_context);

        //and what the UI did with it: typing, popups
        var ui_event_callback = EngineContext.UIEventCallback{ .mCtx = self, .mCallbackFn = OnUIEvent };
        callback_list.append(&ui_event_callback.mNode);
        self.mEventScripts.Reset();
        try engine_context.mUIManager.ProcessUIEvents(engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //the links of the action ports still held from an earlier pass, after this pass's presses
        if (self.mEditorState == .Play) try engine_context.mSystems.RunSystem(ActionInput.RunHeldLinks, engine_context, .{&engine_context.mSimulateWorld});
        try engine_context.mSystems.RunSystem(ActionInput.RunHeldLinks, engine_context, .{&engine_context.mEditorWorld});

        //AI Inputs
        try self.StartPlayWhenLoaded(engine_context);
    }
    //---------------Inputs End-------------------

    //-------------Game Logic Begin--------------
    //before the physics step, so what the scripts do with this frame's input is simulated this frame
    {
        const game_logic_zone = Tracy.ZoneInit("Game Logic Section", @src());
        defer game_logic_zone.Deinit();

        if (self.mEditorState == .Play) {
            //whether the game asks for the mouse locked this pass, after its OnUpdate and late update scripts
            self.mGameLockedMouseBefore = self.mGameLocksMouse;
            self.mGameLocksMouse = false;
            //the timers that ended this pass, and the script functions linked to them, before the OnUpdate scripts
            const ended_timers = try engine_context.mSystems.RunSystem(TimerSystem, engine_context, .{&engine_context.mSimulateWorld});
            try ScriptsProcessor.RunTimerLinks(engine_context, &engine_context.mSimulateWorld, ended_timers);
            //then the functions of the timers started from code that ended
            try ScriptsProcessor.RunCodeTimers(engine_context, &engine_context.mSimulateWorld);

            //the game's rules first, then each player, each scene, and what is in them
            _ = try ScriptsProcessor.RunScript(GameContext, GameContextOnUpdateScript, .Simulate, engine_context, .{});
            _ = try ScriptsProcessor.RunScript(Player, PlayerOnUpdateScript, .Simulate, engine_context, .{});
            _ = try ScriptsProcessor.RunScript(Scene, SceneOnUpdateScript, .Simulate, engine_context, .{});
            //entities spawned since the last pass, every one on the first: OnSpawn before their first OnUpdate
            try ScriptsProcessor.RunSpawnHooks(engine_context, &engine_context.mSimulateWorld);
            _ = try ScriptsProcessor.RunScript(Entity, OnUpdateScript, .Simulate, engine_context, .{});
            //the links of the action ports code pushed, the OnUpdate scripts' pushes among them
            try engine_context.mSystems.RunSystem(ActionInput.RunPushedLinks, engine_context, .{&engine_context.mSimulateWorld});
            //before the step, so what reacts is simulated this frame too
            try ScriptsProcessor.ProcessGameEvents(engine_context, &engine_context.mSimulateWorld, .AfterUpdate);
            self.NoteGameMouseLock(engine_context);
        }
        _ = try ScriptsProcessor.RunScript(GameContext, GameContextOnUpdateScript, .Editor, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Player, PlayerOnUpdateScript, .Editor, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Scene, SceneOnUpdateScript, .Editor, engine_context, .{});
        //entities spawned since the last pass, every one on the first: OnSpawn before their first OnUpdate
        try ScriptsProcessor.RunSpawnHooks(engine_context, &engine_context.mEditorWorld);
        _ = try ScriptsProcessor.RunScript(Entity, OnUpdateScript, .Editor, engine_context, .{});
        try engine_context.mSystems.RunSystem(ActionInput.RunPushedLinks, engine_context, .{&engine_context.mEditorWorld});
        try ScriptsProcessor.ProcessGameEvents(engine_context, &engine_context.mEditorWorld, .AfterUpdate);
    }
    //-------------Game Logic End----------------

    //-------------Physics Begin-----------------
    {
        const physics_zone = Tracy.ZoneInit("Physics Section", @src());
        defer physics_zone.Deinit();
        if (self.mEditorState == .Play) {
            try engine_context.mSimulateWorld.OnPhysicsUpdate(engine_context);

            //what the step queued. processed here and not inside the step, so whatever reacts is free to move or
            //delete what it hit, and before the animations and late updates so they see the result
            var physics_event_callback = PhysicsManager.EventManagerT.EventCallback{ .mCtx = self, .mCallbackFn = ScriptsProcessor.OnPhysicsEvent };
            callback_list.append(&physics_event_callback.mNode);
            try engine_context.mSimulateWorld.ProcessEvents(PhysicsEventData, .PostPhysics, engine_context, &callback_list);
            callback_list.first = null;
            callback_list.last = null;
            //the game events sent during the step and by what reacted to it
            try ScriptsProcessor.ProcessGameEvents(engine_context, &engine_context.mSimulateWorld, .AfterPhysics);
        }
        //the editor world has no step, but its scripts can still send events for this phase
        try ScriptsProcessor.ProcessGameEvents(engine_context, &engine_context.mEditorWorld, .AfterPhysics);
    }
    //-------------Physics End-------------------

    //-------------Animation Begin--------------
    //after the scripts and collisions, which pick what plays
    {
        const animation_zone = Tracy.ZoneInit("Animation Section", @src());
        defer animation_zone.Deinit();
        //what is being edited only shows the frame its clip starts on, so a sheet picked shows a frame, not the whole image
        try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{&engine_context.mGameWorld});
        try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{&engine_context.mTmplEditWorld});
        if (self.mEditorState == .Play) {
            try engine_context.mSystems.RunSystem(SpriteAnimSystem, engine_context, .{&engine_context.mSimulateWorld});
        }
    }
    //-------------Animation End----------------

    //-------------Late Update Begin--------------
    //everything is where physics and the animations left it: what follows something else (a camera) reads it here
    {
        const late_update_zone = Tracy.ZoneInit("Late Update Section", @src());
        defer late_update_zone.Deinit();
        if (self.mEditorState == .Play) {
            _ = try ScriptsProcessor.RunScript(GameContext, GameContextOnLateUpdateScript, .Simulate, engine_context, .{});
            _ = try ScriptsProcessor.RunScript(Player, PlayerOnLateUpdateScript, .Simulate, engine_context, .{});
            _ = try ScriptsProcessor.RunScript(Scene, SceneOnLateUpdateScript, .Simulate, engine_context, .{});
            _ = try ScriptsProcessor.RunScript(Entity, OnLateUpdateScript, .Simulate, engine_context, .{});
            self.NoteGameMouseLock(engine_context);
            //the game locking the mouse (an FPS's mouse look) gives it the keyboard: the editor's UI can't be used
            //with the mouse locked anyway. Only a new lock, so taking the keyboard back while the game still asks
            //for one keeps it, the mouse free
            if (self.mGameLocksMouse and !self.mGameLockedMouseBefore) try self.GiveGameKeys(engine_context);
        }
        _ = try ScriptsProcessor.RunScript(GameContext, GameContextOnLateUpdateScript, .Editor, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Player, PlayerOnLateUpdateScript, .Editor, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Scene, SceneOnLateUpdateScript, .Editor, engine_context, .{});
        _ = try ScriptsProcessor.RunScript(Entity, OnLateUpdateScript, .Editor, engine_context, .{});
    }
    //-------------Late Update End----------------

    //-------------Assets update Begin---------------
    {
        const assets_zone = Tracy.ZoneInit("Assets Section", @src());
        defer assets_zone.Deinit();
        //what loaded in the background since the last pass, first so the rest of this one has it
        try engine_context.mAssetManager.FinishLoads(engine_context);
        //scripts whose files changed last frame, before OnUpdate clears what changed. The asset world too: the templates
        //loaded there are what Spawn copies, tags and all, so a template's script with stale hook tags would hand them
        //to every copy (a hook added to the script would never run on one)
        const script_worlds = [_]*WorldManager{ &engine_context.mGameWorld, &engine_context.mEditorWorld, &engine_context.mTmplEditWorld, &engine_context.mAssetWorld, &engine_context.mSimulateWorld };
        try ScriptsProcessor.SyncScripts(engine_context, if (self.mEditorState == .Play) &script_worlds else script_worlds[0..4]);
        try engine_context.mAssetManager.OnUpdate(engine_context);
    }
    //-------------End Assets Update ------------------

    //--------------Layout Update --------------
    //before the transforms, which pick up the translations layout sets
    {
        const layout_zone = Tracy.ZoneInit("Layout Update Section", @src());
        defer layout_zone.Deinit();
        //the shell's room for the menu bar and the play preview, and the main viewport's views, which layout places
        try self.UpdateShell(engine_context);
        //how styled UI looks, which can change the size of its text
        try engine_context.mUIManager.UpdateBeforeLayout(engine_context);
        //a game export that has finished says how it went, in the notice
        try self.PollGameExport(engine_context);
        //after the style pass, which would put its fading colors back to the theme's
        try self.mSaveNotice.Update(engine_context);
        for (engine_context.Worlds()) |world| try LayoutSystem.MarkFontsLoaded(engine_context, world);
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{&engine_context.mGameWorld});
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{&engine_context.mEditorWorld});
        try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{&engine_context.mTmplEditWorld});
        if (self.mEditorState == .Play) {
            try engine_context.mSystems.RunSystem(LayoutSystem, engine_context, .{&engine_context.mSimulateWorld});
        }
        //popups go against what opened them, scrollbars where their regions are scrolled and the caret where the laid
        //out text puts it
        //the editor's own UI always, and the game's while it is played
        const ui_worlds = [_]*WorldManager{ &engine_context.mEditorWorld, &engine_context.mSimulateWorld };
        try engine_context.mUIManager.UpdateAfterLayout(engine_context, if (self.mEditorState == .Play) &ui_worlds else ui_worlds[0..1]);
    }
    //---------------End Layout Update ------------

    //--------------World Transform Update --------------
    {
        const world_transform_zone = Tracy.ZoneInit("World Transform Update Section", @src());
        defer world_transform_zone.Deinit();
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mGameWorld});
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mEditorWorld});
        //templates open for editing, so their previews show where things have been moved to
        try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mTmplEditWorld});
        if (self.mEditorState == .Play) {
            try engine_context.mSystems.RunSystem(TransformSystem, engine_context, .{&engine_context.mSimulateWorld});
        }
    }
    //---------------End World Transform Update ------------

    //----------------Start Refit BVH------------------
    //everything where it is drawn: moved by physics, scripts and layout since the build. What the render walks
    {
        const refit_bvh_zone = Tracy.ZoneInit("Refit BVH", @src());
        defer refit_bvh_zone.Deinit();
        try engine_context.mSystems.RunSystem(BVHRefitSystem, engine_context, .{ &engine_context.mGameWorld, WorldBVH.ALL_ITEMS });
        try engine_context.mSystems.RunSystem(BVHRefitSystem, engine_context, .{ &engine_context.mEditorWorld, WorldBVH.ALL_ITEMS });
        try engine_context.mSystems.RunSystem(BVHRefitSystem, engine_context, .{ &engine_context.mTmplEditWorld, WorldBVH.ALL_ITEMS });
        if (self.mEditorState == .Play) {
            try engine_context.mSystems.RunSystem(BVHRefitSystem, engine_context, .{ &engine_context.mSimulateWorld, WorldBVH.ALL_ITEMS });
        }
    }
    //------------------END Refit BVH

    //---------Render Begin-------------
    {
        const render_zone = Tracy.ZoneInit("Render Section", @src());
        defer render_zone.Deinit();
        if (engine_context.mRenderer.BeginFrame(engine_context)) {
            try self.RenderRenderTargets(engine_context);
            //the editor's own UI fills the window
            try self.RenderEditorUI(engine_context);
            try engine_context.mRenderer.EndFrame(engine_context);
        }
    }
    //--------------Render End-------------------

    //--------------Audio Begin------------------
    {
        const audio_zone = Tracy.ZoneInit("Audio Section", @src());
        defer audio_zone.Deinit();
        try engine_context.mAudioManager.OnUpdate(engine_context);
    }
    //--------------Audio End--------------------

    //--------------Outgoing Networking Begin-------------
    {
        const networking_zone = Tracy.ZoneInit("Outgoing Network Section", @src());
        defer networking_zone.Deinit();
    }
    //--------------Outgoing Networking End---------------

    //-----------------Start Frame Cleanup-----------------
    {
        const end_frame_zone = Tracy.ZoneInit("Frame Cleanup", @src());
        defer end_frame_zone.Deinit();

        //Process window events
        var system_event_callback = EngineContext.WindowEventCallback{ .mCtx = self, .mCallbackFn = OnSystemEvent };
        callback_list.append(&system_event_callback.mNode);
        try engine_context.mSystemEventManager.ProcessCategory(.WindowEvent, engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //what the panels asked the editor to do, before the deletes: a template made from an object that is going
        var editor_event_callback = EngineContext.EditorEventCallback{ .mCtx = self, .mCallbackFn = OnEditorEvent };
        callback_list.append(&editor_event_callback.mNode);
        try engine_context.mEditorEventManager.ProcessCategory(.EndOfFrame, engine_context, callback_list);
        callback_list.first = null;
        callback_list.last = null;

        //what the worlds asked for, before the deletes: quitting clears the simulate world, deletes queued in it too
        var world_event_callback = EngineContext.WorldEventCallback{ .mCtx = self, .mCallbackFn = OnWorldEvent };
        callback_list.append(&world_event_callback.mNode);
        for ([_]*WorldManager{ &engine_context.mGameWorld, &engine_context.mEditorWorld, &engine_context.mSimulateWorld, &engine_context.mTmplEditWorld }) |world| {
            try world.ProcessEvents(WorldEventData, .EndOfFrame, engine_context, &callback_list);
        }
        callback_list.first = null;
        callback_list.last = null;

        //the managers' own events before the ECS's: an object's Delete is queued on its manager, and handling it
        //queues the ECS destroy. scenes go first since deleting one deletes its entities too
        for ([_]*WorldManager{ &engine_context.mGameWorld, &engine_context.mEditorWorld, &engine_context.mSimulateWorld, &engine_context.mTmplEditWorld }) |world| {
            try world.ProcessEvents(SEventData, .EndOfFrame, engine_context, &callback_list);
            try world.ProcessEvents(GCEventData, .EndOfFrame, engine_context, &callback_list);
            try world.ProcessEvents(PEventData, .EndOfFrame, engine_context, &callback_list);
            try world.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
            try world.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);
        }

        try engine_context.mAssetManager.ProcessDestroyedAssets(engine_context);
        try engine_context.mAudioManager.ProcessDestroyedVoices(engine_context);

        //after the assets: a destroyed object asset deletes its object in here
        try engine_context.mAssetWorld.ProcessEvents(SEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(GCEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(PEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(EEventData, .EndOfFrame, engine_context, &callback_list);
        try engine_context.mAssetWorld.ProcessEvents(ECSEventData, .EndOfFrame, engine_context, &callback_list);

        //after every world's deletes, so an element whose entity went this frame goes with it
        try engine_context.mUIManager.EndFrame(engine_context);

        //after the deletes too: the selected object may have gone this frame, however it went (the hierarchy, its
        //parent going, a script, or its world being cleared when play stopped)
        if (self.mSelectedObj) |selected_obj| {
            const alive = switch (selected_obj) {
                inline else => |object| object.IsActive(),
            };
            if (!alive) self.mSelectedObj = null;
        }

        //end of frame resets. FrameStart's events are kept for the start of the next pass
        engine_context.mSystemEventManager.ClearCategory(keep_allocator, .InputEvent, .ClearRetainingCapacity);
        engine_context.mSystemEventManager.ClearCategory(keep_allocator, .WindowEvent, .ClearRetainingCapacity);
        engine_context.mEditorEventManager.EventsReset(keep_allocator, .ClearRetainingCapacity);
    }
    //-----------------End Frame Cleanup-------------------
}

/// The single synchronous entry point for every event type in the engine. Every event manager's
/// mSyncCallback points here, so an emitter anywhere can reach this with
/// `some_event_manager.Dispatch(engine_context, event)` and get the result back.
///
/// `event` is a `*const T` where T is the firing manager's EventT. The branches are resolved at
/// compile time, so each instantiation compiles down to just its own arm with no runtime type
/// check. The trailing @compileError makes a missing arm a build failure rather than a silent
/// drop, so adding an event type forces a decision here.
///
/// Returning .Consume stops the sync chain and tells the emitter the event was handled. Note the
/// deferred path (ProcessCategory) ignores EventResult today, so .Consume only means something
/// when an event arrives through here.
///
/// The event pointer is only valid for the duration of this call: copy, never store it.
pub fn OnEvent(self: *EditorProgram, engine_context: *EngineContext, event: anytype) anyerror!EventResult {
    const T = @TypeOf(event.*);

    if (T == WindowEvent) {
        return .Continue;
    } else if (T == WorldEvent) {
        switch (event.*) {
            //only the game being played starts its scenes: the edited world loads them to be worked on
            .SceneLoaded => |e| if (self.mEditorState == .Play and e.mWorld == &engine_context.mSimulateWorld) {
                _ = try ScriptsProcessor.RunOwnScripts(Scene, OnSceneStartScript, engine_context, e.mScene, .{});
            },
            else => {},
        }
        return .Continue;
    } else if (T == EditorEvent) {
        return .Continue;
    } else if (T == UIEvent) {
        return .Continue;
    } else if (T == PointerEvent) {
        return .Continue;
    } else if (T == UIECSEvent) {
        return .Continue;
    } else if (T == PhysicsEvent) {
        switch (event.*) {
            .StepBegin => |e| try ScriptsProcessor.RunPhysicsUpdateScripts(engine_context, e),
            .PreSolve => |e| try ScriptsProcessor.RunPreSolveScripts(engine_context, e),
            else => {},
        }
        return .Continue;
    } else if (T == AManagerEvent) {
        return .Continue;
    } else if (T == AudioManagerEvent) {
        return .Continue;
    } else if (T == EManagerEvent) {
        return .Continue;
    } else if (T == GCManagerEvent) {
        return .Continue;
    } else if (T == PManagerEvent) {
        return .Continue;
    } else if (T == SManagerEvent) {
        return .Continue;
    } else if (T == ECSEvent) {
        return .Continue;
    } else {
        @compileError("EditorProgram.OnEvent has no arm for " ++ @typeName(T));
    }
}

pub fn OnSystemEvent(editor_program: *anyopaque, engine_context: *EngineContext, event: *const WindowEvent) anyerror!EventResult {
    const self: *EditorProgram = @ptrCast(@alignCast(editor_program));
    switch (event.*) {
        //a step after a press is never part of a drag before it
        .KeyboardPressed, .MousePressed => self.mHistories.NewPress(),
        else => {},
    }
    switch (event.*) {
        .WindowClose => _ = self.OnWindowClose(engine_context),
        .PresentMode => |e| _ = engine_context.mRenderer.SetPresentMode(engine_context, e._Mode),
        .KeyboardPressed => |e| _ = try self.OnKeyboardPressedEvent(engine_context, e),
        .KeyboardReleased => |e| _ = try self.OnGameButton(engine_context, .{ .Key = e._InputCode }, false, .All),
        .MousePressed => |e| {
            //a click in a view of the game gives it the keyboard, one on the editor's UI takes it back (the mouse can't
            //get there while the game has it locked)
            if (self.mEditorState == .Play) {
                if (self.mPointerOverGame) {
                    try self.GiveGameKeys(engine_context);
                } else if (self.mGameHasKeys and !self.mGameLocksMouse) {
                    self.TakeBackKeys(engine_context);
                }
            }
            if (e._ButtonCode == .BUTTON_LEFT) {
                self.mUndoWindow = self.TmplWindowUnderPointer(engine_context);
                try self.OnHandlePress(engine_context);
            }
            //an Alt + left drag over the editor camera's view orbits around what the press was on
            const camera_state = &engine_context.mInputManager.mEditorCamera;
            if (e._ButtonCode == .BUTTON_LEFT and camera_state.Hovered and !camera_state.Off and IsAltHeld(engine_context)) {
                camera_state.PressHit = try self.HitUnderMouse(engine_context);
            }
            try engine_context.mPointerSystem.OnPressed(engine_context, e._ButtonCode);
            //a click on the editor's own UI is never the game's
            const reach: ActionInput.Reach = if (self.mPointerOverGame) ActionInput.ClickReach(&engine_context.mPointerSystem, &engine_context.mSimulateWorld) else .None;
            _ = try self.OnGameButton(engine_context, .{ .Mouse = e._ButtonCode }, true, reach);
        },
        .MouseReleased => |e| {
            if (e._ButtonCode == .BUTTON_LEFT) self.mHandleDrag = null;
            try engine_context.mPointerSystem.OnReleased(engine_context, e._ButtonCode);
            _ = try self.OnGameButton(engine_context, .{ .Mouse = e._ButtonCode }, false, .All);
        },
        .MouseClicked => |e| {
            try engine_context.mPointerSystem.OnClicked(engine_context, e._ButtonCode, e._Clicks);
            //a click, not a press: a left drag rotates the editor camera instead. One on a move handle grabbed it
            if (e._ButtonCode == .BUTTON_LEFT and !self.mPressOnHandle and !IsCameraHeld(engine_context)) try self.OnViewportClick(engine_context, .{ .x = e._MouseX, .y = e._MouseY });
        },
        else => {},
    }
    //and then the UI, which works from what the pointer system made of it: presses, typing, the wheel
    try engine_context.mUIManager.OnInputEvent(engine_context, &engine_context.mPointerSystem, event.*);
    return .Continue;
}

/// The pointer events of the frame. Scrollbars react to being dragged; game code and widgets will add their listeners
/// to the callback list in OnUpdate. The Picking Debug panel shows the last one, to see them arrive
pub fn OnPointerEvent(editor_program: *anyopaque, engine_context: *EngineContext, event: *const PointerEvent) anyerror!EventResult {
    const zone = Tracy.ZoneInit("EditorProgram::OnPointerEvent", @src());
    defer zone.Deinit();
    const self: *EditorProgram = @ptrCast(@alignCast(editor_program));
    self.mPickingDebugPanel.OnPointerEvent(event.*);
    //e.g. a dragged scrollbar scrolls its region, a drag on a rectangle picker picks
    try engine_context.mUIManager.OnPointerEvent(engine_context, event.*);
    //a menu bar item or a panel's button picked: one event per entity in the chain, the item's own is the one with its
    //action. A script that kept the click keeps it from the panels too: a tree node's arrow doesn't select its row
    const entity = event.mEntity;
    switch (event.mEvent) {
        .PointerClicked => |click| if (click.mButton == .BUTTON_LEFT and self.mEventScripts.ShouldRun(event.*)) {
            if (self.mMenuBar.ActionOf(entity)) |action| try self.RunMenuAction(engine_context, action);
            if (self.mAddMenu.ActionOf(entity)) |item| try self.RunAddItem(engine_context, item);
            if (self.mAudioBusesPanel.ActionOf(entity)) |action| try AudioBusesPanel.Run(engine_context, action);
            if (self.mProjectSettingsPanel.ActionOf(entity)) |action| try ProjectSettingsPanel.Run(engine_context, action);
            if (self.mUIElementPanel.ActionOf(entity)) |action| try self.mUIElementPanel.Run(engine_context, action);
            if (self.mScriptsPanel.ActionOf(entity)) |script| try ScriptsPanel.Run(engine_context, script);
            if (self.mComponentsPanel.ActionOf(entity)) |action| switch (action) {
                .EditUIElement => try self.mUIElementPanel.Open(engine_context),
                else => try self.mComponentsPanel.Run(engine_context, action),
            };
            if (self.mContentBrowserPanel.ActionOf(entity, click.mClicks)) |action| switch (action) {
                .NewGameScene => try self.RunMenuAction(engine_context, .NewGameScene),
                .NewOverlayScene => try self.RunMenuAction(engine_context, .NewOverlayScene),
                else => try self.mContentBrowserPanel.Run(engine_context, action),
            };
            if (self.mScenePanel.ActionOf(entity, click.mTarget)) |action| try self.mScenePanel.Run(engine_context, action, self.mActiveWorld, &self.mSelectedObj);
            if (self.mEntityPanel.ActionOf(entity, click.mTarget)) |action| try self.mEntityPanel.Run(engine_context, action, self.mActiveWorld, &self.mSelectedObj);
            if (self.mPlayerPanel.ActionOf(entity, click.mTarget)) |action| try self.mPlayerPanel.Run(engine_context, action, self.mActiveWorld, &self.mSelectedObj);
            if (self.mGameContextPanel.ActionOf(entity, click.mTarget)) |action| try self.mGameContextPanel.Run(engine_context, action, self.mActiveWorld, &self.mSelectedObj);
            for (self.mTmplEditPanels.items) |*panel| {
                if (panel.IsSaveButton(entity)) {
                    try self.NoticeSave(engine_context, panel.Name(), panel.Save(engine_context));
                } else try panel.OnLeftClick(engine_context, entity, click.mTarget);
            }
        } else if (click.mButton == .BUTTON_RIGHT) {
            for (self.mTmplEditPanels.items) |*panel| try panel.OnRightClick(engine_context, entity);
            //a hierarchy row's menu is one menu for every row: which row it opens on, before its script opens it
            try self.mScenePanel.OnRightClick(engine_context, entity);
            try self.mEntityPanel.OnRightClick(engine_context, entity);
            try self.mPlayerPanel.OnRightClick(engine_context, entity);
            try self.mGameContextPanel.OnRightClick(engine_context, entity);
        },
        .PointerDropped => |dropped| {
            try self.mScriptsPanel.OnDrop(engine_context, entity, dropped, self.mSelectedObj);
            try self.mProjectSettingsPanel.OnDrop(engine_context, entity, dropped);
            try self.mScenePanel.OnDrop(engine_context, entity, dropped, self.mActiveWorld, self.mSelectedObj);
            try self.mEntityPanel.OnDrop(engine_context, entity, dropped, self.mActiveWorld, self.mSelectedObj);
            try self.mPlayerPanel.OnDrop(engine_context, entity, dropped, self.mActiveWorld, self.mSelectedObj);
            try self.mGameContextPanel.OnDrop(engine_context, entity, dropped, self.mActiveWorld, self.mSelectedObj);
            for (self.mTmplEditPanels.items) |*panel| try panel.OnDrop(engine_context, entity, dropped);
        },
        else => {},
    }
    //and what an entity does when it is clicked, dragged, dropped on: its scripts
    try self.mEventScripts.OnPointerEvent(engine_context, event.*);
    return .Continue;
}

/// The UI events of the frame: typing and popups. The Picking Debug panel shows the last one
pub fn OnUIEvent(editor_program: *anyopaque, engine_context: *EngineContext, event: *const UIEvent) anyerror!EventResult {
    const zone = Tracy.ZoneInit("EditorProgram::OnUIEvent", @src());
    defer zone.Deinit();
    const self: *EditorProgram = @ptrCast(@alignCast(editor_program));
    const entity_event = switch (event.*) {
        .Entity => |e| e,
        else => return .Continue,
    };
    self.mPickingDebugPanel.OnUIEvent(entity_event);
    //a rigid body's type picked
    try self.mComponentsPanel.OnUIEvent(engine_context, entity_event);
    //a collision layer renamed
    try self.mCollisionLayersPanel.OnUIEvent(engine_context, entity_event);
    try self.mLightChannelsPanel.OnUIEvent(engine_context, entity_event);
    try self.mProjectSettingsPanel.OnUIEvent(engine_context, entity_event);
    //pixels typed into the UV editor
    try self.mUVEditorPanel.OnUIEvent(engine_context, entity_event);
    for (self.mTmplEditPanels.items) |panel| try panel.OnUIEvent(engine_context, entity_event);
    try self.mEventScripts.OnUIEvent(engine_context, entity_event);
    return .Continue;
}

/// Tells the pointer system where the mouse is and what it is over, once a frame: the running game in one of its views,
/// or else the editor's own UI. The editor camera's view is for selecting and
/// moving things, not for using them, so there the pointer is over nothing
fn UpdatePointer(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::UpdatePointer", @src());
    defer zone.Deinit();
    try engine_context.mPointerSystem.Update(engine_context, try self.PointerInput(engine_context));
}

/// What the editor camera's script is told this frame (InputManager.EditorCameraState): whether the mouse is over its
/// view, whether the letters are the editor's, and on a frame the wheel turned the direction through the mouse
fn UpdateEditorCameraState(self: *EditorProgram, engine_context: *EngineContext) !void {
    const input = &engine_context.mInputManager;
    const state = &input.mEditorCamera;
    state.Keys = self.mEditorState == .Stop;
    state.MouseRay = null;
    state.PressHit = null;
    //playing without the play preview, the viewport shows the game's players instead
    const shows_camera = self.mShowViewport and !(self.mEditorState == .Play and !self.mShowPlayPreview);
    state.Hovered = shows_camera and self.IsPointerOver(engine_context, self.mShell.mViewportArea);
    if (state.Hovered and input.GetMouseScrolled().y != 0) {
        if (try self.EditorCameraRayAt(engine_context, input.GetMousePosition(), .OnView)) |ray| state.MouseRay = ray.Dir;
    }
}

/// Whether a key is held that makes a left press the editor camera's (EditorCameraInput): Alt turns it, Space slides it
/// (only while stopped: in Play Space is the game's)
fn IsCameraHeld(engine_context: *EngineContext) bool {
    const input = &engine_context.mInputManager;
    if (IsAltHeld(engine_context)) return true;
    return input.mEditorCamera.Keys and input.IsKeyPressed(.SPACE);
}

fn IsAltHeld(engine_context: *EngineContext) bool {
    const input = &engine_context.mInputManager;
    return input.IsKeyPressed(.LALT) or input.IsKeyPressed(.RALT);
}

/// Where the ray under the mouse into the editor camera's view hits something, null if it hits nothing
fn HitUnderMouse(self: *EditorProgram, engine_context: *EngineContext) !?Vec3(f32) {
    const view = try self.ViewUnder(engine_context, engine_context.mInputManager.GetMousePosition()) orelse return null;
    if (!self.IsEditorCamera(view.Camera)) return null;
    const hit = try self.CastAtView(engine_context, view) orelse return null;
    return hit.Position;
}

/// How much room F leaves around what it frames, and how big something with no size is taken to be
const FRAME_MARGIN: f32 = 1.2;
const FRAME_MIN_RADIUS: f32 = 0.5;
const FRAME_NO_SIZE_RADIUS: f32 = 2;

/// What F / Shift+F frame
const Framed = union(enum) {
    Entity: Entity,
    Scene: Scene,
    All,
};

/// Tells the editor camera to slide so `what` fills most of its view, keeping the way it faces: the selected entity
/// with what is under it, the selected scene with everything in it, or everything in the scenes being edited. Sized by
/// the boxes the renderer and picking use (WorldBVH), an entity with none as FRAME_NO_SIZE_RADIUS round its position.
/// F with a player or game context selected, or nothing, frames nothing
fn FrameView(self: *EditorProgram, engine_context: *EngineContext, all: bool) void {
    const framed: Framed = if (all) .All else framed: {
        const selected = self.mSelectedObj orelse return;
        if (!selected.IsActive()) return;
        break :framed switch (selected) {
            .entity => |entity| .{ .Entity = entity },
            .scene_layer => |scene| .{ .Scene = scene },
            else => return,
        };
    };
    var center: Vec3(f32) = undefined;
    var radius: f32 = FRAME_NO_SIZE_RADIUS;
    if (self.BoundsOf(framed)) |bounds| {
        center = bounds.Center();
        radius = @max(bounds.Max.SubVec(bounds.Min).Len() * 0.5, FRAME_MIN_RADIUS);
    } else switch (framed) {
        .Entity => |entity| center = entity.GetComponent(TransformComponent).?.GetWorldPosition(),
        else => return,
    }
    //the narrower of its two sides decides: the sphere round what is framed fits that way, so it fits the other too
    const view = self.mEditorViewportEntity.GetComponent(ViewComponent).?;
    const tan_half = @min(view.TanHalfFov(), view.TanHalfFov() * view.mAspectRatio);
    const distance = radius / @sin(std.math.atan(tan_half)) * FRAME_MARGIN;
    engine_context.mInputManager.mEditorCamera.FrameTo = .{ .Center = center, .Distance = distance };
}

/// The box round everything of `framed` in the edited world's game layer tree: drawn things and colliders, not the
/// see-through area visuals (camera views can be huge). Null when it has none
fn BoundsOf(self: *EditorProgram, framed: Framed) ?Aabb {
    const world = self.mActiveWorld;
    const tree = &world.mBVH.mGame;
    var bounds: ?Aabb = null;
    for (tree.mItems.items, tree.mBVHItems.items) |item, bvh_item| {
        if (item.Kind == .Area) continue;
        const entity = world.GetEntity(item.Entity);
        if (!entity.IsActive()) continue;
        const counts = switch (framed) {
            .All => true,
            .Scene => |scene| entity.GetComponent(EntitySceneComponent).?.mScene.Eq(scene),
            .Entity => |root| IsUnder(entity, root),
        };
        if (!counts) continue;
        bounds = if (bounds) |so_far| so_far.Union(bvh_item.Bounds) else bvh_item.Bounds;
    }
    return bounds;
}

/// Whether `entity` is `root` or somewhere under it
fn IsUnder(entity: Entity, root: Entity) bool {
    var at: ?Entity = entity;
    while (at) |current| : (at = current.GetParent()) {
        if (current.Eq(root)) return true;
    }
    return false;
}

/// Whether the mouse is over `entity` or something inside it, with nothing in front
fn IsPointerOver(_: *const EditorProgram, engine_context: *EngineContext, entity: Entity) bool {
    for (engine_context.mPointerSystem.mHovered.items) |hovered| {
        if (hovered.Eq(entity)) return true;
    }
    return false;
}

/// Where the mouse is and what it is over this frame, for UpdatePointer
fn PointerInput(self: *EditorProgram, engine_context: *EngineContext) !PointerSystem.Input {
    const pointer = &engine_context.mPointerSystem;
    const mouse = engine_context.mInputManager.GetMousePosition();
    var input = PointerSystem.Input{ .Pixel = mouse };
    self.mPointerOverGame = false;

    //a drag that started in the editor UI keeps following the mouse there, even over a view of the game
    if (pointer.IsHolding() and self.mPointerCamera != null and self.IsEditorUICamera(self.mPointerCamera.?)) {
        try self.PointAtEditorUI(engine_context, &input);
        return input;
    }

    if (self.mEditorState == .Play) {
        const under = try self.UIUnder(engine_context, mouse);
        const view_under = if (under) |ui| ui.View else null;
        const game_view = if (view_under) |view| (if (self.IsEditorCamera(view.Camera)) null else view) else null;
        if (game_view) |view| {
            self.mPointerCamera = view.Camera;
            self.mPointerOverGame = true;
            if (self.PointerViewOf(engine_context, view.Camera, view.Pixel)) |pointer_view| {
                input.View = pointer_view;
                if (try self.CastInView(engine_context, view.Camera, view.World, pointer_view)) |hit| {
                    input.Target = hit.Entity;
                    input.Position = hit.Position;
                }
            }
        } else if (pointer.IsHolding()) {
            //the mouse has left the view a button went down in: it is over nothing, but what is held keeps
            //following it through that view, so a slider dragged past the edge of the panel doesn't stall
            if (self.mPointerCamera) |camera| {
                if (self.PixelOffViewOf(engine_context, camera, mouse)) |pixel| input.View = self.PointerViewOf(engine_context, camera, pixel);
            }
        }
        if (game_view != null or pointer.IsHolding()) return input;
        //over the editor's own UI: looking for a view already cast the ray into it
        if (under) |ui| self.PointAtUIHit(&input, ui.UIView, ui.Hit);
        return input;
    }

    try self.PointAtEditorUI(engine_context, &input);
    return input;
}

/// Points `input` at what the mouse is over in the editor's own UI, which fills the window
fn PointAtEditorUI(self: *EditorProgram, engine_context: *EngineContext, input: *PointerSystem.Input) !void {
    const zone = Tracy.ZoneInit("EditorProgram::PointAtEditorUI", @src());
    defer zone.Deinit();
    const pointer_view = self.EditorUIView(engine_context, input.Pixel) orelse return;
    self.PointAtUIHit(input, pointer_view, try self.CastEditorUI(engine_context, pointer_view));
}

/// Points `input` at `hit`, what the ray `pointer_view` into the editor's own UI hit
fn PointAtUIHit(self: *EditorProgram, input: *PointerSystem.Input, pointer_view: PointerSystem.View, hit: ?RayCast.RayHit) void {
    input.View = pointer_view;
    self.mPointerCamera = self.mEditorUIPlayer;
    if (hit) |ui_hit| {
        input.Target = ui_hit.Entity;
        input.Position = ui_hit.Position;
    }
}

/// The ray through a window pixel into the editor's own UI, and the camera it is seen with. The editor UI is drawn at
/// the window's size, so a window pixel is one of its pixels
fn EditorUIView(self: *const EditorProgram, engine_context: *EngineContext, window_pixel: Vec2(f32)) ?PointerSystem.View {
    const render_view = self.mEditorUIPlayer.GetRenderView() orelse return null;
    return .{
        .Ray = Renderer.CameraView.PixelRay(render_view.mTransform, render_view.mView, window_pixel),
        .CameraView = Renderer.CameraView.FromViewpoint(render_view.mTransform, render_view.mView, engine_context.mAppWindow.GetDisplayScale()),
    };
}

/// What a ray into the editor's own UI hits
fn CastEditorUI(self: *const EditorProgram, engine_context: *EngineContext, pointer_view: PointerSystem.View) !?RayCast.RayHit {
    const scene_id = [_]Scene.Type{self.mEditorUIScene.mID};
    const view_scenes = Renderer.ViewScenes{ .Game = .None, .Overlays = &scene_id };
    return try RayCast.CastRay(engine_context, &engine_context.mEditorWorld, pointer_view.Ray, pointer_view.CameraView, view_scenes, .{});
}

/// A view of a world on screen, and the pixel of it a window point is at
pub const ViewUnderMouse = struct {
    /// whose viewpoint drew it
    Camera: Player,
    /// whose entities are in it, not necessarily the camera's own world
    World: EngineContext.WorldType,
    /// continuous, in the camera viewpoint's pixels, ready for CameraView.PixelRay
    Pixel: Vec2(f32),
};

/// The view under `window_pixel`: a viewport quad in the editor's UI, with nothing of the editor UI over it. Every view
/// in the editor shows the active world
pub fn ViewUnder(self: *const EditorProgram, engine_context: *EngineContext, window_pixel: Vec2(f32)) !?ViewUnderMouse {
    const under = try self.UIUnder(engine_context, window_pixel) orelse return null;
    return under.View;
}

/// The ray through a window pixel into the editor's own UI, what it hit there, and the view under it (ViewUnder)
const UIUnderMouse = struct {
    UIView: PointerSystem.View,
    Hit: ?RayCast.RayHit,
    View: ?ViewUnderMouse,
};

/// What is under `window_pixel` in the editor's own UI, null if the editor UI has no camera to cast with
fn UIUnder(self: *const EditorProgram, engine_context: *EngineContext, window_pixel: Vec2(f32)) !?UIUnderMouse {
    const zone = Tracy.ZoneInit("EditorProgram::ViewUnder", @src());
    defer zone.Deinit();
    const ui_view = self.EditorUIView(engine_context, window_pixel) orelse return null;
    const hit = try self.CastEditorUI(engine_context, ui_view);
    return .{ .UIView = ui_view, .Hit = hit, .View = if (hit) |ui_hit| self.ViewOfHit(engine_context, ui_hit, ui_view) else null };
}

/// The view a ray into the editor's own UI hit, if what it hit is a viewport quad showing the world being edited, or
/// the game screen's outline over the editor camera's
fn ViewOfHit(self: *const EditorProgram, engine_context: *EngineContext, hit: RayCast.RayHit, ui_view: PointerSystem.View) ?ViewUnderMouse {
    const quad = if (self.mScreenFrame != null and hit.Entity.Eq(self.mScreenFrame.?))
        self.ViewportQuadOf(engine_context, self.mEditorViewportPlayer) orelse return null
    else
        hit.Entity;
    const viewport = quad.GetComponent(DisplayComponent) orelse return null;
    //only a view into the world being edited, or the editor camera's: a template preview's camera sees another world
    if (viewport.mPlayer.mManager != self.mActiveWorld and !self.IsEditorCamera(viewport.mPlayer)) return null;
    const pixel = Viewports.ViewPixelOnRay(quad, ui_view.Ray, ui_view.CameraView, .OnView) orelse return null;
    return .{ .Camera = viewport.mPlayer, .World = self.mActiveWorldType, .Pixel = pixel };
}

/// The pixel of `camera`'s view a window point is at, even off the view's edges: the viewport quad's showing it. Null if
/// it isn't on screen
fn PixelOffViewOf(self: *const EditorProgram, engine_context: *EngineContext, camera: Player, window_pixel: Vec2(f32)) ?Vec2(f32) {
    const quad = self.ViewportQuadOf(engine_context, camera) orelse return null;
    const ui_view = self.EditorUIView(engine_context, window_pixel) orelse return null;
    return Viewports.ViewPixelOnRay(quad, ui_view.Ray, ui_view.CameraView, .Unbounded);
}

/// The viewport quad in the editor's own UI that shows `camera`'s view, null if none does
fn ViewportQuadOf(self: *const EditorProgram, engine_context: *EngineContext, camera: Player) ?Entity {
    const world = &engine_context.mEditorWorld;
    const entity_ids = world.GetEntityGroup(engine_context.ProgramScratch(), .{ .Component = DisplayComponent }) catch return null;
    for (entity_ids.items) |entity_id| {
        const entity = world.GetEntity(entity_id);
        const shows = entity.GetComponent(DisplayComponent).?.mPlayer;
        if (shows.mID == camera.mID and shows.mManager == camera.mManager and entity.GetComponent(EntitySceneComponent).?.mScene.mID == self.mEditorUIScene.mID) return entity;
    }
    return null;
}

fn IsEditorCamera(self: *const EditorProgram, camera: Player) bool {
    return camera.mID == self.mEditorViewportPlayer.mID and camera.mManager == self.mEditorViewportPlayer.mManager;
}

pub fn IsEditorUICamera(self: *const EditorProgram, camera: Player) bool {
    return camera.mID == self.mEditorUIPlayer.mID and camera.mManager == self.mEditorUIPlayer.mManager;
}

/// The ray through a pixel of a camera's view and the camera it was drawn with, the same ones the renderer used
fn PointerViewOf(_: *EditorProgram, engine_context: *EngineContext, camera: Player, pixel: Vec2(f32)) ?PointerSystem.View {
    const render_view = camera.GetRenderView() orelse return null;
    return .{
        .Ray = Renderer.CameraView.PixelRay(render_view.mTransform, render_view.mView, pixel),
        .CameraView = Renderer.CameraView.FromViewpoint(render_view.mTransform, render_view.mView, engine_context.mAppWindow.GetDisplayScale()),
    };
}

/// What a camera's ray hits in `world_type`, among the scenes that camera's view shows, so it lands on what was drawn
fn CastInView(self: *EditorProgram, engine_context: *EngineContext, camera: Player, world_type: EngineContext.WorldType, pointer_view: PointerSystem.View) !?RayCast.RayHit {
    const world = switch (world_type) {
        .Game => &engine_context.mGameWorld,
        .Editor => &engine_context.mEditorWorld,
        .Simulate => &engine_context.mSimulateWorld,
    };
    const view_scenes = try self.ViewScenesFor(engine_context.ProgramScratch(), camera, world);
    return try RayCast.CastRay(engine_context, world, pointer_view.Ray, pointer_view.CameraView, view_scenes, .{});
}

/// What is under a pixel of a view
fn CastAtView(self: *EditorProgram, engine_context: *EngineContext, view: ViewUnderMouse) !?RayCast.RayHit {
    const pointer_view = self.PointerViewOf(engine_context, view.Camera, view.Pixel) orelse return null;
    return try self.CastInView(engine_context, view.Camera, view.World, pointer_view);
}

/// Selects what was clicked in the editor camera's view: the main object owning the shape under the mouse, or nothing if
/// the click missed everything. A click outside it is left alone, the play view's too: that view is the game's, where a
/// click is the player's (a click control, a button), not a pick
fn OnViewportClick(self: *EditorProgram, engine_context: *EngineContext, click_position: Vec2(f32)) !void {
    const view = try self.ViewUnder(engine_context, click_position) orelse return;
    if (!self.IsEditorCamera(view.Camera)) return;
    const hit = try self.CastAtView(engine_context, view);
    const selected: ?Entity = if (hit) |h| h.Entity.GetMainObject() else null;

    try engine_context.mEditorEventManager.Insert(engine_context.Keep(), .EndOfFrame, .{
        .SelectObjectEvent = .{ .mObject = if (selected) |entity| .{ .entity = entity } else null },
    });
}

/// Opens the template in a window of its own, or brings its window forward if it is already open. Takes over the
/// event's reference on the handle
fn OpenTmpl(self: *EditorProgram, engine_context: *EngineContext, tmpl: AssetHandle) !void {
    var handle = tmpl;
    for (self.mTmplEditPanels.items) |panel| {
        if (panel.IsTmpl(handle)) {
            handle.ReleaseAsset();
            try panel.BringForward(engine_context);
            return;
        }
    }

    const panel = TmplEditPanel.Open(engine_context, handle, self.mEditorViewportScene, self.mEditorUIScene) catch |err| {
        handle.ReleaseAsset();
        return err;
    };
    try self.mTmplEditPanels.append(engine_context.ProgramKeep(), panel);
    //without one its edits just aren't recorded
    self.mHistories.AddTmpl(panel.HistoryRoot()) catch |err| {
        std.log.err("The template window has no undo history: {s}", .{@errorName(err)});
    };
}

/// Saves and takes away the template windows that were closed, then updates the open ones
fn UpdateTmplEditPanels(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::UpdateTmplEditPanels", @src());
    defer zone.Deinit();
    var i: usize = 0;
    while (i < self.mTmplEditPanels.items.len) {
        const panel = &self.mTmplEditPanels.items[i];
        if (panel.IsOpen()) {
            try panel.Update(engine_context);
            i += 1;
            continue;
        }
        //the name is the template object's, which is still there until the end of the frame, but read before closing
        const name = try engine_context.ProgramScratch().dupe(u8, panel.Name());
        panel.Close(engine_context) catch |err| {
            //nothing is lost: the window opens again with the edits still in it
            std.log.err("Failed to save template, so its window stays open: {s}", .{@errorName(err)});
            try self.mSaveNotice.Show(engine_context, "Failed to save {s}", .{name});
            try panel.BringForward(engine_context);
            i += 1;
            continue;
        };
        try self.mSaveNotice.Show(engine_context, "Saved {s}", .{name});
        self.mHistories.DropTmpl(engine_context, panel.HistoryRoot());
        _ = self.mTmplEditPanels.orderedRemove(i);
    }
}

/// Saves the object as a template named after it in the content browser's current folder, overwriting a file with that
/// name, and deletes the object: the file is the template now (see Core.MakeTmpl). Undoable: undo brings the object
/// back and parks the file in the root's undo folder (TmplFile), with the file it wrote over put back
fn MakeTmpl(self: *EditorProgram, engine_context: *EngineContext, object: anytype) !void {
    const T = @TypeOf(object);
    const scratch = engine_context.ProgramScratch();
    const extension = std.mem.span(Serializer.FileExtension(T));
    const abs_path = try std.fmt.allocPrint(scratch, "{s}/{s}{s}", .{ self.mContentBrowserPanel.CurrentPath(), object.GetName(), extension });
    //the content browser shows folders inside the project or the engine's assets
    const path_type = self.mContentBrowserPanel.CurrentPathType();
    const rel_path = engine_context.mAssetManager.GetRelPath(abs_path, path_type);

    const target = Histories.TargetFor(engine_context, object) orelse return object.MakeTmpl(engine_context, rel_path, path_type);
    const keep_allocator = target.mBuffer.mKeep;
    const undo_dir = switch (path_type) {
        .Prj, .Eng => try engine_context.mAssetManager.GetAbsPath(scratch, Histories.TmplFile.UNDO_FOLDER, path_type),
        .Abs, .Gen => try std.fs.path.join(scratch, &.{ std.fs.path.dirname(abs_path) orelse ".", Histories.TmplFile.UNDO_FOLDER }),
    };
    var file: ?Histories.TmplFile = try Histories.TmplFile.Prepare(engine_context, keep_allocator, abs_path, undo_dir);
    defer if (file) |*left| left.Abandon(engine_context, keep_allocator);
    const name = Histories.StepName(engine_context, "Make Template", object);
    try Histories.RecordTmpl(engine_context, target, name, &file, T.MakeTmpl, .{ object, engine_context, rel_path, path_type });
}

fn OnWindowClose(_: *EditorProgram, engine_context: *EngineContext) bool {
    //a failed save is logged rather than keeping the editor open, which could leave no way to close it
    engine_context.mProject.Save(engine_context) catch |err| {
        std.log.err("Failed to save the project before closing: {}", .{err});
    };
    engine_context.mIsRunning = false;
    return false;
}

/// What the worlds asked for this frame, see WorldEventData. No else, so a new world event has to be given an arm here
pub fn OnWorldEvent(editor_program: *anyopaque, engine_context: *EngineContext, event: *const WorldEvent) anyerror!EventResult {
    const self: *EditorProgram = @ptrCast(@alignCast(editor_program));

    switch (event.*) {
        .Default => {},
        //the game being played quitting stops play. Only from the simulate world while playing: the state change
        //toggles, so stopping when not playing would start it. Clearing the simulate world from inside its own
        //events is fine, its loop sees the list empty and a second quit this frame goes with it
        .QuitGame => |e| if (self.mEditorState == .Play and e.mWorld == &engine_context.mSimulateWorld) {
            try self.OnChangeEditorStateEvent(engine_context);
        },
        //dispatched synchronously, never queued, see OnEvent
        .SceneLoaded => {},
    }
    return .Continue;
}

/// What the panels asked the editor to do this frame
pub fn OnEditorEvent(editor_program: *anyopaque, engine_context: *EngineContext, event: *const EditorEvent) anyerror!EventResult {
    const zone = Tracy.ZoneInit("EditorProgram::OnEditorEvent", @src());
    defer zone.Deinit();
    const self: *EditorProgram = @ptrCast(@alignCast(editor_program));
    switch (event.*) {
        .SelectObjectEvent => |e| self.mSelectedObj = e.mObject,
        .MakeTmplEvent => |e| switch (e.mObject) {
            inline else => |object| {
                //a copy of its name: making the template deletes the object, and its name with it
                const name = try engine_context.ProgramScratch().dupe(u8, object.GetName());
                const saved = self.MakeTmpl(engine_context, object);
                try self.NoticeSave(engine_context, name, saved);
            },
        },
        .OpenTmplEvent => |e| self.OpenTmpl(engine_context, e.mTmpl) catch |err| {
            //a file that can't be opened as a template shouldn't take the editor down with it
            std.log.err("Failed to open template: {s}", .{@errorName(err)});
        },
        .OpenUVEditorEvent => |e| try self.mUVEditorPanel.Open(engine_context, e.mEntity),
        .DefaultEvent => {},
    }
    return .Continue;
}

pub fn OnKeyboardPressedEvent(self: *EditorProgram, engine_context: *EngineContext, e: WindowEventData.KeyboardPressedEvent) !bool {
    const ui_manager = &engine_context.mUIManager;
    const key_taker = try engine_context.mSystems.RunSystem(UIManager.FindKeyTaker, engine_context, .{ ui_manager, e._InputCode });
    const editor_taker: ?UIManager.KeyTaker = if (key_taker) |taker| (if (taker.World == &engine_context.mEditorWorld) taker else null) else null;
    const game_taker = if (editor_taker == null) key_taker else null;

    //the game has the keyboard: every key is its, but the one that takes it back
    if (self.mEditorState == .Play and self.mGameHasKeys) {
        if (engine_context.mPlayKeyboard.IsTakeBack(e._InputCode, &engine_context.mInputManager)) {
            if (e._Repeat == 0) {
                _ = try self.OnGameButton(engine_context, .{ .Key = e._InputCode }, true, .None);
                self.TakeBackKeys(engine_context);
            }
            return true;
        }
        try self.GameKeyPressed(engine_context, e, game_taker);
        return true;
    }

    //the editor's own UI is over everything in the window, so when it takes a key (a text input with the keyboard, the
    //top popup's Escape) the game never hears it
    if (editor_taker) |taker| {
        //held for the game's modifiers all the same, but pressing none of its ports
        if (e._Repeat == 0) _ = try self.OnGameButton(engine_context, .{ .Key = e._InputCode }, true, .None);
        try ui_manager.OnKeyTaken(engine_context, taker, e);
        return true;
    }

    const mods = EditorShortcuts.Mods.Held(&engine_context.mInputManager);

    //an item's letter picks it while the Add menu is open
    if (self.mEditorState == .Stop and std.meta.eql(mods, EditorShortcuts.Mods{}) and self.mAddMenu.IsOpen(engine_context)) {
        if (self.mAddMenu.KeyItem(e._InputCode)) |item| {
            if (e._Repeat == 0) {
                try WidgetActions.ClosePopups(engine_context);
                try self.RunAddItem(engine_context, item);
            }
            return true;
        }
    }

    //an editor shortcut is the editor's alone: the game never hears it, the key only held for the game's modifiers as
    //one the editor's UI took is. Once per press, not again while the key repeats
    const place = EditorShortcuts.Place{
        .Stopped = self.mEditorState == .Stop,
        .OverEditing = self.IsPointerOverEditing(engine_context),
        .Flying = engine_context.mInputManager.mEditorCamera.Flying,
    };
    if (EditorShortcuts.Find(e._InputCode, mods, place)) |command| {
        if (e._Repeat == 0) {
            _ = try self.OnGameButton(engine_context, .{ .Key = e._InputCode }, true, .None);
            try self.RunShortcut(engine_context, command);
        }
        return true;
    }

    if (self.mEditorState == .Play) try self.GameKeyPressed(engine_context, e, game_taker);
    return true;
}

/// A key for the game being played: its action ports, then its UI (`taker`, the game's UI taking the key, if it does):
/// when that takes the key it does at its own scene's turn, so only the ports in the scenes above hear it, and a link
/// of theirs handing back .Handled keeps it from the UI too. A key held down repeating is the same press
fn GameKeyPressed(self: *EditorProgram, engine_context: *EngineContext, e: WindowEventData.KeyboardPressedEvent, taker: ?UIManager.KeyTaker) !void {
    var result: ScriptsProcessor.ScriptResult = .Continue;
    if (e._Repeat == 0) result = try self.OnGameButton(engine_context, .{ .Key = e._InputCode }, true, ActionInput.KeyReach(taker, &engine_context.mSimulateWorld));
    if (taker) |game_taker| {
        if (result == .Continue) try engine_context.mUIManager.OnKeyTaken(engine_context, game_taker, e);
    }
}

/// The game being played gets the keyboard and mouse: every key but the take-back combo, and the editor camera stops
/// listening. The notice says how to get them back
fn GiveGameKeys(self: *EditorProgram, engine_context: *EngineContext) !void {
    if (self.mGameHasKeys or self.mEditorState != .Play) return;
    self.mGameHasKeys = true;
    engine_context.mInputManager.mEditorCamera.Off = true;
    var buffer: [ControlInput.SHOWN_LEN]u8 = undefined;
    try self.mSaveNotice.Show(engine_context, "Game has the keyboard: {s} to get it back", .{engine_context.mPlayKeyboard.mTakeBack.ShownText(&buffer)});
}

/// The editor has the keyboard and mouse again: the game only gets letters, Space and Escape, and the mouse is free even
/// while the game asks for it locked
fn TakeBackKeys(self: *EditorProgram, engine_context: *EngineContext) void {
    self.mGameHasKeys = false;
    engine_context.mInputManager.mEditorCamera.Off = false;
}

/// After the game's scripts of a pass: whether they asked for the mouse locked (InputManager.RequestRelativeMouse). The
/// editor's own scripts run after them, so an ask by then is the game's. While the editor has the keyboard the ask is
/// dropped, keeping the mouse free for the editor
fn NoteGameMouseLock(self: *EditorProgram, engine_context: *EngineContext) void {
    const input = &engine_context.mInputManager;
    if (!input.mRelativeMouseRequested) return;
    self.mGameLocksMouse = true;
    if (!self.mGameHasKeys) input.mRelativeMouseRequested = false;
}

/// What an editor shortcut (EditorShortcuts) does: what its menu item does, for the ones that have one
fn RunShortcut(self: *EditorProgram, engine_context: *EngineContext, command: EditorShortcuts.Command) !void {
    switch (command) {
        .PlayStop => try self.RunMenuAction(engine_context, .PlayStop),
        .TogglePause => try self.RunMenuAction(engine_context, .TogglePause),
        //works however hard the heatmap makes the menus to read
        .NextHeatmap => engine_context.mRenderer.mHeatmap = Renderer.HeatMetric.Next(engine_context.mRenderer.mHeatmap),
        .DumpBVH => self.mDumpBVH = true,
        .ToggleShowColliders => try self.RunMenuAction(engine_context, .ToggleShowColliders),
        .ToggleShowCameraViews => try self.RunMenuAction(engine_context, .ToggleShowCameraViews),
        .ToggleShowGameScreen => try self.RunMenuAction(engine_context, .ToggleShowGameScreen),
        .ToggleProfiler => try self.RunMenuAction(engine_context, .{ .TogglePanel = .Profiler }),
        //the handles over the selected entity, only shown while stopped
        .HandlesOff => self.SetHandleMode(null),
        .HandlesMove => self.SetHandleMode(.Move),
        .HandlesRotate => self.SetHandleMode(.Rotate),
        .HandlesScale => self.SetHandleMode(.Scale),
        .Undo => try self.RunMenuAction(engine_context, .Undo),
        .Redo => try self.RunMenuAction(engine_context, .Redo),
        .Save => try self.RunMenuAction(engine_context, .Save),
        .SaveAs => try self.RunMenuAction(engine_context, .SaveAs),
        .SaveProjectSettings => try self.RunMenuAction(engine_context, .SaveProjectSettings),
        .Delete => try self.DeleteSelected(engine_context),
        .Duplicate => try self.DuplicateSelected(engine_context),
        .Deselect => self.mSelectedObj = null,
        .AddMenu => try self.mAddMenu.Open(engine_context, self.mSelectedObj, self.mWorkingScene),
        .FrameSelected => self.FrameView(engine_context, false),
        .FrameAll => self.FrameView(engine_context, true),
        //the Components panel shown in its tab, and its Name field given the keyboard once it is built for the selection
        .Rename => if (self.mSelectedObj != null) {
            if (!self.mComponentsPanel.IsOpen()) try self.mComponentsPanel.Toggle(engine_context);
            try EditorShell.ShowPage(engine_context, self.mShell.mComponentsPage);
            self.mRenameWanted = true;
        },
    }
}

/// Makes what an Add menu item asks for, for the selected object (or in the scene last worked in, with nothing
/// selected), as the hierarchy rows' menus do, and selects it. One undo step ("New Child of Player")
fn RunAddItem(self: *EditorProgram, engine_context: *EngineContext, item: AddMenu.Item) !void {
    const selected = if (self.mSelectedObj) |object| (if (object.IsActive()) object else null) else null;
    const on: ?SelectedObject = switch (item) {
        .NewEntity => if (selected) |object| object else if (self.mWorkingScene) |scene| (if (scene.IsActive()) SelectedObject{ .scene_layer = scene } else null) else null,
        else => selected,
    };
    const verb = switch (item) {
        .NewChild => "New Child of",
        .NewEntity => "New Entity in",
        .NewAction => "New Action on",
        .NewControl => "New Control on",
    };
    const name = if (on) |object| Histories.StepName(engine_context, verb, object) else verb;
    const made = try Histories.Record(engine_context, on, name, MakeAddItem, .{ self, engine_context, item, selected });
    if (made) |object| self.mSelectedObj = object;
}

// what RunAddItem makes, null for nothing
fn MakeAddItem(self: *EditorProgram, engine_context: *EngineContext, item: AddMenu.Item, selected: ?SelectedObject) !?SelectedObject {
    return switch (item) {
        .NewChild => if (selected) |object| switch (object) {
            .entity => |entity| .{ .entity = try entity.CreateChild(engine_context, .Entity, Entity.DefaultConfig) },
            else => null,
        } else null,
        .NewEntity => scene: {
            const scene = if (selected) |object| switch (object) {
                .scene_layer => |scene| scene,
                else => break :scene null,
            } else self.mWorkingScene orelse break :scene null;
            if (!scene.IsActive()) break :scene null;
            break :scene .{ .entity = try scene.CreateEntity(engine_context, Entity.DefaultConfig) };
        },
        .NewAction => if (selected) |object| switch (object) {
            inline else => |o, tag| @unionInit(SelectedObject, @tagName(tag), try HierarchyParts.NewAction(engine_context, o)),
        } else null,
        .NewControl => if (selected) |object| switch (object) {
            .player => |player| .{ .player = try HierarchyParts.NewControl(engine_context, player) },
            else => null,
        } else null,
    };
}

/// Keeps the scene the selection is in, or is, as the scene last worked in
fn NoteWorkingScene(self: *EditorProgram) void {
    const selected = self.mSelectedObj orelse return;
    if (!selected.IsActive()) return;
    switch (selected) {
        .entity => |entity| self.mWorkingScene = entity.GetComponent(EntitySceneComponent).?.mScene,
        .scene_layer => |scene| self.mWorkingScene = scene,
        else => {},
    }
}

/// Whether the mouse is over the viewport or a hierarchy panel, where the editing shortcuts work
fn IsPointerOverEditing(self: *const EditorProgram, engine_context: *EngineContext) bool {
    for (engine_context.mPointerSystem.mHovered.items) |entity| {
        if (self.mShell.IsEditingArea(entity)) return true;
    }
    return false;
}

/// The history Ctrl+Z and the Edit menu work on: the template window last pressed in, or else the main editor's. None
/// while playing, when what is changed is the copy being played, which no history knows
fn UndoTarget(self: *EditorProgram, engine_context: *EngineContext) ?Histories.Target {
    if (self.mEditorState != .Stop) return null;
    if (self.mUndoWindow) |window| {
        for (self.mTmplEditPanels.items) |panel| {
            if (panel.mWindow.Eq(window)) return self.mHistories.Tmpl(engine_context, panel.HistoryRoot()) orelse break;
        }
    }
    return self.mHistories.Main(engine_context);
}

/// The window of the template window the pointer is over, null when it is over none
fn TmplWindowUnderPointer(self: *const EditorProgram, engine_context: *EngineContext) ?Entity {
    for (self.mTmplEditPanels.items) |panel| {
        if (panel.IsOpen() and self.IsPointerOver(engine_context, panel.mWindow)) return panel.mWindow;
    }
    return null;
}

/// Deletes the selected object, as its hierarchy row's Delete does, and selects nothing. One undo step
fn DeleteSelected(self: *EditorProgram, engine_context: *EngineContext) !void {
    const selected = self.mSelectedObj orelse return;
    self.mSelectedObj = null;
    if (!selected.IsActive()) return;
    switch (selected) {
        inline else => |object| try Histories.Record(engine_context, object, Histories.StepName(engine_context, "Delete", object), @TypeOf(object).Delete, .{ object, engine_context }),
    }
}

/// A copy of the selected object next to it, under the same parent, as its hierarchy row's Duplicate makes, which is
/// selected in its place. One undo step
fn DuplicateSelected(self: *EditorProgram, engine_context: *EngineContext) !void {
    const selected = self.mSelectedObj orelse return;
    if (!selected.IsActive()) return;
    self.mSelectedObj = switch (selected) {
        inline else => |object, tag| @unionInit(SelectedObject, @tagName(tag), try Histories.Record(engine_context, object, Histories.StepName(engine_context, "Duplicate", object), @TypeOf(object).Duplicate, .{ object, engine_context })),
    };
}

/// A key or mouse button going down or up, for the game being played: its action ports (ActionInput.OnButton, whose
/// result it hands back). Nothing while stopped
fn OnGameButton(self: *EditorProgram, engine_context: *EngineContext, button: ActionInput.Button, down: bool, reach: ActionInput.Reach) !ScriptsProcessor.ScriptResult {
    if (self.mEditorState != .Play) return .Continue;
    return try engine_context.mSystems.RunSystem(ActionInput.OnButton, engine_context, .{ &engine_context.mSimulateWorld, button, down, reach });
}

/// Asks for a theme file and makes it the editor's theme, for this session: how the editor looks, not the game (a
/// game's UI names its own theme files, see StyleComponent). A file in the open project is kept by the project's path,
/// one in the engine's folder by the engine's, anything else by its whole path
fn PickTheme(_: *EditorProgram, engine_context: *EngineContext) !void {
    const abs_path = try engine_context.mFileDialogs.OpenFile(engine_context.ProgramScratch(), ".imtheme");
    if (abs_path.len == 0) return;

    const asset_manager = &engine_context.mAssetManager;
    const theme = try asset_manager.GetAssetHandle(engine_context, .{ .File = asset_manager.FileSourceOf(abs_path) });
    engine_context.mUIManager.SetTheme(engine_context, theme);
}

pub fn OnChangeEditorStateEvent(self: *EditorProgram, engine_context: *EngineContext) !void {
    //play copies the whole game world and stop frees the simulate one, so this is the play button hitch
    const zone = Tracy.ZoneInit("EditorProgram::OnChangeEditorStateEvent", @src());
    defer zone.Deinit();

    if (self.mEditorState == .Play) {
        self.mEditorState = .Stop;
        self.mActiveWorld = &engine_context.mGameWorld;
        self.mActiveWorldType = .Game;
        //what the pointer was over and holding, what had the keyboard and the open popups are in the world that's
        //about to go
        engine_context.mPointerSystem.Reset();
        engine_context.mUIManager.Reset(engine_context);
        self.mPointerCamera = null;
        //the editor has the keyboard and mouse again, for the next play too
        self.TakeBackKeys(engine_context);
        //a scene of the world that's about to go
        self.mWorkingScene = null;
        self.mGameLocksMouse = false;
        self.mGameLockedMouseBefore = false;
        engine_context.mSimulateWorld.clearAndFree(engine_context, .All);
    } else {
        //pressed again while it waits to start: not after all
        if (self.mPlayWhenLoaded) {
            self.mPlayWhenLoaded = false;
            return try self.mSaveNotice.Show(engine_context, "Not playing", .{});
        }
        try self.StartPlay(engine_context);
    }
}

/// Starts playing the project's world, once everything it uses is loaded: a game started before would have things missing,
/// and stop each time it needed a script that isn't compiled. If something isn't yet, that is started, and this is tried
/// again as it comes in (StartPlayWhenLoaded)
fn StartPlay(self: *EditorProgram, engine_context: *EngineContext) !void {
    self.mPlayWhenLoaded = false;
    //only start when the run player can actually be drawn, otherwise play shows nothing
    const run_player = self.mRunPlayer orelse return;
    if (run_player.GetRenderView() == null) return;

    //the scenes its scripts can open too, unlike a built game, whose scripts are compiled already
    const progress = try AssetsUsed.Load(engine_context, &engine_context.mGameWorld, .{ .mObjectFiles = true });
    const num_loading = engine_context.mAssetManager.NumLoading();
    if (!progress.IsDone() or num_loading != 0) {
        self.mPlayWhenLoaded = true;
        return try self.mSaveNotice.Show(engine_context, "Loading {d} file{s}, then it plays", .{ num_loading, if (num_loading == 1) "" else "s" });
    }

    try engine_context.mGameWorld.Copy(engine_context, &engine_context.mSimulateWorld);
    self.mActiveWorld = &engine_context.mSimulateWorld;
    self.mActiveWorldType = .Simulate;
    self.mEditorState = .Play;
    //the game starting, the same as in a built game (GameProgram): its game contexts' start scripts set up its rules, then
    //its scenes' start scripts set it up
    _ = try ScriptsProcessor.RunScript(GameContext, OnGameStartScript, .Simulate, engine_context, .{});
    _ = try ScriptsProcessor.RunScript(Scene, OnSceneStartScript, .Simulate, engine_context, .{});
}

/// Once a frame, with the presses that start playing: tries again (StartPlay) if it is waiting and something has loaded
fn StartPlayWhenLoaded(self: *EditorProgram, engine_context: *EngineContext) !void {
    if (!self.mPlayWhenLoaded) return;
    const asset_manager = &engine_context.mAssetManager;
    if (asset_manager.NumLoading() != 0 and !asset_manager.AnyLoadEnded()) return;
    try self.StartPlay(engine_context);
}

/// Pauses the game being played, or goes on with it: the same Game clock pause its own scripts set (WorldClocks), so
/// what goes by the Unscaled clock (input, a pause menu's timers) keeps going, and the game can unpause it. Nothing while
/// stopped: Play starts a fresh world, unpaused
fn TogglePause(self: *EditorProgram, engine_context: *EngineContext) void {
    if (self.mEditorState != .Play) return;
    const clocks = &engine_context.mSimulateWorld.mClocks;
    clocks.SetPaused(!clocks.IsPaused());
}

fn RenderRenderTargets(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::RenderRenderTargets", @src());
    defer zone.Deinit();

    if (!self.mShowPlayPreview) {
        if (self.mEditorState == .Play) {
            try self.RenderWorldTarget(engine_context, .ViewportPanel);
        } else {
            try self.RenderEditorTarget(engine_context);
        }
    } else {
        try self.RenderEditorTarget(engine_context);
        try self.RenderWorldTarget(engine_context, .PlayPanel);
    }
    //the template windows' previews, sized to their panes as the editor UI's camera sees them
    if (self.EditorUIView(engine_context, .{ .x = 0, .y = 0 })) |ui_view| {
        for (self.mTmplEditPanels.items) |*panel| try panel.RenderPreview(engine_context, ui_view.CameraView);
    }
}

/// Puts the editor's state on the menu bar's items: which panels are shown, what can't be done right now, and the
/// players the play preview can follow
fn UpdateMenuBar(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::UpdateMenuBar", @src());
    defer zone.Deinit();
    var shown = std.EnumArray(EditorMenuBar.Panel, bool).initFill(false);
    shown.set(.AssetHandles, self.mAssetHandlesPanel.IsOpen());
    shown.set(.AudioBuses, self.mAudioBusesPanel.IsOpen());
    shown.set(.Components, self.mComponentsPanel.IsOpen());
    shown.set(.ContentBrowser, self.mContentBrowserPanel.IsOpen());
    shown.set(.Scripts, self.mScriptsPanel.IsOpen());
    shown.set(.Profiler, self.mProfilerPanel.IsOpen());
    shown.set(.PickingDebug, self.mPickingDebugPanel.IsOpen());
    shown.set(.UIElement, self.mUIElementPanel.IsOpen());
    shown.set(.Viewport, self.mShowViewport);

    //only the players the preview can actually draw
    var players: std.ArrayList(Player) = .empty;
    const player_group = try engine_context.mGameWorld.GetPlayerGroup(engine_context.ProgramScratch(), .{ .Component = PossessComponent });
    for (player_group.items) |player_id| {
        const player = engine_context.mGameWorld.GetPlayer(player_id);
        if (player.GetRenderView() != null) try players.append(engine_context.ProgramScratch(), player);
    }

    try self.mMenuBar.Update(engine_context, .{
        .Shown = shown,
        .ProjectOpen = engine_context.mProject.IsOpen(),
        .CollisionLayersShown = self.mCollisionLayersPanel.IsOpen(),
        .LightChannelsShown = self.mLightChannelsPanel.IsOpen(),
        .ProjectSettingsShown = self.mProjectSettingsPanel.IsOpen(),
        .Exporting = self.mGameExport.IsRunning(),
        .Selected = if (self.mSelectedObj) |selected_object| selected_object.Kind() else null,
        .AnyModified = try AnyModified(engine_context),
        //while playing, what is changed is the copy being played, which the history doesn't know
        .ToUndo = if (self.UndoTarget(engine_context)) |target| (if (target.mBuffer.ToUndo()) |step| step.mName else null) else null,
        .ToRedo = if (self.UndoTarget(engine_context)) |target| (if (target.mBuffer.ToRedo()) |step| step.mName else null) else null,
        //stopping is always allowed, starting needs a run player that can be drawn, and waits for everything to be loaded
        .CanPlayStop = self.mEditorState == .Play or (if (self.mRunPlayer) |run_player| run_player.GetRenderView() != null else false),
        .NumLoading = engine_context.mAssetManager.NumLoading(),
        .Playing = self.mEditorState == .Play,
        .Paused = engine_context.mSimulateWorld.mClocks.IsPaused(),
        .PlayPreview = self.mShowPlayPreview,
        .VSync = engine_context.mRenderer.mPresentMode == .VSync,
        .Heatmap = engine_context.mRenderer.mHeatmap,
        .ShowColliders = engine_context.mRenderer.mShowColliders,
        .ShowCameraViews = engine_context.mRenderer.mShowCameraViews,
        .ShowGameScreen = self.mShowGameScreen,
        .Players = players.items,
        .Following = self.mRunPlayer,
    });
}

/// Saves the file the selected object is kept in: an entity's is its scene's, a scene, player or game context is its own.
/// `as` asks for the file, otherwise it goes over the one it was last saved to or loaded from (asking the first time).
/// With nothing selected the save notice says so: the menu items are greyed out then, but the keys still get here
fn SaveSelected(self: *EditorProgram, engine_context: *EngineContext, as: bool) !void {
    const selected_object = self.mSelectedObj orelse return try self.mSaveNotice.Show(engine_context, "Select something to save", .{});
    switch (selected_object) {
        .entity => |entity| try self.SaveObject(engine_context, entity.GetComponent(EntitySceneComponent).?.mScene, as),
        inline else => |object| try self.SaveObject(engine_context, object, as),
    }
}

/// Saves every scene, player and game context with changes not saved yet, each as Save does (asking for a file for one
/// never saved), and says in the save notice how it went
fn SaveAll(self: *EditorProgram, engine_context: *EngineContext) !void {
    const scratch = engine_context.ProgramScratch();
    var saved: usize = 0;
    var failed: ?[]const u8 = null;
    inline for (.{ Scene, Player, GameContext }) |obj_t| {
        for (try Histories.Modified(obj_t, engine_context, scratch)) |object| {
            const name = try scratch.dupe(u8, object.GetName());
            if (engine_context.mGameWorld.Save(engine_context, object)) {
                saved += 1;
            } else |err| switch (err) {
                error.SaveCancelled => {},
                else => {
                    std.log.err("Failed to save {s}: {s}", .{ name, @errorName(err) });
                    failed = name;
                },
            }
        }
    }
    if (failed) |name| return try self.mSaveNotice.Show(engine_context, "Failed to save {s}", .{name});
    if (saved == 0) return try self.mSaveNotice.Show(engine_context, "Nothing to save", .{});
    try self.mSaveNotice.Show(engine_context, "Saved {d} file{s}", .{ saved, if (saved == 1) "" else "s" });
}

// whether Save All has anything to save
fn AnyModified(engine_context: *EngineContext) !bool {
    inline for (.{ Scene, Player, GameContext }) |obj_t| {
        if ((try Histories.Modified(obj_t, engine_context, engine_context.ProgramScratch())).len > 0) return true;
    }
    return false;
}

fn SaveObject(self: *EditorProgram, engine_context: *EngineContext, object: anytype, as: bool) !void {
    const saved = if (as) engine_context.mGameWorld.SaveAs(engine_context, object) else engine_context.mGameWorld.Save(engine_context, object);
    try self.NoticeSave(engine_context, object.GetName(), saved);
}

/// Says in the save notice how saving the thing called `name` went: saved, or failed, which is logged too. A save
/// cancelled in its file dialog wrote nothing and says nothing
fn NoticeSave(self: *EditorProgram, engine_context: *EngineContext, name: []const u8, saved: anyerror!void) !void {
    saved catch |err| switch (err) {
        error.SaveCancelled => return,
        else => {
            std.log.err("Failed to save {s}: {s}", .{ name, @errorName(err) });
            return try self.mSaveNotice.Show(engine_context, "Failed to save {s}", .{name});
        },
    };
    try self.mSaveNotice.Show(engine_context, "Saved {s}", .{name});
}

/// Project > Export Game...: asks for the folder the game goes in, then starts building the game there from the project's
/// saved files, and says so. With no project open, or one export already running, does nothing (the item is greyed out
/// then)
fn StartGameExport(self: *EditorProgram, engine_context: *EngineContext) !void {
    const project = &engine_context.mProject;
    if (!project.IsOpen() or self.mGameExport.IsRunning()) return;

    //the folder picked last time, or before any the project's zig-out, where `zig build game` puts it on its own
    const scratch = engine_context.ProgramScratch();
    const last_folder = self.mGameExport.mFolder.items;
    const default_folder = if (last_folder.len > 0) last_folder else try project.GetAbsPath(scratch, "zig-out");
    const folder = try engine_context.mFileDialogs.OpenFolder(scratch, default_folder);
    if (folder.len == 0) return;

    const problem = GameExport.CheckFolder(scratch, engine_context.Io(), project, folder) catch |err| {
        std.log.err("couldn't look in {s} before exporting the game there: {s}", .{ folder, @errorName(err) });
        return try self.mSaveNotice.Show(engine_context, "Couldn't look in that folder, see the log", .{});
    };
    if (problem) |why| {
        std.log.warn("didn't export the game: {s}", .{why});
        return try self.mSaveNotice.Show(engine_context, "Can't export there: {s}", .{why});
    }

    self.mGameExport.Start(engine_context, project, folder) catch |err| {
        std.log.err("couldn't start zig build game to export the game: {s}", .{@errorName(err)});
        return try self.mSaveNotice.Show(engine_context, "Couldn't start the game export, see the log", .{});
    };
    try self.mSaveNotice.Show(engine_context, "Exporting the game from its saved files...", .{});
}

/// Once a loop: says in the notice how a game export went once it has finished
fn PollGameExport(self: *EditorProgram, engine_context: *EngineContext) !void {
    const outcome = self.mGameExport.Poll(engine_context) orelse return;
    switch (outcome) {
        .Exported => {
            std.log.info("exported the game to {s}", .{self.mGameExport.mOutPath.items});
            try self.mSaveNotice.Show(engine_context, "Exported the game to {s}", .{self.mGameExport.mOutPath.items});
        },
        .Failed => |code| {
            if (code) |exit_code| {
                std.log.err("exporting the game failed: zig build game exited with code {d}", .{exit_code});
            } else {
                std.log.err("exporting the game failed", .{});
            }
            try self.mSaveNotice.Show(engine_context, "Exporting the game failed, see the log", .{});
        },
    }
}

/// Does what a menu bar item was picked for
/// Only for ZLS to see what the project's scripts import, so a project without them still opens and runs
fn WriteProjectBuildFiles(engine_context: *EngineContext) void {
    engine_context.mProject.WriteBuildFiles(engine_context) catch |err| {
        std.log.warn("couldn't write the project's build files, so ZLS won't know what its scripts import: {s}", .{@errorName(err)});
    };
}

fn RunMenuAction(self: *EditorProgram, engine_context: *EngineContext, action: EditorMenuBar.Action) !void {
    const zone = Tracy.ZoneInit("EditorProgram::RunMenuAction", @src());
    defer zone.Deinit();
    const keep_allocator = engine_context.Keep();
    switch (action) {
        .NewGameScene => _ = try engine_context.mGameWorld.NewScene(engine_context, .GameLayer, Scene.DefaultConfig),
        .NewOverlayScene => _ = try engine_context.mGameWorld.NewScene(engine_context, .OverlayLayer, Scene.DefaultConfig),
        .OpenScene => {
            const abs_path = try engine_context.mFileDialogs.OpenFile(engine_context.ProgramScratch(), ".imsc");
            if (abs_path.len > 0) {
                const source = engine_context.mAssetManager.FileSourceOf(abs_path);
                _ = try engine_context.mGameWorld.Load(Scene, engine_context, source.rel_path, source.path_type);
            }
        },
        .Undo => if (self.UndoTarget(engine_context)) |target| {
            _ = try Histories.Undo(engine_context, target);
        },
        .Redo => if (self.UndoTarget(engine_context)) |target| {
            _ = try Histories.Redo(engine_context, target);
        },
        .Save => try self.SaveSelected(engine_context, false),
        .SaveAs => try self.SaveSelected(engine_context, true),
        .SaveAll => try self.SaveAll(engine_context),
        .ExportEntity => if (self.mSelectedObj) |selected_object| switch (selected_object) {
            .entity => |entity| {
                const saved = engine_context.mGameWorld.SaveAs(engine_context, entity);
                try self.NoticeSave(engine_context, entity.GetName(), saved);
            },
            else => {},
        },
        .NewProject => {
            const abs_path = try engine_context.mFileDialogs.OpenFolder(engine_context.ProgramScratch(), null);
            if (abs_path.len > 0) {
                try engine_context.mProject.New(engine_context, abs_path);
                //what the steps were about belongs to the project left
                self.mHistories.ClearMain(engine_context);
                WriteProjectBuildFiles(engine_context);
                try self.mContentBrowserPanel.SetRoot(engine_context, engine_context.mProject.GetPath());
            }
        },
        .OpenProject => {
            const abs_path = try engine_context.mFileDialogs.OpenFile(engine_context.ProgramScratch(), ".imprj");
            if (abs_path.len > 0) {
                try engine_context.mProject.Open(engine_context, abs_path);
                self.mHistories.ClearMain(engine_context);
                WriteProjectBuildFiles(engine_context);
                try self.mContentBrowserPanel.SetRoot(engine_context, engine_context.mProject.GetPath());
            }
        },
        .ToggleCollisionLayers => try self.mCollisionLayersPanel.Toggle(engine_context),
        .ToggleLightChannels => try self.mLightChannelsPanel.Toggle(engine_context),
        .SaveProjectSettings => if (engine_context.mProject.IsOpen()) try self.NoticeSave(engine_context, "project settings", engine_context.mProject.Save(engine_context)),
        .ToggleProjectSettings => try self.mProjectSettingsPanel.Toggle(engine_context),
        .ExportGame => try self.StartGameExport(engine_context),
        .Exit => try engine_context.mSystemEventManager.Insert(keep_allocator, .WindowEvent, .{
            .WindowClose = .{ ._Window = &engine_context.mAppWindow },
        }),
        .TogglePanel => |panel| switch (panel) {
            .AssetHandles => try self.mAssetHandlesPanel.Toggle(engine_context),
            .AudioBuses => try self.mAudioBusesPanel.Toggle(engine_context),
            .Components => try self.mComponentsPanel.Toggle(engine_context),
            .ContentBrowser => try self.mContentBrowserPanel.Toggle(engine_context),
            .Scripts => try self.mScriptsPanel.Toggle(engine_context),
            .Profiler => try self.mProfilerPanel.Toggle(engine_context),
            .PickingDebug => try self.mPickingDebugPanel.Toggle(engine_context),
            .UIElement => try self.mUIElementPanel.Toggle(engine_context),
            .Viewport => self.mShowViewport = !self.mShowViewport,
        },
        .PickTheme => try self.PickTheme(engine_context),
        .PlayStop => try self.OnChangeEditorStateEvent(engine_context),
        .TogglePause => self.TogglePause(engine_context),
        .TogglePlayPreview => self.mShowPlayPreview = !self.mShowPlayPreview,
        //made at the start of the next pass, between frames, wherever in this one it was asked for
        .ToggleVSync => try engine_context.mSystemEventManager.Insert(keep_allocator, .FrameStart, .{
            .PresentMode = .{ ._Mode = if (engine_context.mRenderer.mPresentMode == .VSync) .Off else .VSync },
        }),
        .SetHeatmap => |metric| engine_context.mRenderer.mHeatmap = metric,
        .ToggleShowColliders => engine_context.mRenderer.mShowColliders = !engine_context.mRenderer.mShowColliders,
        .ToggleShowCameraViews => engine_context.mRenderer.mShowCameraViews = !engine_context.mRenderer.mShowCameraViews,
        .ToggleShowGameScreen => self.mShowGameScreen = !self.mShowGameScreen,
        .FollowPlayer => |player| {
            const already = if (self.mRunPlayer) |run_player| run_player.mID == player.mID else false;
            self.mRunPlayer = if (already) null else player;
        },
    }
}

/// Before layout, which sizes what it sets: the play preview shown or not, the menu bar's items showing the editor's
/// state, and a viewport quad in the viewport area for each view it shows, placed by the view's area rect: the editor
/// camera, or while playing in it, every player's view
/// How often the game's memory is set against the target platform's budgets
const BUDGET_CHECK_SECONDS: f32 = 0.25;
/// How often the engine's baseline a game recorded is read again, so a game run while the editor is open is picked up
const BASELINE_READ_SECONDS: f32 = 2;

/// Every BUDGET_CHECK_SECONDS, the game's memory (its parts, with the world being played while playing, and the engine's
/// recorded baseline) against the target platform's budgets, which warns when one is gone over
fn CheckBudgets(self: *EditorProgram, engine_context: *EngineContext) !void {
    const platforms = &engine_context.mTargetPlatforms;
    self.mSinceBaselineRead += engine_context.mDT;
    if (self.mSinceBaselineRead >= BASELINE_READ_SECONDS) {
        self.mSinceBaselineRead = 0;
        platforms.RefreshBaseline(engine_context);
    }
    self.mSinceBudgetCheck += engine_context.mDT;
    if (self.mSinceBudgetCheck < BUDGET_CHECK_SECONDS) return;
    self.mSinceBudgetCheck = 0;
    const game_world = if (self.mEditorState == .Play) &engine_context.mSimulateWorld else &engine_context.mGameWorld;
    var usage = platforms.EditorUsage(try GameMemory.MeasureParts(engine_context, game_world));
    //the renders into the game world's targets are the game's
    usage.Scratch = platforms.ScratchUsageOf(engine_context, engine_context.WorldTag(game_world));
    platforms.Check(usage);
}

fn UpdateShell(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::UpdateShell", @src());
    defer zone.Deinit();
    try self.mShell.ShowPlayPreview(engine_context, self.mShowPlayPreview);
    self.NoteWorkingScene();
    try self.UpdateMenuBar(engine_context);
    try self.CheckBudgets(engine_context);
    try self.mProfilerPanel.Update(engine_context, &Profiler.gMain);
    try self.mAssetHandlesPanel.Update(engine_context);
    try self.mAudioBusesPanel.Update(engine_context);
    try self.mCollisionLayersPanel.Update(engine_context);
    try self.mLightChannelsPanel.Update(engine_context);
    try self.mProjectSettingsPanel.Update(engine_context);
    try self.mUIElementPanel.Update(engine_context, self.mSelectedObj);
    try self.mUVEditorPanel.Update(engine_context);
    try self.mScriptsPanel.Update(engine_context, self.mSelectedObj);
    try self.mComponentsPanel.Update(engine_context, self.mSelectedObj);
    if (self.mRenameWanted) {
        self.mRenameWanted = false;
        _ = try self.mComponentsPanel.FocusName(engine_context);
    }
    //the world being edited: the game's, or its copy while playing
    try self.mScenePanel.Update(engine_context, self.mActiveWorld, self.mSelectedObj);
    try self.mEntityPanel.Update(engine_context, self.mActiveWorld, self.mSelectedObj);
    try self.mPlayerPanel.Update(engine_context, self.mActiveWorld, self.mSelectedObj);
    try self.mGameContextPanel.Update(engine_context, self.mActiveWorld, self.mSelectedObj);
    try self.UpdateTmplEditPanels(engine_context);
    try self.mContentBrowserPanel.Update(engine_context);
    //before this frame's views are drawn, so it reads last frame's view rects the way input picking will
    try self.mPickingDebugPanel.Update(engine_context, self);

    //the viewport shows the editor camera, or the game's players while playing with the play preview off. The play
    //preview shows the run player while stopped, and the game's players while playing
    const scratch_allocator = engine_context.ProgramScratch();
    var viewport_views: std.ArrayList(PlacedView) = .empty;
    //the game's cameras keep the game's screen shape when it has black bars, as they will in the game's window
    const bars_shape: ?f32 = if (engine_context.mScreenFit.mExtraSpace == .BlackBars) engine_context.mScreenFit.Aspect() else null;
    if (self.mEditorState == .Play and !self.mShowPlayPreview) {
        for ((try self.GetViewportViews(scratch_allocator, .ViewportPanel)).items) |view| {
            try viewport_views.append(scratch_allocator, .{ .Player = view.mPlayer, .Area = view.mView.mAreaRect, .Shape = bars_shape });
        }
    } else {
        try viewport_views.append(scratch_allocator, .{ .Player = self.mEditorViewportPlayer, .Area = self.mEditorViewportEntity.GetComponent(ViewComponent).?.mAreaRect });
    }
    try SyncViewQuads(engine_context, self.mShell.mViewportArea, &self.mViewportQuads, viewport_views.items, self.mShowViewport, "Viewport");

    var play_views: std.ArrayList(PlacedView) = .empty;
    if (self.mShowPlayPreview) {
        for ((try self.GetViewportViews(scratch_allocator, .PlayPanel)).items) |view| {
            try play_views.append(scratch_allocator, .{ .Player = view.mPlayer, .Area = view.mView.mAreaRect, .Shape = bars_shape });
        }
    }
    try SyncViewQuads(engine_context, self.mShell.mPlayArea, &self.mPlayQuads, play_views.items, self.mShowPlayPreview, "Play View");

    //the editor camera's HUD on the game's screen, outlined, rather than fitted to the viewport's own shape
    const screen_shape = self.GameScreenShape(engine_context);
    self.mEditorViewportEntity.GetComponentMut(ViewComponent).?.SetScreenShape(screen_shape);
    try self.SyncScreenFrame(engine_context, screen_shape);

    //the views of the game outlined while it has the keyboard, so which of the two has it always shows
    const outlined = self.mEditorState == .Play and self.mGameHasKeys;
    for (self.mPlayQuads.items) |quad| SetOutline(quad, outlined);
    for (self.mViewportQuads.items) |quad| SetOutline(quad, outlined and !self.mShowPlayPreview);
}

/// The shape (width over height) of the game's screen the editor camera lays its HUD out for and outlines
/// (mScreenFrame): the play preview's first view while it shows one, so the two lay the HUD out the same, otherwise the
/// game's screen shape (ScreenFit)
pub fn GameScreenShape(self: *const EditorProgram, engine_context: *EngineContext) f32 {
    if (self.mShowPlayPreview) {
        for (self.mPlayQuads.items) |quad| {
            const player = quad.GetComponent(DisplayComponent).?.mPlayer;
            if (!player.IsActive()) continue;
            const view = (player.GetRenderView() orelse continue).mView;
            if (view.mViewportWidth == 0 or view.mViewportHeight == 0) continue;
            return @as(f32, @floatFromInt(view.mViewportWidth)) / @as(f32, @floatFromInt(view.mViewportHeight));
        }
    }
    return engine_context.mScreenFit.Aspect();
}

/// The game screen's outline: light grey, a pixel wide
const SCREEN_FRAME_COLOR = Vec4(f32){ .x = 0.75, .y = 0.75, .z = 0.75, .w = 0.8 };
const SCREEN_FRAME_WIDTH: f32 = 1;

/// Puts the game screen's outline (mScreenFrame) over the editor camera's viewport quad: the biggest `shape` that fits
/// in it, centered. Hidden while the editor camera isn't shown, or Show Game Screen is off
fn SyncScreenFrame(self: *EditorProgram, engine_context: *EngineContext, shape: f32) !void {
    const quad = self.ViewportQuadOf(engine_context, self.mEditorViewportPlayer);
    const shown = self.mShowGameScreen and self.mShowViewport and quad != null;
    if (self.mScreenFrame == null) {
        if (!shown) return;
        const frame = try self.mShell.mViewportArea.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
        try frame.SetName(engine_context, "Game Screen");
        var surface = SurfaceComponent{ .mBorderWidth = SCREEN_FRAME_WIDTH, .mBorderColor = SCREEN_FRAME_COLOR };
        surface.mTexOptions.mColor.w = 0;
        try Widgets.AddQuad(engine_context, frame, .{}, surface);
        _ = try frame.AddComponent(engine_context, LayoutComponent{});
        //in front of the viewport quads, which are at its depth
        try frame.SetTranslation(engine_context, .{ .x = 0, .y = 0, .z = Widgets.DEPTH_STEP });
        self.mScreenFrame = frame;
    }
    const frame = self.mScreenFrame.?;
    frame.GetComponentMut(SurfaceComponent).?.mShouldRender = shown;
    if (!shown) return;

    //where SyncViewQuads just put the quad
    const item = quad.?.GetComponent(LayoutComponent).?;
    const width = switch (item.mWidth) {
        .Fixed => |w| w,
        else => return,
    };
    const height = switch (item.mHeight) {
        .Fixed => |h| h,
        else => return,
    };
    const corner = switch (item.mPlacement) {
        .Anchored => |anchoring| anchoring.Offset,
        .Flow => return,
    };
    const placed = ScreenFit.Place(shape, 1, width, height);
    try SetLayout(engine_context, frame, .{
        .mWidth = .{ .Fixed = shape * placed.Scale },
        .mHeight = .{ .Fixed = placed.Scale },
        .mPlacement = .{ .Anchored = TopLeftAt(corner.x + placed.X, -corner.y + placed.Y) },
    });
}

/// How wide the outline round a view of the game is while it has the keyboard, in the editor UI's units, and its color
const GAME_KEYS_OUTLINE_WIDTH: f32 = 3;
const GAME_KEYS_OUTLINE_COLOR = Vec4(f32){ .x = 1.0, .y = 0.6, .z = 0.1, .w = 1 };

fn SetOutline(quad: Entity, outlined: bool) void {
    const surface = quad.GetComponentMut(SurfaceComponent) orelse return;
    surface.mBorderWidth = if (outlined) GAME_KEYS_OUTLINE_WIDTH else 0;
    if (outlined) surface.mBorderColor = GAME_KEYS_OUTLINE_COLOR;
}

/// A view to show, and the part of its area its viewpoint's area rect asks for (x, y, width, height, 0 to 1)
pub const PlacedView = struct {
    Player: Player,
    Area: Vec4(f32),
    /// A shape (width over height) to keep, centered in its part of the area as big as fits with the panel showing
    /// around it: the game's screen shape for a game camera when the game has black bars (ScreenFit). Null fills its part
    Shape: ?f32 = null,
};

/// `area` shown or hidden, and a viewport quad in it for each of `views` (made or deleted to match), each the share of
/// the area it was last laid out at that its area rect asks for, or the view's shape centered in it: split screen views
/// side by side
pub fn SyncViewQuads(engine_context: *EngineContext, area: Entity, quads: *std.ArrayList(Entity), views: []const PlacedView, shown: bool, name: []const u8) !void {
    const area_item = area.GetComponentMut(LayoutComponent).?;
    if (area_item.mCollapsed == shown) {
        area_item.mCollapsed = !shown;
        try area.MarkLayoutDirty(engine_context);
    }
    const area_width = area_item.mComputedSize.x;
    const area_height = area_item.mComputedSize.y;

    while (quads.items.len < views.len) {
        const quad = try area.CreateChild(engine_context, .Entity, Entity.DefaultConfig);
        try quad.SetName(engine_context, name);
        try Widgets.AddQuad(engine_context, quad, .{}, .{});
        _ = try quad.AddComponent(engine_context, DisplayComponent{});
        _ = try quad.AddComponent(engine_context, LayoutComponent{});
        try quads.append(engine_context.ProgramKeep(), quad);
    }
    while (quads.items.len > views.len) {
        try quads.pop().?.Delete(engine_context);
    }

    for (views, quads.items) |view, quad| {
        quad.GetComponentMut(DisplayComponent).?.mPlayer = view.Player;
        var x = view.Area.x * area_width;
        var y = view.Area.y * area_height;
        var width = view.Area.z * area_width;
        var height = view.Area.w * area_height;
        if (view.Shape) |shape| {
            const placed = ScreenFit.Place(shape, 1, width, height);
            x += placed.X;
            y += placed.Y;
            width = shape * placed.Scale;
            height = placed.Scale;
        }
        try SetLayout(engine_context, quad, .{
            .mWidth = .{ .Fixed = width },
            .mHeight = .{ .Fixed = height },
            .mPlacement = .{ .Anchored = TopLeftAt(x, y) },
        });
    }
}

/// Pinned by its top left corner to its parent's top left corner, `right` and `down` from it
fn TopLeftAt(right: f32, down: f32) Layout.Anchoring {
    return .{ .Anchor = .{ .x = -1, .y = 1 }, .Pivot = .{ .x = -1, .y = 1 }, .Offset = .{ .x = right, .y = -down } };
}

/// Sets an entity's size, placement and whether it is collapsed, and asks for layout only if that changed it
fn SetLayout(engine_context: *EngineContext, entity: Entity, wanted: struct { mWidth: Layout.Sizing, mHeight: Layout.Sizing, mPlacement: Layout.Placement, mCollapsed: bool = false }) !void {
    const item = entity.GetComponentMut(LayoutComponent).?;
    var updated = item.*;
    updated.mWidth = wanted.mWidth;
    updated.mHeight = wanted.mHeight;
    updated.mPlacement = wanted.mPlacement;
    updated.mCollapsed = wanted.mCollapsed;
    if (std.meta.eql(updated, item.*)) return;
    item.* = updated;
    try entity.MarkLayoutDirty(engine_context);
}

/// Draws the editor UI scene at the window's size and puts it in the window
fn RenderEditorUI(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::RenderEditorUI", @src());
    defer zone.Deinit();
    const render_component = self.mEditorUIPlayer.GetComponentMut(ScreenComponent).?;
    const transform_component = self.mEditorUIEntity.GetComponent(TransformComponent).?;
    const viewpoint_component = self.mEditorUIEntity.GetComponentMut(ViewComponent).?;

    const width = engine_context.mAppWindow.GetWidth();
    const height = engine_context.mAppWindow.GetHeight();
    //a minimized window has nothing to draw into
    if (width < 1 or height < 1) return;
    viewpoint_component.SetViewportSize(width, height, 1);
    try render_component.mTarget.Resize(engine_context, engine_context.WorldTag(self.mEditorUIPlayer.mManager), width, height);
    if (!render_component.mTarget.IsCreated()) return;

    //F7's dump is of this render, the editor UI's, not whichever overlay pass comes first
    engine_context.mRenderer.mDumpOverlayBVH = self.mDumpBVH;
    self.mDumpBVH = false;
    try engine_context.mRenderer.RenderScene(
        .EditorUI,
        self.mEditorUIScene,
        &engine_context.mEngineStats.EditorWorldStats.mRenderStats,
        engine_context,
        Renderer.BuildPushConstants(transform_component, viewpoint_component),
        Renderer.CameraView.FromViewpoint(transform_component, viewpoint_component, engine_context.mAppWindow.GetDisplayScale()),
        &render_component.mTarget,
        .Overlay,
    );
    engine_context.mRenderer.mBackend.Present(&render_component.mTarget);
}

fn RenderEditorTarget(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::RenderEditorTarget", @src());
    defer zone.Deinit();
    const render_component = self.mEditorViewportPlayer.GetComponentMut(ScreenComponent).?;
    const transform_component = self.mEditorViewportEntity.GetComponent(TransformComponent).?;
    const viewpoint_component = self.mEditorViewportEntity.GetComponent(ViewComponent).?;

    //the size its viewport quad covers
    if (!self.mShowViewport) return;
    const quad = self.ViewportQuadOf(engine_context, self.mEditorViewportPlayer) orelse return;
    const ui_view = self.EditorUIView(engine_context, .{ .x = 0, .y = 0 }) orelse return;
    try Viewports.FitPlayerToQuad(engine_context, quad, ui_view.CameraView, null);
    if (!render_component.mTarget.IsCreated()) return;
    try engine_context.mRenderer.RenderWorld(
        .SceneView,
        self.mActiveWorld,
        try self.ViewScenesFor(engine_context.ProgramScratch(), self.mEditorViewportPlayer, self.mActiveWorld),
        self.ActiveRenderStats(engine_context),
        engine_context,
        Renderer.BuildPushConstants(transform_component, viewpoint_component),
        Renderer.CameraView.FromViewpoint(transform_component, viewpoint_component, engine_context.mAppWindow.GetDisplayScale()),
        &render_component.mTarget,
        .OverlayGame,
    );
    if (self.HandlesEntity()) |entity| {
        if (self.HandlesOf(engine_context, entity)) |handles| {
            engine_context.mRenderer.DrawTransformHandles(&render_component.mTarget, &handles.Uniform);
        }
    }
}

/// The editor camera's view as the move handles are placed in it (TransformGizmo.View), sized for this frame
fn HandlesView(self: *const EditorProgram, engine_context: *EngineContext) TransformGizmo.View {
    const transform = self.mEditorViewportEntity.GetComponent(TransformComponent).?;
    const viewpoint = self.mEditorViewportEntity.GetComponent(ViewComponent).?;
    return .{
        .Pose = .{ .Position = transform.GetWorldPosition(), .Rotation = transform.GetWorldRotation() },
        .Params = viewpoint.GetRayParams(),
        .Width = @floatFromInt(viewpoint.mViewportWidth),
        .Height = @floatFromInt(viewpoint.mViewportHeight),
        .DisplayScale = engine_context.mAppWindow.GetDisplayScale(),
    };
}

/// Shows `mode`'s handles, none for null, ending any drag of the ones shown before
fn SetHandleMode(self: *EditorProgram, mode: ?TransformGizmo.Mode) void {
    self.mHandleMode = mode;
    self.mHandleDrag = null;
    self.mHoveredPart = null;
}

/// The entity the handles are over, null when there are none: nothing selected or not an entity, in Play, one with no
/// transform, or none wanted (Q)
fn HandlesEntity(self: *const EditorProgram) ?Entity {
    if (self.mEditorState != .Stop) return null;
    if (self.mHandleMode == null) return null;
    const selected = self.mSelectedObj orelse return null;
    const entity = switch (selected) {
        .entity => |e| e,
        else => return null,
    };
    if (entity.mManager != self.mActiveWorld or !entity.IsActive()) return null;
    if (!entity.HasComponent(TransformComponent)) return null;
    return entity;
}

/// Where `entity`'s handles start and which way they point in the world (TransformGizmo.Frame): a game layer entity's
/// along the world's axes, an overlay entity's placed by the active world's canvas as the editor camera sees it, which
/// is also returned, since a drag needs it to turn world moves back into canvas units. The scale and rotate handles' are
/// turned by the entity's own rotation as well
fn HandlesFrame(self: *const EditorProgram, engine_context: *EngineContext, entity: Entity) struct { Frame: TransformGizmo.Frame, Canvas: ?OverlayCanvas.CanvasTransform } {
    const transform_component = entity.GetComponent(TransformComponent).?;
    const position = transform_component.GetWorldPosition();
    const own = transform_component.GetWorldRotation();
    const on_own_axes = (self.mHandleMode orelse TransformGizmo.Mode.Move).OnOwnAxes();
    if (entity.GetLayer() == .GameLayer) {
        const frame = TransformGizmo.Frame.World(position);
        return .{ .Frame = if (on_own_axes) frame.Turned(own) else frame, .Canvas = null };
    }
    const transform = self.mEditorViewportEntity.GetComponent(TransformComponent).?;
    const viewpoint = self.mEditorViewportEntity.GetComponent(ViewComponent).?;
    const camera_view = Renderer.CameraView.FromViewpoint(transform, viewpoint, engine_context.mAppWindow.GetDisplayScale());
    //the one canvas every overlay of the world is drawn on (Renderer.Fill)
    const canvas = ShapeGeometry.WorldCanvas(self.mActiveWorld, camera_view);
    const frame = TransformGizmo.Frame.Canvas(position, canvas);
    return .{ .Frame = if (on_own_axes) frame.Turned(own) else frame, .Canvas = canvas };
}

/// The handles over `entity` (HandlesEntity) in the editor camera's view as it is now: the one dragged or under the
/// mouse lightened, and only the z arrow for one layout stacks, which puts its x and y back. One it pins has them all, as
/// they move it from where it's pinned (LayoutSystem.MovePinned). Layout leaves the scale and
/// rotation alone, so the scale handles and rings are all there
fn HandlesOf(self: *const EditorProgram, engine_context: *EngineContext, entity: Entity) ?TransformGizmo.Handles {
    const mode = self.mHandleMode orelse return null;
    var options = TransformGizmo.Options{
        .Mode = mode,
        .Highlight = if (self.mHandleDrag) |drag| drag.Part() else self.mHoveredPart,
    };
    if (self.mHandleDrag) |drag| switch (drag.Kind) {
        .Scale => |scale| options.Stretch = scale.Drag.Stretch(scale.Factor),
        .Move, .Rotate => {},
    };
    if (entity.GetLayer() == .OverlayLayer) options.Axes = TransformGizmo.OverlayAxes(mode);
    //so one layout stacks in an overlay has no arrows
    if (mode == .Move and LayoutSystem.IsPlacedByLayout(entity) and LayoutSystem.PinOffset(entity) == null) options.Axes = options.Axes.intersectWith(.initOne(.Z));
    return TransformGizmo.HandlesFor(self.HandlesFrame(engine_context, entity).Frame, self.HandlesView(engine_context), options);
}

/// The editor camera's ray through a window point: only where its viewport shows, with nothing of the editor UI over it
/// (.OnView), or anywhere, off the viewport's edges too (.Unbounded), for a drag that has left it
fn EditorCameraRayAt(self: *EditorProgram, engine_context: *EngineContext, window_pixel: Vec2(f32), bounds: enum { OnView, Unbounded }) !?CameraRay.Ray {
    const pixel = switch (bounds) {
        .OnView => blk: {
            const view = try self.ViewUnder(engine_context, window_pixel) orelse return null;
            if (!self.IsEditorCamera(view.Camera)) return null;
            break :blk view.Pixel;
        },
        .Unbounded => self.PixelOffViewOf(engine_context, self.mEditorViewportPlayer, window_pixel) orelse return null,
    };
    const pointer_view = self.PointerViewOf(engine_context, self.mEditorViewportPlayer, pixel) orelse return null;
    return pointer_view.Ray;
}

/// A left press: on one of the handles it grabs that handle, and the click it may become selects nothing. Alt or Space
/// held is the editor camera turning or sliding, not a grab
fn OnHandlePress(self: *EditorProgram, engine_context: *EngineContext) !void {
    self.mPressOnHandle = false;
    self.mHandleDrag = null;
    if (IsCameraHeld(engine_context)) return;
    const entity = self.HandlesEntity() orelse return;
    const handles = self.HandlesOf(engine_context, entity) orelse return;
    const ray = try self.EditorCameraRayAt(engine_context, engine_context.mInputManager.GetMousePosition(), .OnView) orelse return;
    const part = handles.PartAt(ray) orelse return;
    self.mPressOnHandle = true;
    const transform = entity.GetComponent(TransformComponent).?;
    const frame = self.HandlesFrame(engine_context, entity);
    //a handle pointing almost straight at the camera is still pressed on, but can't be dragged along
    switch (self.mHandleMode orelse return) {
        .Move => {
            const drag = TransformGizmo.Drag.Start(part.AxisOf() orelse return, frame.Frame, ray) orelse return;
            self.mHandleDrag = .{ .Entity = entity, .Kind = .{ .Move = .{ .Drag = drag, .StartLocal = transform.GetTranslation(), .StartOffset = LayoutSystem.PinOffset(entity), .Canvas = frame.Canvas } } };
        },
        .Scale => {
            const drag = TransformGizmo.ScaleDrag.Start(part, frame.Frame, self.HandlesView(engine_context), ray) orelse return;
            self.mHandleDrag = .{ .Entity = entity, .Kind = .{ .Scale = .{ .Drag = drag, .StartScale = transform.GetScale() } } };
        },
        .Rotate => {
            const drag = TransformGizmo.RotateDrag.Start(part.AxisOf() orelse return, frame.Frame, self.HandlesView(engine_context), ray) orelse return;
            self.mHandleDrag = .{ .Entity = entity, .Kind = .{ .Rotate = .{ .Drag = drag, .StartRotation = transform.GetRotation() } } };
        },
    }
}

/// Once a frame, after the input events: the arrow being dragged moves its entity along its axis to follow the mouse,
/// turned into the entity's own translation (Entity.WorldMoveToLocal), or its offset if layout pins it, the scale handle being dragged scales it
/// (TransformGizmo.ScaleDrag), and the ring being dragged turns it (TransformGizmo.RotateDrag). Otherwise the handle
/// under the mouse is found, to draw it lightened
fn UpdateTransformHandles(self: *EditorProgram, engine_context: *EngineContext) !void {
    const zone = Tracy.ZoneInit("EditorProgram::UpdateTransformHandles", @src());
    defer zone.Deinit();
    const mouse = engine_context.mInputManager.GetMousePosition();

    if (self.mHandleDrag) |*drag| {
        //the selection changed, Play started, or the entity is gone: the drag is over
        const entity = self.HandlesEntity() orelse {
            self.mHandleDrag = null;
            return;
        };
        if (!entity.Eq(drag.Entity)) {
            self.mHandleDrag = null;
            return;
        }
        const ray = try self.EditorCameraRayAt(engine_context, mouse, .Unbounded) orelse return;
        const transform = entity.GetComponent(TransformComponent).?;
        switch (drag.Kind) {
            .Move => |move_drag| {
                const world_move = move_drag.Drag.WorldMove(ray) orelse return;
                //an overlay entity's place, and its parents', are in canvas units
                const move = if (move_drag.Canvas) |canvas| TransformGizmo.CanvasMove(canvas, world_move) else world_move;
                const local_move = entity.WorldMoveToLocal(move);
                const local = move_drag.StartLocal.AddVec(local_move);
                if (move_drag.StartOffset) |start_offset| {
                    //not pinned any more: there is no offset left to drag
                    const current = LayoutSystem.PinOffset(entity) orelse return;
                    const offset = start_offset.AddVec(.{ .x = local_move.x, .y = local_move.y });
                    if (std.meta.eql(current, offset) and transform.GetTranslation().z == local.z) return;
                    try Histories.RecordDrag(engine_context, entity, Histories.StepName(engine_context, "Move", entity), LayoutSystem.MovePinned, .{ entity, engine_context, offset, local.z });
                    return;
                }
                if (!std.meta.eql(transform.GetTranslation(), local)) try Histories.RecordDrag(engine_context, entity, Histories.StepName(engine_context, "Move", entity), Entity.SetTranslation, .{ entity, engine_context, local });
            },
            .Scale => |*scale_drag| {
                scale_drag.Factor = scale_drag.Drag.Factor(ray) orelse return;
                const scale = scale_drag.Drag.Scaled(scale_drag.StartScale, scale_drag.Factor);
                if (!std.meta.eql(transform.GetScale(), scale)) try Histories.RecordDrag(engine_context, entity, Histories.StepName(engine_context, "Scale", entity), Entity.SetScale, .{ entity, engine_context, scale });
            },
            .Rotate => |rotate_drag| {
                const angle = rotate_drag.Drag.Angle(ray) orelse return;
                const rotation = rotate_drag.Drag.Rotated(rotate_drag.StartRotation, angle);
                if (!std.meta.eql(transform.GetRotation(), rotation)) try Histories.RecordDrag(engine_context, entity, Histories.StepName(engine_context, "Rotate", entity), Entity.SetRotation, .{ entity, engine_context, rotation });
            },
        }
        return;
    }

    self.mHoveredPart = null;
    const entity = self.HandlesEntity() orelse return;
    const handles = self.HandlesOf(engine_context, entity) orelse return;
    const ray = try self.EditorCameraRayAt(engine_context, mouse, .OnView) orelse return;
    self.mHoveredPart = handles.PartAt(ray);
}

fn RenderWorldTarget(self: *EditorProgram, engine_context: *EngineContext, viewport_type: ViewportType) !void {
    const zone = Tracy.ZoneInit("EditorProgram::RenderWorldTarget", @src());
    defer zone.Deinit();

    const scratch_allocator = engine_context.ProgramScratch();

    const views = try self.GetViewportViews(scratch_allocator, viewport_type);

    for (views.items) |view| {
        const render_component = view.mScreen;
        const transform_component = view.mTransform;
        const viewpoint_component = view.mView;

        //each view is the size of the viewport quad showing it, the viewport's or the play preview's
        if (viewport_type == .ViewportPanel and !self.mShowViewport) return;
        const quad = self.ViewportQuadOf(engine_context, view.mPlayer) orelse continue;
        const ui_view = self.EditorUIView(engine_context, .{ .x = 0, .y = 0 }) orelse continue;
        //the game's cameras: the whole of the game's screen shape shows, as it will in the game's window
        try Viewports.FitPlayerToQuad(engine_context, quad, ui_view.CameraView, engine_context.mScreenFit);
        if (!render_component.mTarget.IsCreated()) continue;
        try engine_context.mRenderer.RenderWorld(
            if (viewport_type == .ViewportPanel) .Viewport else .Play,
            self.mActiveWorld,
            try self.ViewScenesFor(scratch_allocator, view.mPlayer, self.mActiveWorld),
            self.ActiveRenderStats(engine_context),
            engine_context,
            Renderer.BuildPushConstants(transform_component, viewpoint_component),
            Renderer.CameraView.FromViewpoint(transform_component, viewpoint_component, engine_context.mAppWindow.GetDisplayScale()),
            &render_component.mTarget,
            .OverlayGame,
        );
    }
}

/// Where the renderer puts what it drew of the active world, for the stats panel
fn ActiveRenderStats(self: *EditorProgram, engine_context: *EngineContext) *RenderStats {
    return switch (self.mActiveWorldType) {
        .Game => &engine_context.mEngineStats.GameWorldStats.mRenderStats,
        .Editor => &engine_context.mEngineStats.EditorWorldStats.mRenderStats,
        .Simulate => &engine_context.mEngineStats.SimulateWorldStats.mRenderStats,
    };
}

/// Which scenes a view shows: the whole game layer of `world`, and the overlays its camera sees. The editor camera
/// sees every overlay in the world it looks at, so HUDs can be seen and edited; a player sees only its own
/// (Player.GetOverlayScenes). Rendering, click picking and the Picking Debug panel all ask this, so what can be
/// clicked in a view is always what was drawn in it. Only valid for this frame
pub fn ViewScenesFor(self: *const EditorProgram, scratch_allocator: std.mem.Allocator, camera: Player, world: *WorldManager) !Renderer.ViewScenes {
    const is_editor_camera = camera.mID == self.mEditorViewportPlayer.mID and camera.mManager == self.mEditorViewportPlayer.mManager;
    const overlay_scenes = if (is_editor_camera)
        try world.GetSceneGroup(scratch_allocator, .{ .Component = OverlayLayerTag })
    else
        try camera.GetOverlayScenes(scratch_allocator);
    return .{ .Overlays = overlay_scenes.items };
}

/// The player views a world viewport draws, each already checked by Player.GetRenderView so the
/// render loops never have to trust a component is there. RenderWorldTarget and RenderViewportWorlds
/// must agree on this list, since one renders the textures the other displays. While stopped the
/// play panel is a preview of the selected run player only; otherwise it is every drawable player.
fn GetViewportViews(self: *EditorProgram, scratch_allocator: std.mem.Allocator, viewport_type: ViewportType) !std.ArrayList(Player.RenderView) {
    var views: std.ArrayList(Player.RenderView) = .empty;

    if (self.mEditorState == .Stop and viewport_type == .PlayPanel) {
        if (self.mRunPlayer) |run_player| {
            if (run_player.GetRenderView()) |view| try views.append(scratch_allocator, view);
        }
        return views;
    }

    const world_manager = self.mActiveWorld;
    const player_ids = try world_manager.GetPlayerGroup(scratch_allocator, .{ .Component = PossessComponent });
    for (player_ids.items) |player_id| {
        if (world_manager.GetPlayer(player_id).GetRenderView()) |view| try views.append(scratch_allocator, view);
    }
    return views;
}

