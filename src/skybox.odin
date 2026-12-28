package main

// The sky: a cube map drawn behind everything in the scene.

import "core:math/linalg"
import sdl "vendor:sdl3"

// The pipeline lives for the whole program. The texture is per scene, like the sun, so it
// moves out with the rest of the scene's data.
Skybox :: struct {
    texture:  ^sdl.GPUTexture, // from load_cube_map; nil (the default) = no sky, just black
    pipeline: ^sdl.GPUGraphicsPipeline,
}

// Mirrors cbuffer Skybox_Uniforms in assets/shaders/skybox.hlsl. Change both together.
Skybox_Uniforms :: struct {
    screen_to_world: matrix[4,4]f32,
}

create_skybox :: proc(r: ^Renderer) -> (skybox: Skybox) {
    vert_stage := load_shader_stage(r.device, "shaders/skybox.vert.spv", .VERTEX, "vertex_main", num_uniform_buffers = 1)
    frag_stage := load_shader_stage(r.device, "shaders/skybox.frag.spv", .FRAGMENT, "fragment_main", num_samplers = 1)
    defer sdl.ReleaseGPUShader(r.device, vert_stage)
    defer sdl.ReleaseGPUShader(r.device, frag_stage)

    skybox.pipeline = create_pipeline(r, {
        vertex_stage    = vert_stage,
        fragment_stage  = frag_stage,
        color_format    = HDR_FORMAT,
        sample_count    = SCENE_SAMPLE_COUNT,
        double_sided    = true, // which way the triangle faces doesn't matter
        depth_read_only = true,
    })
    return
}

destroy_skybox :: proc(device: ^sdl.GPUDevice, skybox: Skybox) {
    if skybox.texture != nil do sdl.ReleaseGPUTexture(device, skybox.texture)
    sdl.ReleaseGPUGraphicsPipeline(device, skybox.pipeline)
}

// Fills every pixel of the scene's pass where nothing has been drawn. Overwrites vertex
// uniform slot 0, so nothing that needs Frame_Uniforms can follow in the same pass.
draw_skybox :: proc(command_buffer: ^sdl.GPUCommandBuffer, render_pass: ^sdl.GPURenderPass, r: ^Renderer,
    cam: Camera, projection: matrix[4,4]f32) {

    // Without the camera's position, only its rotation is left. So the sky never gets any
    // closer, which makes it look infinitely far away.
    view := camera_view_matrix(cam)
    view[3].xyz = 0

    uniforms := Skybox_Uniforms{
        screen_to_world = linalg.inverse(projection * view),
    }
    sdl.PushGPUVertexUniformData(command_buffer, 0, &uniforms, size_of(uniforms))

    sdl.BindGPUGraphicsPipeline(render_pass, r.skybox.pipeline)

    binding := sdl.GPUTextureSamplerBinding{texture = r.skybox.texture, sampler = r.post.sampler}
    sdl.BindGPUFragmentSamplers(render_pass, 0, &binding, 1)

    sdl.DrawGPUPrimitives(render_pass, 3, 1, 0, 0)
}
