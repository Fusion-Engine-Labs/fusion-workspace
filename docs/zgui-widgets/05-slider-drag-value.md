# 05 — Slider & Drag-Value Field

**Depends on:** 01 (keyboard); 03 (text field, for type-to-edit)

## Why essential

Numeric editing is the core loop of an inspector: position/rotation/scale,
light intensity and range, camera FOV, material roughness. Editors need two
forms:

- **Slider** — bounded values with a visible range (roughness 0–1, FOV).
- **Drag-value** — the ImGui `DragFloat` pattern: a compact field you scrub
  horizontally to change, click to type into. This is the right control for
  unbounded values (positions) and is what `Vec3` rows are made of.

## Design

### Shared value model

```zig
pub const ValueOptions = struct {
    min: f32 = -std.math.floatMax(f32),
    max: f32 = std.math.floatMax(f32),
    speed: f32 = 0.1,          // drag-value: units per pixel (pre-modifier)
    step: f32 = 0,             // 0 = continuous; else snap to multiples
    format: enum { auto, int } = .auto,   // "%.3g"-style trim vs integer
};
```

Modifier scaling during scrub (with part 01's `input.mods`): Shift ×10,
Alt ×0.1 — muscle memory from every DCC tool.

### Slider

```zig
// src/ui/widgets/slider.zig
pub const Slider = struct {
    node: types.NodeId,     // interactive track container (row, fill width)
    fill: types.NodeId,     // filled portion, .accent
    knob: types.NodeId,     // circle, absolute-positioned
    value_label: types.NodeId,
    dragging: bool = false,
};

pub fn slider(ui: *Ui, parent: types.NodeId, options: ValueOptions) !Slider;
pub fn sliderUpdate(ui: *Ui, s: *Slider, value: *f32, options: ValueOptions) bool; // true when changed
```

Interaction, all with existing `InputState` primitives:

- `mousePressed(.left)` while `nodeHovered(node)` → `dragging = true` and
  jump the value to the click position (`(mouse_x - track_x) / track_w`
  mapped to `[min, max]`, then `step`-snapped).
- While `dragging` and `mouseDown(.left)` → same mapping from current
  `mouse_pos.x` (uses absolute position, not deltas, so it never drifts).
  `input.active` stays on the node while the button is held (set in
  `routePointerState`), so dragging keeps working when the cursor leaves the
  track — the classic slider feel.
- `mouseReleased(.left)` → `dragging = false`.

Sync pass (same only-write-on-change discipline as part 04): knob margin and
fill width from `(value - min) / (max - min)`, label via
`std.fmt.bufPrint` + `tree.setText` (no-ops when the formatted text is
unchanged). Return true when the value changed this frame — app writes it
back to the component and marks the scene dirty.

### Drag-value

```zig
pub const DragValue = struct {
    node: types.NodeId,          // control-styled box: label row is up to the app
    text_node: types.NodeId,     // shows formatted value
    mode: enum { idle, scrubbing, editing } = .idle,
    accum: f32 = 0,              // sub-step accumulator while scrubbing
    edit: ?TextField = null,     // lazily created on click-to-edit
};

pub fn dragValue(ui: *Ui, parent: types.NodeId, options: ValueOptions) !DragValue;
pub fn dragValueUpdate(ui: *Ui, d: *DragValue, value: *f32, options: ValueOptions) bool;
```

State machine in `dragValueUpdate`:

- **idle**: hover → `ui.requestCursor(.resize_x)` (cursor plumbing already
  exists in `ui_context.zig`). On press, snapshot `mouse_pos.x` but don't
  commit to scrubbing yet.
- press → **scrubbing** once `|mouse_x - press_x| > 3` px (a dead zone so
  click-to-edit is reachable); each frame add
  `mouseDelta().x * speed * modifier` to `accum`, fold whole `step`s into the
  value, clamp to `[min, max]`.
- release with total movement ≤ 3 px → **editing**: create/show the embedded
  `TextField` (part 03) pre-filled with the full-precision value,
  `selectAll()`, focus it. `.submitted` → parse with `std.fmt.parseFloat`
  (reject NaN; clamp), `.canceled`/blur → discard; both return to idle and
  destroy the field's nodes.
- Scrubbing intentionally does **not** capture the OS cursor (no wrap-around
  at screen edges) in v1; `speed` plus modifiers covers editor ranges. Note
  this as a future GLFW `GLFW_CURSOR_DISABLED` enhancement.

### Vec3 row (the inspector workhorse)

```zig
pub const Vec3Row = struct { x: DragValue, y: DragValue, z: DragValue };
pub fn vec3Row(ui: *Ui, parent: types.NodeId, label: []const u8, options: ValueOptions) !Vec3Row;
pub fn vec3RowUpdate(ui: *Ui, row: *Vec3Row, value: *[3]f32, options: ValueOptions) bool;
```

Built on part 04's `labeledRow`: label at fixed width, then three drag-values
with `width = .fill` and colored 3 px left borders (X `.danger`, Y `.success`,
Z `.accent` — the industry-standard axis colors already in the palette).
`zephyr-editor/src/ui/inspector.zig` then renders a Transform as three
`vec3Row`s and writes changed values back through its ECS accessors.

## Implementation steps

1. Pure helpers: value↔ratio mapping, step snap, float formatting
   (`formatValue(buf, value, options)`) — unit-test first.
2. `slider.zig`: build + update.
3. `drag_value.zig`: state machine; editing mode gated on part 03 being
   available (compile-time import), scrubbing works without it.
4. `vec3Row` composition; exports; adopt in the editor inspector for
   Transform.

## Testing

- Mapping math: min/max/step edge cases, degenerate `min == max`.
- Headless slider: press at 25 % of track width sets value to
  `min + 0.25 * range` (after snap); drag beyond the right edge clamps to max.
- Drag-value: 2 px press-release enters editing (field node exists, focused);
  10 px scrub changes value by `10 * speed` and never enters editing;
  Shift multiplies by 10.
- Sync discipline: unchanged value across frames leaves
  `drawData().generation` stable.
