// Engine shader: the vertex stage of every full-screen pass (see post.odin). Draw 3
// vertices without any vertex buffer: they make one triangle, big enough to cover the
// whole screen, and the parts outside it are cut off.
//
//   vertex   uv       position
//   0        (0, 0)   (-1,  1)  top left corner of the screen
//   1        (2, 0)   ( 3,  1)
//   2        (0, 2)   (-1, -3)

struct VertexOutput {
    float4 position : SV_Position;
    float2 uv       : TEXCOORD0; // 0 to 1 across the screen, from the top left
};

VertexOutput vertex_main(uint vertex : SV_VertexID) {
    VertexOutput output;
    output.uv       = float2(vertex == 1 ? 2.0 : 0.0, vertex == 2 ? 2.0 : 0.0);
    output.position = float4(output.uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    return output;
}
