# 04 — Checkbox & Toggle Switch

**Depends on:** nothing (better with 01 for Space-to-toggle)

## Why essential

Boolean properties are everywhere in an editor: component enabled flags,
`cast_shadows`, `visible`, physics `is_trigger`, editor settings, layer
filters in the console. The inspector cannot render a single component
without this widget.

## Design

These are the simplest stateful-looking widgets, and they don't actually need
retained widget structs — the *app* owns the `bool`; the widget is a pure
function pair in the existing `button.zig` style: build once, then poll +
sync each frame.

```zig
// src/ui/widgets/checkbox.zig
pub const Checkbox = struct {
    node: types.NodeId,        // clickable row: box + label
    box: types.NodeId,         // the square
    mark: types.NodeId,        // inner check mark (filled rounded rect)
};

pub fn checkbox(ui: *Ui, parent: types.NodeId, label_text: []const u8) !Checkbox;

/// Poll-and-sync: flips *value on click, then makes visuals match *value
/// (whichever side changed it — user click or app code). Returns true when
/// the click flipped it this frame.
pub fn checkboxUpdate(ui: *Ui, cb: Checkbox, value: *bool) bool;
```

### Structure & visuals (compose, no new paint commands)

- `node`: `direction = .row`, `gap = theme.space.md`, `interactive = true`,
  transparent background, hug sizing — the whole row (box *and* label) is the
  click target, matching every OS convention.
- `box`: fixed `16×16`, `radius = .control` scaled down (4 px), unchecked:
  `background = .control`, `border = .stroke`; checked: `background = .accent`,
  `border = .accent`.
- `mark`: a smaller centered rounded rect (`8×8`, `background = .text`) shown
  only when checked. A real ✓ glyph can come later via an icon font; a filled
  inner square reads clearly at editor sizes and needs zero new rendering.
  (Alternative: set the mark node's text to "✓" — works today via the glyph
  atlas if the font covers U+2713.)
- Label: standard text node, `.text` color, `theme.font.body`.

`checkboxUpdate` logic:

```zig
pub fn checkboxUpdate(ui: *Ui, cb: Checkbox, value: *bool) bool {
    const clicked = input.buttonClicked(ui.input, cb.node);
    if (clicked) value.* = !value.*;
    syncVisuals(ui, cb, value.*);   // only touches style + dirty.paint on change
    return clicked;
}
```

`syncVisuals` compares the target colors/visibility with the current node
state and only writes + sets `dirty.paint` when different, so idle frames
stay clean (convention #4 in the README). Because `input.buttonClicked`
currently keys off `NodeKind == .button` hover styling in `core/paint.zig`
but *click* detection is kind-agnostic (`input.clicked` works for any
interactive node), create `node` as `.panel` and do hover feedback in
`syncVisuals` via `input.nodeHovered` (lighten the box border on hover).

### Space-to-toggle (with part 01)

If `ui.input.focused == cb.node` and `keyPressed(.space)`, treat as a click.
Set `flags.focusable = true` on `node` so Tab reaches it, and render a focus
ring (border color `.accent`) when `flags.focused`.

### Toggle switch

Same state model, different chrome — used for prominent on/off (play-mode
overlays, settings). Pill track (`24×14`, `radius = .round`) + knob dot
(`10×10` circle via `radius = .round`), knob x animated:

```zig
pub const Toggle = struct { node, track, knob: types.NodeId, anim_t: f32 };
pub fn toggle(ui: *Ui, parent: types.NodeId, label_text: []const u8) !Toggle;
pub fn toggleUpdate(ui: *Ui, tg: *Toggle, value: *bool) bool;
```

Animate `anim_t` toward 0/1 with the same exponential-approach used for
scrolling (`ui_context.zig scrollStep`): `t += (target - t) * (1 - exp(-rate*dt))`,
writing the knob's absolute-layout margin each frame *while animating only*
(when `|target - t| < 0.01`, snap and stop dirtying). Track background lerps
`.control → .accent`. `Toggle` is passed by pointer to `toggleUpdate` only
because of `anim_t`; there is still no ownership/deinit (nodes are destroyed
with their parent panel like all other widgets).

### Inspector composition

The inspector's "component enabled" row is `checkbox` with an empty label plus
the component name as a section header — no special casing needed. Provide a
`labeledRow(ui, parent, label) !NodeId` helper in `primitives.zig` (label on
the left at fixed width ≈ 96 px, control area `fill` on the right) since parts
05/06/10 all want the same two-column inspector row.

## Implementation steps

1. `widgets/checkbox.zig`: build + update + syncVisuals.
2. Toggle in the same file (shares syncVisuals color logic).
3. Hover feedback via `nodeHovered` (no `paint.zig` changes).
4. Optional part-01 hookups behind `focusable` flag.
5. `labeledRow` helper in `primitives.zig`; exports in `widgets.zig`/`root.zig`.

## Testing

- Synthetic click on the row flips the bool and returns true exactly once
  (press + release inside, mirroring `input.zig`'s click semantics).
- App-side mutation of the bool (no click) updates `mark.flags.visible` on
  the next update and marks paint dirty that frame only — the frame after is
  clean (assert via `drawData().generation` stability, like the existing
  idle-frame test in `core/ui_context.zig`).
- Toggle animation converges: after N frames with fixed dt, knob margin equals
  the on-position and further updates stop changing `generation`.
