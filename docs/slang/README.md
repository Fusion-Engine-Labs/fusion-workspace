# Migrate Fusion shaders to Slang

A developer should be able to author one Slang program, reference it from a material, and see it render in the editor. zimp cooks one SPIR-V module for Vulkan 1.1 and one GLSL 4.10 source per graphics stage for OpenGL. The migration ends when the sandbox and zGUI render through those paths, loose and packed loads agree, and ordinary project cooks upgrade existing outputs. A Vulkan device is future work.

## Before changing code

- [ ] Record the revisions of zimp, fusion-sdk, fusion-runtime, fusion-editor, sandbox-game and zGUI, the Zig and shader tool versions, GPU/driver and viewport size. Use the same machine, camera transform and arena scene for the final comparison.
- [ ] From the workspace root, build the current sandbox library, cook with the current zimp and open the sandbox in the editor. Capture the arena, foliage, translucent material, emissive reticle, camera-dependent highlights and the UI over the viewport. Save the captures outside the project.

```sh
set -eu
(cd sandbox-game && zig build)
(cd zimp && zig build run -- cook --project ../sandbox-game)
(cd fusion-editor && zig build run -- open ../sandbox-game)
```

- [ ] Preserve a copy of this project's old sources, v3 shaders, v6 materials, manifest and project cache (`.fusion/.zcache`). Record its project ID. Use a disposable copy for the in-place upgrade test in phase 10.
- [ ] From zimp run `zig build perf -Doptimize=ReleaseFast -- --quick`. Save `.perf/zimp-stress/results.json` outside the repo before the next run overwrites it. Record fixture parameters and sample count.

## Implementation order and review points

Each row has a buildable exit. Until the runtime switches in 08, its build uses its existing SDK/zimp pin. Exercise new zimp features in the zimp checkout. Stage source additions and new format APIs alongside current callers during development. Remove the transitional code at the indicated cutover.

| Phase | Developer handoff | Observable result |
| --- | --- | --- |
| [01](01-toolchain.md) | Tool discovery, CLI, watcher and CI | CLI and watcher receive the same tool settings; editor wiring lands in 08 |
| [02](02-slang-sources.md) | Engine interface, builtin shaders and example source | First program compiles offline and the current project still builds |
| [03](03-shader-compiler.md) | Compiler, classification, dependencies and reflection | One program and one import-only module give distinct, tested results |
| [04](04-zshdr-v4.md) | v4 wire format alongside the active reader | A real compiled shader round-trips and its extracted SPIR-V validates |
| [05](05-shader-cooker.md) | Slang cooker and incremental planning | A directory fixture recooks the correct shader after an include edit |
| [06](06-material-cooker.md) | Material validation, v7 and zimp cutover | A project cooks, inspects and packs a shader/material pair |
| [07](07-runtime-rhi-opengl.md) | Add resource binding to the RHI and GL backend | Runtime passes device tests on its current pin. Bring forward the zGUI context step for the editor draw. |
| [08](08-runtime-renderer-material.md) | Switch the runtime, then migrate remaining sandbox content | A material renders in the editor and its edited dependency recooks |
| [09](09-zgui.md) | zGUI source and checked-in generated GLSL | The standalone UI and the scene viewport draw in one GL 4.1 context |
| [10](10-validation.md) | Upgrade, clean cook, performance, release pins | Loose and packed projects render with published dependencies |

**First end-to-end milestone.** In 02–08 carry one small project fixture through all layers. Use one visible mesh, a material, a two-entry shader and a helper importing or including a separate file. Start from a disposable copy of a working scene and keep its project ID and mesh/material references. Change a leaf return value to a distinct color. Through the editor watcher, verify a successful recook, reopen the project and see the new color. Keep another unrelated shader as the cache control. Complete this draw before converting the remaining sandbox sources and materials in 08.

## Binding and asset contracts

| Set | Binding | Resource | OpenGL mapping |
| --- | --- | --- | --- |
| 0 | 0 | FrameData, 144 bytes | UBO point 0 |
| 1 | 0 | Shader-defined material block | UBO point 1 |
| 1 | 1–15 | One combined Sampler2D per binding | Texture unit equals binding |
| 2 | 0 | DrawData, 160 bytes | Aligned UBO range at point 2 |

- Author `vertexMain` and `fragmentMain` in one program. A material resolves `shader = "fusion/standard"` to `fusion/standard.slang`. An import-only module yields a zero-entry asset after compiler validation. A material requires both stages.
- zimp embeds engine sources under the reserved `fusion/` namespace. The child compiler sees the engine include root and project asset root. Authored params and texture slots use the actual reflected names. A material feature bitfield replaces stage permutations.
- The GL backend links the per-stage GLSL, assigns uniform blocks and sampler units after linking, and fills the same resource layout as the SPIR-V. Material values are written by reflected byte offset. zGUI embeds generated GLSL so its consumers can build without the shader tools.
- The verified local toolchain is Vulkan SDK 1.4.313.0, Slang 2025.7.1 and the SDK's SPIRV-Cross. All six program examples passed Vulkan 1.1 SPIR-V validation and offline GLSL linking. The editor draw and packed-load checks exercise behavior beyond those offline tests.

## Cross-repo handoff

zimp is pinned by fusion-sdk. The runtime and sandbox pin fusion-sdk. The editor uses a sibling runtime checkout and pins zGUI. Use Zig's local `--fork` overrides when a consumer is ready to switch. Phase 10 gives commands from the workspace root and the order for publishing pins. If release validation fails, keep the last compatible set of pins and restore its sources and cooked outputs together.
