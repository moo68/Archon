package main

// Lights: the component types, and gathering them into the plain struct that
// render_frame pushes to the GPU. The shading itself is in
// assets/shaders/include/lighting.hlsl.

import "core:log"
import "core:math"
import "core:math/linalg"

// How many lights can exist at once. All of them are sent to the GPU every
// frame, and every lit pixel loops over all of them.
MAX_LIGHTS :: 64

// Shines in every direction from its entity's Transform.position (rotation and
// scale don't matter).
Point_Light :: struct {
    color:     [3]f32,
    intensity: f32,    // brightness at a distance of 1 unit
    range:     f32,    // fades to exactly zero here; must be > 0
}

// Shines in a cone from its entity's Transform.position, along the direction the
// transform's rotation points -Z (the same forward as glTF lights).
// The angles go from the center of the cone to its edge, in radians: full
// brightness inside inner_angle, fading to zero at outer_angle.
Spot_Light :: struct {
    color:       [3]f32,
    intensity:   f32,    // brightness at a distance of 1 unit
    range:       f32,    // fades to exactly zero here; must be > 0
    inner_angle: f32,    // 0 <= inner_angle <= outer_angle
    outer_angle: f32,    // at most a quarter turn (90 degrees)
}

// The sun (or moon): parallel light from infinitely far away. Not a component,
// since there's only ever one: set renderer.sun. Zero intensity means no sun.
Directional_Light :: struct {
    direction: [3]f32, // the way the light travels ({0, -1, 0} = straight down); any length
    color:     [3]f32,
    intensity: f32,    // brightness everywhere, since there's no falloff
}

// Mirrors struct GPU_Light in lighting.hlsl. Change both together.
// Point and spot lights share this. The shader computes
//     cone = saturate(cos(angle from direction) * cone_scale + cone_offset)
// so a point light is one with scale 0 and offset 1: always fully lit.
GPU_Light :: struct {
    position:    [3]f32,
    range:       f32,
    color:       [3]f32, // color * intensity
    cone_scale:  f32,
    direction:   [3]f32, // normalized; unused by point lights
    cone_offset: f32,
}

// Mirrors cbuffer Light_Uniforms in lighting.hlsl. Change both together.
// Pushed once per frame to slot 2 of the fragment stage.
Light_Uniforms :: struct {
    ambient_light:       [3]f32,
    num_lights:          u32,
    sun_direction:       [3]f32, // normalized; all zeros if there's no sun
    _padding0:           f32,
    sun_color:           [3]f32, // color * intensity
    _padding1:           f32,
    sun_view_projection: matrix[4,4]f32, // world space to the shadow map
    lights:              [MAX_LIGHTS]GPU_Light,
}

// SDL's Vulkan backend exposes only the first 4 KB of a uniform push, and
// doesn't report an error for more.
#assert(size_of(Light_Uniforms) <= 4096)

// Gathers every light in the scene. Rebuilt from scratch each frame, so moving
// or changing a light needs nothing else.
make_light_uniforms :: proc(sun: Directional_Light, ambient_light: [3]f32, shadow_center: [3]f32,
    transforms: ^Sparse_Set(Transform), point_lights: ^Sparse_Set(Point_Light),
    spot_lights: ^Sparse_Set(Spot_Light)) -> (uniforms: Light_Uniforms) {

    uniforms.ambient_light = ambient_light

    if sun.intensity > 0 {
        if sun.direction == {} do log.panicf("make_light_uniforms: the sun has an intensity but no direction")
        uniforms.sun_direction = linalg.normalize(sun.direction)
        uniforms.sun_color     = sun.color * sun.intensity
        uniforms.sun_view_projection = sun_view_projection(uniforms.sun_direction, shadow_center)
    }

    total := len(point_lights.components) + len(spot_lights.components)
    if total > MAX_LIGHTS do log.panicf("make_light_uniforms: %d lights, but MAX_LIGHTS is %d", total, MAX_LIGHTS)

    for light, i in point_lights.components {
        entity    := point_lights.entities[i]
        transform := get_component(transforms, entity)
        if transform == nil do log.panicf("make_light_uniforms: %v has a Point_Light but no Transform", entity)
        if light.range <= 0 do log.panicf("make_light_uniforms: %v has a Point_Light with range %v", entity, light.range)

        uniforms.lights[uniforms.num_lights] = {
            position    = transform.position,
            range       = light.range,
            color       = light.color * light.intensity,
            cone_scale  = 0,
            cone_offset = 1,
        }
        uniforms.num_lights += 1
    }

    for light, i in spot_lights.components {
        entity    := spot_lights.entities[i]
        transform := get_component(transforms, entity)
        if transform == nil do log.panicf("make_light_uniforms: %v has a Spot_Light but no Transform", entity)
        if light.range <= 0 do log.panicf("make_light_uniforms: %v has a Spot_Light with range %v", entity, light.range)
        if light.inner_angle < 0 || light.inner_angle > light.outer_angle || light.outer_angle > math.PI / 2 {
            log.panicf("make_light_uniforms: %v has a Spot_Light with bad angles (inner %v, outer %v radians)",
                entity, light.inner_angle, light.outer_angle)
        }

        // Maps cos(outer_angle) to 0 and cos(inner_angle) to 1.
        // max: equal angles give a hard edge, not a division by zero.
        cos_outer := math.cos(light.outer_angle)
        scale     := 1 / max(math.cos(light.inner_angle) - cos_outer, 0.0001)

        uniforms.lights[uniforms.num_lights] = {
            position    = transform.position,
            range       = light.range,
            color       = light.color * light.intensity,
            cone_scale  = scale,
            direction   = linalg.normalize(linalg.mul(transform.rotation, [3]f32{0, 0, -1})),
            cone_offset = -cos_outer * scale,
        }
        uniforms.num_lights += 1
    }
    return
}
