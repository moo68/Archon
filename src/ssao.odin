package main

// SSAO (screen space ambient occlusion): darkens ambient light in corners and creases,
// using only the depth of what's on the screen.

import "core:math/linalg"
import sdl "vendor:sdl3"

// One number per pixel, from 0 to 1
SSAO_FORMAT :: sdl.GPUTextureFormat.R8_UNORM

// In world units. Depth isn't exact, so without this, flat surfaces would block some of
// their own points (the same problem as shadow acne). Too much, and small creases are missed.
SSAO_BIAS :: 0.025

// Lifetime: the whole program. SSAO's textures are in Render_Targets.
SSAO_Pipelines :: struct {
    depth_pipeline: ^sdl.GPUGraphicsPipeline, // draws the scene's depth, as seen by the camera
    ssao_pipeline:  ^sdl.GPUGraphicsPipeline, // turns that depth into ssao_texture
    blur_pipeline:  ^sdl.GPUGraphicsPipeline, // removes the grain from that

    TEMPORARY_view_pipeline: ^sdl.GPUGraphicsPipeline,
}

// Mirrors cbuffer Scene_Depth_Uniforms in assets/shaders/include/scene_depth.hlsl. Change both together.
Scene_Depth_Uniforms :: struct {
    inverse_projection: matrix[4,4]f32,
}

// Mirrors cbuffer SSAO_Uniforms in assets/shaders/ssao.hlsl. Change both together.
SSAO_Uniforms :: struct {
    projection: matrix[4,4]f32,
    radius:     f32,
    bias:       f32,
    _padding:   [2]f32,
}

create_ssao_pipelines :: proc(r: ^Renderer) -> (ssao: SSAO_Pipelines) {
    vert_path : cstring = "shaders/shadow_map.vert.spv"
    frag_path : cstring = "shaders/shadow_map.frag.spv"
    vert_stage := load_shader_stage(r.device, vert_path, .VERTEX, "vertex_main", num_uniform_buffers = 2)
    frag_stage := load_shader_stage(r.device, frag_path, .FRAGMENT, "fragment_main")

    ssao.depth_pipeline = create_pipeline(r, {
        vertex_stage   = vert_stage,
        fragment_stage = frag_stage,
        attributes     = {.Position},
        depth_only     = true,
    })

    sdl.ReleaseGPUShader(r.device, vert_stage)
    sdl.ReleaseGPUShader(r.device, frag_stage)

    ssao.ssao_pipeline = create_fullscreen_pipeline(r, "shaders/ssao.frag.spv", SSAO_FORMAT,
        num_textures = 1, num_uniform_buffers = 2)

    ssao.blur_pipeline = create_fullscreen_pipeline(r, "shaders/ssao_blur.frag.spv", SSAO_FORMAT,
        num_textures = 2, num_uniform_buffers = 1)

    ssao.TEMPORARY_view_pipeline = create_fullscreen_pipeline(r, "shaders/TEMPORARY_ssao_view.frag.spv",
        r.color_format, num_textures = 1)

    return
}

destroy_ssao_pipelines :: proc(device: ^sdl.GPUDevice, ssao: SSAO_Pipelines) {
    sdl.ReleaseGPUGraphicsPipeline(device, ssao.TEMPORARY_view_pipeline)
    sdl.ReleaseGPUGraphicsPipeline(device, ssao.blur_pipeline)
    sdl.ReleaseGPUGraphicsPipeline(device, ssao.ssao_pipeline)
    sdl.ReleaseGPUGraphicsPipeline(device, ssao.depth_pipeline)
}

// Fills ssao_blurred_texture with how much ambient light reaches each pixel: 1 is all of
// it, 0 is none. Needs ssao_depth_texture to be drawn already, with the same projection.
render_ssao :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, projection: matrix[4,4]f32) {
    // Both passes read this one, and only the first reads the other
    depth_uniforms := Scene_Depth_Uniforms{
        inverse_projection = linalg.inverse(projection),
    }
    sdl.PushGPUFragmentUniformData(command_buffer, 0, &depth_uniforms, size_of(depth_uniforms))

    ssao_uniforms := SSAO_Uniforms{
        projection = projection,
        radius     = r.ssao_radius,
        bias       = SSAO_BIAS,
    }
    sdl.PushGPUFragmentUniformData(command_buffer, 1, &ssao_uniforms, size_of(ssao_uniforms))

    targets := r.targets
    render_ssao_pass(command_buffer, r, r.ssao.ssao_pipeline, {targets.ssao_depth_texture}, targets.ssao_texture)
    render_ssao_pass(command_buffer, r, r.ssao.blur_pipeline, {targets.ssao_depth_texture, targets.ssao_texture},
        targets.ssao_blurred_texture)
}

// Runs a full-screen pipeline over the whole of target. The shader reads sources, in slots from t0.
@(private="file")
render_ssao_pass :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, pipeline: ^sdl.GPUGraphicsPipeline,
    sources: []^sdl.GPUTexture, target: ^sdl.GPUTexture) {

    color_target := sdl.GPUColorTargetInfo{
        texture  = target,
        load_op  = .DONT_CARE, // every pixel gets overwritten
        store_op = .STORE,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
    sdl.BindGPUGraphicsPipeline(render_pass, pipeline)

    // The shaders read exact pixels, without a sampler, but SDL needs one next to every texture
    for source, i in sources {
        binding := sdl.GPUTextureSamplerBinding{texture = source, sampler = r.post.sampler}
        sdl.BindGPUFragmentSamplers(render_pass, u32(i), &binding, 1)
    }

    sdl.DrawGPUPrimitives(render_pass, 3, 1, 0, 0)
    sdl.EndGPURenderPass(render_pass)
}

// ==================== TEMPORARY ====================
// Covers target (the screen) with the blurred occlusion, in gray.
render_TEMPORARY_ssao_view :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, target: ^sdl.GPUTexture) {
    render_ssao_pass(command_buffer, r, r.ssao.TEMPORARY_view_pipeline, {r.targets.ssao_blurred_texture}, target)
}
// ================== END TEMPORARY ==================
