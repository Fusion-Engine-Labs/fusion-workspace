# Release unused assets and reload changed content safely

## Goal

Leaving a scene releases its unused CPU/GPU assets. A successful cook can update loaded meshes, textures, materials, and shaders without restarting the runtime. Failed or obsolete reloads preserve the last working resource generation and report an actionable error.

## Current-state findings

Paths are relative to `fusion-runtime/` unless prefixed with a sibling repository.

- `src/assets/asset_manager.zig:AssetRecord/get` stores one published asset pointer per durable ID. Pointers currently remain valid until manager teardown.
- Registration deduplicates through `assets` and `asset_keys`; there is no acquire/release scope, unload, or retry API.
- The manager now has an intrusive FIFO completion queue, `PumpBudget`, and `pumpWithBudget`. GPU finalization runs on the owner thread, with limits checked between records.
- `finalizeMesh`, `materialPipelineReady`, and `materialTexturesReady` discover dependency IDs while finalizing. Dependency edges are not stored as ownership relationships.
- `graphics_pipelines` and `sampler_cache` live until manager teardown. Materials contain pipeline handles and resolved texture views/uniform locations.
- `src/assets/manifest.zig:Entry` retains `content_hash`; the manifest is loaded only at initialization.
- `src/project/project.zig:watchAssets` starts zimp's watcher with an empty callback. `../zimp/src/watcher/handle.zig:start` accepts a callback, and `../zimp/src/watcher/watcher.zig:Callback` reports cook results.
- `../fusion-editor/src/editor/project_state.zig` owns the watcher. `src/graphics/render_submission.zig:DrawItem` borrows mesh-part and material pointers during a render call.

## Proposed design

Assumption: implement scene-scoped ownership from plan 04 first. Keep durable `AssetId` identity separate from a runtime resource generation.

Introduce explicit scope leases and dependency edges. A scene holds root leases; assets hold leases on their dependencies. Builtins are pinned. Retire resources only after all leases and in-flight frame uses are gone. Start with explicit release and unused-resource collection, not automatic LRU eviction.

Reload into a candidate generation alongside the published generation. Refresh the manifest as an owned snapshot, compare hashes/kinds/paths, propagate invalidation through reverse dependencies, and prepare a coherent replacement group. Commit the group at a frame boundary only when all required resources are ready. A failed candidate never replaces its published counterpart.

A watcher callback only increments an atomic refresh request counter; it performs no GPU calls and retains no runtime object that can outlive shutdown. The owner thread consumes requests. The runtime also exposes manual refresh so packaged applications need not run a watcher.

## Implementation checklist

### 1. Define lease and generation contracts

- [ ] **Location:** new `src/assets/asset_scope.zig`; `src/assets/asset_manager.zig:AssetRecord`; `src/root.zig`.
- [ ] **Change/why:** add explicit acquire/release ownership and per-ID published/candidate generation state without changing durable IDs.
- [ ] **Details:** duplicate acquisitions within one scope are idempotent unless an explicitly counted lease is requested. An unknown or mismatched asset kind fails before mutating ownership. Document raw `get` pointers as frame-borrowed once unloading is enabled.
- [ ] **Verify:** two scopes sharing a texture retain one loaded texture until the second scope releases it.

### 2. Connect roots to scenes and persistent services

- [ ] **Location:** `src/scene/runtime_instance.zig:registerFieldAssetId/setField/removeField`; plan 04's `src/scene/scope.zig`.
- [ ] **Change/why:** acquire new root references before committing a component/field change, then release replaced references after success.
- [ ] **Details:** include default restoration, component removal, scene reset, candidate rollback, and gameplay acquisitions. Give builtins and editor previews explicit persistent scopes.
- [ ] **Verify:** a failed field change preserves its old asset lease; switching scenes releases only that scene's roots.

### 3. Record forward and reverse dependencies

- [ ] **Location:** `src/assets/asset_manager.zig:requestMeshMaterials/materialTexturesReady/materialPipelineReady`.
- [ ] **Change/why:** record mesh → material and material → shader/texture edges so sharing, destruction order, and reload propagation are explicit.
- [ ] **Details:** candidate generations own a distinct edge set until commit. Deduplicate edges, reject dependency cycles, and unwind all candidate leases on error. Pipeline cache entries also own their shader-generation dependencies.
- [ ] **Verify:** shared dependencies survive one parent unload, and a texture edit invalidates all dependent published materials.

### 4. Add deferred retirement

- [ ] **Location:** `src/assets/asset_manager.zig:deinit/pumpWithBudget`; `src/core/runtime.zig:render/update`.
- [ ] **Change/why:** collect zero-lease assets into a retirement queue at a defined boundary after frame borrows are released.
- [ ] **Details:** queued/background jobs pin records; a release marks them unwanted rather than freeing their intrusive queue nodes. GPU destruction stays on the render thread. Destroy materials/meshes before the dependencies they reference. Preserve the current budgeted completion queue.
- [ ] **Verify:** release during background loading cannot produce a stale queue link or destroy a resource borrowed by an active render call.

### 5. Make caches generation-aware

- [ ] **Location:** `src/assets/asset_manager.zig:graphics_pipelines/makeGraphicsPipelineKey`; `src/assets/sampler_cache.zig`; `src/graphics/material.zig`.
- [ ] **Change/why:** include shader generation/content identity in pipeline keys and reference-count cache entries so reload does not return an old shader program.
- [ ] **Details:** rebuild material uniform locations and texture views against each new pipeline/resource generation. Sampler sharing may remain descriptor-based, but cache lifetime must become explicit. Remove owned keys when entries retire.
- [ ] **Verify:** editing a shader with unchanged paths produces a new pipeline and refreshed locations; stale handles are never rebound.

### 6. Refresh the manifest transactionally

- [ ] **Location:** `src/assets/manifest.zig`; `src/assets/asset_manager.zig`.
- [ ] **Change/why:** load a candidate manifest, validate it completely, and diff IDs, hashes, kinds, and paths before publishing it.
- [ ] **Details:** keep old snapshot strings alive while jobs refer to them. Added IDs become discoverable; changed IDs schedule reload; removed referenced IDs report unavailable source while retaining their last working version until release. A kind change under one ID is an explicit error.
- [ ] **Verify:** corrupt/partial manifests preserve the current lookup table and loaded assets; same-ID path changes resolve through the new snapshot only after validation.

### 7. Build and publish replacement groups

- [ ] **Location:** `src/assets/asset_manager.zig:processLoad/finalizeRecord/pumpWithBudget`; new `src/assets/reload.zig` if orchestration outgrows the manager.
- [ ] **Change/why:** tag each job/result with a requested generation and stage replacements without overwriting live pointers.
- [ ] **Details:** coalesce repeated requests to the latest generation, discard obsolete completions safely, and wait for the affected dependency closure before commit. Finalize within the existing frame budget. Keep reload failure separate from availability of a working generation; expose both states.
- [ ] **Example:** proposed state model, not an existing API:

```zig
const GenerationState = struct {
    published_generation: u64,
    requested_generation: u64,
    reload_error: ?anyerror,
    // Published resources stay usable while candidate jobs run.
};
```

- [ ] **Verify:** rapid A → B → C edits can never publish B after C; failure in one dependent material leaves the old group usable.

### 8. Wire cook notifications without cross-thread graphics work

- [ ] **Location:** `src/project/project.zig:watchAssets`; `../fusion-editor/src/editor/project_state.zig`; `src/core/runtime.zig:update`.
- [ ] **Change/why:** add a callback-capable wrapper while preserving the existing watcher convenience API, then request a refresh only after a successful cook.
- [ ] **Details:** use the pinned zimp callback type/signature, not only the sibling checkout's version. Stop/join the watcher before destroying its notification target. Failures go to existing logging; manual refresh remains available without a watcher.
- [ ] **Verify:** editing a source shader triggers one coalesced owner-thread refresh; closing the project during cooking never calls freed state.

### 9. Expose lifetime/reload diagnostics

- [ ] **Location:** `src/assets/asset_manager.zig:PumpStats`; `src/graphics/debug_stats.zig` or a dedicated asset-stats type; `README.md`.
- [ ] **Change/why:** expose live generations, root/dependency lease counts, pending reloads, retirement backlog, and last reload failures.
- [ ] **Details:** count actual GPU allocations where sizes are known; label estimates. Keep diagnostic reads synchronized and callbacks owner-thread safe.
- [ ] **Verify:** repeated scene transitions settle at a stable live-resource count and no monotonically growing cache-key count.

### 10. Test generations with a recording device

- [ ] **Location:** new `src/graphics/testing_device.zig`; asset-manager tests; `src/graphics/rhi/device.zig:VTable`.
- [ ] **Change/why:** use a test device implementing the real RHI vtable to record creation/destruction and inject finalization failures without a GL context.
- [ ] **Example:** pseudocode regression scenario using the proposed APIs:

```text
acquire scene_A -> mesh -> material -> texture(version_1)
acquire scene_B -> same_texture
request texture(version_2); force material finalization failure
expect render lookup still returns version_1; reload error is observable
retry successfully; finish frame; expect version_2 published atomically
release scene_A; expect shared texture alive
release scene_B; drain retirement; expect balanced create/destroy counts
```

- [ ] **Verify:** destruction order and stale-generation rejection are asserted, not merely cache sizes.

## Test plan

- [ ] Unit: lease deduplication, dependency cycles, same-ID path changes, corrupt manifests, and missing IDs.
- [ ] Failure: load/compile/upload errors preserve the previous working generation and release candidate resources.
- [ ] Concurrency: reload while loading, release before completion, rapid edit coalescing, and shutdown during callbacks.
- [ ] Integration: texture/shader/material changes update the existing editor viewport without reopening the project.
- [ ] Lifetime: repeated scene transitions converge to baseline resources, excluding explicitly pinned builtins/previews.

## Acceptance criteria

- [ ] Shared assets unload only after their last owner releases them.
- [ ] GPU resources and borrowed pointers are retired at documented frame boundaries.
- [ ] Reload preserves durable IDs and cannot publish obsolete work.
- [ ] Failed reloads preserve usable published content and expose their error.
- [ ] Cooking remains in zimp; the runtime owns consumption, generations, and GPU lifetime.

## Risks and rollout

- `get` currently promises deinit-long lifetime by behavior — migrate long-lived consumers to IDs/leases before enabling retirement.
- Old and candidate resources coexist during reload — report peak memory and cancel superseded candidates.
- GPU command lifetime is backend-dependent — the current OpenGL backend can rely on its deletion semantics, but keep the RHI retirement boundary explicit for future backends.
- File watching alone does not guarantee an immutable asset snapshot — verify committed-manifest/cooked-file publication ordering and retry inconsistent reads before replacing working content.
- No durable-ID or scene-format migration is needed for the initial runtime lease API.

## Developer handoff notes

Implement plan 04 ownership first. Validate with `zig build test --summary all`, the recording-device regressions, and the editor's `zig build check`/`zig build test`. Keep explicit manual refresh and scope release usable independently before enabling watcher-driven reload by default.
