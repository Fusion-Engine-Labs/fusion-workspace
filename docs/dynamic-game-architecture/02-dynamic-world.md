# 02 — Adapt the existing dynamic world

## Goal

Let game code query and mutate the existing zcs storage efficiently, while runtime owns component registration, scene translation, and command failure behavior.

Depends on [plan 01](01-game-api-package.md). The authoring prerequisite and this plan can develop independently until editor integration.

## Current-state findings

In runtime-pinned zcs `1d47015`:

- `World.register/add/get/has/remove` already operate on runtime component IDs and bytes.
- `QueryIterator(comptime spec)` is the only query builder.
- `Registry.register` assigns contiguous IDs; there is no replacement/unregister operation.
- `CommandBuffer.flush` leaves its queue intact if a command errors; `spawn` can allocate before a failing append.
- `World.add/remove` silently ignore dead entities.
- Chunks are 16 KiB with 64-byte alignment; an oversized combination returns `ArchetypeRowTooLarge`.

Runtime `ComponentCodec` contains typed callbacks without a dynamic descriptor context. `SchemaRegistry` stores codecs by value in a growing hash map. Never keep its value pointers across registration.

There is no local zcs checkout. Paths below in `zcs/` refer to proposed upstream changes, not existing workspace files.

## Proposed design

One immutable catalog per world, with UUID lookup and compact zcs IDs. Host engine types register through typed zcs methods; custom game types register through bytes. The play world contains only engine/game storage. Editor-only types are in the separate edit world.

Descriptors have host ownership. Native layouts are compared during `component_resolve`; scene translation uses numbered fields. No live registry replacement, numeric ID reservation, or separate hash-based compatibility system.

Queries use one reusable runtime-ID iterator and synchronous visitors. Structural commands always wait until the enclosing game callback ends.

## Implementation checklist

### 1. Add a runtime-ID query primitive upstream

- [ ] **Location:** `zcs/src/query.zig`, `world.zig`, `root.zig`.
- [ ] **Change:** Add RuntimeQuerySpec/RuntimeQueryIterator using read/write/with/without IDs. Share matching/column preparation with typed traversal.
- [ ] **Details:** Borrow spec lists for the synchronous call; use caller-owned scratch storage. Distinct const/mutable columns; prepare once per matched archetype. Tags are filter-only. Require at least one positive term in ABI v1, since componentless entities have no query archetype.
- [ ] **Why:** Keep storage internals inside zcs and avoid per-query allocation.
- [ ] **Verify:** Match typed-query results across multiple chunks/archetypes, exclusions, tags, empty matches, and write change ticks.

### 2. Make command cleanup reliable

- [ ] **Location:** `zcs/src/command_buffer.zig:spawn/flush`.
- [ ] **Change:** Unwind an entity reservation if append fails. Always clear commands/reset the arena when flush exits, including errors; expose a discard path for unexecuted work.
- [ ] **Details:** Preserve FIFO execution. Report the failing command/index through the host adapter. A flush may have applied a prefix; callers must not retry it.
- [ ] **Verify:** Fail allocation during queue append and midway through flush. No leaked reservation, queued replay, or second execution of the applied prefix.

Proposed behavioral fixture:

```pseudocode
queue = [add(A), add(B), despawn(C)]
inject failure applying add(B)
flush() fails
assert queue.empty
assert second_flush() applies nothing
assert session.faulted
```

### 3. Build an immutable catalog

- [ ] **Location:** **new** `fusion-runtime/src/host/component_catalog.zig`; `ecs/world.zig:init`.
- [ ] **Change:** Validate all descriptors, then construct a fresh registry/world and catalog. Store entries in a finalized array plus UUID index; build pointer-bearing codecs only after the array is stable.
- [ ] **Details:** Deep-copy names, fields, enum metadata and defaults. Register engine ABI aliases with `registerType`, custom types with `register`. Use UUID-derived internal zcs names for custom registration so display renames do not create identity conflicts. Human names are diagnostic metadata.
- [ ] **Why:** Avoid two mutable catalogs, per-entry heap objects, metadata rollback, and pointers into growing hash maps.
- [ ] **Verify:** Registration failure destroys the candidate world. IDs stay compact and UUID lookup is unaffected by descriptor order.

### 4. Validate and cache game bindings

- [ ] **Location:** **new** `host/abi_world.zig:componentResolve`; SDK binding initialization in plan 06.
- [ ] **Change:** Compare complete expected storage descriptors once; return the local ID only for engine/custom game components visible to this session.
- [ ] **Details:** Reject mismatched offsets even if sizes match. Compare field numbers/kinds/transient semantics and enum/asset metadata; ignore names/order. Never register types during update.
- [ ] **Verify:** Game cannot resolve an editor component; each SDK type resolves once per session; creating another world does not reuse the old binding cache.

### 5. Add a dynamic codec through the existing codec abstraction

- [ ] **Location:** `scene/component_codec.zig`, `scene/schema_registry.zig`; **new** `scene/dynamic_codec.zig`.
- [ ] **Change:** Add a host context to codec dispatch or a typed/dynamic tagged implementation. Route dynamic operations through host-compiled functions and immutable catalog entries.
- [ ] **Details:** Convert to zimp ComponentSchema for the existing Inspector. Engine ABI aliases can use the same descriptor-driven codec; retain typed codecs for host-only editor types. Never store plugin callbacks in registry/scene code.
- [ ] **Verify:** Overwrite/unload descriptor source memory, then inspect/instantiate from copied metadata successfully.

### 6. Specify field translation and load policy

- [ ] **Location:** `dynamic_codec.zig`, `derive_schema.zig`, `scene/runtime_instance.zig`.
- [ ] **Change:** Initialize whole components from defaults, then overlay compatible recognized fields by number. Convert UUIDs explicitly; never alias zimp's nominal ID wrappers as ABI storage.
- [ ] **Details:** Missing fields default; unknown old fields are ignored in projection and preserved in the document. Wrong kind/unsupported newer component version produces an authoring diagnostic and blocks play for that component. Accept same/older compatible versions; version alone never authorizes reinterpretation. Dynamic strings/unsupported kinds reject descriptor installation.
- [ ] **Verify:** Rename/reorder fields without data loss; add defaults; reject kind mismatch in play; preserve removed/unknown fields on authoring save.

### 7. Implement checked point access

- [ ] **Location:** `host/abi_world.zig`.
- [ ] **Change:** Validate session phase, allowed component, entity liveness and exact byte size before using zcs. Strict write requires existing membership; use `World.add` only after this check so it updates/stamps without changing archetype.
- [ ] **Details:** Read/write copy bytes; no random-access pointers escape. Use `EntityID.toRaw/fromRaw`; zero is nil. Handles have session scope, not global identity. Convert entity chunk columns only after size/alignment/raw-value assertions; otherwise copy that column into scratch.
- [ ] **Verify:** Dead/stale handles do not silently succeed; unaligned caller byte buffers work via copies; strict write never creates a component.

### 8. Implement lexical queries

- [ ] **Location:** `host/abi_world.zig:queryEach`.
- [ ] **Change:** Validate all terms and acquire one session borrow, invoke per-chunk visitors, and release on every exit.
- [ ] **Details:** Reject duplicates/overlap across access/filter sets, unknown IDs, tags in data columns, excessive terms, and nested queries. Column order matches request order. Visitor stop returns overall success; visitor failure propagates its diagnostic. Writes stamp change ticks. Point access cannot alias a live visitor.
- [ ] **Why:** One borrow rule and one storage path in debug/release.
- [ ] **Verify:** A visitor error leaves no borrow active. Queued operations are invisible to later queries in the same update and become visible after callback success.

### 9. Define structural command semantics

- [ ] **Location:** `host/abi_world.zig`; session invocation in plan 03.
- [ ] **Change:** Queue all structural changes, even outside queries. Copy payloads immediately. Reserve spawn handles without adding component rows; maintain pending-reservation/deletion bookkeeping.
- [ ] **Details:** A reserved handle may be used by later commands but not point reads/queries until commit. `entity_alive` reports committed state. Upsert/add and remove apply in FIFO order. Reject commands after a queued despawn; absent-component remove is idempotent. Active-camera changes use the same queue and validate at application time.
- [ ] **Failure:** On callback failure discard queued operations and release pending reservations. On flush failure discard the remainder and fault the session; dispose it on Stop/restart. Direct column writes are not rolled back.
- [ ] **Verify:** Spawn/add/remove ordering, spawned-then-despawned entities, stack payload lifetime, failed reserve/append, and exactly one flush per successful callback.

### 10. Request assets at consumption

- [ ] **Location:** `graphics/renderer.zig:gatherDrawItems`, `assets/asset_manager.zig`, `scene/runtime_instance.zig:registerFieldAssetId`.
- [ ] **Change:** Ensure newly assigned mesh/material references are requested by their consumers through deduplicated AssetManager operations. Expose explicit `asset_request` for gameplay prefetch.
- [ ] **Details:** Zero reference means unset; skip/show fallback as appropriate. Wrong-kind/missing assets report bounded diagnostics. Do not fail an authoring command for an unavailable asset or scan arbitrary query writes for asset UUIDs. Reuse one requested set/state cache to avoid repeated work and log spam.
- [ ] **Verify:** A game changes MeshRender by direct query; its new mesh loads/renders. An unused custom asset field causes no load. Zero and missing references leave the editor usable.

### 11. Integrate scene identity and camera services

- [ ] **Location:** `scene/runtime_instance.zig:resolve`, `scene/camera.zig`, `host/abi_world.zig`.
- [ ] **Change:** Resolve scene UUIDs through existing maps and check liveness. Validate the chosen camera has Transform/Camera when queued changes commit.
- [ ] **Details:** Remove stale scene mappings on game despawn, or make lookup return not_found after the liveness check. Instantiate entity identities/maps before any future reference-resolution pass.
- [ ] **Verify:** A despawned scene entity cannot resolve to a recycled slot; invalid cameras fail without replacing the prior valid camera.

## Test plan

Headless tests need no window/GPU initialization; linking host dependencies is acceptable. Add a narrow host-side asset-request sink at scene instantiation where a fake is needed, rather than passing undefined AssetManager pointers into paths that may use them.

Benchmark equivalent typed and ABI chunk updates at 1k/10k/100k entities and 1/32/256 archetypes. Record visits, allocations, iteration and flush CPU. Target zero steady-state query allocations and per-chunk ABI dispatch. Add cached matching plans only if archetype-scan time is material.

## Acceptance criteria

- [ ] One zcs storage implementation serves typed host systems and dynamic game types.
- [ ] Descriptor-driven editing/scene codecs survive plugin unload.
- [ ] No live registry layout replacement or sparse-ID policy.
- [ ] Query pointers cannot escape through the supported lexical API.
- [ ] Failed command flushes are never replayed.
- [ ] Asset references work for direct game writes without a global field scanner.

## Risks and rollout

Native plugins can violate pointer contracts; assertions are diagnostics, not memory isolation. ECS allocation failure may leave a partially mutated session, so faulting/disposal is intentional.

Implement zcs fixes upstream and update `fusion-runtime/build.zig.zon` to the verified revision/hash. Do not claim a local checkout test proves the runtime consumed it.

## Developer handoff notes

Exact entity restoration, world snapshots, state migration, job scheduling, and cached queries are not part of this milestone. See optional plan 08 for conditions that could justify snapshots later.
