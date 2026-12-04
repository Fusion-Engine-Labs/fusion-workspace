# Give each mesh entity independent material slots and parameters

## Goal

Two entities sharing one cooked mesh can select different materials per slot and change material parameters independently. Base meshes, textures, and shader pipelines remain shared, and switching draws never leaks one instance's values into another.

## Current-state findings

Paths are relative to `fusion-runtime/` unless prefixed with a sibling repository.

- `src/ecs/components.zig:MeshRenderComponent` persists only a mesh `AssetId`.
- `src/graphics/mesh.zig:materialIdForSlot` resolves a cooked material slot to a shared material ID.
- `src/graphics/renderer.zig:gatherDrawItems` uses only that mesh mapping. Its lookup cache is keyed by base material ID.
- `src/graphics/material.zig:Material` owns a cooked source, a pipeline, texture bindings, and resolved parameter locations; `bindResources` uploads shared defaults.
- `renderQueue` skips rebinding when the material pointer matches. This is insufficient when consecutive draws use different parameter instances of the same base material.
- `src/graphics/render_submission.zig:DrawItem` sorts solid/alpha-test draws by pipeline/material/depth and transparent draws by depth first.
- `src/scene/derive_schema.zig` derives scalar/math/reference fields; it does not provide an arbitrary array/map persistence model for per-slot/per-parameter override lists.

## Proposed design

Assumption: v1 provides runtime APIs for arbitrary per-entity slot overrides and typed numeric/vector parameters. General override-list persistence and editor authoring UI are subsequent coordinated work; do not introduce an ad hoc encoded string field into scene documents.

Add an owner-managed `MaterialInstances` store keyed by generational entity ID plus mesh material slot. Each entry can override the material asset and owns a parameter block associated with a base-material generation. Base assets are immutable shared templates. Instances hold IDs/leases rather than permanent raw material pointers.

Resolve the effective material and instance during draw gathering. At submission, bind the base defaults followed by that instance's overrides whenever the effective instance changes. Include instance identity in opaque batching keys, while preserving transparent depth precedence. Restrict v1 parameter overrides to names/types declared in cooked material parameters; use a different material asset to change textures or fixed render state.

## Implementation checklist

### 1. Define instance ownership and lookup

- [ ] **Location:** new `src/graphics/material_instances.zig`; `src/core/runtime.zig`; `src/root.zig`.
- [ ] **Change/why:** provide a runtime-owned store keyed by `{ entity: EntityID, slot: u16 }`, with stable instance handles and explicit destruction.
- [ ] **Details:** generational entity IDs prevent reuse from addressing another entity's overrides. Use the ownership scope from plan 04 to release entries; provide explicit cleanup until that plan lands. Register the store as a stable ECS resource reference for game systems.
- [ ] **Verify:** destroying/reusing an entity cannot inherit its predecessor's material parameters.

### 2. Add effective material resolution

- [ ] **Location:** new `src/graphics/material_instances.zig`; `src/graphics/mesh.zig:materialIdForSlot`.
- [ ] **Change/why:** resolve an entity/slot override first, then the cooked mesh material, preserving all existing scenes by default.
- [ ] **Details:** validate slot bounds when the mesh is available. A mesh change invalidates or explicitly revalidates its slot overrides. Define pending overridden material behavior consistently with existing pending draws; do not silently mutate the mesh's shared material list.
- [ ] **Verify:** one entity changes slot 1 while another entity and slot 0 continue using their cooked assignments.

### 3. Define typed parameter overrides

- [ ] **Location:** new `src/graphics/material_instances.zig`; `src/graphics/material.zig:ParamBinding`.
- [ ] **Change/why:** accept only parameter names declared by the base material and values matching its cooked type, catching mistakes before rendering.
- [ ] **Details:** support existing float/int/bool/vec2/vec3/vec4 parameter kinds. Reject engine-owned transform/camera/UV-decode uniforms. Copy owned names/data at API boundaries; removal restores the base default. Reject missing parameters, wrong types, and non-finite floating values with named errors.
- [ ] **Example:** proposed API use; names below are additions:

```zig
const instance = try runtime.material_instances.acquire(entity, 0, material_id);
try runtime.material_instances.setParameter(instance, "u_base_color", .{
    .vec4 = .{ 1, 0, 0, 1 },
});
```

- [ ] **Verify:** an invalid parameter change leaves the previous override block unchanged.

### 4. Keep templates immutable and bindings reusable

- [ ] **Location:** `src/graphics/material.zig:init/bindResources`; new instance store.
- [ ] **Change/why:** separate binding the base material's resources/defaults from applying an instance's overrides.
- [ ] **Details:** cache resolved override locations per base pipeline generation outside the draw loop. Share mesh/texture/pipeline allocations. Do not modify `source.param_data` on the base asset. Define the base-without-instance path as a distinct binding identity.
- [ ] **Verify:** two differently colored instances share the same base material pointer/pipeline while producing different recorded uniforms.

### 5. Tie asset references to instance lifetime

- [ ] **Location:** new instance store; plan 05's `src/assets/asset_scope.zig`; `src/assets/asset_manager.zig`.
- [ ] **Change/why:** acquire replacement material leases before changing an instance, and release old leases only after the update succeeds.
- [ ] **Details:** if plan 05 has not landed, retain durable IDs and document deinit-long asset lifetime as the temporary behavior. Do not invent reference counts independent of the manager. Slot reset, entity destruction, scene reset, and failed creation must release ownership exactly once.
- [ ] **Verify:** clearing one instance does not unload a material still referenced by another.

### 6. Carry resolved instance identity into draws

- [ ] **Location:** `src/graphics/renderer.zig:gatherDrawItems`; `src/graphics/render_submission.zig:DrawItem`.
- [ ] **Change/why:** gather the effective material, instance handle/revision, and pipeline before sorting.
- [ ] **Details:** the existing material-ID lookup cache may still cache the shared base, but it must not cache entity-specific overrides under that same key. Resolve each mesh slot consistently across all parts using it. Borrow resolved instance data only for the render invocation.
- [ ] **Verify:** neighboring entities using the same base ID cannot accidentally reuse the first entity's override block.

### 7. Extend sorting without breaking transparency

- [ ] **Location:** `src/graphics/render_submission.zig:DrawItem.lessThan`.
- [ ] **Change/why:** add stable instance identity after pipeline/base-material keys for opaque batching.
- [ ] **Details:** retain phase ordering. Transparent draws stay back-to-front before material/instance tie-breakers. Use a stable instance sort key rather than pointer addresses; include a default-instance identity.
- [ ] **Verify:** existing opaque/transparent sort tests pass with new identity cases, including equal depths and same-base different instances.

### 8. Bind complete effective state on instance transitions

- [ ] **Location:** `src/graphics/renderer.zig:renderQueue`; `src/graphics/material.zig:bindResources`.
- [ ] **Change/why:** replace the material-pointer-only binding cache with effective base-generation/instance/revision identity.
- [ ] **Details:** when identity changes, establish base defaults and then apply all overrides. Reapply defaults when switching to a plain base material. Pipeline changes invalidate locations and all binding caches. Changes queued during update become visible on the next render invocation.
- [ ] **Verify:** the sequence red instance → blue instance → unmodified base records red, blue, and base-default values in that order.

### 9. Revalidate instances on material reload

- [ ] **Location:** new instance store; plan 05 reload commit notifications; `src/core/runtime.zig:update`.
- [ ] **Change/why:** rebuild locations and validate parameter types when the base generation changes.
- [ ] **Details:** preserve compatible values; remove incompatible overrides with a diagnostic naming entity/slot/parameter. Rebind against the new base defaults. If reload fails, continue using the old working generation and its valid binding cache.
- [ ] **Verify:** shader/material reload with changed locations cannot use stale locations; removed/type-changed parameters cannot corrupt uniform uploads.

### 10. Document runtime use and test draw isolation

- [ ] **Location:** `README.md`; instance-store tests; renderer recording-device tests.
- [ ] **Change/why:** provide examples for slot assignment, parameter set/remove, lifetime cleanup, and the explicit runtime-only persistence boundary.
- [ ] **Example:** pseudocode test scenario for the proposed API:

```text
spawn A and B with the same mesh and base material
set A.slot0.u_base_color = red
set B.slot0.u_base_color = blue
render A, B, and a plain instance
expect recorded colors [red, blue, base_default]
expect one shared pipeline and no extra mesh/texture allocation
remove A's override; render again; expect base_default for A
```

- [ ] **Verify:** test actual recorded uniform/binding sequences and resource counts, including creation failure and entity ID reuse.

## Test plan

- [ ] Unit: effective slot fallback, invalid slots, parameter type/name validation, remove-to-default, and failed allocation rollback.
- [ ] Rendering: same-base instances never leak parameters; default draws reset all overridden values.
- [ ] Sorting: instance batching preserves transparent depth order and render phases.
- [ ] Lifetime: scene reset/entity destruction releases instances and material leases without affecting shared users.
- [ ] Reload: new pipeline locations and parameter schema changes trigger revalidation; failed reload preserves working state.
- [ ] Manual: display differently colored copies of one mesh and animate emissive strength on only one copy.

## Acceptance criteria

- [ ] Per-entity/per-slot material selection leaves shared meshes unchanged.
- [ ] Numeric/vector parameters vary independently without duplicating textures or pipelines.
- [ ] Every draw receives complete effective parameter state, including base defaults.
- [ ] Invalid edits fail without partially changing the instance.
- [ ] Lifetime, reload, and transient persistence behavior are documented and tested.

## Risks and rollout

- The current binding cache assumes base-material identity — land its replacement with the draw-item change, not later.
- Automatically serializing arbitrary maps requires shared schema work — keep v1 runtime APIs explicit and plan editor/persistence support separately.
- Parameter changes affecting alpha or fixed state cannot be inferred from arbitrary uniforms — use another material asset for blend/depth/cull changes in v1.
- Instance state can grow with entity count — tie cleanup to ownership and expose counts for regression checks.
- Existing scene documents require no migration and retain their cooked material assignments by default.

## Developer handoff notes

Prefer plans 04 and 05 first for entity and asset lifetime integration. Plan 06 is independent. Run `zig build test --summary all`, `zig build check` in the editor, and recording-device render assertions. No zGUI widget or cooked material format change is required for this runtime-first version.
