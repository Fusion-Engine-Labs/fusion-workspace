# Make scene replacement and reset transactional

## Goal

A failed scene load leaves the currently playable scene intact. A successful replacement or reset releases every scene-owned entity, component allocation, and resource, including objects spawned during gameplay, while preserving explicitly persistent objects such as the editor camera.

## Current-state findings

Paths below are relative to `fusion-runtime/` unless prefixed with a sibling repository.

- `src/ecs/world.zig:startScene` destroys a different active scene before attempting replacement; an equal scene ID currently becomes a no-op.
- `src/scene/runtime_instance.zig:spawnEntity` spawns and inserts both ID mappings before component attachment, without local rollback or duplicate-ID rejection.
- `SceneRuntimeInstance.reset/deinit` only despawn entities in the document mapping. Direct gameplay ECS spawns are outside that ownership set.
- `src/scene/derive_schema.zig:deriveCodec` allocates string fields and releases them in `detach`; direct ECS despawn does not invoke that codec cleanup.
- `src/scene/loaded_scene.zig:reset` destroys the current instance before rebuilding from its document.
- `src/scene/camera.zig:selected` asserts that at most one entity has `ActiveCamera`.
- `src/core/runtime.zig:resetActiveScene` now resets the fixed simulation clock/history. The editor currently calls `runtime.world.resetActiveScene()` directly in `../fusion-editor/src/editor/scene_controller.zig:executeTransition`.
- `../fusion-editor/src/editor/scene_mutation.zig` owns document mutations, several of which modify the document before applying the runtime change.

## Proposed design

Assumption: retain one active scene and the existing persistent ECS world. Additive scene loading is outside this change.

Build a candidate `LoadedScene` and an ownership scope inside the existing world at an update boundary. No systems or rendering run while preparation is in progress. Keep the old scene, its resources, and its active-camera selection untouched until every fallible preparation step succeeds. Commit by replacing the active scope and then destroying the old one through a non-allocating cleanup path.

Give all scene-owned runtime entities an engine-only `SceneOwner` token. Document IDs remain a separate mapping; gameplay spawns do not need manufactured `SceneEntityId` values. Store scene resources in a scope-owned typed store exposed through a `SceneContext` resource. Engine/persistent resources remain in the existing ECS resource store. This prevents candidate resources from overwriting live resources before commit.

Make ownership transfer explicit: scene replacement borrows a `*const SceneDocument` and clones it during preparation. The caller always owns its input. Prepared candidates own their clone. This requires caller updates, but removes ambiguity on failed loads and same-ID reloads.

## Implementation checklist

### 1. Define scope identity and state

- [ ] **Location:** new `src/scene/scope.zig`; `src/ecs/world.zig:WorldInstance`.
- [ ] **Change/why:** introduce a generation-bearing `SceneScopeId`, owned entity registry, and scope resource store so dynamically spawned entities and resources participate in reset.
- [ ] **Details:** register `SceneOwner` as a runtime-only ECS component; use a distinct persistent-spawn API. Ownership must never be inferred from whether an entity has a document ID.
- [ ] **Verify:** a scope can enumerate document and gameplay entities while excluding a persistent camera.

### 2. Provide cleanup without structural allocations

- [ ] **Location:** `src/scene/component_codec.zig`, `src/scene/derive_schema.zig:deriveCodec`, new `src/scene/scope.zig`.
- [ ] **Change/why:** add a non-allocating owned-field cleanup callback, separate from component removal, to release strings before final despawn.
- [ ] **Details:** cleanup each present component once, then call ECS despawn. Provide explicit destructor registration for runtime-only game components and typed scene resources. Do not call fallible archetype migration from teardown.
- [ ] **Verify:** repeated reset of entities containing allocated strings has no allocator leaks or double frees, including partially attached candidates.

### 3. Make single-entity creation atomic

- [ ] **Location:** `src/scene/runtime_instance.zig:spawnEntity/addComponent`.
- [ ] **Change/why:** reject duplicate scene IDs, reserve map capacity, and roll back entity creation and both mappings if attachment or asset registration fails.
- [ ] **Details:** record successful attachments for cleanup; only expose the resolved entity after ownership registration succeeds. Component replacement must retain the previous component on failure.
- [ ] **Verify:** inject an unknown component and allocation failures after the first successful attachment; no entity or mapping survives.

### 4. Separate preparation from commit

- [ ] **Location:** `src/scene/loaded_scene.zig:init/start`; `src/ecs/world.zig:startScene`.
- [ ] **Change/why:** create a private prepared-scene object that owns the cloned document and candidate scope while the existing active scene remains usable.
- [ ] **Details:** preparation owns all fallible allocations. Defer active-camera effects. Preflight the candidate's selected camera and preallocate any activation work before commit. Abort uses the scope cleanup from step 2.
- [ ] **Example:** proposed interface shape; the named preparation/commit types are new APIs:

```zig
pub fn replaceScene(self: *WorldInstance, document: *const zimp.scene.SceneDocument) !void {
    var candidate = try self.prepareScene(document);
    errdefer candidate.deinit();
    self.commitPreparedScene(&candidate); // no allocation, no fallible callback
}
```

- [ ] **Verify:** a missing manifest asset in a replacement leaves the old scene document, entities, and camera unchanged.

### 5. Define camera activation at commit

- [ ] **Location:** `src/scene/camera.zig`; `src/scene/runtime_instance.zig:spawnEntities`.
- [ ] **Change/why:** stage `ActiveCamera` intent without exposing multiple active markers to camera queries.
- [ ] **Details:** prepare marker/archetype storage before commit; do not invoke `camera.active` while temporary staging contains multiple markers. Preserve a persistent editor camera according to an explicit caller policy. Publish the selected camera only after candidate validation.
- [ ] **Verify:** scene-to-scene switching, scenes without cameras, and editor-camera preservation never trigger the uniqueness assertion.

### 6. Route gameplay spawning through ownership-aware helpers

- [ ] **Location:** `src/ecs/world.zig`; new `src/scene/scope.zig`; `src/root.zig` exports.
- [ ] **Change/why:** add immediate and deferred scene-spawn/despawn helpers that register ownership and component cleanup together.
- [ ] **Details:** the local zcs command buffer already isolates nested schedule invocations and discards pending commands and unflushed spawns on failure. These execution scopes do not track scene ownership or run component destructors. Add a scene generation to ownership-aware queued work and reject retired generations. Keep persistent spawning explicit and documented.
- [ ] **Verify:** projectiles spawned during play disappear on stop; persistent entities retain their IDs and components.

### 7. Implement scoped resource activation

- [ ] **Location:** new `src/scene/scope.zig`; `src/core/game.zig`; `src/core/runtime.zig`.
- [ ] **Change/why:** prepare scene resources in the candidate scope and expose the active scope through a stable `SceneContext` resource only at commit.
- [ ] **Details:** startup hooks may fail during preparation and receive the candidate context. Teardown hooks must be non-failing. Destruction order is game cleanup, component/entity cleanup, resource cleanup, then asset-scope release once plan 05 exists.
- [ ] **Verify:** a failed candidate resource initializer cannot overwrite the active scene's score/state.

### 8. Make reset and same-ID reload use the same transaction

- [ ] **Location:** `src/scene/loaded_scene.zig:reset`; `src/ecs/world.zig:resetActiveScene/startScene`.
- [ ] **Change/why:** replace the instance from its authored document through preparation/commit, including when IDs match.
- [ ] **Details:** distinguish explicit reload from a caller-level no-op policy. Do not silently discard an edited document solely because its scene ID matches the active scene.
- [ ] **Verify:** reloading the same ID updates authored fields and discards gameplay changes; a failing reset retains current play state.

### 9. Coordinate simulation and editor lifecycle

- [ ] **Location:** `src/core/runtime.zig:resetActiveScene/resetSimulation`; `../fusion-editor/src/editor/scene_controller.zig:openScene/executeTransition`.
- [ ] **Change/why:** provide runtime-level scene replacement/reset entry points that clear fixed-step history, input debt, and clock only after a successful commit.
- [ ] **Details:** update editor calls and borrowed-document ownership. Update UI camera/entity handles after commit. Leave undo/document editing in the editor; ensure a failed runtime mutation cannot commit its document counterpart.
- [ ] **Verify:** stop restores the scene and resets simulation time; a failed open preserves camera selection and simulation state.

### 10. Lock in failure and lifetime behavior

- [ ] **Location:** tests in `src/scene/runtime_instance.zig`, `src/scene/loaded_scene.zig`, and `src/ecs/world.zig`.
- [ ] **Change/why:** add ownership fixtures and failure injection at each preparation allocation boundary.
- [ ] **Example:** test outline; new fixture/API names are pseudocode:

```text
old = load(valid_scene_with_owned_string)
persistent = spawn_persistent_camera()
spawn_scene_projectile()
at_each_allocation_failure:
    expect replace(bad_or_failing_candidate) fails
    expect active_scene == old and old entities are alive
replace(valid_replacement)
expect old entities and projectile are dead
expect persistent is alive
expect allocator reports no leaked component strings
```

- [ ] **Verify:** the test covers preparation, commit, same-ID reload, and teardown, rather than only successful deserialization.

## Test plan

- [ ] Unit: duplicate IDs and unknown components leave both ID maps and entity counts unchanged.
- [ ] Failure: allocation injection in preparation preserves old scene/resources/camera and cleans candidate-owned strings.
- [ ] Integration: repeated Play → spawn → Stop removes dynamic objects and restores authored values, while keeping the editor camera alive.
- [ ] Boundary: switch to/from an empty scene and reload the same scene ID.
- [ ] Regression: direct destruction and deferred commands cannot act on a retired scope generation.

## Acceptance criteria

- [ ] Scene replacement and reset have one documented ownership contract and one commit path.
- [ ] Failed replacement preserves the current playable state.
- [ ] All scene-owned entity/resource allocations are released exactly once.
- [ ] Persistent objects survive replacement; stale scene commands are rejected.
- [ ] Runtime and editor reset paths consistently reset simulation history after success.

## Risks and rollout

- Teardown currently bypasses string cleanup — fix the cleanup protocol before adding transactional candidates.
- Staging increases peak memory to old plus candidate scene — expose preparation failure without discarding the old scene.
- Borrowed input documents change callsites — update runtime tests and the editor in the same integration change.
- Existing game code can bypass ownership through raw zcs APIs — document that such spawns are persistent/unmanaged and migrate game examples to scoped helpers.
- No scene file migration is required; scope IDs and ownership markers are runtime-only.

## Developer handoff notes

Run `zig build test --summary all` in fusion-runtime, and `zig build check` plus `zig build test` in fusion-editor. Coordinate any additional command-buffer/destructor support in `../zcs`, which is already a local runtime dependency. Implement scope identity before plan 05 so asset leases have a natural owner. Parent/child transform behavior remains a separate feature.
