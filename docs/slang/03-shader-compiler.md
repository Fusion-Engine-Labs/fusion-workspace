# 03 — Compile programs, validate modules and reflect resources

## Goal

Give both cookers one driver for the pinned toolchain. Its result distinguishes a program, a valid import-only module, and a compiler failure. Keep this phase independently testable before wiring a new asset format.

## Implementation checklist

- [ ] In `zimp/src/builtin/registry.zig`, embed the four sources from phase 02 under `fusion/{common,material,standard,error}.slang`. Keep the engine include list separate from published assets. In new `src/shaders/include.zig`, materialize that tree once per cook. Give each invocation its own scratch directory and each concurrent request its own files. A CLI cook and watcher may run at the same time. Publish complete include files before spawning tools and clean up temporary files on success, failure or cancellation.
- [ ] Wire the directories into a cook-local copy of the context at `src/commands/cook/pipeline.zig:run`. Provide the same context to the planner, executor and builtin publisher. Resolve project paths from the asset-root cwd and builtin program paths from the embedded include tree.
- [ ] Implement `src/shaders/compiler.zig` using `std.process.run` with argument arrays. Keep outputs bounded, capture stderr against the virtual shader path and preserve cancellation. For the SPIR-V pass, use the following argument shape with distinct output paths. Verify the byte length is a multiple of four, the module header is present and the first word is `0x07230203`.

```sh
slangc "$shader" -I "$engine_include" -I . -matrix-layout-column-major \
  -target spirv -profile spirv_1_3 -fvk-use-entrypoint-name \
  -depfile "$dependencies" -o "$spirv"
```

- [ ] Classify using the compiler result. On a successful SPIR-V compile, reflect its entries. For the pinned compiler's sole error 57004 (no exported symbols), run the module compilation below and require success before returning an empty module result. Treat any additional compiler error, missing file, failed spawn or malformed output as a failure. Check diagnostic severity and code. Attributes in comments, macro expansion and whitespace are Slang's responsibility.

```sh
slangc "$shader" -I "$engine_include" -I . -matrix-layout-column-major \
  -depfile "$dependencies" -o "$scratch/module.slang-module"
```

- [ ] Expose dependency discovery for the planner using the module-output invocation with the same search paths and defines. For each successful compile, read the depfile from that invocation. Normalize paths against the asset root, discard the importing file itself, identify embedded engine files separately, and deduplicate project inputs. Parse Make-style escapes (the pinned tool writes a space in a prerequisite as `\ `). Exercise spaces, platform path separators and nested includes on supported hosts. An unreadable or ambiguous depfile is an error for that asset. Phase 05 defines reuse and recovery.
- [ ] In new `src/shaders/reflection.zig`, parse `spirv-cross "$spirv" --reflect`. Preserve entry name and stage, UBO set/binding/name/size, material member name/type/offset, texture type/name/set/binding and **resource-level array dimensions** on UBOs and samplers. Keep member arrays, matrices and nested structs distinguishable as non-settable members. Flag resource categories outside the engine layout, including storage buffers, storage images, push constants and separate textures/samplers.
- [ ] Reject resource arrays before flattening the reflection into bindings. The following real declaration reflects as a `sampler2D` with `"array": [2]`. Reject even a one-element descriptor array. A supported binding represents one descriptor.

```slang
[vk::binding(1, 1)] Sampler2D maps[2];
```

- [ ] Validate stage names before requesting per-stage output. For graphics stages emit GLSL using the command below, substituting `fragmentMain` and `frag` for the fragment stage. A material reflection request can skip these two emissions. Keep all returned buffers valid until the caller releases the compilation result.

```sh
spirv-cross "$spirv" --entry vertexMain --stage vert --version 410 \
  --no-es --no-420pack-extension --remove-unused-variables
```

## Tests and acceptance

- [ ] Register the new modules in `zimp/src/root.zig`. Add tool-independent reflection tests and a temporary source-root fixture in `src/shaders/test_toolchain.zig`. Only genuine tool absence may skip optional local integration tests. CI configured in phase 01 requires them to execute.
- [ ] Compile and reflect standard. Assert both entries, frame size 144, draw size 160, material size 220 and all five sampler names/bindings. Offline-link both generated GLSL stages. Verify output lifetime after closing temporary files.
- [ ] Compile a program containing `[shader ("fragment")]`, a valid module with an attribute inside a block comment, and an invalid module with a missing import. Expect a real stage, an empty validated module and a diagnostic respectively.
- [ ] Compile a fragment shader that samples `maps[1]`. Require an error naming the shader, `maps` and set 1/binding 1. Test unsupported stages and a descriptor array of uniform blocks as well.
- [ ] Run concurrent compiles of the same project shader, then a failed compile followed by a successful retry. Verify independent outputs and cleanup. Run `zig build check` and `zig build test` from zimp with the SDK active.
