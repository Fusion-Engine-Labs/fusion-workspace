# 09 — Virtualized List

**Depends on:** nothing (uses existing scroll); feeds back into 07 for huge trees

## Why essential

The console panel receives thousands of log lines per session; the asset
browser can hold tens of thousands of entries; profiler and search-results
views are similar. Creating a retained node per row would explode the node
tree (layout walks every node — `core/layout.zig` and the per-frame dirty
scans in `Ui.endFrame` iterate `tree.nodes.items`), and the README's dirty-
tracking win would drown in bookkeeping. The standard answer is windowing:
only the ~40 rows intersecting the viewport exist as nodes, recycled as the
user scrolls.

## Design

### Contract

Fixed row height in v1 — it makes every computation O(1) and covers consoles,
asset lists, and profiler rows. (Variable heights need a prefix-sum tree;
note as future work.)

```zig
// src/ui/widgets/virtual_list.zig
pub const VirtualList = struct {
    node: types.NodeId,       // viewport: overflow_y = .scroll, clipped
    content: types.NodeId,    // tall child that gives the scrollbar its range
    rows: std.ArrayList(RowSlot) = .empty,   // pooled visible rows
    first_visible: usize = 0,
    row_height: f32,
    stick_to_bottom: bool = false,   // console tail-follow

    pub fn init(ui: *Ui, parent: types.NodeId, row_height: f32) !VirtualList;
    pub fn deinit(self: *VirtualList, ui: *Ui) void;

    /// binder fills a row's pooled nodes for item `index`.
    pub fn update(
        self: *VirtualList,
        ui: *Ui,
        item_count: usize,
        binder: anytype,   // fn (ui: *Ui, row: RowSlot, index: usize) !void
    ) !void;

    pub fn scrollToItem(self: *VirtualList, ui: *Ui, index: usize) void;
    pub fn clickedItem(self: *const VirtualList, ui: *const Ui) ?usize;
};

pub const RowSlot = struct {
    panel: types.NodeId,   // absolute-positioned row container
    label: types.NodeId,   // default single text child; binder may add more once
};
```

The caller owns the data (log ring buffer, asset table) and only materializes
strings for the rows the binder is asked about — this is what makes 10⁶ items
free.

### How it maps onto existing scroll machinery

The existing wheel/clamp/animate path (`core/ui_context.zig`) works off
`node.layout.content_size` versus viewport bounds. Exploit it instead of
reimplementing:

- `content` is a single non-interactive child with
  `height = .{ .px = row_height * item_count }` and `width = .fill`. Updating
  that one style field when `item_count` changes gives correct clamping,
  wheel scrolling, and smooth animation with zero new scroll code.
- Row slots are children of `node` (not `content`), `direction = .absolute`
  positioning via margins, so they don't affect content size. The viewport
  clips (`overflow_y = .scroll` already forces clipping in
  `core/paint.zig buildPaintList`).

Each `update`:

```zig
const scroll_y = ui.tree.getConst(self.node).?.scroll_offset.y;
const viewport_h = ui.tree.getConst(self.node).?.bounds.h;
const needed = @min(item_count, @as(usize, @intFromFloat(viewport_h / self.row_height)) + 2);
const first = @min(item_count -| needed,
    @as(usize, @intFromFloat(@max(0, scroll_y) / self.row_height)));
```

Grow/shrink the pool to `needed` (creation is rare — only on viewport
resize). Then for each slot `i`, its item index is `first + i`; position it at
`margin.top = @as(f32,(first+i)) * row_height - scroll_y` **relative to the
viewport**, and call `binder` to fill content. Binding uses `setText`
(no-op on same text) so *scrolling by less than a row* and *idle frames*
re-bind to identical content for free.

Note an important subtlety: scroll offsets translate children in
`core/layout.zig` already; since row slots live in the scrolling node, either
(a) position rows in content space (`margin.top = index * row_height`) and
let the existing scroll translation move them — preferred, zero math — or
(b) exclude them from translation. Take (a): slots get content-space
positions and the built-in offset does the rest; the `- scroll_y` term above
disappears.

### Tail-follow (console)

When `stick_to_bottom` and the user was at the bottom last frame
(`scroll_target_offset.y >= max_scroll - epsilon` before new items), keep
`scroll_target_offset.y = max_scroll` after `item_count` grows. Any manual
wheel-up breaks the stickiness until the user returns to the bottom —
standard terminal behavior, and it falls out of the epsilon check.

### Selection / interaction

Row panels are `interactive = true`. `clickedItem` maps `input.clicked`
against current slots → `first + slot_index`. Selection *state* belongs to
the caller (console: none; asset browser: a set, styled through the binder).

### Scrollbar (small, shared)

Wheel-only scrolling is poor UX for 10⁵ rows. Add a minimal scrollbar as its
own primitive usable by any scroll node (`widgets/scrollbar.zig`): a 6 px
overlay track on the right edge of the viewport + thumb panel sized
`viewport_h * viewport_h / content_h`, draggable with the slider-style
absolute mapping from part 05, writing `scroll_target_offset.y`. Fade it in
on hover/scroll via background alpha. The tree view (07) and inspector reuse
it as-is.

## Implementation steps

1. `virtual_list.zig`: pool + window math + content-height sync, binder
   protocol.
2. Tail-follow and `scrollToItem` (sets `scroll_target_offset.y`, letting the
   animation play).
3. `clickedItem`; per-slot extra-node support (binder builds once per slot,
   guarded by a `bound_extra: bool` on RowSlot).
4. `scrollbar.zig` shared primitive; attach to VirtualList by default.
5. Exports; adopt in `zephyr-editor/src/ui/console.zig` backed by a ring
   buffer of log lines.

## Testing

- 100k items, viewport of 10 rows: node count stays ≤ pool size + fixed
  chrome (assert via `ui.stats.node_count`).
- Scroll to offset `k * row_height`: binder called with indices
  `[k, k+needed)`; slot content-space margins correct.
- Idle frame after binding identical content: `drawData().generation`
  unchanged.
- Tail-follow: at bottom, +100 items keeps target at max; after wheel-up,
  +100 items does not.
- `item_count` shrinking below current scroll clamps (existing clamp path).
