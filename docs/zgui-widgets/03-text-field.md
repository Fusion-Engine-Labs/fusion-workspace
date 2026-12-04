# 03 — Text Field (single-line)

**Depends on:** 01 (keyboard & focus routing)

## Why essential

Renaming entities and assets, search/filter boxes in the hierarchy and asset
browser, string properties in the inspector, and the console command line are
all text fields. This is the single most-cited gap in the README ("Not yet
implemented: text-input widgets and keyboard focus routing").

## Design

### Retained state struct, DockManager-style

Nodes are dumb (`core/node.zig` stores only style/text/image), so the field is
a retained struct the app owns — one per field, living as long as the panel
that contains it:

```zig
// src/ui/widgets/text_field.zig
pub const TextField = struct {
    /// Outer control: themed panel, focusable+interactive.
    node: types.NodeId,
    /// Inner label node that renders the visible text (child of `node`).
    text_node: types.NodeId,

    buffer: std.ArrayList(u8) = .empty,   // UTF-8, owned
    caret: usize = 0,                     // byte offset, always on a codepoint boundary
    selection_anchor: ?usize = null,      // byte offset; null = no selection
    scroll_x: f32 = 0,                    // horizontal pan so the caret stays visible
    blink_time: f32 = 0,

    placeholder: []const u8 = "",

    pub fn init(ui: *Ui, parent: types.NodeId, options: Options) !TextField;
    pub fn deinit(self: *TextField, ui: *Ui) void;

    /// Call once per frame after ui.beginFrame. Returns what happened so the
    /// app can react (poll style, like buttonClicked).
    pub fn update(self: *TextField, ui: *Ui) Event;

    pub fn text(self: *const TextField) []const u8;
    pub fn setTextContent(self: *TextField, ui: *Ui, bytes: []const u8) !void;
    pub fn selectAll(self: *TextField) void;

    pub const Event = enum { none, changed, submitted, canceled };
};
```

`node` is a themed control panel (`background = .control`, `border =
.stroke_soft`, `radius = .control`, `direction = .row`, fixed height ≈
`theme.space.xxl + font size`), with `flags.interactive = true` and
`flags.focusable = true`. Focus/blur is inherited from part 01's click-focus.
When focused, `update` sets `ui.text_input_active = true` and swaps the border
color to `.accent` (only writing style + `dirty.paint` on the transition, to
respect dirty tracking).

### Editing model

All operations act on `buffer` with byte offsets that always sit on UTF-8
boundaries — use `core/text.zig`'s `decodeNext` to step forward and a small
`prevCodepoint(bytes, index)` helper (scan back over continuation bytes) to
step backward. Consuming part 01's ordered `frame_events`:

- `char` event → delete selection if any, insert bytes at caret, caret
  advances past them. Filter out control chars (< 0x20).
- `backspace` / `delete` → delete selection, else one codepoint back/forward.
  Ctrl variant deletes a word (scan over `isWordByte` = alnum/underscore).
- `left`/`right` (± Ctrl for word, ± Shift extends selection by keeping
  `selection_anchor`), `home`/`end` likewise.
- `enter` → return `.submitted`. `escape` → restore the pre-focus text
  (snapshot on focus gain), return `.canceled`, and clear focus.
- Shortcuts: Ctrl+A select all; Ctrl+C/X/V through a platform clipboard hook —
  add to `platform/platform.zig`'s interface:

  ```zig
  getClipboard: *const fn (ctx) []const u8,   // GLFW: glfwGetClipboardString
  setClipboard: *const fn (ctx, []const u8) void,
  ```

  The zephyr runtime backend forwards to the engine's clipboard.

Every mutation sets `tree.setText(text_node, buffer.items)` — which no-ops
when unchanged — and resets `blink_time`.

### Mouse: caret placement & drag selection

Caret index from a click x-position needs glyph advances. The existing
`TextMeasurer` measures whole strings, which is enough: measure prefixes
`buffer[0..i]` for each codepoint boundary `i` and pick the boundary whose
prefix width is nearest to `click_x - text_origin_x + scroll_x`. A field
holds tens of chars; O(n) prefix measures on click (not per frame) is fine.
(If profiling ever disagrees, add a `advances(text, size, out)` method to
`FontAtlas.textMeasurer()` — the glyph metrics are already cached there.)

- press inside → focus + place caret, set `selection_anchor = caret`.
- drag while `input.active == node` → move caret, keep anchor (selection).
- double-click → select word (track `last_click_time` in the struct; compare
  against a 0.3 s threshold using `ui.dt` accumulation).

### Rendering caret, selection, and scroll

Compose from child nodes, no new paint commands:

- **selection**: one absolutely-positioned panel behind `text_node`
  (`background = .accent_soft`), bounds from prefix widths of the selection
  range. Hidden (`visible = false`) when there is no selection.
- **caret**: a 1–2 px wide panel (`background = .text`), x from the caret's
  prefix width. Blink by toggling `flags.visible` when `blink_time` crosses
  0.5 s multiples (`blink_time += ui.dt` each update; each toggle marks
  `dirty.paint` — 2 paint rebuilds/second only while a field is focused,
  acceptable; skip blinking entirely when unfocused).
- **scroll-into-view**: the outer node clips (`flags.clipped = true`); after
  caret moves, adjust `scroll_x` so the caret x lies within
  `[8, node.bounds.w - 8]`, and offset the inner nodes via the container's
  absolute layout margins.
- **placeholder**: when buffer empty and unfocused, show `placeholder` in
  `.text_muted`.

Layout inside the control uses `direction = .absolute` so selection/caret/text
can be freely positioned; heights center on the control via
`(control_h - line_h) / 2`.

## Implementation steps

1. `widgets/text_field.zig`: struct, init/deinit (init builds the 4 child
   nodes), text getters/setters.
2. Editing ops on the buffer + boundary helpers (pure functions over
   `[]const u8` + caret — unit-test these without a Ui).
3. `update()`: consume frame events when focused, mouse caret/drag, blink,
   scroll-into-view, style transitions, return `Event`.
4. Clipboard hooks in `platform/platform.zig` + both backends.
5. Export from `widgets/widgets.zig` and `src/root.zig`; update README status.
6. Editor adoption: console command line in `zephyr-editor/src/ui/console.zig`
   and a search box in the scene panel — the two simplest real consumers.

## Testing

Pure-logic tests (no window): insert/delete/word-jump over multi-byte UTF-8
("héllo → h|éllo" boundaries), selection replace, Ctrl+Backspace.
Headless Ui tests: click focuses and shows caret node; typed `text_input`
events appear in `text()`; Enter yields `.submitted` exactly once; Escape
restores the snapshot; `inputCapture().wants_text_input` true only while
focused; caret prefix-width placement picks the right boundary for a click
between two glyphs (use `measureFallback`'s fixed advance to make the
expected x deterministic).
