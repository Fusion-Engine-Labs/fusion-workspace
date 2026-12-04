# 01 — Keyboard & Focus Routing

## Why essential

Every keyboard-driven widget (text fields, drag-value type-to-edit, tree-view
arrow navigation, Escape-to-dismiss popups, editor shortcuts like Ctrl+S /
Ctrl+D) needs three things zGUI does not have yet:

1. A real key model — the current `Key` enum in `src/ui/platform/events.zig`
   is a stub (`escape, enter, tab, backspace, delete, arrows, a, b, c`) with
   no modifiers.
2. Event delivery — `applyEvent` in `src/ui/core/input.zig` silently drops
   `key_down`, `key_up`, and `text_input` (`else => {}`).
3. A focus contract — `InputState.focused` is set to whatever interactive node
   was clicked, nothing ever reads it, there is no Tab traversal, and
   `Ui.inputCapture()` hard-codes `wants_text_input = false`
   (`src/ui/core/ui_context.zig`), so the engine can never know when the UI
   owns the keyboard vs. the game.

This part is pure infrastructure: no visible widget, but parts 03, 05, 07, 08,
and 11 all consume it.

## Design

### 1. Key model (`platform/events.zig`)

Extend `Key` to the standard set: letters, digits, function keys, navigation
(home/end/page up/page down), space, modifier keys themselves, and punctuation
needed for shortcuts. Add a modifier bitset and attach it to key events:

```zig
pub const Modifiers = packed struct {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
};

pub const KeyEvent = struct {
    key: Key,
    mods: Modifiers = .{},
    repeat: bool = false,
};

pub const PlatformEvent = union(enum) {
    // ...existing...
    key_down: KeyEvent,   // was: Key
    key_up: KeyEvent,     // was: Key
    text_input: []const u8, // already exists; UTF-8 encoded chars
};
```

`glfw_platform.zig` maps GLFW keycodes + `mods` into this (GLFW already
reports repeats via `GLFW_REPEAT`); `zephyr_runtime.zig` does the same for the
engine's event stream. **Important lifetime note:** `text_input` slices must be
copied by the consumer during the frame they arrive (they point into
platform-owned buffers). The frame queue in `InputState` (below) dupes them
into a per-frame arena.

### 2. Frame key state (`core/input.zig`)

Mirror the mouse design: per-frame pressed/released arrays plus held state,
and an ordered event queue for consumers that care about sequence (text
fields need interleaved keys and chars in arrival order).

```zig
pub const InputState = struct {
    // ...existing mouse fields...
    keys_down: std.StaticBitSet(key_count) = .initEmpty(),
    keys_pressed: std.StaticBitSet(key_count) = .initEmpty(),   // cleared in beginFrame
    keys_released: std.StaticBitSet(key_count) = .initEmpty(),  // cleared in beginFrame
    mods: events.Modifiers = .{},

    /// Ordered key/char events this frame, for focused-widget consumption.
    frame_events: std.ArrayList(FocusEvent) = .empty,
};

pub const FocusEvent = union(enum) {
    key: events.KeyEvent,           // key_down only (with repeat flag)
    char: []const u8,               // one UTF-8 sequence, arena-owned
};
```

`beginFrame` clears the bitsets and `frame_events` (retaining capacity;
char bytes live in an arena reset per frame — add a
`std.heap.ArenaAllocator` to `Ui` for this, it also becomes useful for other
per-frame scratch). `applyEvent` fills them instead of dropping the events.

Convenience queries, mirroring the mouse ones:

```zig
pub fn keyPressed(input_state: InputState, key: events.Key) bool;
pub fn keyDown(input_state: InputState, key: events.Key) bool;
pub fn shortcut(input_state: InputState, mods: events.Modifiers, key: events.Key) bool;
```

### 3. Focus contract (`core/input.zig` + `node.zig`)

- Add `focusable: bool = false` to `NodeFlags`. `interactive` means "hit-test
  target"; `focusable` means "participates in keyboard focus". Text fields,
  tree views, and viewports set both.
- Click focus: in `routePointerState`, on `mouse_pressed[0]`, walk **up** from
  the hit node to the nearest `focusable` ancestor and focus that (today it
  focuses the raw hit node, which is usually a button). Clicking empty space
  (`hovered == invalid_node`) clears focus. Keep the old/new nodes'
  `flags.focused` and `dirty.paint` in sync exactly like hover does.
- Programmatic focus: `Ui.setFocus(id: NodeId)` / `Ui.clearFocus()` — needed
  by popups ("focus the field when the rename popup opens").
- Tab traversal: on an unconsumed Tab key, depth-first walk the tree from the
  currently focused node to the next node with `focusable and visible`
  (Shift+Tab walks backwards). This is a ~30-line helper over the existing
  sibling/child links; no new data structure.

### 4. Dispatch & consumption (`core/ui_context.zig`)

Widgets are retained structs updated once per frame (see part 03 for the
pattern). Dispatch is by *pull*, not callbacks: after `beginFrame`, each
retained widget's `update()` asks

```zig
if (ui.input.focused == self.node) {
    for (ui.input.frame_events.items) |ev| self.handleEvent(ui, ev);
}
```

This keeps the core free of widget knowledge, matches the existing
`buttonClicked` polling style, and makes ordering explicit (the app updates
its widgets in a known order).

One core-level rule: `Ui.endFrame` handles Tab traversal itself *only if* no
widget consumed it. Simplest robust mechanism: a `text_input_active: bool` on
`Ui`, set each frame by whichever focused widget wants raw text (text fields
set it; tree views don't). When set, core skips Tab handling (Tab inserts a
tab / is consumed by the field) and `inputCapture()` reports:

```zig
pub fn inputCapture(self: *const Ui) InputCapture {
    return .{
        .wants_mouse = ...unchanged...,
        .wants_keyboard = self.input.focused != types.invalid_node,
        .wants_text_input = self.text_input_active, // no longer hard-coded false
    };
}
```

The zephyr runtime uses `wants_text_input` to suppress game hotkeys while the
user types, and to enable IME/char callbacks on the platform side.

## Implementation steps

1. `platform/events.zig`: full `Key` enum, `Modifiers`, `KeyEvent`; update the
   two platform backends' translation tables. Mechanical.
2. `core/input.zig`: key bitsets + `frame_events` + arena-duped chars in
   `applyEvent`; query helpers.
3. `core/node.zig`: add `focusable` to `NodeFlags` (packed struct — it has
   room; keep it ≤8 bits or let it grow to u16, either is fine).
4. `core/input.zig`: focus-on-click walks up to nearest focusable; clear on
   empty click; keep `flags.focused`/`dirty.paint` symmetric with hover
   handling.
5. `core/ui_context.zig`: `setFocus`/`clearFocus`, `text_input_active`,
   Tab/Shift+Tab traversal in `endFrame` when not consumed, honest
   `inputCapture()`.
6. Export the new types from `src/root.zig`.

## Testing

Headless, in the style of the existing `ui_context.zig` tests:

- `key_down`/`key_up` events populate pressed/down/released across two frames.
- `text_input` bytes survive past the platform buffer (mutate the source
  buffer after `beginFrame`, assert the queued copy is intact).
- Click on a button nested inside a focusable panel focuses the panel, sets
  `flags.focused`, and a click on empty space clears it.
- Tab moves focus between two focusable nodes; Shift+Tab moves back;
  traversal skips `visible = false` nodes.
- `inputCapture().wants_text_input` is true exactly when a widget set
  `text_input_active`.
