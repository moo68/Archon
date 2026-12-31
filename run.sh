#!/usr/bin/env bash
# Compiles shaders + code into build/, then runs the binary.
# Usage: ./run.sh              build and run
#        ./run.sh --build      build only
#        ./run.sh --release    optimized, without Vulkan's validation checks: for
#                              measuring speed. Can be combined with --build
set -euo pipefail

build_only=0
odin_flags=(-debug) # also turns on validation: see ODIN_DEBUG in main.odin
for arg in "$@"; do
    case "$arg" in
        --build)   build_only=1 ;;
        --release) odin_flags=(-o:speed) ;;
        *) echo "error: unknown option $arg (expected --build or --release)" >&2; exit 1 ;;
    esac
done

cd "$(dirname "$0")"

SRC_DIR=src
SHADER_SRC_DIR=assets/shaders
BUILD_DIR=build
SHADER_OUT_DIR="$BUILD_DIR/shaders"
BIN="$BUILD_DIR/archon"

mkdir -p "$SHADER_OUT_DIR"

# Shaders: HLSL -> SPIR-V. Shared code lives in assets/shaders/include/ and is
# only #included, never compiled on its own. Each .hlsl file directly in
# assets/shaders/ can define any of these entry points, itself or through an #include:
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
    source="$(glslc -E -x hlsl -I "$SHADER_SRC_DIR/include" -fshader-stage=vertex "$shader")" # includes filled in; the stage doesn't matter
    for pair in vertex_main:vert fragment_main:frag compute_main:comp; do
        entry="${pair%%:*}"
        if grep -qE "\\b$entry\\s*\\(" <<< "$source"; then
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
echo "odin    $SRC_DIR -> $BIN (${odin_flags[*]})"
odin build "$SRC_DIR" -out:"$BIN" "${odin_flags[@]}" -strict-style

if (( build_only )); then
    exit 0
fi

# macOS has no Vulkan of its own: MoltenVK runs it on top of Metal. SDL doesn't look in
# Homebrew's folder by itself.
if [[ "$(uname -s)" == Darwin ]]; then
    export SDL_VULKAN_LIBRARY="$(brew --prefix)/lib/libMoltenVK.dylib"
fi

# Run from build/ so relative paths like "shaders/lit.vert.spv" resolve.
cd "$BUILD_DIR"
exec ./archon
