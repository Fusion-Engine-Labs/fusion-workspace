# 08 — Context Menu & Menu Bar

**Depends on:** 02 (overlay/popup layer); 01 for shortcuts/Escape

## Why essential

Right-click is the editor's verb menu: "Add Child Entity", "Delete",
"Duplicate", "Create → Folder/Material/Scene" in the asset browser, "Reset"
on inspector properties. The menu bar (File/Edit/View/Build) is the
discoverable home for every command and its shortcut. Both are thin layers
over part 02 — the real content here is the *menu item model*.

## Design

### Menu model (declarative, comptime-friendly)

```zig
// src/ui/widgets/menu.zig
pub const MenuItem = union(enum) {
    action: struct {
        id: u32,                     // app-defined command id
        label: []const u8,
        shortcut: []const u8 = "",   // display only, e.g. "Ctrl+D"
        enabled: bool = true,
    },
    separator,
    submenu: struct {
        label: []const u8,
        items: []const MenuItem,
    },
};
```

Menus are described as `[]const MenuItem` — usually comptime constants in the
editor, with `enabled` patched per open (e.g. "Paste" only when the clipboard
has an entity). Dispatch is by returned `id`, not callbacks, matching the
poll style used everywhere else; the editor routes ids through its existing
command handling.

### MenuSession (one open menu chain)

```zig
pub const MenuSession = struct {
    root_popup: overlay.PopupId,
    open_chain: std.ArrayList(OpenLevel) = .empty,  // level 0 = root menu

    pub fn openAt(ui: *Ui, owner: types.NodeId, pos: types.Vec2, items: []const MenuItem) !MenuSession;   // context menu
    pub fn openBelow(ui: *Ui, owner: types.NodeId, items: []const MenuItem) !MenuSession;                 // menu bar
    /// Returns the chosen action id when one is clicked/Enter'd; closes itself
    /// on selection, click-away, or Escape. `null` while still open,
    /// `.closed` state queryable via isOpen().
    pub fn update(self: *MenuSession, ui: *Ui, items: []const MenuItem) ?u32;
    pub fn isOpen(self: *const MenuSession) bool;
};
```

Each level is a popup (part 02) whose content is a column of item rows:

- action row: label (`.text`, or `.text_muted` when disabled), spacer,
  shortcut label (`.text_muted`, right-aligned via row + fill spacer).
  Hover: `.accent_soft` background. Click when enabled → return `id`.
- separator: existing `divider` primitive.
- submenu row: label + "▸"; hovering it for 150 ms (or clicking) opens the
  child popup with `placement = .right`, `is_submenu = true`,
  `parent_popup =` current level. Moving hover to a *different* row of the
  parent level closes deeper levels (popup manager's chain-close from 02
  does the destruction; the session trims `open_chain`).

Keyboard (part 01): Up/Down move a highlight within the deepest level,
Right enters a submenu, Left closes one level, Enter activates, Escape
closes one level (manager behavior). Same highlight mechanics as the
dropdown (06) — factor the "highlightable column of rows" sync into a shared
private helper if it falls out naturally, but don't force it.

### Context menu usage pattern

```zig
// in the scene panel's frame update:
if (input.mousePressed(state.input, .right) and
    input.nodeHovered(state.input, row_node))
{
    self.menu = try MenuSession.openAt(state, row_node, state.input.mouse_pos, &entity_menu);
    self.menu_target = item_id;
}
if (self.menu) |*m| if (m.update(state, &entity_menu)) |cmd| {
    self.runEntityCommand(cmd, self.menu_target);
};
```

Note `mousePressed(.right)` already exists in `core/input.zig`; nothing new
needed for right-click except that `routePointerState` only tracks
active/clicked for the left button — context menus key off
`mousePressed(.right) + nodeHovered`, which works today.

### Menu bar

A `toolbar`-style row of flat buttons ("File", "Edit", …) pinned at the top:

```zig
pub const MenuBar = struct {
    node: types.NodeId,
    buttons: []types.NodeId,
    session: ?MenuSession = null,
    open_index: ?usize = null,

    pub fn init(ui: *Ui, parent: types.NodeId, titles: []const []const u8) !MenuBar;
    pub fn update(self: *MenuBar, ui: *Ui, menus: []const []const MenuItem) ?u32;
};
```

Behavior rules that make a menu bar feel right:

- Click a title → open its menu below (`openBelow`); click again → close.
- While any menu is open, *hovering* another title switches to that menu
  (no click needed). Implemented in `update`: if `session != null` and
  `nodeHovered(buttons[i])` with `i != open_index`, close + reopen.
- The open title gets `.panel_soft` background.

### Shortcut execution (not display)

Menu items *display* shortcut strings; actually firing Ctrl+D belongs to the
app: a simple table the editor iterates each frame with part 01's
`input.shortcut(mods, key)`, mapping to the same command ids. Keeping
execution out of the widget means shortcuts work when no menu exists on
screen. Provide `pub fn shortcutLabel(mods, key, buf) []const u8` helper for
consistent display strings.

## Implementation steps

1. `widgets/menu.zig`: item model, row rendering, single-level session over
   part 02, click dispatch.
2. Submenu chain: hover-intent timer (accumulate `ui.dt`), right placement,
   chain trimming.
3. Keyboard navigation.
4. `MenuBar` wrapper with hover-switching.
5. `shortcutLabel` helper; exports; adopt: entity context menu in the scene
   panel + a File/Edit menu bar row above the editor's toolbar.

## Testing

- Open at point, click action row → returns id, session closed, popup nodes
  destroyed.
- Disabled item click returns null and keeps the menu open.
- Hover submenu row past the intent delay opens level 1; hovering a sibling
  action row closes it.
- Menu bar: click "File" opens; hover "Edit" switches; Escape closes and
  clears the open title highlight.
- Right-click detection: synthetic `.mouse_down .right` over a row with the
  cursor moved there first (mouse_move event) triggers the open path.
