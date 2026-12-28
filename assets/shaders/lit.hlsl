// Engine shader: base color times texture, with Blinn-Phong lighting. glTF
// models use it (add_model fills Lit_Params from each material, and binds its
// baseColorTexture, or the white texture if it has none).
#include "common.hlsl"
#include "lighting.hlsl"

// Mirrors Lit_Params in assets.odin
cbuffer Material_Params : register(b1, space3) {
    float4 base_color;
    float3 specular;
    float  roughness;
    float2 uv_scale;
    float2 _padding;
};

Texture2D    base_texture : register(t3, space2);
SamplerState base_sampler : register(s3, space2);

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 normal   : TEXCOORD1;
    [[vk::location(2)]] float2 uv       : TEXCOORD2;
};

struct VertexOutput {
    float4 position       : SV_Position;
    float3 world_position : TEXCOORD0;
    float3 normal         : TEXCOORD1; // world space
    float2 uv             : TEXCOORD2;
};

VertexOutput vertex_main(VertexInput input) {
    float4 world_position = mul(model, float4(input.position, 1.0));

    VertexOutput output;
    output.position       = mul(frame_vs.view_projection, world_position);
    output.world_position = world_position.xyz;
    output.normal         = mul(normal_matrix, float4(input.normal, 0.0)).xyz;
    output.uv             = input.uv;
    return output;
}

float4 fragment_main(VertexOutput input) : SV_Target0 {
    float4 color = base_texture.Sample(base_sampler, input.uv * uv_scale) * base_color;

    Surface surface;
    surface.position   = input.world_position;
    surface.normal     = normalize(input.normal); // interpolation shortens it
    surface.pixel      = int2(input.position.xy);
    surface.base_color = color.rgb;
    surface.specular   = specular;
    surface.roughness  = roughness;
    return float4(shade_surface(surface), color.a);
}
