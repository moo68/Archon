cbuffer Uniforms : register(b0, space1) {
    float4x4 mvp;
}

Texture2D my_texture : register(t0, space2);
SamplerState texture_sample : register(s0, space2);

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 color    : TEXCOORD1;
    [[vk::location(2)]] float2 uv       : TEXCOORD2;
};

struct VertexOutput {
    float4 position : SV_Position;
    float3 color    : TEXCOORD0;
    float2 uv       : TEXCOORD1;
};

VertexOutput vertex_main(VertexInput input) {
    VertexOutput output;
    output.position = mul(mvp, float4(input.position, 1.0));
    output.color    = input.color;
    output.uv       = input.uv;
    return output;
}

float4 fragment_main(VertexOutput input) : SV_Target0 {
    return my_texture.Sample(texture_sample, input.uv) * float4(input.color, 0.5);
}

