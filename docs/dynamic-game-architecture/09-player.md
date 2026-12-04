# 09 — Ship the same game through a runtime player shell

## Goal

Build a per-game executable that statically compiles the game's entry and uses the same validated module/session lifecycle as the editor.

Depends on plans 04–06. A standalone `fusion-player` repository is unnecessary.

## Current-state findings

- Runtime Application already provides window/events/render/present mechanics.
- Project opens an absolute root and reads a default scene through `loadDefaultScene`.
- AssetManager requires a cooked asset manifest and built-ins.
- Runtime build exports `addProjectCookStep` from zimp.
- zimp's CLI supports `cook --project <root>`.
- `sandbox-game/` has data but no root/game build package yet.

## Proposed design

Add runtime `src/player/main.zig`, `src/player/runner.zig`, and `src/player/build_support.zig`. Export the build helper through runtime build.zig. The game build joins its static game artifact to this shell.

```text
game source -> SDK -> ABI -> static game entry
runtime player shell -> RuntimeHost + GameModule.fromStatic + PlaySession
                                |
                                v
                       per-game executable
```

Static refers to linking game code into the executable. It does not require statically linking every OS/graphics library.

Player startup: parse data root -> open project -> validate cooked data -> create Application/RuntimeHost -> install static game table -> clone/load scene -> create/start session -> shared update/render loop -> session cleanup -> runtime shutdown.

## Implementation checklist

### 1. Add the runtime-owned runner

- [ ] **Location:** **new** `fusion-runtime/src/player/main.zig`, `runner.zig`.
- [ ] **Change:** Accept the game entry as a function pointer/static symbol and call GameModule.fromStatic. Use the same PlaySession constructor and invocation guards.
- [ ] **Details:** No editor, zGUI, game compiler, source watcher, or dynamic loader path in player execution.
- [ ] **Verify:** Static/dynamic versions report equivalent descriptors and produce the same fixture world changes.

### 2. Share frame behavior

- [ ] **Location:** player runner and Application/session frame helpers.
- [ ] **Change:** Send all accepted platform game input to the session; host handles window close/resize. Pump assets, update once with clamped delta, render the game camera, present.
- [ ] **Details:** Preserve focus-loss reset and simulation clock behavior. Avoid duplicating asset pumping/input accumulation in runner and session.
- [ ] **Verify:** A press is observed once, one update occurs per playing frame, and no-camera failure is diagnosed.

### 3. Export a thin build helper

- [ ] **Location:** `fusion-runtime/build.zig`; **new** `src/player/build_support.zig`; `sandbox-game/game/build.zig`.
- [ ] **Change:** Add `addPlayer` accepting the game's static artifact and target/optimize options. Reuse runtime's platform linking rules.
- [ ] **Details:** Game build.zig.zon may declare a lazy runtime build dependency. Enable it only for the proposed `-Dplayer=true` configuration; ordinary plugin/SDK builds do not need to build a player. Bind the same ABI module/version throughout the graph.
- [ ] **Verify:** Proposed `zig build -Dplayer=true player` and `zig build -Dplayer=true run -- --project <absolute-root>` work from the sample game package.

### 4. Keep the entry symbol unambiguous

- [ ] **Location:** SDK static/dynamic outputs; player entry.
- [ ] **Change:** Reference `fusion_game_get_api` explicitly so linker dead stripping retains it; include exactly one game definition.
- [ ] **Details:** The player does not bypass descriptor validation or invoke game systems directly.
- [ ] **Verify:** Symbol inspection and an actual executable run pass in Debug and ReleaseFast on native supported platforms.

### 5. Provide development and packaged data roots

- [ ] **Location:** player options/runner; package helper.
- [ ] **Change:** Development accepts `--project <absolute-root>`. Packaged launch defaults to a data directory resolved from executable location.
- [ ] **Details:** Do not depend on cwd, source checkout paths, or a compiler installation. Reject unknown/missing options with a clear startup diagnostic.
- [ ] **Verify:** Launch from another directory and from a path containing spaces/non-ASCII characters.

### 6. Package cooked data explicitly

- [ ] **Location:** game build/package step; runtime player build helper.
- [ ] **Change:** Add a package step that cooks before staging a relocatable project manifest, authored scene JSON used by current runtime loading, cooked manifest and every referenced cooked artifact/built-in.
- [ ] **Details:** Use the existing loose cooked layout first. Copy the complete cooked manifest closure rather than guessing filenames. Preserve UUIDs and relative data paths. Include required native runtime/helper libraries. No source asset or Zig code is required to launch.
- [ ] **Verify:** Remove access to source checkout/compiler; staged package still opens its default scene and renders. Missing referenced data makes packaging fail or startup report the precise asset.

### 7. Handle errors with ordered cleanup

- [ ] **Location:** player runner.
- [ ] **Change:** Startup/update failure reports diagnostic and returns nonzero after destroying session/private state before runtime services.
- [ ] **Details:** Player has no Resume UI; a faulted update exits the loop. No automatic asset cooking or code compilation occurs at launch.
- [ ] **Verify:** Failed start/update executes destroy exactly once; a data-only project cannot accidentally launch unrelated code.

### 8. Validate native distributions

- [ ] **Location:** sample/player CI; runtime/editor platform fixtures.
- [ ] **Change:** Run player lifecycle smoke tests on Linux/macOS/Windows and package launch on systems with the required graphics capabilities.
- [ ] **Details:** Headless logic tests and graphical smoke tests are distinct. Cross-compiling alone does not prove a package loads its platform libraries correctly.
- [ ] **Verify:** Publish the native test/package matrix with results and explicit remaining platform limitations.

## Test plan

Reuse the same fixture as editor integration. Cover wrong ABI, no default scene, incompatible component schema, missing cooked manifest/asset, unrelated game UUID, invalid camera, input focus loss, start/update failure and teardown.

## Acceptance criteria

- [ ] Game code is statically compiled into a per-game player.
- [ ] Player and editor use identical game validation/session behavior.
- [ ] Player execution has no editor/zGUI/build/watcher dependency.
- [ ] A packaged game launches with no source checkout or Zig compiler.
- [ ] Distribution validation covers data and native dependencies.

## Risks and rollout

SDK/runtime version mismatches must fail at build/install validation. Game build scripts may depend on runtime helpers; gameplay source remains SDK-only. Loose data packaging is sufficient before archives/embedding/streaming are justified.

## Developer handoff notes

Treat the sample player as a required proof of engine/editor separation, not an optional final polish task. Do not introduce a second privileged static game API to optimize away the architectural boundary before measuring it.
