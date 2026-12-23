package main

// Clock: frame timing. update_clock runs once at the top of each frame, and
// everything that needs time that frame reads it from here, so all systems
// agree on the same numbers.
//
// Lifetime: the whole program.
//
// Likely additions when something needs them: a frame counter, a fixed
// timestep accumulator (physics ticks), pause / time scale.

import sdl "vendor:sdl3"

MAX_DELTA_TIME :: 0.1 // a long stall (debugger, window drag) shouldn't teleport things

Clock :: struct {
    last_ticks: u64, // SDL nanoseconds at the previous update_clock
    delta_time: f32, // seconds since the previous frame, clamped to MAX_DELTA_TIME
    time:       f32, // seconds since SDL started
}

make_clock :: proc() -> Clock {
    return {last_ticks = sdl.GetTicksNS()}
}

update_clock :: proc(clock: ^Clock) {
    now := sdl.GetTicksNS()
    clock.delta_time = min(f32(now - clock.last_ticks) / 1e9, MAX_DELTA_TIME)
    clock.time = f32(now) / 1e9
    clock.last_ticks = now
}
