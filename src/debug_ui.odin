package main

// The debug UI, built on Dear ImGui (third_party/imgui). Everything that
// touches ImGui is in this file.
//
// ImGui owns its own pipeline, shaders and buffers, and keeps its state in a
// global context, so there's no struct here. To remove the debug UI: delete
// this file and third_party/imgui, then the calls the compiler complains about
// (main, poll_input and render_frame).

import "core:log"
import "core:math"
import sdl "vendor:sdl3"
import imgui "../third_party/imgui"
import "../third_party/imgui/imgui_impl_sdl3"
import "../third_party/imgui/imgui_impl_sdlgpu3"

// Call after init_renderer, and shut down before shutdown_renderer.
init_debug_ui :: proc(r: ^Renderer) {
    imgui.CHECKVERSION()
    imgui.CreateContext()

    // Everything is sized for a 1x display, so scale it up on high-DPI ones
    scale := sdl.GetDisplayContentScale(sdl.GetDisplayForWindow(r.window))
    if scale <= 0 do scale = 1 // 0 means SDL doesn't know
    style := imgui.GetStyle()
    imgui.Style_ScaleAllSizes(style, scale)
    style.FontScaleDpi = scale

    // ImGui's theme colors are sRGB, but our swapchain expects linear colors and
    // converts them itself. Without this, the UI looks washed out.
    for &color in style.Colors {
        for i in 0..<3 do color[i] = srgb_to_linear(color[i])
    }

    if !imgui_impl_sdl3.InitForSDLGPU(r.window) do log.panicf("Failed to initialize ImGui's SDL3 backend!")
    info := imgui_impl_sdlgpu3.InitInfo{
        Device            = r.device,
        ColorTargetFormat = r.color_format,
        MSAASamples       = ._1,
    }
    if !imgui_impl_sdlgpu3.Init(&info) do log.panicf("Failed to initialize ImGui's SDL GPU backend!")
}

shutdown_debug_ui :: proc() {
    imgui_impl_sdlgpu3.Shutdown()
    imgui_impl_sdl3.Shutdown()
    imgui.DestroyContext()
}

// Lets the UI see an SDL event. Called by poll_input for every event.
process_debug_ui_event :: proc(event: ^sdl.Event) {
    imgui_impl_sdl3.ProcessEvent(event)
}

// True while the user is typing into a text field, so keys shouldn't do anything else.
debug_ui_wants_keyboard :: proc() -> bool {
    return imgui.GetIO().WantTextInput
}

// Builds this frame's UI. Call once per frame, before render_frame. The panels
// only show while the mouse is free (Tab), since they can't be used otherwise.
update_debug_ui :: proc(input: Input) {
    // A captured mouse still sends events; don't let them hover or click anything
    io := imgui.GetIO()
    if input.mouse_captured {
        io.ConfigFlags += {.NoMouse}
    } else {
        io.ConfigFlags -= {.NoMouse}
    }

    imgui_impl_sdlgpu3.NewFrame()
    imgui_impl_sdl3.NewFrame()
    imgui.NewFrame()

    if !input.mouse_captured {
        // TEMPORARY (UI trial step 1): ImGui's own demo window. Replaced by our panels.
        imgui.ShowDemoWindow()
    }

    imgui.Render() // only builds triangles; render_debug_ui draws them
}

// Draws the UI on top of the finished scene, in its own render pass: ImGui's
// pipeline has no depth buffer. Called by render_frame after the scene's pass.
// Overwrites vertex uniform slot 0, so nothing that needs Frame_Uniforms can follow.
render_debug_ui :: proc(command_buffer: ^sdl.GPUCommandBuffer, target: ^sdl.GPUTexture) {
    draw_data := imgui.GetDrawData()
    if draw_data == nil do return

    imgui_impl_sdlgpu3.PrepareDrawData(draw_data, command_buffer) // uploads; must be outside a render pass

    color_target := sdl.GPUColorTargetInfo{
        texture  = target,
        load_op  = .LOAD, // keep the scene
        store_op = .STORE,
    }
    render_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
    imgui_impl_sdlgpu3.RenderDrawData(draw_data, command_buffer, render_pass)
    sdl.EndGPURenderPass(render_pass)
}

@(private="file")
srgb_to_linear :: proc(c: f32) -> f32 {
    return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
}
