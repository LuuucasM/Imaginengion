//Tests that need the engine module, run by `zig build test-engine`
test {
    _ = @import("Tests/ECS/ECSTests.zig");
    _ = @import("Tests/ECS/SystemsLayerTests.zig");
    _ = @import("Tests/ECS/TransactionTests.zig");
    _ = @import("Tests/Core/JobGroupTests.zig");
    _ = @import("Tests/Core/JobQueueTests.zig");
    _ = @import("Tests/ECSObjects/DeleteTests.zig");
    _ = @import("Tests/ECSManagers/SceneStackTests.zig");
    _ = @import("Tests/Serializer/SerializerTests.zig");
    _ = @import("Tests/ECSComponents/Asset/ObjectAssetTests.zig");
    _ = @import("Tests/ECSComponents/Asset/PendingDeleteTests.zig");
    _ = @import("Tests/ECSComponents/Asset/LoadFailedTests.zig");
    _ = @import("Tests/ECSComponents/Asset/EnumAssetTests.zig");
    _ = @import("Tests/ECSManagers/AssetPathTests.zig");
    _ = @import("Tests/ECSManagers/AsyncLoadTests.zig");
    _ = @import("Tests/ECSManagers/AssetsUsedTests.zig");
    _ = @import("Tests/ECSComponents/EnumComponentTests.zig");
    _ = @import("Tests/ECSComponents/ActionTests.zig");
    _ = @import("Tests/ECSComponents/ControlTests.zig");
    _ = @import("Tests/Animation/SpriteAnimTests.zig");
    _ = @import("Tests/ECSComponents/ScreenTests.zig");
    _ = @import("Tests/ECSObjects/TmplTests.zig");
    _ = @import("Tests/ECSObjects/LayerTagTests.zig");
    _ = @import("Tests/ECSObjects/OverlayTests.zig");
    _ = @import("Tests/ECSObjects/PossessTests.zig");
    _ = @import("Tests/Inputs/ActionInputTests.zig");
    _ = @import("Tests/Inputs/PlayKeyboardTests.zig");
    _ = @import("Tests/Inputs/TickInputTests.zig");
    _ = @import("Tests/ECSObjects/ObjectLinkTests.zig");
    _ = @import("Tests/ECSObjects/GetWorldTests.zig");
    _ = @import("Tests/ECSObjects/MoveBeforeTests.zig");
    _ = @import("Tests/ECSObjects/SetParentTests.zig");
    _ = @import("Tests/ECSObjects/LoadOrGetTests.zig");
    _ = @import("Tests/ECSObjects/ComponentAddedTests.zig");
    _ = @import("Tests/Physics/TransformPassTests.zig");
    _ = @import("Tests/Core/DrawBlendTests.zig");
    _ = @import("Tests/Core/WorldHashTests.zig");
    _ = @import("Tests/Core/TimelineTests.zig");
    _ = @import("Tests/Core/TimelineScriptTests.zig");
    _ = @import("Tests/Core/TimelineTickTests.zig");
    _ = @import("Tests/Core/RadixSortTests.zig");
    _ = @import("Tests/Core/RunLogTests.zig");
    _ = @import("Tests/Physics/BodyTagTests.zig");
    _ = @import("Tests/Physics/CollisionsTests.zig");
    _ = @import("Tests/Physics/SolverTests.zig");
    _ = @import("Tests/Physics/BroadPhaseTests.zig");
    _ = @import("Tests/Physics/ContactOrderTests.zig");
    _ = @import("Tests/ECS/GroupOrderTests.zig");
    _ = @import("Tests/Physics/PauseTests.zig");
    _ = @import("Tests/Physics/RayCastTests.zig");
    _ = @import("Tests/Physics/PhysicsQueriesTests.zig");
    _ = @import("Tests/Physics/PhysicsUtilsTests.zig");
    _ = @import("Tests/Physics/CollisionLayersTests.zig");
    _ = @import("Tests/Physics/CollisionMaskTests.zig");
    _ = @import("Tests/Math/SDFFunctionsTests.zig");
    _ = @import("Tests/Renderer/ViewShapesTests.zig");
    _ = @import("Tests/Renderer/QuadPivotTests.zig");
    _ = @import("Tests/Renderer/WorldRenderTests.zig");
    _ = @import("Tests/Renderer/RayMarcherTests.zig");
    _ = @import("Tests/TextureManager/AtlasSlotsTests.zig");
    _ = @import("Tests/TextureManager/AtlasTexturesTests.zig");
    _ = @import("Tests/Renderer/ShadingBuffersTests.zig");
    _ = @import("Tests/Renderer/SDFProgramTests.zig");
    _ = @import("Tests/UI/LayoutComponentTests.zig");
    _ = @import("Tests/UI/LayoutSystemTests.zig");
    _ = @import("Tests/Pointer/PointerSystemTests.zig");
    _ = @import("Tests/UI/FocusSystemTests.zig");
    _ = @import("Tests/UI/PopupSystemTests.zig");
    _ = @import("Tests/UI/ScrollSystemTests.zig");
    _ = @import("Tests/UI/UIElementTests.zig");
    _ = @import("Tests/UI/UIWorldsTests.zig");
    _ = @import("Tests/UI/StyleSystemTests.zig");
    _ = @import("Tests/Scripts/EventScriptsTests.zig");
    _ = @import("Tests/Scripts/ScriptValuesTests.zig");
    _ = @import("Tests/Scripts/CompilingTests.zig");
    _ = @import("Tests/Scripts/TimerLinkTests.zig");
    _ = @import("Tests/Scripts/CodeTimerScriptTests.zig");
    _ = @import("Tests/Scripts/OnSpawnTests.zig");
    _ = @import("Tests/Scripts/OnSceneStartTests.zig");
    _ = @import("Tests/Scripts/ActionLinkTests.zig");
    _ = @import("Tests/Scripts/FileVariableTests.zig");
    _ = @import("Tests/Scripts/AssetVariableTests.zig");
    _ = @import("Tests/Scripts/DataExportTests.zig");
    _ = @import("Tests/ECSComponents/DataComponentTests.zig");
    _ = @import("Tests/Scripts/ScriptRunTests.zig");
    _ = @import("Tests/Scripts/ScriptRandomTests.zig");
    _ = @import("Tests/Scripts/GameEventsTests.zig");
    _ = @import("Tests/UI/WidgetsTests.zig");
    _ = @import("Tests/UI/NumberFieldSystemTests.zig");
    _ = @import("Tests/UI/TreeMenuTests.zig");
    _ = @import("Tests/UI/ShellWidgetsTests.zig");
    _ = @import("Tests/UI/EditorShellTests.zig");
    _ = @import("Tests/UI/EditorMenuBarTests.zig");
    _ = @import("Tests/UI/InspectorTests.zig");
    _ = @import("Tests/UI/InspectorPiecesTests.zig");
    _ = @import("Tests/UI/ComponentRowsTests.zig");
    _ = @import("Tests/EditorPanels/ProfilerPanelTests.zig");
    _ = @import("Tests/EditorPanels/AddMenuTests.zig");
    _ = @import("Tests/EditorPanels/AudioBusesPanelTests.zig");
    _ = @import("Tests/EditorPanels/ProjectSettingsPanelTests.zig");
    _ = @import("Tests/EditorPanels/UIComponentsPanelTests.zig");
    _ = @import("Tests/UI/RectPickerTests.zig");
    _ = @import("Tests/EditorPanels/UVEditorPanelTests.zig");
    _ = @import("Tests/EditorPanels/ThemeEditorPanelTests.zig");
    _ = @import("Tests/EditorPanels/PickingDebugPanelTests.zig");
    _ = @import("Tests/EditorPanels/ScriptsPanelTests.zig");
    _ = @import("Tests/EditorPanels/ContentBrowserPanelTests.zig");
    _ = @import("Tests/EditorPanels/ComponentsPanelTests.zig");
    _ = @import("Tests/EditorPanels/HierarchyPanelTests.zig");
    _ = @import("Tests/EditorPanels/SceneStackPanelTests.zig");
    _ = @import("Tests/EditorPanels/RowRenameTests.zig");
    _ = @import("Tests/EditorPanels/ReferenceFieldsTests.zig");
    _ = @import("Tests/EditorPanels/TmplPiecesTests.zig");
    _ = @import("Tests/EditorPanels/TmplWindowsTests.zig");
    _ = @import("Tests/EditorPanels/PlayPreviewTests.zig");
    _ = @import("Tests/EditorPanels/AssetHandlesPanelTests.zig");
    _ = @import("Tests/Core/WorldCopyTests.zig");
    _ = @import("Tests/Core/WorldRandomTests.zig");
    _ = @import("Tests/Core/WorldBVHTests.zig");
    _ = @import("Tests/Core/EngineStatsTests.zig");
    _ = @import("Tests/Core/SchedulerTests.zig");
    _ = @import("Tests/Core/TimerTests.zig");
    _ = @import("Tests/Core/TimerComponentTests.zig");
    _ = @import("Tests/Core/CodeTimerTests.zig");
    _ = @import("Tests/Core/ProfilerTests.zig");
    _ = @import("Tests/Core/AllocatorCountsTests.zig");
    _ = @import("Tests/Core/TargetPlatformsTests.zig");
    _ = @import("Tests/Renderer/ScreenFitTests.zig");
    _ = @import("Tests/Renderer/VulkanChoicesTests.zig");
    _ = @import("Tests/Renderer/TLSFTests.zig");
    _ = @import("Tests/Renderer/VulkanMemoryTests.zig");
    _ = @import("Tests/Renderer/VulkanTexturesTests.zig");
    _ = @import("Tests/Renderer/VulkanTimingsTests.zig");
    _ = @import("Tests/Core/GameMemoryTests.zig");
    _ = @import("Tests/Core/ProjectTests.zig");
    _ = @import("Tests/Programs/GameProgramTests.zig");
    _ = @import("Tests/Programs/GameTickTests.zig");
    _ = @import("Tests/Programs/GameStepperTests.zig");
    _ = @import("Tests/Programs/TickRerunTests.zig");
    _ = @import("Tests/Programs/TickHoldTests.zig");
    _ = @import("Tests/Programs/GameStatsTests.zig");
    _ = @import("Tests/Programs/EditorShortcutsTests.zig");
    _ = @import("Tests/Programs/GameExportTests.zig");
    _ = @import("Tests/AudioManager/BusSaveTests.zig");
    _ = @import("Tests/AudioManager/VoiceSourceTests.zig");
    _ = @import("Tests/Undo/HistoryTests.zig");
    _ = @import("Tests/Undo/RecordTests.zig");
    _ = @import("Tests/Undo/ApplyTests.zig");
    _ = @import("Tests/Undo/RandomTests.zig");
    _ = @import("Tests/Undo/OpenTests.zig");
    _ = @import("Tests/Undo/EditTests.zig");
    _ = @import("Tests/Undo/LinkScriptTests.zig");
    _ = @import("Tests/Undo/TmplTests.zig");
    _ = @import("Tests/Undo/ModifiedTests.zig");
}

//Core Stuff -----------------------------------
pub const Application = @import("Core/Application.zig");
pub const EditorProgram = @import("Programs/EditorProgram.zig");
pub const GameProgram = @import("Programs/GameProgram.zig");
pub const EngineContext = @import("Core/EngineContext.zig");
pub const Tracy = @import("Core/Tracy.zig");

//Entity stuff ------------------------------------
pub const Entity = @import("ECSObjects/Entity.zig");
pub const EntityComponents = @import("ECSComponents/EComponents.zig");
/// A sprite animation file (.flip) as read, and Write for making one
pub const SpriteAnimAsset = @import("ECSComponents/Asset/SpriteAnimAsset.zig");
/// Aseprite's sprite sheet .json made into a .flip file's text, and the image the sheet names
pub const AsepriteImport = @import("Animation/AsepriteImport.zig");

//Audio Stuff -----------------------------------------
pub const Voice = @import("ECSObjects/Voice.zig");
pub const Bus = @import("ECSObjects/Bus.zig");

//Scene Stuff -----------------------------------------
pub const SceneLayer = @import("ECSObjects/Scene.zig");
pub const SceneComponents = @import("ECSComponents/SComponents.zig");

//Player and Game Context Stuff ------------------------
pub const Player = @import("ECSObjects/Player.zig");
pub const PlayerComponents = @import("ECSComponents/PComponents.zig");
pub const GameContext = @import("ECSObjects/GameContext.zig");
pub const GCComponents = @import("ECSComponents/GCComponents.zig");

//Script Stuff ----------------------------------------------
pub const ScriptResult = @import("Scripts/ScriptABI.zig").ScriptResult;
//what a script's generated DLL root builds itself from (see build_script.zig)
pub const ScriptABI = @import("Scripts/ScriptABI.zig");
pub const ScriptExport = @import("Scripts/ScriptExport.zig");
//game events: an event file's Phase is a GamePhase (see Scripts/GameEvents.zig)
pub const GamePhase = @import("Scripts/GameEvents.zig").GamePhase;
//a variable naming a template, which Spawn makes copies of: IM.Tmpl(Entity) (see Scripts/Tmpl.zig)
pub const Tmpl = @import("Scripts/Tmpl.zig").Tmpl;
//a variable naming one specific object's file, which Get loads once and keeps: IM.ObjectFile(SceneLayer) (see
//Scripts/ObjectFile.zig)
pub const ObjectFile = @import("Scripts/ObjectFile.zig").ObjectFile;
//variables naming an asset's file used as it is, which PutIn hands to a component's asset field: IM.Texture, IM.Audio
//(see Scripts/AssetVar.zig)
pub const Texture = @import("Scripts/AssetVar.zig").Texture;
pub const Audio = @import("Scripts/AssetVar.zig").Audio;

//Time Stuff ------------------------------------------------
//a world's clocks (world.mClocks) and timers that go by them (see Core/WorldClocks.zig, Core/Timer.zig)
pub const WorldClocks = @import("Core/WorldClocks.zig");
pub const Timer = @import("Core/Timer.zig");
//a script variable that runs one of the script's functions when a timer ends (see Scripts/TimerLink.zig)
pub const TimerLink = @import("Scripts/TimerLink.zig").TimerLink;
//a handle to a timer started from code, to cancel or read it (see Core/CodeTimers.zig)
pub const CodeTimer = @import("ECSObjects/CodeTimer.zig");
//a script variable that runs one of the script's functions when an action port fires (see Scripts/ActionLink.zig)
pub const ActionLink = @import("Scripts/ActionLink.zig").ActionLink;

//Event Stuff -----------------------------------------------
pub const PointerEvent = @import("Events/PointerEventData.zig").PointerEvent;
pub const PointerEventData = @import("Events/PointerEventData.zig");
pub const UIEvent = @import("Events/UIEventData.zig").UIEvent;
pub const UIEventData = @import("Events/UIEventData.zig");

//UI Stuff --------------------------------------------------
pub const UIManager = @import("UI/UIManager.zig");
pub const UIElement = @import("ECSObjects/UIElement.zig");
pub const UIComponents = @import("ECSComponents/UIComponents.zig");
pub const WidgetActions = @import("UI/WidgetActions.zig");
pub const Widgets = @import("UI/Widgets.zig");
pub const RectPicker = @import("UI/RectPicker.zig");

//Physics Stuff ---------------------------------------------
pub const CollisionInfo = @import("Physics/Collisions.zig").CollisionInfo;
pub const PreSolveInfo = @import("Physics/Collisions.zig").PreSolveInfo;
pub const PhysicsQueries = @import("Physics/PhysicsQueries.zig");
//moving a body by its type: PhysicsUtils.Dyn and PhysicsUtils.Kin
pub const PhysicsUtils = @import("Physics/PhysicsUtils.zig");
//what a ray or a shape hits: engine_context.mSystems.RunSystem(ShapeCastSystem, ...), see the file
pub const ShapeCastSystem = @import("Physics/ShapeCastSystem.zig");
pub const CollisionMask = @import("Physics/CollisionMask.zig");

//Rendering Stuff -------------------------------------------
pub const PushConstants = @import("Renderer/RenderPipeline.zig").PushConstants;
pub const ShapeData = @import("Renderer/Renderer2D.zig").ShapeData;
pub const ShapeSurface = @import("Renderer/Renderer2D.zig").ShapeSurface;
pub const RayMarcher = @import("Renderer/SDFRayMarcher.zig");

//LinAlg stuff
const MathTypes = @import("Math/MathTypes.zig");
pub const MathUtils = @import("Math/MathUtils.zig");
pub const CameraRay = @import("Math/CameraRay.zig");
pub const RayIntersect = @import("Math/RayIntersect.zig");
pub const Vec2 = MathTypes.Vec2;
pub const Vec3 = MathTypes.Vec3;
pub const Vec4 = MathTypes.Vec4;
pub const Mat3 = MathTypes.Mat3;
pub const Mat4 = MathTypes.Mat4;
pub const Quat = MathTypes.Quat;
