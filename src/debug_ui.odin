package main

// The debug UI, built on Dear ImGui (third_party/imgui). Everything that
// touches ImGui is in this file.
//
// ImGui owns its own pipeline, shaders and buffers, and keeps its state in a
// global context, so there's no struct here; our own UI state is the few private
// variables below. To remove the debug UI: delete
// this file and third_party/imgui, then the calls the compiler complains about
// (main, poll_input and render_frame).

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:reflect"
import "core:strings"
import sdl "vendor:sdl3"
import imgui "../third_party/imgui"
import "../third_party/imgui/imgui_impl_sdl3"
import "../third_party/imgui/imgui_impl_sdlgpu3"

@(private="file")
selected_entity: Maybe(Entity)

@(private="file")
selected_material: Material_Handle

@(private="file")
scroll_to_selected: bool // set when an entity is created or copied, since its row may be out of view

// The selected entity's rotation in degrees, as shown in the UI. Many angles
// describe the same rotation, so converting from the quaternion every frame
// would make the numbers jump while dragging. Instead the angles are kept, along
// with the quaternion they match, and converted again only if that changes.
@(private="file")
shown_rotation: struct {
    degrees:  [3]f32,
    rotation: quaternion128,
}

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
    // Transparency also blends in linear space, which changes how strong it looks
    style.DisabledAlpha = srgb_to_linear(style.DisabledAlpha) // else barely grayed out
    style.Colors[imgui.Col.PopupBg].w = 1                     // else dropdowns show what's behind them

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

// Builds this frame's UI, which edits the renderer and entities directly. Call
// once per frame, before anything that should see the edits (gather_lights,
// render_frame). The panels only show while the mouse is free (Tab), since they
// can't be used otherwise.
//
// Takes the whole Registry, the one exception to "systems only get the component
// sets they need": an inspector really does work with all of them.
update_debug_ui :: proc(r: ^Renderer, registry: ^Registry, cam: Camera, input: Input) {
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
        // Sizes are relative to the font, so they scale with the display.
        // Only used the first time: ImGui remembers the window's place in imgui.ini.
        font_size := imgui.GetFontSize()
        imgui.SetNextWindowPos({font_size, font_size}, .FirstUseEver)
        imgui.SetNextWindowSize({font_size * 28, font_size * 50}, .FirstUseEver)

        if imgui.Begin("Debug") { // false while collapsed
            if imgui.CollapsingHeader("Scene", {.DefaultOpen}) do scene_section(r, registry)
            if imgui.CollapsingHeader("Entities", {.DefaultOpen}) do entities_section(r, registry, cam)
            if imgui.CollapsingHeader("Materials") do materials_section(r, registry)
        }
        imgui.End() // needed even if Begin returned false
    }

    imgui.Render() // only builds triangles; render_debug_ui draws them
}

// Draws the UI on top of the finished scene, in its own render pass: ImGui's
// pipeline has no depth buffer. Called by render_frame last, after
// tonemapping, so exposure, bloom and the curve don't affect it.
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

// Colors are linear, like everywhere in the engine, so the numbers are lower
// than an image editor's for the same color. The preview square is accurate.
@(private="file")
COLOR_FLAGS :: imgui.ColorEditFlags{.Float}

@(private="file", rodata)
TONEMAP_CURVE_LABEL := [Tonemap_Curve]cstring{
    .None            = "None (cut off)",
    .Reinhard        = "Reinhard",
    .Khronos_Neutral = "Khronos Neutral",
}

@(private="file")
scene_section :: proc(r: ^Renderer, registry: ^Registry) {
    fps := imgui.GetIO().Framerate // averaged over the last 60 frames
    imgui.AlignTextToFramePadding() // line the text up with the checkbox
    ui_text("%.2f ms per frame (%.0f fps)", 1000 / fps, fps)
    imgui.SameLine(imgui.GetFontSize() * 18) // a fixed place, or it would move as the numbers change
    vsync := r.vsync
    if imgui.Checkbox("V-sync", &vsync) do set_vsync(r, vsync)

    num_lights := len(registry.point_lights.components) + len(registry.spot_lights.components)
    ui_text("%d of %d lights", num_lights, MAX_LIGHTS)
    ui_text("%d of %d shadow views", shadow_views_in_use(registry), MAX_SHADOW_VIEWS)

    imgui.Checkbox("Wireframe (F1)", &r.show_wireframe)
    imgui.ColorEdit3("Ambient light", &r.ambient_light, COLOR_FLAGS)
    imgui.DragFloat("Bloom strength", &r.bloom_strength, 0.002, 0, 1, flags = imgui.SliderFlags_AlwaysClamp)
    imgui.DragFloat("Exposure", &r.exposure, 0.01, 0, 20, flags = imgui.SliderFlags_AlwaysClamp)
    if imgui.BeginCombo("Tonemapping", TONEMAP_CURVE_LABEL[r.tonemap_curve]) {
        for label, curve in TONEMAP_CURVE_LABEL {
            if imgui.Selectable(label, r.tonemap_curve == curve) do r.tonemap_curve = curve
        }
        imgui.EndCombo()
    }

    imgui.Checkbox("Ambient occlusion (SSAO)", &r.ssao_enabled)
    imgui.BeginDisabled(!r.ssao_enabled)
    imgui.DragFloat("SSAO radius", &r.ssao_radius, 0.005, 0.01, 5, flags = imgui.SliderFlags_AlwaysClamp)
    imgui.DragFloat("SSAO strength", &r.ssao_strength, 0.01, 0, 5, flags = imgui.SliderFlags_AlwaysClamp)
    imgui.EndDisabled()

    imgui.SeparatorText("Sun")
    // A sun that was never set up has no direction, and gather_lights
    // panics if one gets an intensity. Start it at noon.
    if r.sun.direction == {} do r.sun.direction = {0, -1, 0}

    // Edit a copy, so a direction of zero (or too close to it) never gets stored
    direction := r.sun.direction
    if imgui.DragFloat3("Direction", &direction, 0.01, -1, 1, flags = imgui.SliderFlags_AlwaysClamp) &&
        linalg.length(direction) > 0.01 {
        r.sun.direction = direction
    }
    imgui.ColorEdit3("Color", &r.sun.color, COLOR_FLAGS)
    imgui.DragFloat("Intensity", &r.sun.intensity, 0.01, 0, 100, flags = imgui.SliderFlags_AlwaysClamp)
    imgui.Checkbox("Casts shadows", &r.sun.casts_shadows)

    // What the sun sees. Depth is in the red channel: darker is closer to the sun,
    // and full red is empty.
    if imgui.TreeNode("Shadow map") {
        if r.sun.intensity > 0 && r.sun.casts_shadows {
            size := imgui.GetContentRegionAvail().x
            imgui.Image({_TexID = imgui.TextureID(uintptr(r.shadow_maps.sun_texture))}, {size, size})
        } else if r.sun.intensity > 0 {
            ui_text("Not drawn: the sun doesn't cast shadows")
        } else {
            ui_text("Not drawn: the sun's intensity is 0")
        }
        imgui.TreePop()
    }
}

// New entities appear this far in front of the camera.
@(private="file")
SPAWN_DISTANCE :: 3.0

// Buttons, a list of every entity, then the selected one: an editor for each component it
// has, and a button for each one it doesn't.
//
// Pointers from get_component go bad when that set changes, so each component is
// looked up, edited and possibly removed before moving on to the next.
@(private="file")
entities_section :: proc(r: ^Renderer, registry: ^Registry, cam: Camera) {
    if imgui.Button("Create entity") {
        entity := add_entity(registry)
        add_component(&registry.transforms, entity, make_transform(position = cam.position + cam.forward * SPAWN_DISTANCE))
        selected_entity    = entity
        scroll_to_selected = true
    }

    source, has_source := selected_entity.?
    no_source: cstring = nil if has_source && is_alive(registry, source) else "Select an entity first"

    imgui.SameLine()
    if button_unless("Create child", no_source) { // at its parent's origin
        entity := add_entity(registry)
        add_component(&registry.transforms, entity, make_transform(parent = source))
        selected_entity    = entity
        scroll_to_selected = true
    }

    if button_unless("Copy entity", no_source if no_source != nil else cannot_copy_reason(registry, source)) {
        selected_entity    = copy_entity(registry, source, parent = entity_parent(&registry.transforms, source))
        scroll_to_selected = true
    }
    imgui.SameLine()
    if button_unless("Delete entity", no_source) {
        delete_entity(registry, source)
        selected_entity = nil
    }

    dropped: Dropped_Entity
    if imgui.BeginChild("Entity list", {0, imgui.GetTextLineHeightWithSpacing() * 10}, {.Borders, .ResizeY}) {
        dropped = entity_tree(registry, parent = {})
    }
    imgui.EndChild() // needed even if BeginChild returned false
    scroll_to_selected = false

    if dropped != {} {
        set_parent(&registry.transforms, dropped.entity, dropped.parent)
        selected_entity    = dropped.entity
        scroll_to_selected = true // next frame, since the list is already drawn
    }

    entity, selected := selected_entity.?
    if !selected || !is_alive(registry, entity) {
        ui_text("Select an entity to edit it")
        return
    }

    // Widgets are identified by their label plus the pushed ids, so every entity
    // and component needs its own id (several have a "Color")
    imgui.PushIDInt(i32(entity.index))
    defer imgui.PopID()

    if transform := get_component(&registry.transforms, entity); transform != nil {
        imgui.SeparatorText("Transform")
        imgui.PushID("Transform")
        edit_transform(transform)

        // render_frame and gather_lights panic if one of these has no Transform
        needed := has_component(&registry.renderables, entity) ||
            has_component(&registry.point_lights, entity) || has_component(&registry.spot_lights, entity)
        reason: cstring
        if has_children(&registry.transforms, entity) do reason = "Its children need it"
        if needed                                     do reason = "The other components need it"
        if button_unless("Remove", reason) {
            remove_component(&registry.transforms, entity)
        }

        imgui.SameLine()
        if button_unless("Unparent", "It has no parent" if entity_parent(&registry.transforms, entity) == {} else nil) {
            set_parent(&registry.transforms, entity, {})
            scroll_to_selected = true
        }
        imgui.PopID()
    }
    if renderable := get_component(&registry.renderables, entity); renderable != nil {
        imgui.SeparatorText("Renderable")
        imgui.PushID("Renderable")
        edit_renderable(r, renderable)
        if imgui.Button("Remove") do remove_component(&registry.renderables, entity)
        imgui.PopID()
    }
    if light := get_component(&registry.point_lights, entity); light != nil {
        imgui.SeparatorText("Point_Light")
        imgui.PushID("Point_Light")
        edit_light_basics(&light.color, &light.intensity, &light.range)
        no_views: cstring = "Not enough shadow views left (it needs 6)" if shadow_views_in_use(registry) + NUM_POINT_LIGHT_VIEWS > MAX_SHADOW_VIEWS else nil
        edit_casts_shadows(&light.casts_shadows, no_views)
        if imgui.Button("Remove") do remove_component(&registry.point_lights, entity)
        imgui.PopID()
    }
    if light := get_component(&registry.spot_lights, entity); light != nil {
        imgui.SeparatorText("Spot_Light")
        imgui.PushID("Spot_Light")
        edit_light_basics(&light.color, &light.intensity, &light.range)
        edit_spot_angles(light)
        reason: cstring
        if light.outer_angle > MAX_SHADOW_OUTER_ANGLE         do reason = "The outer angle is too wide (at most 75 degrees)"
        if shadow_views_in_use(registry) >= MAX_SHADOW_VIEWS do reason = "No shadow views left"
        edit_casts_shadows(&light.casts_shadows, reason)
        if imgui.Button("Remove") do remove_component(&registry.spot_lights, entity)
        imgui.PopID()
    }

    // Transform can only be removed last, and an entity with nothing left wouldn't
    // show up in the list, so delete it
    if !has_component(&registry.transforms, entity) {
        delete_entity(registry, entity)
        return
    }
    add_component_buttons(r, registry, entity)
}

// An entity whose row was dropped onto another row, its new parent. The zero value means none was.
@(private="file")
Dropped_Entity :: struct {
    entity, parent: Entity,
}

// One row for each child of parent, with its own children nested inside (hidden until
// its arrow or a double click opens it). The zero value lists the entities without a parent.
//
// Returns the entity that was dropped onto another this frame. The caller changes its parent
// once the whole list is drawn, or it could be drawn twice or not at all.
@(private="file")
entity_tree :: proc(registry: ^Registry, parent: Entity) -> (dropped: Dropped_Entity) {
    for generation, i in registry.generations {
        entity := Entity{u32(i), generation}

        if entity_parent(&registry.transforms, entity) != parent do continue

        buffer: [128]byte
        label := entity_label(registry, entity, buffer[:])
        if label == nil do continue // a deleted index, or an entity without components

        nested := has_children(&registry.transforms, entity)
        flags  := imgui.TreeNodeFlags{.OpenOnArrow, .OpenOnDoubleClick, .SpanAvailWidth, .DrawLinesToNodes}
        if !nested                   do flags += {.Leaf} // no arrow
        if selected_entity == entity do flags += {.Selected}

        // Open the row if the entity to scroll to is right below it
        if selected, ok := selected_entity.?; ok && scroll_to_selected {
            if entity_parent(&registry.transforms, selected) == entity do imgui.SetNextItemOpen(true)
        }

        // ImGui remembers which rows are open by this id. The label wouldn't work, since it changes with the components
        open := imgui.TreeNodeExPtrUnformatted(rawptr(uintptr(entity.index)), flags, label)

        // A click on the arrow only opens or closes the row
        if imgui.IsItemClicked() && !imgui.IsItemToggledOpen() do selected_entity = entity
        if scroll_to_selected && selected_entity == entity do imgui.SetScrollHereY()

        if new_child := drag_and_drop_row(registry, entity, label); new_child != {} {
            dropped = {entity = new_child, parent = entity}
        }

        if open { // always true for a Leaf
            if nested {
                if below := entity_tree(registry, entity); below != {} do dropped = below
            }
            imgui.TreePop()
        }
    }
    return
}

// Lets the row that was just drawn be dragged, and accept other rows. Returns the entity that
// was dropped onto it this frame, or the zero value. It doesn't accept one that would make a loop.
@(private="file")
drag_and_drop_row :: proc(registry: ^Registry, entity: Entity, label: cstring) -> (dropped: Entity) {
    PAYLOAD_TYPE :: "Entity" // ImGui's name for what is being dragged
    if !has_component(&registry.transforms, entity) do return

    if imgui.BeginDragDropSource() {
        dragged := entity
        imgui.SetDragDropPayload(PAYLOAD_TYPE, &dragged, size_of(dragged)) // ImGui copies it
        imgui.TextUnformatted(label) // shown next to the mouse
        imgui.EndDragDropSource()
    }

    if imgui.BeginDragDropTarget() {
        payload := imgui.GetDragDropPayload() // look at it before accepting it
        if payload != nil && payload.DataSize == size_of(Entity) {
            dragged := (^Entity)(payload.Data)^
            if is_alive(registry, dragged) && can_set_parent(&registry.transforms, dragged, entity) {
                if imgui.AcceptDragDropPayload(PAYLOAD_TYPE) != nil do dropped = dragged // only when the button is released
            }
        }
        imgui.EndDragDropTarget()
    }
    return
}

// The zero value if it has no parent, or no Transform.
@(private="file")
entity_parent :: proc(transforms: ^Sparse_Set(Transform), entity: Entity) -> Entity {
    transform := get_component(transforms, entity)
    return transform.parent if transform != nil else {}
}

@(private="file")
has_children :: proc(transforms: ^Sparse_Set(Transform), entity: Entity) -> bool {
    for transform in transforms.components {
        if transform.parent == entity do return true
    }
    return false
}

// A new entity with a copy of every component, and copies of all its children, theirs, and
// so on. Given the source's own parent, the copy is in the same place as the original.
// Check cannot_copy_reason first. Every component type needs a line here.
@(private="file")
copy_entity :: proc(registry: ^Registry, source, parent: Entity) -> Entity {
    copy_component :: proc(set: ^Sparse_Set($T), source, target: Entity) {
        component := get_component(set, source)
        if component == nil do return
        value := component^ // adding can move the set's memory, which the pointer points into
        add_component(set, target, value)
    }

    target := add_entity(registry)
    copy_component(&registry.transforms,   source, target)
    copy_component(&registry.renderables,  source, target)
    copy_component(&registry.point_lights, source, target)
    copy_component(&registry.spot_lights,  source, target)

    transforms := &registry.transforms
    if transform := get_component(transforms, target); transform != nil do transform.parent = parent

    // Copies go at the end of the set, so they never move the transforms still to be checked
    for i in 0..<len(transforms.components) {
        if transforms.components[i].parent == source do copy_entity(registry, transforms.entities[i], parent = target)
    }
    return target
}

// Why a copy of this entity and its children would make gather_lights panic, or nil if it wouldn't.
@(private="file")
cannot_copy_reason :: proc(registry: ^Registry, entity: Entity) -> cstring {
    copied_lights, copied_views := count_lights(registry, entity)
    num_lights := len(registry.point_lights.components) + len(registry.spot_lights.components) + copied_lights
    num_views  := shadow_views_in_use(registry) + copied_views

    if num_lights > MAX_LIGHTS      do return "MAX_LIGHTS reached"
    if num_views > MAX_SHADOW_VIEWS do return "Not enough shadow views left: turn off its shadows first"
    return nil
}

// How many lights the entity and everything below it have, and how many shadow views those use.
@(private="file")
count_lights :: proc(registry: ^Registry, entity: Entity) -> (num_lights, num_views: int) {
    if light := get_component(&registry.point_lights, entity); light != nil {
        num_lights += 1
        if light.casts_shadows do num_views += NUM_POINT_LIGHT_VIEWS
    }
    if light := get_component(&registry.spot_lights, entity); light != nil {
        num_lights += 1
        if light.casts_shadows do num_views += 1
    }
    for transform, i in registry.transforms.components {
        if transform.parent != entity do continue
        child_lights, child_views := count_lights(registry, registry.transforms.entities[i])
        num_lights += child_lights
        num_views  += child_views
    }
    return
}

// One button for each component the entity doesn't have. It must have a Transform.
@(private="file")
add_component_buttons :: proc(r: ^Renderer, registry: ^Registry, entity: Entity) {
    imgui.SeparatorText("Add component")

    if !has_component(&registry.renderables, entity) {
        renderable, found := first_working_renderable(r)
        if button_unless("Renderable", nil if found else "No mesh works with any material") {
            add_component(&registry.renderables, entity, renderable)
        }
    }

    num_lights := len(registry.point_lights.components) + len(registry.spot_lights.components)
    no_light_reason: cstring = "MAX_LIGHTS reached" if num_lights >= MAX_LIGHTS else nil
    if !has_component(&registry.point_lights, entity) {
        if button_unless("Point_Light", no_light_reason) {
            add_component(&registry.point_lights, entity, Point_Light{color = 1, intensity = 1, range = 5})
            return // so a second light can't be added before num_lights is counted again
        }
    }
    if !has_component(&registry.spot_lights, entity) {
        if button_unless("Spot_Light", no_light_reason) {
            add_component(&registry.spot_lights, entity, Spot_Light{color = 1, intensity = 5, range = 10,
                inner_angle = 20 * math.RAD_PER_DEG, outer_angle = 30 * math.RAD_PER_DEG})
        }
    }
}

// How many shadow views the lights need in total.
@(private="file")
shadow_views_in_use :: proc(registry: ^Registry) -> (num_views: int) {
    for light in registry.spot_lights.components {
        if light.casts_shadows do num_views += 1
    }
    for light in registry.point_lights.components {
        if light.casts_shadows do num_views += NUM_POINT_LIGHT_VIEWS
    }
    return
}

// What a new Renderable starts with.
@(private="file")
first_working_renderable :: proc(r: ^Renderer) -> (renderable: Renderable, found: bool) {
    for _, mesh in r.meshes {
        for _, material in r.materials {
            renderable = {Mesh_Handle(mesh), Material_Handle(material)}
            if missing_attributes(r, renderable.mesh, renderable.material) == {} do return renderable, true
        }
    }
    return {}, false
}

// A button that's grayed out if there's a reason it can't be used, which shows
// when hovering over it.
@(private="file")
button_unless :: proc(label, reason: cstring) -> (clicked: bool) {
    imgui.BeginDisabled(reason != nil)
    clicked = imgui.Button(label)
    imgui.EndDisabled()
    if reason != nil do imgui.SetItemTooltipUnformatted(reason)
    return
}

// "7: Transform, Point_Light", written into buffer. nil if the entity has no components.
@(private="file")
entity_label :: proc(registry: ^Registry, entity: Entity, buffer: []byte) -> cstring {
    names: [4]string
    num_names := 0
    if has_component(&registry.transforms, entity)   { names[num_names] = "Transform";   num_names += 1 }
    if has_component(&registry.renderables, entity)  { names[num_names] = "Renderable";  num_names += 1 }
    if has_component(&registry.point_lights, entity) { names[num_names] = "Point_Light"; num_names += 1 }
    if has_component(&registry.spot_lights, entity)  { names[num_names] = "Spot_Light";  num_names += 1 }
    if num_names == 0 do return nil

    text := format_text(buffer, "%d: %s", entity.index, names[0])
    for name in names[1:num_names] {
        length := len(text)
        format_text(buffer[length:], ", %s", name) // continues where text ends
    }
    return text
}

@(private="file")
edit_transform :: proc(transform: ^Transform) {
    imgui.DragFloat3("Position", &transform.position, 0.02)

    if transform.rotation != shown_rotation.rotation {
        x, y, z := linalg.euler_angles_from_quaternion_f32(transform.rotation, .XYZ)
        shown_rotation.degrees  = {x, y, z} * math.DEG_PER_RAD + 0 // + 0 turns -0 into 0
        shown_rotation.rotation = transform.rotation
    }
    if imgui.DragFloat3("Rotation", &shown_rotation.degrees, 0.5, format = "%.1f") {
        radians := shown_rotation.degrees * math.RAD_PER_DEG
        transform.rotation = linalg.quaternion_from_euler_angles_f32(radians.x, radians.y, radians.z, .XYZ)
        shown_rotation.rotation = transform.rotation
    }

    // Never 0: transform_normal_matrix would divide by zero
    imgui.DragFloat3("Scale", &transform.scale, 0.01, 0.001, 1000, flags = imgui.SliderFlags_AlwaysClamp)
}

// The mesh must have every attribute the material's shader reads, or draw_mesh
// panics. So each dropdown grays out what doesn't work with the other one, and
// says which attribute is missing.
@(private="file")
edit_renderable :: proc(r: ^Renderer, renderable: ^Renderable) {
    buffer: [128]byte
    if imgui.BeginCombo("Mesh", mesh_label(r, renderable.mesh, {}, buffer[:])) {
        for _, i in r.meshes {
            mesh    := Mesh_Handle(i)
            missing := missing_attributes(r, mesh, renderable.material)
            label   := mesh_label(r, mesh, missing, buffer[:])
            if imgui.Selectable(label, mesh == renderable.mesh, {.Disabled} if missing != {} else {}) {
                renderable.mesh = mesh
            }
        }
        imgui.EndCombo()
    }
    if imgui.BeginCombo("Material", material_label(r, renderable.material, {}, buffer[:])) {
        for _, i in r.materials {
            material := Material_Handle(i)
            missing  := missing_attributes(r, renderable.mesh, material)
            label    := material_label(r, material, missing, buffer[:])
            if imgui.Selectable(label, material == renderable.material, {.Disabled} if missing != {} else {}) {
                renderable.material = material
            }
        }
        imgui.EndCombo()
    }
}

// What the material's shader reads that the mesh doesn't have. Empty if they work together.
@(private="file")
missing_attributes :: proc(r: ^Renderer, mesh: Mesh_Handle, material: Material_Handle) -> Vertex_Attributes {
    shader := r.shaders[r.materials[material].shader]
    return shader.attributes - r.meshes[mesh].attributes
}

@(private="file")
mesh_label :: proc(r: ^Renderer, mesh: Mesh_Handle, missing: Vertex_Attributes, buffer: []byte) -> cstring {
    // Naming one missing attribute is enough
    for attribute in missing do return format_text(buffer, "Mesh %d: has no %v", mesh, attribute)
    return format_text(buffer, "Mesh %d (%d triangles)", mesh, r.meshes[mesh].num_indices / 3)
}

@(private="file")
material_label :: proc(r: ^Renderer, material: Material_Handle, missing: Vertex_Attributes, buffer: []byte) -> cstring {
    for attribute in missing do return format_text(buffer, "Material %d: needs %v", material, attribute)
    return format_text(buffer, "Material %d (%v)", material, r.materials[material].params_type)
}

// Edits the params of any material, whatever its shader: params_type says which
// struct the bytes are, and reflection lists that struct's fields.
@(private="file")
materials_section :: proc(r: ^Renderer, registry: ^Registry) {
    if int(selected_material) >= len(r.materials) {
        ui_text("No materials are loaded")
        return
    }
    imgui.PushID("Materials") // the entity editor has a "Material" dropdown too
    defer imgui.PopID()

    buffer: [128]byte
    if imgui.BeginCombo("Material", material_label(r, selected_material, {}, buffer[:])) {
        for _, i in r.materials {
            material := Material_Handle(i)
            if imgui.Selectable(material_label(r, material, {}, buffer[:]), material == selected_material) {
                selected_material = material
            }
        }
        imgui.EndCombo()
    }

    // Editing a material changes everything that uses it
    num_users := 0
    for renderable in registry.renderables.components {
        if renderable.material == selected_material do num_users += 1
    }
    ui_text("Entities using it: %d", num_users)

    imgui.PushIDInt(i32(selected_material))
    defer imgui.PopID()

    material := &r.materials[selected_material]
    for field in reflect.struct_fields_zipped(material.params_type) {
        if strings.has_prefix(field.name, "_") do continue // padding

        label := format_text(buffer[:], "%s", field.name)
        value := &material.params[field.offset]
        switch field.type.id {
        case f32:
            // Drag speed grows with the value, so both 0.05 and 50 are easy to adjust
            number := (^f32)(value)
            imgui.DragFloat(label, number, max(abs(number^) * 0.01, 0.005))
        case [2]f32:
            imgui.DragFloat2(label, (^[2]f32)(value), 0.05)
        // There's no way to tell colors from other vectors, so all of them get a color picker
        case [3]f32:
            imgui.ColorEdit3(label, (^[3]f32)(value), COLOR_FLAGS)
        case [4]f32:
            imgui.ColorEdit4(label, (^[4]f32)(value), COLOR_FLAGS)
        case:
            ui_text("%s: no editor for %v", field.name, field.type.id)
        }
    }
}

// What point and spot lights have in common. gather_lights panics on a
// range of 0, so it stays above that.
@(private="file")
edit_light_basics :: proc(color: ^[3]f32, intensity, range: ^f32) {
    imgui.ColorEdit3("Color", color, COLOR_FLAGS)
    imgui.DragFloat("Intensity", intensity, 0.05, 0, 1000, flags = imgui.SliderFlags_AlwaysClamp)
    imgui.DragFloat("Range", range, 0.05, 0.01, 1000, flags = imgui.SliderFlags_AlwaysClamp)
}

// gather_lights panics unless 0 <= inner <= outer <= 90 degrees, or at most
// MAX_SHADOW_OUTER_ANGLE if the light casts shadows. The clamps are in radians, since
// converting from degrees can round to just past a limit.
@(private="file")
edit_spot_angles :: proc(light: ^Spot_Light) {
    inner := light.inner_angle * math.DEG_PER_RAD
    outer := light.outer_angle * math.DEG_PER_RAD
    max_outer: f32 = MAX_SHADOW_OUTER_ANGLE if light.casts_shadows else math.PI / 2
    if imgui.DragFloat("Inner angle", &inner, 0.2, 0, outer, "%.1f", imgui.SliderFlags_AlwaysClamp) {
        light.inner_angle = clamp(inner * math.RAD_PER_DEG, 0, light.outer_angle)
    }
    if imgui.DragFloat("Outer angle", &outer, 0.2, inner, max_outer * math.DEG_PER_RAD, "%.1f", imgui.SliderFlags_AlwaysClamp) {
        light.outer_angle = clamp(outer * math.RAD_PER_DEG, light.inner_angle, max_outer)
    }
}

// reason is why it can't be turned on right now (gather_lights would panic), or nil.
// Turning it off always works.
@(private="file")
edit_casts_shadows :: proc(casts_shadows: ^bool, reason: cstring) {
    reason := nil if casts_shadows^ else reason
    imgui.BeginDisabled(reason != nil)
    imgui.Checkbox("Casts shadows", casts_shadows)
    imgui.EndDisabled()
    if reason != nil do imgui.SetItemTooltipUnformatted(reason)
}

@(private="file")
ui_text :: proc(format: string, args: ..any) {
    buffer: [256]byte
    imgui.TextUnformatted(format_text(buffer[:], format, ..args)) // ImGui copies it
}

// Formats into buffer as a cstring, for ImGui. Text that doesn't fit is cut off.
// Used instead of fmt.ctprintf because nothing frees the temp allocator each frame.
@(private="file")
format_text :: proc(buffer: []byte, format: string, args: ..any) -> cstring {
    text := fmt.bprintf(buffer[:len(buffer) - 1], format, ..args)
    buffer[len(text)] = 0
    return cstring(&buffer[0])
}

@(private="file")
srgb_to_linear :: proc(c: f32) -> f32 {
    return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
}
