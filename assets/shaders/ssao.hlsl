// Engine shader: how much ambient light reaches each pixel, from 1 (all of it) to 0 (none).
//
// Spreads points through a hemisphere above the surface, and counts how many of them are
// behind something the camera sees. Many blocked points mean the surface is in a corner
// or a crease. The result is grainy, and needs a blur (see rotation below).
#include "scene_depth.hlsl"

static const uint  NUM_POINTS = 16;
static const float TAU        = 6.2831853; // a full turn, in radians

// Mirrors SSAO_Uniforms in ssao.odin. Change both together.
cbuffer SSAO_Uniforms : register(b1, space3) {
    float4x4 projection;
    float    radius;   // of the hemisphere, in world units
    float    bias;     // how far in front of a point a surface must be to block it, in world units
    float    strength; // 1 = as calculated, higher = darker
};

// Point number i of a hemisphere with a radius of 1, where +Z is straight up from the surface.
//
// The direction and distance have to look random, but cover everything evenly, which 16
// truly random points wouldn't. Multiplying i by these two constants and keeping only the
// part after the decimal point does that: each new value lands in a gap between the others.
float3 hemisphere_point(uint i, float rotation) {
    float angle = TAU * frac(i * 0.7548777) + rotation; // around the normal
    float up    = 1.0 - (i + 0.5) / NUM_POINTS;         // from almost straight up to almost flat
    float side  = sqrt(1.0 - up * up);                  // makes the direction's length 1

    // Squaring moves the points closer to the center, so nearby surfaces count the most
    float distance = frac(i * 0.5698403 + 0.5);
    distance = lerp(0.1, 1.0, distance * distance);

    return float3(cos(angle) * side, sin(angle) * side, up) * distance;
}

// 1 if something the camera sees blocks this point, 0 if not. In between if what blocks
// it is far away from the surface that's being shaded.
float point_occlusion(float3 position, float surface_z) {
    // From view space to a pixel: the reverse of view_position
    float4 projected = mul(projection, float4(position, 1.0));
    if (projected.w <= 0.0) return 0.0; // behind the camera

    int2 size;
    scene_depth.GetDimensions(size.x, size.y);
    float2 uv = projected.xy / projected.w * float2(0.5, -0.5) + 0.5;

    // What the camera sees there. The camera looks along -Z, so a larger z is closer to it.
    float seen_z = view_position(int2(floor(uv * size))).z;
    if (seen_z < position.z + bias) return 0.0; // it's behind the point

    // The range check. Something much closer to the camera than the surface isn't really
    // near it, so it shouldn't darken it: past one radius, it counts less and less.
    return smoothstep(0.0, 1.0, radius / abs(surface_z - seen_z));
}

float fragment_main(float4 screen_position : SV_Position) : SV_Target0 {
    int2 pixel = int2(screen_position.xy);
    if (scene_depth.Load(int3(pixel, 0)) == 1.0) return 1.0; // nothing was drawn here

    float3 position = view_position(pixel);
    float3 normal   = view_normal(pixel);

    // Two directions along the surface, at right angles to the normal and to each other.
    // Any two will do. They start from an axis that isn't (almost) the same as the normal.
    float3 axis      = abs(normal.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 tangent   = normalize(cross(axis, normal));
    float3 bitangent = cross(normal, tangent);

    // Turn the points by a different angle at each pixel of a 4x4 tile. Without this,
    // neighbors make the same mistakes, which shows as bands. With it, they show as grain,
    // which a 4x4 blur removes, since it always covers all 16 angles.
    int2  tile     = pixel % 4;
    float rotation = TAU * (tile.y * 4 + tile.x) / 16.0;

    float occlusion = 0.0;
    for (uint i = 0; i < NUM_POINTS; i++) {
        float3 offset = hemisphere_point(i, rotation) * radius;
        offset = tangent * offset.x + bitangent * offset.y + normal * offset.z; // point it along the normal
        occlusion += point_occlusion(position + offset, position.z);
    }
    return pow(saturate(1.0 - occlusion / NUM_POINTS), strength); // 1 stays 1, and lower values drop faster
}
