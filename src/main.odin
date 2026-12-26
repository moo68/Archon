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

// ALSO TEMPORARY--can be deleted with the rest of the test scene eventually.
Stripes_Params :: struct {
    color_a:      [4]f32,
    color_b:      [4]f32,
    stripe_count: f32,
    _padding:     [3]f32,
}

// Fly-camera input tuning (see update_fly_camera)
CAMERA_MOVE_SPEED :: 5.0    // units per second
MOUSE_SENSITIVITY :: 0.0025  // radians per pixel of mouse movement

main :: proc() {
    context.logger = log.create_console_logger()

    // Initialize renderer
    renderer := init_renderer("Archon", debug_mode = true)
    defer shutdown_renderer(&renderer)

    init_debug_ui(&renderer)
    defer shutdown_debug_ui()

    // Entities and their components
    registry: Registry
    defer destroy_registry(&registry)

    // Engine shaders (permanent). lit draws glTF models (see add_model); unlit
    // draws things in their exact color.
    lit := add_shader(&renderer, "lit", {.Position, .Normal, .UV},
        num_textures = 1, params_size = size_of(Lit_Params))
    unlit := add_shader(&renderer, "unlit", {.Position, .UV},
        num_textures = 1, params_size = size_of(Unlit_Params))

    // ======================================================================
    // TEMPORARY TEST SCENE (build step 5). Not permanent structure!
    // Exists only to prove the asset/material/renderable system works:
    // two textures, two shaders with different params, several cubes.
    // Also loads the glTF sample models and the hand-written hierarchy test.
    // Delete this whole block (plus Flat_Color_Params, flat_color.hlsl,
    // models/test/hierarchy_test.gltf and missing.png if unused) once we're satisfied.
    // ======================================================================
    cube_mesh       := add_cube_mesh(&renderer)
    face_texture    := add_texture(&renderer, "../assets/textures/awesomeface.png")
    missing_texture := add_texture(&renderer, "../assets/textures/missing.png")

    textured   := add_shader(&renderer, "textured", {.Position, .UV, .Color},
        num_textures = 1, params_size = size_of(Textured_Params))
    flat_color := add_shader(&renderer, "flat_color", {.Position},
        num_textures = 0, params_size = size_of(Flat_Color_Params))
    stripes    := add_shader(&renderer, "stripes", {.Position, .UV}, 
        num_textures = 1, params_size = size_of(Stripes_Params))

    face_material     := add_material(&renderer, textured, {face_texture}, Textured_Params{tint = {1, 1, 1, 1}})
    red_face_material := add_material(&renderer, textured, {face_texture}, Textured_Params{tint = {1, 0.2, 0.2, 1}})
    missing_material  := add_material(&renderer, textured, {missing_texture}, Textured_Params{tint = {1, 1, 1, 1}})
    orange_material   := add_material(&renderer, flat_color, {}, Flat_Color_Params{color = {1, 0.5, 0, 1}})
    cyan_material     := add_material(&renderer, flat_color, {}, Flat_Color_Params{color = {0, 0.8, 1, 1}})
    red_blue          := add_material(&renderer, stripes, {face_texture}, 
                                      Stripes_Params{color_a = {1, 0, 0, 0.5}, color_b = {0, 0, 1, 0.5}, stripe_count = 8})
    red_green         := add_material(&renderer, stripes, {face_texture}, 
                                      Stripes_Params{color_a = {1, 0, 0, 0.5}, color_b = {0, 1, 0, 0.5}, stripe_count = 4})

    // Front row: textured shader, two textures, two tints
    face_cube := add_entity(&registry)
    add_component(&registry.transforms, face_cube, make_transform())
    add_component(&registry.renderables, face_cube, Renderable{mesh = cube_mesh, material = face_material})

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

    // glTF models, with their own materials (base color + texture), drawn by the lit shader
    duck_model := add_model(&renderer, "../assets/models/duck/Duck.gltf", lit)
    gltf_cube  := add_model(&renderer, "../assets/models/cube/Cube.gltf", lit)
    add_model_entities(&registry, &renderer, duck_model, make_transform(position = {-3, -0.5, -1}))
    add_model_entities(&registry, &renderer, gltf_cube, make_transform(position = {3, 0, -1}, scale = 0.5))

    // Hand-written glTF: parent/child nodes, embedded base64 buffer, an untextured
    // green material, a primitive with no material (white), no UVs. Below the front row.
    hierarchy_test := add_model(&renderer, "../assets/models/test/hierarchy_test.gltf", lit)
    add_model_entities(&registry, &renderer, hierarchy_test, make_transform(position = {0, -1.5, 0}))

    // My own personal test
    red_blue_cube := add_entity(&registry)
    add_component(&registry.transforms, red_blue_cube, make_transform(position = {3, 0, -3}))
    add_component(&registry.renderables, red_blue_cube, Renderable{mesh = cube_mesh, material = red_blue})

    red_green_cube := add_entity(&registry)
    add_component(&registry.transforms, red_green_cube, make_transform(position = {-3, 0, -3}))
    add_component(&registry.renderables, red_green_cube, Renderable{mesh = cube_mesh, material = red_green})
    // Point lights, each with a small unlit cube of the same color as a marker.
    // The warm one orbits the duck (see the main loop); the blue one stays put
    // between the glTF cube and the hierarchy test, too far away to reach the duck.
    renderer.ambient_light = {0.03, 0.03, 0.03}

    // The sun shines from above, the left and the front. F2 toggles it (see the main loop).
    SUN_INTENSITY :: 0.6
    renderer.sun = {direction = {0.5, -1, -0.6}, color = {1, 0.95, 0.85}, intensity = SUN_INTENSITY}

    WARM :: [3]f32{1, 0.8, 0.5}
    BLUE :: [3]f32{0.2, 0.4, 1}
    warm_marker := add_material(&renderer, unlit, {renderer.white_texture}, Unlit_Params{base_color = {WARM.r, WARM.g, WARM.b, 1}})
    blue_marker := add_material(&renderer, unlit, {renderer.white_texture}, Unlit_Params{base_color = {BLUE.r, BLUE.g, BLUE.b, 1}})

    orbiting_light := add_entity(&registry)
    add_component(&registry.transforms, orbiting_light, make_transform(scale = 0.1))
    add_component(&registry.point_lights, orbiting_light, Point_Light{color = WARM, intensity = 2, range = 5})
    add_component(&registry.renderables, orbiting_light, Renderable{mesh = cube_mesh, material = warm_marker})

    blue_light := add_entity(&registry)
    add_component(&registry.transforms, blue_light, make_transform(position = {1.5, -1, 0.3}, scale = 0.1))
    add_component(&registry.point_lights, blue_light, Point_Light{color = BLUE, intensity = 2, range = 3})
    add_component(&registry.renderables, blue_light, Renderable{mesh = cube_mesh, material = blue_marker})
    // A gray floor under everything, and a pink spot light above its back left part.
    // The spot light swings from side to side (see the main loop); its marker is
    // stretched along the direction it points.
    floor_material := add_material(&renderer, lit, {renderer.white_texture},
        Lit_Params{base_color = {0.5, 0.5, 0.5, 1}, specular = 0.1, roughness = 1})
    floor := add_entity(&registry)
    add_component(&registry.transforms, floor, make_transform(position = {0, -2.6, -2}, scale = {10, 0.1, 9}))
    add_component(&registry.renderables, floor, Renderable{mesh = cube_mesh, material = floor_material})

    PINK :: [3]f32{1, 0.3, 0.6}
    pink_marker := add_material(&renderer, unlit, {renderer.white_texture}, Unlit_Params{base_color = {PINK.r, PINK.g, PINK.b, 1}})
    spot_light := add_entity(&registry)
    add_component(&registry.transforms, spot_light, make_transform(position = {-1.5, 0.5, -4.5}, scale = {0.1, 0.1, 0.3}))
    add_component(&registry.spot_lights, spot_light, Spot_Light{color = PINK, intensity = 14, range = 8,
        inner_angle = 15 * math.RAD_PER_DEG, outer_angle = 25 * math.RAD_PER_DEG})
    add_component(&registry.renderables, spot_light, Renderable{mesh = cube_mesh, material = pink_marker})
    // ===================== END TEMPORARY TEST SCENE =======================

    camera := create_camera({0, 0, 3}, fov = 60 * math.RAD_PER_DEG)

    input: Input
    set_mouse_captured(&input, renderer.window, true)

    clock := make_clock()

    // Main loop
    for {
        update_clock(&clock)

        // Input, then what it means (app-level key bindings)
        poll_input(&input)
        if input.quit_requested do break
        if !debug_ui_wants_keyboard() {
            if key_pressed(input, .ESCAPE) do break
            if key_pressed(input, .F1) do renderer.show_wireframe = !renderer.show_wireframe
            if key_pressed(input, .TAB) do set_mouse_captured(&input, renderer.window, !input.mouse_captured)

            update_fly_camera(&camera, clock.delta_time, input)
        }

        update_debug_ui(&renderer, &registry, camera, input)

        // TEMPORARY (test scene): F2 toggles the sun
        if key_pressed(input, .F2) do renderer.sun.intensity = 0 if renderer.sun.intensity > 0 else SUN_INTENSITY

        // TEMPORARY (test scene): orbit the warm light around the duck, unless the debug UI deleted it
        if transform := get_component(&registry.transforms, orbiting_light); transform != nil {
            transform.position = {-3 + 1.5 * math.cos(clock.time), 1, -1 + 1.5 * math.sin(clock.time)}
        }

        // TEMPORARY (test scene): point the spot light down (-90 degrees around X), then swing it around Z
        if transform := get_component(&registry.transforms, spot_light); transform != nil {
            swing := 25 * math.RAD_PER_DEG * math.sin(clock.time)
            transform.rotation =
                linalg.quaternion_angle_axis_f32(swing, {0, 0, 1}) * linalg.quaternion_angle_axis_f32(-math.PI / 2, {1, 0, 0})
        }

        lights := make_light_uniforms(renderer.sun, renderer.ambient_light, &registry.transforms,
            &registry.point_lights, &registry.spot_lights)
        render_frame(&renderer, camera, clock.time, lights, &registry.transforms, &registry.renderables)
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
