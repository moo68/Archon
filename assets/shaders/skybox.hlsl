// Engine shader: the sky, behind everything in the scene. One triangle covers the screen
// (the same one as in fullscreen.hlsl), and each pixel shows the part of the cube map that
// it looks toward. Doesn't include common.hlsl: it has its own uniforms and texture slots.

// Mirrors Skybox_Uniforms in skybox.odin. Change both together.
cbuffer Skybox_Uniforms : register(b0, space1) {
    float4x4 screen_to_world; // undoes the projection and the camera's rotation, but not its position
};

TextureCube  sky_texture : register(t0, space2);
SamplerState sky_sampler : register(s0, space2);

struct VertexOutput {
    float4 position  : SV_Position;
    float3 direction : TEXCOORD0; // from the camera, in world space; not normalized
};

VertexOutput vertex_main(uint vertex : SV_VertexID) {
    float2 corner = float2(vertex == 1 ? 3.0 : -1.0, vertex == 2 ? -3.0 : 1.0);

    // A depth of 1 is the far plane, so the depth test hides the sky behind everything else
    float4 position = float4(corner, 1.0, 1.0);

    VertexOutput output;
    output.position  = position;
    output.direction = mul(screen_to_world, position).xyz;
    return output;
}

float4 fragment_main(VertexOutput input) : SV_Target0 {
    // Cube maps have +Z pointing forward, and our cameras look along -Z. Without the minus,
    // the sky would be mirrored.
    float3 direction = float3(input.direction.xy, -input.direction.z);
    return float4(sky_texture.Sample(sky_sampler, direction).rgb, 1.0);
}
