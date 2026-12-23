// TEMPORARY test shader (build step 5): proves a second shader with different
// params and no textures works without changing render_frame. Delete when done.
#include "common.hlsl"

// Mirrors Flat_Color_Params in main.odin
cbuffer Material_Params : register(b1, space3) {
    float4 color;
};

struct VertexInput {
    [[vk::location(0)]] float3 position     : TEXCOORD0;
    [[vk::location(2)]] float2 uv           : TEXCOORD2;  // unused (step 1 keeps the old attribute set)
    [[vk::location(3)]] float4 vertex_color : TEXCOORD3;  // unused (step 1 keeps the old attribute set)
};

float4 vertex_main(VertexInput input) : SV_Position {
    return mul(frame_vs.view_projection, mul(model, float4(input.position, 1.0)));
}

float4 fragment_main() : SV_Target0 {
    // Pulse brightness over time, which also proves Frame data reaches the fragment stage
    float pulse = 0.6 + 0.4 * sin(frame_fs.time * 3.0);
    return float4(color.rgb * pulse, color.a);
}
