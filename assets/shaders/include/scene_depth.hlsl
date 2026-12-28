// Rebuilds positions and normals from the scene's depth texture, for full-screen passes.
// Don't include common.hlsl next to it: both use slot b0.
//
// Everything here is in view space: relative to the camera, with +X to the right, +Y up,
// and the camera looking along -Z.

Texture2D<float> scene_depth : register(t0, space2);

// Mirrors Scene_Depth_Uniforms in ssao.odin. Change both together.
cbuffer Scene_Depth_Uniforms : register(b0, space3) {
    float4x4 inverse_projection; // undoes the camera's projection
};

// The position of the surface seen at a pixel.
float3 view_position(int2 pixel) {
    int2 size;
    scene_depth.GetDimensions(size.x, size.y);

    // Off the screen there's nothing to read, so pretend it's as far away as possible
    float depth = 1.0;
    if (all(pixel >= 0) && all(pixel < size)) depth = scene_depth.Load(int3(pixel, 0)); // 0 = mipmap level

    // Where the center of the pixel is: 0 to 1 from the top left, then -1 to 1 from the bottom left
    float2 uv        = (pixel + 0.5) / size;
    float2 projected = uv * float2(2.0, -2.0) + float2(-1.0, 1.0);

    float4 position = mul(inverse_projection, float4(projected, depth, 1.0));
    return position.xyz / position.w;
}

// The normal of the surface seen at a pixel. It's the triangle's real, flat normal, not
// one interpolated between its vertices.
//
// Two directions along the surface give its normal. They come from the pixels next to this
// one, but at an object's edge, one of those is on something else. So of left and right,
// use the one closer to this pixel in depth, and the same for up and down.
float3 view_normal(int2 pixel) {
    float3 center = view_position(pixel);

    // left and right both point right, and up and down both point up
    float3 left  = center - view_position(pixel + int2(-1, 0));
    float3 right = view_position(pixel + int2(1, 0)) - center;
    float3 up    = view_position(pixel + int2(0, -1)) - center; // pixels count from the top
    float3 down  = center - view_position(pixel + int2(0, 1));

    float3 horizontal = abs(left.z) < abs(right.z) ? left : right;
    float3 vertical   = abs(up.z)   < abs(down.z)  ? up   : down;
    return normalize(cross(horizontal, vertical)); // this order points it toward the camera
}
