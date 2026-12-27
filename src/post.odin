package main

// Post-processing: everything that happens to the finished image of the scene before
// it reaches the screen. Each step is a full-screen pass: one triangle that covers its
// target, so the fragment shader runs once per pixel.
//
// The textures these passes read and write are in Render_Targets, since their size
// depends on the window's.

import "core:log"
import sdl "vendor:sdl3"

// How colors above 1 are made to fit on a screen, which can only show 0 to 1.
// The values must match tonemap.hlsl.
Tonemap_Curve :: enum u32 {
    None,            // cut them off at 1
    Reinhard,        // squeeze every color
    Khronos_Neutral, // squeeze only the bright ones
}

// Matches Tonemap_Uniforms in tonemap.hlsl.
@(private="file")
Tonemap_Uniforms :: struct {
    exposure: f32,
    curve:    Tonemap_Curve,
    _padding: [2]f32,
}

// Lifetime: the whole program.
Post_Process :: struct {
    tonemap_pipeline: ^sdl.GPUGraphicsPipeline,
    sampler:          ^sdl.GPUSampler, // smooth, and never wraps around to the opposite edge
}

create_post_process :: proc(r: ^Renderer) -> (post: Post_Process) {
    post.tonemap_pipeline = create_fullscreen_pipeline(r, "shaders/tonemap.frag.spv", r.color_format,
        num_textures = 1, num_uniform_buffers = 1)

    post.sampler = sdl.CreateGPUSampler(r.device, {
        min_filter     = .LINEAR,
        mag_filter     = .LINEAR,
        address_mode_u = .CLAMP_TO_EDGE,
        address_mode_v = .CLAMP_TO_EDGE,
        address_mode_w = .CLAMP_TO_EDGE,
    })
    if post.sampler == nil do log.panicf("Failed to create sampler! %s", sdl.GetError())
    return
}

destroy_post_process :: proc(device: ^sdl.GPUDevice, post: Post_Process) {
    sdl.ReleaseGPUSampler(device, post.sampler)
    sdl.ReleaseGPUGraphicsPipeline(device, post.tonemap_pipeline)
}

// A pipeline that runs a fragment shader over a whole target of the given format.
@(private="file")
create_fullscreen_pipeline :: proc(r: ^Renderer, frag_path: cstring, target_format: sdl.GPUTextureFormat,
    num_textures: u32, num_uniform_buffers: u32 = 0) -> ^sdl.GPUGraphicsPipeline {

    vert_stage := load_shader_stage(r.device, "shaders/fullscreen.vert.spv", .VERTEX, "vertex_main")
    frag_stage := load_shader_stage(r.device, frag_path, .FRAGMENT, "fragment_main",
        num_uniform_buffers = num_uniform_buffers, num_samplers = num_textures)
    defer sdl.ReleaseGPUShader(r.device, vert_stage)
    defer sdl.ReleaseGPUShader(r.device, frag_stage)

    return create_pipeline(r, {
        vertex_stage   = vert_stage,
        fragment_stage = frag_stage,
        color_format   = target_format,
        double_sided   = true, // which way the triangle faces doesn't matter
        no_depth       = true,
    })
}

// Writes the HDR image to target (the screen), with its colors squeezed to fit by r.tonemap_curve.
render_tonemap :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, target: ^sdl.GPUTexture) {
    color_target := sdl.GPUColorTargetInfo{
        texture  = target,
        load_op  = .DONT_CARE, // every pixel gets overwritten
        store_op = .STORE,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
    sdl.BindGPUGraphicsPipeline(render_pass, r.post.tonemap_pipeline)

    binding := sdl.GPUTextureSamplerBinding{texture = r.targets.scene_texture, sampler = r.post.sampler}
    sdl.BindGPUFragmentSamplers(render_pass, 0, &binding, 1)

    uniforms := Tonemap_Uniforms{exposure = r.exposure, curve = r.tonemap_curve}
    sdl.PushGPUFragmentUniformData(command_buffer, 0, &uniforms, size_of(uniforms))

    sdl.DrawGPUPrimitives(render_pass, 3, 1, 0, 0)
    sdl.EndGPURenderPass(render_pass)
}
