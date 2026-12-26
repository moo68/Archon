package main

// A sparse set stores one component type for any subset of entities.
//
//   sparse:     indexed by entity.index -> slot in the dense arrays (or NONE)
//   entities:   dense, packed; which entity owns each slot
//   components: dense, packed; same order as entities
//
// Lookup by entity is O(1) (two array reads), and iterating the dense arrays
// touches only the entities that have this component, tightly packed.
//
// Lookups also compare the stored entity's generation, so the id of a deleted
// entity finds nothing, even after its index has been reused.
//
// Removal swap-removes (the last slot moves into the hole), so dense order
// isn't stable. A pointer from get_component is only valid until the next
// add or remove on the same set: store entities and handles, never pointers.
//
// The zero value is ready to use. Memory is reserved on the first add.

import "core:log"

SPARSE_SET_RESERVE :: 8192 // slots reserved up front; arrays still grow past it if needed

@(private="file")
NONE :: max(u32)

Sparse_Set :: struct($T: typeid) {
    sparse:     [dynamic]u32,
    entities:   [dynamic]Entity,
    components: [dynamic]T,
}

add_component :: proc(set: ^Sparse_Set($T), entity: Entity, component: T) {
    if cap(set.entities) == 0 {
        reserve(&set.sparse, SPARSE_SET_RESERVE)
        reserve(&set.entities, SPARSE_SET_RESERVE)
        reserve(&set.components, SPARSE_SET_RESERVE)
    }

    // Grow sparse to cover this entity; new entries mean "no component"
    if int(entity.index) >= len(set.sparse) {
        old_len := len(set.sparse)
        resize(&set.sparse, int(entity.index) + 1)
        for i in old_len..<len(set.sparse) do set.sparse[i] = NONE
    }
    if slot := set.sparse[entity.index]; slot != NONE {
        owner := set.entities[slot]
        if owner == entity do log.panicf("add_component: %v already has a %v", entity, typeid_of(T))
        log.panicf("add_component: can't add a %v to %v, because %v has one at the same index. " +
            "One of them is deleted (see delete_entity)", typeid_of(T), entity, owner)
    }

    set.sparse[entity.index] = u32(len(set.entities))
    append(&set.entities, entity)
    append(&set.components, component)
}

has_component :: proc(set: ^Sparse_Set($T), entity: Entity) -> bool {
    if int(entity.index) >= len(set.sparse) do return false
    slot := set.sparse[entity.index]
    return slot != NONE && set.entities[slot] == entity
}

// Returns nil if the entity doesn't have this component.
get_component :: proc(set: ^Sparse_Set($T), entity: Entity) -> ^T {
    if !has_component(set, entity) do return nil
    return &set.components[set.sparse[entity.index]]
}

// Swap-removes: the last slot moves into the removed one, so the dense arrays stay packed.
remove_component :: proc(set: ^Sparse_Set($T), entity: Entity) {
    if !has_component(set, entity) {
        log.panicf("remove_component: %v has no %v", entity, typeid_of(T))
    }

    slot := set.sparse[entity.index]
    last := u32(len(set.entities) - 1)
    moved_entity := set.entities[last]

    set.entities[slot]   = moved_entity
    set.components[slot] = set.components[last]
    set.sparse[moved_entity.index] = slot
    set.sparse[entity.index] = NONE // after the line above, in case entity was the last one

    pop(&set.entities)
    pop(&set.components)
}

destroy_sparse_set :: proc(set: ^Sparse_Set($T)) {
    delete(set.sparse)
    delete(set.entities)
    delete(set.components)
    set^ = {}
}
