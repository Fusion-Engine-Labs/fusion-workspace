# 06 — Dropdown / Combo Box

**Depends on:** 02 (overlay/popup layer); 01 for keyboard nav

## Why essential

Enum properties dominate component UIs: light type (directional/point/spot),
alpha mode, collider shape, texture wrap/filter modes, script field enums.
The asset picker ("which mesh?") is also a dropdown in its first iteration
(searchable variant later, once 03 exists).

## Design

```zig
// src/ui/widgets/dropdown.zig
pub const Dropdown = struct {
    node: types.NodeId,          // closed control: current label + arrow
    label_node: types.NodeId,
    popup: ?overlay.PopupId = null,
    item_nodes: std.ArrayList(types.NodeId) = .empty,  // valid while open
    highlighted: usize = 0,      // keyboard cursor while open

    pub fn init(ui: *Ui, parent: types.NodeId, options: Options) !Dropdown;
    pub fn deinit(self: *Dropdown, ui: *Ui) void;

    /// items: caller-owned slice of labels, stable for the frame.
    /// Returns true when *selected changed.
    pub fn update(self: *Dropdown, ui: *Ui, items: []const []const u8, selected: *usize) bool;
};

pub const Options = struct {
    width: style_mod.Size = .fill,
    max_popup_height: f32 = 240,
};
```

The item list is passed to `update` every frame rather than stored — this
keeps ownership trivial (enum name tables are comptime constants; asset lists
are rebuilt by the browser) and means a changed list is just… the list passed
next frame. Item nodes are only alive while the popup is open, so per-frame
sync is `setText` on at most `items.len` visible rows, each a no-op when
unchanged.

### Closed control

Themed like a text field (`.control` background, `.stroke_soft` border,
`radius = .control`, row direction): current selection label (`.text`), spacer,
and a "▾" text glyph in `.text_dim`. `interactive = true`, `focusable = true`.
Hover lightens the border (sync-pass styling, as in part 04).

### Open/close

On `buttonClicked(node)` (or Enter/Space while focused, with part 01):

```zig
self.popup = try ui.popups.open(ui, self.node, .{
    .rect = ui.tree.getConst(self.node).?.bounds,
    .placement = .below,
}, .{});
const content = ui.popups.contentNode(self.popup.?);
// content: column, overflow_y = .scroll, min width = control width,
// height capped at options.max_popup_height (existing scroll handles the rest)
```

then one row per item: interactive panel, `padding = space.md`, label. The
selected item shows `.accent_soft` background + `.accent` text; the
`highlighted` item shows `.panel_soft`.

Close paths (popup manager handles the mechanics from part 02):

- click an item → write `selected.*`, `popups.close`, return true;
- click-away / Escape → closed by `PopupManager.update`; the dropdown notices
  `!ui.popups.isOpen(self.popup.?)` next update and clears `self.popup` and
  `item_nodes` (nodes were destroyed with the popup — do **not** touch them,
  the generational ids in `tree.get` make stale ids safely return null, but
  clear the list to avoid confusion).

### Keyboard (with part 01)

While open, the dropdown reads `frame_events` (it holds focus — `setFocus` on
the control when opening keeps a single focus story; the popup itself is not
focusable):

- Up/Down move `highlighted` (clamped), scrolling it into view by adjusting
  the popup content node's `scroll_target_offset.y` (the same field the wheel
  path uses in `ui_context.zig`, so animation/clamping come free).
- Enter selects `highlighted`; Escape is handled by the popup manager.
- Type-ahead (jump to first item starting with the typed char) is a
  nice-to-have; note it, skip in v1.

While closed and focused: Up/Down change `selected` directly (standard combo
behavior, great for quickly cycling light types).

### Inspector composition

`labeledRow` (part 04) + `Dropdown` gives the enum property row. For ECS enum
fields the editor does:

```zig
var idx: usize = @intFromEnum(light.kind);
if (kind_dropdown.update(state, std.meta.fieldNames(LightKind), &idx))
    light.kind = @enumFromInt(idx);
```

## Implementation steps

1. `widgets/dropdown.zig`: closed control build + hover/focus sync.
2. Open path: popup + item rows + selected/highlight styling; item click
   selection.
3. External-close detection and state cleanup.
4. Keyboard nav (gated on part 01), including closed-state cycling.
5. Exports; adopt in the editor inspector for one real enum.

## Testing

- Click opens: popup exists, item count matches, selected row styled.
- Click item 2: `selected == 2`, update returned true once, popup gone.
- Click-away closes without changing `selected`.
- Reopen after close works (fresh nodes, stale ids resolve null).
- Down/Down/Enter selects index 2 from 0; popup scroll target moves when
  highlighted row exits the viewport.
- Closed + focused + Down increments `selected` and returns true.
