//Standalone tests (no engine needed). Every test file lives under Tests/, mirroring the source folder it
//covers. A file listed directly in build.zig is its own module root and can't @import("../..."), so this
//index sits at the source root and pulls them in. Engine-dependent tests are indexed in Imaginengion.zig.
test {
    _ = @import("Tests/Core/SkipFieldTests.zig");
    _ = @import("Tests/Core/SparseSetTests.zig");
    _ = @import("Tests/Core/SPSCRingBufferTests.zig");
    _ = @import("Tests/Core/BVHTests.zig");
    _ = @import("Tests/Core/QuitAfterTests.zig");
    _ = @import("Tests/Math/AudioTests.zig");
    _ = @import("Tests/Math/MathTypesTests.zig");
    _ = @import("Tests/Math/MathUtilsTests.zig");
    _ = @import("Tests/Math/CameraRayTests.zig");
    _ = @import("Tests/Math/RayIntersectTests.zig");
    _ = @import("Tests/Math/AabbTests.zig");
    _ = @import("Tests/Math/ScreenRectTests.zig");
    _ = @import("Tests/Math/OverlayCanvasTests.zig");
    _ = @import("Tests/EditorPanels/TransformGizmoTests.zig");
    _ = @import("Tests/Renderer/TextLayoutTests.zig");
    _ = @import("Tests/Renderer/ShapeSortTests.zig");
    _ = @import("Tests/Renderer/BVHReplayTests.zig");
    _ = @import("Tests/Renderer/Renderer2DTests.zig");
    _ = @import("Tests/Renderer/FrameLimiterTests.zig");
    _ = @import("Tests/Renderer/PassPlanTests.zig");
    _ = @import("Tests/Inputs/InputTests.zig");
    _ = @import("Tests/UI/LayoutTests.zig");
    _ = @import("Tests/UI/TextEditTests.zig");
    _ = @import("Tests/Scripts/ScriptImportsTests.zig");
    _ = @import("Tests/GameBuild/ProjectWalkTests.zig");
    _ = @import("Tests/GameBuild/PlatformBudgetsTests.zig");
}
