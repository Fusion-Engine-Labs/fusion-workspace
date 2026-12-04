# Prerequisite — Independent authoring and disposable projection

## Goal

Make the editor's committed scene document authoritative independently of the runtime world. Preserve existing scene/inspector functionality and give Play a reliable owned snapshot, including unsaved edits and unavailable component data.

## Current-state findings

- `fusion-editor/src/editor/scene_controller.zig:activeDocument` returns a runtime-owned `LoadedScene`.
- `scene_mutation.zig:Mutation.apply` takes `*LoadedScene` and interleaves document/runtime changes.
- `commitSceneMutation` marks dirty only after both have succeeded.
- `fusion-runtime/src/ecs/world.zig:startScene` disposes the previous scene before replacement succeeds and ignores a new document with the same scene UUID.
- `zimp/src/scene/document.zig:SceneDocument.clone` already supplies an independent clone.
- `zimp/src/scene/validate.zig:validate` validates structural identities/references without requiring live schemas/assets.
- Inspector already presents unknown components; runtime instantiation currently rejects them.

## Proposed design

Add an editor-owned document service behind the existing SceneController. Keep a runtime projection as a disposable cache. Scene/Inspector read authored data through the controller; they never obtain mutable runtime document pointers.

```text
UI command -> validate/prepare document edit -> commit revision + dirty
                                               |
                                               v
                                      update/rebuild edit projection
                                      success: projected revision advances
                                      failure: retain document; show stale projection

Play -> clone committed document -> isolated play-session construction
Save -> serialize committed document
```

A rejected document command changes neither data nor revision. A committed edit with unavailable projection is successful authoring accompanied by a diagnostic. This distinction avoids expensive global rollback and makes missing assets/schemas ordinary editing conditions.

The service owns document, copied project-relative path, revision, dirty flag, and a UUID-to-entity-index map. SceneController can keep selection/input/action responsibilities. Do not introduce a second UI state framework.

## Implementation checklist

### 1. Move document ownership

- [ ] **Location:** **new** `fusion-editor/src/editor/scene_document.zig`; existing `scene_controller.zig`.
- [ ] **Change:** Add init/open/close, read-only document access, `commit`, `save`, and `snapshotForPlay`. Own the path; never retain a file-browser item's borrowed path.
- [ ] **Why:** Project switches, projection replacement, and Stop must not invalidate authored data.
- [ ] **Verify:** Destroy/recreate the edit projection and confirm document, selection UUID, dirty state, and unsaved fields survive.

### 2. Separate mutations from runtime writes

- [ ] **Location:** `scene_mutation.zig:Mutation.apply` and its helpers.
- [ ] **Change:** Accept the document service instead of LoadedScene. Prevalidate IDs, field/value kinds when known, reference/cycle rules, and all fallible allocation before publishing changes.
- [ ] **Details:** Prepare replacement slices/strings first; commit pointer/value swaps without fallible runtime calls. Return a small projection change description. Unknown schema does not prevent rename/delete or lossless round-trip.
- [ ] **Verify:** Inject allocation/validation failure before commit: document bytes, revision, and dirty state are unchanged. Inject projection failure after commit: document is changed, dirty, and revision advanced with a visible diagnostic.

Behavioral test shape; proposed helper names:

```pseudocode
before = service.revision
service.commit(SetField(entity, component, 1, 7)) succeeds
projection.apply = MissingAsset
assert service.field(entity, component, 1) == 7
assert service.dirty and service.revision == before + 1
assert service.projection_status == stale
assert service.snapshotForPlay().field(entity, component, 1) == 7
```

### 3. Keep scalar edits cheap and memory bounded

- [ ] **Location:** `scene_document.zig`; `scene_mutation.zig`; inspector field callbacks.
- [ ] **Change:** Update scalar fields in place after validation; allocate only changed strings/slices. Maintain an entity UUID index; rebuild it only for structural changes.
- [ ] **Details:** Coalesce drag previews into one committed command per frame/gesture. Existing SceneDocument uses an arena: track retained capacity and compact with `clone` at an explicit idle/save boundary when dead allocations exceed the configured budget. Swap only after the compact clone succeeds; invalidate borrowed UI views through revision.
- [ ] **Why:** Avoid cloning the whole scene per numeric sample and unbounded arena growth during long editing sessions.
- [ ] **Verify:** Repeated numeric edits do not allocate per edit; repeated rename/add/remove cycles trigger bounded compaction. Record edit latency at 10k entities.

### 4. Make projection policy explicit

- [ ] **Location:** `fusion-runtime/src/scene/runtime_instance.zig`, `derive_schema.zig`; **new** editor `scene_projection.zig`.
- [ ] **Change:** Add authoring projection versus play instantiation policies. Authoring skips unavailable components/incompatible fields with bounded diagnostics; play rejects an unavailable component/schema incompatibility required by the scene.
- [ ] **Details:** Missing fields use defaults; unknown old fields remain in the source document and are ignored in projection. A mismatched kind on a recognized field is visibly unavailable in authoring and a play-start error. Missing assets may show placeholders; they never erase authored references. Preserve component versions and unsupported data.
- [ ] **Verify:** Open, rename, save, close, and reopen a scene with a missing game schema without losing fields.

### 5. Replace scenes/catalogs transactionally

- [ ] **Location:** `scene_projection.zig`, `SceneController.openScene/rebind`; `WorldInstance.startScene` callsites.
- [ ] **Change:** Build a new projection/world before swapping it in. Never use same-UUID early return as a revision check. Compare explicit document/catalog revisions.
- [ ] **Details:** A projection startup failure destroys the candidate only. On document switch, expose the newly opened document with unavailable projection rather than showing the old scene as current. Keep old projection only as an explicitly stale preview where appropriate.
- [ ] **Verify:** Reopening changed data with the same scene UUID changes the displayed fields; failed scene open does not dispose the prior valid document.

### 6. Rebind existing panels

- [ ] **Location:** `ui/scene.zig`, `ui/inspector.zig`, `ui/components/inspector_field.zig`, `ui/components/asset_picker.zig`.
- [ ] **Change:** Read `SceneDocument` and copied schemas through controller methods; retain commands and existing widgets. Identify rows/fields by UUID and field number, not cached element pointers.
- [ ] **Why:** Arena compaction and catalog/world replacement invalidate addresses.
- [ ] **Verify:** Schema rebuild/compaction while a component is selected leaves a valid Inspector. Unknown components retain their existing placeholder presentation.

### 7. Define save/snapshot ownership

- [ ] **Location:** `scene_document.zig`; `ProjectModel.saveScene`.
- [ ] **Change:** Use existing atomic scene save path; clear dirty only after success. `snapshotForPlay` uses `SceneDocument.clone` and copies path/revision into an owning PlaySource.
- [ ] **Details:** Snapshot at build application time, not at button press. Capture only committed edits; flush a valid active field edit through normal UI commit before capture. No ECS-to-document reconstruction fallback.
- [ ] **Verify:** Edit during a stopped build; successful Play sees the later committed value. Failed save leaves dirty set. Mutating/destroying the snapshot does not affect the editor.

### 8. Handle empty projects and switches

- [ ] **Location:** `editor/application.zig`, `editor/context.zig`, `editor/project_state.zig`, `SceneController.rebind`.
- [ ] **Change:** No default scene is a valid empty authoring state. On successful project switch, replace document/path/catalog ownership and clear old selection/dirty metadata together.
- [ ] **Details:** Preserve existing initial asset-cook synchronization. Handle unsaved-data decisions through the editor's scene/project-switch flow. Later build integration also invalidates pending request/project epochs.
- [ ] **Verify:** Open an empty project; switch between two projects with identically named scenes; save never writes the previous scene into the new project.

## Test plan

Reuse and adapt mutation tests. Cover failed preparation, unavailable projection, structural references, scene replacement, compaction, atomic save failure, and clone independence. Existing unknown-component values mean supported scene wire values with an unavailable schema; arbitrary future JSON syntax still follows zimp's format-version rules.

## Acceptance criteria

- [ ] Save/Play read the editor-owned document.
- [ ] Projection failure cannot leave an unmarked authored edit.
- [ ] Missing schemas/assets cannot silently destroy scene data.
- [ ] Stop/project/catalog replacement cannot invalidate authoring memory.
- [ ] No whole-scene clone or rebuild is required for each scalar edit.

## Risks and rollout

First redirect ownership while preserving widgets and commands. Then detach projection updates. Until play sessions land, keep the compiled-in game functional through an explicit transitional projection; never create a second authoritative document.

Arena compaction requires UI cache invalidation. Increment revisions and prohibit retained mutable pointers into authored arrays.

## Developer handoff notes

Depends only on existing editor/runtime/zimp facilities. Dynamic codecs from plan 02 plug into this service later. This prerequisite is a targeted refactor of landed scene editing, not a request to rebuild all editor functionality.
