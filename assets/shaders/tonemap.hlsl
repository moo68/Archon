// Engine shader: the last step of a frame. Turns the HDR image into the colors that go
// to the screen. Post-processing shaders don't include common.hlsl, and have their own
// texture slots.

Texture2D    hdr_texture : register(t0, space2);
SamplerState hdr_sampler : register(s0, space2);

float4 fragment_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0 {
    float3 color = hdr_texture.Sample(hdr_sampler, uv).rgb;
    return float4(color, 1.0); // the screen's format cuts off everything above 1
}
