// Shared by every shader. Included, never compiled on its own (run.sh only
// compiles the .hlsl files directly in assets/shaders/).
//
// SDL GPU register spaces (fixed; every shader must follow them):
//   space0: vertex textures/samplers     space1: vertex uniform buffers
//   space2: fragment textures/samplers   space3: fragment uniform buffers
//
// Uniform slot convention:
//   b0: Frame    (pushed once per frame by render_frame, both stages)
//   b1: vertex = Object (model matrix), fragment = Material (shader-specific)

// Mirrors FrameUniforms in main.odin. Change both together.
struct FrameData {
    float4x4 view_projection;
    float3   camera_position;
    float    time;
};

// Same data at both stages' addresses. Read frame_vs ONLY in vertex_main
// and frame_fs ONLY in fragment_main.
ConstantBuffer<FrameData> frame_vs : register(b0, space1);
ConstantBuffer<FrameData> frame_fs : register(b0, space3);

cbuffer Object : register(b1, space1) {
    float4x4 model;
};
