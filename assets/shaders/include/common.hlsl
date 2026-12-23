// Shared by every shader. Included, never compiled on its own (run.sh only
// compiles the .hlsl files directly in assets/shaders/).
//
// SDL GPU register spaces (fixed; every shader must follow them):
//   space0: vertex textures/samplers     space1: vertex uniform buffers
//   space2: fragment textures/samplers   space3: fragment uniform buffers
//
// Uniform slot convention:
//   b0: Frame_Uniforms   (pushed once per frame by render_frame, both stages)
//   b1: vertex = Object_Uniforms (model matrix),
//       fragment = Material_Params (shader-specific; each shader declares its own)
//
// Naming: "uniforms" are supplied by the renderer, "params" by a material.

// Mirrors Frame_Uniforms in main.odin. Change both together.
struct Frame_Uniforms {
    float4x4 view_projection;
    float3   camera_position;
    float    time;
};

// Same data at both stages' addresses. Read frame_vs ONLY in vertex_main
// and frame_fs ONLY in fragment_main.
ConstantBuffer<Frame_Uniforms> frame_vs : register(b0, space1);
ConstantBuffer<Frame_Uniforms> frame_fs : register(b0, space3);

cbuffer Object_Uniforms : register(b1, space1) {
    float4x4 model;
};
