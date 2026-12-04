# 08 — Render a cooked material in the editor

## Goal

Open a project, load one cooked shader and material, and draw through the GL 4.1 resource path. Prove that slice before porting the remaining sandbox content. Use the local zimp and SDK from 06, the RHI from 07 and a local zGUI checkout requesting a 4.1 context.

## Implementation checklist

- [ ] In new `fusion-runtime/src/graphics/shader_data.zig`, mirror `fusion/common.slang` with extern structs. FrameData contains view at 0, projection at 64 and camera position at 128, padded to 144 bytes. DrawData contains model at 0, normal matrix at 64 (three columns of four floats), position min/scale at 112/128, and UV min/scale at 144/152, total 160 bytes. Add compile-time size/offset assertions. Exercise translation, rotation and nonuniform scale so the tests distinguish a transposed upload from the intended transform.
- [ ] Implement `src/graphics/uniform_ring.zig`. Round each draw's stride up to the device offset alignment, retain storage across frames, grow the GPU allocation on demand and upload the contiguous used bytes once per render. Acquire a replacement buffer before releasing the old one. Test two 160-byte records at offsets 0 and 256 on a device reporting alignment 256, empty frames, growth and restart at offset zero.
- [ ] In `src/assets/asset_manager.zig` and `src/scene/runtime_instance.zig`, change registration, dependency requests, finalization and scene-kind mapping from stages to a shader asset. For a material, request its single shader and all authored texture IDs. Wait for dependencies, then create/reuse a pipeline keyed by shader ID and fixed state. Test two materials sharing a program, a fixed-state difference, missing stages and failed dependencies.
- [ ] At pipeline construction pass both GLSL strings, shared SPIR-V and entry names from the valid v4 view, plus its resource binding table. Use the phase 07 device API. Keep borrowed shader bytes alive for the entire creation call, including for a mapped pack. Release partially constructed pipeline/material/buffer resources on failure.
- [ ] In `src/graphics/material.zig`, allocate a zeroed material block rounded up to 16 bytes. For each matched param, use the phase 06 type rules and write only its scalar/vector width at the reflected byte offset. A vec3 can be immediately followed by a scalar. Represent bools as 32-bit words. Skip injected values absent from the block. Treat incompatible present members or out-of-bounds writes as invalid loaded data. Upload once per material and own that UBO until deinit. Shaders with no material block need no buffer.
- [ ] Build the material's texture bindings by iterating reflected sampler bindings. Match authored slots by name hash, use each slot's cached sampler and GL unit = binding. For unassigned sampler slots, bind an asset-manager-owned 1×1 white texture with a valid sampler. Destroy shared resources exactly once after material teardown.
- [ ] In `src/graphics/renderer.zig:renderQueue`, preserve submission ordering, fixed state and statistics. Upload FrameData once per view. Build aligned DrawData ranges in submission order, bind frame point 0 before drawing, material point 1 and textures on material changes, and draw point 2 with the correct range for each draw. Test consecutive draws with the same pipeline and different materials, two parts with different dequantization data, and a second view after a UI draw.
- [ ] Switch the runtime's normal pipeline construction and remove the retired loose uniform accessors, link-time defaults, stage keys and variant branches from the renderer, material and device implementations. Update fake devices, asset-manager and scene fixtures together. Register new tests in `src/root.zig`. Complete the editor/watcher option plumbing from 01 against these local dependencies.

## First editor draw

1. Prepare the disposable one-mesh fixture described in the overview. Use its material as the mesh's resolved reference and capture the initial color. Set the local zGUI GLFW defaults to 4.1 core/forward compatible (phase 09 context step) before opening the editor. The existing 330 UI shaders can draw during this checkpoint.
2. From the workspace root run the following with `SLICE_PROJECT` set to the fixture's absolute project directory. Build its game library first if its manifest declares one. With the SDK bin directory absent from PATH, set `ZIMP_SLANGC` and `ZIMP_SPIRV_CROSS` to the absolute SDK executables. Leave Zig and other build dependencies on PATH.

```sh
set -eu
(cd fusion-runtime && zig build check --fork=../fusion-sdk --fork=../zimp)
(cd fusion-runtime && zig build test --fork=../fusion-sdk --fork=../zimp)
(cd zimp && zig build run -- cook --project "${SLICE_PROJECT:?set the fixture path}")
(cd fusion-editor && zig build run --fork=../fusion-sdk --fork=../zimp --fork=../zGUI -- open "$SLICE_PROJECT")
```

3. Change only the transitive helper to return a second known color while the editor is open. Confirm the watcher recooks the shader and material, then reopen and verify the second color. A live GPU hot-reload feature is outside the scope of this check. Break the shader in the disposable fixture, inspect the cook diagnostic, repair it and verify recovery.
4. After this draw succeeds, install the normal and rainbow sources from phase 02. Migrate every sandbox material source and `sandbox-game/tools/generate_arena.py` to the reflected names, including generated glTF material slots. Remove the superseded sandbox stage files. Regenerate representative arena content in a disposable project and check generated names. Build the sandbox game library and run the full visual comparison through the editor in phase 10.

## Acceptance

The real editor draws two distinguishable colors across an include-only edit using configured tools outside PATH. Both applications build with the new ABI. A missing tool on a loose open names the executable and its configuration setting. Phase 10 opens the packed project without shader tools and checks the full sandbox and UI.
