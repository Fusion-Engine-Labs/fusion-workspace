# 02 — Overlay / Popup Layer

## Why essential

Dropdowns (06), context menus and the menu bar (08), tooltips, and the color
picker popover (10) all need to draw *on top of everything* and *outside their
parent's clip rect*, and to dismiss when the user clicks elsewhere. zGUI has
no mechanism for any of that today:

- Paint order is strictly tree order (`core/paint.zig` walks children in
  order), and scrollable ancestors push scissor clips — a dropdown list opened
  inside a scrolling inspector would be clipped to the inspector.
- Hit testing (`core/input.zig hitTest`) is last-sibling-first, so "topmost"
  is "latest sibling of root".
- Nothing implements click-away dismissal or Escape-to-close.

The floating-window system (`windowing/window_manager.zig`) solves z-order for
dockable windows, but popups are lighter: one at a time (plus a submenu
chain), auto-dismiss, anchored to a widget rather than freely dragged. They
deserve their own small manager.

## Design

### Overlay root

`Ui` owns one extra node, created in `Ui.init`:

```zig
overlay_root: types.NodeId,   // absolute-positioned, fill, transparent
```

- `style.direction = .absolute`, `width/height = .fill`, no background.
- `flags.visible = true`, `flags.interactive = false` — the overlay root
  itself is transparent to hit testing; only popup panels inside it are hit.
- `Ui.endFrame` (or `beginFrame`) re-appends it: `tree.appendChild(root,
  overlay_root)`. `UiTree.appendChild` is already a no-op when the node is
  the last child, so this costs nothing in the steady state and guarantees
  the overlay always paints last / hits first even if the app appended panels
  to root after init.

Children of `overlay_root` are positioned absolutely in window coordinates
(the absolute layout mode in `core/layout.zig` already supports this via
`margin.left/top` as x/y — popups set their margins to the computed screen
position).

### PopupManager (`src/ui/overlay/popup.zig`)

Retained manager owned by `Ui` (simplest for consumers; dropdown/menu widgets
grab it via `ui.popups`):

```zig
pub const PopupId = u32;

pub const Anchor = struct {
    rect: types.Rect,              // usually the opening widget's bounds
    placement: enum { below, above, right, left, at_point } = .below,
    gap: f32 = 4,
};

pub const PopupFlags = packed struct {
    close_on_click_away: bool = true,
    close_on_escape: bool = true,
    /// Menus: hovering siblings switches submenus (part 08 uses this).
    is_submenu: bool = false,
};

pub const Popup = struct {
    id: PopupId,
    node: types.NodeId,            // panel parented to overlay_root
    owner: types.NodeId,           // widget that opened it (its rect re-anchors on relayout)
    anchor: Anchor,
    flags: PopupFlags,
    parent_popup: ?PopupId,        // submenu chain
};

pub const PopupManager = struct {
    pub fn open(self: *PopupManager, ui: *Ui, owner: types.NodeId, anchor: Anchor, flags: PopupFlags) !PopupId;
    pub fn contentNode(self: *PopupManager, id: PopupId) types.NodeId;  // build children under this
    pub fn close(self: *PopupManager, ui: *Ui, id: PopupId);            // closes its submenu chain too
    pub fn closeAll(self: *PopupManager, ui: *Ui) void;
    pub fn isOpen(self: *const PopupManager, id: PopupId) bool;
    /// Called by Ui once per frame, after routePointerState.
    pub fn update(self: *PopupManager, ui: *Ui) void;
};
```

`open` creates a panel node under `overlay_root` (themed: `background =
.card`, `border = .stroke`, `radius = .control`, small padding — see
`theme.zig` roles) and returns the id; the caller builds arbitrary content
under `contentNode`. `close` calls `tree.destroyNode` on the panel, which
recursively destroys content (`core/tree.zig destroyNode` already handles
children and frees text).

### Positioning & clamping

Popups size themselves with normal layout (`hug`), so placement runs *after*
layout. In `PopupManager.update` (called from `Ui.endFrame` after the layout
pass, before paint):

1. Read the popup panel's laid-out size (`node.bounds.w/h`).
2. Compute the target position from `anchor` (e.g. `below`: `x = anchor.rect.x`,
   `y = anchor.rect.y + anchor.rect.h + gap`).
3. Clamp to the window: flip `below → above` if it would cross the bottom
   edge, then clamp x/y into `[0, window_size - size]`.
4. Write `style.margin.left/top`; if changed, mark `dirty.layout` so the
   second (scroll) layout pass in `endFrame` picks it up. In practice a popup
   opens at the right place on the frame after `open()` — one frame of
   latency is invisible, or the caller can pass a pre-measured size to avoid
   it.

### Dismissal rules

In `PopupManager.update`, using existing `InputState`:

- **Click-away**: on `mouse_pressed[0]` or `[1]`, if the hit-tested node
  (`input.hovered` at press time) is not a descendant of any open popup's
  node *and* not the popup's `owner` (otherwise the opening click/toggle
  fights the dismissal), close popups with `close_on_click_away` —
  outermost-first so a click inside submenu A of menu B keeps both open.
  Descendant check = walk `parent` links up; nodes are shallow, this is fine.
- **Escape**: with part 01, `keyPressed(.escape)` closes the innermost popup
  with `close_on_escape` (one level per press, like every desktop UI).
- **Owner destroyed / relayout**: if `tree.get(owner) == null`, close.

The mouse-capture question ("clicking through a popup onto a button behind
it") is already handled by hit-test order: the popup panel is hit first, so
the button never sees hover/click.

### Tooltips (same layer, no manager entry)

Tooltip = a popup with `close_on_click_away = false` that the *app* opens
after `input.hovered` has rested on a node for N ms and closes when hover
leaves. Provide the timing helper in the same file:

```zig
pub const TooltipState = struct {
    hovered_node: types.NodeId = types.invalid_node,
    hover_time: f32 = 0,
    popup: ?PopupId = null,
    pub fn update(self: *TooltipState, ui: *Ui, delay: f32) ?types.NodeId; // returns node needing a tooltip
};
```

## Implementation steps

1. `overlay/popup.zig` with the types above; wire `popups: PopupManager` and
   `overlay_root` into `Ui.init/deinit/endFrame` (`core/ui_context.zig`).
2. Positioning pass in `update` (pure math + margin writes).
3. Dismissal: click-away via ancestor walk, Escape via part 01 (guard with
   `if` so this part compiles before 01 lands).
4. Themed default popup chrome; export `Anchor`, `PopupFlags`, `PopupId` from
   `src/root.zig`.
5. `TooltipState` helper.

## Testing

- Open a popup anchored to a node near the bottom-right corner; after one
  frame its bounds stay fully inside `window_size` (flip + clamp).
- Popup paints above a later-added sibling panel: assert overlay_root is
  root's `last_child` after an `endFrame` that appended another panel.
- Synthetic click inside popup → stays open; click outside → closed and its
  node no longer resolves (`tree.get == null`).
- Submenu chain: closing the parent closes the child.
- Owner destroyed → popup closes on next update.
