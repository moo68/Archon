#include "common.hlsl"

// Mirrors Stripes_Params in Odin
cbuffer Material_Params : register(b1, space3) {
    float4 color_a;
    float4 color_b;
    float stripe_count;
};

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

float4 fragment_main(VertexOutput input) : SV_Target0 {
    // Scroll the stripes over time (frame_fs, since this is the fragment stage)
    float v = input.uv.y * stripe_count + frame_fs.time;
    float4 stripe = (frac(v) < 0.5) ? color_a : color_b;
    return base_texture.Sample(base_sampler, input.uv) * stripe;
}
