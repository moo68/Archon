// Engine shader: base color times texture, no lighting. glTF models use it
// (add_model fills Unlit_Params from each material's baseColorFactor, and
// binds its baseColorTexture, or the white texture if it has none).
#include "common.hlsl"

// Mirrors Unlit_Params in assets.odin
cbuffer Material_Params : register(b1, space3) {
    float4 base_color;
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
    return base_texture.Sample(base_sampler, input.uv) * base_color;
}
