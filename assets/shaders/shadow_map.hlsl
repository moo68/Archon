// Engine shader: depth only, for the shadow map. Note that fragment_main() is
// empty on purpose; our shadow map doesn't require any kind of color output,
// since we're just comparing depths.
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
