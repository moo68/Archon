package main

// The application: startup, the TEMPORARY test scene, the main loop, and
// app-level input bindings. Everything project-specific lives here.

import "core:log"
import "core:math"
import "core:math/linalg"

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

    // Entities and their components
    registry: Registry
    defer destroy_registry(&registry)

    // Engine shaders (permanent). unlit draws glTF models (see add_model).
    unlit := add_shader(&renderer, "unlit", {.Position, .UV},
        num_textures = 1, params_size = size_of(Unlit_Params))

    // ======================================================================
    // TEMPORARY TEST SCENE (build step 5). Not permanent structure!
    // Exists only to prove the asset/material/renderable system works:
    // two textures, two shaders with different params, several cubes.
    // Delete this whole block (plus the spin below, Flat_Color_Params,
    // flat_color.hlsl and missing.png if unused) once we're satisfied.
    // ======================================================================
    cube_mesh       := add_cube_mesh(&renderer)
    face_texture    := add_texture(&renderer, "../assets/textures/awesomeface.png")
    missing_texture := add_texture(&renderer, "../assets/textures/missing.png")

    textured   := add_shader(&renderer, "textured", {.Position, .UV, .Color},
        num_textures = 1, params_size = size_of(Textured_Params))
    flat_color := add_shader(&renderer, "flat_color", {.Position},
        num_textures = 0, params_size = size_of(Flat_Color_Params))

    face_material     := add_material(&renderer, textured, {face_texture}, Textured_Params{tint = {1, 1, 1, 1}})
    red_face_material := add_material(&renderer, textured, {face_texture}, Textured_Params{tint = {1, 0.2, 0.2, 1}})
    missing_material  := add_material(&renderer, textured, {missing_texture}, Textured_Params{tint = {1, 1, 1, 1}})
    orange_material   := add_material(&renderer, flat_color, {}, Flat_Color_Params{color = {1, 0.5, 0, 1}})
    cyan_material     := add_material(&renderer, flat_color, {}, Flat_Color_Params{color = {0, 0.8, 1, 1}})

    // Front row: textured shader, two textures, two tints
    spinning_cube := add_entity(&registry)
    add_component(&registry.transforms, spinning_cube, make_transform())
    add_component(&registry.renderables, spinning_cube, Renderable{mesh = cube_mesh, material = face_material})

    missing_cube := add_entity(&registry)
    add_component(&registry.transforms, missing_cube, make_transform(position = {-2, 0, 0}))
    add_component(&registry.renderables, missing_cube, Renderable{mesh = cube_mesh, material = missing_material})

    red_cube := add_entity(&registry)
    add_component(&registry.transforms, red_cube, make_transform(position = {2, 0, 0}))
    add_component(&registry.renderables, red_cube, Renderable{mesh = cube_mesh, material = red_face_material})

    // Back row: flat_color shader, no textures, pulsing
    orange_cube := add_entity(&registry)
    add_component(&registry.transforms, orange_cube, make_transform(position = {-1, 1, -2}))
    add_component(&registry.renderables, orange_cube, Renderable{mesh = cube_mesh, material = orange_material})

    cyan_cube := add_entity(&registry)
    add_component(&registry.transforms, cyan_cube, make_transform(position = {1, 1, -2}, scale = 0.5))
    add_component(&registry.renderables, cyan_cube, Renderable{mesh = cube_mesh, material = cyan_material})

    // glTF models, with their own materials (base color + texture), drawn by the unlit shader
    duck_model := add_model(&renderer, "../assets/models/duck/Duck.gltf", unlit)
    gltf_cube  := add_model(&renderer, "../assets/models/cube/Cube.gltf", unlit)
    duck_first := add_model_entities(&registry, &renderer, duck_model, make_transform(position = {-3, -0.5, -1}))
    add_model_entities(&registry, &renderer, gltf_cube, make_transform(position = {3, 0, -1}, scale = 0.5))

    // Hand-written glTF: parent/child nodes, embedded base64 buffer, an untextured
    // green material, a primitive with no material (white), no UVs. Below the front row.
    hierarchy_test := add_model(&renderer, "../assets/models/test/hierarchy_test.gltf", unlit)
    hierarchy_first := add_model_entities(&registry, &renderer, hierarchy_test, make_transform(position = {0, -1.5, 0}))
    // ===================== END TEMPORARY TEST SCENE =======================

    // ######################################################################
    // TEMPORARY: SPARSE SET TEST (sparse sets step 2). DELETE THIS BLOCK
    // together with TEMPORARY_spin.odin and the other "sparse set test" lines.
    // ######################################################################
    // Mixed component combinations:
    //   Transform + Renderable + Spin: the smiley, the red cube, the duck, both hierarchy-test parts
    //   Transform + Spin, no Renderable: an invisible spinner (must not be drawn or crash)
    //   Transform only:                   an invisible marker
    // The red cube's Spin is removed after 5 seconds (tests remove_component live).
    add_component(&registry.spins, spinning_cube, Spin{axis = {1, 1, 0}, speed = 1})
    add_component(&registry.spins, red_cube, Spin{axis = {0, 0, 1}, speed = 3})
    add_component(&registry.spins, duck_first, Spin{axis = {0, 1, 0}, speed = 0.5})
    for part in 0..<len(renderer.models[hierarchy_test].parts) {
        // Each part spins about its own origin (the model's origin, since node transforms are baked)
        add_component(&registry.spins, hierarchy_first + Entity(part), Spin{axis = {0, 1, 0}, speed = -1})
    }
    invisible_spinner := add_entity(&registry)
    add_component(&registry.transforms, invisible_spinner, make_transform(position = {0, 5, 0}))
    add_component(&registry.spins, invisible_spinner, Spin{axis = {1, 0, 0}, speed = 2})
    marker := add_entity(&registry)
    add_component(&registry.transforms, marker, make_transform(position = {0, -5, 0}))
    // ################### END TEMPORARY SPARSE SET TEST ####################

    camera := create_camera({0, 0, 3}, fov = 60 * math.RAD_PER_DEG)

    input: Input
    set_mouse_captured(&input, renderer.window, true)

    clock := make_clock()

    // Main loop
    for {
        update_clock(&clock)

        // Input, then what it means (app-level key bindings)
        poll_input(&input)
        if input.quit_requested || key_pressed(input, .ESCAPE) do break
        if key_pressed(input, .F1) do renderer.show_wireframe = !renderer.show_wireframe
        if key_pressed(input, .TAB) do set_mouse_captured(&input, renderer.window, !input.mouse_captured)

        update_fly_camera(&camera, clock.delta_time, input)

        // TEMPORARY (sparse set test): spin system, and the red cube's Spin removed after 5 seconds
        update_spin(&registry.spins, &registry.transforms, clock.delta_time)
        if clock.time > 5 && has_component(&registry.spins, red_cube) {
            remove_component(&registry.spins, red_cube)
            log.info("TEMPORARY (sparse set test): removed the red cube's Spin")
        }

        render_frame(&renderer, camera, clock.time, &registry.transforms, &registry.renderables)
    }
}

// Input glue: turns mouse movement and WASD/Space/LCtrl into camera rotation and movement.
update_fly_camera :: proc(cam: ^Camera, dt: f32, input: Input) {
    // Look: mouse deltas are already distances, so no dt here.
    // Screen y grows downward, so moving the mouse up (negative dy) looks up.
    rotate_camera(cam, input.mouse_dx * MOUSE_SENSITIVITY, -input.mouse_dy * MOUSE_SENSITIVITY)

    // Move: held keys are a rate, so multiply by dt
    direction: [3]f32 // right, up, forward
    if key_down(input, .D)     do direction.x += 1
    if key_down(input, .A)     do direction.x -= 1
    if key_down(input, .SPACE) do direction.y += 1
    if key_down(input, .LCTRL) do direction.y -= 1
    if key_down(input, .W)     do direction.z += 1
    if key_down(input, .S)     do direction.z -= 1

    // Normalize so diagonals aren't faster than straight lines
    if linalg.length2(direction) > 0 {
        step := linalg.normalize(direction) * CAMERA_MOVE_SPEED * dt
        move_camera(cam, step.x, step.y, step.z)
    }
}
