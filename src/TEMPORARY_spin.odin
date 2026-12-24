package main

// ##########################################################################
// TEMPORARY: SPARSE SET TEST (sparse sets step 2). DELETE THIS WHOLE FILE.
// ##########################################################################
// Exists only to prove arbitrary component combinations work. Expected to be
// deleted soon (before Point_Light is added), together with:
//   - the `spins` field in Registry and its line in destroy_registry (entity.odin)
//   - the "TEMPORARY (sparse set test)" blocks in main.odin
// ##########################################################################

import "core:log"
import "core:math/linalg"

// TEMPORARY: rotates an entity's Transform at a constant rate.
Spin :: struct {
    axis:  [3]f32, // normalized by update_spin
    speed: f32,    // radians per second
}

// TEMPORARY: a system that takes only the two sets it needs.
update_spin :: proc(spins: ^Sparse_Set(Spin), transforms: ^Sparse_Set(Transform), dt: f32) {
    for spin, i in spins.components {
        entity    := spins.entities[i]
        transform := get_component(transforms, entity)
        if transform == nil do log.panicf("update_spin: entity %v has a Spin but no Transform", entity)

        step := linalg.quaternion_angle_axis_f32(spin.speed * dt, linalg.normalize(spin.axis))
        transform.rotation = linalg.normalize(step * transform.rotation)
    }
}
