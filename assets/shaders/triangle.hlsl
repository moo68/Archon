cbuffer Uniforms : register(b0, space1) {
    float4x4 mvp;
}

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 color    : TEXCOORD1;
};

struct VertexOutput {
    float4 position : SV_Position;
    float3 color    : TEXCOORD0;
};

VertexOutput vertex_main(VertexInput input) {
    VertexOutput output;
    output.position = mul(mvp, float4(input.position, 1.0));
    output.color    = input.color;
    return output;
}

float4 fragment_main(VertexOutput input) : SV_Target0 {
    return float4(input.color, 1.0);
}

