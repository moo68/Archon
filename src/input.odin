package main

// Input: records what the user did this frame. It doesn't decide what anything
// means; main.odin maps keys to actions (Esc quits, F1 toggles wireframe, ...).
//
// Lifetime: the whole program. The per-frame fields are reset by poll_input.

import "core:log"
import sdl "vendor:sdl3"

Input :: struct {
    // Per frame (reset by poll_input)
    quit_requested:     bool,
    mouse_dx, mouse_dy: f32,                       // pixels moved this frame (only while captured)
    pressed:            #sparse[sdl.Scancode]bool, // went down this frame; key repeats don't count

    // Persistent
    held:           [^]bool,  // SDL's live keyboard state, indexed by scancode
    mouse_captured: bool,     // relative mouse mode: cursor hidden, mouse drives the camera
}

// Pumps SDL's event queue and records this frame's input. Call once per frame,
// before anything reads input.
poll_input :: proc(input: ^Input) {
    input.quit_requested = false
    input.mouse_dx, input.mouse_dy = 0, 0
    input.pressed = {}

    event: sdl.Event
    for sdl.PollEvent(&event) {
        process_debug_ui_event(&event)
        #partial switch event.type {
        case .QUIT:
            input.quit_requested = true
        case .KEY_DOWN:
            if !event.key.repeat do input.pressed[event.key.scancode] = true
        case .MOUSE_MOTION:
            if input.mouse_captured {
                input.mouse_dx += event.motion.xrel
                input.mouse_dy += event.motion.yrel
            }
        }
    }

    // Valid for the whole program; SDL updates it while pumping events
    input.held = sdl.GetKeyboardState(nil)
}

// True only on the frame the key went down: for toggles and one-shot actions.
key_pressed :: proc(input: Input, key: sdl.Scancode) -> bool {
    return input.pressed[key]
}

// True every frame the key is held: for continuous actions like movement.
key_down :: proc(input: Input, key: sdl.Scancode) -> bool {
    return input.held != nil && input.held[int(key)]
}

set_mouse_captured :: proc(input: ^Input, window: ^sdl.Window, captured: bool) {
    if !sdl.SetWindowRelativeMouseMode(window, captured) {
        log.panicf("Failed to set relative mouse mode! %s", sdl.GetError())
    }
    input.mouse_captured = captured
}
