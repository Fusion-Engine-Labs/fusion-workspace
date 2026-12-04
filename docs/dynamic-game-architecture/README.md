# Dynamic game architecture

Reviewed against the current workspace on 2026-09-11. These are implementation plans; the dynamic API, SDK, and player described here are not implemented. See [the repository audit](AUDIT.md) for evidence and verification.

## Goal

Run the same game as a native editor plugin and as part of a standalone player. Keep game development ergonomic, host ownership clear, queries efficient, and failed builds/replacements recoverable.

The first complete delivery supports custom components, scene editing, Play/Pause/Resume/Stop, Build & Restart, and a static player. Restarting with new code resets play state from the authoring document. Preserving live simulation across code changes is a separate, optional milestone.

Assumption: one project, one game module, and one active scene per session initially. The API must allow independent sessions. Networking, physics scheduling, scripting, streaming worlds, and a job scheduler are not prerequisites.

## Current-state findings

The storage foundation is already dynamic. Coupling remains in game registration, schedules, document ownership, and application lifecycle.

- `fusion-runtime/src/core/runtime.zig:Runtime` and `core/application.zig:Application` take a comptime game.
- `fusion-runtime/src/ecs/world.zig:WorldInstance` wraps a byte-based zcs world and one `LoadedScene`.
- `fusion-editor/src/editor/scene_controller.zig:SceneController` exists. Scene and Inspector support editing, including an unknown-component presentation.
- The document lives inside the runtime world. `scene_mutation.zig` interleaves document writes with fallible runtime updates.
- Stop resets scene-tracked entities; it does not dispose of every gameplay-created entity.
- zcs is a pinned package, not a checkout here. Runtime queries and failure-safe command draining need upstream work.
- `sandbox-game/` is the current sample. `example-game/` still contains legacy Zephyr metadata.
- Local dependency checkouts are not automatically the versions used by every consumer.

## Proposed design

### Package boundaries

Add one SDK repository, exporting separate ABI and ergonomic game modules. Put the reusable player entry/build helper in the existing runtime repository.

```text
fusion-sdk/
  fusion_abi module       C-compatible declarations; no engine dependencies
  fusion module          typed helpers -> fusion_abi

game source -> fusion
fusion-runtime -> fusion_abi + zcs + zimp + platform/graphics
fusion-editor -> fusion-runtime + zGUI
per-game player -> runtime player shell + statically compiled game

zimp -> files, IDs, schemas, cooking; no SDK/runtime dependency
zGUI -> UI; no SDK/runtime dependency
ray  -> independent ray tracer using zGUI
```

This is a module graph. Do not create separate `fusion-game-api` or `fusion-player` repositories now. Game build scripts may use runtime build helpers; game source imports only `fusion` and the standard library.

### Ownership

| Owner | Owns | Lifetime |
|---|---|---|
| Editor document service | authored scene, path, selection, revision, dirty state | open scene |
| Edit projection | disposable ECS projection and copied schemas | document/catalog projection |
| Runtime host | asset cache, renderer, platform services | open project/runtime |
| Game module | optional mapped library, API table, copied descriptors | until no session uses it |
| Play session | fresh world, scene maps, host context, game instance, simulation clock | Play through Stop/replacement |
| Game instance | private Zig state and private allocations | create through destroy |

Objects containing pointers to their own fields are initialized in final storage. A session borrows its module; destroy the session before closing that module. The editor owns the module/session pair and replaces it at a frame boundary.

### Core contracts

1. **A narrow native boundary.** C-compatible structs, fixed-width integers, pointer/count views, opaque instance pointers, and C calling conventions. Exact ABI revision matching during this pre-stable phase. No Zig allocator, slice, error union, or ECS type crosses.
2. **One component declaration.** SDK metadata supplies UUID, numbered fields, defaults, and editor hints. Runtime interprets copied descriptors; no plugin scene-codec callbacks.
3. **Separate identity and compatibility.** UUID is component identity; field number/kind determines data compatibility; native size/alignment/offsets determine typed access. Local ECS IDs are never persisted.
4. **Validate layouts directly.** Bind game-requested types against host descriptors once per instance. Do not change zimp's scene hash algorithm for dynamic loading. No additional schema/layout hash protocol is needed.
5. **Lexical chunk borrows.** `query_each` invokes a visitor per chunk. Columns expire when the visitor returns. V1 permits one active query per session and forbids point access inside it. No persistent query handles or staged write-back mode.
6. **One structural barrier.** Spawn/add/remove/despawn queue until the enclosing start/update callback ends. Query completion does not flush. Failed callbacks discard pending commands; a partially applied flush faults the session and is never replayed.
7. **Private memory stays private.** The game allocates/frees private state while its code is mapped. Host-owned world/schema/input memory is borrowed or copied. No cross-module allocator interface in v1.
8. **Independent authoring.** A valid document edit commits independently of projection availability. Unknown schemas remain in the document. Play receives an owned clone of the latest committed document.
9. **Isolated replacement.** Build, validate, construct, and start the candidate before replacing the active session. Failure retains the previous session. Shared asset caches may be warmed; active simulation and authoring remain unchanged.
10. **Artifact provenance.** Starting/restarting invokes the standard build step and loads only that completed generation. Failure never falls back to a cached plugin. This does not claim an arbitrary mutable build graph was compiled from an atomic source snapshot.
11. **Predictable playback.** Resume retains the session without building or calling start again. Build & Restart explicitly resets simulation. Stop destroys the whole session.
12. **Trusted native execution.** Opening a project does not compile/load game code. Explicit Play/Build & Restart permits execution. ABI validation cannot sandbox native code or recover from its crash.

### User-visible behavior

| Action | Behavior |
|---|---|
| Open | read authoring data; existing zimp asset cooking may run |
| Build | compile/validate and publish copied schemas without changing playback |
| Play from stopped | build and start a fresh session from current committed authoring data |
| Pause | suspend simulation; retain world/state |
| Resume | continue the same session and code |
| Build & Restart | build while retaining the old session; replace only after successful startup |
| Stop | invalidate pending play intent and destroy the play session |
| Optional Auto Restart | after explicit enablement, source edits request Build & Restart |
| Optional future Reload State | preserve simulation after snapshot/migration guarantees exist |

Authoring remains usable during a stopped build. In the first version, show the authoring inspector read-only while playing/paused. Do not save gameplay state into the document. The paused viewport can use an independent editor camera.

### Efficient baseline

Keep the existing archetype ECS and host-side typed renderer. Resolve IDs once per instance, validate/copy metadata at installation, visit contiguous columns, cross the ABI per chunk, and reuse query scratch storage. Require zero query allocations after warm-up.

Structural buffers retain bounded capacity. Request assets where references are consumed; avoid scanning every component write for UUIDs. Add an explicit camera/view input to the current renderer. Culling, instancing, asset streaming, and render graphs stay in their existing plans.

One sequential update can call ordinary Zig systems in order. Add scheduling, cached query plans, or parallel execution only after representative measurements demonstrate a need.

## Implementation checklist

Filenames are retained for existing references; dependency order governs execution.

| Order | Plan | Required result |
|---:|---|---|
| 0 | [Document ownership prerequisite](00-prerequisite-editor-scene-document-workflow.md) | independent authoring, unavailable schemas, owned snapshot |
| 1 | [01 — SDK-owned ABI](01-game-api-package.md) | declarations and C/Zig contract fixture |
| 2 | [02 — Dynamic world adapter](02-dynamic-world.md) | runtime-ID queries, copied codecs, command barrier |
| 3 | [03 — Host services](03-runtime-abi-host.md) | callback guards, input, diagnostics |
| 4 | [04 — Module loading](04-game-module-and-loaders.md) | dynamic/static validation and ownership |
| 5 | [06 — SDK and sandbox](06-game-package.md) | real game package and generated entry |
| 6 | [05 — Runtime sessions](05-runtime-host.md) | non-generic host and disposable world |
| 7 | [07 — Editor integration](07-editor-plugin-loading.md) | actions, console, session ownership |
| 8 | [10 — Build on Play](10-build-game-on-play.md) | asynchronous build and artifact handoff |
| 9 | [09 — Player](09-player.md) | shared lifecycle in a portable distribution |
| optional | [08 — Reload](08-hot-reload.md) | restart automation; state preservation only if needed |

Plans 07 and 10 form one integration milestone. Preserve compile-safe intermediate slices. Remove the compiled-in sample only after its SDK replacement works. The existing zcs baseline is documented in [AUDIT.md](AUDIT.md).

## Test plan

- Preserve existing host, editor, codec, renderer, and input regressions.
- Run a real fixture game through dynamic and static entry points; fake tables alone do not test symbol visibility or code lifetime.
- Test malformed descriptors, nested queries, command failure, failed candidate start, Stop/project switch during build, and repeated replacement.
- Exercise unsaved inspector edits, missing schemas/assets, no camera, and no default scene.
- Measure typed-host versus SDK updates at 1k/10k/100k entities and varied archetype counts. Record CPU, allocations, and ABI calls; no performance results are claimed here.
- Run native loading tests on Linux, macOS, and Windows, matching editor CI. Zig 0.16's current `std.DynLib` needs a Windows adapter; see plan 04.

## Acceptance criteria

- [ ] Open without a plugin and retain unavailable component data.
- [ ] The next successful Play sees unsaved sandbox component edits.
- [ ] New game components appear in Inspector after a build without host recompilation.
- [ ] Compile/load/start failure never starts an old artifact for that request.
- [ ] Stop removes all gameplay entities/state and preserves authoring.
- [ ] Resume continues the same world without building.
- [ ] Chunk queries resolve types once and cannot access editor storage through the supported API.
- [ ] The player runs without editor, zGUI, sources, or Zig installed.
- [ ] Repeated start/stop/replacement releases worlds, instances, descriptors, and obsolete code.
- [ ] Required milestones pass before optional state-preserving reload starts.

## Risks and rollout

Breaking ABI revisions are acceptable before external compatibility is promised; mismatches fail early with a rebuild message. Keep project/scene UUIDs and field numbers. Introduce manifest v2 only for optional game configuration.

Keep the restart path even if state migration is added. Large scene construction may still hitch; measure it separately from compiler time. If necessary, make host-owned construction incremental at entity-batch boundaries. Do not run graphics or game callbacks on the build worker.

## Developer handoff notes

Read the audit, then the relevant plan. Existing paths are evidence; **new** paths are proposed additions. Examples marked `pseudocode` specify behavior, not existing APIs. This review changes documentation only.
