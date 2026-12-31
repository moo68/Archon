// Engine shader: depth only, like shadow_map.hlsl, but for surfaces with holes. Used for
// every material whose shader is Cutout. Skips the same pixels as that shader, so shadows
// and SSAO see the real shape.
#include "common.hlsl"

// The start of the material's own params. Every Cutout shader's params begin with these
// three, whatever comes after them; check_cutout_params in assets.odin makes sure.
cbuffer Material_Params : register(b1, space3) {
    float4 base_color;
    float2 uv_scale;
    float  alpha_cutoff;
};

// Depth passes have none of the once-per-frame textures, so the material's first one
// is in slot 0. That's the one with the alpha.
Texture2D    base_texture : register(t0, space2);
SamplerState base_sampler : register(s0, space2);

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(2)]] float2 uv       : TEXCOORD2;
};

struct VertexOutput {
    float4 position : SV_Position;
    float2 uv       : TEXCOORD0;
};

VertexOutput vertex_main(VertexInput input) {
    VertexOutput output;
    output.position = mul(frame_vs.view_projection, mul(model, float4(input.position, 1.0)));
    output.uv       = input.uv;
    return output;
}

// No color output. A pixel that isn't skipped gets its depth written, as usual.
void fragment_main(VertexOutput input) {
    float alpha = base_texture.Sample(base_sampler, input.uv * uv_scale).a * base_color.a;
    clip(alpha - alpha_cutoff); // must match the Cutout shaders, like lit.hlsl
}
