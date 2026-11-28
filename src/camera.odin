package main

import "core:math"
import "core:math/linalg"
import sdl "vendor:sdl3"

CAMERA_MOVE_SPEED :: 5.0                     // units per second
CAMERA_MAX_PITCH  :: 89 * math.RAD_PER_DEG   // just short of straight up/down
WORLD_UP          :: [3]f32{0, 1, 0}

Camera :: struct {
    position:    [3]f32,
    forward:     [3]f32, // derived from yaw/pitch; only update_camera writes it
    yaw, pitch:  f32,    // radians. yaw = 0, pitch = 0 looks down -Z
    fov:         f32,    // vertical field of view, radians
    sensitivity: f32,    // radians per pixel of mouse movement
}

create_camera :: proc(position: [3]f32, fov, sensitivity: f32) -> (cam: Camera) {
    cam.position    = position
    cam.yaw         = 0 // radians; 0 already faces -Z with this forward formula
    cam.pitch       = 0
    cam.fov         = fov
    cam.sensitivity = sensitivity
    update_camera_forward(&cam)
    return
}

// Recomputes forward from yaw/pitch. Call whenever yaw or pitch changes.
update_camera_forward :: proc(cam: ^Camera) {
    cam.forward = {
         math.cos(cam.pitch) * math.sin(cam.yaw),
         math.sin(cam.pitch),
        -math.cos(cam.pitch) * math.cos(cam.yaw),
    }
}

// Computed on demand from the current camera state, so it can never be stale.
camera_view_projection :: proc(cam: Camera, aspect: f32) -> matrix[4, 4]f32 {
    view       := linalg.matrix4_look_at_f32(cam.position, cam.position + cam.forward, WORLD_UP)
    projection := perspective(cam.fov, aspect, 0.1, 100)
    return projection * view
}

update_camera :: proc(cam: ^Camera, dt: f32, mouse_dx, mouse_dy: f32, keys: [^]bool) {
    // Look: mouse deltas are already distances, so no dt here
    cam.yaw   += mouse_dx * cam.sensitivity
    cam.pitch -= mouse_dy * cam.sensitivity
    cam.pitch  = clamp(cam.pitch, -CAMERA_MAX_PITCH, CAMERA_MAX_PITCH)
    update_camera_forward(cam) // keep forward in sync before using it to move

    // Move: held keys are a rate, so multiply by dt
    right := linalg.normalize(linalg.cross(cam.forward, WORLD_UP))

    move: [3]f32
    if keys[int(sdl.Scancode.W)]     do move += cam.forward
    if keys[int(sdl.Scancode.S)]     do move -= cam.forward
    if keys[int(sdl.Scancode.D)]     do move += right
    if keys[int(sdl.Scancode.A)]     do move -= right
    if keys[int(sdl.Scancode.SPACE)] do move += WORLD_UP
    if keys[int(sdl.Scancode.LCTRL)] do move -= WORLD_UP

    if linalg.length2(move) > 0 {
        cam.position += linalg.normalize(move) * CAMERA_MOVE_SPEED * dt
    }
}

