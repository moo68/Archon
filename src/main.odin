package main

// The application: startup, the TEMPORARY test scene, the main loop, and
// app-level input bindings. Everything project-specific lives here.

import "core:log"
import "core:math"
import "core:math/linalg"
import sdl "vendor:sdl3"

// Material params for textured.hlsl. Mirrors its Material_Params cbuffer.
// Convention: a shader's params struct is named <Shader_Name>_Params.
Textured_Params :: struct {
    tint: [4]f32,
}

// TEMPORARY (build step 5 test scene): params for flat_color.hlsl. Delete with the test scene.
Flat_Color_Params :: struct {
    color: [4]f32,
}

// Fly-camera input tuning (see update_fly_camera)
CAMERA_MOVE_SPEED :: 5.0    // units per second
MOUSE_SENSITIVITY :: 0.0025  // radians per pixel of mouse movement

main :: proc() {
    context.logger = log.create_console_logger()

    // Initialize renderer
    renderer := init_renderer("Archon", debug_mode = true)
    defer shutdown_renderer(&renderer)

    // Entities: parallel component arrays. Only add_entity() appends to them.
    transforms:  [dynamic]Transform
    renderables: [dynamic]Renderable
    defer delete(transforms)
    defer delete(renderables)

    // ======================================================================
    // TEMPORARY TEST SCENE (build step 5). Not permanent structure!
    // Exists only to prove the asset/material/renderable system works:
    // two textures, two shaders with different params, several cubes.
    // Delete this whole block (plus the spin below, Flat_Color_Params,
    // flat_color.hlsl and missing.png if unused) once we're satisfied.
    // ======================================================================
    cube_vertices, cube_indices := make_cube()
    cube_mesh       := add_mesh(&renderer, cube_vertices[:], cube_indices[:])
    face_texture    := add_texture(&renderer, "../assets/textures/awesomeface.png")
    missing_texture := add_texture(&renderer, "../assets/textures/missing.png")

    textured   := add_shader(&renderer, "textured", num_textures = 1, params_size = size_of(Textured_Params))
    flat_color := add_shader(&renderer, "flat_color", num_textures = 0, params_size = size_of(Flat_Color_Params))

    face_material     := add_material(&renderer, textured, {face_texture}, Textured_Params{tint = {1, 1, 1, 1}})
    red_face_material := add_material(&renderer, textured, {face_texture}, Textured_Params{tint = {1, 0.2, 0.2, 1}})
    missing_material  := add_material(&renderer, textured, {missing_texture}, Textured_Params{tint = {1, 1, 1, 1}})
    orange_material   := add_material(&renderer, flat_color, {}, Flat_Color_Params{color = {1, 0.5, 0, 1}})
    cyan_material     := add_material(&renderer, flat_color, {}, Flat_Color_Params{color = {0, 0.8, 1, 1}})

    // Front row: textured shader, two textures, two tints
    spinning_cube := add_entity(&transforms, &renderables, make_transform(),
        {mesh = cube_mesh, material = face_material})
    add_entity(&transforms, &renderables, make_transform(position = {-2, 0, 0}),
        {mesh = cube_mesh, material = missing_material})
    add_entity(&transforms, &renderables, make_transform(position = {2, 0, 0}),
        {mesh = cube_mesh, material = red_face_material})

    // Back row: flat_color shader, no textures, pulsing
    add_entity(&transforms, &renderables, make_transform(position = {-1, 1, -2}),
        {mesh = cube_mesh, material = orange_material})
    add_entity(&transforms, &renderables, make_transform(position = {1, 1, -2}, scale = 0.5),
        {mesh = cube_mesh, material = cyan_material})
    // ===================== END TEMPORARY TEST SCENE =======================

    last_ticks := sdl.GetTicksNS()

    camera := create_camera({0, 0, 3}, fov = 60 * math.RAD_PER_DEG)
    mouse_captured := true
    if !sdl.SetWindowRelativeMouseMode(renderer.window, mouse_captured) {
        log.panicf("Failed to set relative mouse mode! %s", sdl.GetError())
    }

    // Main loop
    main_loop: for {
        // Update delta time
        now := sdl.GetTicksNS()
        delta_time := f32(now - last_ticks) / 1e9
        last_ticks = now
        delta_time = min(delta_time, 0.1) // a long stall (debugger, window drag) shouldn't teleport the camera

        // Get user input
        event: sdl.Event
        mouse_dx, mouse_dy: f32
        for sdl.PollEvent(&event) {
            #partial switch event.type {
            case .QUIT: 
                break main_loop
            case .KEY_DOWN:
                if event.key.scancode == .ESCAPE do break main_loop
                if event.key.repeat do break
                if event.key.scancode == .F1 do renderer.show_wireframe = !renderer.show_wireframe
                if event.key.scancode == .TAB {
                    mouse_captured = !mouse_captured
                    if !sdl.SetWindowRelativeMouseMode(renderer.window, mouse_captured) {
                        log.panicf("Failed to set relative mouse mode! %s", sdl.GetError())
                    }
                }
            case .MOUSE_MOTION:
                if mouse_captured {
                    mouse_dx += event.motion.xrel
                    mouse_dy += event.motion.yrel
                }
            }
        }

        update_fly_camera(&camera, delta_time, mouse_dx, mouse_dy, sdl.GetKeyboardState(nil))

        // TEMPORARY (test scene): spin one cube
        time := f32(sdl.GetTicks()) / 1000.0
        transforms[spinning_cube].rotation = linalg.quaternion_angle_axis_f32(time, {1, 1, 0})

        render_frame(&renderer, camera, transforms[:], renderables[:])
    }
}

// Input glue: turns mouse movement and WASD/Space/LCtrl into camera rotation and movement.
update_fly_camera :: proc(cam: ^Camera, dt: f32, mouse_dx, mouse_dy: f32, keys: [^]bool) {
    // Look: mouse deltas are already distances, so no dt here.
    // Screen y grows downward, so moving the mouse up (negative dy) looks up.
    rotate_camera(cam, mouse_dx * MOUSE_SENSITIVITY, -mouse_dy * MOUSE_SENSITIVITY)

    // Move: held keys are a rate, so multiply by dt
    direction: [3]f32 // right, up, forward
    if keys[int(sdl.Scancode.D)]     do direction.x += 1
    if keys[int(sdl.Scancode.A)]     do direction.x -= 1
    if keys[int(sdl.Scancode.SPACE)] do direction.y += 1
    if keys[int(sdl.Scancode.LCTRL)] do direction.y -= 1
    if keys[int(sdl.Scancode.W)]     do direction.z += 1
    if keys[int(sdl.Scancode.S)]     do direction.z -= 1

    // Normalize so diagonals aren't faster than straight lines
    if linalg.length2(direction) > 0 {
        step := linalg.normalize(direction) * CAMERA_MOVE_SPEED * dt
        move_camera(cam, step.x, step.y, step.z)
    }
}
