package main

// Entities, components and the Registry that stores them.
//
// An entity is just an id. Each component type lives in its own Sparse_Set,
// so an entity can have any combination of components.
//
// Systems are plain procedures that take ONLY the component sets they need
// (e.g. render_frame takes transforms and renderables), never the whole Registry.

import "core:log"
import "core:math/linalg"

// An id: which entity (index), and which use of that index (generation).
// Deleting an entity frees its index for reuse and raises the generation, so an
// old copy of the id never matches the entity that has the index now. Looking up
// components with an old id finds nothing.
//
// Generations start at 1, so the zero value never refers to an entity.
Entity :: struct {
    index, generation: u32,
}

// Owns every component set. The zero value is ready to use.
// A new component type is a new field here, plus a line in destroy_registry and
// one in delete_entity.
Registry :: struct {
    generations:  [dynamic]u32, // the current generation of every index ever used
    free_indices: [dynamic]u32, // deleted indices waiting to be reused; a stack
    transforms:   Sparse_Set(Transform),
    renderables:  Sparse_Set(Renderable),
    point_lights: Sparse_Set(Point_Light),
    spot_lights:  Sparse_Set(Spot_Light),
}

// Where an entity is. position, rotation and scale are relative to the parent, or to
// the world if there's no parent.
Transform :: struct {
    position: [3]f32,
    rotation: quaternion128,
    scale:    [3]f32,
    parent:   Entity,         // the zero value means no parent. Once created, change it only with set_parent
    world:    matrix[4,4]f32, // from the object's space to the world's. Set only by update_world_matrices
}

Renderable :: struct {
    mesh:     Mesh_Handle,
    material: Material_Handle,
}

destroy_registry :: proc(registry: ^Registry) {
    delete(registry.generations)
    delete(registry.free_indices)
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
    if len(registry.free_indices) > 0 {
        index := pop(&registry.free_indices)
        return {index, registry.generations[index]} // delete_entity already raised it
    }
    append(&registry.generations, 1)
    return {u32(len(registry.generations) - 1), 1}
}

// False once the entity has been deleted, even if its index is in use again.
is_alive :: proc(registry: ^Registry, entity: Entity) -> bool {
    return int(entity.index) < len(registry.generations) && registry.generations[entity.index] == entity.generation
}

// Removes all of the entity's components and frees its index for reuse, after doing the
// same to its children, their children, and so on. Every copy of this Entity is out of
// date afterwards: is_alive and has_component return false, and get_component returns nil.
// Panics if it's already deleted.
//
// Limits to know about:
//   - Adding a component to a deleted entity is NOT caught, because add_component
//     only sees its own set, not the Registry. The component stays behind, and
//     add_component panics later, when the index is reused and gets the same
//     component. If you hold on to an Entity, check is_alive before adding to it.
//   - Don't delete entities while looping over a component set. Removing a
//     component moves the set's last one into its place, so the loop would skip
//     it. Collect the entities first, then delete them.
//   - Every component type needs a line here. If one is missing, that component
//     outlives its entity, with the same result as the first limit.
delete_entity :: proc(registry: ^Registry, entity: Entity) {
    if !is_alive(registry, entity) do log.panicf("delete_entity: %v doesn't exist or is already deleted", entity)

    // Its children are the transforms that name it as their parent
    transforms := &registry.transforms
    for i := 0; i < len(transforms.components); {
        if transforms.components[i].parent == entity {
            delete_entity(registry, transforms.entities[i])
            i = 0 // that moved other transforms to new slots, so start over
        } else {
            i += 1
        }
    }

    if has_component(&registry.transforms, entity)   do remove_component(&registry.transforms, entity)
    if has_component(&registry.renderables, entity)  do remove_component(&registry.renderables, entity)
    if has_component(&registry.point_lights, entity) do remove_component(&registry.point_lights, entity)
    if has_component(&registry.spot_lights, entity)  do remove_component(&registry.spot_lights, entity)

    registry.generations[entity.index] += 1
    append(&registry.free_indices, entity.index)
}

// Convenience wrapper: a root entity with only the given Transform, and one child per
// part of the model (a model has a variable number of parts) with its part's Renderable.
// Returns the root: moving or deleting it does the same to the whole model.
add_model_entities :: proc(registry: ^Registry, r: ^Renderer, model: Model_Handle, transform: Transform) -> Entity {
    root := add_entity(registry)
    add_component(&registry.transforms, root, transform)

    for part in r.models[model].parts {
        entity := add_entity(registry)
        add_component(&registry.transforms, entity, make_transform(parent = root))
        add_component(&registry.renderables, entity, Renderable{mesh = part.mesh, material = part.material})
    }
    return root
}

// Always create Transforms with this: a zero-initialized Transform has zero
// scale and an invalid rotation, which makes the object invisible.
// Its world matrix is all zeros until the next update_world_matrices.
make_transform :: proc(position := [3]f32{0, 0, 0},
                       rotation := linalg.QUATERNIONF32_IDENTITY,
                       scale    := [3]f32{1, 1, 1},
                       parent   := Entity{}) -> Transform {
    return {position = position, rotation = rotation, scale = scale, parent = parent}
}

// From the object's space to its parent's. Without a parent, that's the world.
// To place something in the world, use Transform.world instead.
transform_local_matrix :: proc(t: Transform) -> matrix[4,4]f32 {
    return linalg.matrix4_from_trs_f32(t.position, t.rotation, t.scale)
}

// Calculates every Transform.world. Call it once per frame, after everything that changes
// transforms and before everything that reads world (gather_lights and render_frame).
//
// It calculates each one from scratch, because the set isn't in any useful order: a
// parent's own world may not have been calculated yet.
update_world_matrices :: proc(transforms: ^Sparse_Set(Transform)) {
    for &transform, i in transforms.components {
        transform.world = world_matrix(transforms, transforms.entities[i])
    }
}

// Calculates one entity's world matrix right now, by multiplying its way up through its
// parents. Transform.world holds the same thing, but only as of the last update_world_matrices.
world_matrix :: proc(transforms: ^Sparse_Set(Transform), entity: Entity) -> matrix[4,4]f32 {
    world: matrix[4,4]f32 = 1 // identity
    for current := entity; current != {}; {
        transform := get_component(transforms, current)
        if transform == nil {
            log.panicf("world_matrix: %v needs the Transform of %v, which is deleted or has none", entity, current)
        }
        world   = transform_local_matrix(transform^) * world
        current = transform.parent
    }
    return world
}

// Moves the entity under another parent, or under none with {}. It stays where it is in the
// world: its position, rotation and scale change to be relative to the new parent.
// Panics if can_set_parent is false.
//
// One case can't look the same: when the old or new parent is unevenly scaled, and the object
// is turned relative to it. That would take a skew, which position, rotation and scale can't
// describe. The position, the way -Z points (so spot lights too) and the length along each of
// its axes still stay the same, but the angles between the axes change.
set_parent :: proc(transforms: ^Sparse_Set(Transform), entity, parent: Entity) {
    transform := get_component(transforms, entity)
    if transform == nil do log.panicf("set_parent: %v is deleted or has no Transform", entity)
    if !can_set_parent(transforms, entity, parent) {
        log.panicf("set_parent: %v can't go under %v, which is itself or below it", entity, parent)
    }
    if transform.parent == parent do return

    world        := world_matrix(transforms, entity)
    parent_world := world_matrix(transforms, parent) // the identity if there's no parent

    // parent_world * local = world, so local = inverse of parent_world * world
    local := linalg.inverse(parent_world) * world

    // Rotation: the directions of the object's axes, which are the columns of local. Only Z is
    // used as it is. The others are made perpendicular to it, in case of a skew.
    z := linalg.normalize(local[2].xyz)
    x := linalg.normalize(linalg.cross(local[1].xyz, z))
    y := linalg.cross(z, x)
    axes := matrix[3,3]f32{
        x.x, y.x, z.x,
        x.y, y.y, z.y,
        x.z, y.z, z.z,
    }

    // Scale: whatever makes each axis as long in the world as it was before
    unscaled := (matrix[3,3]f32)(parent_world) * axes
    for i in 0..<3 do transform.scale[i] = linalg.length(world[i].xyz) / linalg.length(unscaled[i])
    if linalg.determinant((matrix[3,3]f32)(local)) < 0 do transform.scale.x *= -1 // mirrored, which no rotation can do

    transform.position = local[3].xyz
    transform.rotation = linalg.quaternion_from_matrix3_f32(axes)
    transform.parent   = parent
}

// False if it would make a loop: parent is the entity itself, or somewhere below it.
can_set_parent :: proc(transforms: ^Sparse_Set(Transform), entity, parent: Entity) -> bool {
    for current := parent; current != {}; {
        if current == entity do return false
        transform := get_component(transforms, current)
        if transform == nil do log.panicf("can_set_parent: %v is deleted or has no Transform", current)
        current = transform.parent
    }
    return true
}

// Transforms normals: the inverse transpose of the world matrix's 3x3 part, so
// non-uniform scale doesn't skew them. The results aren't unit length;
// shaders normalize. Every scale component must be nonzero, including the parents'.
transform_normal_matrix :: proc(world: matrix[4,4]f32) -> matrix[4,4]f32 {
    return (matrix[4,4]f32)(linalg.inverse_transpose((matrix[3,3]f32)(world)))
}
