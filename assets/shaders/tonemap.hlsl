// Engine shader: the last step of a frame. Turns the HDR image into the colors that go
// to the screen, which can only show 0 to 1. Post-processing shaders don't include
// common.hlsl, and have their own texture and uniform slots.

Texture2D    scene_texture : register(t0, space2);
SamplerState scene_sampler : register(s0, space2);

// Matches Tonemap_Uniforms in post.odin.
cbuffer Tonemap_Uniforms : register(b0, space3) {
    float exposure;
    uint  curve;
};

// Match Tonemap_Curve in post.odin.
static const uint CURVE_NONE            = 0;
static const uint CURVE_REINHARD        = 1;
static const uint CURVE_KHRONOS_NEUTRAL = 2;

// Never reaches 1, however bright the color. Simple, but it also darkens ordinary colors
// (1 becomes 0.5), and pulls bright colors toward gray, since it treats red, green and
// blue separately.
float3 reinhard(float3 color) {
    return color / (color + 1.0);
}

// Khronos PBR Neutral: leaves colors below 0.8 alone, and only squeezes the brighter ones.
// From https://github.com/KhronosGroup/ToneMapping (PBR_Neutral), without its first step.
// That one subtracts the 4% of white light that every physically based material reflects.
// Our Blinn-Phong materials don't add it, so here it only turned shadows black.
float3 khronos_neutral(float3 color) {
    const float squeeze_start = 0.8;  // the brightness where squeezing begins
    const float desaturation  = 0.15; // how quickly very bright colors turn white

    float peak = max(color.r, max(color.g, color.b));
    if (peak < squeeze_start) return color;

    // Squeeze the brightest channel to below 1, and scale the others with it to keep the hue
    float room     = 1.0 - squeeze_start;
    float new_peak = 1.0 - room * room / (peak + room - squeeze_start);
    color *= new_peak / peak;

    // The more it was squeezed, the closer it gets to white
    float whiteness = 1.0 - 1.0 / (desaturation * (peak - new_peak) + 1.0);
    return lerp(color, new_peak, whiteness);
}

float4 fragment_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0 {
    float3 color = scene_texture.Sample(scene_sampler, uv).rgb * exposure;

    if (curve == CURVE_REINHARD)             color = reinhard(color);
    else if (curve == CURVE_KHRONOS_NEUTRAL) color = khronos_neutral(color);
    // CURVE_NONE: the screen's format cuts off everything above 1

    return float4(color, 1.0);
}
