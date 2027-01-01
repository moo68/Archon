package main

// The application: startup, the default scene, the main loop, and
// app-level input bindings. Everything project-specific lives here.

import "core:log"
import "core:math"
import "core:math/linalg"

// Fly-camera input tuning (see update_fly_camera)
CAMERA_MOVE_SPEED :: 5.0    // units per second
MOUSE_SENSITIVITY :: 0.0025  // radians per pixel of mouse movement

main :: proc() {
    context.logger = log.create_console_logger()

    // Initialize renderer
    // debug_mode is Vulkan's validation: it catches mistakes, but slows every call down.
    // ODIN_DEBUG is false in ./run.sh --release.
    renderer := init_renderer("Archon", debug_mode = ODIN_DEBUG)
    defer shutdown_renderer(&renderer)

    init_debug_ui(&renderer)
    defer shutdown_debug_ui()

    // Entities and their components
    registry: Registry
    defer destroy_registry(&registry)

    // Engine shaders (permanent). lit and lit_cutout draw glTF models (see add_model);
    // unlit draws things in their exact color.
    lit := add_shader(&renderer, "lit", {.Position, .Normal, .UV, .Tangent},
        num_textures = 2, params_size = size_of(Lit_Params))
    lit_cutout := add_shader(&renderer, "lit_cutout", {.Position, .Normal, .UV, .Tangent},
        num_textures = 2, params_size = size_of(Lit_Params), kind = .Cutout)
    unlit := add_shader(&renderer, "unlit", {.Position, .UV},
        num_textures = 1, params_size = size_of(Unlit_Params))

    // Assets to build scenes from, in code or in the debug UI (which can only use
    // what's loaded here). A new Renderable in the UI starts with the first mesh
    // and material, so those are the plain cube and white.
    cube_mesh       := add_cube_mesh(&renderer)
    sphere_mesh     := add_sphere_mesh(&renderer)
    face_texture    := add_texture(&renderer, "../assets/textures/awesomeface.png")
    missing_texture := add_texture(&renderer, "../assets/textures/missing.png")
    checkerboard_texture := add_texture(&renderer, "../assets/textures/checkerboard.png") // 14 x 14 squares

    white_lit   := add_material(&renderer, lit, {renderer.white_texture, renderer.flat_normal_texture}, Lit_Params{base_color = 1, specular = 0.2, roughness = 0.5, uv_scale = 1})
    face_lit    := add_material(&renderer, lit, {face_texture, renderer.flat_normal_texture}, Lit_Params{base_color = 1, specular = 0.2, roughness = 0.5, uv_scale = 1})
    missing_lit := add_material(&renderer, lit, {missing_texture, renderer.flat_normal_texture}, Lit_Params{base_color = 1, specular = 0.2, roughness = 0.5, uv_scale = 1})
    white_unlit := add_material(&renderer, unlit, {renderer.white_texture}, Unlit_Params{base_color = 1})
    lamp_unlit  := add_material(&renderer, unlit, {renderer.white_texture}, Unlit_Params{base_color = {5, 5, 5, 1}}) // far above 1, so it glows
    face_unlit  := add_material(&renderer, unlit, {face_texture}, Unlit_Params{base_color = 1})
    checkerboard_lit := add_material(&renderer, lit, {checkerboard_texture, renderer.flat_normal_texture}, Lit_Params{base_color = 1, specular = 0.2, roughness = 0.5, uv_scale = 1})

    // glTF models bring their own meshes and lit materials
    duck_model := add_model(&renderer, "../assets/models/duck/Duck.gltf", lit)
    gltf_cube  := add_model(&renderer, "../assets/models/cube/Cube.gltf", lit)

    // THE SCENE. Each block below is a complete one: its light, entities and camera.
    // Exactly one must be active. To switch, comment one out and uncomment the other,
    // by changing the lines around them: "/*" and "*/" comment a block out, and
    // "// /*" and "// */" make it active.

    // Scene 1: the default scene. This ideally really shouldn't change ever.
    ///*
    renderer.ambient_light = {0.03, 0.03, 0.03}
    renderer.sun = {direction = {0.5, -1, -0.6}, color = {1, 0.95, 0.85}, intensity = 0.6, casts_shadows = true}

    floor := add_entity(&registry)
    add_component(&registry.transforms, floor, make_transform(position = {0, 0, 0}, scale = {7, 0.15, 7}))
    add_component(&registry.renderables, floor, Renderable{mesh = cube_mesh, material = checkerboard_lit})

    add_model_entities(&registry, &renderer, duck_model, make_transform(position = {0.5, 0, 0}))

    lamp := add_entity(&registry)
    add_component(&registry.transforms, lamp, make_transform(position = {-1, 2, 0},
        rotation = linalg.quaternion_from_euler_angles_f32(45 * math.RAD_PER_DEG, 45 * math.RAD_PER_DEG, 0, .XYZ), scale = {0.2, 0.2, 0.2}))
    add_component(&registry.renderables, lamp, Renderable{mesh = cube_mesh, material = lamp_unlit})
    add_component(&registry.point_lights, lamp, Point_Light{color = {1, 1, 1}, intensity = 2, range = 5, casts_shadows = true})

    camera := create_camera({0, 1, 6}, fov = 60 * math.RAD_PER_DEG)
    //*/

    // Scene 2: Sponza, a large courtyard. Not in git: see .gitignore for where to get it.
    /*
    renderer.ambient_light = {0.2, 0.23, 0.3} // most of it is in shadow, so it needs far more than scene 1
    renderer.sun = {direction = {0.25, -1, 0.12}, color = {1, 0.95, 0.85}, intensity = 2, casts_shadows = true}

    renderer.skybox.texture = load_cube_map(renderer.device, {
        .POSITIVEX = "../assets/textures/skybox/right.png",
        .NEGATIVEX = "../assets/textures/skybox/left.png",
        .POSITIVEY = "../assets/textures/skybox/top.png",
        .NEGATIVEY = "../assets/textures/skybox/bottom.png",
        .POSITIVEZ = "../assets/textures/skybox/front.png",
        .NEGATIVEZ = "../assets/textures/skybox/back.png",
    })

    sponza_model := add_model(&renderer, "../assets/models/sponza/Sponza.gltf", lit, lit_cutout)
    add_model_entities(&registry, &renderer, sponza_model, make_transform(position = {0, 0, 0}))

    camera := create_camera({8, 1.7, 0}, fov = 60 * math.RAD_PER_DEG)
    rotate_camera(&camera, -90 * math.RAD_PER_DEG, 0) // look down the length of the courtyard
    */

    // Create an input struct and a clock--the remaining pre-main loop necessities.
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

        // Everything that changes transforms goes above this line, and everything that draws goes below
        update_world_matrices(&registry.transforms)

        lights := gather_lights(renderer.sun, renderer.ambient_light,
            &registry.transforms, &registry.point_lights, &registry.spot_lights)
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

/*create_default_scene :: proc(registry: ^Registry) {
    floor := add_entity(registry)
    add_component(registry.transforms, floor, make_transform(position = {0, 0, 0}, scale = {5, 0.2, 5}))
    add_component(registry.renderable, floor, Renderable{})
}*/
