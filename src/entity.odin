package main

// Entities, components and the Registry that stores them.
//
// An entity is just an id. Each component type lives in its own Sparse_Set,
// so an entity can have any combination of components.
//
// Systems are plain procedures that take ONLY the component sets they need
// (e.g. render_frame takes transforms and renderables), never the whole Registry.

import "core:math/linalg"

// Ids are handed out in order and never reused (no entity removal yet).
Entity :: distinct u32

// Owns every component set. The zero value is ready to use.
// A new component type is a new field here plus a line in destroy_registry.
Registry :: struct {
    num_entities: u32,
    transforms:   Sparse_Set(Transform),
    renderables:  Sparse_Set(Renderable),
    point_lights: Sparse_Set(Point_Light),
    spot_lights:  Sparse_Set(Spot_Light),
}

Transform :: struct {
    position: [3]f32,
    rotation: quaternion128,
    scale:    [3]f32,
}

Renderable :: struct {
    mesh:     Mesh_Handle,
    material: Material_Handle,
}

destroy_registry :: proc(registry: ^Registry) {
    destroy_sparse_set(&registry.transforms)
    destroy_sparse_set(&registry.renderables)
    destroy_sparse_set(&registry.point_lights)
    destroy_sparse_set(&registry.spot_lights)
    registry^ = {}
}

// A new entity with no components. Then add each component it should have:
//
//     e := add_entity(&registry)
//     add_component(&registry.transforms,  e, make_transform(...))
//     add_component(&registry.renderables, e, Renderable{...})
//
// There are deliberately no per-combination helpers.
add_entity :: proc(registry: ^Registry) -> Entity {
    entity := Entity(registry.num_entities)
    registry.num_entities += 1
    return entity
}

// Convenience wrapper: one entity per part of the model (a model has a
// variable number of parts), each given the same Transform and its part's
// Renderable via the calls above. Returns the first; they're consecutive.
add_model_entities :: proc(registry: ^Registry, r: ^Renderer, model: Model_Handle, transform: Transform) -> (first: Entity) {
    first = Entity(registry.num_entities)
    for part in r.models[model].parts {
        entity := add_entity(registry)
        add_component(&registry.transforms, entity, transform)
        add_component(&registry.renderables, entity, Renderable{mesh = part.mesh, material = part.material})
    }
    return first
}

// Always create Transforms with this: a zero-initialized Transform has zero
// scale and an invalid rotation, which makes the object invisible.
make_transform :: proc(position := [3]f32{0, 0, 0},
                       rotation := linalg.QUATERNIONF32_IDENTITY,
                       scale    := [3]f32{1, 1, 1}) -> Transform {
    return {position, rotation, scale}
}

transform_matrix :: proc(t: Transform) -> matrix[4,4]f32 {
    return linalg.matrix4_from_trs_f32(t.position, t.rotation, t.scale)
}

// Transforms normals: the inverse transpose of the model matrix's 3x3 part, so
// non-uniform scale doesn't skew them. The results aren't unit length;
// shaders normalize. Every scale component must be nonzero.
transform_normal_matrix :: proc(t: Transform) -> matrix[4,4]f32 {
    return (matrix[4,4]f32)(linalg.inverse_transpose((matrix[3,3]f32)(transform_matrix(t))))
}
