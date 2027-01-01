package main

// Simple shapes made in code, for building and testing scenes without a model file.
// Each fits in a 1 x 1 x 1 box around the origin, and has every vertex attribute, so
// any shader can draw it. Their tangents are all zeros: normal maps don't show on them.

import "core:math"

// A unit cube with per-face normals, colors and UVs. Each face has its own 4
// vertices, so these don't blend across edges.
add_cube_mesh :: proc(r: ^Renderer) -> Mesh_Handle {
    positions := [24][3]f32{
        {-0.5, -0.5,  0.5}, { 0.5, -0.5,  0.5}, { 0.5,  0.5,  0.5}, {-0.5,  0.5,  0.5}, // +Z (front)
        { 0.5, -0.5, -0.5}, {-0.5, -0.5, -0.5}, {-0.5,  0.5, -0.5}, { 0.5,  0.5, -0.5}, // -Z (back)
        { 0.5, -0.5,  0.5}, { 0.5, -0.5, -0.5}, { 0.5,  0.5, -0.5}, { 0.5,  0.5,  0.5}, // +X (right)
        {-0.5, -0.5, -0.5}, {-0.5, -0.5,  0.5}, {-0.5,  0.5,  0.5}, {-0.5,  0.5, -0.5}, // -X (left)
        {-0.5,  0.5,  0.5}, { 0.5,  0.5,  0.5}, { 0.5,  0.5, -0.5}, {-0.5,  0.5, -0.5}, // +Y (top)
        {-0.5, -0.5, -0.5}, { 0.5, -0.5, -0.5}, { 0.5, -0.5,  0.5}, {-0.5, -0.5,  0.5}, // -Y (bottom)
    }
    // One color per face, in the same face order as positions
    face_colors := [6][4]f32{
        {1, 0, 0, 1}, // +Z red
        {0, 1, 0, 1}, // -Z green
        {0, 0, 1, 1}, // +X blue
        {1, 1, 0, 1}, // -X yellow
        {1, 0, 1, 1}, // +Y magenta
        {0, 1, 1, 1}, // -Y cyan
    }
    // One outward normal per face, in the same face order as positions
    face_normals := [6][3]f32{{0, 0, 1}, {0, 0, -1}, {1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}}
    // Each face's 4 vertices go bottom-left, bottom-right, top-right, top-left (seen from outside).
    // UV (0,0) is the TOP-left of the image, so the bottom of the face gets v = 1.
    face_uvs := [4][2]f32{{0, 1}, {1, 1}, {1, 0}, {0, 0}}

    normals:  [24][3]f32
    colors:   [24][4]f32
    uvs:      [24][2]f32
    tangents: [24][4]f32 // all zeros: no normal maps on this cube
    for i in 0..<24 {
        normals[i] = face_normals[i / 4]
        colors[i]  = face_colors[i / 4]
        uvs[i]     = face_uvs[i % 4]
    }

    // Every face uses the same pattern as a quad: (0,1,2), (2,3,0), shifted by 4 per face
    indices: [36]u32
    for face in 0..<6 {
        base := u32(face * 4)
        i    := face * 6
        indices[i + 0] = base + 0
        indices[i + 1] = base + 1
        indices[i + 2] = base + 2
        indices[i + 3] = base + 2
        indices[i + 4] = base + 3
        indices[i + 5] = base + 0
    }

    return add_mesh(r, {
        positions = positions[:],
        normals   = normals[:],
        colors    = colors[:],
        uvs       = uvs[:],
        tangents  = tangents[:],
        indices   = indices[:],
    })
}

// A sphere with a diameter of 1, and smooth normals. It's a grid of vertices wrapped around
// like the lines on a globe, so textures are stretched at the equator and pinched at the poles.
add_sphere_mesh :: proc(r: ^Renderer) -> Mesh_Handle {
    NUM_ROWS    :: 24 // from the top to the bottom
    NUM_COLUMNS :: 48 // around
    // One more line of vertices than rows and columns. The first and last column are in
    // the same place, but need different UVs (0 and 1).
    NUM_VERTICES :: (NUM_ROWS + 1) * (NUM_COLUMNS + 1)

    positions: [NUM_VERTICES][3]f32
    normals:   [NUM_VERTICES][3]f32
    colors:    [NUM_VERTICES][4]f32
    uvs:       [NUM_VERTICES][2]f32
    tangents:  [NUM_VERTICES][4]f32
    for row in 0..=NUM_ROWS {
        for column in 0..=NUM_COLUMNS {
            uv := [2]f32{f32(column) / NUM_COLUMNS, f32(row) / NUM_ROWS}
            down   := uv.y * math.PI     // angle from the top: half a turn in total
            around := uv.x * 2 * math.PI // starts at the back (-Z), so the image's center is at the front
            normal := [3]f32{-math.sin(down) * math.sin(around), math.cos(down), -math.sin(down) * math.cos(around)}

            i := row * (NUM_COLUMNS + 1) + column
            positions[i] = normal * 0.5 // the normal points straight out from the center
            normals[i]   = normal
            colors[i]    = 1
            uvs[i]       = uv
        }
    }

    // Two triangles for each square of the grid, in the same pattern as the cube's faces.
    // At the poles, one of the two has no area, which is harmless.
    indices: [NUM_ROWS * NUM_COLUMNS * 6]u32
    i := 0
    for row in 0..<NUM_ROWS {
        for column in 0..<NUM_COLUMNS {
            top_left     := u32(row * (NUM_COLUMNS + 1) + column)
            top_right    := top_left + 1
            bottom_left  := top_left + NUM_COLUMNS + 1
            bottom_right := bottom_left + 1
            for index in ([6]u32{bottom_left, bottom_right, top_right, top_right, top_left, bottom_left}) {
                indices[i] = index
                i += 1
            }
        }
    }

    return add_mesh(r, {
        positions = positions[:],
        normals   = normals[:],
        colors    = colors[:],
        uvs       = uvs[:],
        tangents  = tangents[:],
        indices   = indices[:],
    })
}
