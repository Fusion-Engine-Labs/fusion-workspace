# 07 — Integrate game sessions into the existing editor

## Goal

Connect the existing scene controller, viewport, actions and panels to independent authoring/play sessions and build diagnostics.

Depends on the document prerequisite and plans 04–06. Complete with [plan 10](10-build-game-on-play.md).

## Current-state findings

- `editor/application.zig` owns `Application(Game.definition)`, project asset watch and the frame loop.
- `editor/context.zig:registerActions` binds playback actions to SceneController.
- `SceneController` owns playback/camera/input state; Scene and Inspector use it.
- `ui/console.zig` currently has presentation without a durable diagnostic model.
- `ui/components/viewport_toolbar.zig` and action buttons are the actual UI integration paths.
- `ProjectModel.generation` already changes on project rebind.

## Proposed design

Add one editor GameController owning build intent and the active module/session pair. Do not split plugin manager, reload coordinator and playback coordinator into parallel owners.

```text
SceneController -> authoring document + edit projection + editor camera
GameController  -> BuildCoordinator + optional {GameModule, PlaySession}
Diagnostics     -> bounded entries consumed by Console
```

Playback state is stopped/playing/paused/faulted. Build state is separate. UI derives busy/available actions from both. Authoring catalog metadata is copied independently of loaded code.

New files:

```text
fusion-editor/src/game/game_controller.zig
fusion-editor/src/game/diagnostics.zig
```

BuildCoordinator/runner/receipt are specified in plan 10. Optional source watching is deferred to plan 08.

## Implementation checklist

### 1. Wire explicit action intent

- [ ] **Location:** `editor/context.zig:registerActions`, `editor/actions.zig`, `state/play_state.zig`, `ui/components/viewport_toolbar.zig`.
- [ ] **Change:** Play from stopped requests build/start; Pause and Resume operate on the active healthy session; Build & Restart requests replacement; Stop invalidates intent and disposes play.
- [ ] **Details:** Build-only may publish schemas without starting. Use explicit action labels/tooltips. Keep build busy state out of the playback enum. No game package means edit-only with a clear disabled-Play reason.
- [ ] **Verify:** Resume never invokes the compiler; a build can run while playback remains playing/paused.

### 2. Own one active pair

- [ ] **Location:** `game/game_controller.zig`; `editor/application.zig`.
- [ ] **Change:** Store stable pointers to GameModule and PlaySession together. Candidate ownership stays local until successful activation.
- [ ] **Details:** Stop destroys session then module; edit schema copies remain. No value-copy of a started instance or self-referential host.
- [ ] **Verify:** Stop/restart failure cannot leave a session borrowing a freed module.

### 3. Publish schemas after successful validation

- [ ] **Location:** GameController build completion; `scene_document.zig`, `scene_projection.zig`, Inspector.
- [ ] **Change:** Copy a validated candidate catalog into editor-owned schemas and increment catalog revision; rebuild projection from the unchanged document.
- [ ] **Details:** This may succeed even if scene/create/start subsequently fails. It lets users fix incompatible scene fields using new metadata. An active old play session retains its own catalog and storage. Failed descriptor validation publishes nothing.
- [ ] **Verify:** New component appears after a Build-only operation; failed Play startup still leaves valid new schema available after Stop.

### 4. Apply completions at a frame boundary

- [ ] **Location:** `editor/application.zig:run`.
- [ ] **Change:** Consume queued actions/build results before simulation starts, after the previous frame's submission is complete. Check request ID and project epoch before using a result.
- [ ] **Details:** Construct/start candidate before swapping. Keep old state on failure; reset input/clock on successful replacement. Never load/unload on a watcher/build worker or inside update.
- [ ] **Verify:** A source change followed by Stop/project switch cannot cause a delayed game start.

### 5. Preserve UI and input ownership

- [ ] **Location:** `ui/scene_input.zig`, `editor/application.zig`, existing panel services.
- [ ] **Change:** Route events once into either game input or editor-camera input after UI capture decisions. Render active world with an explicit selected view.
- [ ] **Details:** Authoring editing is enabled stopped/building-from-stopped; Inspector is read-only during playing/paused/faulted in v1. Label it as authoring data. Paused viewport navigation affects only editor camera.
- [ ] **Verify:** An Inspector value cannot accidentally modify gameplay storage, and game input cannot capture editor text.

### 6. Add bounded diagnostic storage

- [ ] **Location:** `game/diagnostics.zig`, `ui/console.zig`, `ui/panel.zig`.
- [ ] **Change:** A model owns severity/source/request/generation/message entries independent of mounted panels. Console uses existing zGUI virtual-list facilities.
- [ ] **Details:** Cap total bytes and entries, e.g. 4 MiB/10k rows, with explicit eviction/truncation. Preserve compiler stdout/stderr text. Initial UI needs Clear, copy and scroll; filters/clickable file links can follow.
- [ ] **Why:** Diagnostics must survive hidden/remounted panels without unbounded UI nodes.
- [ ] **Verify:** Large compiler output is bounded and readable; game failures survive panel remount.

### 7. Define project switching and shutdown

- [ ] **Location:** `editor/application.zig:switchProject/deinit`, `EditorContext.rebind`, GameController.
- [ ] **Change:** On accepted project switch, invalidate prior request/project epoch, destroy the old play pair, and replace document/schema/input ownership with the new project state.
- [ ] **Details:** A build request owns copied paths/arguments and no Project/SceneController pointer. Obsolete background work may finish and be discarded safely. Keep the build coordinator/IO alive until workers are joined on shutdown.
- [ ] **Verify:** Switch while a build runs; old result neither starts nor installs schemas in the new project. Failed new-project preparation keeps the original editor state.

### 8. Remove compiled-in game behavior after parity

- [ ] **Location:** `src/game.zig`, `game_components.zig`, `game_systems.zig`; **new** `editor/systems.zig` if useful.
- [ ] **Change:** Delete the migrated gameplay files/references and retain only editor-owned camera behavior. Update root/application/context generic callsites.
- [ ] **Details:** Existing `editor_camera.zig` and `editor_components.zig` remain host modules. Do not delete working panels or asset-picker code.
- [ ] **Verify:** Editor builds/opens a data-only project without concrete game imports; external sandbox retains movement parity.

## Test plan

Use a deterministic fake build runner plus real fixture integration. Check independent playback/build combinations, candidate failure, project epoch invalidation, schema publication after failed startup, input capture and teardown ordering.

```pseudocode
request = play(project_A)
switch_to(project_B)
complete_success(request)
assert project_B.playback == stopped
assert project_B.catalog has no project_A components
```

## Acceptance criteria

- [ ] Existing authoring/UI features work without installed game code.
- [ ] A single controller owns the active module/session pair.
- [ ] Resume, restart, Stop and failed-session recovery are distinct.
- [ ] Build/game diagnostics remain bounded and persistent.
- [ ] No project switch or late build completion crosses ownership epochs.

## Risks and rollout

Native load/start can block or crash if game code misbehaves. The asynchronous compiler solves compiler/UI blocking, not arbitrary plugin execution. Keep code execution tied to explicit actions; no new persisted trust subsystem is required.

## Developer handoff notes

Reuse the current action registry and zGUI widgets. Build-only, Play and Build & Restart are explicit execution actions; project open can still perform the existing data asset cook. Automatic game source builds require the separate user-enabled feature in plan 08.
