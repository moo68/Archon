package main

// GPU assets and their storage: meshes, textures, shaders and materials,
// referred to by handle. Stored in Renderer for now (moves to an Assets
// struct with the asset manager).

import "core:fmt"
import "core:log"
import "core:mem"
import sdl "vendor:sdl3"
import stbi "vendor:stb/image"

Vertex :: struct {
    position: [3]f32,
    color:    [3]f32,
    uv:       [2]f32,
}

// Handles are indices into the matching asset array in Renderer.
Mesh_Handle     :: distinct u32
Texture_Handle  :: distinct u32
Shader_Handle   :: distinct u32
Material_Handle :: distinct u32

MAX_MATERIAL_TEXTURES :: 4
MAX_MATERIAL_PARAMS   :: 128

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
