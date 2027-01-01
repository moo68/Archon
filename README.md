# Archon
> **ar·chon** &nbsp;/ˈɑr.kɑn/&nbsp; *noun*
>
> 1. *(historical)* One of the chief magistrates of ancient Athens.
> 2. *(Gnosticism)* Any of the powers that govern the material world.
> 3. A ruler or presiding authority.
> 4. *(software)* A renderer written in the Odin programming language.
>
> <sub>**ORIGIN** from Greek *árkhōn* (ἄρχων), "ruler", from *árkhein*, "to rule, to begin"</sub>

Archon is a forward renderer written in Odin with SDL_GPU. It uses a sparse-set entity component system.

## Image Gallery
<p align="center">
  <img src="assets/archon_v0_2_0.png" alt="Archon v0.2.0" width="900">
  <br>
  <em><strong>Version 0.2.0</strong> Simple Blinn-Phong lighting with arbitrary shaders, models, and components</em>
</p>
<p align="center">
  <img src="assets/archon_v0_4_2.png" alt="Archon v0.4.2" width="900">
  <br>
  <em><strong>Version 0.4.2</strong> Now with a proper debug menu and working rasterized shadows</em>
</p>
<p align="center">
  <img src="assets/archon_v0_7_1.png" alt="Archon v0.7.1" width="900">
  <br>
  <em><strong>Version 0.7.1</strong> The 'Sponza' scene with tonemapping/HDR, SSAO, normal mapping, cutout textures, and cascaded shadows</em>
</p>

## Building
`./run.sh` compiles the shaders and the code into `build/`, then runs Archon
(`--build` to only build, `--release` for an optimized build). It needs
[Odin](https://odin-lang.org), SDL3 and `glslc` (from shaderc or the Vulkan SDK).

Archon uses SDL_GPU's Vulkan backend on both systems.

**Linux:** install the above, then `./run.sh`.

**macOS** (Apple Silicon) has no Vulkan of its own, so it also needs
[MoltenVK](https://github.com/KhronosGroup/MoltenVK), which runs Vulkan on top of Metal:

```sh
brew install odin sdl3 shaderc molten-vk
./run.sh
```

**Sponza** isn't in the repo because of its license. To use the Sponza scene in
`src/main.odin`, put the contents of
[Khronos's Sponza glTF folder](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/Sponza/glTF)
in `assets/models/sponza/`. It also needs a sky: put the contents of
[LearnOpenGL's skybox.zip](https://learnopengl.com/img/textures/skybox.zip), converted from `.jpg` to
`.png`, in `assets/textures/skybox/`.
