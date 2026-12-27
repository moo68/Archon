// Engine shader: draws an image at half its size, blurring it a little (see render_bloom
// in post.odin). Each pixel is a weighted average of 13 spots of the larger image. A
// plain average of 4 would flicker when something small and bright moves.
//
// The spots, in texels of the larger image from the center (from Jorge Jimenez's "Next
// Generation Post Processing in Call of Duty: Advanced Warfare"):
//
//   -2  -1   0   1   2
//    C       S       C      C: corner, S: side, I: inner, M: middle
//        I       I
//    S       M       S
//        I       I
//    C       S       C

Texture2D    source_texture : register(t0, space2);
SamplerState source_sampler : register(s0, space2);

float4 fragment_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0 {
    float2 size;
    source_texture.GetDimensions(size.x, size.y);
    float2 texel = 1.0 / size;

    float3 middle = source_texture.Sample(source_sampler, uv).rgb;

    float3 inner = source_texture.Sample(source_sampler, uv + texel * float2(-1, -1)).rgb
                 + source_texture.Sample(source_sampler, uv + texel * float2( 1, -1)).rgb
                 + source_texture.Sample(source_sampler, uv + texel * float2(-1,  1)).rgb
                 + source_texture.Sample(source_sampler, uv + texel * float2( 1,  1)).rgb;

    float3 sides = source_texture.Sample(source_sampler, uv + texel * float2( 0, -2)).rgb
                 + source_texture.Sample(source_sampler, uv + texel * float2(-2,  0)).rgb
                 + source_texture.Sample(source_sampler, uv + texel * float2( 2,  0)).rgb
                 + source_texture.Sample(source_sampler, uv + texel * float2( 0,  2)).rgb;

    float3 corners = source_texture.Sample(source_sampler, uv + texel * float2(-2, -2)).rgb
                   + source_texture.Sample(source_sampler, uv + texel * float2( 2, -2)).rgb
                   + source_texture.Sample(source_sampler, uv + texel * float2(-2,  2)).rgb
                   + source_texture.Sample(source_sampler, uv + texel * float2( 2,  2)).rgb;

    // The weights of all 13 add up to 1, so the image doesn't get brighter or darker
    return float4(middle * 0.125 + inner * 0.125 + sides * 0.0625 + corners * 0.03125, 1.0);
}
