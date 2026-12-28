// TEMPORARY: shows ssao_texture in gray. Delete with render_TEMPORARY_ssao_view.
//   white = gets all the ambient light, black = gets none
Texture2D<float> ssao_texture : register(t0, space2);

float4 fragment_main(float4 position : SV_Position) : SV_Target0 {
    float visibility = ssao_texture.Load(int3(position.xy, 0));
    return float4(visibility, visibility, visibility, 1.0);
}
