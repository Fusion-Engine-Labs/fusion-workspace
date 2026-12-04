# Architecture audit — 2026-09-11

## Scope and verification

Reviewed every project directory in this workspace, the complete previous dynamic-game plan set, and relevant entry points, build graphs, scene/editing code, ECS integration, assets, renderer, and UI. Also inspected the runtime's exact cached zcs dependency and the installed Zig 0.16.0 standard-library implementations.

The workspace and `docs/` are not usable Git repositories. Five code repositories were clean at the start; `sandbox-game/` had existing asset/scene and project-manifest changes. `example-game/` has no independent Git repository. This review preserves those changes and edits documentation only.

| Directory | Observed revision | Relevant state |
|---|---|---|
| `fusion-runtime/` | `d9a0ff2` | generic runtime/application; byte ECS; typed scene codecs; async asset manager |
| `fusion-editor/` | `769ce63` | SceneController, scene editing, component inspector, asset picker; compiled-in game |
| `zimp/` | `6a9b88b` | UUID/project/scene formats, scene cloning and validation, cooking/watch infrastructure |
| `zGUI/` | `0bd7ac5` | retained UI, virtual list, selection, inspector inputs, native menu integration |
| `ray/` | `24fcbdf` | independent ray tracer; zGUI consumer; not a Fusion runtime |
| `sandbox-game/` | `04dd45d`, dirty | current Fusion manifest and scenes; no game code package |
| `example-game/` | not versioned separately | legacy `.fusion/zephyr.proj` naming and `.zephyr` paths; no game package |

Commands run successfully with Zig 0.16.0 on this Linux host:

| Working directory | Command | Result |
|---|---|---|
| `fusion-runtime` | `zig build test` | passed |
| `fusion-editor` | `zig build check test` | passed |
| `zimp` | `zig build test` | passed |
| `zGUI` | `zig build test` | passed |
| `ray` | `zig build` | passed |

These are baseline checks from the start of the review. A concurrent user change later appeared in `fusion-runtime/src/assets/asset_manager.zig`; it was inspected for architectural impact and left untouched. The baseline results do not certify that subsequent edit. The proposed dynamic architecture is not implemented or tested. No GUI session or macOS/Windows runtime test was performed.

### Resolved dependencies matter

`fusion-editor/build.zig.zon` uses sibling runtime, but pins zGUI. Runtime pins zcs at `1d4701563b9dea5aa35d1048445cc8d7c7d1b16f` and zimp at `80b76da76d836e4eb347cb22424e061ab45196a3`. Ray pins another zGUI revision, `3556f7f4a75ca9b050fc0c5077ec900144b6a3d0`.

The pinned zcs sources were read from the cached package archive `zcs-0.0.0-ypv9mzQrAQAzqv3TrRF-PFxJve01bMrroZt5XtixxtfT`. There is no `zcs/` checkout here. The runtime-pinned zimp commit is not an object in the local zimp repository, so no equivalence with local HEAD is assumed.

Implementation must update consumer pins after upstream changes. Testing a local dependency alone does not prove the editor uses it.

## Findings and resulting decisions

### 1. Authoring edits can partially succeed and fail to become dirty

Evidence: `fusion-editor/src/editor/scene_mutation.zig:applySetField` writes the document value before `LoadedScene.setField`; `applyAddComponent` appends before runtime attachment. `scene_controller.zig:commitSceneMutation` sets dirty/revision only after `mutation.apply` succeeds.

Impact: a missing schema, rejected asset, or allocation failure can leave authored data changed while the caller sees an error and dirty/revision remain unchanged.

Decision: separate document validation/commit from projection. Prepare fallible document work before commit. A projection failure is an accepted edit with an unavailable/stale projection, not a falsely rejected document edit. See [prerequisite](00-prerequisite-editor-scene-document-workflow.md).

### 2. Play and Stop share the authoring world

Evidence: `SceneController.executeTransition` switches cameras and calls `world.resetActiveScene`. `SceneRuntimeInstance.reset` iterates only `scene_to_runtime`.

Impact: gameplay-created entities outside the scene maps survive reset; gameplay and authoring ownership are ambiguous.

Decision: fresh play world and private game instance per session; dispose of both on Stop. Keep the editor camera outside the play world. See [plan 05](05-runtime-host.md).

### 3. Existing scene/editor work was incorrectly described as missing

Evidence: `scene_controller.zig`, `scene_mutation.zig`, `ui/scene.zig`, `ui/inspector.zig`, and `ui/components/asset_picker.zig` are implemented. Inspector has `addUnknownComponent`. `zimp.SceneDocument.clone` already deep-copies scene data.

Decision: preserve these APIs/UI where useful and refactor ownership. Do not rebuild scene panels or introduce a competing editor framework. Console remains a shell and needs a diagnostic model.

### 4. The ECS itself does not need replacement

Evidence in pinned zcs: `World.register/add/get/has/remove` work with runtime IDs/bytes; `Registry.register` assigns contiguous ordinals; `QueryIterator(comptime spec)` visits chunks; archetypes already cache transitions. Chunk data is 16 KiB, aligned to 64 bytes. No registry replacement/unregister operation exists.

Decision: add a small runtime-ID query primitive upstream, expose it through a runtime adapter, and retain typed host systems. Do not invent sparse component ranges, another ECS, or native serialization.

### 5. Deferred command failure needs an explicit policy

Evidence in pinned `CommandBuffer.flush`: commands and arena are cleared only after every command succeeds. An error exits early, leaving the already-applied prefix queued. `CommandBuffer.spawn` creates an entity before appending the spawn record.

Impact: retrying a failed flush can replay mutations; append failure can leave an unreported entity. Existing happy-path tests do not establish failure atomicity.

Decision: reset pending storage even on error, unwind failed reservations, preserve FIFO order, and fault/discard a damaged play session. Do not promise rollback of direct component writes. See [plan 02](02-dynamic-world.md).

### 6. Previous query validation added costs without providing the claimed safety

The prior plans allowed several simultaneous queries without specifying cross-query read/write conflict detection. Their staged-copy mode could overwrite overlapping writes, assumed 16-byte storage for potentially 64-byte-aligned components, and could not generally detect writes through read-only pointers merely by poisoning memory.

Decision: one synchronous chunk visitor query at a time. Reject nested queries and point access while borrowing. Use direct columns in every mode with debug assertions. This removes query slots, leaked-query cleanup, staging copies, and debug/release semantic divergence.

### 7. Live-world code replacement had an irreversible failure boundary

The prior reload plan destroyed the old instance before starting the replacement against the same world. It acknowledged that old teardown or failed startup could mutate that world irreversibly.

Decision: the required reload feature creates an isolated new session from authoring data. Preserve-state reload is explicitly optional and must use complete isolated reconstruction. Never advertise best-effort recreation as transactional rollback. See [plan 08](08-hot-reload.md).

### 8. Schema hashing was coupled to an unrelated feature

Evidence: `zimp/src/scene/schema_descriptor.zig:schemaHash` uses a persistence-oriented aggregate, declaration order, and native integer bytes. It contains no native component offsets/alignment. Scene validation is structural and does not need a matching live catalog.

Decision: keep existing hash semantics for existing files. Compare complete native descriptors when binding typed access. Match persisted fields by UUID/number/kind. A future portable schema-fingerprint change needs its own versioned migration; it is not a plugin prerequisite.

### 9. Asset handling should not be hidden in every write

Evidence: `SceneRuntimeInstance.registerFieldAssetId` requests assets at scene attachment/field edit, and currently rejects zero. Renderer `gatherDrawItems` looks up assets but does not request a newly referenced mesh itself. ABI query writes would bypass scene mutation hooks.

Decision: consumers request referenced assets through deduplicated AssetManager operations. Rendering validates/resolves its own mesh/material references. Dynamic game fields do not all trigger asset loads. Zero asset reference means unset in authoring/component storage; required identities remain nonzero. Coordinate with the asset plans, without adding a generic per-write scanner.

### 10. “Latest stable source” was stronger than the implementation could prove

The previous digest scanned Zig files inside the package but omitted arbitrary build-script inputs, embed files, C sources, external local dependencies, and changes between observation and compilation. A watcher epoch does not turn a mutable source tree into a snapshot.

Decision: guarantee a new build invocation and the exact artifact returned by that invocation. Let Zig determine build dependencies. Optional watcher events can coalesce/retry observed changes. Reserve immutable-input guarantees for a future snapshot/hermetic build feature. See [plan 10](10-build-game-on-play.md).

### 11. Pause/resume and restart were conflated

The prior plan rebuilt on Play from paused and could reset the simulation. This makes a routine resume dependent on compilation and changes state unexpectedly.

Decision: Resume keeps code/state; Build & Restart explicitly selects new code and resets. Show pending build independently from playback.

### 12. Platform and process assumptions need executable checks

Installed Zig 0.16.0 `lib/std/dynamic_library.zig:DynLib.InnerType` supports Linux and several POSIX systems, but its fallback rejects Windows. Linux behavior depends on libc/link mode. Editor CI already includes Linux, macOS, and Windows.

Installed `lib/std/process.zig:run` drains both streams and later calls `child.wait`; its timeout is used for pipe reads, not a general deadline on every process operation. It must not be described as portable bounded process-tree cancellation.

Decision: a platform loader adapter including Windows, and a single asynchronous build owner with explicit request invalidation and shutdown/join ownership. Test the native implementations; do not infer support from a C ABI alone.

### 13. Empty projects and project switching need ownership fixes

Evidence: `actions/root.zig:createProject` creates directories/manifest but no default scene or code package. `ProjectState.init` starts asset watching and waits for initial cook, so the old claim that the editor necessarily opens without an asset manifest was incomplete. `Application.run` loads a default scene unconditionally. `SceneController.rebind` resets pointers/camera/selection but leaves `active_scene` metadata.

Decision: support an empty authoring scene, preserve initial-cook integration, scaffold a complete new project, and rebuild scene/document/session ownership on project switch. Invalidate build results by project epoch as well as request ID.

## Complexity removed

- Three new repositories become one SDK plus a runtime player module.
- Query handles/staging become a lexical visitor.
- Mutable catalog replacement becomes immutable module/world catalogs.
- Mandatory game-state serialization and exact ECS restoration leave the first delivery.
- Runtime state uses ordinary private Zig memory with one cleanup owner.
- Table-prefix hashes and duplicated canonical schema hash algorithms leave the ABI.
- Per-write asset scanning and custom source-dependency hashing are removed.
- Playback and build intent are independent states.

These are design choices for the inspected codebase, not universal engine rules. The extension points and their prerequisites are retained in the individual plans.

## Reference boundary

Zig's `extern struct` follows the target C layout; this does not imply a portable disk format or compatibility between different targets. [Zig 0.16 language reference](https://ziglang.org/documentation/0.16.0/#extern-struct).

The stronger loader/process conclusions above come from the installed version's source, not assumptions about newer stdlib releases.
