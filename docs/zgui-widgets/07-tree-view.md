# 07 — Tree View (Scene Hierarchy / Asset Browser)

**Depends on:** 01 (keyboard nav); pairs with 09 for very large trees

## Why essential

The scene hierarchy panel *is* a tree view: entities with children, expand/
collapse, click-to-select (driving the inspector), rename, and drag-to-
reparent. The asset browser's folder pane is the same widget. This is the
biggest single widget in the set and the heart of `zephyr-editor/src/ui/scene.zig`.

## Design

### Data contract: the app owns the tree

The editor's scene lives in the ECS; assets live in the asset database. The
widget must not mirror ownership — it renders a caller-provided view each
frame and keeps only *UI* state (expansion, selection, scroll, drag):

```zig
// src/ui/widgets/tree_view.zig
pub const ItemId = u64;   // app-defined stable id (entity id, asset id hash)

pub const Item = struct {
    id: ItemId,
    label: []const u8,
    depth: u16,            // indentation level
    has_children: bool,
    icon_color: ?theme.ColorRole = null,   // dot before label (entity kind)
};

/// The app walks its own hierarchy pre-order, *skipping children of
/// collapsed items* (queried via isExpanded), and appends visible rows.
pub const TreeView = struct {
    node: types.NodeId,               // scrollable column, focusable
    rows: std.ArrayList(RowNodes) = .empty,   // pooled row widgets
    expanded: std.AutoHashMap(ItemId, void),
    selected: std.AutoHashMap(ItemId, void),  // multi-select
    anchor_item: ?ItemId = null,              // shift-range anchor
    drag: DragState = .none,

    pub fn init(ui: *Ui, parent: types.NodeId) !TreeView;
    pub fn deinit(self: *TreeView, ui: *Ui) void;
    pub fn isExpanded(self: *const TreeView, id: ItemId) bool;
    pub fn update(self: *TreeView, ui: *Ui, items: []const Item) !Output;
};

pub const Output = struct {
    selection_changed: bool = false,
    activated: ?ItemId = null,        // double-click / Enter → focus in viewport
    toggled: ?ItemId = null,          // expand/collapse happened (app re-walks next frame)
    reparent: ?struct { moved: ItemId, new_parent: ?ItemId, before: ?ItemId } = null,
};
```

This flat-`Item`-slice contract deliberately matches how part 09's virtualized
list thinks, so a later "virtualized tree" is a merge, not a rewrite.

### Row pooling & sync

`update` reconciles `rows` against `items` by index (not by id — rows are
dumb visuals):

- Grow: create row node sets (row panel → arrow glyph node, icon dot, label)
  and append to `node`.
- Shrink: `tree.destroyNode` extras (or hide them — destroy is fine, node
  slots are recycled via the free list in `core/tree.zig`).
- Sync each row: indentation as `padding.left = base + depth * 16`, arrow
  text "▸"/"▾"/"" (`setText` no-ops when unchanged), label, selected
  background (`.accent_soft`), hover background (`.panel_soft` via
  `nodeHovered`). Only write style + `dirty.paint` on actual change.

A map `row_index → ItemId` (just the parallel `items` slice, kept for the
frame) resolves hits back to app ids.

### Interaction

- **Expand/collapse**: click on the arrow node (it's its own interactive
  node, so no x-position math), or double-click row with `has_children`,
  or Left/Right keys on the selected row (Left on an expanded item collapses,
  on a collapsed item selects the parent — standard tree UX; parent = nearest
  earlier item with smaller depth). Mutate `expanded`, set `Output.toggled`;
  the *app* passes a re-walked slice next frame. One frame of latency,
  invisible.
- **Selection**: click selects (clears others), Ctrl+click toggles,
  Shift+click selects the contiguous index range from `anchor_item`.
  Up/Down move selection (with part 01, when `input.focused == self.node`);
  Shift+Up/Down extend. `selection_changed` tells the editor to refresh the
  inspector.
- **Activate**: Enter or double-click → `Output.activated` (editor frames the
  entity in the viewport).
- **Rename** is *not* in the widget: the editor opens a small popup (02) with
  a text field (03) anchored to the row on F2. Keeps the tree widget lean.

### Drag-to-reparent

```zig
const DragState = union(enum) {
    none,
    pending: struct { item: ItemId, press_pos: types.Vec2 },
    dragging: struct { item: ItemId },
};
```

- Press on a row → `pending`; becomes `dragging` after 4 px of movement
  (`mouseDelta` accumulation), so plain clicks never jitter into drags.
- While dragging: hovered row shows a drop hint — reuse the row's border:
  `border_edges = .{ .top = 2 }` (insert before), `.bottom = 2` (insert
  after), or full border (drop *onto* = make child), chosen by which third of
  the row height the cursor is in. A ghost label following the cursor can be
  a popup-layer node (02) but is optional polish.
- Release over a valid target → emit `Output.reparent` with
  `new_parent`/`before` derived from the drop zone; the **app** performs the
  actual ECS reparent (and validates — e.g. refuses dropping an item into its
  own descendant; the widget can pre-filter this since depth+order encodes
  the subtree: descendants of row i are the following rows with greater
  depth).
- Escape or release outside cancels.

The docking system (`docking/dock_manager.zig`) already implements
press/drag/preview/drop for tabs — mirror its structure and thresholds for
consistency.

### Scrolling

`node` uses `overflow_y = .scroll`; wheel scrolling and clamping already work
(`core/ui_context.zig`). Keyboard selection scrolls the row into view by
adjusting `scroll_target_offset.y` (animated for free). For scenes beyond a
few thousand visible rows, swap the row pool for part 09's windowed variant —
the `Item` slice contract is already virtualization-ready.

## Implementation steps

1. Struct, row pooling, sync pass (expansion/selection styling), flat-walk
   helper documented for the app side.
2. Mouse: arrow toggle, selection modes, double-click activate.
3. Keyboard nav (part 01): Up/Down/Left/Right/Enter/F2 passthrough, scroll
   into view.
4. Drag-to-reparent with drop-zone borders and subtree pre-filter.
5. Exports; adopt in `zephyr-editor/src/ui/scene.zig`: walk the ECS
   hierarchy → `Item` slice → drive selection into the inspector.

## Testing

- Sync: 3-item slice creates 3 rows; collapsing (shorter slice next frame)
  destroys extras; re-expanding recreates; unchanged slice keeps
  `drawData().generation` stable.
- Arrow click emits `toggled` and flips `isExpanded`.
- Ctrl/Shift selection semantics over a 6-item slice.
- Drop-zone math: cursor in top/middle/bottom thirds yields before/onto/after.
- Subtree filter: dragging row 1 (depth 0) refuses drop onto row 2 (depth 1,
  its child).
