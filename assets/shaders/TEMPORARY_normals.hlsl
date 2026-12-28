// TEMPORARY: shows the normals rebuilt from depth as colors. Delete with render_TEMPORARY_normals.
//   red = right, green = up, blue = toward the camera
#include "scene_depth.hlsl"

float4 fragment_main(float4 position : SV_Position) : SV_Target0 {
    float3 normal = view_normal(int2(position.xy));
    return float4(normal * 0.5 + 0.5, 1.0); // -1 to 1 becomes 0 to 1
}
