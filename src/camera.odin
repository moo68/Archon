package main

import "core:math"
import "core:math/linalg"

// The camera is state plus procedures that change it; the view matrix is
// derived from that state. It knows nothing about input: main.odin turns
// keys and mouse movement into calls to rotate_camera / move_camera.
// Projection (aspect, near/far) is built by the renderer, which reads fov.

CAMERA_MAX_PITCH :: 89 * math.RAD_PER_DEG   // just short of straight up/down
WORLD_UP         :: [3]f32{0, 1, 0}

Camera :: struct {
    position:   [3]f32,
    forward:    [3]f32, // derived from yaw/pitch; only rotate_camera / create_camera write it
    yaw, pitch: f32,    // radians. yaw = 0, pitch = 0 looks down -Z
    fov:        f32,    // vertical field of view, radians (a lens setting, read by the renderer)
}

create_camera :: proc(position: [3]f32, fov: f32) -> (cam: Camera) {
    cam.position = position
    cam.fov      = fov
    update_camera_forward(&cam)
    return
}

// Turns the camera by the given angles (radians). Positive yaw turns right,
// positive pitch looks up. Pitch is clamped so the camera can't flip over.
rotate_camera :: proc(cam: ^Camera, yaw_delta, pitch_delta: f32) {
    cam.yaw  += yaw_delta
    cam.pitch = clamp(cam.pitch + pitch_delta, -CAMERA_MAX_PITCH, CAMERA_MAX_PITCH)
    update_camera_forward(cam)
}

// Moves the camera by signed distances along its own axes: right (horizontal),
// up (world up) and forward (where it's looking, including pitch).
// Negative values move left / down / backward.
move_camera :: proc(cam: ^Camera, right, up, forward: f32) {
    right_axis := linalg.normalize(linalg.cross(cam.forward, WORLD_UP))
    cam.position += right_axis * right + WORLD_UP * up + cam.forward * forward
}

// Computed on demand from the current camera state, so it can never be stale.
camera_view_matrix :: proc(cam: Camera) -> matrix[4, 4]f32 {
    return linalg.matrix4_look_at_f32(cam.position, cam.position + cam.forward, WORLD_UP)
}

// Recomputes forward from yaw/pitch. Call whenever yaw or pitch changes.
@(private="file")
update_camera_forward :: proc(cam: ^Camera) {
    cam.forward = {
         math.cos(cam.pitch) * math.sin(cam.yaw),
         math.sin(cam.pitch),
        -math.cos(cam.pitch) * math.cos(cam.yaw),
    }
}
