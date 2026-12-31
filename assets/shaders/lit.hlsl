// Engine shader: base color times texture, with Blinn-Phong lighting and a normal map.
// glTF models use it (add_model fills Lit_Params from each material, and binds its
// baseColorTexture and normalTexture, or the white and flat normal textures if it has
// none). lit_cutout.hlsl is this same file, compiled with CUTOUT defined.
#include "common.hlsl"
#include "lighting.hlsl"

// Mirrors Lit_Params in assets.odin. Change both together. The first three must stay
// first, in this order: shadow_map_cutout.hlsl reads them too.
cbuffer Material_Params : register(b1, space3) {
    float4 base_color;
    float2 uv_scale;
    float  alpha_cutoff; // only used with CUTOUT
    float  roughness;
    float3 specular;
    float  _padding;
};

Texture2D    base_texture : register(t3, space2);
SamplerState base_sampler : register(s3, space2);

Texture2D    normal_map         : register(t4, space2);
SamplerState normal_map_sampler : register(s4, space2);

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 normal   : TEXCOORD1;
    [[vk::location(2)]] float2 uv       : TEXCOORD2;
    [[vk::location(4)]] float4 tangent  : TEXCOORD4;
};

struct VertexOutput {
    float4 position       : SV_Position;
    float3 world_position : TEXCOORD0;
    float3 normal         : TEXCOORD1; // world space
    float2 uv             : TEXCOORD2;
    float4 tangent        : TEXCOORD3; // world space; w as in Mesh_Data
};

VertexOutput vertex_main(VertexInput input) {
    float4 world_position = mul(model, float4(input.position, 1.0));

    VertexOutput output;
    output.position       = mul(frame_vs.view_projection, world_position);
    output.world_position = world_position.xyz;
    output.normal         = mul(normal_matrix, float4(input.normal, 0.0)).xyz;
    output.uv             = input.uv;
    output.tangent        = float4(mul(model, float4(input.tangent.xyz, 0.0)).xyz, input.tangent.w);
    return output;
}

float4 fragment_main(VertexOutput input, bool is_front_face : SV_IsFrontFace) : SV_Target0 {
    float2 uv    = input.uv * uv_scale;
    float4 color = base_texture.Sample(base_sampler, uv) * base_color;

    float3 geometric_normal = normalize(input.normal); // interpolation shortens it
    float3 normal = mapped_normal(geometric_normal, input.tangent, normal_map.Sample(normal_map_sampler, uv).xyz);

#ifdef CUTOUT
    // An alpha of 0 skips the pixel: no color, and no depth either. Must use the same cutoff
    // as shadow_map_cutout.hlsl.
    color.a = cutout_coverage(color.a, alpha_cutoff);

    // Normals point out of the front. Seen from behind, the surface faces the other way.
    if (!is_front_face) {
        geometric_normal = -geometric_normal;
        normal           = -normal;
    }
#endif

    Surface surface;
    surface.position         = input.world_position;
    surface.normal           = normal;
    surface.geometric_normal = geometric_normal;
    surface.pixel            = int2(input.position.xy);
    surface.base_color       = color.rgb;
    surface.specular         = specular;
    surface.roughness        = roughness;
    return float4(shade_surface(surface), color.a);
}
