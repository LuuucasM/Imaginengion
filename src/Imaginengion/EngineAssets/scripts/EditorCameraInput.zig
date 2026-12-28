const std = @import("std");
const EngineContext = @import("IM").EngineContext;
const Entity = @import("IM").Entity;
const Vec3 = @import("IM").Vec3;
const Quat = @import("IM").Quat;
const Vec2 = @import("IM").Vec2;
const ScriptResult = @import("IM").ScriptResult;
const TransformComponent = @import("IM").EntityComponents.TransformComponent;
const EditorCameraInput = @This();

//per pixel of mouse movement: sliding and dollying in world units, turning in radians (0.004 rad is about 0.23
//degrees, so a 400px drag turns roughly 90 degrees)
const SLIDE_SPEED = 0.025;
const TURN_SPEED = 0.004;
const DOLLY_SPEED = 0.05;
/// How much faster Shift makes flying, sliding and zooming
const FAST = 3.0;
/// Flying speed, in world units a second: what it starts at, how far each wheel notch while flying changes it (times
/// or divided), and how far it can go
const START_FLY_SPEED: f32 = 5;
const FLY_SPEED_STEP: f32 = 1.2;
const MIN_FLY_SPEED: f32 = 0.5;
const MAX_FLY_SPEED: f32 = 200;
/// How far a wheel notch zooms, as a share of the flying speed: the faster it flies, the bigger the world it is in
const ZOOM_SHARE: f32 = 0.25;

/// What a drag started over the view is doing, until its button comes up. A u32 each: a script variable can't be an
/// enum
const NONE: u32 = 0;
/// right mouse: the free cam, the mouse turning it and W A S D Q E flying it
const LOOK: u32 = 1;
/// middle mouse, or left mouse with Space held
const SLIDE: u32 = 2;
const SPACE_SLIDE: u32 = 3;
/// with Alt held: left orbits (around what the press was on, see _OrbitPoint), middle slides, right dollies, for a
/// mouse or trackpad without a good middle button
const ALT_TURN: u32 = 4;
const ALT_SLIDE: u32 = 5;
const ALT_DOLLY: u32 = 6;

/// The buttons as bits, for telling a new press from one held
const LEFT: u32 = 1;
const MIDDLE: u32 = 2;
const RIGHT: u32 = 4;

/// How far in front of the camera an orbit goes around when it has nothing better (no hit, no orbit before)
const ORBIT_IN_FRONT: f32 = 10;
/// How long F's slide takes, in seconds
const FRAME_SLIDE_TIME: f32 = 0.25;

/// The drag going on, NONE between drags
_Drag: u32 = NONE,
/// Which buttons were down last frame
_Down: u32 = 0,
_FlySpeed: f32 = START_FLY_SPEED,
/// What Alt + left drags turn around: what the press was on, else the last one, else a point in front
_OrbitPoint: Vec3(f32) = Vec3(f32).Zero,
_HasOrbitPoint: bool = false,
/// F's slide: from where to where, and how far along (in seconds). Not sliding while _SlideTime is past its end
_SlideFrom: Vec3(f32) = Vec3(f32).Zero,
_SlideTo: Vec3(f32) = Vec3(f32).Zero,
_SlideTime: f32 = FRAME_SLIDE_TIME,

/// Stock editor script, on the editor camera: moves it the way the editor's controls say
/// (.claude/notes/editor-controls-plan.md). A drag only starts with a press over its view (InputManager.mEditorCamera,
/// which the editor fills in), and keeps going wherever the mouse goes until its button comes up, the mouse hidden and
/// held in place meanwhile. The wheel over the view zooms toward the mouse
pub fn OnGameTick(self: *EditorCameraInput, engine_context: *EngineContext, owner: Entity) ScriptResult {
    const input = &engine_context.mInputManager;
    const state = &input.mEditorCamera;

    var down: u32 = 0;
    if (input.IsMousePressed(.BUTTON_LEFT)) down |= LEFT;
    if (input.IsMousePressed(.BUTTON_MIDDLE)) down |= MIDDLE;
    if (input.IsMousePressed(.BUTTON_RIGHT)) down |= RIGHT;
    const pressed = down & ~self._Down;
    self._Down = down;

    //the game being played has the keyboard and mouse
    if (state.Off) {
        self._Drag = NONE;
        state.Flying = false;
        return .Continue;
    }

    const transform = owner.GetComponent(TransformComponent).?;
    var translation = transform.GetTranslation();
    var rotation = transform.GetRotation();
    var moved = false;
    var turned = false;

    if (self._Drag != NONE and down & ButtonOf(self._Drag) == 0) self._Drag = NONE;
    if (self._Drag == NONE and state.Hovered and pressed != 0) {
        self._Drag = Start(input, state.Keys, pressed);
        if (self._Drag == ALT_TURN) {
            if (state.PressHit) |hit| {
                self._OrbitPoint = hit;
            } else if (!self._HasOrbitPoint) {
                self._OrbitPoint = translation.AddVec(rotation.GetForwardDir().MulScalar(ORBIT_IN_FRONT));
            }
            self._HasOrbitPoint = true;
        }
    }
    state.Flying = self._Drag == LOOK;
    if (self._Drag != NONE) input.RequestRelativeMouse();

    //F / Shift+F: slide to see it from where the camera faces now, and orbit around it from then on
    if (state.FrameTo) |frame| {
        state.FrameTo = null;
        self._SlideFrom = translation;
        self._SlideTo = frame.Center.SubVec(rotation.GetForwardDir().MulScalar(frame.Distance));
        self._SlideTime = 0;
        self._OrbitPoint = frame.Center;
        self._HasOrbitPoint = true;
    }
    if (self._SlideTime < FRAME_SLIDE_TIME) {
        //a drag or the wheel takes the camera back
        if (self._Drag != NONE or input.GetMouseScrolled().y != 0) {
            self._SlideTime = FRAME_SLIDE_TIME;
        } else {
            self._SlideTime = @min(self._SlideTime + engine_context.mDT, FRAME_SLIDE_TIME);
            const t = self._SlideTime / FRAME_SLIDE_TIME;
            //eased out: quick at first, settling in
            const eased = 1 - (1 - t) * (1 - t) * (1 - t);
            translation = self._SlideFrom.Lerp(self._SlideTo, eased);
            moved = true;
        }
    }

    const shift = state.Keys and (input.IsKeyPressed(.LSHIFT) or input.IsKeyPressed(.RSHIFT));
    const fast: f32 = if (shift) FAST else 1;
    const mouse_delta = input.GetMousePositionDelta();
    const wheel = input.GetMouseScrolled().y;

    switch (self._Drag) {
        LOOK => {
            rotation = Turn(rotation, mouse_delta);
            turned = true;
            if (wheel != 0) self._FlySpeed = std.math.clamp(self._FlySpeed * std.math.pow(f32, FLY_SPEED_STEP, wheel), MIN_FLY_SPEED, MAX_FLY_SPEED);
            if (state.Keys) {
                const fly = FlyDir(input, rotation);
                if (fly.Len() > 0) {
                    translation.AddEqVec(fly.Dir().MulScalar(self._FlySpeed * fast * engine_context.mDT));
                    moved = true;
                }
            }
        },
        SLIDE, SPACE_SLIDE, ALT_SLIDE => {
            translation.SubEqVec(rotation.GetRightDir().MulScalar(mouse_delta.x * SLIDE_SPEED * fast));
            translation.AddEqVec(rotation.GetUpDir().MulScalar(mouse_delta.y * SLIDE_SPEED * fast));
            moved = true;
        },
        ALT_TURN => {
            //around the orbit point: the camera's offset from it turns by what the camera turned
            const turned_to = Turn(rotation, mouse_delta);
            const offset = translation.SubVec(self._OrbitPoint);
            const change = turned_to.MulQuat(rotation.Conjugate());
            translation = self._OrbitPoint.AddVec(offset.QuatRotate(change));
            rotation = turned_to;
            turned = true;
            moved = true;
        },
        ALT_DOLLY => {
            translation.AddEqVec(rotation.GetForwardDir().MulScalar(mouse_delta.y * DOLLY_SPEED * fast));
            moved = true;
        },
        else => {},
    }

    //the wheel over the view, while not flying (where it sets the speed): toward what is under the mouse
    if (self._Drag == NONE and state.Hovered and wheel != 0) {
        const toward = state.MouseRay orelse rotation.GetForwardDir();
        translation.AddEqVec(toward.MulScalar(wheel * self._FlySpeed * ZOOM_SHARE * fast));
        moved = true;
    }

    if (turned) owner.SetRotation(engine_context, rotation) catch return .Handled;
    if (moved) owner.SetTranslation(engine_context, translation) catch return .Handled;
    return .Continue;
}

/// The drag a press over the view starts, for the buttons just `pressed`: right over middle over left when more than
/// one went down at once. `keys` is whether Space is the editor's
fn Start(input: anytype, keys: bool, pressed: u32) u32 {
    const alt = input.IsKeyPressed(.LALT) or input.IsKeyPressed(.RALT);
    if (pressed & RIGHT != 0) return if (alt) ALT_DOLLY else LOOK;
    if (pressed & MIDDLE != 0) return if (alt) ALT_SLIDE else SLIDE;
    if (alt) return ALT_TURN;
    //a plain left press is for selecting and the handles
    if (keys and input.IsKeyPressed(.SPACE)) return SPACE_SLIDE;
    return NONE;
}

/// The button whose coming up ends `drag`
fn ButtonOf(drag: u32) u32 {
    return switch (drag) {
        LOOK, ALT_DOLLY => RIGHT,
        SLIDE, ALT_SLIDE => MIDDLE,
        else => LEFT,
    };
}

/// `rotation` turned by a mouse move: yaw around the world up axis so the horizon stays level (multiplied on the left),
/// pitch around the camera's own right axis (on the right, where the axis is read in the camera's local space).
/// Renormalized every time: products of rotations drift off unit length in floats, and a camera even 0.002% off makes
/// the editor's move handles lose whole parts (RayCappedCone wants unit rays)
fn Turn(rotation: Quat(f32), mouse_delta: Vec2(f32)) Quat(f32) {
    const yaw = Quat(f32).FromAxisAngle(Vec3(f32).Up, -mouse_delta.x * TURN_SPEED);
    const pitch = Quat(f32).FromAxisAngle(Vec3(f32).Right, -mouse_delta.y * TURN_SPEED);
    return yaw.MulQuat(rotation).MulQuat(pitch).Normalized();
}

/// Which way the keys held fly: W A S D along the camera's forward and right, Q down and E up along the world's up
fn FlyDir(input: anytype, rotation: Quat(f32)) Vec3(f32) {
    var dir = Vec3(f32).Zero;
    const forward = rotation.GetForwardDir();
    const right = rotation.GetRightDir();
    if (input.IsKeyPressed(.W)) dir.AddEqVec(forward);
    if (input.IsKeyPressed(.S)) dir.SubEqVec(forward);
    if (input.IsKeyPressed(.D)) dir.AddEqVec(right);
    if (input.IsKeyPressed(.A)) dir.SubEqVec(right);
    if (input.IsKeyPressed(.E)) dir.AddEqVec(Vec3(f32).Up);
    if (input.IsKeyPressed(.Q)) dir.SubEqVec(Vec3(f32).Up);
    return dir;
}
