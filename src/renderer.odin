package main

// The renderer: the Renderer struct (whole-program lifetime), render targets
// (until the next resize), pipelines, and render_frame.

import "core:log"
import "core:math"
import sdl "vendor:sdl3"

// Mirrors struct Frame_Uniforms in assets/shaders/include/common.hlsl. Change both together.
// Pushed once per frame to slot 0 of both stages.
Frame_Uniforms :: struct {
    view_projection: matrix[4,4]f32,
    camera_position: [3]f32,
    time:            f32,            // fills out camera_position's 16-byte row
}

// Mirrors cbuffer Object_Uniforms in common.hlsl. Change both together.
// Pushed per object to slot 1 of the vertex stage.
Object_Uniforms :: struct {
    model:         matrix[4,4]f32,
    normal_matrix: matrix[4,4]f32, // a 3x3 matrix stored as 4x4, so both sides agree on the packing
}

Pipeline_Desc :: struct {
    vertex_stage, fragment_stage: ^sdl.GPUShader,
    attributes:              Vertex_Attributes, // one vertex buffer slot per attribute, in enum order
    color_format:            sdl.GPUTextureFormat, // of the texture it draws into; unused if depth_only
    sample_count:            sdl.GPUSampleCount,   // must match the textures it draws into; 1 if left out
    wireframe, double_sided: bool,
    depth_only:              bool, // draws no color (shadow maps, SSAO's depth)
    no_depth:                bool, // doesn't test or write depth (full-screen passes)
    depth_read_only:         bool, // tests depth, but doesn't write it (the sky)
    additive:                bool, // adds its color to what's in the target, instead of replacing it
    alpha_to_coverage:       bool, // the shader's alpha is how much of each pixel it covers: 0.5 fills half of its samples
    depth_bias_slope:        f32,  // pushes depth away, more on steeper surfaces (shadow maps); 0 = off
}

// The scene is drawn in this format: 16-bit floats, so colors can go far above 1 (HDR,
// high dynamic range). render_tonemap turns them into something a screen can show.
HDR_FORMAT :: sdl.GPUTextureFormat.R16G16B16A16_FLOAT

// MSAA: the scene is drawn with 4 samples per pixel, which are averaged into one when its
// pass ends, so the edges of triangles look smooth. Nothing else is multisampled.
SCENE_SAMPLE_COUNT :: sdl.GPUSampleCount._4

NEAR_PLANE :: 0.1
FAR_PLANE  :: 100.0

// Lifetime: until the next resize. Textures sized to the render resolution (currently the swapchain size).
// Everything here is recreated together when that size changes.
// Fixed-size textures (e.g. shadow maps) do NOT belong here.
// The swapchain texture is also a render target, but SDL owns it and it
// changes every frame, so it's acquired per frame instead of stored here.
Render_Targets :: struct {
    // The scene's depth again, with 1 sample per pixel, so SSAO's shaders can read it
    ssao_depth_texture:   ^sdl.GPUTexture,
    ssao_texture:         ^sdl.GPUTexture, // how much ambient light reaches each pixel, in SSAO_FORMAT
    ssao_blurred_texture: ^sdl.GPUTexture, // the same, without the grain

    // The scene is drawn into these two, with SCENE_SAMPLE_COUNT samples per pixel. They're
    // only needed during its pass: shaders can't read multisampled textures.
    msaa_color_texture: ^sdl.GPUTexture, // in HDR_FORMAT
    msaa_depth_texture: ^sdl.GPUTexture,

    scene_texture: ^sdl.GPUTexture, // the finished scene, in HDR_FORMAT: the average of msaa_color_texture's samples

    // Blurred copies of the scene, in HDR_FORMAT. The first is half the scene's size, and
    // each one after it is half the size of the one before (see render_bloom).
    bloom_textures: [BLOOM_LEVELS]^sdl.GPUTexture,

    width, height: u32, // of the screen
}

// Lifetime: the whole program. Created by init_renderer, freed by shutdown_renderer.
// One struct per lifetime: things that live shorter get their own struct
// (Render_Targets: until the next resize; per-frame state: locals in render_frame).
Renderer :: struct {
    // Core: everything else is created from these
    window:       ^sdl.Window,
    device:       ^sdl.GPUDevice,
    color_format: sdl.GPUTextureFormat, // of the swapchain (the screen); the scene uses HDR_FORMAT
    depth_format: sdl.GPUTextureFormat,

    // Built on the core
    default_sampler: ^sdl.GPUSampler,  // used for every texture
    white_texture:   Texture_Handle,   // 1x1 white, for materials without a texture (e.g. glTF base color only)
    flat_normal_texture: Texture_Handle, // 1x1 normal map without bumps, for materials without one
    show_wireframe:  bool,             // global debug toggle (F1)
    vsync:           bool,             // read-only: change it with set_vsync
    bloom_strength:  f32,              // how much of the light spreads out as a glow, 0 to 1. 0 skips the work
    exposure:        f32,              // the scene's brightness is multiplied by this, like a camera's exposure
    tonemap_curve:   Tonemap_Curve,    // how colors too bright for the screen are made to fit
    ssao_enabled:    bool,             // darken ambient light in corners and creases. Off skips the work
    ssao_radius:     f32,              // how far away things can darken a surface, in world units
    ssao_strength:   f32,              // 1 = as calculated, higher = darker
    post:            Post_Process,     // what happens between the finished scene and the screen
    targets:         Render_Targets,   // own lifetime; created lazily once the swapchain size is known
    ssao:            SSAO_Pipelines,   // screen space ambient occlusion

    // Scene-wide lighting. Per scene, like the assets below, so it moves out with them.
    sun:           Directional_Light, // zero intensity (the default) = no sun
    ambient_light: [3]f32,            // light that reaches every surface equally, even in shadow
    skybox:        Skybox,            // no texture (the default) = black
    shadow_maps:   Shadow_Maps,
    light_buffers: Light_Buffers,     // refilled every frame from Light_Data

    // Asset storage, indexed by handle. Nothing is ever removed.
    // These have their own (per-content) lifetime and move out into an Assets
    // struct together with the asset manager.
    meshes:    [dynamic]Mesh,
    textures:  [dynamic]^sdl.GPUTexture,
    shaders:   [dynamic]Shader,
    materials: [dynamic]Material,
    models:    [dynamic]Model,      // refer to meshes and materials above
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
    set_vsync(&r, true)

    r.color_format = sdl.GetGPUSwapchainTextureFormat(r.device, r.window)

    if sdl.GPUTextureSupportsFormat(r.device, .D32_FLOAT, .D2, {.DEPTH_STENCIL_TARGET, .SAMPLER}) {
        r.depth_format = .D32_FLOAT
    } else if sdl.GPUTextureSupportsFormat(r.device, .D24_UNORM, .D2, {.DEPTH_STENCIL_TARGET, .SAMPLER}) {
        r.depth_format = .D24_UNORM
    } else {
        r.depth_format = .D16_UNORM
    }

    if !sdl.GPUTextureSupportsSampleCount(r.device, HDR_FORMAT, SCENE_SAMPLE_COUNT) ||
        !sdl.GPUTextureSupportsSampleCount(r.device, r.depth_format, SCENE_SAMPLE_COUNT) {
        log.panicf("GPU does not support SCENE_SAMPLE_COUNT (%v) samples per pixel!", SCENE_SAMPLE_COUNT)
    }

    r.shadow_maps    = create_shadow_maps(&r)
    r.ssao           = create_ssao_pipelines(&r)
    r.skybox         = create_skybox(&r)
    r.light_buffers  = create_light_buffers(r.device)
    r.post           = create_post_process(&r)
    r.bloom_strength = 0.05
    r.exposure       = 1
    r.ssao_enabled   = true
    r.ssao_radius    = 0.5
    r.ssao_strength  = 2
    r.tonemap_curve  = .Khronos_Neutral

    r.default_sampler = sdl.CreateGPUSampler(r.device, {
        min_filter     = .LINEAR,     // .NEAREST for pixel art
        mag_filter     = .LINEAR,
        mipmap_mode    = .LINEAR,
        address_mode_u = .REPEAT,     // or .CLAMP_TO_EDGE, .MIRRORED_REPEAT
        address_mode_v = .REPEAT,
        address_mode_w = .REPEAT,
        max_lod        = 1000,        // use every mipmap level a texture has (0 would mean only the full-size one)

        // Take up to 16 samples along the direction a surface is tilted away, so
        // floors seen at a shallow angle stay sharp instead of blurring with their mipmaps
        enable_anisotropy = true,
        max_anisotropy    = 16,
    })
    if r.default_sampler == nil do log.panicf("Failed to create sampler! %s", sdl.GetError())

    white_pixel := [4]u8{255, 255, 255, 255}
    append(&r.textures, create_texture(r.device, &white_pixel[0], 1, 1))
    r.white_texture = Texture_Handle(len(r.textures) - 1)

    // Straight out of the surface: (0, 0, 1), stored as a color. Not sRGB, since it's a direction
    flat_normal_pixel := [4]u8{128, 128, 255, 255}
    append(&r.textures, create_texture(r.device, &flat_normal_pixel[0], 1, 1, srgb = false))
    r.flat_normal_texture = Texture_Handle(len(r.textures) - 1)

    return
}

// With vsync, frames wait for the display, so there's no tearing, and the frame rate
// can't go above its refresh rate. Without it, frames are shown as soon as they're
// done. Stays on if the display doesn't support turning it off.
set_vsync :: proc(r: ^Renderer, enabled: bool) {
    mode := sdl.GPUPresentMode.VSYNC // the only one that's always supported
    if !enabled {
        // MAILBOX has no frame rate limit either, but only ever shows whole frames
        if sdl.WindowSupportsGPUPresentMode(r.device, r.window, .IMMEDIATE) {
            mode = .IMMEDIATE
        } else if sdl.WindowSupportsGPUPresentMode(r.device, r.window, .MAILBOX) {
            mode = .MAILBOX
        }
    }
    // SDR_LINEAR: shaders output linear colors, and the swapchain converts them to sRGB
    if !sdl.SetGPUSwapchainParameters(r.device, r.window, .SDR_LINEAR, mode) {
        log.panicf("Failed to set swapchain parameters! %s", sdl.GetError())
    }
    r.vsync = mode == .VSYNC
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
    for model in r.models do delete(model.parts)
    delete(r.models)
    delete(r.materials)
    delete(r.shaders)
    delete(r.textures)
    delete(r.meshes)
    destroy_render_targets(device, r.targets)
    sdl.ReleaseGPUSampler(device, r.default_sampler)

    sdl.ReleaseWindowFromGPUDevice(device, r.window)
    destroy_post_process(device, r.post)
    destroy_light_buffers(device, r.light_buffers)
    destroy_shadow_maps(device, r.shadow_maps)
    destroy_ssao_pipelines(device, r.ssao)
    destroy_skybox(device, r.skybox)
    sdl.DestroyGPUDevice(device)
    sdl.DestroyWindow(r.window)
    sdl.Quit()
}

// Draws every renderable, then presents the frame.
// What gets drawn is driven by the renderables set; each one's transform is
// looked up by entity. Takes only the two component sets it needs; lights
// arrive already gathered (see gather_lights). Call update_world_matrices first.
render_frame :: proc(r: ^Renderer, cam: Camera, time: f32, lights: Light_Data,
    transforms: ^Sparse_Set(Transform), renderables: ^Sparse_Set(Renderable)) {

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
        // Camera owns the view; the renderer owns the projection, since it knows the aspect ratio
        aspect          := f32(swapchain_w) / f32(swapchain_h)
        projection      := perspective(cam.fov, aspect, NEAR_PLANE, FAR_PLANE)
        view_projection := projection * camera_view_matrix(cam)

        // Make sure the render targets match the swapchain size
        ensure_render_targets(r, swapchain_w, swapchain_h)

        lights := lights // parameters can't be assigned to
        if lights.global.sun_casts_shadows {
            lights.global.sun_view_projections = sun_cascades(lights.global.sun_direction, cam, aspect)
        }

        upload_light_buffers(command_buffer, r.device, r.light_buffers, lights)

        render_shadow_maps(command_buffer, r, lights, transforms, renderables)

        if r.ssao_enabled {
            render_depth(command_buffer, r, r.targets.ssao_depth_texture, 0, r.ssao.depth_pipelines,
                view_projection, transforms, renderables)
            render_ssao(command_buffer, r, projection)
        }

        // The scene, drawn with several samples per pixel. When the pass ends, RESOLVE
        // averages them into scene_texture, and the samples are thrown away.
        color_target := sdl.GPUColorTargetInfo{
            texture         = r.targets.msaa_color_texture,
            load_op         = .CLEAR,
            clear_color     = {0, 0, 0, 1},
            store_op        = .RESOLVE,
            resolve_texture = r.targets.scene_texture,
        }
        depth_target := sdl.GPUDepthStencilTargetInfo{
            texture          = r.targets.msaa_depth_texture,
            clear_depth      = 1.0,
            load_op          = .CLEAR,
            store_op         = .DONT_CARE,
            stencil_load_op  = .DONT_CARE,
            stencil_store_op = .DONT_CARE,
            // No cycle here or above: it would keep a second copy of each texture in memory
        }
        render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, &depth_target)

        // Frame uniforms: pushed once, and stay in effect for every draw in this command buffer.
        // render_depth pushes its own to the same slot, so this must come after it.
        frame := Frame_Uniforms{
            view_projection = view_projection,
            camera_position = cam.position,
            time            = time,
        }
        sdl.PushGPUVertexUniformData(command_buffer, 0, &frame, size_of(frame))
        sdl.PushGPUFragmentUniformData(command_buffer, 0, &frame, size_of(frame))

        sdl.PushGPUFragmentUniformData(command_buffer, 2, &lights.global, size_of(lights.global))

        storage_buffers := [NUM_FRAME_STORAGE_BUFFERS]^sdl.GPUBuffer{r.light_buffers.lights, r.light_buffers.shadow_views}
        sdl.BindGPUFragmentStorageBuffers(render_pass, 0, &storage_buffers[0], NUM_FRAME_STORAGE_BUFFERS)

        // The first texture slots are these in every shader; the material's textures follow.
        // Without SSAO, its texture holds old or undefined data, so all the ambient light arrives instead.
        ssao_texture := r.targets.ssao_blurred_texture if r.ssao_enabled else r.textures[r.white_texture]
        frame_bindings := [NUM_FRAME_TEXTURES]sdl.GPUTextureSamplerBinding{
            {texture = r.shadow_maps.sun_texture,  sampler = r.shadow_maps.sampler},
            {texture = r.shadow_maps.view_texture, sampler = r.shadow_maps.sampler},
            {texture = ssao_texture,               sampler = r.post.sampler},
        }
        sdl.BindGPUFragmentSamplers(render_pass, 0, &frame_bindings[0], NUM_FRAME_TEXTURES)

        for renderable, i in renderables.components {
            entity    := renderables.entities[i]
            transform := get_component(transforms, entity)
            if transform == nil do log.panicf("render_frame: %v has a Renderable but no Transform", entity)

            mat    := r.materials[renderable.material]
            shader := r.shaders[mat.shader]
            object := Object_Uniforms{
                model         = transform.world,
                normal_matrix = transform_normal_matrix(transform.world),
            }

            sdl.BindGPUGraphicsPipeline(render_pass, shader.wireframe_pipeline if r.show_wireframe else shader.fill_pipeline)

            bindings: [MAX_MATERIAL_TEXTURES]sdl.GPUTextureSamplerBinding
            for texture, slot in mat.textures {
                bindings[slot] = {texture = r.textures[texture], sampler = r.default_sampler}
            }
            sdl.BindGPUFragmentSamplers(render_pass, NUM_FRAME_TEXTURES, &bindings[0], MAX_MATERIAL_TEXTURES)

            sdl.PushGPUVertexUniformData(command_buffer, 1, &object, size_of(object))
            if shader.params_size > 0 {
                sdl.PushGPUFragmentUniformData(command_buffer, 1, &mat.params, shader.params_size)
            }

            draw_mesh(render_pass, r.meshes[renderable.mesh], shader.attributes)
        }

        // Last, so it only costs anything where nothing else was drawn
        if r.skybox.texture != nil do draw_skybox(command_buffer, render_pass, r, cam, projection)

        sdl.EndGPURenderPass(render_pass)

        if r.bloom_strength > 0 do render_bloom(command_buffer, r)
        render_tonemap(command_buffer, r, swapchain_texture)

        render_debug_ui(command_buffer, swapchain_texture)
    }

    if !sdl.SubmitGPUCommandBuffer(command_buffer) do log.panicf("Failed to submit command buffer! %s", sdl.GetError())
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

// A texture that a render pass draws into, unlike create_texture's, which is filled from
// pixels. The usage says whether it holds color or depth, and .SAMPLER is added if a later
// pass reads it. More than one layer makes it a texture array: separate images of the same size in one texture.
create_render_target :: proc(device: ^sdl.GPUDevice, format: sdl.GPUTextureFormat, usage: sdl.GPUTextureUsageFlags,
    width, height: u32, num_layers: u32 = 1, sample_count := sdl.GPUSampleCount._1) -> ^sdl.GPUTexture {
    texture := sdl.CreateGPUTexture(device, {
        type                 = .D2_ARRAY if num_layers > 1 else .D2,
        format               = format,
        usage                = usage,
        width                = width,
        height               = height,
        layer_count_or_depth = num_layers,
        num_levels           = 1,
        sample_count         = sample_count,
    })
    if texture == nil do log.panicf("Failed to create render target! %s", sdl.GetError())
    return texture
}

create_pipeline :: proc(r: ^Renderer, desc: Pipeline_Desc) -> (^sdl.GPUGraphicsPipeline) {
    color_target_description := sdl.GPUColorTargetDescription{format = desc.color_format}
    if desc.additive {
        // The new color times 1, plus the target's color times 1
        color_target_description.blend_state = {
            enable_blend          = true,
            src_color_blendfactor = .ONE,
            dst_color_blendfactor = .ONE,
            color_blend_op        = .ADD,
            src_alpha_blendfactor = .ONE,
            dst_alpha_blendfactor = .ZERO,
            alpha_blend_op        = .ADD,
        }
    }

    // Separate streams: each attribute the shader reads gets its own buffer slot
    // (packed from 0, in enum order) and starts at offset 0 in its own buffer.
    // The location comes from the enum value; draw_mesh binds buffers in the same order.
    buffer_descriptions: [len(Vertex_Attribute)]sdl.GPUVertexBufferDescription
    vertex_attributes:   [len(Vertex_Attribute)]sdl.GPUVertexAttribute
    num_slots: u32 = 0
    for attribute in desc.attributes {
        buffer_descriptions[num_slots] = {
            slot       = num_slots,
            pitch      = VERTEX_ATTRIBUTE_SIZE[attribute],
            input_rate = .VERTEX,
        }
        vertex_attributes[num_slots] = {
            location    = u32(attribute),
            buffer_slot = num_slots,
            format      = VERTEX_ATTRIBUTE_FORMAT[attribute],
            offset      = 0,
        }
        num_slots += 1
    }

    pipeline := sdl.CreateGPUGraphicsPipeline(r.device, {
        vertex_shader   = desc.vertex_stage,
        fragment_shader = desc.fragment_stage,
        primitive_type  = .TRIANGLELIST,
        vertex_input_state = {
            vertex_buffer_descriptions = &buffer_descriptions[0],
            num_vertex_buffers         = num_slots,
            vertex_attributes          = &vertex_attributes[0],
            num_vertex_attributes      = num_slots,
        },
        rasterizer_state = {
            fill_mode         = .LINE if desc.wireframe else .FILL,
            cull_mode         = .NONE if desc.double_sided else .BACK,
            front_face        = .COUNTER_CLOCKWISE,
            enable_depth_clip = true,
            enable_depth_bias = desc.depth_bias_slope != 0,
            depth_bias_slope_factor = desc.depth_bias_slope,
        },
        multisample_state = {sample_count = desc.sample_count, enable_alpha_to_coverage = desc.alpha_to_coverage},
        depth_stencil_state = {
            enable_depth_test  = !desc.no_depth,
            enable_depth_write = !desc.no_depth && !desc.depth_read_only,
            // OR_EQUAL: the sky is exactly as far away as an empty pixel
            compare_op         = .LESS_OR_EQUAL if desc.depth_read_only else .LESS,
        },
        target_info = {
            num_color_targets         = 0 if desc.depth_only else 1,
            color_target_descriptions = &color_target_description,
            has_depth_stencil_target  = !desc.no_depth,
            depth_stencil_format      = r.depth_format,
        },
    })
    if pipeline == nil do log.panicf("Failed to create graphics pipeline! %s", sdl.GetError())

    return pipeline
}

// attributes is what the shader reads (Shader.attributes). Binds just those
// streams, in the same slot order create_pipeline used. Extra streams the mesh
// has are simply not bound.
draw_mesh :: proc(render_pass: ^sdl.GPURenderPass, mesh: Mesh, attributes: Vertex_Attributes) {
    missing := attributes - mesh.attributes
    if missing != {} do log.panicf("draw_mesh: the shader reads %v, which the mesh doesn't have", missing)

    bindings: [len(Vertex_Attribute)]sdl.GPUBufferBinding
    num_slots: u32 = 0
    for attribute in attributes {
        bindings[num_slots] = {buffer = mesh.vertex_buffers[attribute], offset = 0}
        num_slots += 1
    }
    sdl.BindGPUVertexBuffers(render_pass, 0, &bindings[0], num_slots)
    sdl.BindGPUIndexBuffer(render_pass, {buffer = mesh.index_buffer, offset = 0}, ._32BIT)
    sdl.DrawGPUIndexedPrimitives(render_pass, mesh.num_indices, 1, 0, 0, 0)
}

// Makes r.targets match the given size. Safe to call every frame: does nothing if the size hasn't changed.
ensure_render_targets :: proc(r: ^Renderer, width, height: u32) {
    targets := &r.targets
    if targets.scene_texture != nil && targets.width == width && targets.height == height do return

    destroy_render_targets(r.device, targets^)
    targets.ssao_depth_texture = create_render_target(r.device, r.depth_format, {.DEPTH_STENCIL_TARGET, .SAMPLER}, width, height)
    targets.ssao_texture = create_render_target(r.device, SSAO_FORMAT, {.COLOR_TARGET, .SAMPLER}, width, height)
    targets.ssao_blurred_texture = create_render_target(r.device, SSAO_FORMAT, {.COLOR_TARGET, .SAMPLER}, width, height)
    targets.msaa_color_texture = create_render_target(r.device, HDR_FORMAT, {.COLOR_TARGET}, width, height,
        sample_count = SCENE_SAMPLE_COUNT)
    targets.msaa_depth_texture = create_render_target(r.device, r.depth_format, {.DEPTH_STENCIL_TARGET}, width, height,
        sample_count = SCENE_SAMPLE_COUNT)
    targets.scene_texture = create_render_target(r.device, HDR_FORMAT, {.COLOR_TARGET, .SAMPLER}, width, height)
    for &texture, i in targets.bloom_textures {
        shift := uint(i + 1) // each one halves the size once more, but never below 1 pixel
        texture = create_render_target(r.device, HDR_FORMAT, {.COLOR_TARGET, .SAMPLER}, max(width >> shift, 1), max(height >> shift, 1))
    }
    targets.width, targets.height = width, height
}

destroy_render_targets :: proc(device: ^sdl.GPUDevice, targets: Render_Targets) {
    if targets.ssao_depth_texture != nil do sdl.ReleaseGPUTexture(device, targets.ssao_depth_texture)
    if targets.ssao_texture != nil do sdl.ReleaseGPUTexture(device, targets.ssao_texture)
    if targets.ssao_blurred_texture != nil do sdl.ReleaseGPUTexture(device, targets.ssao_blurred_texture)
    if targets.msaa_color_texture != nil do sdl.ReleaseGPUTexture(device, targets.msaa_color_texture)
    if targets.msaa_depth_texture != nil do sdl.ReleaseGPUTexture(device, targets.msaa_depth_texture)
    if targets.scene_texture != nil      do sdl.ReleaseGPUTexture(device, targets.scene_texture)
    for texture in targets.bloom_textures {
        if texture != nil do sdl.ReleaseGPUTexture(device, texture)
    }
}
