package main

// glTF import (.gltf files only, with external or base64-embedded buffers).
// Each triangle primitive becomes one Mesh; a Model is the list of them.
//
// Node transforms are BAKED into the vertices at load time (positions by the
// node's world matrix, normals by its inverse transpose), so a model's parts need no
// transforms of their own. The cost: parts can't move on their own the way the file's nodes could.
//
// Materials: only baseColorFactor, baseColorTexture, normalTexture, roughnessFactor and alpha
// cutout (alphaMode MASK) are imported, drawn with lit or lit_cutout. Metallic is
// ignored, and every material gets GLTF_SPECULAR. Image files are
// loaded relative to the .gltf; images embedded in buffers or data URIs aren't
// supported. glTF samplers are ignored (everything uses default_sampler).
//
// Not supported: .glb, skins, animation, morph targets, extensions.

import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:path/filepath"
import "vendor:cgltf"

// Highlight color for every glTF material (its metallic-roughness model has no
// direct equivalent). Chosen by eye.
GLTF_SPECULAR :: [3]f32{0.2, 0.2, 0.2}

// lit draws the opaque materials, and lit_cutout the ones with holes; only models that have
// some need it. Both must take Lit_Params and two textures: base color, then normal map.
add_model :: proc(r: ^Renderer, path: cstring, lit: Shader_Handle, lit_cutout: Maybe(Shader_Handle) = nil) -> Model_Handle {
    check_gltf_shader(r, path, "lit", lit, .Opaque)
    if cutout, ok := lit_cutout.?; ok do check_gltf_shader(r, path, "lit_cutout", cutout, .Cutout)

    options: cgltf.options
    data, result := cgltf.parse_file(options, path)
    if result != .success do log.panicf("Failed to parse glTF %s: %v", path, result)
    defer cgltf.free(data)

    if result = cgltf.load_buffers(options, data, path); result != .success {
        log.panicf("Failed to load glTF buffers for %s: %v", path, result)
    }
    if result = cgltf.validate(data); result != .success {
        log.panicf("Invalid glTF %s: %v", path, result)
    }

    // One Material per glTF material, plus the glTF default (white, untextured)
    // at the end for primitives without one. Each image loads at most once.
    image_textures := make([]Maybe(Texture_Handle), len(data.images))
    defer delete(image_textures)
    materials := make([]Material_Handle, len(data.materials) + 1)
    defer delete(materials)
    for &gltf_material, i in data.materials {
        materials[i] = add_gltf_material(r, data, &gltf_material, lit, lit_cutout, path, image_textures)
    }
    default_material := add_material(r, lit, {r.white_texture, r.flat_normal_texture},
        Lit_Params{base_color = 1, specular = GLTF_SPECULAR, roughness = 1, uv_scale = 1})

    model: Model
    // Every node with a mesh, in any scene. node_transform_world walks up the
    // parents, so the hierarchy doesn't need to be traversed here.
    for &node in data.nodes {
        if node.mesh == nil do continue

        // glTF matrices are column-major, the same as Odin's matrix memory layout
        world_floats: [16]f32
        cgltf.node_transform_world(&node, &world_floats[0])
        world := transmute(matrix[4,4]f32)world_floats

        for &primitive in node.mesh.primitives {
            if primitive.type != .triangles {
                log.warnf("%s: skipping a %v primitive (only triangles are supported)", path, primitive.type)
                continue
            }
            mesh, ok := add_gltf_primitive_mesh(r, &primitive, world, path)
            if !ok {
                log.warnf("%s: skipping a primitive without POSITION", path)
                continue
            }
            material := default_material
            if primitive.material != nil do material = materials[cgltf.material_index(data, primitive.material)]
            append(&model.parts, Model_Part{mesh = mesh, material = material})
        }
    }
    if len(model.parts) == 0 do log.panicf("glTF %s has no triangle meshes", path)

    append(&r.models, model)
    return Model_Handle(len(r.models) - 1)
}

// Panics if add_model can't use this shader. parameter is the name of the add_model parameter it was passed as.
@(private="file")
check_gltf_shader :: proc(r: ^Renderer, path: cstring, parameter: string, handle: Shader_Handle, kind: Shader_Kind) {
    shader := r.shaders[handle]
    if shader.kind != kind {
        log.panicf("add_model: %s: the shader passed as %s is %v, but must be %v", path, parameter, shader.kind, kind)
    }
    if shader.params_size != size_of(Lit_Params) || shader.num_textures != 2 {
        log.panicf("add_model: %s: the shader passed as %s must take Lit_Params (%d bytes) and 2 textures (base color and normal map), but takes %d bytes and %d",
            path, parameter, size_of(Lit_Params), shader.params_size, shader.num_textures)
    }
}

// Unpacks one primitive's attributes into Mesh_Data, bakes the node's world
// transform in, and uploads it. Returns ok = false if it has no positions.
@(private="file")
add_gltf_primitive_mesh :: proc(r: ^Renderer, primitive: ^cgltf.primitive,
    world: matrix[4,4]f32, path: cstring) -> (handle: Mesh_Handle, ok: bool) {

    data: Mesh_Data
    defer {
        delete(data.positions)
        delete(data.normals)
        delete(data.uvs)
        delete(data.colors)
        delete(data.tangents)
        delete(data.indices)
    }

    for attribute in primitive.attributes {
        accessor := attribute.data
        switch {
        case attribute.type == .position:
            data.positions = unpack_floats(accessor, 3)
        case attribute.type == .normal:
            data.normals = unpack_floats(accessor, 3)
        case attribute.type == .texcoord && attribute.index == 0:
            data.uvs = unpack_floats(accessor, 2)
        case attribute.type == .color && attribute.index == 0:
            if cgltf.num_components(accessor.type) == 4 {
                data.colors = unpack_floats(accessor, 4)
            } else {
                rgb := unpack_floats(accessor, 3) // vec3 colors get alpha 1
                defer delete(rgb)
                data.colors = make([][4]f32, len(rgb))
                for c, i in rgb do data.colors[i] = {c.r, c.g, c.b, 1}
            }
        case attribute.type == .tangent:
            data.tangents = unpack_floats(accessor, 4)
        // Everything else (TEXCOORD_1, joints, ...) is ignored for now
        }
    }
    if len(data.positions) == 0 do return 0, false

    // Lighting needs normals, and we don't generate them
    if len(data.normals) == 0 {
        log.panicf("%s: a primitive has no NORMAL attribute; export the model with normals", path)
    }

    // The shader reads UVs, so a mesh without them gets all zeros
    // (which samples one texel; untextured materials use the white texture anyway).
    if len(data.uvs) == 0 do data.uvs = make([][2]f32, len(data.positions))

    // The same for tangents, where zeros mean the normal map isn't used. We don't generate them
    if len(data.tangents) == 0 do data.tangents = make([][4]f32, len(data.positions))

    // Indices: unpacked as u32, or 0..n-1 for a non-indexed primitive
    if primitive.indices != nil {
        data.indices = make([]u32, primitive.indices.count)
        _ = cgltf.accessor_unpack_indices(primitive.indices, raw_data(data.indices), size_of(u32), len(data.indices))
    } else {
        data.indices = make([]u32, len(data.positions))
        for &index, i in data.indices do index = u32(i)
    }

    // Bake the node transform. Normals use the inverse transpose, so
    // non-uniform scale doesn't skew them.
    normal_matrix := linalg.inverse_transpose((matrix[3,3]f32)(world))
    for &p in data.positions do p = (world * [4]f32{p.x, p.y, p.z, 1}).xyz
    for &n in data.normals do n = linalg.normalize(normal_matrix * n)

    // Tangents lie along the surface, so they turn with it, like positions. If the transform
    // mirrors the mesh (a negative determinant), the texture is mirrored too.
    tangent_matrix := (matrix[3,3]f32)(world)
    mirrored: f32 = -1 if linalg.determinant(tangent_matrix) < 0 else 1
    for &t in data.tangents {
        t.xyz = linalg.normalize0(tangent_matrix * t.xyz) // normalize0 leaves zeros alone
        t.w *= mirrored
    }

    return add_mesh(r, data), true
}

// Creates a Material from a glTF material: its base color, roughness, normal map and cutoff.
@(private="file")
add_gltf_material :: proc(r: ^Renderer, data: ^cgltf.data, gltf_material: ^cgltf.material,
    lit: Shader_Handle, lit_cutout: Maybe(Shader_Handle), gltf_path: cstring, image_textures: []Maybe(Texture_Handle)) -> Material_Handle {

    // glTF's default roughness is 1
    params := Lit_Params{base_color = 1, specular = GLTF_SPECULAR, roughness = 1, uv_scale = 1}
    base_texture := r.white_texture
    normal_map   := r.flat_normal_texture

    if gltf_material.has_pbr_metallic_roughness {
        pbr := gltf_material.pbr_metallic_roughness
        params.base_color = pbr.base_color_factor
        params.roughness  = pbr.roughness_factor

        if pbr.base_color_texture.texture != nil {
            base_texture = add_gltf_texture(r, data, pbr.base_color_texture, gltf_path, image_textures, srgb = true)
        }
    }
    if gltf_material.normal_texture.texture != nil {
        // Not sRGB: it holds directions, not colors
        normal_map = add_gltf_texture(r, data, gltf_material.normal_texture, gltf_path, image_textures, srgb = false)
    }

    shader := lit
    if gltf_material.alpha_mode == .mask {
        cutout, ok := lit_cutout.?
        if !ok do log.panicf("add_model: %s has a cutout material (alphaMode MASK), but no shader to draw it with. " +
            "Pass a Cutout shader as lit_cutout", gltf_path)
        shader = cutout
        params.alpha_cutoff = gltf_material.alpha_cutoff
    }
    return add_material(r, shader, {base_texture, normal_map}, params)
}

// Loads a material's texture on first use, and remembers it in image_textures.
@(private="file")
add_gltf_texture :: proc(r: ^Renderer, data: ^cgltf.data, view: cgltf.texture_view, gltf_path: cstring,
    image_textures: []Maybe(Texture_Handle), srgb: bool) -> Texture_Handle {

    if view.texcoord != 0 {
        log.warnf("%s: a texture uses TEXCOORD_%d; only TEXCOORD_0 is loaded", gltf_path, view.texcoord)
    }
    image := view.texture.image_
    index := cgltf.image_index(data, image)
    if loaded, ok := image_textures[index].?; ok do return loaded

    texture := add_gltf_image_texture(r, image, gltf_path, srgb)
    image_textures[index] = texture
    return texture
}

// Loads an image file referred to by a .gltf, relative to the .gltf's folder.
@(private="file")
add_gltf_image_texture :: proc(r: ^Renderer, image: ^cgltf.image, gltf_path: cstring, srgb: bool) -> Texture_Handle {
    if image.uri == nil || image.buffer_view != nil {
        log.panicf("%s: images stored in buffers aren't supported (only image files)", gltf_path)
    }
    uri := string(image.uri)
    if len(uri) >= 5 && uri[:5] == "data:" {
        log.panicf("%s: embedded (data URI) images aren't supported (only image files)", gltf_path)
    }

    // URIs can be percent-encoded ("my%20texture.png"); decode in place
    _ = cgltf.decode_uri(transmute([^]byte)image.uri)

    folder := filepath.dir(string(gltf_path)) // a substring, no allocation
    image_path := fmt.ctprintf("%s/%s", folder, image.uri)
    return add_texture(r, image_path, srgb)
}

// Unpacks a float accessor (converting normalized integers) into a new slice
// of N-component vectors. The caller deletes it.
@(private="file")
unpack_floats :: proc(accessor: ^cgltf.accessor, $N: int) -> [][N]f32 {
    assert(cgltf.num_components(accessor.type) == uint(N), "glTF accessor has an unexpected number of components")
    out := make([][N]f32, accessor.count)
    _ = cgltf.accessor_unpack_floats(accessor, raw_data(out[0][:]) if len(out) > 0 else nil, accessor.count * uint(N))
    return out
}
