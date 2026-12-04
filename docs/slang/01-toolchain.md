# 01 — Make the shader tools available to cooks and the editor

## Goal

A directory cook, a project cook and the editor's background watcher use the same executable selection rules. This phase adds plumbing while existing GLSL cooks still work.

## Implementation checklist

- [ ] Check the four SDK binaries on the development machine. With the SDK bin directory on PATH, run `slangc -v`, `spirv-cross --help`, `spirv-val --version` and `glslangValidator --version`. Match the SDK recorded in the overview. The validator is used by tests.
- [ ] Add `ShaderToolchain` in `zimp/src/shaders/toolchain.zig`. Resolve each executable independently. For CLI cooks the order is the explicit `--slangc` or `--spirv-cross` value, then `ZIMP_SLANGC` or `ZIMP_SPIRV_CROSS`, then its executable name on PATH. Use the same environment fallback for loose editor projects. Resolve relative overrides against the launching directory before a child changes cwd. Report the failed executable and how to configure it.
- [ ] Add the two flags to `zimp/src/commands/cook_command.zig` and its usage text. Supply the process environment from `zimp/src/main.zig` in Debug and release entry points. Test independent overrides, default PATH lookup, empty, missing and duplicate values, and CLI precedence over the environment.
- [ ] Carry executable selections in `commands/cook/context.zig:CookContext` and `cookers/cooker.zig:CookInput`. Pass them at both construction sites in `commands/cook/executor.zig` and `builtin/publisher.zig`. Keep default construction valid for library callers. The include and scratch paths receive cook-scoped lifetimes in phase 03.
- [ ] Add the tool selection to `zimp/src/watcher/watcher.zig:Options` and copy it into the cook context in `watcher/handle.zig:WatchHandle.start`. The handle must own or safely borrow the path strings through stop/cancellation. Export the shared configuration through `src/root.zig`.
- [ ] Prepare the editor integration for the new zimp revision. Read the two environment settings at `fusion-editor/src/main.zig`, carry them through loose project creation in `src/editor/project_state.zig` and an options-taking variant of `fusion-runtime/src/project/project.zig:watchAssets`. Preserve the existing default caller. Land the downstream wiring with the dependency switch in 08. Pack-mode opening bypasses the watcher entirely.
- [ ] In `zimp/.github/workflows/test.yml`, install the pinned Linux SDK tools in the native test matrix and native examples job. Pin the same distribution in both jobs, check its archive checksum and probe installed executables before running tests. Mark these jobs as requiring the tool-backed tests so a failed probe fails CI. Cross-target compile jobs only need the build dependencies.

## Verify and hand off

Run `zig build check` and `zig build test` from zimp. Exercise CLI parsing without compiling a shader. In the watcher constructor test, supply absolute executable paths and verify the initial cook and the next cook receive the same values. Phase 03 uses the actual binaries. Phase 08 repeats this through editor startup with the SDK bin directory absent from PATH. Test missing tools on a loose project and a packed project separately.
