# Writing Custom Widgets

This page documents the conventions every Zest built-in widget follows.
When the library doesn't ship the widget you need, write your own using
the same shape — the framework's contracts (Theme, Style, focus
stamping, frame arena, event routing) all fall into place.

The smallest possible example lives at
[`src/widgets/example_toggle.zig`](../src/widgets/example_toggle.zig).
Fork it as a starting point.

---

## The Protocol

A widget is a generic type returning a struct:

```zig
pub fn MyWidget(comptime C: type) type {
    return struct {
        // visual identity + persistent state, with defaults
        style: Style(C) = .{},
        cursor: usize = 0,

        const Self = @This();

        pub fn handleKey(self: *Self, key: vaxis.Key, ...) void { ... }
        pub fn draw(self: ..., win: vaxis.Window, ..., theme: Theme(C)) void { ... }
    };
}
```

Three things live on the struct:

| Kind | Examples | Why on the struct |
|---|---|---|
| **Visual identity** | `style`, `glyph_set`, `cap_shape` | Set once at construction; never changes per frame. |
| **Persistent state** | `cursor`, `scroll_offset`, `frame_index`, `is_on` | The widget owns it; `update` and `draw` both read/write it. |
| **Per-frame data** | *(not stored here)* | Passed positionally to `draw` — the data the widget paints this frame. |

Persistent state has defaults so `MyWidget(C){}` is immediately usable;
apps that want a non-default starting state override at construction.

---

## Generic over `C`

Every widget is `Widget(comptime C: type) type`. The `C` parameter is
the caller's `Color` enum; the framework's built-in palette is one
option, an app-defined enum is another. Inside the returned struct,
style fields are typed `Style(C)` and the resolved style is read off
a `Theme(C)` at draw time. The same widget code composes with any
palette the app picks.

Tests pin the contract by running the widget against both the
built-in `Color` and a user-defined enum — see the
`Toggle(C): works with a user-defined color enum` test in
`example_toggle.zig`.

---

## `draw` signature

```zig
pub fn draw(
    self: Self,            // or *Self if draw mutates state
    win: vaxis.Window,     // always first
    primary_data: ...,     // optional, widget-specific
    focused: bool,         // optional, only if focused styling matters
    theme: Theme(C),       // always last (or last before opts)
    opts: WidgetOpts,      // optional, for variants
) ReturnType              // usually void; ?vaxis.Window / bool are allowed
                          // when the widget owns overlay chrome or is
                          // modal (see below).
```

Conventions:

- **Window first.** Every widget paints into a window the framework
  hands it; this is the only resource the widget actually owns at
  draw time.
- **Primary data is positional.** `ProgressBar` takes `fraction: f32`,
  `Sparkline` takes `values: []const f32`, `Table` takes `rows`. If
  the widget has no primary data, omit the parameter.
- **`focused: bool` is positional when it applies.** `List(C)` and
  `Table(C)` both take a `focused: bool` between the primary data
  and the theme so the widget can pick the right variant from a
  `WidgetTheme(C).selected` `ByFocus` pair. Widgets that don't
  render focus-aware chrome (`ProgressBar`, `Gauge`, `Sparkline`,
  `Spinner`, `TitleBar`) omit the parameter.
- **Theme last.** The active `Theme(C)` resolves `Style(C)` into the
  concrete `vaxis.Cell.Style` the widget writes.
- **Opts trailing.** A trailing `opts: WidgetOpts` struct is the
  pattern for label overlays, alignment hints, and other per-frame
  variations. See `ProgressBar.LabelOverlay`, `Gauge.Label`,
  `TitleBar.TitleOpts`.
- **`*Self` only when needed.** `self: Self` (const) is the default;
  use `*Self` when the widget mutates state during draw (`Table`
  adjusts `scroll_offset`, for example, and every mouse-aware
  widget records its `HitArea`).
- **Return type is usually `void`, but widgets that render *chrome
  around caller content* return `?vaxis.Window`** — the inner body
  window the caller draws into, or `null` when there isn't room.
  `Popup(C).draw` is the canonical example; a future `Scrollable(C)`
  or `Bordered(C)` wrapper would follow the same shape.

Every widget opens with a zero-size guard:

```zig
if (win.width == 0 or win.height == 0) return;
```

The framework hands out windows that may collapse to zero in either
dimension during resize; the guard is one line and avoids every
widget having to defend against it downstream.

---

## `handleKey` signature

```zig
pub fn handleKey(self: *Self, key: vaxis.Key, ...trailing args...) ReturnType
// ReturnType is usually `void`; modal widgets return `bool`.
```

- Takes `*Self` — key handling almost always mutates state.
- **Return `void` by default.** Apps route keys themselves; the
  widget reports state changes through its public fields, not a
  return value. `List` and `Table` both follow this shape.
- **Return `bool` for modal widgets.** A modal widget (Popup being
  the canonical example) is one that, when active, must consume
  input the caller was going to route elsewhere. Returning `true`
  from `handleKey` tells the caller "I consumed this key; skip your
  own routing." Returning `false` means "not mine — carry on." Only
  widgets that gate the app's input flow should return `bool`;
  ordinary interactive widgets return `void` and let the app
  short-circuit based on the active-domain focus stamping instead.
- Trailing args are widget-specific. `List(C).handleKey(key,
  item_count)` and `Table(C).handleKey(key, row_count)` both take the
  data length so the cursor can clamp without the widget having to
  hold a borrowed slice.

The split between `handleKey` (mutates state from `update`) and
`draw` (renders state into a window) is enforced by which function
the framework passes the window to. Calling `print()` from
`handleKey` is impossible because there is no window in scope.

---

## `handleMouse` signature

```zig
pub fn handleMouse(self: *Self, mouse: vaxis.Mouse, ...trailing args...) bool
```

Mouse events reach the app through `update` (once it passes
`.mouse = true` in `RunOpts`), which has no window — so a widget
can't hit-test against the geometry it is about to be drawn with.
It hit-tests against where it was *last* drawn instead:

- Carry an `area: zest.HitArea = .{}` field.
- Set it on the first line of `draw`, before the zero-size guard:
  `self.area = HitArea.of(win);`. A zero-size area never hits, so
  a widget squeezed out of the layout stops taking clicks.
- In `handleMouse`, `self.area.hit(mouse)` returns the pointer's
  position relative to the widget's top-left cell, or `null` when
  it landed elsewhere.

Return `true` when the pointer was over the widget and the event
was one it handles — a press on an empty row of a list counts, even
though nothing changes. Apps use the result to decide whether to
redraw and, typically, to focus the widget's pane. Trailing args
mirror `handleKey`: `List` and `Table` take the item / row count.

Check `mouse.type == .press` for clicks: with reporting on, the
terminal also sends releases, drags and plain motion, and a handler
that acts on every left-button event would fire twice per click.
Wheel ticks arrive as presses of `.wheel_up` / `.wheel_down`.

For layout-level hit-testing (which pane did the user click?), see
`Layout.paneAt` and `Layout.focusStateFocusPane`.

---

## State + draw interplay

Widgets like `Table` and `List` have **scroll state** that needs to
react to both keypresses (the selection moves) and window resizes
(the visible row count changes). The pattern:

- `handleKey` knows about the data; it moves the cursor and clamps
  to `row_count`.
- `draw` knows about the window; it adjusts `scroll_offset` so the
  cursor stays visible.

`draw` takes `*Self` in that case. The split avoids `handleKey`
having to know the window dimensions and avoids `draw` having to
know the input semantics.

---

## Lifetime contracts

Strings passed to `print()` or `writeCell()` must outlive the frame
in which they were rendered. vaxis stores the grapheme slice on the
cell until the render-time flush. Three safe sources:

| Source | Safe? |
|---|---|
| String literals (`"text"`) | ✅ static lifetime |
| `state.scratch_buf[0..n]` formatted in `update` | ✅ lives in state |
| `state.scratch_buf[0..n]` formatted in `draw` synchronously before the print | ✅ if the synchronous loop guarantees nothing else writes the buf |
| Stack buffer in `draw` returned through `bufPrint` | ❌ goes out of scope before render |

See `progress_text_buf` on the demo's `State` struct, and the field
comments that document the synchronous-loop dependency.

---

## NaN safety

When a widget computes geometry from a caller-supplied `f32`, guard
against NaN before any `@intFromFloat`:

```zig
const sanitized = if (std.math.isNan(fraction)) 0.0 else fraction;
const clamped = std.math.clamp(sanitized, 0.0, 1.0);
const cells: u32 = @intFromFloat(@as(f32, @floatFromInt(extent)) * clamped);
```

`std.math.clamp` propagates NaN through IEEE 754, and
`@intFromFloat(NaN)` is illegal behavior — UB in `ReleaseFast`,
panic in `ReleaseSafe`. App code computing `done / total` with
`total == 0` is a normal source of NaN, so the widget must defend.
The framework's shared `subcell.Discretise(...).measure(...)` helper
does this once at the boundary for fill-based widgets.

---

## Testing

Tests sit inline at the bottom of the widget file. The pattern:

```zig
test "MyWidget.draw: <invariant>" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = N, .cols = M, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, M, N);

    const w: MyWidget(Color) = .{ ... };
    w.draw(win, theme_mod.catppuccin_mocha);

    try std.testing.expectEqualStrings("x", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqual(want_fg,  screen.readCell(0, 0).?.style.fg);
}
```

The library widget files (`progress.zig`, `gauge.zig`, `sparkline.zig`,
`spinner.zig`, `title_bar.zig`, `table.zig`) all follow this shape and
are the best place to copy fixtures from.

Pyramidal coverage — many small contract-shaped tests, no `update +
render` integration tests (the latter would need a real TTY). Each
widget file ships 8 – 30 tests covering fraction = 0, fraction = 1,
fraction > 1, fraction < 0, NaN, zero-size window, custom color enum,
edge cases specific to the widget.

---

## See also

- `src/widgets/example_toggle.zig` — minimal worked example.
- `src/widgets/progress.zig` — opts-struct pattern + label overlay.
- `src/widgets/table.zig` — `handleKey`, `handleMouse`, scroll state,
  `*Self` draw.
- The "Core Ideas" section of [`README.md`](../README.md) — the
  framework-wide invariants (focus stamping, frame arena, focus
  domains) that custom widgets compose with.
