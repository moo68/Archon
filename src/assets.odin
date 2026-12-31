package main

// GPU assets and their storage: meshes, textures, shaders and materials,
// referred to by handle. Stored in Renderer for now (moves to an Assets
// struct with the asset manager).

import "core:fmt"
import "core:log"
import "core:mem"
import "core:reflect"
import "core:slice"
import sdl "vendor:sdl3"
import stbi "vendor:stb/image"

// Vertex data is stored as separate streams: one GPU buffer per attribute.
// Each attribute kind has a fixed shader location (its enum value) and a fixed
// format, the same in every shader (see the table in include/common.hlsl).
// Add new kinds at the end, so existing locations never change.
// (The tables below are @(rodata) globals because Odin constants can't be
// indexed with a runtime value.)
Vertex_Attribute :: enum u32 {
    Position = 0, // float3
    Normal   = 1, // float3
    UV       = 2, // float2
    Color    = 3, // float4
    Tangent  = 4, // float4: see Mesh_Data
}
Vertex_Attributes :: bit_set[Vertex_Attribute]

@(rodata) VERTEX_ATTRIBUTE_FORMAT := [Vertex_Attribute]sdl.GPUVertexElementFormat{
    .Position = .FLOAT3,
    .Normal   = .FLOAT3,
    .UV       = .FLOAT2,
    .Color    = .FLOAT4,
    .Tangent  = .FLOAT4,
}
@(rodata) VERTEX_ATTRIBUTE_SIZE := [Vertex_Attribute]u32{
    .Position = size_of([3]f32),
    .Normal   = size_of([3]f32),
    .UV       = size_of([2]f32),
    .Color    = size_of([4]f32),
    .Tangent  = size_of([4]f32),
}

// CPU-side mesh input for create_mesh / add_mesh. Leave a slice empty if the
// mesh doesn't have that attribute; every other slice must be as long as positions.
Mesh_Data :: struct {
    positions: [][3]f32,
    normals:   [][3]f32,
    uvs:       [][2]f32,
    colors:    [][4]f32,
    // For normal maps. xyz is the direction in which the texture's u grows along the surface.
    // The direction for the map's third axis is cross(normal, tangent) * w, so w is 1, or -1
    // where the texture is mirrored. All zeros = no tangent: the normal map isn't used.
    tangents:  [][4]f32,
    indices:   []u32,
}

// Handles are indices into the matching asset array in Renderer.
Mesh_Handle     :: distinct u32
Texture_Handle  :: distinct u32
Shader_Handle   :: distinct u32
Material_Handle :: distinct u32
Model_Handle    :: distinct u32

// Every fragment stage has the same slots; see the convention in include/common.hlsl
NUM_FRAME_TEXTURES        :: 3 // the shadow maps and SSAO, in the slots before the material's textures
MAX_MATERIAL_TEXTURES     :: 4
NUM_FRAME_STORAGE_BUFFERS :: 2 // lights and shadow views, in the slots after all the textures
MAX_MATERIAL_PARAMS   :: 128

Mesh :: struct {
    vertex_buffers: [Vertex_Attribute]^sdl.GPUBuffer, // nil for attributes the mesh doesn't have
    attributes:     Vertex_Attributes,                // which vertex_buffers exist
    index_buffer:   ^sdl.GPUBuffer,                   // u32 indices
    num_indices:    u32,
}

// How a shader's surfaces cover what's behind them.
Shader_Kind :: enum {
    Opaque, // completely
    Cutout, // each pixel is either there or not, by the texture's alpha. Visible from both sides
}

// A pair of pipelines (fill + wireframe) plus what the shader expects from a material.
Shader :: struct {
    fill_pipeline, wireframe_pipeline: ^sdl.GPUGraphicsPipeline,
    kind:         Shader_Kind,
    attributes:   Vertex_Attributes, // vertex attributes the shader reads; a mesh must have all of them
    num_textures: u32,               // textures a material must supply
    params_size:  u32,               // byte size of its Material_Params cbuffer (0 = none)
}

// "Draw with this shader, using these textures and these numbers."
Material :: struct {
    shader:      Shader_Handle,
    textures:    [MAX_MATERIAL_TEXTURES]Texture_Handle,
    params:      [MAX_MATERIAL_PARAMS]byte, // raw contents of the shader's Material_Params cbuffer
    params_type: typeid,                    // the Odin struct stored in params; only the debug UI reads this
}

add_mesh :: proc(r: ^Renderer, data: Mesh_Data) -> Mesh_Handle {
    append(&r.meshes, create_mesh(r.device, data))
    return Mesh_Handle(len(r.meshes) - 1)
}

add_texture :: proc(r: ^Renderer, file_path: cstring, srgb := true) -> Texture_Handle {
    append(&r.textures, load_texture(r.device, file_path, srgb))
    return Texture_Handle(len(r.textures) - 1)
}

// Params for unlit.hlsl. Mirrors its Material_Params cbuffer.
Unlit_Params :: struct {
    base_color: [4]f32,
}

// Params for lit.hlsl and lit_cutout.hlsl, the engine shaders glTF models are drawn with.
// Mirrors their Material_Params cbuffer. The first three fields must stay first, in this
// order: see check_cutout_params.
Lit_Params :: struct {
    base_color:   [4]f32, // diffuse, and also ambient
    uv_scale:     [2]f32, // how many times the texture repeats; 1 = once. Don't leave it 0: that shows a single point of it
    alpha_cutoff: f32,    // lit_cutout skips pixels whose alpha is below this; lit ignores it
    roughness:    f32,    // highlight size: 0 = small and sharp, 1 = broad
    specular:     [3]f32, // highlight color
    _padding:     f32,
}

// A model is a list of parts, one per mesh primitive (e.g. from a glTF file).
// Spawn it with add_model_entities: one entity per part, all sharing one Transform.
Model_Part :: struct {
    mesh:     Mesh_Handle,
    material: Material_Handle,
}
Model :: struct {
    parts: [dynamic]Model_Part,
}

// Loads build/shaders/<name>.vert.spv and <name>.frag.spv (as produced by run.sh)
// and creates fill + wireframe pipelines from them.
// Every shader follows the uniform slot convention in include/common.hlsl,
// so every vertex stage gets 2 uniform buffers, and every fragment stage gets 3
// and the same number of textures and storage buffers.
// attributes must match the [[vk::location(N)]] inputs the vertex stage declares.
add_shader :: proc(r: ^Renderer, name: string, attributes: Vertex_Attributes, num_textures: u32,
    params_size: u32, kind := Shader_Kind.Opaque) -> Shader_Handle {

    assert(num_textures <= MAX_MATERIAL_TEXTURES && params_size <= MAX_MATERIAL_PARAMS)

    vert_path := fmt.ctprintf("shaders/%s.vert.spv", name)
    frag_path := fmt.ctprintf("shaders/%s.frag.spv", name)
    vert_stage := load_shader_stage(r.device, vert_path, .VERTEX, "vertex_main", num_uniform_buffers = 2)
    frag_stage := load_shader_stage(r.device, frag_path, .FRAGMENT, "fragment_main", num_uniform_buffers = 3,
        num_samplers = NUM_FRAME_TEXTURES + MAX_MATERIAL_TEXTURES,
        num_storage_buffers = NUM_FRAME_STORAGE_BUFFERS)

    shader := Shader{kind = kind, attributes = attributes, num_textures = num_textures, params_size = params_size}
    shader.fill_pipeline = create_pipeline(r, {
        vertex_stage      = vert_stage,
        fragment_stage    = frag_stage,
        attributes        = attributes,
        color_format      = HDR_FORMAT,
        sample_count      = SCENE_SAMPLE_COUNT,
        double_sided      = kind == .Cutout,
        alpha_to_coverage = kind == .Cutout,
    })
    shader.wireframe_pipeline = create_pipeline(r, {
        vertex_stage      = vert_stage,
        fragment_stage    = frag_stage,
        attributes        = attributes,
        color_format      = HDR_FORMAT,
        sample_count      = SCENE_SAMPLE_COUNT,
        double_sided      = kind == .Cutout,
        alpha_to_coverage = kind == .Cutout,
        wireframe         = true,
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
    if s.kind == .Cutout do check_cutout_params(T)

    m := Material{shader = shader, params_type = T}
    for &texture in m.textures do texture = r.white_texture // every slot must have something bound
    copy(m.textures[:], textures)
    mem.copy(&m.params, &params, size_of(T))
    append(&r.materials, m)
    return Material_Handle(len(r.materials) - 1)
}

// Shadows and SSAO draw every Cutout material's depth with one shader of their own,
// shadow_map_cutout.hlsl. To find the holes, it reads these three fields from the start of
// the material's params, so they must be there. Anything can follow them. Opaque shaders'
// params can be anything.
@(private="file")
check_cutout_params :: proc(params_type: typeid) {
    check_field :: proc(params_type: typeid, name: string, type: typeid, offset: uintptr) {
        field := reflect.struct_field_by_name(params_type, name)
        if field.type != nil && field.type.id == type && field.offset == offset do return

        problem := fmt.tprintf("it has no field named %s", name)
        if field.type != nil do problem = fmt.tprintf("%s is a %v at byte %d, but must be a %v at byte %d",
            name, field.type.id, field.offset, type, offset)
        log.panicf("add_material: %v can't be used with a Cutout shader: %s. " +
            "Its params must start with base_color: [4]f32, uv_scale: [2]f32, alpha_cutoff: f32, in that order, " +
            "because shadows and SSAO read them to find the holes", params_type, problem)
    }
    check_field(params_type, "base_color",   [4]f32, 0)
    check_field(params_type, "uv_scale",     [2]f32, 16)
    check_field(params_type, "alpha_cutoff", f32,    24)
}

// Loads one compiled stage (vertex or fragment). Not to be confused with Shader,
// which is a pair of pipelines built from two stages.
load_shader_stage :: proc(device: ^sdl.GPUDevice, path: cstring, stage: sdl.GPUShaderStage, 
    entrypoint: cstring, num_uniform_buffers: u32 = 0, 
    num_samplers: u32 = 0, num_storage_buffers: u32 = 0) -> ^sdl.GPUShader {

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
        num_storage_buffers = num_storage_buffers,
    })
    if stage_shader == nil do log.panicf("Failed to create shader stage %s! %s", path, sdl.GetError())

    return stage_shader
}

// A unit cube with per-face normals, colors and UVs. Each face has its own 4
// vertices, so these don't blend across edges.
add_cube_mesh :: proc(r: ^Renderer) -> Mesh_Handle {
    positions := [24][3]f32{
        {-0.5, -0.5,  0.5}, { 0.5, -0.5,  0.5}, { 0.5,  0.5,  0.5}, {-0.5,  0.5,  0.5}, // +Z (front)
        { 0.5, -0.5, -0.5}, {-0.5, -0.5, -0.5}, {-0.5,  0.5, -0.5}, { 0.5,  0.5, -0.5}, // -Z (back)
        { 0.5, -0.5,  0.5}, { 0.5, -0.5, -0.5}, { 0.5,  0.5, -0.5}, { 0.5,  0.5,  0.5}, // +X (right)
        {-0.5, -0.5, -0.5}, {-0.5, -0.5,  0.5}, {-0.5,  0.5,  0.5}, {-0.5,  0.5, -0.5}, // -X (left)
        {-0.5,  0.5,  0.5}, { 0.5,  0.5,  0.5}, { 0.5,  0.5, -0.5}, {-0.5,  0.5, -0.5}, // +Y (top)
        {-0.5, -0.5, -0.5}, { 0.5, -0.5, -0.5}, { 0.5, -0.5,  0.5}, {-0.5, -0.5,  0.5}, // -Y (bottom)
    }
    // One color per face, in the same face order as positions
    face_colors := [6][4]f32{
        {1, 0, 0, 1}, // +Z red
        {0, 1, 0, 1}, // -Z green
        {0, 0, 1, 1}, // +X blue
        {1, 1, 0, 1}, // -X yellow
        {1, 0, 1, 1}, // +Y magenta
        {0, 1, 1, 1}, // -Y cyan
    }
    // One outward normal per face, in the same face order as positions
    face_normals := [6][3]f32{{0, 0, 1}, {0, 0, -1}, {1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}}
    // Each face's 4 vertices go bottom-left, bottom-right, top-right, top-left (seen from outside).
    // UV (0,0) is the TOP-left of the image, so the bottom of the face gets v = 1.
    face_uvs := [4][2]f32{{0, 1}, {1, 1}, {1, 0}, {0, 0}}

    normals:  [24][3]f32
    colors:   [24][4]f32
    uvs:      [24][2]f32
    tangents: [24][4]f32 // all zeros: no normal maps on this cube
    for i in 0..<24 {
        normals[i] = face_normals[i / 4]
        colors[i]  = face_colors[i / 4]
        uvs[i]     = face_uvs[i % 4]
    }

    // Every face uses the same pattern as a quad: (0,1,2), (2,3,0), shifted by 4 per face
    indices: [36]u32
    for face in 0..<6 {
        base := u32(face * 4)
        i    := face * 6
        indices[i + 0] = base + 0
        indices[i + 1] = base + 1
        indices[i + 2] = base + 2
        indices[i + 3] = base + 2
        indices[i + 4] = base + 3
        indices[i + 5] = base + 0
    }

    return add_mesh(r, {
        positions = positions[:],
        normals   = normals[:],
        colors    = colors[:],
        uvs       = uvs[:],
        tangents  = tangents[:],
        indices   = indices[:],
    })
}

// The bytes of one attribute's stream in data (empty if the mesh doesn't have it).
mesh_data_stream :: proc(data: Mesh_Data, attribute: Vertex_Attribute) -> []byte {
    switch attribute {
    case .Position: return slice.to_bytes(data.positions)
    case .Normal:   return slice.to_bytes(data.normals)
    case .UV:       return slice.to_bytes(data.uvs)
    case .Color:    return slice.to_bytes(data.colors)
    case .Tangent:  return slice.to_bytes(data.tangents)
    }
    return nil
}

// Creates one GPU buffer per attribute stream in data, plus the index buffer,
// and uploads them all through a single transfer buffer.
create_mesh :: proc(device: ^sdl.GPUDevice, data: Mesh_Data) -> Mesh {
    num_vertices := len(data.positions)
    assert(num_vertices > 0 && len(data.indices) > 0, "create_mesh: empty mesh")

    mesh := Mesh{num_indices = u32(len(data.indices))}

    // Everything to upload: each vertex stream the mesh has, then the indices
    Upload :: struct {
        bytes:  []byte,
        buffer: ^sdl.GPUBuffer,
    }
    uploads: [len(Vertex_Attribute) + 1]Upload
    num_uploads := 0
    total_size  := 0

    for attribute in Vertex_Attribute {
        stream := mesh_data_stream(data, attribute)
        if len(stream) == 0 do continue
        if len(stream) != num_vertices * int(VERTEX_ATTRIBUTE_SIZE[attribute]) {
            log.panicf("create_mesh: %v has a different vertex count than positions", attribute)
        }

        buffer := create_buffer(device, {.VERTEX}, u32(len(stream)))
        mesh.vertex_buffers[attribute] = buffer
        mesh.attributes += {attribute}
        uploads[num_uploads] = {stream, buffer}
        num_uploads += 1
        total_size  += len(stream)
    }

    index_bytes := slice.to_bytes(data.indices)
    mesh.index_buffer = create_buffer(device, {.INDEX}, u32(len(index_bytes)))
    uploads[num_uploads] = {index_bytes, mesh.index_buffer}
    num_uploads += 1
    total_size  += len(index_bytes)

    // Create a transfer buffer big enough for everything
    transfer_buffer := sdl.CreateGPUTransferBuffer(device, {
        usage = .UPLOAD,
        size  = u32(total_size),
    })
    if transfer_buffer == nil do log.panicf("Failed to create transfer buffer! %s", sdl.GetError())
    defer sdl.ReleaseGPUTransferBuffer(device, transfer_buffer)

    // Copy each stream into the transfer buffer, one after another
    mapped := sdl.MapGPUTransferBuffer(device, transfer_buffer, false)
    if mapped == nil do log.panicf("Failed to map transfer buffer! %s", sdl.GetError())
    transfer_data := cast([^]byte)mapped

    offset := 0
    for upload in uploads[:num_uploads] {
        mem.copy(&transfer_data[offset], raw_data(upload.bytes), len(upload.bytes))
        offset += len(upload.bytes)
    }

    sdl.UnmapGPUTransferBuffer(device, transfer_buffer)

    // Copy from the transfer buffer into each GPU buffer
    upload_command := sdl.AcquireGPUCommandBuffer(device)
    if upload_command == nil do log.panicf("Failed to acquire upload command buffer! %s", sdl.GetError())

    copy_pass := sdl.BeginGPUCopyPass(upload_command)
    offset = 0
    for upload in uploads[:num_uploads] {
        sdl.UploadToGPUBuffer(copy_pass,
            {transfer_buffer = transfer_buffer, offset = u32(offset)},
            {buffer = upload.buffer, offset = 0, size = u32(len(upload.bytes))},
            false,
        )
        offset += len(upload.bytes)
    }
    sdl.EndGPUCopyPass(copy_pass)
    if !sdl.SubmitGPUCommandBuffer(upload_command) do log.panicf("Failed to submit upload! %s", sdl.GetError())

    return mesh
}

destroy_mesh :: proc(device: ^sdl.GPUDevice, mesh: Mesh) {
    for attribute in mesh.attributes do sdl.ReleaseGPUBuffer(device, mesh.vertex_buffers[attribute])
    sdl.ReleaseGPUBuffer(device, mesh.index_buffer)
}

create_buffer :: proc(device: ^sdl.GPUDevice, usage: sdl.GPUBufferUsageFlags, size: u32) -> ^sdl.GPUBuffer {
    buffer := sdl.CreateGPUBuffer(device, {usage = usage, size = size})
    if buffer == nil do log.panicf("Failed to create buffer! %s", sdl.GetError())
    return buffer
}

// Copies pixels into the full-size level of a texture. layer is for textures made of
// several images, like a cube map.
upload_texture :: proc(device: ^sdl.GPUDevice, texture: ^sdl.GPUTexture, pixels: [^]u8, tex_w, tex_h: i32, layer: u32 = 0) {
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
        {texture = texture, layer = layer, w = u32(tex_w), h = u32(tex_h), d = 1},
        false,
    )
    sdl.EndGPUCopyPass(copy_pass)
    if !sdl.SubmitGPUCommandBuffer(upload_command) do log.panicf("Failed to submit upload! %s", sdl.GetError())
}

// Fills every smaller level of a texture from its full-size one. The texture must have more than one level.
generate_mipmaps :: proc(device: ^sdl.GPUDevice, texture: ^sdl.GPUTexture) {
    command_buffer := sdl.AcquireGPUCommandBuffer(device)
    if command_buffer == nil do log.panicf("Failed to acquire mipmap command buffer! %s", sdl.GetError())

    sdl.GenerateMipmapsForGPUTexture(command_buffer, texture)
    if !sdl.SubmitGPUCommandBuffer(command_buffer) do log.panicf("Failed to submit mipmap generation! %s", sdl.GetError())
}

load_texture :: proc(device: ^sdl.GPUDevice, file_path: cstring, srgb := true) -> (^sdl.GPUTexture) {
    width, height, channels: i32
    pixels := stbi.load(file_path, &width, &height, &channels, 4)
    if pixels == nil do log.panicf("Failed to load texture %s! %s", file_path, stbi.failure_reason())

    defer stbi.image_free(pixels)

    return create_texture(device, pixels, width, height, srgb)
}

// Creates a sampled RGBA8 texture from pixels (width * height * 4 bytes), uploads
// them, and fills in its mipmaps: smaller and smaller copies, each half the size
// of the last, down to 1x1. The GPU picks the copy that best fits how big the
// texture is on screen, so distant surfaces don't shimmer.
create_texture :: proc(device: ^sdl.GPUDevice, pixels: [^]u8, width, height: i32, srgb := true) -> ^sdl.GPUTexture {
    // The full-size level, plus one for each time the longer side can be halved before reaching 1
    num_levels: u32 = 1
    for size := max(width, height); size > 1; size /= 2 do num_levels += 1

    texture := sdl.CreateGPUTexture(device, {
        type                 = .D2,
        format               = .R8G8B8A8_UNORM_SRGB if srgb else .R8G8B8A8_UNORM,
        usage                = {.SAMPLER, .COLOR_TARGET}, // COLOR_TARGET: generating mipmaps draws into the smaller levels
        width                = u32(width),
        height               = u32(height),
        layer_count_or_depth = 1,
        num_levels           = num_levels,
    })
    if texture == nil do log.panicf("Failed to create texture! %s", sdl.GetError())

    upload_texture(device, texture, pixels, width, height)
    if num_levels > 1 do generate_mipmaps(device, texture)
    return texture
}

// Loads six images into a cube map: a texture that shaders read with a direction instead
// of a UV. Each image is one side of a cube around the viewer. They must be square, and
// all the same size. No mipmaps: it's for skies, which are never far away.
load_cube_map :: proc(device: ^sdl.GPUDevice, file_paths: [sdl.GPUCubeMapFace]cstring) -> ^sdl.GPUTexture {
    texture: ^sdl.GPUTexture
    size:    i32

    for file_path, face in file_paths {
        width, height, channels: i32
        pixels := stbi.load(file_path, &width, &height, &channels, 4)
        if pixels == nil do log.panicf("Failed to load cube map image %s! %s", file_path, stbi.failure_reason())
        defer stbi.image_free(pixels)

        // The first image decides the size
        if texture == nil {
            size = width
            texture = sdl.CreateGPUTexture(device, {
                type                 = .CUBE,
                format               = .R8G8B8A8_UNORM_SRGB,
                usage                = {.SAMPLER},
                width                = u32(size),
                height               = u32(size),
                layer_count_or_depth = len(sdl.GPUCubeMapFace),
                num_levels           = 1,
            })
            if texture == nil do log.panicf("Failed to create cube map! %s", sdl.GetError())
        }
        if width != size || height != size {
            log.panicf("Cube map image %s is %d x %d, but all six must be %d x %d!", file_path, width, height, size, size)
        }

        upload_texture(device, texture, pixels, width, height, layer = u32(face))
    }
    return texture
}
