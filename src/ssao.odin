package main

// SSAO (screen space ambient occlusion): darkens ambient light in corners and creases,
// using only the depth of what's on the screen.

import "core:math/linalg"
import sdl "vendor:sdl3"

// Lifetime: the whole program. SSAO's textures are in Render_Targets.
SSAO_Pipelines :: struct {
    depth_pipeline: ^sdl.GPUGraphicsPipeline, // draws the scene's depth, as seen by the camera
    // ssao_pipeline
    // blur_pipeline

    TEMPORARY_normals_pipeline: ^sdl.GPUGraphicsPipeline,
}

// Mirrors cbuffer Scene_Depth_Uniforms in assets/shaders/include/scene_depth.hlsl. Change both together.
Scene_Depth_Uniforms :: struct {
    inverse_projection: matrix[4,4]f32,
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

    ssao.TEMPORARY_normals_pipeline = create_fullscreen_pipeline(r, "shaders/TEMPORARY_normals.frag.spv",
        r.color_format, num_textures = 1, num_uniform_buffers = 1)

    return
}

destroy_ssao_pipelines :: proc(device: ^sdl.GPUDevice, ssao: SSAO_Pipelines) {
    sdl.ReleaseGPUGraphicsPipeline(device, ssao.TEMPORARY_normals_pipeline)
    sdl.ReleaseGPUGraphicsPipeline(device, ssao.depth_pipeline)
}

// ==================== TEMPORARY ====================
// Covers target (the screen) with the normals rebuilt from the scene's depth, as colors.
render_TEMPORARY_normals :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, target: ^sdl.GPUTexture,
    projection: matrix[4,4]f32) {

    color_target := sdl.GPUColorTargetInfo{
        texture  = target,
        load_op  = .DONT_CARE, // every pixel gets overwritten
        store_op = .STORE,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
    sdl.BindGPUGraphicsPipeline(render_pass, r.ssao.TEMPORARY_normals_pipeline)

    // The shader reads exact pixels, without a sampler, but SDL needs one next to every texture
    binding := sdl.GPUTextureSamplerBinding{texture = r.targets.ssao_depth_texture, sampler = r.post.sampler}
    sdl.BindGPUFragmentSamplers(render_pass, 0, &binding, 1)

    uniforms := Scene_Depth_Uniforms{
        inverse_projection = linalg.inverse(projection),
    }
    sdl.PushGPUFragmentUniformData(command_buffer, 0, &uniforms, size_of(uniforms))

    sdl.DrawGPUPrimitives(render_pass, 3, 1, 0, 0)
    sdl.EndGPURenderPass(render_pass)
}
// ================== END TEMPORARY ==================
