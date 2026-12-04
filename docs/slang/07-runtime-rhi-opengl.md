# 07 — Add uniform-buffer and shader binding support to OpenGL

## Goal

A GL 4.1 pipeline can consume generated GLSL and bind resources at the engine's fixed locations. Stage the RHI additions while the current renderer and its dependency pins still build. Remove loose uniform calls with their last caller in 08.

## Implementation checklist

- [ ] In `fusion-runtime/src/graphics/opengl/context.zig`, request GLFW 4.1 core and forward compatibility. Keep context creation errors visible. Bring forward the context step in phase 09 for zGUI-owned windows. Both context owners must be ready before the phase 08 editor draw.
- [ ] Extend `src/graphics/rhi/graphics_pipeline.zig` with a cooked stage containing GLSL, shared SPIR-V and the stage's entry name. A binding descriptor carries set, binding, kind and GL name. The pipeline retains fixed render state. Stage a cooked-program construction path alongside existing `GraphicsPipelineDesc` callers and remove the transitional form in 08. Input slices need only outlive synchronous pipeline creation.
- [ ] In `src/graphics/rhi/device.zig`, add device/vtable operations for uniform-buffer alignment and for binding a buffer range. Slots frame, material and draw map to points 0, 1 and 2. Preserve the existing device functions used by the renderer until cutover.

```zig
// New vtable operations
uniformBufferAlignment: *const fn (*anyopaque) u32,
bindUniformBuffer: *const fn (*anyopaque, Buffer, UniformBufferSlot, usize, usize) void,
```

- [ ] In `src/graphics/opengl/device.zig`, read `GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT` from the initialized context. Use `glBindBufferRange` for a nonzero, in-bounds range with aligned offset. Use the project's resource pool and GL diagnostics. Update all test vtables when adding operations. In `src/graphics/opengl/buffer.zig` use a dynamic usage hint for frequently updated uniform buffers.
- [ ] In `src/graphics/opengl/graphics_pipeline.zig`, compile the two supplied GLSL strings with explicit lengths, link and attach resource bindings. Resolve UBO names using `glGetUniformBlockIndex` and assign point = set. Resolve sampler locations and assign unit = binding. Ignore optimized-out resources. Keep driver logs, release intermediate shaders/programs on every failure and preserve the previous program binding or invalidate the corresponding cache.
- [ ] Verify the existing renderer continues drawing through the current stage path. Add focused checks using a compiled program with a frame block and one sampler. Exercise a second program with an optimized-out resource, an intentionally broken stage, and two aligned draw ranges in one buffer. Check the selected block points and texture unit after link on a real context when available.

## Acceptance and handoff

From fusion-runtime run `zig build check` and `zig build test` against its **current pin**. Both commands must exit successfully. Register the new path in tests so Zig analyzes it even before the production caller switches. A direct GL check belongs on a machine with a context. Phase 08 exercises the cooked format and actual renderer using local dependency overrides.
