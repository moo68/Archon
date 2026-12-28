// Engine shader: removes the grain that ssao.hlsl leaves.
//
// Averages 4x4 pixels, which always covers all 16 of its angles, wherever the 4x4 is.
// Pixels that aren't on the same surface as this one are left out, so an object's
// occlusion doesn't smear onto what's behind it.
#include "scene_depth.hlsl"

Texture2D<float> ssao_texture : register(t1, space2);

// How far from this pixel's surface another one can be and still count as the same, in world units
static const float MAX_SURFACE_DISTANCE = 0.1;

float fragment_main(float4 screen_position : SV_Position) : SV_Target0 {
    int2 pixel = int2(screen_position.xy);
    if (scene_depth.Load(int3(pixel, 0)) == 1.0) return 1.0; // nothing was drawn here

    float3 position = view_position(pixel);
    float3 normal   = view_normal(pixel);

    float total      = 0.0;
    float num_pixels = 0.0;
    for (int y = -2; y <= 1; y++) {
        for (int x = -2; x <= 1; x++) {
            int2 neighbor = pixel + int2(x, y);

            // How far the neighbor is above or below this pixel's surface. Comparing depths
            // would be simpler, but a floor seen at a shallow angle has very different
            // depths from one pixel to the next, though it's all one surface.
            float surface_distance = abs(dot(view_position(neighbor) - position, normal));
            if (surface_distance > MAX_SURFACE_DISTANCE) continue;

            total      += ssao_texture.Load(int3(neighbor, 0));
            num_pixels += 1.0;
        }
    }
    return total / num_pixels; // never 0: the pixel itself always counts
}
