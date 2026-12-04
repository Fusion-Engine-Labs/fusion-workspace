# zGUI Widget Gap Analysis & Implementation Plans

## Goal

Identify the widgets/components a game-engine editor needs that zGUI does not yet
have, and specify how to implement each one. One file per widget/component, in
dependency order.

The consumer is `zephyr-editor/src/ui/` — its `inspector.zig`, `scene.zig`,
`console.zig`, and `viewport.zig` panels are currently static shells built from
panels, rows, and labels. Every interactive behavior an editor needs (editing a
transform value, renaming an entity, toggling a component, picking a color,
expanding the scene tree) is blocked on the widgets in this set.

## Current State (as of 2026-07-19)

What zGUI has today (`zGUI/src/ui/`):

- **Core**: retained node tree with generational ids (`core/tree.zig`), dirty
  tracking (`core/dirty.zig`), flexbox-like layout with px/percent/fill/hug
  sizing (`core/layout.zig`), animated scrolling with clamping
  (`core/ui_context.zig`), style + role-based theming (`core/style.zig`,
  `theme.zig`), UTF-8 iteration and whole-string text measurement
  (`core/text.zig`).
- **Input**: mouse move/down/up/scroll routing with hover/active/focus/clicked
  tracking (`core/input.zig`). Hit testing is depth-first, last-sibling-first,
  so later siblings are both painted on top and hit first.
- **Widgets**: panel, label, button (+clicked query), image, toolbar, tab bar
  (a row panel), resize handle, and themed primitives (surface, row, column,
  card, text, sectionLabel, divider, spacer, dot, pill, themed/toolbar/primary
  buttons) (`widgets/`).
- **Docking**: split trees, draggable resize, tabbed leaves, drag-and-drop
  redocking, floating windows with z-ordering (`docking/`, `windowing/`).
- **Render**: paint-list → batcher → OpenGL 3.3, rounded rects, borders,
  images, glyph-atlas text, scissor clipping (`render/`).

## What Is Missing (and why it blocks the editor)

| Gap | Blocks |
| --- | --- |
| Key/text events are dropped (`core/input.zig` `applyEvent` has `else => {}`); `Key` enum is a stub (`platform/events.zig`); `wants_text_input` hard-coded `false` (`core/ui_context.zig`) | Every keyboard-driven widget; play-mode input arbitration |
| No focus traversal or per-node key routing | Text fields, shortcuts, tab navigation |
| No overlay/popup layer with click-away dismissal | Dropdowns, context menus, menu bar, tooltips, color-picker popover |
| No text input widget | Renaming entities/assets, search boxes, string properties, console command line |
| No checkbox/toggle | Component enable flags, boolean properties, editor settings |
| No slider or drag-value field | Transform editing, light intensity, any numeric property |
| No dropdown/combo | Enum properties, asset pickers |
| No tree view | Scene hierarchy panel, asset browser folders |
| No virtualized list | Console log, asset grids, profiler rows (thousands of items) |
| No color picker (and no gradient paint primitive) | Materials, lights, environment settings |
| No viewport widget contract (render-texture + input forwarding + capture arbitration) | The scene view itself |

Two of these are **infrastructure**, not widgets: keyboard/focus routing and
the overlay layer. They come first because most widgets depend on one or both.

## Architectural conventions the plans follow

These fall out of how zGUI is built and keep the new widgets consistent:

1. **Nodes stay dumb.** `core/node.zig` has no widget-specific state beyond
   `text`/`image`. Widget state (caret position, expanded set, open popup)
   lives in a retained per-widget struct owned by the caller — the same
   pattern as `DockManager` and `WindowManager`. Widgets that need no state
   stay plain functions like `button()`.
2. **Visuals compose from child nodes**, not new paint commands. A slider is a
   track panel + a fill panel + a knob panel. Only the color picker needs a
   new `PaintCommand` (gradient rect), because a smooth SV square cannot be
   faked with solid-color children.
3. **Paint order = tree order; topmost = latest sibling.** The overlay layer
   is a node kept as the *last* child of `Ui.root`; `UiTree.appendChild`
   already re-appends cheaply (no-op when already last).
4. **Sync, don't rebuild.** Update retained nodes each frame via cheap
   idempotent setters (`setText` no-ops on identical text; only flip
   `dirty.paint` when a value actually changed) so idle frames keep reusing
   the cached draw data.
5. **Theme roles, not raw colors.** New widgets take `theme.StyleOptions`-style
   options and resolve colors through `Theme.color(role)`.

## Parts

| Part | Delivers | Depends on |
| --- | --- | --- |
| `01-keyboard-and-focus-routing.md` | Real `Key` enum + modifiers, key/char event routing to the focused node, focus traversal, `wants_text_input` | nothing |
| `02-overlay-popup-layer.md` | Overlay root, anchored popup open/close/dismiss lifecycle, `PopupManager` | nothing (01 for Escape-to-close) |
| `03-text-field.md` | Single-line text input: caret, selection, editing, clipboard, horizontal scroll-into-view | 01 |
| `04-checkbox-toggle.md` | Checkbox and toggle switch bound to `*bool` | nothing |
| `05-slider-drag-value.md` | Slider and ImGui-style drag-to-scrub numeric field; the inspector's `Vec3` row | 01 (type-to-edit uses 03) |
| `06-dropdown.md` | Enum/combo selector | 02 |
| `07-tree-view.md` | Scene-hierarchy tree: expand/collapse, selection, keyboard nav, drag-reparent | 01 |
| `08-context-menu-menu-bar.md` | Right-click menus, menu bar, submenus, shortcut labels | 02 |
| `09-virtualized-list.md` | Windowed list for consoles/asset browsers (10⁴–10⁶ rows) | nothing |
| `10-color-picker.md` | Gradient paint command, swatch + SV/hue picker popover | 02, 05 |
| `11-viewport-widget.md` | Scene-view widget: render-texture image, input forwarding, capture arbitration, picking hooks | 01 |

Suggested build order is the part order; 01 and 02 unlock everything else and
are small. Each part ends with tests that run under `zig build test` without a
window, following the pattern of the existing `core/ui_context.zig` tests
(drive `beginFrame`/`endFrame` with synthetic `PlatformEvent`s and assert on
tree/node state).
