package main

import "core:fmt"
import "core:log"
import "core:mem"
import "core:math"
import "core:math/linalg"
import sdl "vendor:sdl3"
import stbi "vendor:stb/image"

Vertex :: struct {
    position: [3]f32,
    color:    [3]f32,
    uv:       [2]f32,
}

// Mirrors struct Frame_Uniforms in assets/shaders/include/common.hlsl. Change both together.
// Pushed once per frame to slot 0 of both stages.
Frame_Uniforms :: struct {
    view_projection: matrix[4,4]f32,
    camera_position: [3]f32,
    time:            f32,            // fills out camera_position's 16-byte row
}

// Material params for textured.hlsl. Mirrors its Material_Params cbuffer.
// Convention: a shader's params struct is named <Shader_Name>_Params.
Textured_Params :: struct {
    tint: [4]f32,
}

// TEMPORARY (build step 5 test scene): params for flat_color.hlsl. Delete with the test scene.
Flat_Color_Params :: struct {
    color: [4]f32,
}

Pipeline_Desc :: struct {
    vertex_stage, fragment_stage: ^sdl.GPUShader,
    wireframe, double_sided: bool,
}

// Handles are indices into the matching asset array in Renderer.
Mesh_Handle     :: distinct u32
Texture_Handle  :: distinct u32
Shader_Handle   :: distinct u32
Material_Handle :: distinct u32

MAX_MATERIAL_TEXTURES :: 4
MAX_MATERIAL_PARAMS   :: 128

NEAR_PLANE :: 0.1
FAR_PLANE  :: 100.0

// Fly-camera input tuning (see update_fly_camera)
CAMERA_MOVE_SPEED :: 5.0    // units per second
MOUSE_SENSITIVITY :: 0.0025  // radians per pixel of mouse movement

Mesh :: struct {
    vertex_buffer, index_buffer: ^sdl.GPUBuffer,
    num_indices: u32,
}

// A pair of pipelines (fill + wireframe) plus what the shader expects from a material.
Shader :: struct {
    fill_pipeline, wireframe_pipeline: ^sdl.GPUGraphicsPipeline,
    num_textures: u32,  // fragment samplers the shader declares
    params_size:  u32,  // byte size of its Material_Params cbuffer (0 = none)
}

// "Draw with this shader, using these textures and these numbers."
Material :: struct {
    shader:   Shader_Handle,
    textures: [MAX_MATERIAL_TEXTURES]Texture_Handle,
    params:   [MAX_MATERIAL_PARAMS]byte,  // raw contents of the shader's Material_Params cbuffer
}

// Lifetime: until the next resize. Textures sized to the render resolution (currently the swapchain size).
// Everything here is recreated together when that size changes.
// Fixed-size textures (e.g. shadow maps) do NOT belong here.
// The swapchain texture is also a render target, but SDL owns it and it
// changes every frame, so it's acquired per frame instead of stored here.
// Examples of future additons: MSAA, G-buffer, SSAO.
Render_Targets :: struct {
    depth_texture: ^sdl.GPUTexture,
    width, height: u32,
}

// For now an entity is just an index into the parallel component arrays
// (transforms[e], renderables[e]). No removal, no generations.
Entity :: distinct u32

Transform :: struct {
    position: [3]f32,
    rotation: quaternion128,
    scale:    [3]f32,
}

Renderable :: struct {
    mesh:     Mesh_Handle,
    material: Material_Handle,
}

// Lifetime: the whole program. Created by init_renderer, freed by shutdown_renderer.
// One struct per lifetime: things that live shorter get their own struct
// (Render_Targets: until the next resize; per-frame state: locals in render_frame).
Renderer :: struct {
    // Core: everything else is created from these
    window:       ^sdl.Window,
    device:       ^sdl.GPUDevice,
    color_format: sdl.GPUTextureFormat,
    depth_format: sdl.GPUTextureFormat,

    // Built on the core
    default_sampler: ^sdl.GPUSampler,  // used for every texture
    show_wireframe:  bool,             // global debug toggle (F1)
    targets:         Render_Targets,   // own lifetime; created lazily once the swapchain size is known

    // Asset storage, indexed by handle. Nothing is ever removed.
    // These have their own (per-content) lifetime and move out into an Assets
    // struct together with the asset manager.
    meshes:    [dynamic]Mesh,
    textures:  [dynamic]^sdl.GPUTexture,
    shaders:   [dynamic]Shader,
    materials: [dynamic]Material,
}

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

init_renderer :: proc(window_name: cstring, debug_mode: bool) -> (r: Renderer) {
    if !sdl.Init({.VIDEO}) do log.panicf("Failed to initialize SDL3! %s", sdl.GetError())

    r.window = sdl.CreateWindow(window_name, 1280, 720, {.RESIZABLE, .HIGH_PIXEL_DENSITY})
    if r.window == nil do log.panicf("Failed to create a window! %s", sdl.GetError())

    r.device = sdl.CreateGPUDevice({.SPIRV}, debug_mode, nil)
    if r.device == nil do log.panicf("Failed to create a GPU device! %s", sdl.GetError())

    if !sdl.ClaimWindowForGPUDevice(r.device, r.window) {
        log.panicf("Failed to claim a window for GPU device! %s", sdl.GetError())
    }

    if !sdl.WindowSupportsGPUSwapchainComposition(r.device, r.window, .SDR_LINEAR) {
        log.panicf("GPU does not support an sRGB (SDR_LINEAR) swapchain!")
    }
    if !sdl.SetGPUSwapchainParameters(r.device, r.window, .SDR_LINEAR, .VSYNC) {
        log.panicf("Failed to set swapchain parameters! %s", sdl.GetError())
    }

    r.color_format = sdl.GetGPUSwapchainTextureFormat(r.device, r.window)

    if sdl.GPUTextureSupportsFormat(r.device, .D32_FLOAT, .D2, {.DEPTH_STENCIL_TARGET}) {
        r.depth_format = .D32_FLOAT
    } else if sdl.GPUTextureSupportsFormat(r.device, .D24_UNORM, .D2, {.DEPTH_STENCIL_TARGET}) {
        r.depth_format = .D24_UNORM
    } else {
        r.depth_format = .D16_UNORM
    }

    r.default_sampler = sdl.CreateGPUSampler(r.device, {
        min_filter     = .LINEAR,     // .NEAREST for pixel art
        mag_filter     = .LINEAR,
        mipmap_mode    = .LINEAR,
        address_mode_u = .REPEAT,     // or .CLAMP_TO_EDGE, .MIRRORED_REPEAT
        address_mode_v = .REPEAT,
        address_mode_w = .REPEAT,
    })
    if r.default_sampler == nil do log.panicf("Failed to create sampler! %s", sdl.GetError())

    return
}

// Releases everything in reverse order of creation; the device and window go last.
shutdown_renderer :: proc(r: ^Renderer) {
    device := r.device
    for shader in r.shaders {
        sdl.ReleaseGPUGraphicsPipeline(device, shader.wireframe_pipeline)
        sdl.ReleaseGPUGraphicsPipeline(device, shader.fill_pipeline)
    }
    for texture in r.textures do sdl.ReleaseGPUTexture(device, texture)
    for mesh in r.meshes do destroy_mesh(device, mesh)
    delete(r.materials)
    delete(r.shaders)
    delete(r.textures)
    delete(r.meshes)
    destroy_render_targets(device, r.targets)
    sdl.ReleaseGPUSampler(device, r.default_sampler)

    sdl.ReleaseWindowFromGPUDevice(device, r.window)
    sdl.DestroyGPUDevice(device)
    sdl.DestroyWindow(r.window)
    sdl.Quit()
}

add_mesh :: proc(r: ^Renderer, vertices: []Vertex, indices: []u16) -> Mesh_Handle {
    append(&r.meshes, create_mesh(r.device, vertices, indices))
    return Mesh_Handle(len(r.meshes) - 1)
}

add_texture :: proc(r: ^Renderer, file_path: cstring, srgb := true) -> Texture_Handle {
    append(&r.textures, load_texture(r.device, file_path, srgb))
    return Texture_Handle(len(r.textures) - 1)
}

// Loads build/shaders/<name>.vert.spv and <name>.frag.spv (as produced by run.sh)
// and creates fill + wireframe pipelines from them.
// Every shader follows the uniform slot convention in include/common.hlsl,
// so both stages always get 2 uniform buffers.
add_shader :: proc(r: ^Renderer, name: string, num_textures: u32, params_size: u32,
    double_sided := false) -> Shader_Handle {

    assert(num_textures <= MAX_MATERIAL_TEXTURES && params_size <= MAX_MATERIAL_PARAMS)

    vert_path := fmt.ctprintf("shaders/%s.vert.spv", name)
    frag_path := fmt.ctprintf("shaders/%s.frag.spv", name)
    vert_stage := load_shader_stage(r.device, vert_path, .VERTEX, "vertex_main", num_uniform_buffers = 2)
    frag_stage := load_shader_stage(r.device, frag_path, .FRAGMENT, "fragment_main", num_uniform_buffers = 2,
        num_samplers = num_textures)

    shader := Shader{num_textures = num_textures, params_size = params_size}
    shader.fill_pipeline = create_pipeline(r, {
        vertex_stage   = vert_stage,
        fragment_stage = frag_stage,
        double_sided   = double_sided,
    })
    shader.wireframe_pipeline = create_pipeline(r, {
        vertex_stage   = vert_stage,
        fragment_stage = frag_stage,
        double_sided   = double_sided,
        wireframe      = true,
    })

    // The pipelines have their own compiled copies, so we no longer need these
    sdl.ReleaseGPUShader(r.device, vert_stage)
    sdl.ReleaseGPUShader(r.device, frag_stage)

    append(&r.shaders, shader)
    return Shader_Handle(len(r.shaders) - 1)
}

// params must be the Odin struct mirroring the shader's Material_Params cbuffer
// (or struct{}{} for a shader without one). Watch the 16-byte packing rules.
add_material :: proc(r: ^Renderer, shader: Shader_Handle, textures: []Texture_Handle, params: $T) -> Material_Handle {
    #assert(size_of(T) <= MAX_MATERIAL_PARAMS)
    params := params
    s := r.shaders[shader]
    assert(size_of(T) == int(s.params_size), "add_material: params don't match the shader's params_size")
    assert(len(textures) == int(s.num_textures), "add_material: wrong number of textures for the shader")

    m := Material{shader = shader}
    copy(m.textures[:], textures)
    mem.copy(&m.params, &params, size_of(T))
    append(&r.materials, m)
    return Material_Handle(len(r.materials) - 1)
}

// Always create Transforms with this: a zero-initialized Transform has zero
// scale and an invalid rotation, which makes the object invisible.
make_transform :: proc(position := [3]f32{0, 0, 0},
                       rotation := linalg.QUATERNIONF32_IDENTITY,
                       scale    := [3]f32{1, 1, 1}) -> Transform {
    return {position, rotation, scale}
}

// The only way to add an entity: appends to both arrays so they stay in sync.
add_entity :: proc(transforms: ^[dynamic]Transform, renderables: ^[dynamic]Renderable,
    transform: Transform, renderable: Renderable) -> Entity {

    append(transforms, transform)
    append(renderables, renderable)
    return Entity(len(transforms) - 1)
}

transform_matrix :: proc(t: Transform) -> matrix[4,4]f32 {
    return linalg.matrix4_from_trs_f32(t.position, t.rotation, t.scale)
}

// Draws every renderable, then presents the frame.
// What gets drawn is driven by renderables; transforms are only looked up for them.
// The renderer only sees component slices, never "entities".
render_frame :: proc(r: ^Renderer, cam: Camera, transforms: []Transform, renderables: []Renderable) {
    assert(len(transforms) == len(renderables), "render_frame: component arrays out of sync")

    command_buffer := sdl.AcquireGPUCommandBuffer(r.device)
    if command_buffer == nil do log.panicf("Failed to acquire command buffer! %s", sdl.GetError())

    swapchain_texture: ^sdl.GPUTexture
    swapchain_w, swapchain_h: u32
    if !sdl.WaitAndAcquireGPUSwapchainTexture(command_buffer, r.window, &swapchain_texture,
        &swapchain_w, &swapchain_h) {
        log.panicf("Failed to acquire swapchain texture! %s", sdl.GetError())
    }

    // The swapchain texture is nil when there's nothing to draw to (e.g. the window is minimized).
    // The command buffer must still be submitted.
    if swapchain_texture != nil {
        // Make sure the render targets match the swapchain size
        ensure_render_targets(r, swapchain_w, swapchain_h)

        // Start render pass
        color_target := sdl.GPUColorTargetInfo{
            texture     = swapchain_texture,
            load_op     = .CLEAR,
            clear_color = {0, 0, 0, 1},
            store_op    = .STORE,
        }
        depth_target := sdl.GPUDepthStencilTargetInfo{
            texture          = r.targets.depth_texture,
            clear_depth      = 1.0,
            load_op          = .CLEAR,
            store_op         = .DONT_CARE,
            stencil_load_op  = .DONT_CARE,
            stencil_store_op = .DONT_CARE,
            cycle            = true,
        }
        render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, &depth_target)

        // Frame uniforms: pushed once, and stay in effect for every draw in this command buffer.
        // Camera owns the view; the renderer owns the projection, since it knows the aspect ratio.
        aspect     := f32(swapchain_w) / f32(swapchain_h)
        projection := perspective(cam.fov, aspect, NEAR_PLANE, FAR_PLANE)
        frame := Frame_Uniforms{
            view_projection = projection * camera_view_matrix(cam),
            camera_position = cam.position,
            time            = f32(sdl.GetTicks()) / 1000.0,
        }
        sdl.PushGPUVertexUniformData(command_buffer, 0, &frame, size_of(frame))
        sdl.PushGPUFragmentUniformData(command_buffer, 0, &frame, size_of(frame))

        for renderable, i in renderables {
            mat    := r.materials[renderable.material]
            shader := r.shaders[mat.shader]
            model  := transform_matrix(transforms[i])

            sdl.BindGPUGraphicsPipeline(render_pass, shader.wireframe_pipeline if r.show_wireframe else shader.fill_pipeline)

            if shader.num_textures > 0 {
                bindings: [MAX_MATERIAL_TEXTURES]sdl.GPUTextureSamplerBinding
                for i in 0..<shader.num_textures {
                    bindings[i] = {texture = r.textures[mat.textures[i]], sampler = r.default_sampler}
                }
                sdl.BindGPUFragmentSamplers(render_pass, 0, &bindings[0], shader.num_textures)
            }

            sdl.PushGPUVertexUniformData(command_buffer, 1, &model, size_of(model))
            if shader.params_size > 0 {
                sdl.PushGPUFragmentUniformData(command_buffer, 1, &mat.params, shader.params_size)
            }

            draw_mesh(render_pass, r.meshes[renderable.mesh])
        }

        sdl.EndGPURenderPass(render_pass)
    }

    if !sdl.SubmitGPUCommandBuffer(command_buffer) do log.panicf("Failed to submit command buffer! %s", sdl.GetError())
}

// Loads one compiled stage (vertex or fragment). Not to be confused with Shader,
// which is a pair of pipelines built from two stages.
load_shader_stage :: proc(device: ^sdl.GPUDevice, path: cstring, stage: sdl.GPUShaderStage, 
    entrypoint: cstring, num_uniform_buffers: u32 = 0, 
    num_samplers: u32 = 0) -> ^sdl.GPUShader {

    code_size: uint
    code := sdl.LoadFile(path, &code_size)
    if code == nil do log.panicf("Failed to load shader %s! %s", path, sdl.GetError())
    defer sdl.free(code)

    stage_shader := sdl.CreateGPUShader(device, {
        code_size           = code_size,
        code                = cast([^]u8)code,
        entrypoint          = entrypoint,
        format              = {.SPIRV},
        stage               = stage,
        num_uniform_buffers = num_uniform_buffers,
        num_samplers        = num_samplers,
    })
    if stage_shader == nil do log.panicf("Failed to create shader stage %s! %s", path, sdl.GetError())

    return stage_shader
}

perspective :: proc(fovy, aspect, near, far: f32) -> (m: matrix[4,4]f32) {
    f := 1 / math.tan(fovy / 2)
    m[0, 0] = f / aspect
    m[1, 1] = f
    m[2, 2] = far / (near - far)
    m[2, 3] = (near * far) / (near - far)
    m[3, 2] = -1
    return
}

create_depth_texture :: proc(device: ^sdl.GPUDevice, format: sdl.GPUTextureFormat, width, height: u32) -> ^sdl.GPUTexture {
    texture := sdl.CreateGPUTexture(device, {
        type                 = .D2,
        format               = format,
        usage                = {.DEPTH_STENCIL_TARGET},
        width                = width,
        height               = height,
        layer_count_or_depth = 1,
        num_levels           = 1,
    })
    if texture == nil do log.panicf("Failed to create depth texture! %s", sdl.GetError())
    return texture
}

create_pipeline :: proc(r: ^Renderer, desc: Pipeline_Desc) -> (^sdl.GPUGraphicsPipeline) {
    color_target_description := sdl.GPUColorTargetDescription{format = r.color_format}

    // Every pipeline uses the Vertex layout for now. When a second vertex
    // format shows up, this is what moves into Pipeline_Desc.
    vertex_buffer_description := sdl.GPUVertexBufferDescription{
        slot       = 0,
        pitch      = size_of(Vertex),
        input_rate = .VERTEX,
    }
    vertex_attributes := [3]sdl.GPUVertexAttribute{
        {location = 0, buffer_slot = 0, format = .FLOAT3, offset = u32(offset_of(Vertex, position))},
        {location = 1, buffer_slot = 0, format = .FLOAT3, offset = u32(offset_of(Vertex, color))},
        {location = 2, buffer_slot = 0, format = .FLOAT2, offset = u32(offset_of(Vertex, uv))},
    }

    pipeline := sdl.CreateGPUGraphicsPipeline(r.device, {
        vertex_shader   = desc.vertex_stage,
        fragment_shader = desc.fragment_stage,
        primitive_type  = .TRIANGLELIST,
        vertex_input_state = {
            vertex_buffer_descriptions = &vertex_buffer_description,
            num_vertex_buffers         = 1,
            vertex_attributes          = &vertex_attributes[0],
            num_vertex_attributes      = len(vertex_attributes),
        },
        rasterizer_state = {
            fill_mode         = .LINE if desc.wireframe else .FILL,
            cull_mode         = .NONE if desc.double_sided else .BACK,
            front_face        = .COUNTER_CLOCKWISE,
            enable_depth_clip = true,
        },
        depth_stencil_state = {
            enable_depth_test  = true,
            enable_depth_write = true,
            compare_op         = .LESS,
        },
        target_info = {
            num_color_targets         = 1,
            color_target_descriptions = &color_target_description,
            has_depth_stencil_target  = true,
            depth_stencil_format      = r.depth_format,
        },
    })
    if pipeline == nil do log.panicf("Failed to create graphics pipeline! %s", sdl.GetError())

    return pipeline
}

make_cube :: proc() -> (vertices: [24]Vertex, indices: [36]u16) {
    vertices = [24]Vertex{
        // +Z (front), red
        {position = {-0.5, -0.5,  0.5}, color = {1, 0, 0}},
        {position = { 0.5, -0.5,  0.5}, color = {1, 0, 0}},
        {position = { 0.5,  0.5,  0.5}, color = {1, 0, 0}},
        {position = {-0.5,  0.5,  0.5}, color = {1, 0, 0}},
        // -Z (back), green
        {position = { 0.5, -0.5, -0.5}, color = {0, 1, 0}},
        {position = {-0.5, -0.5, -0.5}, color = {0, 1, 0}},
        {position = {-0.5,  0.5, -0.5}, color = {0, 1, 0}},
        {position = { 0.5,  0.5, -0.5}, color = {0, 1, 0}},
        // +X (right), blue
        {position = { 0.5, -0.5,  0.5}, color = {0, 0, 1}},
        {position = { 0.5, -0.5, -0.5}, color = {0, 0, 1}},
        {position = { 0.5,  0.5, -0.5}, color = {0, 0, 1}},
        {position = { 0.5,  0.5,  0.5}, color = {0, 0, 1}},
        // -X (left), yellow
        {position = {-0.5, -0.5, -0.5}, color = {1, 1, 0}},
        {position = {-0.5, -0.5,  0.5}, color = {1, 1, 0}},
        {position = {-0.5,  0.5,  0.5}, color = {1, 1, 0}},
        {position = {-0.5,  0.5, -0.5}, color = {1, 1, 0}},
        // +Y (top), magenta
        {position = {-0.5,  0.5,  0.5}, color = {1, 0, 1}},
        {position = { 0.5,  0.5,  0.5}, color = {1, 0, 1}},
        {position = { 0.5,  0.5, -0.5}, color = {1, 0, 1}},
        {position = {-0.5,  0.5, -0.5}, color = {1, 0, 1}},
        // -Y (bottom), cyan
        {position = {-0.5, -0.5, -0.5}, color = {0, 1, 1}},
        {position = { 0.5, -0.5, -0.5}, color = {0, 1, 1}},
        {position = { 0.5, -0.5,  0.5}, color = {0, 1, 1}},
        {position = {-0.5, -0.5,  0.5}, color = {0, 1, 1}},
    }

    // Each face's 4 vertices go bottom-left, bottom-right, top-right, top-left (seen from outside).
    // UV (0,0) is the TOP-left of the image, so the bottom of the face gets v = 1.
    face_uvs := [4][2]f32{{0, 1}, {1, 1}, {1, 0}, {0, 0}}
    for i in 0..<len(vertices) {
        vertices[i].uv = face_uvs[i % 4]
    }

    // Every face uses the same pattern as the quad: (0,1,2), (2,3,0), shifted by 4 per face
    for face in 0..<6 {
        base := u16(face * 4)
        i    := face * 6
        indices[i + 0] = base + 0
        indices[i + 1] = base + 1
        indices[i + 2] = base + 2
        indices[i + 3] = base + 2
        indices[i + 4] = base + 3
        indices[i + 5] = base + 0
    }

    return
}

// NOTE: This is currently tied to whatever our current Vertex layout is--we'll need to refactor
// this eventually when we want to support any arbitrary vertex layout.
create_mesh :: proc(device: ^sdl.GPUDevice, vertices: []Vertex, indices: []u16) -> (Mesh) {
    assert(len(vertices) > 0 && len(indices) > 0, "create_mesh: empty mesh")

    vertices_size := u32(len(vertices) * size_of(Vertex))
    indices_size  := u32(len(indices) * size_of(u16))

    // Create vertex and index buffers
    vertex_buffer := sdl.CreateGPUBuffer(device, {
        usage = {.VERTEX},
        size  = vertices_size,
    })
    if vertex_buffer == nil do log.panicf("Failed to create vertex buffer! %s", sdl.GetError())
 
    index_buffer := sdl.CreateGPUBuffer(device, {
        usage = {.INDEX},
        size  = indices_size,
    })
    if index_buffer == nil do log.panicf("Failed to create index buffer! %s", sdl.GetError())

    // Create a transfer buffer
    transfer_buffer := sdl.CreateGPUTransferBuffer(device, {
        usage = .UPLOAD,
        size  = vertices_size + indices_size,
    })
    if transfer_buffer == nil do log.panicf("Failed to create transfer buffer! %s", sdl.GetError())
    defer sdl.ReleaseGPUTransferBuffer(device, transfer_buffer)

    // Upload mesh data from CPU to transfer buffer
    mapped := sdl.MapGPUTransferBuffer(device, transfer_buffer, false)
    if mapped == nil do log.panicf("Failed to map transfer buffer! %s", sdl.GetError())
    transfer_data := cast([^]byte)mapped

    mem.copy(&transfer_data[0], raw_data(vertices), int(vertices_size))
    mem.copy(&transfer_data[vertices_size], raw_data(indices), int(indices_size))

    sdl.UnmapGPUTransferBuffer(device, transfer_buffer)

    // Upload mesh data from transfer buffer to GPU
    upload_command := sdl.AcquireGPUCommandBuffer(device)
    if upload_command == nil do log.panicf("Failed to acquire upload command buffer! %s", sdl.GetError())

    copy_pass := sdl.BeginGPUCopyPass(upload_command)
    sdl.UploadToGPUBuffer(copy_pass,
        {transfer_buffer = transfer_buffer, offset = 0},
        {buffer = vertex_buffer, offset = 0, size = vertices_size},
        false,
    )
    sdl.UploadToGPUBuffer(copy_pass,
        {transfer_buffer = transfer_buffer, offset = vertices_size},
        {buffer = index_buffer, offset = 0, size = indices_size},
        false,
    )
    sdl.EndGPUCopyPass(copy_pass)
    if !sdl.SubmitGPUCommandBuffer(upload_command) do log.panicf("Failed to submit upload! %s", sdl.GetError())

    return Mesh{
        vertex_buffer = vertex_buffer,
        index_buffer = index_buffer,
        num_indices = u32(len(indices)),
    }
}

destroy_mesh :: proc(device: ^sdl.GPUDevice, mesh: Mesh) {
    sdl.ReleaseGPUBuffer(device, mesh.vertex_buffer)
    sdl.ReleaseGPUBuffer(device, mesh.index_buffer)
}

draw_mesh :: proc(render_pass: ^sdl.GPURenderPass, mesh: Mesh) {
    vertex_binding := sdl.GPUBufferBinding{buffer = mesh.vertex_buffer, offset = 0}
    sdl.BindGPUVertexBuffers(render_pass, 0, &vertex_binding, 1)
    sdl.BindGPUIndexBuffer(render_pass, {buffer = mesh.index_buffer, offset = 0}, ._16BIT)
    sdl.DrawGPUIndexedPrimitives(render_pass, mesh.num_indices, 1, 0, 0, 0)
}

// Makes r.targets match the given size. Safe to call every frame: does nothing if the size hasn't changed.
ensure_render_targets :: proc(r: ^Renderer, width, height: u32) {
    targets := &r.targets
    if targets.depth_texture != nil && targets.width == width && targets.height == height do return

    destroy_render_targets(r.device, targets^)
    targets.depth_texture = create_depth_texture(r.device, r.depth_format, width, height)
    targets.width, targets.height = width, height
}

destroy_render_targets :: proc(device: ^sdl.GPUDevice, targets: Render_Targets) {
    if targets.depth_texture != nil do sdl.ReleaseGPUTexture(device, targets.depth_texture)
}

upload_texture :: proc(device: ^sdl.GPUDevice, texture: ^sdl.GPUTexture, pixels: [^]u8, tex_w, tex_h: i32) {
    tex_size : u32 = u32(tex_w * tex_h * 4)

    // Create a transfer buffer
    transfer_buffer := sdl.CreateGPUTransferBuffer(device, {
        usage = .UPLOAD,
        size  = tex_size,
    })
    if transfer_buffer == nil do log.panicf("Failed to create transfer buffer! %s", sdl.GetError())
    defer sdl.ReleaseGPUTransferBuffer(device, transfer_buffer)

    // Upload texture data from CPU to transfer buffer
    mapped := sdl.MapGPUTransferBuffer(device, transfer_buffer, false)
    if mapped == nil do log.panicf("Failed to map transfer buffer! %s", sdl.GetError())
    transfer_data := cast([^]byte)mapped

    mem.copy(&transfer_data[0], pixels, int(tex_size))

    sdl.UnmapGPUTransferBuffer(device, transfer_buffer)

    // Upload mesh data from transfer buffer to GPU
    upload_command := sdl.AcquireGPUCommandBuffer(device)
    if upload_command == nil do log.panicf("Failed to acquire upload command buffer! %s", sdl.GetError())

    copy_pass := sdl.BeginGPUCopyPass(upload_command)
    sdl.UploadToGPUTexture(copy_pass,
        {transfer_buffer = transfer_buffer, offset = 0},
        {texture = texture, w = u32(tex_w), h = u32(tex_h), d = 1},
        false,
    )
    sdl.EndGPUCopyPass(copy_pass)
    if !sdl.SubmitGPUCommandBuffer(upload_command) do log.panicf("Failed to submit upload! %s", sdl.GetError())
}

load_texture :: proc(device: ^sdl.GPUDevice, file_path: cstring, srgb := true) -> (^sdl.GPUTexture) {
    width, height, channels: i32
    pixels := stbi.load(file_path, &width, &height, &channels, 4)
    if pixels == nil do log.panicf("Failed to load texture! %s", stbi.failure_reason())

    defer stbi.image_free(pixels)

    texture := sdl.CreateGPUTexture(device, {
        type                 = .D2,
        format               = .R8G8B8A8_UNORM_SRGB if srgb else .R8G8B8A8_UNORM,
        usage                = {.SAMPLER},
        width                = u32(width),
        height               = u32(height),
        layer_count_or_depth = 1,
        num_levels           = 1,
    })
    if texture == nil do log.panicf("Failed to create texture! %s", sdl.GetError())

    upload_texture(device, texture, pixels, width, height)
    return texture
}

