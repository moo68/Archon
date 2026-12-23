package main

// glTF import (.gltf files only, with external or base64-embedded buffers).
// Each triangle primitive becomes one Mesh; a Model is the list of them.
//
// Node transforms are BAKED into the vertices at load time (positions by the
// node's world matrix, normals by its inverse transpose), so every part of a
// model shares the model's one Transform. Real parent/child transforms
// replace this later.
//
// Not supported: .glb, skins, animation, morph targets, extensions.

import "core:log"
import "core:math/linalg"
import "vendor:cgltf"

// STEP 1 (geometry only): every part uses the given material.
// Step 2 replaces this with per-primitive materials from the file.
add_model :: proc(r: ^Renderer, path: cstring, material: Material_Handle) -> Model_Handle {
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
            mesh, ok := add_gltf_primitive_mesh(r, &primitive, world)
            if !ok {
                log.warnf("%s: skipping a primitive without POSITION", path)
                continue
            }
            append(&model.parts, Model_Part{mesh = mesh, material = material})
        }
    }
    if len(model.parts) == 0 do log.panicf("glTF %s has no triangle meshes", path)

    append(&r.models, model)
    return Model_Handle(len(r.models) - 1)
}

// Unpacks one primitive's attributes into Mesh_Data, bakes the node's world
// transform in, and uploads it. Returns ok = false if it has no positions.
@(private="file")
add_gltf_primitive_mesh :: proc(r: ^Renderer, primitive: ^cgltf.primitive,
    world: matrix[4,4]f32) -> (handle: Mesh_Handle, ok: bool) {

    data: Mesh_Data
    defer {
        delete(data.positions)
        delete(data.normals)
        delete(data.uvs)
        delete(data.colors)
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
        // Everything else (tangents, TEXCOORD_1, joints, ...) is ignored for now
        }
    }
    if len(data.positions) == 0 do return 0, false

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

    return add_mesh(r, data), true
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
