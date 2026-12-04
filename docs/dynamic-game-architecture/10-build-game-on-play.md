# 10 — Build on Play with a small asynchronous coordinator

## Goal

Keep the editor responsive while building a game, load only the artifact produced by that successful request, and make Stop/project switching win over delayed completions.

Depends on plans 05–07 and the document prerequisite. State-preserving reload and a source watcher are not required.

## Current-state findings

- Playback actions currently run synchronous transitions in SceneController.
- The editor already has action-enabled callbacks, a frame loop, and a project generation counter.
- zimp WatchHandle demonstrates stable task ownership with `std.Io.concurrent`.
- Installed Zig 0.16 `std.process.run` supports cwd/argv, concurrent stream collection and limits, returning owned stdout/stderr.
- `Future.cancel` is a blocking join operation. The installed process helper's timeout does not cover every possible wait/process-tree behavior.
- Existing source files are mutable and a build.zig can read arbitrary dependencies/inputs; a small custom source digest cannot establish an immutable full build.

## Proposed design

BuildCoordinator owns one job and at most one queued request. Playback remains stopped/playing/paused/faulted independently of building. A result contains owned paths and request/project identity; it borrows no editor/project objects.

New editor files:

```text
fusion-editor/src/game/build_coordinator.zig
fusion-editor/src/game/build_runner.zig
fusion-editor/src/game/build_receipt.zig
```

Keep generation-path creation/record validation in these files until actual size warrants splitting them. No source_fingerprint or separate generation-store framework is needed.

### Action semantics

| Action/state | During build | Success | Failure |
|---|---|---|---|
| Play from stopped | edit/render authoring | new session playing | stay stopped |
| Build only | preserve playback | publish validated schemas, no session change | preserve playback |
| Build & Restart while playing | old session keeps running | new session playing | old session retained |
| Build & Restart while paused | old session remains paused | new session paused after successful initialization | old paused session retained |
| Build & Restart while faulted | keep fault display | fresh session playing | remain faulted |
| Resume | no build | same healthy paused session playing | unavailable for faulted session |
| Stop | invalidate active/queued intent; dispose session | late result discarded | remain stopped |

If Pause occurs while a restart build runs, preserve the current paused state when applying it. Stop invalidates the request entirely. Repeated identical foreground actions are coalesced/disabled.

### Freshness guarantee

Each Play/restart request invokes `zig build fusion-editor-plugin` after that action and uses its validated artifact from a new output prefix. Zig may use its compilation cache; the install step still writes the new prefix.

No load occurs after a failed invocation and no scan for the “newest library” substitutes an older binary. Changes to arbitrary files during a running build are subject to Zig/build-script semantics. Do not call the result an atomic source snapshot.

A later optional watcher can discard/rebuild after observed changes; it does not replace this explicit build contract or justify hashing another copy of Zig's dependency graph.

## Implementation checklist

### 1. Model requests independently of playback

- [ ] **Location:** `build_coordinator.zig`; GameController.
- [ ] **Change:** Request fields: monotonically increasing ID, project epoch/UUID, intent (build_only/start/restart), owned package/project paths, toolchain/options, unique generation.
- [ ] **Details:** One running job, at most one pending request. Coalesce repeated actions. Stop removes pending work and marks the running request unwanted. A new foreground request can queue behind an unwanted job.
- [ ] **Why:** UI playback should not become a cross-product of process states.
- [ ] **Verify:** Fake runner proves one subprocess maximum and exactly-once completion consumption.

### 2. Resolve the project build target

- [ ] **Location:** `build_coordinator.zig`; manifest integration.
- [ ] **Change:** Require v2 game.package_dir, normalize/canonicalize it within the selected project, and require build.zig/build.zig.zon. Resolve the configured/bundled Zig executable; otherwise PATH with a one-time version check.
- [ ] **Details:** Current supported compiler is 0.16.0. Host target + Debug is the initial editor build policy. Use an argv vector and cwd; never shell-concatenate paths. Explicit Play/Build/Restart is the execution action; opening a project does not build/load game code.
- [ ] **Verify:** Spaces/non-ASCII paths work; an incompatible toolchain or missing package produces a build diagnostic before launch.

### 3. Create a unique immutable output generation

- [ ] **Location:** `build_runner.zig`; SDK build helper from plan 06.
- [ ] **Change:** Exclusively create `<generated_dir>/editor-build/<session-nonce>-<counter>/` under the canonical project, with a never-reused prefix.
- [ ] **Details:** Default generated_dir is .fusion. Check canonical containment, including symlinks. A session nonce avoids collisions across editor instances/crashes. Never overwrite a loaded library.
- [ ] **Verify:** Concurrent editor instances and stale crash directories cannot select the same prefix.

Proposed argv, passed as separate strings:

```text
<zig> build fusion-editor-plugin --prefix <absolute-generation-prefix> -Doptimize=Debug
```

### 4. Define a minimal artifact record

- [ ] **Location:** SDK `src/build_support.zig`; editor `build_receipt.zig`.
- [ ] **Change:** Install `share/fusion/editor-plugin.json` after the plugin install step, with actual target-relative artifact path, ABI revision, and game/project UUID.
- [ ] **Details:** Read it only after exit code zero. Bound file size, validate format/version, canonical relative path containment and regular-file existence. The module description must later agree with ABI/project identity. A record is provenance for a trusted build, not protection from malicious build logic.
- [ ] **Verify:** Missing/malformed/out-of-prefix artifact records fail without any library load.

```json
{
  "format": "fusion.editor-plugin",
  "version": 1,
  "abi_version": 1,
  "game_uuid": "bf5a424f-e93e-4977-9a7a-0c522318dfdc",
  "artifact": "lib/libfusion_game_plugin.so"
}
```

The SDK emits the actual .so/.dylib/.dll installation path. The editor does not duplicate platform filename rules.

### 5. Run the compiler asynchronously

- [ ] **Location:** `build_runner.zig`.
- [ ] **Change:** Allocate a stable job and launch `std.Io.concurrent` with a thread-safe allocator/IO implementation. The worker performs process.run and artifact-record validation, then publishes an owned outcome using release/acquire synchronization.
- [ ] **Details:** Worker owns argv/cwd/output memory and never accesses UI, Project, world, renderer or plugin APIs. Report ConcurrencyUnavailable; never fall back to compiling on the render thread.
- [ ] **Why:** Reuse current Zig IO facilities without extra cancellation-worker state machines.
- [ ] **Verify:** A slow fake/real compiler leaves actions, camera and rendering responsive.

Ownership pseudocode:

```pseudocode
worker(job):
    outcome = runCompilerAndValidateReceipt(job.owned_request)
    job.outcome = outcome
    job.completed.store(true, release)  // final publication after cleanup

poll(job):
    if not job.completed.load(acquire): return pending
    job.future.await(io)               // release completed task bookkeeping
    return take_owned_outcome_once()
```

No blocking compiler wait is performed by normal UI polling. Job memory remains alive through future completion/join.

### 6. Bound and preserve build diagnostics

- [ ] **Location:** runner; editor diagnostic model.
- [ ] **Change:** Limit stdout/stderr independently, initially 4 MiB each; distinguish spawn error, nonzero exit, signal, output limit and cancelled result.
- [ ] **Details:** Initial implementation presents captured output on completion plus live elapsed/busy status. process.run does not return partial buffers on StreamTooLong; report that explicitly. A future streaming runner can drain-and-truncate to retain prefixes without changing coordinator semantics.
- [ ] **Verify:** A compiler writing to both streams cannot deadlock; huge output produces a bounded clear failure; buffers are freed after transfer to the diagnostic model.

### 7. Make cancellation correct without racing task ownership

- [ ] **Location:** coordinator `cancel` and runner shutdown.
- [ ] **Change:** Stop immediately invalidates the request and queued intent. In the first version, an active compiler may finish in the background and its result is discarded; show that it is still finishing. A subsequent build waits for this one job.
- [ ] **Details:** Interactive cancellation is logical, not a claim of immediate process termination. Do not call Future.cancel from a normal action/render path. On final shutdown, the runner exclusively cancels/joins the job before freeing request/output/IO state.
- [ ] **Limits:** process.run's IO timeout can help with stalled output but is not a portable total build deadline. If prompt physical cancellation/deadlines are required, replace runner internals with an owned subprocess group/Windows Job Object and bounded readers; retain the same coordinator API.
- [ ] **Verify:** Stop followed by late success cannot start anything; Stop followed by new Play yields one new invocation after the old job is joined/discarded. Shutdown during build leaves no worker borrowing freed paths.

This tradeoff deliberately removes a second cancellation future. A hung external build can delay the next build; the UI must report that condition. Do not hide the limitation behind a timeout claim.

### 8. Accept only a current successful receipt

- [ ] **Location:** `GameController.pollBuild`; editor frame boundary.
- [ ] **Change:** Check request ID, wanted flag, project epoch/UUID and current intent before loading. Open the exact receipt artifact through GameModule and verify its game UUID equals the project ID.
- [ ] **Details:** A build-only result publishes copied schemas and then can close the module. A start/restart result publishes valid schemas, snapshots the latest committed authoring document, and constructs an isolated session.
- [ ] **Verify:** Obsolete project results never load code/install schemas in the new project; failed build cannot reuse an active/old artifact.

### 9. Apply the candidate transaction

- [ ] **Location:** GameController; PlaySession factory.
- [ ] **Change:** Build the new world, create/start game, flush startup commands, validate camera, then swap active module/session pointers at the frame boundary.
- [ ] **Details:** On failure, dispose the candidate only and preserve current playback. Published valid authoring schemas may remain for scene repair. On success, reset input/clock, preserve requested paused state, then destroy old session/module.
- [ ] **Verify:** Unsaved edits committed during a stopped build reach the new game. Failed candidate startup cannot mutate the old simulation.

### 10. Keep generation retention safe and small

- [ ] **Location:** receipt/coordinator cleanup.
- [ ] **Change:** Retain active prefixes plus a small number of completed recent generations, e.g. two. Remove only owned, direct-child generation directories whose producer task is joined and no library/receipt references remain.
- [ ] **Details:** Never clean while a producer may still write. Cancelled/unconfirmed process-tree outputs are quarantined; uncertain crash leftovers can be left for explicit cleanup. Directory containment/ownership checks precede removal.
- [ ] **Verify:** A loaded DLL or running compiler's prefix is never deleted; failed cleanup does not prevent a new unique build.

## Test plan

A deterministic fake runner covers:

- stopped Play success/failure and repeated Play;
- restart failure while playing/paused/faulted;
- Pause while restart builds, Resume without compiling;
- Stop before/after worker completion and queued-new-Play behavior;
- project switch before completion, including same local request counter in another controller;
- missing/malformed/escaping record and wrong project/ABI;
- create/start/camera failure and exactly-once candidate cleanup;
- output limits, spawn failure, both-stream output, and shutdown join.

Real fixture integration:

1. Build/start v1 and observe known behavior.
2. Edit to v2, Build & Restart, observe v2 without restarting editor.
3. Introduce a compile error; existing session remains and no cached artifact satisfies the request.
4. Stop during a slow build; late completion never starts.
5. Commit an inspector edit during a stopped build; successful Play observes that value.
6. Repeat with cached compilation and distinct prefixes on Linux/macOS/Windows.

## Acceptance criteria

- [ ] Start/restart uses only that request's successful build artifact.
- [ ] Normal compiler work never blocks the render thread.
- [ ] Resume preserves code/world/private state without a build.
- [ ] Stop/project epoch invalidation wins over every late result.
- [ ] Candidate failure keeps the old session; valid new schemas remain usable for repair.
- [ ] Build output and retained generations are bounded with explicit ownership.
- [ ] Source freshness and process cancellation claims match actual guarantees.

## Risks and rollout

Native loading/start and large scene creation may still take time on the host thread; measure separately. Do not move GL or game callbacks to the compiler worker to hide that cost.

## Developer handoff notes

Implement the fake runner/state machine before spawning real processes. Optional source changes from plan 08 become another request source; they do not create a second build pipeline or redefine artifact provenance.
