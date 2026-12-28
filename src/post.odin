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
    exposure:       f32,
    curve:          Tonemap_Curve,
    bloom_strength: f32,
    bloom_levels:   f32,
}

// How many times bloom halves the image. Each level doubles how far the widest glow reaches.
BLOOM_LEVELS :: 6

// Lifetime: the whole program.
Post_Process :: struct {
    bloom_downsample_pipeline: ^sdl.GPUGraphicsPipeline,
    bloom_upsample_pipeline:   ^sdl.GPUGraphicsPipeline, // adds to its target instead of replacing it
    tonemap_pipeline:          ^sdl.GPUGraphicsPipeline,
    sampler:                   ^sdl.GPUSampler, // smooth, and never wraps around to the opposite edge
}

create_post_process :: proc(r: ^Renderer) -> (post: Post_Process) {
    post.bloom_downsample_pipeline = create_fullscreen_pipeline(r, "shaders/bloom_downsample.frag.spv", HDR_FORMAT,
        num_textures = 1)
    post.bloom_upsample_pipeline = create_fullscreen_pipeline(r, "shaders/bloom_upsample.frag.spv", HDR_FORMAT,
        num_textures = 1, additive = true)
    post.tonemap_pipeline = create_fullscreen_pipeline(r, "shaders/tonemap.frag.spv", r.color_format,
        num_textures = 2, num_uniform_buffers = 1)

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
    sdl.ReleaseGPUGraphicsPipeline(device, post.bloom_upsample_pipeline)
    sdl.ReleaseGPUGraphicsPipeline(device, post.bloom_downsample_pipeline)
}

// A pipeline that runs a fragment shader over a whole target of the given format.
@(private="file")
create_fullscreen_pipeline :: proc(r: ^Renderer, frag_path: cstring, target_format: sdl.GPUTextureFormat,
    num_textures: u32, num_uniform_buffers: u32 = 0, additive := false) -> ^sdl.GPUGraphicsPipeline {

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
        additive       = additive,
    })
}

// Bloom: the glow around bright things. Leaves a blurred copy of the scene in
// bloom_textures[0], which render_tonemap mixes into the scene.
//
// A wide blur is slow at full size, so the scene is halved again and again: a small blur
// of a tiny image covers a large part of the screen. Then every level is blurred and added
// onto the next larger one, so the result holds narrow and wide glows together.
render_bloom :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer) {
    levels := &r.targets.bloom_textures

    // Down: the scene to levels[0], levels[0] to levels[1], and so on
    source := r.targets.scene_texture
    for level in levels {
        render_bloom_pass(command_buffer, r, r.post.bloom_downsample_pipeline, source, level, .DONT_CARE)
        source = level
    }

    // Up: the smallest level onto the next larger one, and so on up to levels[0]
    for i := BLOOM_LEVELS - 2; i >= 0; i -= 1 {
        render_bloom_pass(command_buffer, r, r.post.bloom_upsample_pipeline, levels[i + 1], levels[i], .LOAD)
    }
}

// Draws source over the whole of target. load_op: LOAD keeps what's in target, to add to
// it; DONT_CARE is for when every pixel gets overwritten.
@(private="file")
render_bloom_pass :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, pipeline: ^sdl.GPUGraphicsPipeline,
    source, target: ^sdl.GPUTexture, load_op: sdl.GPULoadOp) {

    color_target := sdl.GPUColorTargetInfo{
        texture  = target,
        load_op  = load_op,
        store_op = .STORE,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
    sdl.BindGPUGraphicsPipeline(render_pass, pipeline)

    binding := sdl.GPUTextureSamplerBinding{texture = source, sampler = r.post.sampler}
    sdl.BindGPUFragmentSamplers(render_pass, 0, &binding, 1)

    sdl.DrawGPUPrimitives(render_pass, 3, 1, 0, 0)
    sdl.EndGPURenderPass(render_pass)
}

// Mixes the bloom into the scene, and writes the result to target (the screen), with its
// colors squeezed to fit by r.tonemap_curve.
render_tonemap :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, target: ^sdl.GPUTexture) {
    color_target := sdl.GPUColorTargetInfo{
        texture  = target,
        load_op  = .DONT_CARE, // every pixel gets overwritten
        store_op = .STORE,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
    sdl.BindGPUGraphicsPipeline(render_pass, r.post.tonemap_pipeline)

    // Without bloom, its textures hold old or undefined data, so bind a harmless one instead
    bloom_texture := r.targets.bloom_textures[0] if r.bloom_strength > 0 else r.textures[r.white_texture]
    bindings := [?]sdl.GPUTextureSamplerBinding{
        {texture = r.targets.scene_texture, sampler = r.post.sampler},
        {texture = bloom_texture,           sampler = r.post.sampler},
    }
    sdl.BindGPUFragmentSamplers(render_pass, 0, &bindings[0], len(bindings))

    uniforms := Tonemap_Uniforms{
        exposure       = r.exposure,
        curve          = r.tonemap_curve,
        bloom_strength = r.bloom_strength,
        bloom_levels   = BLOOM_LEVELS,
    }
    sdl.PushGPUFragmentUniformData(command_buffer, 0, &uniforms, size_of(uniforms))

    sdl.DrawGPUPrimitives(render_pass, 3, 1, 0, 0)
    sdl.EndGPURenderPass(render_pass)
}
