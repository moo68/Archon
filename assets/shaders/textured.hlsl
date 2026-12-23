#include "common.hlsl"

// Mirrors Textured_Params in main.odin
cbuffer Material_Params : register(b1, space3) {
    float4 tint;
};

Texture2D    base_texture : register(t0, space2);
SamplerState base_sampler : register(s0, space2);

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(2)]] float2 uv       : TEXCOORD2;
    [[vk::location(3)]] float4 color    : TEXCOORD3;
};

struct VertexOutput {
    float4 position : SV_Position;
    float4 color    : TEXCOORD0;
    float2 uv       : TEXCOORD1;
};

VertexOutput vertex_main(VertexInput input) {
    VertexOutput output;
    output.position = mul(frame_vs.view_projection, mul(model, float4(input.position, 1.0)));
    output.color    = input.color;
    output.uv       = input.uv;
    return output;
}

float4 fragment_main(VertexOutput input) : SV_Target0 {
    return base_texture.Sample(base_sampler, input.uv) * float4(input.color.rgb, 0.5) * tint;
}
