# Dear ImGui for Odin (trimmed copy)

Third-party code, used only by `src/debug_ui.odin`.

- Bindings: https://gitlab.com/L-4/odin-imgui at `4c951ed` (2026-12-24), MIT
  (see LICENSE). Only the core, the SDL3 backend and the SDL GPU backend are kept.
- Dear ImGui: https://github.com/ocornut/imgui, tag `v1.93.0-docking`, MIT.
- `imgui_linux_x64.a` and `imgui_darwin_arm64.a` are built by `build.sh`, which
  builds the one for the machine it runs on. Building Archon doesn't run it;
  rerun it by hand on each platform only when updating ImGui. The bindings,
  `dcimgui/` and the tag in `build.sh` must all be for the same ImGui version.

Local change: `imgui.odin` and `imgui_internal.odin` no longer link `system:c++`
(line 6). The library doesn't use the C++ standard library, and linking it would
require libc++ to be installed.
