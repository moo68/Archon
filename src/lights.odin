package main

// Lights: the component types, gathering them into a plain struct (Light_Data),
// and the GPU buffers that render_frame copies it into. The shading itself is in
// assets/shaders/include/lighting.hlsl.

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:mem"
import sdl "vendor:sdl3"

// How many lights can exist at once. All of them are sent to the GPU every
// frame, and every lit pixel loops over all of them.
MAX_LIGHTS :: 64

// Shines in every direction from its entity's position in the world. Rotation and
// scale don't matter: no Transform ever changes range or intensity.
Point_Light :: struct {
    color:     [3]f32,
    intensity: f32,    // brightness at a distance of 1 unit
    range:     f32,    // fades to exactly zero here; must be > 0
    casts_shadows: bool, // off by default: it takes 6 of the MAX_SHADOW_VIEWS, and draws the scene 6 more times
}

// Shines in a cone from its entity's position in the world, along the direction its -Z
// points there (the same forward as glTF lights). Scale never changes range, intensity or the angles.
// The angles go from the center of the cone to its edge, in radians: full
// brightness inside inner_angle, fading to zero at outer_angle.
Spot_Light :: struct {
    color:       [3]f32,
    intensity:   f32,    // brightness at a distance of 1 unit
    range:       f32,    // fades to exactly zero here; must be > 0
    inner_angle: f32,    // 0 <= inner_angle <= outer_angle
    outer_angle: f32,    // at most a quarter turn (90 degrees), or MAX_SHADOW_OUTER_ANGLE if it casts shadows
    casts_shadows: bool, // off by default: it takes one of the MAX_SHADOW_VIEWS, and draws the scene once more
}

// The sun (or moon): parallel light from infinitely far away. Not a component,
// since there's only ever one: set renderer.sun. Zero intensity means no sun.
Directional_Light :: struct {
    direction: [3]f32, // the way the light travels ({0, -1, 0} = straight down); any length
    color:     [3]f32,
    intensity: f32,    // brightness everywhere, since there's no falloff
    casts_shadows: bool, // off by default, like a spot light's; doesn't use a shadow view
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
    first_shadow_view: i32, // index into Light_Data.shadow_views; -1 = casts no shadow
    _padding:          [3]f32,
}
#assert(size_of(GPU_Light) == 64) // what the shader steps by

// The lighting that reaches every pixel, wherever it is, plus the number of lights
// in the lights buffer.
// Mirrors cbuffer Global_Light_Uniforms in lighting.hlsl. Change both together.
// Pushed once per frame to slot 2 of the fragment stage.
Global_Light_Uniforms :: struct {
    ambient_light:       [3]f32,
    num_lights:          u32,
    sun_direction:       [3]f32, // normalized; all zeros if there's no sun
    sun_casts_shadows:   b32,    // 4 bytes, like HLSL's bool
    sun_color:           [3]f32, // color * intensity
    _light_padding:      f32,
    // World space to each cascade's map. Set by render_frame, since they depend on the window's shape
    sun_view_projections: [NUM_SUN_CASCADES]matrix[4,4]f32,
}

// All of a frame's lighting, on the CPU. Never uploaded as one piece: render_frame
// sends each part to a different place.
Light_Data :: struct {
    global:           Global_Light_Uniforms,            // pushed as a uniform
    lights:           [MAX_LIGHTS]GPU_Light,            // copied to Light_Buffers.lights; global.num_lights are in use
    shadow_views:     [MAX_SHADOW_VIEWS]matrix[4,4]f32, // world space to each view's map; copied to Light_Buffers.shadow_views
    num_shadow_views: u32,
}

// Storage buffers: arrays the shader can read that are too big for uniforms (SDL's
// Vulkan backend silently cuts those off at 4 KB). Refilled every frame by upload_light_buffers.
Light_Buffers :: struct {
    lights:          ^sdl.GPUBuffer,         // [MAX_LIGHTS]GPU_Light
    shadow_views:    ^sdl.GPUBuffer,         // [MAX_SHADOW_VIEWS]matrix[4,4]f32
    transfer_buffer: ^sdl.GPUTransferBuffer, // CPU-visible memory that both are copied from
}

@(private="file") LIGHTS_SIZE       :: size_of([MAX_LIGHTS]GPU_Light)
@(private="file") SHADOW_VIEWS_SIZE :: size_of([MAX_SHADOW_VIEWS]matrix[4,4]f32)

create_light_buffers :: proc(device: ^sdl.GPUDevice) -> (buffers: Light_Buffers) {
    buffers.lights       = create_buffer(device, {.GRAPHICS_STORAGE_READ}, LIGHTS_SIZE)
    buffers.shadow_views = create_buffer(device, {.GRAPHICS_STORAGE_READ}, SHADOW_VIEWS_SIZE)
    buffers.transfer_buffer = sdl.CreateGPUTransferBuffer(device, {usage = .UPLOAD, size = LIGHTS_SIZE + SHADOW_VIEWS_SIZE})
    if buffers.transfer_buffer == nil do log.panicf("Failed to create transfer buffer! %s", sdl.GetError())
    return
}

destroy_light_buffers :: proc(device: ^sdl.GPUDevice, buffers: Light_Buffers) {
    sdl.ReleaseGPUTransferBuffer(device, buffers.transfer_buffer)
    sdl.ReleaseGPUBuffer(device, buffers.shadow_views)
    sdl.ReleaseGPUBuffer(device, buffers.lights)
}

// Copies this frame's lights and shadow views to the GPU. Must be called outside a render pass.
// Everything cycles here (unlike the shadow maps), because the GPU may still be
// reading last frame's data. The extra copies are only a few KB.
upload_light_buffers :: proc(command_buffer: ^sdl.GPUCommandBuffer, device: ^sdl.GPUDevice,
    buffers: Light_Buffers, data: Light_Data) {

    data := data // parameters aren't addressable

    mapped := sdl.MapGPUTransferBuffer(device, buffers.transfer_buffer, true)
    if mapped == nil do log.panicf("Failed to map transfer buffer! %s", sdl.GetError())
    bytes := cast([^]byte)mapped
    mem.copy(&bytes[0], &data.lights, LIGHTS_SIZE)
    mem.copy(&bytes[LIGHTS_SIZE], &data.shadow_views, SHADOW_VIEWS_SIZE)
    sdl.UnmapGPUTransferBuffer(device, buffers.transfer_buffer)

    copy_pass := sdl.BeginGPUCopyPass(command_buffer)
    sdl.UploadToGPUBuffer(copy_pass, {transfer_buffer = buffers.transfer_buffer, offset = 0},
        {buffer = buffers.lights, offset = 0, size = LIGHTS_SIZE}, true)
    sdl.UploadToGPUBuffer(copy_pass, {transfer_buffer = buffers.transfer_buffer, offset = LIGHTS_SIZE},
        {buffer = buffers.shadow_views, offset = 0, size = SHADOW_VIEWS_SIZE}, true)
    sdl.EndGPUCopyPass(copy_pass)
}

// Takes the next free shadow view for a light. Returns its index.
@(private="file")
add_shadow_view :: proc(data: ^Light_Data, view_projection: matrix[4,4]f32) -> i32 {
    if data.num_shadow_views >= MAX_SHADOW_VIEWS {
        log.panicf("gather_lights: the lights need more than MAX_SHADOW_VIEWS (%d) shadow views", MAX_SHADOW_VIEWS)
    }
    index := data.num_shadow_views
    data.shadow_views[index] = view_projection
    data.num_shadow_views += 1
    return i32(index)
}

// Gathers every light in the scene. Rebuilt from scratch each frame, so moving
// or changing a light needs nothing else. Call update_world_matrices first.
gather_lights :: proc(sun: Directional_Light, ambient_light: [3]f32,
    transforms: ^Sparse_Set(Transform), point_lights: ^Sparse_Set(Point_Light),
    spot_lights: ^Sparse_Set(Spot_Light)) -> (data: Light_Data) {

    // Set the values for Global_Light_Uniforms
    data.global.ambient_light = ambient_light
    if sun.intensity > 0 {
        if sun.direction == {} do log.panicf("gather_lights: the sun has an intensity but no direction")
        data.global.sun_direction = linalg.normalize(sun.direction)
        data.global.sun_color     = sun.color * sun.intensity
        data.global.sun_casts_shadows = b32(sun.casts_shadows)
    }

    // If there's ever more lights in the scene than MAX_LIGHTS, panic!
    total := len(point_lights.components) + len(spot_lights.components)
    if total > MAX_LIGHTS do log.panicf("gather_lights: %d lights, but MAX_LIGHTS is %d", total, MAX_LIGHTS)

    // Fill in point light data
    for light, i in point_lights.components {
        entity    := point_lights.entities[i]
        transform := get_component(transforms, entity)
        if transform == nil do log.panicf("gather_lights: %v has a Point_Light but no Transform", entity)
        if light.range <= 0 do log.panicf("gather_lights: %v has a Point_Light with range %v", entity, light.range)

        position := transform.world[3].xyz // the last column is where the object's origin ends up

        first_shadow_view: i32 = -1
        if light.casts_shadows {
            first_shadow_view = i32(data.num_shadow_views)
            for direction in POINT_LIGHT_VIEW_DIRECTIONS {
                add_shadow_view(&data, light_view_projection(position, direction,
                    point_light_view_angle(), light.range))
            }
        }

        data.lights[data.global.num_lights] = {
            position    = position,
            range       = light.range,
            color       = light.color * light.intensity,
            cone_scale  = 0,
            cone_offset = 1,
            first_shadow_view = first_shadow_view,
        }
        data.global.num_lights += 1
    }

    // Fill in spot light data
    for light, i in spot_lights.components {
        entity    := spot_lights.entities[i]
        transform := get_component(transforms, entity)
        if transform == nil do log.panicf("gather_lights: %v has a Spot_Light but no Transform", entity)
        if light.range <= 0 do log.panicf("gather_lights: %v has a Spot_Light with range %v", entity, light.range)
        if light.inner_angle < 0 || light.inner_angle > light.outer_angle || light.outer_angle > math.PI / 2 {
            log.panicf("gather_lights: %v has a Spot_Light with bad angles (inner %v, outer %v radians)",
                entity, light.inner_angle, light.outer_angle)
        }

        position  := transform.world[3].xyz
        direction := linalg.normalize(-transform.world[2].xyz) // the third column is where +Z points

        // A light that casts shadows takes the next free shadow view
        first_shadow_view: i32 = -1
        if light.casts_shadows {
            if light.outer_angle > MAX_SHADOW_OUTER_ANGLE {
                log.panicf("gather_lights: %v has a Spot_Light that casts shadows, but its outer angle (%v radians) is over MAX_SHADOW_OUTER_ANGLE",
                    entity, light.outer_angle)
            }
            first_shadow_view = add_shadow_view(&data, light_view_projection(position, direction,
                light.outer_angle, light.range))
        }

        // Maps cos(outer_angle) to 0 and cos(inner_angle) to 1.
        // max: equal angles give a hard edge, not a division by zero.
        cos_outer := math.cos(light.outer_angle)
        scale     := 1 / max(math.cos(light.inner_angle) - cos_outer, 0.0001)

        data.lights[data.global.num_lights] = {
            position    = position,
            range       = light.range,
            color       = light.color * light.intensity,
            cone_scale  = scale,
            direction   = direction,
            cone_offset = -cos_outer * scale,
            first_shadow_view = first_shadow_view,
        }
        data.global.num_lights += 1
    }
    return
}
