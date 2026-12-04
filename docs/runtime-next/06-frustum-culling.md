# Cull invisible mesh parts and expose rendering work counters

## Goal

The renderer skips mesh parts outside the active camera frustum before material lookup, sorting, and draw submission. Runtime statistics make the reduction observable through part, draw, triangle, and binding counts.

## Current-state findings

Paths are relative to `fusion-runtime/`.

- `src/graphics/mesh.zig:Part` already stores `bounds_min`, `bounds_max`, the cooked part transform, and submeshes.
- `src/graphics/renderer.zig:gatherDrawItems` currently visits every renderable entity and available mesh part. Bounds are only used for the depth sort key.
- `renderFromCamera` computes view and projection from the active camera and target aspect ratio.
- Rendering reads the latest mesh and camera transforms directly from ECS through `Renderer.render`.
- `src/graphics/render_submission.zig` already orders opaque/alpha-tested and transparent draws appropriately; preserve those rules.
- `src/graphics/debug_stats.zig` and `stats_collector.zig` expose FPS and CPU/GPU timings, but no work counters.
- `src/graphics/rhi/device.zig:drawIndexed` takes first-index/count; the renderer issues one draw per submitted submesh.

## Proposed design

Assumption: use conservative CPU frustum culling at mesh-part granularity. Occlusion culling, spatial trees, LOD selection, and GPU indirect draws are outside this change.

Create the frustum once per render view. For each loaded part, compose the exact same entity transform and cooked part transform used for rendering. Transform its AABB using center and extents, then test the resulting world-space box against six frustum planes. A rejected part stops before its submesh/material loop. Intersecting, degenerate, and uncertain bounds remain visible.

Counters describe the last scene-render invocation, matching the runtime's current single-view statistics model. Keep CPU/GPU timing semantics unchanged. Distinguish a part passing visibility from a submesh producing an actual draw; missing materials must not count as GPU work.

## Implementation checklist

### 1. Add tested bounding-box math

- [ ] **Location:** new `src/graphics/visibility.zig`; `src/core/math.zig` only for genuinely reusable primitives.
- [ ] **Change/why:** define an AABB and affine transformation helper independent of GPU resources.
- [ ] **Details:** transform the center as a position and extents by absolute linear matrix coefficients. Handle rotation, nonuniform/negative scale, and cooked part transforms. Non-finite or reversed bounds use a conservative visible fallback with an invalid-bounds counter.
- [ ] **Verify:** transformed bounds contain all eight transformed original corners for translation, rotation, and reflected/nonuniform scale.

### 2. Establish the actual clip-space convention

- [ ] **Location:** new `src/graphics/visibility.zig`; `src/core/math.zig` imports; `../zimp/src/builtin/shaders/standard.vert` as integration evidence.
- [ ] **Change/why:** derive frustum planes from the matrix convention actually uploaded by this renderer.
- [ ] **Details:** verify view/projection multiplication order against the pinned zlm implementation and shader path. Use OpenGL's current homogeneous clip inequalities, including `-w <= z <= w`; do not assume a zero-to-one depth convention.
- [ ] **Verify:** points in front of and behind an identity camera, and on both near/far planes, classify correctly. Compare plane tests with direct homogeneous corner clipping as an independent oracle.

### 3. Implement conservative plane/AABB tests

- [ ] **Location:** new `src/graphics/visibility.zig:Frustum`.
- [ ] **Change/why:** reject a part only when its complete box lies outside one plane.
- [ ] **Details:** normalize valid planes and use a small world-space tolerance at boundaries. Invalid planes disable rejection for that view. A box enclosing the camera or intersecting the near plane remains visible.
- [ ] **Example:** proposed pure API; these types/functions are additions:

```zig
pub fn visiblePart(frustum: Frustum, bounds: Aabb, model: math.Mat4) bool {
    const world_bounds = bounds.transformed(model) orelse return true;
    return frustum.intersects(world_bounds);
}
```

- [ ] **Verify:** crossing any plane produces conservative visibility until the entire box exits; no edge flicker at the tolerance boundary.

### 4. Compute one frustum per view

- [ ] **Location:** `src/graphics/renderer.zig:renderFromCamera`.
- [ ] **Change/why:** construct visibility data from the same current camera transform, view, projection, and target aspect used for drawing.
- [ ] **Details:** pass a small immutable view context to gathering. Compute the frustum once and reuse the view matrix used for rendering.
- [ ] **Verify:** framebuffer aspect changes and camera movement change culling consistently with the rendered image.

### 5. Reject parts before material work

- [ ] **Location:** `src/graphics/renderer.zig:gatherDrawItems`.
- [ ] **Change/why:** after mesh availability and final model composition, test each part before entering its submesh loop.
- [ ] **Details:** preserve pending/missing mesh behavior. Reuse the final model for bounds, sort depth, and draw submission. Cache per-part results within the invocation if useful; avoid allocations in the visibility test.
- [ ] **Verify:** a culled part does not look up materials, append draw items, or issue draws; visible siblings in a multi-part mesh still render.

### 6. Define counter semantics

- [ ] **Location:** `src/graphics/debug_stats.zig`; `src/graphics/stats_collector.zig`.
- [ ] **Change/why:** add integer counters for tested parts, culled parts, visible parts, invalid bounds, submitted submeshes, draw calls, triangles, pipeline binds, and material binds.
- [ ] **Details:** `tested = culled + visible`; invalid bounds are included in visible. Triangle counts sum actual triangle-list `index_count / 3` draws. Reset counters once per scene-render invocation, including no-camera renders. Do not reset asynchronous GPU-timer state with counters.
- [ ] **Verify:** empty and no-camera renders report zero work rather than the previous view's counts.

### 7. Record submission and actual GPU work separately

- [ ] **Location:** `src/graphics/renderer.zig:gatherDrawItems/renderQueue`.
- [ ] **Change/why:** increment submission counters only when appending draws, and draw/bind counters at their actual RHI calls.
- [ ] **Details:** keep existing pipeline/material binding caches and transparent ordering intact. Skip counter updates when stats are disabled if measurement shows a reason; correctness must not depend on stats being enabled.
- [ ] **Verify:** multiple submeshes sharing one material count multiple draws but only the actual material/pipeline binds.

### 8. Add a runtime culling toggle and documentation

- [ ] **Location:** `src/graphics/renderer.zig:Renderer`; `src/core/runtime.zig`; `README.md`.
- [ ] **Change/why:** expose an explicit diagnostic switch to compare identical scenes with culling enabled/disabled.
- [ ] **Details:** default culling on after the geometric tests pass. Toggling changes visibility rejection, not sorting or material behavior. Keep the public camera and asset APIs compatible.
- [ ] **Verify:** disabled culling restores submissions for off-camera loaded parts without affecting in-view output.

### 9. Validate submission using a recording RHI

- [ ] **Location:** renderer tests and the recording device from plan 05, or a narrowly scoped new test fixture if plan 05 has not landed.
- [ ] **Change/why:** verify work avoided beyond the pure geometry math, without depending on screenshots alone.
- [ ] **Example:** pseudocode regression outline using proposed counters:

```text
create one visible part and one off-camera part, each with two submeshes
render with culling enabled
expect tested_parts=2, culled_parts=1, draw_calls=2
rotate camera toward the other part
expect only that part's geometry handles appear in recorded draws
render without an active camera
expect all work counters=0
```

- [ ] **Verify:** compare actual draw handles and counts, including a part whose material is pending.

### 10. Exercise representative scenes

- [ ] **Location:** runtime test fixtures; `../sandbox-game/scenes/multi_mesh.scene.json` and `../sandbox-game/scenes/main.scene.json` for manual validation.
- [ ] **Change/why:** add an automated synthetic scene with many off-camera instances and use existing authored scenes for visual checks.
- [ ] **Details:** include moving cameras, reflected scales, near-plane intersections, and transparent geometry. Keep stress-test acceptance based on work counts; report local timing separately.
- [ ] **Verify:** off-camera groups produce zero recorded draws and rendered objects do not pop at screen edges.

## Test plan

- [ ] Unit: identity/rotated camera, all six planes, boundary epsilon, camera inside bounds, zero scale, negative scale, and invalid floats.
- [ ] Independent math check: plane/AABB decisions agree conservatively with homogeneous corner clipping.
- [ ] Integration: multi-part meshes cull parts independently and retain material/sort order for visible submeshes.
- [ ] Regression: fixed-tick and frame-system transform edits affect culling and rendering consistently.
- [ ] Performance: a fixed synthetic scene demonstrates reduced actual draw calls; disabled culling serves as the comparison.

## Acceptance criteria

- [ ] Parts entirely outside the view produce no material gathering or draw submissions.
- [ ] Visible/intersecting parts retain their prior rendering behavior.
- [ ] Culling uses current target dimensions and ECS transforms.
- [ ] Counters describe actual work and reset predictably.
- [ ] No new per-part heap allocation is introduced.

## Risks and rollout

- Matrix convention mistakes can hide most of a scene — require the independent clip-space oracle before renderer integration.
- Future hierarchy work changes model composition — share the final model calculation instead of maintaining a separate culling transform path.
- Bounding boxes may be invalid or unsuitable for future deforming meshes — conservatively draw until animation-aware bounds exist.
- Work counters are deterministic; wall-clock improvements depend on scene and GPU. Do not claim a universal FPS gain.
- No scene schema or cooked-format migration is required; existing part bounds are sufficient.

## Developer handoff notes

This plan can land independently of plans 04/05. Reuse their recording RHI if available. Run `zig build test --summary all`, then compile the editor with `zig build check`. Manually compare the existing sandbox scenes with culling toggled while inspecting the new counters.
