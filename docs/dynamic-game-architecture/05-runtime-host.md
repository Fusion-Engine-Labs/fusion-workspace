# 05 — Non-generic runtime and disposable play sessions

## Goal

Remove compile-time game coupling from Runtime/Application and separate long-lived runtime services from authoring and per-Play simulation.

Depends on [the document prerequisite](00-prerequisite-editor-scene-document-workflow.md), plans 02–04, and the SDK fixture from plan 06 for end-to-end verification.

## Current-state findings

- `core/runtime.zig:Runtime(game)` owns assets, renderer, schemas, one world and time.
- `core/application.zig:Application(game)` provides useful window/event/target/presentation behavior.
- `ecs/world.zig` owns a CommandBuffer pointing at its world and LoadedScene containing world/schema pointers.
- `graphics/renderer.zig:renderWorld` selects ActiveCamera from the same world it renders.
- `Runtime.deinit` currently disposes assets/renderer before world. The new ownership order must allow session cleanup before service destruction.
- `core/time.zig` uses f32 absolute timestamps and can produce a large first delta.

## Proposed design

Retain Application as a non-generic platform shell. RuntimeHost owns project-scoped assets/renderer and constructs independent worlds. Editor owns its authoring service/edit projection; PlaySession owns gameplay state.

New runtime file: `src/game/play_session.zig`. Existing core/runtime.zig becomes RuntimeHost; core/application.zig becomes Application. Avoid introducing another application framework or world implementation.

```text
EditorApplication
  Application -> RuntimeHost -> assets + renderer
  SceneController -> authored document + edit projection
  GameController
    active pair: GameModule + PlaySession
    optional build/candidate

PlaySession
  immutable world catalog + schemas
  WorldInstance + scene maps
  AbiHost (points into final session storage)
  opaque game instance
  simulation clock/input/state
```

Only RuntimeHost depends on graphics services. Session tests may use a headless service sink and require no graphics initialization. Do not split a new headless engine package solely to achieve that.

## Implementation checklist

### 1. Remove the generic shell dependency

- [ ] **Location:** `core/runtime.zig`, `core/application.zig`, `src/root.zig`.
- [ ] **Change:** Replace Runtime(game)/Application(game) with concrete types. Preserve window setup, event queue, render targets, debug stats, and present.
- [ ] **Details:** Runtime no longer calls `Schedule.tickDt(game.update_schedule)`. Keep explicit editor schedule execution in the editor until its camera update is migrated.
- [ ] **Verify:** Application/runtime compile without any concrete game import.

### 2. Construct worlds in final storage

- [ ] **Location:** `ecs/world.zig:init`, `game/play_session.zig:create`.
- [ ] **Change:** Accept validated engine/custom catalogs and register storage without a comptime game list. Allocate the session before binding world/CommandBuffer/schema/host pointers.
- [ ] **Details:** Returning a live WorldInstance or session by value is prohibited. Track initialized fields and use ordered errdefer cleanup. Register engine ABI aliases once so typed host queries remain valid.
- [ ] **Verify:** Failure at every construction stage frees only initialized objects; no self-pointer targets a temporary.

### 3. Transfer an owned PlaySource

- [ ] **Location:** `game/play_session.zig`; editor document service.
- [ ] **Change:** Consume a cloned SceneDocument plus optional owned path and document revision. A create call takes ownership on both success and failure.
- [ ] **Details:** Instantiate scene maps/storage before game start. Preserve the document clone only if the session needs source metadata; do not keep multiple unexplained clones.
- [ ] **Verify:** Play sees unsaved edits and its source memory remains valid after the editor opens another document.

### 4. Populate then create/start the instance

- [ ] **Location:** `PlaySession.create`, `scene/runtime_instance.zig`.
- [ ] **Change:** Build catalog/schemas/world, instantiate the scene, initialize AbiHost, call create, then start through invocation guards.
- [ ] **Details:** create resolves types and creates private state but cannot access/mutate world. start may query/mutate the isolated scene; flush its commands before accepting the candidate. Failed start disposes all candidate state.
- [ ] **Verify:** Game start observes persisted custom component values. Missing schema/kind incompatibility fails before gameplay begins.

### 5. Make rendering choose its camera explicitly

- [ ] **Location:** `graphics/renderer.zig:render/renderFromCamera`, `scene/camera.zig`, Application rendering callsites.
- [ ] **Change:** Add RenderView containing computed view/projection/camera position, passed independently of the world being drawn.
- [ ] **Details:** Playing uses the play camera; stopped uses editor camera; paused can use editor camera while drawing the play world. No editor camera/controller component enters the play world. Preserve existing matrix conventions/target restoration.
- [ ] **Why:** Camera ownership must not require polluting game storage.
- [ ] **Verify:** Pause navigation renders the play scene, and the game cannot resolve editor types.

Proposed call shape:

```pseudocode
view = editor_camera.view(viewport_aspect)
renderer.render(play.world, runtime.assets, viewport_target, view)
```

### 6. Specify no-camera behavior

- [ ] **Location:** `scene/camera.zig`; candidate validation; renderer target clearing.
- [ ] **Change:** Require a valid game camera after start for the rendered sample/player, or report a clear startup error. Empty editor scenes remain valid and use editor camera.
- [ ] **Details:** The host must not silently substitute an editor entity into the game. Always clear the target when no render view is available.
- [ ] **Verify:** Empty project edits normally; missing game camera is diagnosed without crashing or displaying a stale prior frame.

### 7. Separate clocks and pause behavior

- [ ] **Location:** `core/time.zig`, `RuntimeHost`, `PlaySession`.
- [ ] **Change:** Store monotonic absolute time as f64/integer nanoseconds and derive f32 deltas. Give each session a simulation index and baseline reset on start/resume.
- [ ] **Details:** Initial policy: one variable update per playing frame, delta clamped to 0.1 seconds. Paused/faulted sessions do not update. Pump shared assets once per application frame, even stopped/paused; update stats/presentation once.
- [ ] **Verify:** Startup and resume never include build/pause duration in simulation delta; paused assets still finish loading.

### 8. Drive explicit session state

- [ ] **Location:** `game/play_session.zig`; editor playback adapter.
- [ ] **Change:** Track created/running/paused/faulted/closed states internally. Resume only a healthy paused session.
- [ ] **Details:** Lifecycle starts once. Frame input clears on playback transitions. A callback error faults, reports, and returns to host control before any disposal.
- [ ] **Verify:** Pause/Resume produces no extra create/start calls; a failed update cannot Resume.

### 9. Swap fully prepared candidates

- [ ] **Location:** RuntimeHost session factory; editor GameController.
- [ ] **Change:** Candidate construction uses separate world/instance/host storage. Swap active pointers only after scene/create/start/barrier/camera validation succeed.
- [ ] **Details:** Candidate asset requests may warm shared caches; no audio/network/window-control side effects are in the v1 game surface. Keep old session state until commit, then destroy it.
- [ ] **Verify:** Candidate startup that writes components and then fails leaves active world bytes and instance state untouched.

### 10. Dispose of the entire session

- [ ] **Location:** `PlaySession.destroy`; Application/editor shutdown.
- [ ] **Change:** Game destroy while code is mapped; discard remaining command state; destroy host, scene/world, schemas/catalog/source, then free session. Close module afterwards.
- [ ] **Details:** Session/world cleanup precedes asset/renderer destruction. Stop never calls resetActiveScene. Typed host components with owned resources still need their established cleanup; game POD does not imply all internal types are trivially disposable.
- [ ] **Verify:** Arbitrary gameplay spawns, private state and transient resources disappear on Stop. Repeat 100 cycles under leak checks.

## Test plan

Use the actual SDK fixture for dynamic registration, source values and lifecycle. Verify candidate create/start failure, partial command failure, pause/resume timing, two worlds with identical local entity bits, and session teardown before module/runtime services.

Add a renderer regression for selecting a camera from another owner via RenderView. Keep renderer culling/instancing/refactoring outside this milestone.

## Acceptance criteria

- [ ] Runtime and Application have no concrete game parameter.
- [ ] Edit and play storage are independent.
- [ ] Stop disposes all play state.
- [ ] Candidate failure retains the existing session.
- [ ] Paused camera navigation does not expose editor storage to games.
- [ ] A headless fixture and graphical sandbox use the same lifecycle.

## Risks and rollout

World construction is synchronous initially and may hitch for large scenes. Measure scene decode/instantiation separately from compilation. If required, add incremental host-only entity batches with cancellation between batches; game callbacks and GL stay on the host thread.

## Developer handoff notes

Delete `core/game.zig` and old public generic exports only after all in-workspace callsites migrate. Keep typed host systems, RHI, asset manager, and the useful Application shell.
