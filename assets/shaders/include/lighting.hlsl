// Blinn-Phong lighting, shared by every lit shader. Fill in a Surface in
// fragment_main and return shade_surface(surface). Include common.hlsl first.
//
//   color = base_color * (ambient + diffuse from each light)
//         + specular * highlight from each light

struct Surface {
    float3 position;   // world space
    float3 normal;     // world space, normalized
    float3 base_color; // diffuse, and also ambient
    float3 specular;   // highlight color
    float  roughness;  // highlight size: 0 = small and sharp, 1 = broad
};

// One light's diffuse + specular. to_light and to_camera are normalized;
// light_color is what arrives at the surface (intensity and falloff included).
// Knows nothing about where lights are stored; shade_surface does the looping.
float3 shade_light(Surface surface, float3 to_camera, float3 to_light, float3 light_color) {
    float n_dot_l = dot(surface.normal, to_light);
    if (n_dot_l <= 0.0) return 0.0; // facing away: no diffuse, and no highlight either

    // Roughness 1..0 becomes a Blinn-Phong exponent of 2..2048
    float  shininess   = exp2(10.0 * (1.0 - surface.roughness) + 1.0);
    float3 half_vector = normalize(to_light + to_camera);
    float  highlight   = pow(saturate(dot(surface.normal, half_vector)), shininess);

    return light_color * n_dot_l * (surface.base_color + surface.specular * highlight);
}

// All the light leaving the surface toward the camera.
float3 shade_surface(Surface surface) {
    float3 to_camera = normalize(frame_fs.camera_position - surface.position);

    // TEMPORARY (v0.2.0 step 1): one hardcoded light and ambient value.
    // Replaced by Light_Uniforms in step 2.
    float3 ambient_light = float3(0.05, 0.05, 0.05);
    float3 to_light      = normalize(float3(0.5, 1.0, 0.8));
    float3 light_color   = float3(1.0, 1.0, 1.0);

    float3 color = surface.base_color * ambient_light;
    color += shade_light(surface, to_camera, to_light, light_color);
    return color;
}
