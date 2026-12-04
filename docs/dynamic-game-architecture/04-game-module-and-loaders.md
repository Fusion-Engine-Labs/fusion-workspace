# 04 — Own loaded code and validate one game table

## Goal

Make dynamic and static game code use the same validation and session lifecycle with two clear owners: GameModule owns code/metadata; PlaySession owns the instance/world.

Depends on [01](01-game-api-package.md) and [03](03-runtime-abi-host.md).

## Current-state findings

No production plugin loader exists in these repositories. The external `/home/jparsons/repos/host-testing` experiment is not a required dependency of this plan.

The installed Zig 0.16.0 `lib/std/dynamic_library.zig:DynLib` uses a libc/POSIX loader on appropriate Linux/macOS configurations but does not implement Windows. Editor CI includes all three platforms.

## Proposed design

New runtime files:

```text
fusion-runtime/src/game/game_module.zig
fusion-runtime/src/platform/game_library.zig
fusion-runtime/src/platform/game_library_windows.c
```

GameModule owns an optional platform library, a validated copy of the API table, copied GameDescription/catalog, and a generation identifier. Static installation has no library handle. Function pointers still depend on mapped code even if the table itself is copied.

PlaySession borrows a stable GameModule and tracks instance creation/start/fault/destruction. Do not add separate DynamicLibrary, InstalledGame, PluginGeneration, and GameInstance public ownership hierarchies for the same lifetime.

```pseudocode
GameModule.openDynamic(path, generation):
    library = platform.open(path)
    entry = library.lookup("fusion_game_get_api")
    raw_header = entry(expected_revision)
    api = validateHeaderAndTable(raw_header)
    description = validateAndDeepCopy(api.description)
    return stable_owned_module(library, api, description)

GameModule.fromStatic(entry):
    perform the identical header/table/description validation
    return module(library = none)
```

Library loading can execute native initialization before validation. It occurs only after the explicit build/play action; metadata inspection is not a sandbox.

## Implementation checklist

### 1. Implement one platform adapter

- [ ] **Location:** `platform/game_library.zig`, `game_library_windows.c`; runtime build wiring.
- [ ] **Change:** Provide open/lookup/close with a native handle and owned error text. Use std.DynLib with the supported libc configuration on Linux/macOS; add a narrow Windows C bridge around LoadLibraryExW/GetProcAddress/FreeLibrary.
- [ ] **Details:** Load an absolute completed-generation path. Windows uses UTF-16 conversion and explicit DLL dependency-search policy; keep helper DLLs in the generation when needed. macOS install names and Linux dependency search must not depend on editor cwd.
- [ ] **Why:** The current Zig type alone does not satisfy the existing platform matrix.
- [ ] **Verify:** A real fixture loads, calls its entry, and closes on native Linux/macOS/Windows runners, including a path with spaces/non-ASCII text.

### 2. Validate before instance creation

- [ ] **Location:** `game/game_module.zig`.
- [ ] **Change:** Check entry result, header magic/revision/exact size, required functions, description identity, descriptor sizes/counts, and the full component contract from plan 01.
- [ ] **Details:** Read only the fixed header before table-size acceptance. Native pointers are supplied by trusted code; bounds checks cannot prove arbitrary pointer readability. Use allocated malformed fixtures for negative tests.
- [ ] **Verify:** Wrong revision, missing symbol/function, oversized metadata, duplicate UUID, invalid field layout/defaults fail without calling create.

### 3. Copy and finalize metadata

- [ ] **Location:** `GameModule`; `host/component_catalog.zig`.
- [ ] **Change:** Deep-copy descriptor graphs into bounded host-owned storage, finalize immutable arrays and indexes, then expose const accessors.
- [ ] **Details:** No callback or pointer into a plugin string/enum/default buffer enters an editor schema. World catalogs and edit schemas own independent data, or explicitly borrow only while their owner lives; prefer copies for these few catalogs.
- [ ] **Verify:** Destroy the module after copying an edit catalog and keep Inspector metadata usable.

### 4. Define exact instance lifecycle

- [ ] **Location:** PlaySession implementation in plan 05; SDK wrapper in plan 06.
- [ ] **Change:** Enforce `create -> start -> updates -> destroy`; failed start still destroys a successfully created instance.
- [ ] **Details:** create must leave output null and free partial private state on error. destroy is called exactly once after successful create, even for a faulted session. No destroy after failed create. Pause/Resume call neither create nor start. No plugin threads in v1.
- [ ] **Verify:** Count calls for every construction/failure/Stop/replacement path and for two simultaneous instances.

### 5. Produce candidates without changing active ownership

- [ ] **Location:** `GameModule.openDynamic`; editor GameController in plan 07.
- [ ] **Change:** Return a stable candidate pointer. Never close or overwrite the active module while loading a candidate.
- [ ] **Details:** Generation paths are supplied by plan 10, not guessed by the loader. A validated candidate's copied schemas may be published to the authoring catalog even if subsequent play startup fails; active simulation keeps its original immutable catalog.
- [ ] **Why:** The user must be able to fix a scene using new schemas after a build, even when that scene cannot yet start.
- [ ] **Verify:** Invalid candidate leaves the current session ticking; valid schema with failed start remains available for authoring after Stop.

### 6. Centralize teardown ordering

- [ ] **Location:** editor GameController; runtime PlaySession.
- [ ] **Change:** Destroy game private state while mapped, destroy session/world/host, then close its now-unused module. Complete render extraction/submission before disposing of the old world.
- [ ] **Details:** Library close does not guarantee immediate OS unmapping. Freshness comes from distinct generation paths, not relying on unload/reload of the same filename.
- [ ] **Verify:** A fixture destructor records execution before library close; repeated replacement never calls a retired function pointer.

## Test plan

Run dynamic and static forms of the same real fixture. Add missing symbol, wrong ABI, malformed descriptor, failed create, failed start, and multiple-instance fixtures. Keep loader tests separate from graphical startup so they run on CI without a display.

```pseudocode
old = runningSession(v1)
candidate = load(v2_with_failing_start)
tryStart(candidate) fails
assert active == old
assert old.update_call_count increases
assert candidate.destroy_calls == 1
assert candidate.library_closed_after_destroy
```

## Acceptance criteria

- [ ] Static/dynamic tables undergo identical validation.
- [ ] Every instance has exactly one owner.
- [ ] All instance cleanup precedes module close.
- [ ] Copied editor schemas survive module disposal.
- [ ] Native tests establish actual platform loading support.

## Risks and rollout

Module validation does not isolate crashes, native constructors, or infinite loops. Keep project code execution explicit. Native extensions with their own dynamic dependencies must package them with the generation and test loader search behavior.

## Developer handoff notes

Export only GameModule and the session-facing contract from runtime root. Keep raw platform handles internal. The new SDK's build fixture supplies the canonical entry export for both link modes.
