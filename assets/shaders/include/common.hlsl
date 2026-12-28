// Shared by every shader that draws objects (full-screen passes don't use it, and have
// their own texture slots: see post.odin). Included, never compiled on its own (run.sh only
// compiles the .hlsl files directly in assets/shaders/).
//
// SDL GPU register spaces (fixed; every shader must follow them):
//   space0: vertex textures/samplers     space1: vertex uniform buffers
//   space2: fragment textures/samplers, storage buffers   space3: fragment uniform buffers
//
// Uniform slot convention:
//   b0: Frame_Uniforms   (pushed once per frame by render_frame, both stages)
//   b1: vertex = Object_Uniforms (model and normal matrices),
//       fragment = Material_Params (shader-specific; each shader declares its own)
//   b2: fragment = Global_Light_Uniforms, i.e. ambient and the sun (pushed once per frame; declared in lighting.hlsl)
//
// Fragment texture slot convention (space2; a texture and its sampler share a number).
// The same in every shader, whether or not it reads them all:
//   t0/s0:            the sun's shadow map (bound once per frame by render_frame)
//   t1/s1:            the shadow views' maps, one layer per view (also once per frame)
//   t2/s2:            SSAO: how much ambient light reaches each pixel (also once per frame)
//   t3/s3 to t6/s6:   the material's textures (unused ones are the white texture)
//   t7:               lights, a storage buffer (once per frame; declared in lighting.hlsl)
//   t8:               shadow view matrices, a storage buffer (same)
// SDL numbers storage buffers after all of a shader's textures, so every shader is
// created with all 7 textures. Otherwise t7 and t8 would move from shader to shader.
//
// Naming: "uniforms" are supplied by the renderer, "params" by a material.
//
// Vertex input locations (fixed; mirrors Vertex_Attribute in assets.odin).
// Declare only the ones the shader reads, and list the same set in add_shader:
//   [[vk::location(0)]] float3 position : TEXCOORD0;
//   [[vk::location(1)]] float3 normal   : TEXCOORD1;
//   [[vk::location(2)]] float2 uv       : TEXCOORD2;
//   [[vk::location(3)]] float4 color    : TEXCOORD3;

// Mirrors Frame_Uniforms in renderer.odin. Change both together.
struct Frame_Uniforms {
    float4x4 view_projection;
    float3   camera_position;
    float    time;
};

// Same data at both stages' addresses. Read frame_vs ONLY in vertex_main
// and frame_fs ONLY in fragment_main.
ConstantBuffer<Frame_Uniforms> frame_vs : register(b0, space1);
ConstantBuffer<Frame_Uniforms> frame_fs : register(b0, space3);

// Mirrors Object_Uniforms in renderer.odin. Change both together.
cbuffer Object_Uniforms : register(b1, space1) {
    float4x4 model;
    float4x4 normal_matrix; // for normals; only the upper 3x3 is meaningful
};
