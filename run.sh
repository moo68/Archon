#!/usr/bin/env bash
# Compiles shaders + code into build/, then runs the binary.
# Usage: ./run.sh            build and run
#        ./run.sh --build    build only
set -euo pipefail

cd "$(dirname "$0")"

SRC_DIR=src
SHADER_SRC_DIR=assets/shaders
BUILD_DIR=build
SHADER_OUT_DIR="$BUILD_DIR/shaders"
BIN="$BUILD_DIR/archon"

mkdir -p "$SHADER_OUT_DIR"

# Shaders: HLSL -> SPIR-V. Shared code lives in assets/shaders/include/ and is
# only #included, never compiled on its own. Each .hlsl file directly in
# assets/shaders/ can define any of these entry points:
#   vertex_main   -> build/shaders/<name>.vert.spv
#   fragment_main -> build/shaders/<name>.frag.spv
#   compute_main  -> build/shaders/<name>.comp.spv
compile_stage() { # <file> <entry point> <stage>
    local name out
    name="$(basename "$1" .hlsl)"
    out="$SHADER_OUT_DIR/$name.$3.spv"
    echo "shader  $1 ($2) -> $out"
    glslc -x hlsl -I "$SHADER_SRC_DIR/include" -fshader-stage="$3" -fentry-point="$2" "$1" -o "$out"
}

shopt -s nullglob
for shader in "$SHADER_SRC_DIR"/*.hlsl; do
    found=0
    for pair in vertex_main:vert fragment_main:frag compute_main:comp; do
        entry="${pair%%:*}"
        if grep -qE "\\b$entry\\s*\\(" "$shader"; then
            compile_stage "$shader" "$entry" "${pair##*:}"
            found=1
        fi
    done
    if (( ! found )); then
        echo "error: $shader has no vertex_main/fragment_main/compute_main" >&2
        exit 1
    fi
done

# Code
echo "odin    $SRC_DIR -> $BIN"
odin build "$SRC_DIR" -out:"$BIN" -debug -strict-style

if [[ "${1:-}" == "--build" ]]; then
    exit 0
fi

# Run from build/ so relative paths like "shaders/triangle.vert.spv" resolve.
cd "$BUILD_DIR"
exec ./archon
