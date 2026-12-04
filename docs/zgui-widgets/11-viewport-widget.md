# 11 — Viewport Widget (Scene View)

**Depends on:** 01 (focus/capture); composes with the renderer plans (`docs/renderer/`)

## Why essential

The scene viewport is the most important "widget" in the editor: it displays
the engine-rendered frame and must arbitrate input between UI and game/scene
camera. zGUI already has 90 % of the display side — the `image` widget
(`widgets/image.zig`) draws an arbitrary `texture_id`, and the editor already
renders the scene into an offscreen framebuffer
(`zephyr-runtime/src/core/application.zig` passes one for the viewport
panel). What's missing is the *contract*: sizing, input forwarding, capture,
and pick coordination. Today `zephyr-editor/src/ui/viewport.zig` +
`scene_input.zig` hand-roll rectangle checks; this widget makes that a
reusable component.

## Design

```zig
// src/ui/widgets/viewport.zig
pub const Viewport = struct {
    node: types.NodeId,           // interactive + focusable image node
    hovered: bool = false,
    captured: bool = false,       // camera-fly mode owns the mouse

    pub fn init(ui: *Ui, parent: types.NodeId) !Viewport;
    /// Call with the texture for THIS frame + the frame's input; returns
    /// what the engine side needs to know.
    pub fn update(self: *Viewport, ui: *Ui, texture_id: u32) Output;
};

pub const Output = struct {
    /// Size in pixels the engine should render at (bounds × dpi scale).
    /// Non-null only when it changed → engine resizes its framebuffer.
    resize: ?types.Vec2 = null,
    /// Mouse position in viewport-local pixels, when hovered.
    local_mouse: ?types.Vec2 = null,
    /// Left-click that should become a picking ray (click, not drag).
    pick: ?types.Vec2 = null,
    /// True while the camera owns input (RMB held / fly mode).
    camera_active: bool = false,
    focused: bool = false,
};
```

### Display: texture, sizing, DPI

- `node` is an image node (`widgets/image.zig setImage`) with `width/height =
  .fill` inside its dock panel, `radius = theme.radius(.viewport)`, and
  **flipped V**: engine FBOs are bottom-up in GL, so `uv0 = {0,1}, uv1 =
  {1,0}` — do it here, not in the engine.
- Each `update`, compare `node.bounds` (× `ui.text_raster_scale`-style DPI
  factor supplied by the platform) with the last reported size; when changed
  by ≥1 px, emit `Output.resize`. The engine recreates/resizes the FBO and
  calls `setImage` with the (possibly new) texture id next frame.
  Debounce-free is fine: dock resizing already re-layouts continuously and
  FBO realloc per frame during a drag is acceptable at editor scale (the
  renderer plans add pooling later).
- Aspect handling is *fill* — the camera aspect follows the panel, which is
  what every engine editor does.

### Input arbitration (the actual point of this widget)

Three regimes, driven per frame from existing `InputState` + part 01:

1. **UI regime** (default): viewport is just another widget; clicks focus it
   (`focusable = true`), hover reports `local_mouse` (for the status bar's
   "x,y" readout and hover highlights).
2. **Pick**: left press+release inside with < 4 px movement and no camera
   activity → `Output.pick` with viewport-local coordinates. The *editor*
   turns that into a ray / id-buffer lookup (renderer plan 05 adds the
   picking pass; until then it ray-casts AABBs).
3. **Camera regime**: right-button press while hovered → `captured = true`
   until release. While captured:
   - `Output.camera_active = true`; the editor routes WASD/mouse-delta to
     `editor_camera.zig` and *ignores* `pick`.
   - The widget calls `ui.requestCursor(...)` — but true FPS-style capture
     needs cursor lock, which the platform layer lacks. Add to
     `platform/platform.zig`: `setCursorMode(mode: enum { normal, disabled })`
     (GLFW: `GLFW_CURSOR_DISABLED`, gives unbounded deltas; zephyr runtime
     forwards to its window layer). The widget sets `disabled` on capture,
     `normal` on release.
   - Keyboard: capture must win over UI focus. With part 01, the editor
     checks `viewport_output.camera_active` *before* dispatching shortcuts,
     and `Ui.inputCapture().wants_keyboard` is overridden by the app in this
     state (the engine-facing rule: while camera_active, the game/editor
     camera consumes keys even though a UI node technically has focus).

The regime logic is ~40 lines over `mousePressed/mouseDown/mouseReleased/
nodeHovered/mouseDelta` — all existing.

### Play-mode passthrough

When the editor enters play mode with the game consuming input, the viewport
switches to *passthrough*: every event that hit-tests to the viewport node is
handed to the game (translated to local coordinates), and `pick` is disabled.
Expose as a flag:

```zig
pub const Mode = enum { edit, play_passthrough };
mode: Mode = .edit,
```

In `play_passthrough`, `update` reports `local_mouse` + a `wants_game_input:
bool` (true while hovered/focused), and the zephyr runtime feeds its normal
game-input path from the platform events, gated on that flag — this is
exactly what `Ui.inputCapture()` was built for
(`core/ui_context.zig InputCapture`): UI panels still steal the mouse when
hovered, the viewport explicitly does not.

### Overlay children

Gizmo toolbars, the "Perspective/Top/Front" dropdown (06), FPS stats — these
are ordinary zGUI nodes parented to `node` positioned with absolute layout
margins; they hit-test *before* the viewport image (later siblings win in
`core/input.zig hitTest`... they are children, which also win), so buttons
over the scene work with zero special cases. Document this as the intended
pattern; no code needed.

## Implementation steps

1. `widgets/viewport.zig`: node setup (flipped UVs, fill, focusable), resize
   reporting with DPI factor.
2. Regime state machine: hover/local coords, pick with drag threshold,
   RMB capture.
3. `setCursorMode` in `platform/platform.zig` + GLFW + zephyr backends.
4. Play-mode passthrough flag + `wants_game_input`.
5. Exports; replace the hand-rolled logic in
   `zephyr-editor/src/ui/viewport.zig` / `scene_input.zig` with this widget.

## Testing

- Resize reporting: change the dock layout → one `resize` output with the
  new pixel size; stable layout → null.
- Pick: press+release with 2 px delta yields `pick` in local coords
  (window pos − bounds origin); 10 px drag yields none.
- Capture: RMB press sets `camera_active` through release even when the
  cursor exits bounds mid-drag (active-node semantics); pick suppressed while
  captured.
- Passthrough mode never emits `pick` and reports `wants_game_input` only
  while hovered.
- UV flip: image node's uv0/uv1 as expected after init.
