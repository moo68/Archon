// Engine shader: depth only, for shadow maps and SSAO. Draws Opaque objects; Cutout ones
// use shadow_map_cutout.hlsl. fragment_main() is empty on purpose: there's no color
// output, and the GPU writes depth by itself.
#include "common.hlsl"

struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
};

struct VertexOutput {
    float4 position : SV_Position;
};

VertexOutput vertex_main(VertexInput input) {
    VertexOutput output;
    output.position = mul(frame_vs.view_projection, mul(model, float4(input.position, 1.0)));
    return output;
}

void fragment_main() {}
