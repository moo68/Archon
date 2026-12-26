#!/usr/bin/env bash
# Rebuilds imgui_linux_x64.a (Dear ImGui plus its SDL3 and SDL GPU backends).
# Only needed when updating ImGui; ./run.sh just links the result.
# Needs git, clang, ar and the SDL3 headers. The compiler flags match
# odin-imgui's build.py.
set -euo pipefail

IMGUI_VERSION=v1.93.0-docking

cd "$(dirname "$0")"
here="$PWD"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$IMGUI_VERSION" \
    https://github.com/ocornut/imgui.git "$work/imgui"

cp dcimgui/* "$work/imgui/"
cp "$work"/imgui/backends/imgui_impl_{sdl3,sdlgpu3}* "$work/imgui/"

cd "$work/imgui"
clang -DIMGUI_DISABLE_OBSOLETE_FUNCTIONS '-DIMGUI_IMPL_API=extern "C"' \
    -fPIC -fno-exceptions -fno-rtti -fno-threadsafe-statics -std=c++11 -O3 \
    $(pkg-config --cflags sdl3) -c ./*.cpp

rm -f "$here/imgui_linux_x64.a"
ar rcs "$here/imgui_linux_x64.a" ./*.o
echo "built $here/imgui_linux_x64.a"
