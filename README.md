# Zest

Declarative, high-level TUI framework for Zig — comptime layouts, domain focus isolation, zero heap per frame.

> **Status: Pre-alpha. Active development. Not ready for production use.**

---

## What is Zest?

Zest is a TUI framework for Zig that lets you build rich terminal applications without writing layout math or touching terminal escape sequences. It sits above [`libvaxis`](https://github.com/rockorager/libvaxis) and handles everything between raw terminal I/O and your application logic.

The goal is to give Zig developers what Textual gives Python developers — a productive, expressive way to build terminal UIs. The entire screen structure is a single comptime blueprint tree: geometry, focus topology, and chrome are all declared in one place.

---

## Why Not Just Use libvaxis Directly?

libvaxis handles the hard parts at the bottom — terminal I/O, screen diffing, cell rendering. Zest handles the hard parts at the top: turning a declarative intent into correct pixel geometry and focus topology, every frame, with no boilerplate. The premise is that **screen structure is a type, not a calculation**.

libvaxis ships a higher-level layer called `vxfw` with `FlexColumn`, `FlexRow`, and `SplitView` widgets. Using those, the geometry for the demo is expressible without manual coordinate arithmetic. Here is what it looks like:

```zig
// Every widget is a mutable runtime struct — all must be kept alive for
// the duration of the frame. Widget identity is *anyopaque at every edge.
var header_text:   vxfw.Text = .{ .text = "zest demo" };
var files_text:    vxfw.Text = .{ .text = "1 files" };
var branches_text: vxfw.Text = .{ .text = "2 branches" };
var commits_text:  vxfw.Text = .{ .text = "3 commits" };
var stash_text:    vxfw.Text = .{ .text = "4 stash" };
var diff_text:     vxfw.Text = .{ .text = "0 diff" };
var cmdlog_text:   vxfw.Text = .{ .text = "command log" };
var footer_text:   vxfw.Text = .{ .text = "tab: cycle | ..." };

// SizedBox enforces fixed heights for chrome panes.
// .size is a vxfw.Size struct; omitting .width leaves it unconstrained.
var header_box: vxfw.SizedBox = .{ .size = .{ .height = 3 }, .child = header_text.widget() };
var cmdlog_box: vxfw.SizedBox = .{ .size = .{ .height = 5 }, .child = cmdlog_text.widget() };
var footer_box: vxfw.SizedBox = .{ .size = .{ .height = 1 }, .child = footer_text.widget() };

var sidebar: vxfw.FlexColumn = .{ .children = &.{
    .{ .widget = files_text.widget(),    .flex = 1 },
    .{ .widget = branches_text.widget(), .flex = 1 },
    .{ .widget = commits_text.widget(),  .flex = 1 },
    .{ .widget = stash_text.widget(),    .flex = 1 },
}};
var main_col: vxfw.FlexColumn = .{ .children = &.{
    .{ .widget = diff_text.widget(),  .flex = 1 },
    .{ .widget = cmdlog_box.widget(), .flex = 0 },
}};
// SplitView is horizontal-only and binary — one separator, two sides.
var body_split: vxfw.SplitView = .{
    .lhs = sidebar.widget(), .rhs = main_col.widget(), .width = 25,
};
var root: vxfw.FlexColumn = .{ .children = &.{
    .{ .widget = header_box.widget(), .flex = 0 },
    .{ .widget = body_split.widget(), .flex = 1 },
    .{ .widget = footer_box.widget(), .flex = 0 },
}};
```

This works. The geometry math is gone. But two problems remain that vxfw does not address.

**Focus topology is still entirely manual.** vxfw's `App` routes key events to whichever widget currently holds focus, but focus topology — which panels share a Tab ring, which domains are independent, which panes are non-focusable chrome — is the application's responsibility. After the layout above, you still write the same `SIDEBAR_COUNT` constant, the same per-panel boolean conditions, and the same four-site update when a pane is added.

**Panel identity is lost at every node.** The widget protocol is `*anyopaque` + function pointer at every boundary. There is no `p.sidebar`, no compile-time name validation, and `FlexColumn` heap-allocates a `Surface` and children list on every draw call.

The same layout in Zest is the single blueprint in the [Quick Start](#focus-domains) section below. The difference is not just fewer lines — it is a different level of abstraction.

**You describe intent, not computation.** `fraction = 1` replaces coordinate arithmetic, and the layout declaration and focus topology live in the same tree. Rename a pane — it's one word change; mistype it and the compiler tells you immediately.

**The schema is the program.** Adding a fifth sidebar pane is one new `pane()` line. Tab cycling, domain isolation, and focus stamping are all derived from that declaration — there is no parallel counter, no index to keep in sync, no extra branch to remember.

**Correctness is structural, not conventional.** `focusable = false` on a header or log strip is a compile-time fact. The compositor enforces it unconditionally. In vxfw and raw libvaxis alike, the invariant "this panel is never focused" is a convention — invisible to the compiler and easy to violate under refactoring.

### Structural changes stay local

This advantage compounds when you make changes. Say you want to split the command log into a raw log on the left and a detail view on the right.

In Zest, wrap the existing `pane` in a `vsplit` and add one child:

```zig
// Before — one line:
zest.pane(.{ .id = "cmdlog", .size = .{ .fixed = 5 }, .border = true, .focusable = false }),

// After — still one logical declaration:
zest.vsplit(.{
    .size     = .{ .fixed = 5 },
    .children = &.{
        zest.pane(.{ .id = "cmdlog", .size = .{ .fraction = 1 }, .border = true, .focusable = false }),
        zest.pane(.{ .id = "detail", .size = .{ .fixed = 30 },   .border = true, .focusable = false }),
    },
}),
```

`p.detail` appears in the result struct immediately. Forget to render it and the compiler tells you.

In vxfw, the same change touches four separate sites:

```zig
// Before — cmdlog is a SizedBox wrapping a single Text widget:
var cmdlog_box: vxfw.SizedBox = .{ .size = .{ .height = 5 }, .child = cmdlog_text.widget() };

// After — new Text, new SizedBox, new FlexRow, and main_col's children rewired.
var detail_text: vxfw.Text     = .{ .text = "detail" };
var detail_box:  vxfw.SizedBox = .{ .size = .{ .width = 30 }, .child = detail_text.widget() };
var cmdlog_row:  vxfw.FlexRow  = .{ .children = &.{
    .{ .widget = cmdlog_text.widget(), .flex = 1 },
    .{ .widget = detail_box.widget(),  .flex = 0 },
}};
var main_col: vxfw.FlexColumn = .{ .children = &.{
    .{ .widget = diff_text.widget(),  .flex = 1 },
    .{ .widget = cmdlog_row.widget(), .flex = 0 },  // ← was cmdlog_box
}};
```

And the focus bookkeeping is unchanged — because vxfw never touched it.

---

## Core Ideas

### Comptime Panel Layouts

Screen structure — which panels go where, which share a Tab focus ring, which are non-focusable chrome — is declared as a comptime blueprint tree and validated at compile time. The framework resolves panel positions from actual terminal dimensions at render time. No layout math. No coordinate arithmetic.

### Focus Domains

`domain()` nodes mark focus boundaries inside the blueprint. Tab cycling is constrained to the focusable panes within a single domain; focus never crosses domain boundaries automatically. Each domain gets its own `FocusStack`. Pressing a hotkey to jump between domains is explicit, deliberate, and stays within each column's own memory.

```zig
const layout = zest.vsplit(.{
    .children = &.{
        zest.domain(.{ .id = "sidebar", .direction = zest.Direction.vertical, .size = .{ .fixed = 25 }, .children = &.{ ... } }),
        zest.domain(.{ .id = "main",    .direction = zest.Direction.vertical, .size = .{ .fraction = 1 }, .children = &.{ ... } }),
    },
});
```

### Non-Focusable Chrome

Panes declared with `focusable = false` are excluded from Tab cycling and always report `focused = false`. Headers, footers, status bars, and log strips are declared inline — no null-focus plumbing needed.

### Widgets Own Their State

Widgets are structs with explicit state — scroll position, cursor, selection index. Application data is passed in at draw time. This keeps widgets reusable and keeps your data model in control.

### Themeable Styling

`Theme(C)` and `Style(C)` are generic over a caller-supplied color enum. The library ships an anonymous 23-slot built-in `Color` (16 ANSI palette + 6 universal UI roles: `background`, `foreground`, `cursor_color`, `cursor_text`, `selection_bg`, `selection_fg`) shaped to map 1:1 onto ghostty / kitty / alacritty theme files. Apps that want semantic role names — `chat_text`, `my_nick`, `diff_added` — define their own enum and a `Theme(MyColor)` value, and use it alongside the built-in palette in the same draw call.

`ByFocus(T)` and `ByState(E, T)` are small generic primitives for values that vary with a UI state. Declare once, pick at draw time:

```zig
const border: zest.ByFocus(zest.DefaultStyle) = .{
    .focused   = .{ .fg = .color_4 },
    .unfocused = .{ .fg = .color_8 },
};
const style = border.pick(panel.focused);
```

`Anchor` places content inside its window: `left/center/right` × `top/middle/bottom`. Widgets take it through a draw-time `opts.anchor` — `Text.draw` passes the call through `anchor.resolve` to position the text without manual offset math.

`Theme(C).noColor()` returns a theme where every role maps to terminal default — apps honour the [NO_COLOR convention](https://no-color.org) by checking the environment variable at startup and swapping themes. Text decorations (bold, italic, underline) still apply, per the spec.

### Viz Widgets

`ProgressBar(C)`, `Gauge(C)`, `Spinner(C)`, `Sparkline(C)`, and `TitleBar(C)` cover the common terminal-app indicators: determinate progress with optional label overlay, horizontal or vertical level meters with a top-row label, indeterminate loading with 8 built-in frame sets (braille, line, pulse, dots, arc, circle, triangle, block), historical data viz with sub-cell precision, and powerline-style title pills with optional NerdFont caps. All five are generic over a color enum and integrate with `Theme(C)`. `ProgressBar` and `Gauge` share a `subcell` discretisation helper that maps fractions to 1/8 block glyphs (▏▎▍▌▋▊▉ / ▁▂▃▄▅▆▇) with NaN-safe coercion at the boundary.

### Data & Interaction Widgets

`List(C)`, `Table(C)`, `Tab(C)`, and `Popup(C)` cover the app-shell shapes: a virtually-scrolling item list, a typed data grid with sortable-by-caller `Column` descriptors and zebra rows, a horizontal tab strip with an active-tab underline indicator, and a modal popup with an optional banded title and backdrop dim. Each carries selection state on the struct, exposes `handleKey` for uniform j/k/arrow (or Esc/h/l/number) navigation, and integrates with `WidgetTheme(C)` so a single palette threads through every focus-aware widget in the app.

### Text Widgets

`TextInput(C, max_len)` is a single-line editor with a cursor, placeholder ghost text and horizontal scroll, backed by a fixed-size buffer on the widget — no allocator. `TextView(C)` is a scrollable read-only view over caller-owned text: pager keys (j/k, PgUp/PgDn, g/G), optional soft wrap that breaks between graphemes, and a `follow` mode that keeps the view pinned to the newest lines of a growing log until the user scrolls back. `drawStyled` colours byte ranges of the text without embedding markup in it, so a log can pick out names and figures while staying plain text. `TextArea(C, max_len)` is the multi-line counterpart of `TextInput`: fixed buffer, sideways scroll instead of wrapping, a remembered column across vertical moves, and a `handleKey` that reports whether it used the key so Tab and Esc still reach the app.

### Form & Overlay Widgets

`Checkbox(C)` and `Slider(C)` are the boolean and integer-range controls a settings screen needs; both take keys, clicks and (for the slider) drags, and the slider snaps mouse positions to the same step grid its keys use. `CommandPalette(C, capacity)` composes `Popup`, `TextInput` and `List` into a modal, in-order-letter search over labels the app passes on each call, and reports a pick as an index. `Toast(C, capacity)` stacks short notices in the bottom-right corner and expires them on timestamps the caller supplies, so dropped ticks never keep a notice up longer than promised.

### Declared Keys & Choices

`Keymap(Action, bindings)` takes an enum of actions and a comptime table of their keys, and builds dispatch (`match(key) ?Action`), help rows, a footer hint line and per-action key labels from that one table, so a help screen can never advertise a key that does nothing. The table is checked while compiling: an action with no binding, an action listed twice, or one chord bound to two actions is a build error. The choice widgets take their options from an enum the same way: `RadioGroup(C, E)` shows every option, `Select(C, E)` shows the current one and opens a menu (with a comptime `natural_width` for sizing a fixed pane), and `Confirm(C, Answer)` asks a question whose answers are the enum's fields, so the reply is a value the app switches on exhaustively. Labels default to the tag names as phrases, or come from a `label` function the enum declares. `Button(C)` is the plain push button the dialog is built from.

`Form(C, T)` builds a whole settings form from a struct. Each field's type picks its control (a bool gets a checkbox, an enum a radio row or a dropdown, an integer a slider), and the struct itself is the form's value, so the app reads its settings back as the type it already uses. Integers need a range, which the struct declares beside its fields; the same declaration can reword a label or turn an enum into a dropdown:

```zig
const Options = struct {
    sound_effects: bool = true,
    game_speed: Speed = .normal,
    map_size: MapSize = .medium,
    turn_timer: u16 = 45,

    pub const form = .{
        .map_size   = .{ .control = .select },
        .turn_timer = .{ .min = 0, .max = 120, .step = 15, .suffix = " s" },
    };
};

var options: zest.Form(zest.Color, Options) = .{ .value = .{} };
switch (options.handleKey(key)) {
    .changed => |field| if (field == .sound_effects) applySound(options.value.sound_effects),
    .handled, .ignored => {},
}
```

The declaration is checked while compiling: a field the form has no control for, a name the struct does not have, a setting the field does not take, a range its integer cannot hold, or a default outside the range is a build error.

### Hierarchies & Comparisons

`Tree(C, capacity)` shows a collapsible outline over a flat depth-first list of `TreeNode`s the app owns, keeping which branches are open in a fixed-capacity bit set, so it never allocates. `BarChart(C)` draws labelled bars sideways or upright with 1/8-cell ends, against a fixed maximum or the largest value; `barsOf(E, values)` builds one bar per enum field, so a fixed set of categories is declared once.

### Mouse Input

`RunOpts.mouse = true` turns on terminal mouse reporting; clicks, drags, motion and wheel ticks arrive in `update` as `.mouse` events. Because `update` has no window, mouse-aware widgets record a `HitArea` when they draw and hit-test against it: `List`, `Table` and `Tab` select what was clicked, `Checkbox`, `Slider`, `RadioGroup`, `Select`, `Button`, `Confirm`, `Tree`, `TextArea`, `CommandPalette` and `Toast` act on clicks, and `List`, `Table`, `TextView`, `TextArea`, `Slider`, `Select` and `Tree` respond to the wheel. At the layout level, `Layout.paneAt` maps a pointer position to a typed pane-id enum and `Layout.focusStateFocusPane` focuses it, so click-to-focus is two calls:

```zig
if (zest.Layout.paneAt(layout, state.area, mouse)) |pane|
    _ = zest.Layout.focusStateFocusPane(layout, &state.focus, pane);
```

### Time-Driven Updates

`RunOpts.tick_interval` opts into a `.tick` event posted at a configurable cadence. A small worker on `std.Io.concurrent` posts ticks through the same event queue the terminal uses, so animations (progress, spinners) and polling (filesystem, network) reuse the existing update path. The worker is cancelled and joined before `run()` returns; shutdown latency is bounded by the time `std.Io.sleep` takes to observe cancellation, not by the tick interval itself.

### Custom Widgets

When the library doesn't ship the widget you need, write your own using the same conventions every built-in widget already follows: generic over a Color enum, visual identity on the struct, persistent state on the struct, `draw(self, win, [data,] theme, [opts])`, optional `handleKey(self, key, ...)`. See [`docs/custom-widgets.md`](docs/custom-widgets.md) for the protocol and `src/widgets/example_toggle.zig` for a minimal worked example.

### Enforced Update/Draw Separation

`update` mutates state; `draw` renders it. The framework passes a `vaxis.Window` only to `draw`, so rendering from inside `update` is a compile error, not a convention. This makes `update` testable without a terminal.

### Single-Threaded First

A straightforward single-threaded event loop: read event → update state → render. The optional tick worker is the only background thread; it produces events, it doesn't run application code. `update` and `draw` always execute on the main thread, so the testable-without-a-terminal property still holds.

### Zero Heap Per Frame

All memory allocated during a render pass lives in a frame-scoped arena that is reset at the start of each frame. No per-frame heap fragmentation. No GC pressure.

---

## Demo

![Zest demo — a quick lap of the Showcase widget gallery, the Dashboard's gauges, sparkline and process table, the Log's following TextView with soft wrap, and the Forms tab's checkboxes and sliders, and a turn played on the Campaign tab through a tree, radio group, dropdown, confirm dialog and bar chart, ending with the command palette switching tabs](docs/img/demo.gif)

---

## Quick Start

### Layout

Declare your screen structure once as a comptime blueprint. `vsplit` adds a vertical line (children sit left-to-right); `hsplit` adds a horizontal line (children stack top-to-bottom) — matching tmux/vim convention. `pane` is a leaf that becomes a rendered panel:

```zig
const layout = zest.vsplit(.{
    .children = &.{
        zest.pane(.{ .id = "sidebar", .size = .{ .fixed = 30 }, .border = true }),
        zest.hsplit(.{
            .size     = .{ .fraction = 1 },
            .children = &.{
                zest.pane(.{ .id = "header", .size = .{ .fixed = 3 },    .border = true }),
                zest.pane(.{ .id = "body",   .size = .{ .fraction = 1 }, .border = true }),
            },
        }),
    },
});
```

Call `Layout.panels()` each frame to get a named struct of panels — one field per pane:

```zig
const p = zest.Layout.panels(layout, win,
    .{ .x = 0, .y = 0, .width = win.width, .height = win.height }, .{});
_ = p.sidebar.win.print(&.{.{ .text = "Sidebar" }}, .{});
_ = p.header.win.print(&.{.{ .text = "Header"  }}, .{});
_ = p.body.win.print(&.{.{ .text = "Body"    }}, .{});
```

Renaming a pane — `"sidebar"` to `"nav"` — is a compile error, not a silent index mismatch:

```
error: no field named 'sidebar' in struct 'PanelsType(vsplit(.{ .children = &.{ ... } }))'
    _ = p.sidebar.win.print(...)
          ^~~~~~~
```

### Focus Domains

Wrap groups of panes in `domain()` nodes to create independent Tab rings. Each domain gets its own `FocusStack`; only the active domain's pane shows as focused:

```zig
const layout = zest.vsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "sidebar",
            .direction = zest.Direction.vertical,
            .size      = .{ .fixed = 25 },
            .children  = &.{
                zest.pane(.{ .id = "files",   .size = .{ .fraction = 1 }, .border = true }),
                zest.pane(.{ .id = "commits", .size = .{ .fraction = 1 }, .border = true }),
            },
        }),
        zest.domain(.{
            .id        = "main",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "diff",   .size = .{ .fraction = 1 }, .border = true }),
                zest.pane(.{ .id = "status", .size = .{ .fixed = 3 },    .border = true, .focusable = false }),
            },
        }),
    },
});
```

`FocusStateType` generates the complete focus state for all domains in one call — one typed field per `domain()` node, plus `active_domain`. No per-domain declarations, no parallel counters:

```zig
const FocusState = zest.Layout.FocusStateType(layout);

const State = struct {
    focus: FocusState,
    // ... application data
};

fn activeFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(layout, &state.focus);
}

// In main():
state.focus = zest.Layout.focusStateInit(layout);

// In draw() — panelsFromState reads active_domain off the focus state
// and stamps focused = true on the right pane in the right domain.
// No per-domain optional pointers; no boilerplate at the call site.
const p = zest.Layout.panelsFromState(layout, win,
    .{ .x = 0, .y = 0, .width = win.width, .height = win.height },
    &state.focus);
```

Domain switching and panel navigation use enum literals — no strings, no integers, no index arithmetic:

```zig
state.focus.active_domain = .main;         // switch active domain
state.focus.sidebar.set(.commits);         // jump to named panel
if (state.focus.sidebar.is(.files)) { ... } // check named panel focus
```

The framework handles Tab and Shift-Tab before `update` sees them, cycling whatever stack `activeFocus` returns. A dialog that wants Tab for itself, such as a `Confirm` moving between its buttons, needs `activeFocus` to return `?*zest.FocusStack` and give null while the dialog is open; Tab then reaches `update` as an ordinary key.

### Event Loop

`update` mutates state and signals whether a redraw is needed. It never renders — no window is passed, so rendering from `update` is impossible by construction. `draw` receives the root window and renders the current state; the framework calls it only when `update` returns `.redraw`.

```zig
fn update(state: *State, event: zest.Event, alloc: std.mem.Allocator) zest.UpdateResult {
    switch (event) {
        .key_press => |key| {
            if (key.matches('q', .{})) return .quit;
            if (key.matches('w', .{ .ctrl = true })) {
                state.focus.active_domain =
                    if (state.focus.active_domain == .sidebar) .main else .sidebar;
            }
            return .redraw;
        },
        .winsize, .focus_changed => return .redraw,
        else => return .idle,
    }
}

fn draw(state: *State, win: vaxis.Window) void {
    win.clear();
    const p = zest.Layout.panelsFromState(layout, win,
        .{ .x = 0, .y = 0, .width = win.width, .height = win.height },
        &state.focus);
    // render p.files.win, p.diff.win, etc.
}

// Wire everything together — Tab cycling, state mutation, and rendering
// are separate callbacks; the framework composes them. The trailing
// RunOpts carries opt-in features; pass `.{}` for none, or
// `.{ .tick_interval = .fromMilliseconds(100) }` to receive .tick events
// for animation and polling.
try app.run(&state, activeFocus, update, draw, .{});
```

See [`examples/demo/`](examples/demo/) for the complete demo, starting with
[`layout.zig`](examples/demo/layout.zig), which holds every tab's layout. It runs as
a tabbed multi-view app: the **Showcase** tab carries the widget
gallery + tick-driven bottom strip; the **Dashboard** tab carries a
worked system-stats view (CPU/RAM gauges, network sparkline, process
table); the **Log** tab carries a growing event log in a `TextView`
with coloured timestamps and sources; the **Forms** tab carries
a `Form` of game options built from a struct, above a notes
`TextArea`; the **Campaign** tab
plays a small turn-based screen with a `Tree`, a `RadioGroup`, a
`Select`, a `Confirm` dialog and a `BarChart`, all driven by enums.
`h` / `l` (or `←` / `→`) switch tabs, `Ctrl-P` opens a command palette
from anywhere, the footer and help come from a `Keymap`, actions
confirm with toasts, and the mouse works throughout.

```bash
zig build run         # run the tabbed demo
zig build test        # run the library test suite
zig build bench       # run the latency benchmark (ReleaseFast)
```

---

## Roadmap

| Milestone | Scope | Status |
|---|---|---|
| 1 — Foundation | libvaxis wiring, event loop, frame arena, resize handling | ✅ Complete |
| 2 — Layout Engine | Layout types, recursive solver, Layout compositor, named panels | ✅ Complete |
| 3 — Focus System | FocusStack, Tab cycling, domain focus isolation, non-focusable chrome | ✅ Complete |
| 4 — Core Widgets & Styling | `Text` (with `Anchor` placement), `List(C)`, `Theme(C)` / `Style(C)` / `WidgetTheme(C)`, `ByFocus(T)` / `ByState(E, T)`, Catppuccin presets | ✅ Complete |
| 5 — Viz Widgets | `ProgressBar(C)`, `Gauge(C)`, `Spinner(C)`, `Sparkline(C)`, `TitleBar(C)`, sub-cell discretisation, `.tick` event + `RunOpts.tick_interval`, `Theme(C).noColor()` | ✅ Complete |
| 6 — Table & Custom Widgets | `Table(C)` with column sizing, alignment, scroll, zebra stripes; `Tab(C)` with active underline and number/arrow navigation; `Popup(C)` with optional title bar and backdrop dim; `core.fillRow` shared row-paint helper; custom widget protocol documented in `docs/custom-widgets.md` with a worked example | ✅ Complete |
| 7 — Release | Tabbed multi-view demo (`zig build run`, Showcase + Dashboard tabs), benchmark harness (`bench/`, `zig build bench`), `docs/`, v0.1.3 release tag | ✅ Complete |
| 8 — Input & Interactivity | `TextInput(C, max_len)` with cursor, placeholder and horizontal scroll; `TextView(C)` with pager keys, soft wrap and follow mode; `RunOpts.mouse`, `HitArea`, `Layout.paneAt` / `focusStateFocusPane` click-to-focus, mouse handling on `List` / `Table` / `Tab` / `TextView` | ✅ Complete |
| 9 — Forms & Composition | `Checkbox(C)`, `Slider(C)`, multi-line `TextArea(C, max_len)`, `CommandPalette(C, capacity)` built from Popup + TextInput + List, styled ranges via `TextView.drawStyled`, timed `Toast(C, capacity)` notices; demo Forms tab, Ctrl-P palette and toasts | ✅ Complete |
| 10 — Declared Input & Choice | Comptime `Keymap` that drives dispatch, footer hints and help from one binding table; enum-driven `RadioGroup(C, E)` and `Select(C, E)`; `Button(C)` and a typed `Confirm(C, Answer)` dialog; `Tree(C, capacity)`; `BarChart(C)`; `Table` column gaps; demo Campaign tab; v0.2.0 release tag | ✅ Complete |
| 11 — Forms & Menus | **11a** ✅ `Form(C, T)`: a settings form built from a struct's fields, each field's type choosing its control (bool → checkbox, enum → radio group or dropdown, bounded number → slider). **11b** `ContextMenu(C, E)` and `Tooltip(C)`. **11c** a screen stack for menu, game and dialog screens. Already in: an app can hand Tab to an open dialog | 🚧 In progress |
| 12 — Headless Core | **12a** `App` split into a step function (event in, update, draw, bytes out) with the terminal loop as a thin driver on top, lifting the one-`run`-per-process limit. **12b** a test harness that drives an app without a terminal: keys, resizes, ticks, and assertions on the screen text | Planned |
| 13 — Charts & Canvas | **13a** line chart. **13b** heatmap. **13c** Braille canvas for free-form drawing | Planned |
| 14 — Terminal Features | **14a** clipboard over OSC 52. **14b** bracketed paste into the text widgets. **14c** images (kitty, iTerm2, sixel). **14d** opt-in kitty keyboard protocol and Ctrl-Z suspend | Planned |
| 15 — Browser | **15a** a WebAssembly driver over the step function, rendering to xterm.js in a page. **15b** the demo playable in a browser | Planned |
| 16 — Content Views | **16a** Markdown view. **16b** code view with highlighting. **16c** diff view. **16d** file picker and breadcrumbs | Planned |

---

## Performance Targets

| Metric | Target | Latest (M-series, ReleaseFast unless noted) |
|---|---|---|
| Resident Set Size (RSS) | < 12 MB | *run `/usr/bin/time -l ./zig-out/bin/zest` in a terminal — needs a TTY* |
| Frame layout latency (p99) | < 150 µs | 1.1 µs (`panelsFromState`, demo-shaped layout) |
| Release binary size | < 4 MB | 494 KB (ReleaseSmall, macOS aarch64, `zig build -Doptimize=ReleaseSmall`) |

Frame latency is measured by the benchmark harness (`zig build bench`); add a scenario to `bench/main.zig` to track another hot path. Binary size is `stat` on the built demo. RSS spot-check needs the app running under a real TTY, so it stays a manual step; the target is that a headless start-and-quit stays under 12 MB.

---

## Dependencies

- [Zig](https://ziglang.org/) — pinned version specified in `build.zig.zon`
- [libvaxis](https://github.com/rockorager/libvaxis) — terminal I/O, screen diffing, cell rendering

No other runtime dependencies.

---

## What's Out of Scope for v0.2

- Multi-threaded application code (the tick worker is internal-only)
- Complex animation systems (keyframes, easing curves) — the `.tick` event covers simple cases
- Windows / ConPTY support (Linux and macOS only)
- Kitty graphics protocol (planned for a later release)
- Accessibility beyond NO_COLOR (screen-reader support, high-contrast modes)

---

## License

MIT — see [LICENSE](LICENSE).
