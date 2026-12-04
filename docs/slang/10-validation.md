# 10 — Validate the migration and publish compatible dependencies

## Goal

Ship one compatible set of dependencies after checking upgrade behavior, real GL draws, serialized SPIR-V, loose/packed parity and the cost of incremental cooking. Run the shell blocks from the workspace root with the pinned SDK available unless a check specifies otherwise.

## 1. Run build and format checks

- [ ] Require successful exit status from each build. Compile-only jobs target the platforms below. Native tests execute the real compiler, stage linker and validator tests from phases 03–04. Keep a separate tool-free run for pure readers and packaged clients.

```sh
set -eu
(cd zimp && zig fmt --check . && zig build check && zig build test --summary all && zig build)
for target in x86_64-windows x86_64-macos aarch64-macos aarch64-linux; do
  (cd zimp && zig build check -Dtarget="$target" --summary all)
done
(cd zimp/examples && zig build cook && zig build run)
(cd fusion-sdk && zig build test --fork=../zimp)
(cd fusion-runtime && zig fmt --check build.zig src tests && zig build check --fork=../fusion-sdk --fork=../zimp && zig build test --fork=../fusion-sdk --fork=../zimp)
(cd zGUI && zig fmt --check build.zig build.zig.zon src examples benchmarks && zig build check && zig build test)
(cd fusion-editor && zig build check --fork=../fusion-sdk --fork=../zimp --fork=../zGUI && zig build test --fork=../fusion-sdk --fork=../zimp --fork=../zGUI)
(cd sandbox-game && zig build test --fork=../fusion-sdk --fork=../zimp && zig build --fork=../fusion-sdk --fork=../zimp)
```

- [ ] In zGUI regenerate committed shader outputs with `zig build shaders` and run `git diff --exit-code -- src/ui/render/shaders/generated` from its clean checkout. Also build the demo without the SDK on PATH. Confirm normal builds consume the embedded files.
- [ ] In zimp's native CI, require the phase 04 round-trip integration test on the builtin and example programs in that checkout. In the full workspace include the sandbox programs. Cook each project with the real CLI, open each v4 view, write the SPIR-V **from that view** to a temporary file and run `spirv-val --target-env vulkan1.1`. Link its extracted GLSL pair offline. Drive this with a test helper or fixture loop that fails on any cook, extraction, validation or link error. Exclude validated import-only modules from program validation. Validate zGUI via its independent generation step.

## 2. Exercise the old cache, then a clean cook

- [ ] Use the baseline project copy from the overview. Overlay the migrated **source assets** including renames/deletions, preserving its project ID, v3/v6 outputs, old manifest and `.fusion/.zcache`. Build its game library with the migrated SDK. From the workspace root, point `UPGRADE_PROJECT` at this copy and run the ordinary cook below. Preserve the first and second cook summaries separately.

```sh
set -eu
zimp/zig-out/bin/zimp cook --project "${UPGRADE_PROJECT:?set the upgrade fixture path}"
zimp/zig-out/bin/zimp inspect "$UPGRADE_PROJECT/.fusion/cooked/fusion/standard.zshdr"
zimp/zig-out/bin/zimp inspect "$UPGRADE_PROJECT/.fusion/cooked/fusion/error.zamat"
zimp/zig-out/bin/zimp cook --project "$UPGRADE_PROJECT"
zimp/zig-out/bin/zimp pack --project "$UPGRADE_PROJECT"
```

- [ ] Verify v4 shaders, v7 materials and zero asset errors. Confirm every material reference in the new manifest/pack resolves, and no legacy stage IDs or paths remain referenced. The second cook should reuse unchanged project assets. Builtin publishing is counted separately. Load the same material through loose and packed stores and compare shader ID, bindings and resolved textures.
- [ ] Repeat on a second disposable project containing the same sources and project ID, starting without generated outputs, manifest or cache. Compare the manifest asset IDs and cooked payloads against the upgraded project. Keep the baseline copy for rollback.
- [ ] Exercise incremental and failure recovery through both normal project cook and watcher as specified in phases 05–08. Check execution results as well as file contents. A material can be revalidated and produce identical bytes.

## 3. Render the sandbox through its actual host

The sandbox builds the game library. zimp cooks and packs the project. The editor opens the project and owns the viewport. The editor already uses the sibling runtime through a path dependency.

```sh
set -eu
(cd sandbox-game && zig build --fork=../fusion-sdk --fork=../zimp)
zimp/zig-out/bin/zimp cook --project sandbox-game
zimp/zig-out/bin/zimp pack --project sandbox-game
(cd fusion-editor && zig build run --fork=../fusion-sdk --fork=../zimp --fork=../zGUI -- open ../sandbox-game)
(cd fusion-editor && zig build run --fork=../fusion-sdk --fork=../zimp --fork=../zGUI -- open ../sandbox-game --pack)
```

- [ ] Compare loose and packed views at the baseline camera and viewport. Check arena grid tiling, cutout foliage and backfaces, translucent hologram ordering, emissive reticle and camera-dependent highlights. Move the camera and resize the window. Verify text and panel textures remain correct and the next scene draw rebinds its frame UBO after UI rendering.
- [ ] Open the upgraded project in both modes as well. For the packed open remove the shader tools from PATH and unset their overrides. Confirm it renders without starting the watcher. For the error material check, explicitly assign the builtin error material to a mesh in a disposable scene. Check the magenta checkerboard. Test cook rejection and repair separately using the invalid param fixture from 06.

## 4. Migrate and measure the existing stress workload

- [ ] Update `zimp/scripts/perf/run_stress.py` in `write_shaders`, variant fixture generation, material generation, dependency-only metadata generation and the leaf-edit scenario. Generate valid Slang programs with a real import/include chain, usable declared params and one or more materials sharing the program. Have the edit change a used shader value. Replace permutation counts with program/module/feature coverage. Keep mesh, texture, material fan-in, sample count and include-depth settings comparable to the baseline.
- [ ] Update the scenario descriptions in `zimp/scripts/perf/README.md`. From zimp run the same `zig build perf -Doptimize=ReleaseFast -- --quick` baseline command. Compare cold, warm and single-leaf-edit medians, sample counts, output changes and peak memory when available. Report differences in corpus/format and whether edits recook exactly the dependent programs/materials. Record evidence of repeated compilation of shared shaders before deciding on a reuse optimization.

## 5. Document the public contract and release

- [ ] Update `zimp/README.md` with tool versions/discovery, CLI flags, module and include handling, one extensionless shader reference, descriptor layout, engine-injected params, format versions and a working inspect example. Update the editor's loose/pack setup instructions. Record the remaining Vulkan device work in `docs/next-up.md` (shader module, descriptor sets, dynamic offsets and texture bindings).
- [ ] Review tracked shader files, source generators (including Python), Zig fixtures, CLI help, READMEs and example materials across the five consumers/producers. Remove obsolete authored GLSL, variant-dependent examples, legacy stage API calls and old engine slot names. Generated zGUI GLSL, driver calls such as `glGetUniformLocation` for samplers and intentionally invalid/old test data have explicit purposes. Verify generation and runtime behavior in addition to searching for leftovers.
- [ ] Publish zimp first. Refresh fusion-sdk's zimp URL/hash using `zig fetch --save=zimp` with the published revision. Run SDK tests without overrides. Publish fusion-sdk, update the `fusion_sdk` pins in fusion-runtime and sandbox-game, then run their builds/tests without overrides. Publish the validated runtime and zGUI revisions. Refresh the editor's `zGUI` pin and use the validated sibling runtime revision for its path dependency. Preserve the dependency naming and URL conventions in the respective `build.zig.zon` files.
- [ ] From clean checkouts repeat the CLI cook, pack, editor open and packed open above with all `--fork` options removed. Record revisions, test results, visual comparisons, performance results and any platform awaiting a real GL check. If a downstream check fails, hold the release at the last compatible set and restore its matching sources and outputs.
