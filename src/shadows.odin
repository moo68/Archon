package main

import "core:log"
import "core:math"
import "core:math/linalg"
import sdl "vendor:sdl3"

SUN_MAP_SIZE      :: 4096
SHADOW_BIAS_SLOPE :: 2
SUN_NEAR_PLANE    :: 0
SUN_FAR_PLANE     :: 40
SUN_BOX_SIZE      :: 24
SUN_DISTANCE      :: 20

// A shadow view is one direction a light looks in: a matrix, plus the layer of
// view_texture that it's drawn into. All lights share this many. Divisible by 6,
// the number of views a point light needs.
MAX_SHADOW_VIEWS     :: 36
SHADOW_VIEW_MAP_SIZE :: 1024 // width and height of each layer
SHADOW_VIEW_NEAR     :: 0.05 // objects closer to the light than this cast no shadow

// The widest cone (center to edge) a spot light can have and still cast shadows.
// The projection breaks at 90 degrees, and gets blurry well before that.
MAX_SHADOW_OUTER_ANGLE :: 75 * math.RAD_PER_DEG

// A point light shines every way, so it takes six shadow views in a row: one for
// each side of a cube around it. point_light_side in lighting.hlsl uses the same order.
NUM_POINT_LIGHT_VIEWS :: 6

@(rodata)
POINT_LIGHT_VIEW_DIRECTIONS := [NUM_POINT_LIGHT_VIEWS][3]f32{
    {1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1},
}

// Six 90 degree views would see everything exactly once. But near a view's edge, a
// lookup reads a few texels past it (see SHADOW_OFFSET_TEXELS and the 5x5 average in
// lighting.hlsl), which left bright lines where two views meet. So each view is wider
// by this many texels on every side.
POINT_LIGHT_VIEW_MARGIN :: 8

Shadow_Maps :: struct {
    sun_texture:  ^sdl.GPUTexture,
    view_texture: ^sdl.GPUTexture, // an array: layer i belongs to shadow view i
    pipeline:     ^sdl.GPUGraphicsPipeline,
    sampler:      ^sdl.GPUSampler,
}

create_shadow_maps :: proc(r: ^Renderer) -> (shadow_maps: Shadow_Maps) {
    shadow_maps.sun_texture = create_render_target(r.device, r.depth_format, {.DEPTH_STENCIL_TARGET, .SAMPLER},
        SUN_MAP_SIZE, SUN_MAP_SIZE)
    shadow_maps.view_texture = create_render_target(r.device, r.depth_format, {.DEPTH_STENCIL_TARGET, .SAMPLER},
        SHADOW_VIEW_MAP_SIZE, SHADOW_VIEW_MAP_SIZE, MAX_SHADOW_VIEWS)

    vert_path : cstring = "shaders/shadow_map.vert.spv"
    frag_path : cstring = "shaders/shadow_map.frag.spv"
    vert_stage := load_shader_stage(r.device, vert_path, .VERTEX, "vertex_main", num_uniform_buffers = 2)
    frag_stage := load_shader_stage(r.device, frag_path, .FRAGMENT, "fragment_main")

    shadow_maps.pipeline = create_pipeline(r, {
        vertex_stage     = vert_stage,
        fragment_stage   = frag_stage,
        attributes       = {.Position},
        depth_only       = true,
        depth_bias_slope = SHADOW_BIAS_SLOPE,
    })

    shadow_maps.sampler = sdl.CreateGPUSampler(r.device, {
        min_filter     = .LINEAR,
        mag_filter     = .LINEAR,
        mipmap_mode    = .LINEAR,
        address_mode_u = .CLAMP_TO_EDGE,
        address_mode_v = .CLAMP_TO_EDGE,
        address_mode_w = .REPEAT,
        enable_compare = true,
        compare_op     = .LESS_OR_EQUAL,
    })
    if shadow_maps.sampler == nil do log.panicf("Failed to create sampler! %s", sdl.GetError())

    sdl.ReleaseGPUShader(r.device, vert_stage)
    sdl.ReleaseGPUShader(r.device, frag_stage)

    return
}

destroy_shadow_maps :: proc(device: ^sdl.GPUDevice, shadow_maps: Shadow_Maps) {
    sdl.ReleaseGPUSampler(device, shadow_maps.sampler)
    sdl.ReleaseGPUGraphicsPipeline(device, shadow_maps.pipeline)
    sdl.ReleaseGPUTexture(device, shadow_maps.view_texture)
    sdl.ReleaseGPUTexture(device, shadow_maps.sun_texture)
}

// Like perspective, but the visible space is a box (width x height, from near to
// far) instead of a pyramid, so distance doesn't change an object's size. The
// view looks down -Z: z = -near becomes depth 0, and z = -far becomes depth 1.
orthographic :: proc(width, height, near, far: f32) -> (m: matrix[4,4]f32) {
    m[0, 0] = 2 / width
    m[1, 1] = 2 / height
    m[2, 2] = 1 / (near - far)
    m[2, 3] = near / (near - far)
    m[3, 3] = 1
    return
}

// An "up" for a view that looks along direction (normalized). WORLD_UP, unless the
// view looks (almost) straight up or down: then WORLD_UP can't compute "right".
view_up :: proc(direction: [3]f32) -> [3]f32 {
    return WORLD_UP if abs(direction.y) < 0.99 else [3]f32{0, 0, -1}
}

// Center to edge, for light_view_projection: 45 degrees, plus the margin.
point_light_view_angle :: proc() -> f32 {
    return math.atan(f32(SHADOW_VIEW_MAP_SIZE) / (SHADOW_VIEW_MAP_SIZE - 2 * POINT_LIGHT_VIEW_MARGIN))
}

// World space to a shadow view's map, seen from a point or spot light (the sun has
// sun_view_projection): a pyramid from the light's position to its range. angle is
// from the center to the edge, like a spot light's outer_angle. direction must be
// normalized.
light_view_projection :: proc(position, direction: [3]f32, angle, range: f32) -> matrix[4,4]f32 {
    // A field of view is edge to edge.
    // max and min: a very narrow cone or very short range still gives a valid projection.
    fov  := 2 * max(angle, 1 * math.RAD_PER_DEG)
    near := min(SHADOW_VIEW_NEAR, range / 2)

    projection := perspective(fov, 1, near, range) // nothing past range is lit, so nothing there needs a shadow
    view := linalg.matrix4_look_at_f32(position, position + direction, view_up(direction))
    return projection * view
}

// World space to the shadow map: a box around center, seen from the sun.
// direction must be normalized.
sun_view_projection :: proc(direction, center: [3]f32) -> matrix[4,4]f32 {
    up := view_up(direction)

    // Move the box only in whole-texel steps along the map's own axes. Otherwise
    // the scene lands on the texels differently every time the camera moves, and
    // shadow edges crawl.
    shadow_map_right := linalg.normalize(linalg.cross(direction, up))
    shadow_map_up    := linalg.cross(shadow_map_right, direction)
    texel_size       := f32(SUN_BOX_SIZE) / SUN_MAP_SIZE // world units
    x := linalg.dot(center, shadow_map_right)
    y := linalg.dot(center, shadow_map_up)
    center := center // parameters can't be assigned to
    center += shadow_map_right * (math.round(x / texel_size) * texel_size - x)
    center += shadow_map_up    * (math.round(y / texel_size) * texel_size - y)

    sun_projection := orthographic(SUN_BOX_SIZE, SUN_BOX_SIZE, SUN_NEAR_PLANE, SUN_FAR_PLANE)
    sun_view := linalg.matrix4_look_at_f32(center - direction * SUN_DISTANCE, center, up)

    return sun_projection * sun_view
}

// Draws every shadow map this frame needs: the sun's, if it casts shadows, and
// one layer per shadow view. Doesn't know which light a view belongs to.
render_shadow_maps :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, lights: Light_Data,
    transforms: ^Sparse_Set(Transform), renderables: ^Sparse_Set(Renderable)) {

    if lights.global.sun_casts_shadows {
        render_depth(command_buffer, r, r.shadow_maps.sun_texture, 0, r.shadow_maps.pipeline,
            lights.global.sun_view_projection, transforms, renderables)
    }
    for i in 0..<lights.num_shadow_views {
        render_depth(command_buffer, r, r.shadow_maps.view_texture, i, r.shadow_maps.pipeline,
            lights.shadow_views[i], transforms, renderables)
    }
}

// Draws the depth of every renderable into one layer of texture, as seen through
// view_projection. One render pass.
render_depth :: proc(command_buffer: ^sdl.GPUCommandBuffer, r: ^Renderer, texture: ^sdl.GPUTexture, layer: u32,
    pipeline: ^sdl.GPUGraphicsPipeline, view_projection: matrix[4,4]f32, transforms: ^Sparse_Set(Transform),
    renderables: ^Sparse_Set(Renderable)) {

    depth_target := sdl.GPUDepthStencilTargetInfo{
        texture          = texture,
        layer            = u8(layer),
        clear_depth      = 1.0,
        load_op          = .CLEAR,
        store_op         = .STORE,
        stencil_load_op  = .DONT_CARE,
        stencil_store_op = .DONT_CARE,
        // Never true: it would replace the whole texture, losing the layers already
        // drawn this frame. It would also keep a second copy of it in memory.
        cycle            = false,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, nil, 0, &depth_target)

    frame := Frame_Uniforms{
        view_projection = view_projection,
    }
    sdl.PushGPUVertexUniformData(command_buffer, 0, &frame, size_of(frame))

    sdl.BindGPUGraphicsPipeline(render_pass, pipeline)

    for renderable, i in renderables.components {
        entity    := renderables.entities[i]
        transform := get_component(transforms, entity)
        if transform == nil do log.panicf("render_depth: %v has a Renderable but no Transform", entity)

        object := Object_Uniforms{
            model = transform_matrix(transform^),
        }
        sdl.PushGPUVertexUniformData(command_buffer, 1, &object, size_of(object))

        draw_mesh(render_pass, r.meshes[renderable.mesh], {.Position})
    }

    sdl.EndGPURenderPass(render_pass)
}
