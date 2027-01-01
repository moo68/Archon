// Blinn-Phong lighting, shared by every lit shader. Fill in a Surface in
// fragment_main and return shade_surface(surface). Include common.hlsl first.
//
//   color = base_color * (ambient * SSAO + diffuse from each light)
//         + specular * highlight from each light

static const float SHADOW_OFFSET_TEXELS = 3.4; // see shadow_normal_offset
static const uint  NUM_SUN_CASCADES     = 4;   // must match shadows.odin
static const float SUN_CASCADE_FADE     = 0.1; // how much of a cascade's width, at each edge, fades into the next one

// Mirrors GPU_Light in lights.odin. Change both together.
struct GPU_Light {
    float3 position;
    float  range;       // light fades to exactly zero here
    float3 color;       // color * intensity
    float  cone_scale;  // 0 for a point light
    float3 direction;   // normalized; unused by point lights
    float  cone_offset; // 1 for a point light
    int    first_shadow_view; // index into shadow_views; -1 = casts no shadow
    float  _padding0;   // separate floats: a float3 could be moved to a new 16-byte row
    float  _padding1;
    float  _padding2;
};

// Mirrors Global_Light_Uniforms in lights.odin. Change both together.
cbuffer Global_Light_Uniforms : register(b2, space3) {
    float3    ambient_light;
    uint      num_lights;
    float3    sun_direction; // the way the light travels; all zeros if there's no sun
    bool      sun_casts_shadows;
    float3    sun_color;     // color * intensity
    float     _light_padding; // cbuffer fields are global names, and lit.hlsl has a _padding too
    float4x4  sun_view_projections[NUM_SUN_CASCADES]; // world space to each cascade's map
};

// Storage buffers: like arrays, but without the 4 KB limit of uniforms
StructuredBuffer<GPU_Light> lights       : register(t7, space2); // the first num_lights are in use
StructuredBuffer<float4x4>  shadow_views : register(t8, space2); // world space to each view's map

// One layer per cascade, from small and sharp to large and coarse
Texture2DArray         sun_shadow_maps    : register(t0, space2);
SamplerComparisonState sun_shadow_sampler : register(s0, space2);

// One layer per shadow view: layer i is what shadow_views[i] sees
Texture2DArray         shadow_view_maps    : register(t1, space2);
SamplerComparisonState shadow_view_sampler : register(s1, space2);

// From ssao.hlsl, blurred: how much ambient light reaches each pixel of the screen, 0 to 1.
// With SSAO off, it's the white texture, which is a single pixel.
Texture2D<float> ssao_texture : register(t2, space2);

struct Surface {
    float3 position;         // world space
    float3 normal;           // world space, normalized. Can come from a normal map
    float3 geometric_normal; // the same without the normal map: shadows need the surface's real shape
    int2   pixel;            // where it is on the screen: SV_Position.xy
    float3 base_color;       // diffuse, and also ambient
    float3 specular;         // highlight color
    float  roughness;        // highlight size: 0 = small and sharp, 1 = broad
};

// One light's diffuse + specular. to_light and to_camera are normalized;
// light_color is what arrives at the surface (intensity and falloff included).
// Knows nothing about where lights are stored; shade_surface does the looping.
float3 shade_light(Surface surface, float3 to_camera, float3 to_light, float3 light_color) {
    float n_dot_l = dot(surface.normal, to_light);
    if (n_dot_l <= 0.0) return 0.0; // facing away: no diffuse, and no highlight either

    // Roughness 1..0 becomes a Blinn-Phong exponent of 2..2048
    float  shininess   = exp2(10.0 * (1.0 - surface.roughness) + 1.0);
    float3 half_vector = normalize(to_light + to_camera);
    float  highlight   = pow(saturate(dot(surface.normal, half_vector)), shininess);

    return light_color * n_dot_l * (surface.base_color + surface.specular * highlight);
}

// How much of a light's color arrives from this far away: inverse-square, faded
// so it reaches exactly zero at range (a plain inverse square never does).
float light_falloff(float distance, float range) {
    float ratio = distance / range;
    float fade  = saturate(1.0 - ratio * ratio * ratio * ratio);
    return fade * fade / max(distance * distance, 0.01); // max: no infinite brightness up close
}

// 1 inside a spot light's inner angle, fading to 0 at its outer angle. Always 1 for a point light.
float light_cone(GPU_Light light, float3 to_light) {
    float cone = saturate(dot(-to_light, light.direction) * light.cone_scale + light.cone_offset);
    return cone * cone; // softer edge
}

// How far to move a point off its surface before looking it up in a shadow map, so
// the surface doesn't shadow itself. It must cover the texels that one lookup reads
// (2.5 to each side), so it's a number of texels, converted to world units.
//
// The matrix's first row says how much the view shrinks the world horizontally: its
// length is 2 / (width of the view) for the sun, and for a spot light, the same thing
// at a distance of 1. A spot light's view gets wider with distance, so its texels do
// too: w is that distance. For the sun, w is always 1.
float shadow_normal_offset(float4x4 view_projection, float w, float map_size) {
    float texel_size = 2.0 * w / (length(view_projection[0].xyz) * map_size); // world units
    return SHADOW_OFFSET_TEXELS * texel_size;
}

// 1 if sunlight reaches this point, 0 if it doesn't, and in between at a shadow's edge.
float sun_visibility(float3 world_position, float3 normal) {
    float width, height, num_layers;
    sun_shadow_maps.GetDimensions(width, height, num_layers);

    // Use the first cascade that contains the point, since it's the sharpest. Near its edge,
    // fade into the next one, or there would be a visible line where the sharpness changes.
    float visibility = 0.0;
    float remaining  = 1.0; // the share of the answer that's left for the next cascades
    for (uint cascade = 0; cascade < NUM_SUN_CASCADES; cascade++) {
        float4x4 view_projection = sun_view_projections[cascade];
        float3   offset          = normal * shadow_normal_offset(view_projection, 1.0, width);
        float3   sun_position    = mul(view_projection, float4(world_position + offset, 1.0)).xyz;
        float2   uv              = sun_position.xy * float2(0.5, -0.5) + 0.5;

        // How far inside the cascade the point is, from its nearest side: 0 at the edge, 0.5 in the middle
        float  margin = 3.0 / width; // the 5x5 average reads up to 2.5 texels away
        float2 inside = min(uv, 1.0 - uv) - margin;
        float  edge   = min(min(inside.x, inside.y), min(sun_position.z, 1.0 - sun_position.z));
        if (edge <= 0.0) continue; // outside

        // Average 5x5 comparisons, for a soft edge
        float total_visibility = 0;
        for (int x = -2; x <= 2; x++) {
            for (int y = -2; y <= 2; y++) {
                float3 coordinates = float3(uv + float2(x, y) / width, cascade);
                total_visibility += sun_shadow_maps.SampleCmpLevelZero(sun_shadow_sampler, coordinates, sun_position.z);
            }
        }

        float share = remaining * min(edge / SUN_CASCADE_FADE, 1.0);
        visibility += share * total_visibility / 25.0;
        remaining  -= share;
        if (remaining <= 0.0) break; // not near the edge, so this cascade was enough
    }
    return visibility + remaining; // past the last cascade, everything is lit
}

// Like sun_visibility, for one shadow view.
float shadow_view_visibility(uint view, float3 world_position, float3 normal) {
    float4x4 view_projection = shadow_views[view];

    // The distance in front of the light
    float w = mul(view_projection, float4(world_position, 1.0)).w;
    if (w <= 0.0) return 1.0; // behind it

    float width, height, num_layers;
    shadow_view_maps.GetDimensions(width, height, num_layers);
    world_position += normal * shadow_normal_offset(view_projection, w, width);

    // The perspective divide: dividing by w makes farther things smaller. The GPU does
    // it by itself for SV_Position, but not here. The sun doesn't need it, since an
    // orthographic projection always has w = 1.
    float4 view_position = mul(view_projection, float4(world_position, 1.0));
    float3 projected     = view_position.xyz / view_position.w;
    float2 uv            = projected.xy * float2(0.5, -0.5) + 0.5;

    if (any(uv < 0.0) || any(uv > 1.0) || projected.z > 1.0) return 1.0;

    float total_visibility = 0;
    for (int x = -2; x <= 2; x++) {
        for (int y = -2; y <= 2; y++) {
            float3 coordinates = float3(uv + float2(x, y) / width, view);
            total_visibility += shadow_view_maps.SampleCmpLevelZero(shadow_view_sampler, coordinates, projected.z);
        }
    }
    return total_visibility / 25.0;
}

// Which of a point light's six shadow views sees this direction (from the light to a
// point): the side of a cube around the light that it passes through, which is the
// axis it goes along the most. Same order as POINT_LIGHT_VIEW_DIRECTIONS in shadows.odin.
uint point_light_side(float3 direction) {
    float3 size = abs(direction);
    if (size.x >= size.y && size.x >= size.z) return direction.x > 0.0 ? 0 : 1;
    if (size.y >= size.z)                     return direction.y > 0.0 ? 2 : 3;
    return direction.z > 0.0 ? 4 : 5;
}

// How much of the ambient light reaches a pixel, from 0 to 1.
float ambient_visibility(int2 pixel) {
    int2 size;
    ssao_texture.GetDimensions(size.x, size.y);
    return ssao_texture.Load(int3(min(pixel, size - 1), 0)); // min: for the 1x1 white texture
}

// All the light leaving the surface toward the camera.
float3 shade_surface(Surface surface) {
    float3 to_camera = normalize(frame_fs.camera_position - surface.position);

    float3 color = surface.base_color * ambient_light * ambient_visibility(surface.pixel);

    // Without a sun, the zero direction makes shade_light return 0
    float3 sunlight = sun_color;
    if (sun_casts_shadows) sunlight *= sun_visibility(surface.position, surface.geometric_normal);
    color += shade_light(surface, to_camera, -sun_direction, sunlight);

    for (uint i = 0; i < num_lights; i++) {
        float3 offset   = lights[i].position - surface.position;
        float  distance = max(length(offset), 0.0001); // never divide by zero
        float3 to_light = offset / distance;
        float3 arriving = lights[i].color * light_falloff(distance, lights[i].range) * light_cone(lights[i], to_light);
        if (lights[i].first_shadow_view >= 0) {
            uint view = lights[i].first_shadow_view;
            if (lights[i].cone_scale == 0.0) view += point_light_side(-to_light); // a point light
            arriving *= shadow_view_visibility(view, surface.position, surface.geometric_normal);
        }
        color += shade_light(surface, to_camera, to_light, arriving);
    }
    return color;
}
