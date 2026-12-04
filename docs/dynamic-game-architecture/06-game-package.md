# 06 — Ergonomic SDK and a real sandbox game

## Goal

Move game behavior out of the editor into `sandbox-game/game/`. Give game developers typed component/query helpers while the SDK generates native ABI plumbing.

Depends on plans 01–03. Develop against a headless fixture before editor integration.

## Current-state findings

- `fusion-editor/src/game_components.zig:KeyboardMovementComponent` has UUID `8c1f2a70-3d5e-4b91-8f42-1a6b9c0d3e01` and fields speed=1, sprint_multiplier=2.
- `game_systems.zig:keyboardMovementSystem` normalizes WASD/arrows, applies sprint and delta time, and rotates toward movement.
- `game.zig` mixes game behavior with editor FlyCameraController registration.
- `sandbox-game/.fusion/fusion.proj` is the current project manifest, with `scenes/backpack.scene.json` as default; existing local changes must be preserved.
- `zimp/src/project/manifest.zig` is strict v1 parsing with no game configuration.
- `actions/root.zig:createProject` creates directories/manifest but no scene/code scaffold.

## Proposed design

One SDK repository exports `fusion` and `fusion_abi`. Game source imports `fusion`; its build file uses SDK helpers and, for player builds, runtime helpers.

New SDK files, beyond plan 01:

```text
fusion-sdk/src/root.zig
fusion-sdk/src/component.zig
fusion-sdk/src/world.zig
fusion-sdk/src/input.zig
fusion-sdk/src/math.zig
fusion-sdk/src/entry.zig
fusion-sdk/src/build_support.zig
fusion-sdk/test/fake_host.zig

sandbox-game/game/build.zig
sandbox-game/game/build.zig.zon
sandbox-game/game/src/root.zig
sandbox-game/game/src/components.zig
sandbox-game/game/src/systems.zig
```

Private game state is ordinary Zig data, explicitly initialized and cleaned up. Do not require a generated persistence format or force every private state field to be POD. Shared ECS components remain the restricted ABI storage types.

### Component and query example

Proposed SDK syntax; these helpers are implemented by this plan:

```zig
const fusion = @import("fusion");

pub const KeyboardMovement = extern struct {
    speed: f32 = 2.5,
    sprint_multiplier: f32 = 2.0,

    pub const schema = fusion.component(.{
        .uuid = "8c1f2a70-3d5e-4b91-8f42-1a6b9c0d3e01",
        .name = "fusion.game.KeyboardMovement",
        .version = 1,
        .fields = .{
            .{ .number = 1, .name = "speed" },
            .{ .number = 2, .name = "sprint_multiplier" },
        },
    });
};
```

Derive field kinds/offsets/defaults from the type wherever unambiguous. Asset reference kind, boolean-u8 meaning, enum vocabulary, and transient fields need explicit annotations. Do not repeat both a Zig f32 type and a separately maintained f32 descriptor for every ordinary scalar.

A lexical callback replaces a manually managed query iterator:

```pseudocode
update(ctx, state):
    movement = computeDirection(ctx.input)
    ctx.world.each(
        read = [KeyboardMovement],
        write = [fusion.Transform],
        user = {movement, dt = ctx.delta_seconds},
        visitor = moveChunk
    )

moveChunk(user, chunk):
    for transform, controller in zip(
        chunk.write(fusion.Transform), chunk.read(KeyboardMovement)
    ):
        applyMovement(transform, controller, user)
```

The generated visitor performs no per-entity host calls. `read(T)` is const; `write(T)` is available only for declared writable types. Queue structural changes through ctx.commands. To perform random point access, finish the query and use a separate pass.

The proposed game declaration makes custom ownership and engine type use explicit:

```pseudocode
fusion.exportGame({
    uuid: project_id,
    name: "Fusion Sandbox",
    components: [KeyboardMovement],
    uses: [fusion.Transform],
    State: GameState,
    start: startGame,
    update: updateGame,
    deinit: deinitGame
})
```

The SDK resolves `components + uses` during create. Callbacks use `(context, *GameState)`; update context includes the Frame. Default State construction precedes start, and deinit receives only private-state cleanup/logging capabilities. The SDK exposes no private-state serialization in v1.

## Implementation checklist

### 1. Expose one clean game module

- [ ] **Location:** SDK `src/root.zig`, build files.
- [ ] **Change:** Export engine storage/UUIDs, math helpers, input, World, Commands, component derivation and entry generation. Keep raw ABI helpers in the separate module.
- [ ] **Why:** Games should not depend on engine implementation packages.
- [ ] **Verify:** SDK tests build without runtime/zcs/zimp/zGUI or graphics linking.

### 2. Derive complete descriptors

- [ ] **Location:** `src/component.zig`.
- [ ] **Change:** Require extern POD components, explicit stable UUID/version, and complete numbered-field coverage. Infer supported ordinary kinds and compute offsets/alignment.
- [ ] **Details:** Reject pointers/strings/slices, undocumented native fields, reused/zero numbers, overlaps, excessive layout size/alignment, and implicit enum/boolean ambiguity. Generate zeroed padding and field defaults; transient entity handles default nil.
- [ ] **Verify:** Compile-fail fixtures identify offending fields; valid renamed/reordered metadata resolves correctly against the host.

### 3. Bind types once per instance

- [ ] **Location:** `src/world.zig`, `src/entry.zig`.
- [ ] **Change:** Resolve custom types plus explicitly used engine types during create, storing the compact IDs in instance-owned storage.
- [ ] **Details:** No mutable process-global HostApi or ID cache. The game definition lists custom components once; derivation eliminates hand-written descriptors/codecs, not the component list.
- [ ] **Verify:** Two sessions with different registration order each resolve correctly; repeated updates do not call component_resolve.

### 4. Generate typed chunk visitors

- [ ] **Location:** `src/world.zig`.
- [ ] **Change:** Build query term arrays from cached IDs and a C-callable trampoline that wraps each host chunk in typed views.
- [ ] **Details:** Check count/order/stride/alignment before casts in validation builds. User context is borrowed for the synchronous query. User errors report a diagnostic and return visitor failure. No iterators/column pointers persist beyond the call.
- [ ] **Verify:** One query call plus one visitor per chunk; writable-type mistakes fail at compile time; nested queries receive query_conflict.

### 5. Generate lifecycle adapters

- [ ] **Location:** `src/entry.zig`.
- [ ] **Change:** Export the immutable description/table and exactly one `fusion_game_get_api`. Generate create/start/update/destroy adapters around optional user callbacks.
- [ ] **Details:** Allocate a stable private instance record with the plugin's allocator. Use an instance-local diagnostic allocator in tests/editor builds if desired; it must stay at a stable address. Bind HostApi, initialize State defaults, and publish output only after successful create. User deinit cleans owned fields after successful create, including failed start; then SDK frees the instance.
- [ ] **Why:** No host allocator or private Zig state crosses the boundary.
- [ ] **Verify:** Failed binding/init returns null output with no leaks; failed start destroys once; no global mutable instance state.

### 6. Keep error and cleanup contracts practical

- [ ] **Location:** SDK entry and game documentation.
- [ ] **Change:** Convert Zig errors to Result and report_error while the host callback is active. Make cleanup non-throwing and tolerant of partially initialized start state.
- [ ] **Details:** start uses ordinary errdefer for unpublished resources; state-owned optional resources deinitialize conditionally. Component/scene pointers are never retained in private state. Private Entity integers may be kept within the session only.
- [ ] **Verify:** A start callback fails after allocating private data; deinit runs and the module unloads without a leak.

### 7. Define the game build contract

- [ ] **Location:** SDK `build.zig` and `src/build_support.zig`; sample game build.
- [ ] **Change:** Export an `addGame` helper that builds the same root as dynamic plugin or static game library. The step `fusion-editor-plugin` installs the native plugin and a bounded artifact record under the requested prefix.
- [ ] **Details:** Plugin basename `fusion_game_plugin`; metadata path `share/fusion/editor-plugin.json`. Emit actual target-specific installed path, ABI revision and project/game UUID. Avoid writing into source directories; install steps must run for every fresh prefix even when compilation is cached.
- [ ] **Verify:** Two builds to distinct prefixes install usable artifacts even when the second compile is cached. Plugin-only build never starts the player or cooks the project.

### 8. Extend the manifest without rewriting scenes

- [ ] **Location:** `zimp/src/project/manifest.zig`; related ProjectRoot/manifest tests.
- [ ] **Change:** Support optional game configuration in version 2; read version 1 as data-only. Save game-less v1 without gratuitous upgrade; emit v2 when game configuration is present.
- [ ] **Details:** `game = { package_dir: "game" }`; normalize/validate relative paths. Extend clone/deinit and strict parsing. Package canonicalization/symlink containment is checked by the editor before execution. Keep project IDs, scenes, asset IDs, and schema hashes.
- [ ] **Verify:** Existing v1 projects load; v2 round-trips; v1 with a game field is rejected or explicitly upgraded by a migration command, never ambiguously accepted.

```json
{
  "format": "fusion.proj",
  "version": 2,
  "name": "Fusion Sandbox",
  "project_id": "bf5a424f-e93e-4977-9a7a-0c522318dfdc",
  "default_scene": "scenes/backpack.scene.json",
  "game": { "package_dir": "game" }
}
```

For this single-game project model, the module's game UUID equals project_id. Do not mint a replacement project UUID when scaffolding code.

### 9. Move the sample behavior

- [ ] **Location:** `sandbox-game/game/src/`; existing editor game files.
- [ ] **Change:** Port KeyboardMovement and its tests through SDK input/chunk access. Preserve UUID, field numbers, defaults, normalized movement, sprint and facing behavior.
- [ ] **Details:** Keep FlyCameraController/editor schedule host-side. Update the sample manifest only during implementation, merging existing user changes.
- [ ] **Verify:** The plugin moves the same scene entities as the compiled-in system before that system is removed.

### 10. Scaffold usable new projects

- [ ] **Location:** `fusion-editor/src/actions/root.zig`; **new** `src/project_templates/`.
- [ ] **Change:** Create a default scene with Transform/Camera/ActiveCamera, a minimal game package, v2 manifest, and ignored generated build directories. Use maintained template assets.
- [ ] **Details:** Distributed templates pin a released SDK URL/hash. Workspace samples may use sibling paths. Keep dependencies within the template's actual directory topology. Initial asset cook supplies the required manifest; test the whole open flow, not just directory creation.
- [ ] **Verify:** New Project -> open -> Play succeeds without manual manifest, scene or build-file edits.

## Test plan

Use fake HostApi unit tests and a real runtime fixture. Include compile-fail descriptor tests, multi-instance state, query call counts, dynamic/static parity, cached builds into new prefixes, and template execution in a directory with spaces.

## Acceptance criteria

- [ ] Game source imports only SDK and standard library.
- [ ] A component declaration produces storage metadata and editor schema without a second manual codec.
- [ ] The sandbox's original movement behavior runs through the native ABI.
- [ ] Private state has exactly one initialization/cleanup owner.
- [ ] A scaffolded project builds and plays immediately.
- [ ] No game state serialization or runtime/player dependency is required to compile SDK unit tests.

## Risks and rollout

Changing zimp requires updating the runtime's pinned dependency before editor/scaffold tests consume v2. A local zimp edit is not automatically in the editor build.

## Developer handoff notes

The player integration in plan 09 adds an optional runtime build dependency to game build scripts. SDK runtime imports remain absent. Remove editor sample code only after the external sample passes the parity check.
