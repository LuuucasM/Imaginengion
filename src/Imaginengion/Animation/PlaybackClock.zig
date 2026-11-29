//! How far into an animation something is, and how it moves on. Each kind of animation component keeps one
//! (SpriteAnimComponent now, a tween or skeletal one later) and its system advances it: the kinds share the clock, not
//! a component. Only the time: what is shown at that time is the component's
const PlaybackClock = @This();

/// seconds into what is playing
mTime: f32 = 0,
/// how fast its time goes: 1 as it was made, 2 twice as fast, 0 held still
mSpeed: f32 = 1,
/// start over at the end, or stop there
mLoop: bool = true,
/// whether its time moves on. Turned off when what doesn't loop reaches its end
mPlaying: bool = true,

/// Moves on `dt` seconds (times mSpeed) through something `length` seconds long
pub fn Advance(self: *PlaybackClock, dt: f32, length: f32) void {
    if (!self.mPlaying or length <= 0) return;
    self.mTime += dt * self.mSpeed;
    if (self.mTime >= length) {
        if (self.mLoop) {
            self.mTime = @mod(self.mTime, length);
        } else {
            self.mTime = length;
            self.mPlaying = false;
        }
    } else if (self.mTime < 0) {
        //played backwards past its start
        if (self.mLoop) {
            self.mTime = @mod(self.mTime, length);
        } else {
            self.mTime = 0;
            self.mPlaying = false;
        }
    }
}

/// From the start, playing
pub fn Restart(self: *PlaybackClock) void {
    self.mTime = 0;
    self.mPlaying = true;
}
