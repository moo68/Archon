package main

// Entities and components. For now an entity is an index into parallel
// component arrays; this becomes the ECS (sparse sets) later.

import "core:math/linalg"

// For now an entity is just an index into the parallel component arrays
// (transforms[e], renderables[e]). No removal, no generations.
Entity :: distinct u32

Transform :: struct {
    position: [3]f32,
    rotation: quaternion128,
    scale:    [3]f32,
}

Renderable :: struct {
    mesh:     Mesh_Handle,
    material: Material_Handle,
}

// Always create Transforms with this: a zero-initialized Transform has zero
// scale and an invalid rotation, which makes the object invisible.
make_transform :: proc(position := [3]f32{0, 0, 0},
                       rotation := linalg.QUATERNIONF32_IDENTITY,
                       scale    := [3]f32{1, 1, 1}) -> Transform {
    return {position, rotation, scale}
}

// The only way to add an entity: appends to both arrays so they stay in sync.
add_entity :: proc(transforms: ^[dynamic]Transform, renderables: ^[dynamic]Renderable,
    transform: Transform, renderable: Renderable) -> Entity {

    append(transforms, transform)
    append(renderables, renderable)
    return Entity(len(transforms) - 1)
}

// Adds one entity per part of the model, all with the same transform.
// Returns the first one; the model's entities are consecutive.
add_model_entities :: proc(transforms: ^[dynamic]Transform, renderables: ^[dynamic]Renderable,
    r: ^Renderer, model: Model_Handle, transform: Transform) -> (first: Entity) {

    first = Entity(len(transforms))
    for part in r.models[model].parts {
        add_entity(transforms, renderables, transform, {mesh = part.mesh, material = part.material})
    }
    return first
}

transform_matrix :: proc(t: Transform) -> matrix[4,4]f32 {
    return linalg.matrix4_from_trs_f32(t.position, t.rotation, t.scale)
}
