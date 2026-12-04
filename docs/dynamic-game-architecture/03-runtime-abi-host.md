# 03 — Session host services and callback discipline

## Goal

Implement HostApi with clear invocation lifetimes, useful diagnostics, batched game input, and a single command barrier. Avoid per-generation allocators, query staging, or parallel callback machinery.

Depends on [01](01-game-api-package.md) and [02](02-dynamic-world.md).

## Current-state findings

- `core/input.zig` already accumulates input; `core/event.zig` contains platform-specific tags/key mappings.
- `ui/scene_input.zig:processSceneEvents` routes accepted events into one shared Input.
- Mouse movement is accepted unconditionally; keyboard release can be blocked when UI captures keyboard; CharInput is rejected.
- `ZEvent` has no focus event. `Window.isFocused` is polled by the application.
- `core/time.zig` stores absolute time as f32 and does not distinguish simulation time from presentation time.

## Proposed design

One AbiHost per stable PlaySession, borrowing its world and runtime services. It owns the ABI table, callback phase, query-borrow flag, command state, and bounded diagnostic buffer. Game-private allocations are freed by SDK/game destroy; the host never frees plugin-private objects.

New files:

```text
fusion-runtime/src/host/abi_host.zig
fusion-runtime/src/host/diagnostics.zig
fusion-runtime/src/host/game_input.zig
```

The ABI world adapter from plan 02 owns world dispatch. Keep input conversion with the accumulator unless it becomes large enough to merit another file.

### Invocation phases

| Phase | Permitted services |
|---|---|
| idle | no game-originated host calls |
| create | component resolution, log/diagnostics |
| start/update | world, queries, commands, input through Frame, asset request, log/diagnostics |
| query visitor | command enqueue, asset request, log/diagnostics; no nested query or point/world reads |
| destroy | log/diagnostics only |

The query visitor is a permitted synchronous callback within a start/update invocation. It is not permission to reenter another GameApi call. No plugin threads, asynchronous callbacks, retained input pointers, or host calls outside this dynamic extent in v1.

### Callback outcome

```pseudocode
invoke_start_or_update(call):
    enter phase; clear diagnostic; assert no outstanding borrow/commands
    result = call()
    assert query borrow released by lexical query cleanup
    capture game diagnostic before cleanup
    if result failed:
        discard pending commands and spawn reservations
        mark session faulted
        return captured error
    flush commands once
    if flush failed:
        capture command/index; discard remaining work
        mark session faulted
    return to idle
```

A failed candidate start destroys the candidate. An active failed update becomes faulted: render its last available state if useful, but prohibit Resume; Stop/Build & Restart recovers. Direct component writes are not rolled back.

## Implementation checklist

### 1. Initialize the host in stable storage

- [ ] **Location:** `host/abi_host.zig`; PlaySession creation in plan 05.
- [ ] **Change:** Set context/table only after session allocation. Store owning thread identity and phase. Clear the table before host destruction.
- [ ] **Why:** Returning/moving a self-referential host by value invalidates callback contexts.
- [ ] **Verify:** Two sessions have distinct contexts, binding maps, input, and diagnostics.

### 2. Centralize callback entry and results

- [ ] **Location:** `AbiHost.invoke`; every GameApi callsite.
- [ ] **Change:** Use one guard for create/start/update/destroy and one command barrier for successful start/update.
- [ ] **Details:** Enforce phase/thread/reentrancy in all builds where returning an error is possible. Destroy is infallible by contract, may log cleanup problems, and never accesses world memory.
- [ ] **Verify:** Calls outside an invocation, during destroy, and nested query attempts are rejected without changing the world.

### 3. Make diagnostics survive cleanup

- [ ] **Location:** `host/diagnostics.zig`.
- [ ] **Change:** Add a fixed-capacity per-invocation error buffer, e.g. 4 KiB, plus a host log sink. Map internal errors to stable ABI Result codes.
- [ ] **Details:** Clear at invocation start. A failing service or report_error replaces the current message; successful services and last_error preserve it. A returned view expires on the next diagnostic write/invocation. Copy failures before destroy/cleanup. Include component/entity/request context; mark truncation.
- [ ] **Verify:** A game error followed by cleanup logging still reports the original failure; no allocation is needed to format an OOM diagnostic.

### 4. Implement batched input conversion

- [ ] **Location:** `host/game_input.zig`; `core/event.zig`, `core/input.zig` as source adapters.
- [ ] **Change:** Convert accepted platform input into the fixed ABI InputFrame. Define explicit map/drop behavior for every ZEvent tag.
- [ ] **Details:** Preserve held state, edge bits, cursor/delta/scroll, and bounded valid Unicode scalars. Repeat is distinct from a new press. Clear held state on focus loss and viewport capture loss; poll focus until a proper platform event is added.
- [ ] **Verify:** Press and release in one step sets both edges with held=false. Repeat does not create repeated pressed edges. Text overflow is bounded/diagnosed.

### 5. Route editor input once

- [ ] **Location:** `fusion-editor/src/ui/scene_input.zig`; `editor/application.zig`.
- [ ] **Change:** Emit accepted events into an explicit input sink, rather than processing the event list twice. Preserve separate editor-camera input and game input.
- [ ] **Details:** Pointer movement requires viewport target/capture; accepted releases for previously held game keys/buttons must clear state even if UI now owns focus. Text requires game keyboard focus. Reset cursor baseline when entering/leaving capture to prevent a jump.
- [ ] **Verify:** Typing in Inspector never moves the game; a press in the viewport followed by release over UI does not stick. Paused input goes to editor camera only.

### 6. Advance input with simulation

- [ ] **Location:** `GameInput`; session frame driver in plan 05.
- [ ] **Change:** Retain edges until consumed by a simulation step, then clear them; do not silently drop an edge on a render frame with no simulation.
- [ ] **Details:** Initial delivery runs one variable update per playing frame with a clamped delta. On Pause/Resume/Stop/restart clear game input and reset clock baseline. Frame memory is borrowed for update only.
- [ ] **Verify:** Pausing for several seconds then resuming produces no accumulated delta or stale presses.

### 7. Keep memory ownership local

- [ ] **Location:** SDK entry wrapper in plan 06; `AbiHost` logging.
- [ ] **Change:** Host stores only the opaque game pointer. SDK allocates/destroys private state using its own allocator; game cleanup runs before SDK allocator teardown and module close.
- [ ] **Why:** No allocator-vtable ABI, foreign frees, or per-generation host allocation service is needed.
- [ ] **Verify:** Repeated create/destroy and failed start are leak-free in SDK tests; two instances do not share mutable state.

## Test plan

Use a fake GameApi and asset/log sinks to exercise phase guards and callback failures without a window. Include actual SDK fixture coverage later.

```pseudocode
game.update = write_component_then_queue_spawn_then_fail
invoke(update) fails
assert no_query_borrow
assert no_pending_commands_or_spawn_reservations
assert session.faulted
assert resume_is_disabled
```

Run input sequence tests for focus loss, UI capture, paused stepping, text, scroll and cursor recapture. Do not claim poisoning or descriptor checks detect arbitrary stale native pointers.

## Acceptance criteria

- [ ] All game callbacks use one invocation guard and consistent diagnostics.
- [ ] Successful updates flush once; failures cannot leave queued work for the next frame.
- [ ] Faulted sessions cannot Resume.
- [ ] Input reaches the game exactly once and only with scene focus.
- [ ] No allocator, platform enum, or event tagged union crosses the ABI.
- [ ] Debug and release use the same world write semantics.

## Risks and rollout

A native panic, crash, or hung callback cannot be recovered by this host. Process isolation would be a distinct architecture. Keep callbacks serial and bounded by game convention; do not invent unsafe timeout/unwind behavior.

## Developer handoff notes

The host supports independent sessions but no concurrent callbacks. A future fixed-step driver can reuse batched input by consuming edges once and holding state through catch-up ticks; it is not required before a concrete physics/simulation use case.
