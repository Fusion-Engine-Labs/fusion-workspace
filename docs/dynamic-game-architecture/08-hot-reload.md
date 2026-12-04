# 08 — Restart first; preserve simulation only when required

## Goal

Support code iteration without restarting the editor, while keeping reload behavior explicit and failure recovery reliable.

The required feature is Build & Restart from plans 07/10. This document adds optional source-triggered restart and defines the prerequisites for a later state-preserving reload. Neither optional feature blocks shipping the first dynamic-game architecture.

## Current-state findings

- zcs has dynamic component storage but no general world snapshot/live-entity restoration API.
- SceneRuntimeInstance maps only authored scene entities; gameplay-created entities can exist outside those maps.
- Private game state is not currently serialized.
- zimp's asset watcher filters cookable assets and is not a game-source watcher.
- The prior plan's in-place code replacement destroyed the old instance before proving candidate start against the same world.

## Proposed design

### Stage A: explicit restart, required elsewhere

```text
build candidate -> validate/copy -> clone latest authoring document
               -> construct/start separate PlaySession
               -> swap at frame boundary -> dispose old session/module
```

Function-body, component-layout, and schema changes all follow this one path. No reload classifier is needed. Compile/load/start failure retains the active session. Success intentionally resets gameplay-created entities and private state to a fresh run.

This is code iteration through session replacement. It is not state-preserving hot reload; label it Restart in the UI.

### Stage B: optional Auto Restart

After the user explicitly enables Auto Restart, observe source changes and request the same replacement operation. Default it off. It must be obvious that a successful rebuild will reset current gameplay.

Keep one source-change revision, one active build, and one pending rebuild bit. Watch package source/build/embed inputs with an editor-owned filter, excluding generated output/cache/VCS directories. Do not turn zimp into a generic watcher framework for this one consumer.

A watcher is advisory. It can miss inputs outside its configured roots, and it does not prove atomic source freshness. Explicit Build & Restart always invokes Zig's build graph.

### Stage C: optional state-preserving reload

Start only when a real game needs to retain expensive simulation/debug state and the restart path is stable. Introduce an explicit ABI revision/extension then; do not reserve mandatory serialization callbacks now.

The safe architecture is isolated reconstruction:

1. Reach a simulation barrier; no live query/queued structural work.
2. Save old private state into a bounded host-owned byte sink.
3. Snapshot all live entities/components, including runtime-created and componentless entities.
4. Create a new world from the candidate catalog.
5. Allocate destination entities and build old-snapshot-key -> new-entity mapping.
6. Migrate component fields, scene maps, and declared runtime references.
7. Create candidate private state and restore it with explicit entity remapping.
8. Run a dedicated restore/validation callback against the isolated candidate.
9. Swap only after success, then destroy the old session/module.

Do not call ordinary initial-scene start on a restored world: game startup may spawn entities or initialize state that already exists. Fresh start and restore need distinct semantics.

### Identity and migration policy

Prefer remapping runtime handles when reconstructing a world. Requiring exact allocator-slot/generation restoration makes an implementation detail part of the reload contract. If exact preservation is ever chosen, it must also restore dead/retired slots and future allocation state; restoring only live IDs can resurrect stale handles.

| Data change | Future migration behavior |
|---|---|
| Same UUID/field number/kind | retain value, irrespective of display/name/order |
| New field | new default |
| Removed field | absent from runtime result; authoring source unchanged |
| Changed kind or removed enum value | default affected field with diagnostic, or reject when component invariants require it |
| Removed component UUID | drop that runtime component with summary |
| New component UUID | do not attach to every existing entity implicitly |
| Scene-entity UUID reference | resolve through rebuilt scene map |
| Explicit runtime-entity reference | remap through snapshot entity mapping |
| Transient handle/cache/pointer | reset/rebuild; never raw-copy |
| Opaque private Zig state | explicit game/SDK serialization; never raw-copy instance memory |

No plugin-defined component may contain an untracked pointer into old world/module storage. Native layout equality alone does not prove a reference is safe to carry over.

## Implementation checklist

### 1. Keep restart as the universal fallback

- [ ] **Location:** `fusion-editor/src/game/game_controller.zig`.
- [ ] **Change:** Reuse candidate construction/activation from plans 05/10 for every code/layout change.
- [ ] **Why:** One failure policy works without partial live-world rollback.
- [ ] **Verify:** New start mutates its world then fails; old world/private state continue unchanged.

### 2. Add opt-in observation only after explicit restart works

- [ ] **Location:** **new**, optional `fusion-editor/src/game/source_watcher.zig`.
- [ ] **Change:** Watch the selected game package after explicit enablement; debounce roughly 200 ms and coalesce.
- [ ] **Details:** Ignore `.zig-cache`, `zig-out`, generated game prefixes and VCS files. Add local dependency roots only through explicit configuration. While stopped, record dirty status without automatic game execution. Paused sessions keep paused after automatic replacement; playing sessions keep playing.
- [ ] **Verify:** Output files cannot trigger a rebuild loop; many edits yield at most one pending build; Stop invalidates auto-restart intent.

### 3. Handle edits arriving during a build

- [ ] **Location:** BuildCoordinator from plan 10.
- [ ] **Change:** If an observed source revision changes during an automatic build, discard that candidate and run the one coalesced follow-up. Foreground user actions take priority.
- [ ] **Details:** A failed build waits for a new edit/action. Bound retries under continuous edits; report status instead of looping indefinitely.
- [ ] **Verify:** Continuous saves cannot create an unbounded candidate/process queue.

### 4. Add snapshots only for the state-preserving milestone

- [ ] **Location:** future upstream `zcs/src/world.zig` live-entity enumeration; **new**, optional runtime `game/world_snapshot.zig`.
- [ ] **Change:** Enumerate actual live occupancy and all component data through an upstream API. Snapshot UUID-keyed components and scene identity maps, with explicit byte/entity limits.
- [ ] **Details:** Do not synthesize live handles from every generation-array slot: free slots have generations too. Do not copy allocator objects, command buffers, resources, or raw world pointers.
- [ ] **Verify:** Snapshot excludes despawned slots, includes componentless/runtime-created entities, and fails cleanly at configured limits.

### 5. Make state transfer explicit and complete

- [ ] **Location:** future SDK entry extension and runtime `game/world_migration.zig`.
- [ ] **Change:** Add bounded tagged private-state transfer, entity-remap context, and separate restore callback in a new ABI revision.
- [ ] **Details:** Serializable state is opt-in; owned strings/containers encode their values and reconstruct ownership. Unsupported state causes a clear reload rejection with Restart available. Use explicit schemas/versioning rather than guessing from native layouts.
- [ ] **Verify:** Private state containing an entity reference resolves to the corresponding new entity; transient references reset; unknown required state version aborts candidate construction.

### 6. Prove isolated migration before offering it

- [ ] **Location:** future migration coordinator inside GameController/runtime helpers.
- [ ] **Change:** Keep old session intact until candidate restore/validation succeeds. Only host-owned cache warming is permitted before activation.
- [ ] **Details:** Future audio/network/file effects require their own activation/ownership model. Pausing the old session alone does not undo external effects. Do not add those services to restore spec without accounting for them.
- [ ] **Verify:** Inject failure at every snapshot/allocate/migrate/restore step; old session still resumes and ticks.

## Test plan

Required restart tests are in plan 10. Optional watcher tests cover coalescing, changed-during-build, Stop and project switch.

State-preserving tests must include raw handle collisions across worlds, runtime-created and componentless entities, references to deleted entities, field/enum changes, private allocations, failure midway through restoration, and repeated reload memory bounds.

## Acceptance criteria

- [ ] Restart behavior is explicit and transactional with respect to active simulation.
- [ ] Auto Restart is opt-in and uses the same replacement path.
- [ ] No state-preserving UI promise appears before complete reconstruction tests pass.
- [ ] Ordinary start is never rerun on an already-restored world.
- [ ] Optional state migration never writes gameplay values into authoring data.

## Risks and rollout

The required architecture is complete without stages B/C. State migration has CPU/memory costs proportional to saved world/state and may need an incremental paused operation for large games. Establish those budgets from a real use case.

## Developer handoff notes

Do not implement live-world metadata replacement, stop/start best-effort rollback, or raw instance-memory retention as shortcuts. A code-only optimization can follow only after the same correctness invariants are demonstrated.
