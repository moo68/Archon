// Engine shader: draws an image at twice its size, blurring it so the larger pixels don't
// show (see render_bloom in post.odin). The pipeline adds the result to what's already in
// the target. Each pixel is a weighted average of 3x3 spots, one texel of the smaller
// image apart:
//
//   1 2 1
//   2 4 2   (divided by 16)
//   1 2 1

Texture2D    source_texture : register(t0, space2);
SamplerState source_sampler : register(s0, space2);

float4 fragment_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0 {
    float2 size;
    source_texture.GetDimensions(size.x, size.y);
    float2 texel = 1.0 / size;

    float3 color = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float weight = (2 - abs(x)) * (2 - abs(y)) / 16.0;
            color += source_texture.Sample(source_sampler, uv + texel * float2(x, y)).rgb * weight;
        }
    }
    return float4(color, 1.0);
}
