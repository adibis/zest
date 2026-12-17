//! Zest framework demo — tabbed multi-view showcase.
//!
//! Tab 0 (Showcase): two focus domains, scrollable list, widget gallery,
//! and a live tick-driven bottom strip.
//! Tab 1 (Dashboard): system-stats style view with CPU/RAM gauges,
//! network sparkline, and a process table.
//! Tab 2 (Log): a growing event log in a scrollable TextView that
//! follows new lines until the user scrolls back, with timestamps and
//! sources picked out in colour.
//! Tab 3 (Forms): checkboxes, sliders and a multi-line notes editor.
//! Tab 4 (Campaign): an order of battle in a collapsible tree, orders
//! given through a radio group, a dropdown and a button, a confirm
//! dialog to end the turn, and a bar chart of the standing on each
//! front.
//!
//! Ctrl-P opens a command palette over any tab, and actions confirm
//! themselves with toasts in the bottom-right corner.
//!
//! The sidebar uses the built-in Catppuccin palette (Mocha/Latte selected at
//! runtime from the terminal's reported color scheme); apps that set
//! `NO_COLOR` get a no-colour theme regardless. The bottom strip is a worked
//! example of every viz widget the framework ships: progress bar, gauge,
//! sparkline, spinner.
//!
//! Keybindings:
//!   h/l or ←/→ — switch tab
//!   Tab        — cycle focus within active domain
//!   Ctrl-W     — switch domain (Showcase tab)
//!   j/k or arrows — navigate list / table / log
//!   g/G, PgUp/PgDn — top / bottom (and follow), page (Log tab)
//!   w          — toggle line wrap (Log tab)
//!   space, ←/→ — toggle a checkbox, adjust a slider (Forms tab)
//!   Esc, Ctrl-S — leave or save the notes editor (Forms tab)
//!   h/l, j/k   — open / close / move in the tree (Campaign tab)
//!   e          — end the turn (Campaign tab orders)
//!   Ctrl-P     — command palette
//!   0-4        — jump to sidebar pane (Showcase tab)
//!   q          — quit
//!
//! Mouse: click a tab label to switch tabs, click a pane to focus it,
//! click a list / table row to select it, and scroll lists, tables and
//! the log with the wheel. Checkboxes and sliders take clicks and
//! drags, and a click on a toast dismisses it. On the Campaign tab a
//! click picks a stance, opens the weather menu or a tree branch, and
//! answers the end-turn dialog.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");

// --- Layout ------------------------------------------------------------------
//
// The outer frame (header strip, tab strip, content, footer strip) is
// computed by hand inside draw() because there's only one focusable
// content region and the four chrome rows are fixed-height. The
// showcase tab's body (sidebar + main domains) is a comptime layout
// resolved against whatever child window the content area gives it.

const showcase_layout = zest.vsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "sidebar",
            .direction = zest.Direction.vertical,
            .size      = .{ .percent = 25 },
            .children  = &.{
                zest.pane(.{ .id = "files",    .size = .{ .fraction = 1 } }),
                zest.pane(.{ .id = "branches", .size = .{ .fraction = 1 } }),
                zest.pane(.{ .id = "commits",  .size = .{ .fraction = 1 } }),
                zest.pane(.{ .id = "stash",    .size = .{ .fraction = 1 } }),
            },
        }),
        zest.domain(.{
            .id        = "main",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "showcase", .size = .{ .fraction = 1 } }),
                // Bottom strip: progress + sparkline stacked on the
                // left, a thin vertical gauge on the right. Total
                // strip is 6 rows tall — progress and log each take
                // 3 rows (one content row plus borders); the gauge
                // takes 6 columns (four inner cols, enough for the
                // "100%" worst-case label).
                zest.vsplit(.{
                    .size     = .{ .fixed = 6 },
                    .children = &.{
                        zest.hsplit(.{
                            .size     = .{ .fraction = 1 },
                            .children = &.{
                                zest.pane(.{ .id = "progress", .size = .{ .fixed = 3 }, .border = true, .focusable = false }),
                                zest.pane(.{ .id = "log",      .size = .{ .fixed = 3 }, .border = true, .focusable = false }),
                            },
                        }),
                        zest.pane(.{ .id = "loading", .size = .{ .fixed = 6 }, .border = true, .focusable = false }),
                    },
                }),
            },
        }),
    },
});

const FocusState = zest.Layout.FocusStateType(showcase_layout);

// Dashboard tab body — overview / network header strips and a
// process table inside a focus domain so the table picks up
// `focused = true` on its pane when the tab is active.
const dashboard_layout = zest.hsplit(.{
    .children = &.{
        zest.pane(.{ .id = "overview", .size = .{ .fixed = 5 }, .border = true, .focusable = false }),
        zest.pane(.{ .id = "network",  .size = .{ .fixed = 6 }, .border = true, .focusable = false }),
        zest.domain(.{
            .id        = "body",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "processes", .size = .{ .fraction = 1 }, .border = true }),
            },
        }),
    },
});

const DashboardFocus = zest.Layout.FocusStateType(dashboard_layout);

// Log tab body — the event log fills the tab, with a one-row status
// strip underneath reporting follow / wrap state. The log sits in a
// focus domain for the same reason the process table does: so its
// border picks up the focused style while the tab is active.
const log_layout = zest.hsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "body",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "events", .size = .{ .fraction = 1 } }),
            },
        }),
        zest.pane(.{ .id = "log_status", .size = .{ .fixed = 1 }, .focusable = false }),
    },
});

const LogFocus = zest.Layout.FocusStateType(log_layout);

// Forms tab body — a block of option controls above a notes editor,
// both in one domain so Tab moves between them, and a hint strip
// underneath. The options pane is fixed-height because its controls
// are; the editor takes whatever room is left.
const forms_layout = zest.hsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "form",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "options", .size = .{ .fixed = 7 } }),
                zest.pane(.{ .id = "notes",   .size = .{ .fraction = 1 } }),
            },
        }),
        zest.pane(.{ .id = "forms_status", .size = .{ .fixed = 1 }, .focusable = false }),
    },
});

const FormsFocus = zest.Layout.FocusStateType(forms_layout);

// The options pane's controls, in the order j/k steps through them.
const FormControl = enum { sound, fog, difficulty, turn_timer };

// Campaign tab body — the order of battle, the orders pane and the
// standing on each front side by side, in one domain so Tab moves
// between the two panes that take keys. The chart only shows state,
// so it never takes focus.
const campaign_layout = zest.hsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "campaign",
            .direction = zest.Direction.horizontal,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "forces", .size = .{ .fixed = 26 } }),
                zest.pane(.{ .id = "orders", .size = .{ .fixed = 40 } }),
                zest.pane(.{ .id = "fronts", .size = .{ .fraction = 1 }, .focusable = false }),
            },
        }),
        zest.pane(.{ .id = "campaign_status", .size = .{ .fixed = 1 }, .focusable = false }),
    },
});

const CampaignFocus = zest.Layout.FocusStateType(campaign_layout);

// The campaign's fixed sets. Each is an enum, so the radio group,
// the select, the dialog and the chart all take their options,
// labels and order straight from these declarations.
const Front = enum { ford, hill_fort, supply_road };
const Stance = enum { advance, hold, withdraw };
const Weather = enum { clear, rain, fog, storm };
const EndTurn = enum { end_turn, keep_planning };

// The orders pane's controls, in the order j/k steps through them.
const OrderControl = enum { stance, weather, end_turn };

// Keys of the orders pane. A keymap of its own, so its footer hint
// comes from the same table as its dispatch, as the global one does.
const OrdersAction = enum { step, end_turn };
const orders_keys = zest.Keymap(OrdersAction, &.{
    .{ .action = .step, .help = "Choose an order",
       .keys = &.{ .of('j'), .of('k'), .of(vaxis.Key.down), .of(vaxis.Key.up) },
       .hint = .{ .text = "choose", .keys = 2 } },
    .{ .action = .end_turn, .keys = &.{.of('e')}, .help = "End the turn",
       .hint = .{ .text = "end turn" } },
});

const forces_nodes = [_]zest.TreeNode{
    .{ .label = "First army",   .depth = 0 },
    .{ .label = "Vanguard",     .depth = 1 },
    .{ .label = "Scouts",       .depth = 2 },
    .{ .label = "Sappers",      .depth = 2 },
    .{ .label = "Main body",    .depth = 1 },
    .{ .label = "Heavy foot",   .depth = 2 },
    .{ .label = "Archers",      .depth = 2 },
    .{ .label = "Reserve",      .depth = 1 },
    .{ .label = "Allied host",  .depth = 0 },
    .{ .label = "Cavalry",      .depth = 1 },
    .{ .label = "Battle mages", .depth = 1 },
};

// Highest standing a front can reach; the chart's fixed scale, so
// bars keep their meaning from turn to turn.
const standing_max: f32 = 10;

// Room for the notes editor. Enough for a few paragraphs; the editor
// refuses input past it rather than allocating.
const notes_capacity: usize = 1024;

// Upper bound on styled ranges for one log draw. Two per line covers a
// full log of short lines; past it the remaining lines draw unstyled.
const log_span_capacity: usize = 1024;

// Byte capacity of the demo's event log. When an append would
// overflow, the oldest lines are dropped — a bounded log is what a
// long-running app would keep anyway, and it keeps State fixed-size.
const log_capacity: usize = 16 * 1024;

// Mock event sources and messages the tick handler cycles through.
// A few messages are deliberately long so toggling wrap (w) has
// something to show on a normal-width terminal.
const log_sources = [_][]const u8{ "scheduler", "worker-1", "worker-2", "http", "cache" };
const log_messages = [_][]const u8{
    "job queued",
    "batch processed in 23 ms",
    "GET /api/v1/status 200",
    "cache hit ratio 0.93 over the last 1000 lookups",
    "retrying upstream request after a 502 from the origin; backoff is 250 ms and this is attempt 2 of 5",
    "heartbeat ok",
    "compacted 12 segments into 3, reclaiming 41 MiB of disk; next compaction scheduled in 10 minutes",
};

// Frame chrome heights — header, tab strip, footer.
const header_h: u16 = 1;
const tabs_h:   u16 = 2;
const footer_h: u16 = 1;
const chrome_h: u16 = header_h + tabs_h + footer_h;

/// Per-tab dispatch. Adding a tab is one new entry here plus its
/// four functions — the switch-on-`state.tab.active` sites
/// (activeFocus, draw, key and mouse routing) are all driven from
/// this table, so a fifth or sixth tab is a one-place edit.
const TabSpec = struct {
    label:       []const u8,
    activeFocus: *const fn (*State) *zest.FocusStack,
    draw:        *const fn (*State, vaxis.Window, zest.DefaultTheme) void,
    update:      *const fn (*State, vaxis.Key) zest.UpdateResult,
    mouse:       *const fn (*State, vaxis.Mouse) zest.UpdateResult,
    /// Sees keys before the global shortcuts do. A tab with a text
    /// editor needs this, or typing an "h" or a "q" into it would
    /// switch tabs or quit. Returning null hands the key on.
    claim:       ?*const fn (*State, vaxis.Key) ?zest.UpdateResult = null,
};

const tabs = [_]TabSpec{
    .{
        .label       = "Showcase",
        .activeFocus = showcaseActiveFocus,
        .draw        = drawShowcaseTab,
        .update      = updateShowcaseTab,
        .mouse       = mouseShowcaseTab,
    },
    .{
        .label       = "Dashboard",
        .activeFocus = dashboardActiveFocus,
        .draw        = drawDashboardTab,
        .update      = updateDashboardTab,
        .mouse       = mouseDashboardTab,
    },
    .{
        .label       = "Log",
        .activeFocus = logActiveFocus,
        .draw        = drawLogTab,
        .update      = updateLogTab,
        .mouse       = mouseLogTab,
    },
    .{
        .label       = "Forms",
        .activeFocus = formsActiveFocus,
        .draw        = drawFormsTab,
        .update      = updateFormsTab,
        .mouse       = mouseFormsTab,
        .claim       = claimFormsKey,
    },
    .{
        .label       = "Campaign",
        .activeFocus = campaignActiveFocus,
        .draw        = drawCampaignTab,
        .update      = updateCampaignTab,
        .mouse       = mouseCampaignTab,
        .claim       = claimCampaignKey,
    },
};

// Keys that work on every tab. Dispatch, the footer and the global
// half of the help popup all read this one table.
const GlobalAction = enum { switch_tab, search, palette, help, quit };
const global_keys = zest.Keymap(GlobalAction, &.{
    .{ .action = .switch_tab, .help = "Switch tabs",
       .keys = &.{ .of('h'), .of('l'), .of(vaxis.Key.left), .of(vaxis.Key.right) },
       .hint = .{ .text = "tab", .keys = 2 } },
    .{ .action = .search, .keys = &.{.of('/')}, .help = "Search the files list",
       .hint = .{ .text = "search" } },
    .{ .action = .palette, .keys = &.{.ctrl('p')}, .help = "Command palette",
       .hint = .{ .text = "commands" } },
    .{ .action = .help, .keys = &.{.of('?')}, .help = "Toggle this help",
       .hint = .{ .text = "help" } },
    .{ .action = .quit, .keys = &.{ .of('q'), .ctrl('c') }, .help = "Quit",
       .hint = .{ .text = "quit" } },
});

// Keys the widgets inside a tab handle themselves. They are listed
// for the help popup only; the widgets decide what they do.
const view_help = [_]zest.HelpRow{
    .{ .keys = "j/k",    .text = "Navigate the focused list, table or log" },
    .{ .keys = "g/G",    .text = "Log top / bottom; G resumes following"   },
    .{ .keys = "w",      .text = "Toggle line wrap (Log tab)"              },
    .{ .keys = "Ctrl-W", .text = "Switch domain (sidebar / main)"          },
    .{ .keys = "1-4",    .text = "Jump to sidebar pane (Showcase tab)"     },
    .{ .keys = "0",      .text = "Jump to the main pane (Showcase tab)"    },
    .{ .keys = "Esc",    .text = "Close this popup"                        },
};

// Everything the command palette offers. Labels are what the user
// searches; the action is what the demo does with a pick. The tab
// entries are generated from the tab table so a new tab shows up in
// the palette without a second edit.
const PaletteAction = union(enum) { tab: usize, toggle_wrap, help, quit };
const PaletteEntry = struct { label: []const u8, action: PaletteAction };
const palette_entries = blk: {
    const others = [_]PaletteEntry{
        .{ .label = "Toggle log wrap", .action = .toggle_wrap },
        .{ .label = "Show help",       .action = .help        },
        .{ .label = "Quit",            .action = .quit        },
    };
    var arr: [tabs.len + others.len]PaletteEntry = undefined;
    for (tabs, 0..) |t, i| arr[i] = .{ .label = "Go to " ++ t.label, .action = .{ .tab = i } };
    for (others, tabs.len..) |e, i| arr[i] = e;
    break :blk arr;
};
const palette_labels = blk: {
    var arr: [palette_entries.len][]const u8 = undefined;
    for (palette_entries, 0..) |e, i| arr[i] = e.label;
    break :blk arr;
};

// Labels the Tab widget consumes — derived from `tabs` at comptime
// so the strip and the dispatch table can never fall out of sync.
const tab_labels = blk: {
    var arr: [tabs.len][]const u8 = undefined;
    for (tabs, 0..) |t, i| arr[i] = t.label;
    break :blk arr;
};

// Mock peak network throughput (KB/s) the 0..1 fractions in
// dashboard.net_history map onto. Adjust when swapping in real
// measurements.
const net_peak_kbps: f32 = 200.0;

// Mock process snapshot for the dashboard tab. Typed as a struct
// so the individual field values are readable at their point of
// definition — the string-slice-of-slices shape the Table widget
// consumes at draw time is built via `formatProcessRows`.
//
// Swap for a real /proc reader (Linux) or libproc poll (macOS)
// when adapting; the flatten step then formats real numbers into
// the same on-screen strings.
const Process = struct {
    pid:     u32,
    name:    []const u8,
    cpu_pct: f32,
    mem_pct: f32,
};

const processes = [_]Process{
    .{ .pid = 1234, .name = "zest",         .cpu_pct = 18.4, .mem_pct =  1.2 },
    .{ .pid = 5678, .name = "ghostty",      .cpu_pct = 12.1, .mem_pct =  2.4 },
    .{ .pid =   91, .name = "kernel_task",  .cpu_pct =  8.7, .mem_pct =  0.1 },
    .{ .pid = 2901, .name = "WindowServer", .cpu_pct =  6.5, .mem_pct =  3.2 },
    .{ .pid = 4023, .name = "Slack",        .cpu_pct =  3.8, .mem_pct =  4.8 },
    .{ .pid = 7720, .name = "firefox",      .cpu_pct =  2.9, .mem_pct = 12.4 },
    .{ .pid =   88, .name = "launchd",      .cpu_pct =  0.4, .mem_pct =  0.0 },
    .{ .pid =   93, .name = "syslogd",      .cpu_pct =  0.2, .mem_pct =  0.0 },
};

const process_columns = [_]zest.TableColumn(zest.Color){
    .{ .header = "  PID", .size = .{ .fixed = 7 },    .alignment = .right },
    .{ .header = "NAME",  .size = .{ .fraction = 1 } },
    .{ .header = "CPU",   .size = .{ .fixed = 8 },    .alignment = .right },
    .{ .header = "MEM",   .size = .{ .fixed = 8 },    .alignment = .right },
};

/// Flatten `processes` into the `[]const []const []const u8` shape
/// `Table.draw` consumes. Cells are formatted into buffers on
/// `state.process_row_buf` so the returned slices outlive the
/// frame — same lifetime contract fmtPct's scratch buffer honours.
///
/// Written from `draw()` each frame; safe because App.run calls
/// draw synchronously between events and no second writer exists
/// in the demo's threading model.
fn formatProcessRows(state: *State) []const []const []const u8 {
    for (processes, 0..) |proc, i| {
        const buf = &state.process_row_buf[i];
        state.process_row_slices[i] = .{
            std.fmt.bufPrint(&buf[0], "{d}",  .{proc.pid})     catch "",
            proc.name,
            std.fmt.bufPrint(&buf[1], "{d:.1}%", .{proc.cpu_pct}) catch "",
            std.fmt.bufPrint(&buf[2], "{d:.1}%", .{proc.mem_pct}) catch "",
        };
        state.process_rows[i] = &state.process_row_slices[i];
    }
    return state.process_rows[0..processes.len];
}

/// Shared table chrome the demo's two tables both consume — a
/// banded header (color_3 on color_8), a plain body row on
/// terminal-default bg, and a subtle zebra stripe on odd rows
/// (elevated color_0 surface). Selection highlight comes from
/// `zest.mocha_widget`, so the focused-row visual matches
/// whatever the sidebar list is doing at the same time. Only
/// `.columns` and per-instance state (`selected`, `scroll_offset`)
/// vary between the two call sites.
fn mochaTableChrome(columns: []const zest.TableColumn(zest.Color)) zest.Table(zest.Color) {
    return .{
        .columns        = columns,
        .header_style   = .{ .fg = .color_3, .bg = .color_8, .text = .{ .bold = true } },
        .cell_style     = .{ .fg = .color_7 },
        .alt_cell_style = .{ .fg = .color_7, .bg = .color_0 },
        .widget_theme   = zest.mocha_widget,
    };
}

const files_items = [_][]const u8{
    "src/main.zig",
    "src/core/app.zig",
    "src/core/focus.zig",
    "src/core/memory.zig",
    "src/core/theme.zig",
    "src/layout/blueprint.zig",
    "src/layout/rect.zig",
    "src/layout/size.zig",
    "src/layout/solver.zig",
    "src/widgets/box.zig",
    "src/widgets/list.zig",
    "src/widgets/text.zig",
};

// --- State -------------------------------------------------------------------

const State = struct {
    focus:             FocusState,
    files_list:        zest.DefaultList,
    color_scheme:      vaxis.Color.Scheme,
    /// Advanced by .tick events; wraps at 1.0 — drives the progress widget.
    progress_fraction: f32,
    /// Stepped to the next frame on every .tick; renders in the footer.
    spinner:           zest.Spinner(zest.Color),
    /// Ring of recent progress_fraction samples — drives the log-pane
    /// sparkline. New samples shift in from the right on every .tick. The
    /// O(N) shift is a demo simplification for clarity; production code
    /// should use a ring buffer with a write index.
    progress_history:  [80]f32,
    /// True when NO_COLOR is set in the environment at startup. Drives
    /// the draw-time theme selection.
    no_color:          bool,
    /// Per-frame buffer backing the progress bar's overlaid label. Lives
    /// on State because the formatted slice has to outlive the frame
    /// (vaxis reads graphemes at render time). Written from draw() each
    /// frame; safe because App.run calls draw synchronously between
    /// events and no second writer exists in the demo's threading model.
    progress_text_buf: [8]u8,
    /// Same constraints as progress_text_buf — overwritten every frame.
    gauge_text_buf:    [8]u8,
    /// Backing buffers for the showcase gallery's per-bar labels.
    /// Same lifetime rules as the other text buffers.
    showcase_label_bufs: [3][8]u8,
    /// Display-only Table for the showcase gallery. Carries its own
    /// selection state so the focused-row highlight stays consistent
    /// across frames; the demo doesn't currently route keys to it,
    /// so the selection is a static demonstration.
    showcase_table:      zest.Table(zest.Color),
    /// Free-running tick count used for showcase spinners. Driving them
    /// off `spinner.frame_index` would tie them to the footer braille
    /// spinner's 10-frame modulo and rotate the 4-frame sets at 2.5 Hz
    /// (uncomfortably fast). A separate u32 counter divided by 4 gives
    /// ~0.6 Hz rotations — comfortable to look at — while the footer
    /// keeps its full ~1 Hz braille smoothness.
    tick_counter:      u32,
    /// Top-level tab strip switching between the showcase and the
    /// dashboard views. `handleKey` advances on h/l or ←/→.
    tab:               zest.Tab(zest.Color),
    /// Focus state for the dashboard tab — separate from the
    /// showcase tab's focus so each tab keeps its own selection /
    /// active-domain across switches.
    dashboard_focus:   DashboardFocus,
    /// Process table for the dashboard tab. Same selection +
    /// scroll model as the sidebar list; j/k routes here when the
    /// dashboard tab is active.
    dashboard_table:   zest.Table(zest.Color),
    /// Per-row cell buffers backing the process table's formatted
    /// numeric fields (PID, CPU%, MEM%). One buffer per row per
    /// numeric column; `formatProcessRows` writes into these each
    /// frame from `draw()`.
    process_row_buf:    [processes.len][3][12]u8,
    /// Slice-of-slices staging area — `formatProcessRows` fills
    /// this with per-cell string slices pointing into
    /// `process_row_buf`, then hands the outer slice to Table.draw.
    process_row_slices: [processes.len][4][]const u8,
    /// Outer row-pointer slice consumed by Table. Populated by
    /// `formatProcessRows`.
    process_rows:       [processes.len][]const []const u8,
    /// Mock CPU and RAM fractions, walked by .tick.
    cpu_fraction:      f32,
    ram_fraction:      f32,
    /// Mock network throughput history (right-edge anchored), shifted
    /// one sample per tick.
    net_history:       [80]f32,
    /// Per-frame scratch buffers for the dashboard's gauge / sparkline
    /// labels. Same draw-time-write lifetime as the showcase buffers.
    cpu_label_buf:     [16]u8,
    ram_label_buf:     [16]u8,
    net_label_buf:     [32]u8,
    /// Help popup overlaid on top of the active tab when open.
    /// Toggled with `?`; Esc closes. The popup body renders a
    /// keybinding cheatsheet inside `drawHelpPopup`.
    help_popup:        zest.Popup(zest.Color),
    /// Search popup for jumping the sidebar files list to a
    /// matching entry. Opened with `/`; Enter jumps to the first
    /// match and closes; Esc closes without changing selection.
    /// Composes Popup + TextInput — the popup body renders the
    /// text input on its top inner row.
    search_popup:      zest.Popup(zest.Color),
    search_input:      zest.TextInput(zest.Color, 64),
    /// Screen region the active tab's content was last drawn into.
    /// Mouse handlers pass it to `Layout.paneAt` to find the pane
    /// under the pointer, since update has no window to ask.
    content_area:      zest.HitArea,
    /// Focus state for the log tab.
    log_focus:         LogFocus,
    /// Event log text, newline-terminated lines in
    /// `log_buf[0..log_len]`. Appended to by `.tick`; see
    /// `appendLog` for how it stays bounded.
    log_buf:           [log_capacity]u8,
    log_len:           usize,
    /// Scroll / wrap / follow state for the log tab's TextView.
    log_view:          zest.TextView(zest.Color),
    /// Draw-time scratch for the log status strip. Same lifetime
    /// rules as the other label buffers.
    log_status_buf:    [64]u8,
    /// Colour ranges for the log, rebuilt from the text on every
    /// draw. Rebuilding is cheaper to get right than keeping stored
    /// ranges in step with lines dropped from the front of the log.
    log_spans:         [log_span_capacity]zest.TextView(zest.Color).Span,
    /// Source of timestamps for toast expiry.
    io:                std.Io,
    /// Focus state for the forms tab.
    forms_focus:       FormsFocus,
    /// Which control in the options pane keys act on.
    form_control:      FormControl,
    sound:             zest.Checkbox(zest.Color),
    fog:               zest.Checkbox(zest.Color),
    difficulty:        zest.Slider(zest.Color),
    turn_timer:        zest.Slider(zest.Color),
    /// Draw-time scratch for the two slider readouts.
    slider_value_bufs: [2][16]u8,
    notes:             zest.TextArea(zest.Color, notes_capacity),
    /// Focus state for the campaign tab.
    campaign_focus:    CampaignFocus,
    /// Which control in the orders pane keys act on.
    order_control:     OrderControl,
    forces:            zest.Tree(zest.Color, forces_nodes.len),
    stance:            zest.RadioGroup(zest.Color, Stance),
    weather:           zest.Select(zest.Color, Weather),
    end_turn_button:   zest.Button(zest.Color),
    end_turn_confirm:  zest.Confirm(zest.Color, EndTurn),
    turn:              u16,
    standing:          std.EnumArray(Front, f32),
    /// Draw-time scratch for each front's readout.
    standing_bufs:     [@typeInfo(Front).@"enum".fields.len][8]u8,
    /// Draw-time scratch for the chart's heading and the dialog's
    /// question. Separate because screen cells point into the text
    /// until the frame is rendered, so one buffer cannot serve two
    /// strings in the same frame.
    fronts_title_buf:  [48]u8,
    question_buf:      [96]u8,
    palette:           zest.CommandPalette(zest.Color, palette_entries.len),
    toasts:            zest.Toast(zest.Color, 4),
    /// What Tab cycles while a modal is open: a single slot, so the
    /// panes behind the modal keep their focus.
    modal_focus:       zest.FocusStack,
};

fn activeFocus(state: *State) *zest.FocusStack {
    // While a popup, menu or dialog is open, Tab must not move focus
    // between the panes hidden behind it. A one-slot stack gives Tab
    // nowhere to go.
    if (anyModalOpen(state)) return &state.modal_focus;
    return tabs[state.tab.active].activeFocus(state);
}

fn anyModalOpen(state: *State) bool {
    return state.palette.isOpen() or state.search_popup.is_open or
        state.help_popup.is_open or campaignModalOpen(state);
}

fn showcaseActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(showcase_layout, &state.focus);
}

fn dashboardActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(dashboard_layout, &state.dashboard_focus);
}

fn logActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(log_layout, &state.log_focus);
}

fn formsActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(forms_layout, &state.forms_focus);
}

fn campaignActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(campaign_layout, &state.campaign_focus);
}

fn toast(state: *State, kind: zest.ToastKind, text: []const u8) void {
    state.toasts.show(kind, text, std.Io.Timestamp.now(state.io, .awake));
}

/// Append `line` plus a newline to the event log. When the buffer
/// is full, whole lines are dropped from the front until the new
/// line fits, so the log always starts on a line boundary.
///
/// Dropping lines shifts every remaining row up. With wrap off one
/// line is one row, so the view's scroll offset is pulled back by
/// the dropped count and a user reading history keeps their place;
/// with wrap on the row count per line is only known at draw time
/// and the view drifts by however many rows the dropped lines took.
fn appendLog(state: *State, line: []const u8) void {
    const needed = line.len + 1;
    if (needed > log_capacity) return;
    var dropped: usize = 0;
    while (state.log_len + needed > log_capacity) {
        // The buffer only ever holds newline-terminated lines, so a
        // full buffer always has a newline to cut at.
        const nl = std.mem.indexOfScalar(u8, state.log_buf[0..state.log_len], '\n').?;
        const cut = nl + 1;
        std.mem.copyForwards(u8, state.log_buf[0 .. state.log_len - cut], state.log_buf[cut..state.log_len]);
        state.log_len -= cut;
        dropped += 1;
    }
    if (!state.log_view.wrap) state.log_view.scroll -|= dropped;
    @memcpy(state.log_buf[state.log_len..][0..line.len], line);
    state.log_buf[state.log_len + line.len] = '\n';
    state.log_len += needed;
}

/// Append the next mock event, stamped with the elapsed demo time
/// derived from the tick counter (100 ms per tick).
fn appendMockLogLine(state: *State) void {
    const n = state.tick_counter / 5;
    const tenths = state.tick_counter;
    var buf: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "[{d:0>2}:{d:0>2}.{d}] {s: <9}  {s}", .{
        tenths / 600,
        (tenths / 10) % 60,
        tenths % 10,
        log_sources[n % log_sources.len],
        log_messages[n % log_messages.len],
    }) catch return;
    appendLog(state, line);
}

/// Set the active focus domain to the sidebar and select the
/// named pane inside it. One helper keeps caller sites from
/// reaching into `state.focus`'s internals directly — the search
/// popup and the numeric-shortcut handler both jump into the
/// sidebar's files/branches/commits/stash panes and shouldn't
/// need to know the two-line dance.
///
/// `pane` is `anytype` because the pane enum is a private local
/// inside `DomainFocusType(...)` and isn't reachable by name from
/// here; the `sidebar.set()` call still type-checks the argument.
fn focusSidebarPane(state: *State, pane: anytype) void {
    state.focus.active_domain = .sidebar;
    state.focus.sidebar.set(pane);
}

/// ASCII-fold substring search: returns the index of the first
/// occurrence of `needle` in `haystack` under ASCII case folding,
/// or null when there's no match. Empty needle matches at index 0.
///
/// ASCII-only by design — matches the TextInput widget's own
/// contract, so the search box and the widget agree on what
/// "case-insensitive" means. A unicode-aware search would need a
/// proper case-fold (locale-dependent Turkish I, ß → SS, etc.).
fn asciiIndexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (haystack.len < needle.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var match = true;
        for (needle, 0..) |n, j| {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(n)) {
                match = false;
                break;
            }
        }
        if (match) return i;
    }
    return null;
}

/// Format a fraction in [0,1] as "{N}%" into `buf`. Returns the formatted
/// slice; the buffer's contents stay stable for the slice's lifetime, so
/// callers pass a State-owned buffer for frame-spanning use.
///
/// NaN is coerced to zero before the clamp — `std.math.clamp` propagates
/// NaN through IEEE 754 and `@intFromFloat(NaN)` is illegal behavior
/// (UB in ReleaseFast, panic in ReleaseSafe). The same guard the widget
/// layer uses in `subcell.Discretise.measure` applies to demo code that
/// crosses the `f32 → int` boundary.
fn fmtPct(buf: []u8, fraction: f32) []const u8 {
    const safe = if (std.math.isNan(fraction)) 0.0 else fraction;
    const pct: u32 = @intFromFloat(std.math.clamp(safe, 0.0, 1.0) * 100.0);
    return std.fmt.bufPrint(buf, "{d}%", .{pct}) catch "";
}

/// Format a "{prefix}  {N}%" label for the dashboard's gauge headings.
/// Shares the NaN-safety guard from `fmtPct`.
fn fmtPctLabel(buf: []u8, prefix: []const u8, fraction: f32) []const u8 {
    const safe = if (std.math.isNan(fraction)) 0.0 else fraction;
    const pct: u32 = @intFromFloat(std.math.clamp(safe, 0.0, 1.0) * 100.0);
    return std.fmt.bufPrint(buf, "{s}  {d}%", .{ prefix, pct }) catch "";
}

// --- Widget instances --------------------------------------------------------

// Shared focus-aware style pairs. Each focusable bordered pane uses the
// same border and label styling, declared once.
const border_styles = zest.ByFocus(zest.DefaultStyle){
    .focused   = .{ .fg = .color_4 },
    .unfocused = .{ .fg = .color_8 },
};
const label_styles = zest.ByFocus(zest.DefaultStyle){
    .focused   = .{ .fg = .color_4, .text = .{ .bold = true } },
    .unfocused = .{},
};

const progress_bar = zest.ProgressBar(zest.Color){
    .filled_style = .{ .fg = .color_2 }, // green
};

// Vertical level meter on the right side of the bottom strip; fraction
// tracks the sidebar's selected file so moving the cursor raises the fill.
const loading_gauge = zest.Gauge(zest.Color){
    .orientation  = .vertical,
    .filled_style = .{ .fg = .color_4 }, // blue
};

const progress_sparkline = zest.Sparkline(zest.Color){
    .style = .{ .fg = .color_2 }, // green
};

const title_bar = zest.TitleBar(zest.Color){};

// Shared look for the forms tab's controls: the active control is
// blue and bold, the rest recede to grey, labels stay readable.
const form_checkbox_chrome = zest.Checkbox(zest.Color){
    .box_style   = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_8 } },
    .label_style = .{ .fg = .color_7 },
};
const form_slider_chrome = zest.Slider(zest.Color){
    .filled_style = .{ .fg = .color_4 },
    .empty_style  = .{ .fg = .color_8 },
    .knob_style   = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_7 } },
};

// --- Showcase widget instances ----------------------------------------------
//
// Multiple ProgressBar / Gauge / Sparkline instances with distinct styles
// let the showcase pane demonstrate the visual variety the widgets cover —
// different colours, orientations, fill levels — without re-typing the
// construction.

const showcase_bar_green  = zest.ProgressBar(zest.Color){ .filled_style = .{ .fg = .color_2 } };
const showcase_bar_blue   = zest.ProgressBar(zest.Color){ .filled_style = .{ .fg = .color_4 } };
const showcase_bar_purple = zest.ProgressBar(zest.Color){ .filled_style = .{ .fg = .color_5 } };

const showcase_h_gauge_green  = zest.Gauge(zest.Color){ .orientation = .horizontal, .filled_style = .{ .fg = .color_2 } };
const showcase_h_gauge_yellow = zest.Gauge(zest.Color){ .orientation = .horizontal, .filled_style = .{ .fg = .color_3 } };
const showcase_h_gauge_red    = zest.Gauge(zest.Color){ .orientation = .horizontal, .filled_style = .{ .fg = .color_1 } };

const showcase_v_gauge_blue   = zest.Gauge(zest.Color){ .orientation = .vertical, .filled_style = .{ .fg = .color_4 } };
const showcase_v_gauge_green  = zest.Gauge(zest.Color){ .orientation = .vertical, .filled_style = .{ .fg = .color_2 } };
const showcase_v_gauge_purple = zest.Gauge(zest.Color){ .orientation = .vertical, .filled_style = .{ .fg = .color_5 } };

// --- Dashboard widget instances ---------------------------------------------

const cpu_gauge = zest.Gauge(zest.Color){
    .orientation  = .horizontal,
    .filled_style = .{ .fg = .color_2 }, // green
};
const ram_gauge = zest.Gauge(zest.Color){
    .orientation  = .horizontal,
    .filled_style = .{ .fg = .color_4 }, // blue
};
const net_sparkline = zest.Sparkline(zest.Color){
    .style = .{ .fg = .color_5 },
};

// Showcase table — three columns demonstrating mixed Size variants and
// per-column alignment. Selection highlight uses the same widget theme
// the sidebar list consumes, so the focused row reads consistently.
const showcase_table_columns = [_]zest.TableColumn(zest.Color){
    .{ .header = "Widget",   .size = .{ .fraction = 2 } },
    .{ .header = "Frames",   .size = .{ .fixed = 8 }, .alignment = .right },
    .{ .header = "Notes",    .size = .{ .fraction = 3 } },
};
const showcase_table_rows = [_][]const []const u8{
    &.{ "ProgressBar(C)", "1",  "sub-cell precision"   },
    &.{ "Gauge(C)",       "1",  "horizontal / vertical" },
    &.{ "Spinner(C)",     "8",  "frame sets"           },
};

// --- Draw --------------------------------------------------------------------

/// Widget gallery — each library widget rendered in several
/// configurations on the terminal's default background so the
/// colours of the widgets themselves carry the visual. Sections
/// short-circuit on `inner.height` so a small terminal degrades
/// gracefully — top sections show, lower ones clip.
fn drawShowcase(
    win: vaxis.Window,
    focused: bool,
    selected_file: []const u8,
    theme: zest.DefaultTheme,
    state: *State,
) void {
    const inner = win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(focused)) },
    });
    if (inner.height == 0) return;

    // Title row — widget name in focus accent, file path in muted body text.
    _ = inner.print(&.{
        .{ .text = "showcase  ",
           .style = theme.resolve(zest.DefaultStyle{
               .fg   = if (focused) .color_4 else null,
               .text = .{ .bold = focused },
           }) },
        .{ .text = selected_file,
           .style = theme.resolve(zest.DefaultStyle{ .fg = .color_7 }) },
    }, .{ .row_offset = 0 });

    var row: u16 = 2;
    if (row >= inner.height) return;

    // --- helpers -----------------------------------------------------------

    const header = struct {
        fn write(w: vaxis.Window, t: zest.DefaultTheme, r: u16, name: []const u8, accent: zest.Color, desc: []const u8) void {
            _ = w.print(&.{
                .{ .text = name,
                   .style = t.resolve(zest.DefaultStyle{ .fg = accent, .text = .{ .bold = true } }) },
                .{ .text = "  ·  ",
                   .style = t.resolve(zest.DefaultStyle{ .fg = .color_8 }) },
                .{ .text = desc,
                   .style = t.resolve(zest.DefaultStyle{ .fg = .color_8 }) },
            }, .{ .row_offset = r });
        }
    };

    // --- ProgressBar(C) ----------------------------------------------------
    header.write(inner, theme, row, "ProgressBar(C)", .color_2,
        "determinate, 1/8 sub-cell precision, overlaid label");
    row += 1;
    if (row >= inner.height) return;

    const bars = [_]struct {
        bar:           zest.ProgressBar(zest.Color),
        frac:          f32,
        bg_fill:       zest.Color,
        label_buf_idx: usize,
    }{
        .{ .bar = showcase_bar_green,  .frac = 0.20, .bg_fill = .color_2, .label_buf_idx = 0 },
        .{ .bar = showcase_bar_blue,   .frac = 0.55, .bg_fill = .color_4, .label_buf_idx = 1 },
        .{ .bar = showcase_bar_purple, .frac = 0.85, .bg_fill = .color_5, .label_buf_idx = 2 },
    };
    for (bars) |b| {
        if (row >= inner.height) return;
        const bar_win = inner.child(.{ .x_off = 2, .y_off = row, .height = 1, .width = inner.width -| 4 });
        const label = fmtPct(state.showcase_label_bufs[b.label_buf_idx][0..], b.frac);
        b.bar.draw(bar_win, b.frac, theme, .{
            .text       = label,
            .in_filled  = .{ .fg = .background, .bg = b.bg_fill,  .text = .{ .bold = true } },
            .in_partial = .{ .fg = .color_7,    .bg = .color_8,   .text = .{ .bold = true } },
            .in_empty   = .{ .fg = .color_7,                       .text = .{ .bold = true } },
        });
        row += 1;
    }
    row += 1;

    // --- Gauge(C) horizontal ----------------------------------------------
    if (row >= inner.height) return;
    header.write(inner, theme, row, "Gauge(C) horizontal", .color_3,
        "same eighths math, any aspect ratio");
    row += 1;

    const h_gauges = [_]struct {
        gauge:   zest.Gauge(zest.Color),
        frac:    f32,
        caption: []const u8,
    }{
        .{ .gauge = showcase_h_gauge_green,  .frac = 0.25, .caption = "  CPU   25%" },
        .{ .gauge = showcase_h_gauge_yellow, .frac = 0.60, .caption = "  RAM   60%" },
        .{ .gauge = showcase_h_gauge_red,    .frac = 0.92, .caption = "  DISK  92%" },
    };
    for (h_gauges) |h| {
        if (row >= inner.height) return;
        const gauge_width: u16 = @min(@as(u16, 24), (inner.width -| 4) / 2);
        const gauge_win = inner.child(.{ .x_off = 2, .y_off = row, .height = 1, .width = gauge_width });
        h.gauge.draw(gauge_win, h.frac, theme, .{});
        const cap_win = inner.child(.{ .x_off = 2 + gauge_width, .y_off = row, .height = 1 });
        zest.Text.draw(cap_win, h.caption,
            zest.DefaultStyle{ .fg = .color_7 }, theme, .{});
        row += 1;
    }
    row += 1;

    // --- Gauge(C) vertical -----------------------------------------------
    if (row >= inner.height) return;
    header.write(inner, theme, row, "Gauge(C) vertical", .color_4,
        "level meters, bottom-anchored fill");
    row += 1;

    const v_gauge_block_height: u16 = 5;
    const v_gauges = [_]struct {
        gauge: zest.Gauge(zest.Color),
        frac:  f32,
        label: []const u8,
    }{
        .{ .gauge = showcase_v_gauge_blue,   .frac = 0.30, .label = "30%" },
        .{ .gauge = showcase_v_gauge_green,  .frac = 0.65, .label = "65%" },
        .{ .gauge = showcase_v_gauge_purple, .frac = 0.95, .label = "95%" },
    };
    var v_col: u16 = 2;
    for (v_gauges) |vg| {
        if (row + v_gauge_block_height > inner.height) break;
        const v_win = inner.child(.{
            .x_off  = v_col,
            .y_off  = row,
            .width  = 4,
            .height = v_gauge_block_height,
        });
        vg.gauge.draw(v_win, vg.frac, theme, .{
            .text  = vg.label,
            .style = .{ .fg = .color_7, .text = .{ .bold = true } },
        });
        v_col += 6;
    }
    row += v_gauge_block_height + 1;

    // --- Spinner(C) ------------------------------------------------------
    //
    // 2x4 grid of all eight built-in frame sets, all sharing
    // state.spinner.frame_index (mod each set's length) so the grid
    // animates in lockstep with the footer spinner.
    if (row >= inner.height) return;
    header.write(inner, theme, row, "Spinner(C)", .color_3,
        "8 built-in frame sets, advance once per tick");
    row += 1;

    const sp_specs = [_]struct {
        frames: []const []const u8,
        fg:     zest.Color,
        label:  []const u8,
    }{
        // Row 1
        .{ .frames = zest.spinner_frames.braille,  .fg = .color_4, .label = "braille"  },
        .{ .frames = zest.spinner_frames.line,     .fg = .color_2, .label = "line"     },
        .{ .frames = zest.spinner_frames.pulse,    .fg = .color_5, .label = "pulse"    },
        .{ .frames = zest.spinner_frames.dots,     .fg = .color_6, .label = "dots"     },
        // Row 2
        .{ .frames = zest.spinner_frames.arc,      .fg = .color_3, .label = "arc"      },
        .{ .frames = zest.spinner_frames.circle,   .fg = .color_4, .label = "circle"   },
        .{ .frames = zest.spinner_frames.triangle, .fg = .color_1, .label = "triangle" },
        .{ .frames = zest.spinner_frames.block,    .fg = .color_2, .label = "block"    },
    };
    const sp_cols: u16 = 4;
    const sp_cell_w: u16 = (inner.width -| 4) / sp_cols;
    for (sp_specs, 0..) |sp, i| {
        const grid_row = @as(u16, @intCast(i / sp_cols));
        const grid_col = @as(u16, @intCast(i % sp_cols));
        const sp_row = row + grid_row;
        if (sp_row >= inner.height) break;
        const sp_x = 2 + grid_col * sp_cell_w;
        if (sp_x >= inner.width) continue;
        const sp_win = inner.child(.{ .x_off = sp_x, .y_off = sp_row, .height = 1 });
        const spinner = zest.Spinner(zest.Color){
            .frames      = sp.frames,
            .frame_index = (state.tick_counter / 4) % sp.frames.len,
            .style       = .{ .fg = sp.fg, .text = .{ .bold = true } },
        };
        spinner.draw(sp_win, theme);
        const lbl_win = inner.child(.{ .x_off = sp_x + 2, .y_off = sp_row, .height = 1 });
        zest.Text.draw(lbl_win, sp.label,
            zest.DefaultStyle{ .fg = .color_7 }, theme, .{});
    }
    row += 2 + 1;

    // --- Sparkline(C) -----------------------------------------------------
    if (row >= inner.height) return;
    header.write(inner, theme, row, "Sparkline(C)", .color_5,
        "9-level data viz, right-edge anchored");
    row += 1;

    // Synthetic sine wave + live progress_history.
    if (row < inner.height) {
        var sine: [80]f32 = undefined;
        for (&sine, 0..) |*v, i| {
            v.* = 0.5 + 0.4 * @sin(@as(f32, @floatFromInt(i)) * 0.35);
        }
        const sl_win = inner.child(.{ .x_off = 2, .y_off = row, .height = 1, .width = inner.width -| 4 });
        const sl = zest.Sparkline(zest.Color){ .style = .{ .fg = .color_4 } };
        sl.draw(sl_win, &sine, theme);
        row += 1;
    }
    if (row < inner.height) {
        const sl_win = inner.child(.{ .x_off = 2, .y_off = row, .height = 1, .width = inner.width -| 4 });
        const sl = zest.Sparkline(zest.Color){ .style = .{ .fg = .color_2 } };
        sl.draw(sl_win, &state.progress_history, theme);
        row += 1;
    }
    row += 1;

    // --- Table(C) ---------------------------------------------------------
    if (row >= inner.height) return;
    header.write(inner, theme, row, "Table(C)", .color_3,
        "column-typed data grid with selection highlight");
    row += 1;

    // Static showcase table — header row plus the three sample rows.
    // Renders the selection highlight using the demo's mocha widget
    // theme; the focused flag is wired to the showcase pane's own
    // focused state so toggling Ctrl-W shifts the highlight intensity
    // alongside the panel border.
    if (row + 4 <= inner.height) {
        const tbl_win = inner.child(.{
            .x_off  = 2,
            .y_off  = row,
            .width  = inner.width -| 4,
            .height = 4,
        });
        state.showcase_table.draw(tbl_win, &showcase_table_rows, focused, theme);
        row += 5;
    }

    // --- TitleBar(C) caps variants ---------------------------------------
    if (row >= inner.height) return;
    header.write(inner, theme, row, "TitleBar(C)", .color_6,
        "flat / round / slant / custom cap shapes");
    row += 1;

    if (row < inner.height) {
        const cap_specs = [_]struct {
            caps:  zest.TitleCaps,
            label: []const u8,
        }{
            .{ .caps = .none,                          .label = "flat"   },
            .{ .caps = .round,                         .label = "round"  },
            .{ .caps = .slant,                         .label = "slant"  },
            .{ .caps = .{ .custom = .{ "(", ")" } },   .label = "custom" },
        };
        const cell_w: u16 = inner.width / @as(u16, cap_specs.len);
        for (cap_specs, 0..) |cap, i| {
            const cell_x: u16 = @as(u16, @intCast(i)) * cell_w;
            const cell_win = inner.child(.{
                .x_off  = cell_x,
                .y_off  = row,
                .width  = cell_w,
                .height = 1,
            });
            title_bar.draw(cell_win, theme, .{
                .text  = " zest demo ",
                .style = .{ .fg = .background, .bg = .color_3, .text = .{ .bold = true } },
                .caps  = cap.caps,
            });
            if (row + 1 < inner.height) {
                const cap_win = inner.child(.{
                    .x_off  = cell_x,
                    .y_off  = row + 1,
                    .width  = cell_w,
                    .height = 1,
                });
                zest.Text.draw(cap_win, cap.label,
                    zest.DefaultStyle{ .fg = .color_8 }, theme,
                    .{ .anchor = .{ .horizontal = .center, .vertical = .top } });
            }
        }
        row += 2;
    }
}

fn drawSidebarPane(panel: zest.Panel, label: []const u8, theme: zest.DefaultTheme) vaxis.Window {
    const inner = panel.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(panel.focused)) },
    });
    if (inner.height > 0) {
        zest.Text.draw(inner, label, label_styles.pick(panel.focused), theme, .{});
    }
    return inner;
}

fn draw(state: *State, win: vaxis.Window) void {
    win.clear();

    const theme: zest.DefaultTheme = if (state.no_color)
        zest.DefaultTheme.noColor()
    else if (state.color_scheme == .dark)
        zest.catppuccin_mocha
    else
        zest.catppuccin_latte;

    // Frame regions: header, tab strip, content area, footer.
    const header_win  = win.child(.{ .y_off = 0,                       .height = header_h });
    const tabs_win    = win.child(.{ .y_off = header_h,                .height = tabs_h });
    const content_y:    u16 = header_h + tabs_h;
    const content_hgt:  u16 = win.height -| chrome_h;
    const content_win = win.child(.{ .y_off = content_y,               .height = content_hgt });
    const footer_win  = win.child(.{ .y_off = win.height -| footer_h,  .height = footer_h });

    // Header
    title_bar.draw(header_win, theme, .{
        .text  = " Zest ",
        .style = .{ .fg = .background, .bg = .color_3, .text = .{ .bold = true } },
        .caps  = .round,
    });

    // Tab strip
    state.tab.draw(tabs_win, theme);

    // Active tab content — dispatch through the `tabs` table so
    // adding a tab is one entry, not three edits.
    state.content_area = zest.HitArea.of(content_win);
    tabs[state.tab.active].draw(state, content_win, theme);

    // Footer: spinner glyph at col 0, keybindings hint two cols over.
    state.spinner.draw(footer_win, theme);
    const footer_keys = footer_win.child(.{
        .x_off = 2,
        .width = footer_win.width -| 2,
    });
    zest.Text.draw(footer_keys,
        global_keys.hints,
        zest.DefaultStyle{ .fg = .color_7 }, theme, .{});

    // Popups overlay the active tab when open. Drawn last so
    // they sit above the tab content and the footer is still
    // visible underneath. Update routing gates on `is_open` so
    // only one popup is ever open at once — no ordering concern.
    drawHelpPopup(state, win, theme);
    drawSearchPopup(state, win, theme);
    drawCampaignOverlays(state, win, theme);
    state.palette.draw(win, &palette_labels, theme);
    // Toasts go above everything, popups included: a notice raised by
    // a palette pick has to be visible as the palette closes. Every
    // tab frames its panes out to the content edge, so the stack
    // stands off by the width of that frame to stay inside it.
    state.toasts.draw(content_win.child(.{
        .width = content_win.width -| 1,
        .height = content_win.height -| 1,
    }), theme);
}

/// Single-row child inside a popup body, insetting the left/right
/// edges by one column so the row doesn't sit flush against the
/// border. Used by every popup body renderer for consistent
/// interior padding.
fn paddedRow(body: vaxis.Window, y_off: u16) vaxis.Window {
    return body.child(.{
        .x_off  = 1,
        .y_off  = y_off,
        .width  = body.width -| 2,
        .height = 1,
    });
}

fn drawSearchPopup(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    const body = state.search_popup.draw(win, theme) orelse return;
    if (body.width == 0 or body.height == 0) return;
    state.search_input.draw(paddedRow(body, 0), theme);
    if (body.height >= 3) {
        zest.Text.draw(paddedRow(body, 2),
            "Enter to jump to first match  ·  Esc to cancel",
            zest.DefaultStyle{ .fg = .color_8, .bg = .color_0 }, theme, .{});
    }
}

fn drawHelpPopup(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    const body_opt = state.help_popup.draw(win, theme);
    const body = body_opt orelse return;
    if (body.height == 0) return;
    // Body sits on color_0 (matches the popup's body_style); every
    // text segment carries this bg so the resolved cells don't
    // punch through to terminal-default and break the surface.
    const body_bg: zest.Color = .color_0;
    const key_style:  zest.DefaultStyle = .{ .fg = .color_4, .bg = body_bg, .text = .{ .bold = true } };
    const desc_style: zest.DefaultStyle = .{ .fg = .color_7, .bg = body_bg };

    const lines = comptime global_keys.help ++ &view_help;
    // Every key column is as wide as the widest, so the
    // descriptions line up whatever the keys are.
    const key_width = comptime blk: {
        var widest: usize = 0;
        for (lines) |l| widest = @max(widest, std.unicode.utf8CountCodepoints(l.keys) catch l.keys.len);
        break :blk widest;
    };
    // Single inner-padding row at the top so the first line breathes
    // beneath the title bar.
    var row: u16 = 1;
    for (lines) |l| {
        if (row >= body.height) break;
        _ = body.print(&.{
            .{ .text = l.keys, .style = theme.resolve(key_style) },
        }, .{ .row_offset = row, .col_offset = 2, .wrap = .none });
        // Clipped rather than wrapped: a wrapped tail would land on
        // the next row and be partly painted over by its keys.
        _ = body.print(&.{
            .{ .text = l.text, .style = theme.resolve(desc_style) },
        }, .{ .row_offset = row, .col_offset = 2 + key_width + 3, .wrap = .none });
        row += 1;
    }
}

fn drawShowcaseTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(showcase_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.focus);

    const files_inner = drawSidebarPane(p.files,    "1 files",    theme);
    _ = drawSidebarPane(p.branches, "2 branches", theme);
    _ = drawSidebarPane(p.commits,  "3 commits",  theme);
    _ = drawSidebarPane(p.stash,    "4 stash",    theme);

    const list_win = files_inner.child(.{ .y_off = 1, .height = files_inner.height -| 1 });
    state.files_list.draw(list_win, &files_items, p.files.focused, theme);

    drawShowcase(p.showcase.win, p.showcase.focused,
        files_items[state.files_list.selected], theme, state);

    // Progress bar with a centred percentage label.
    const pct_text = fmtPct(&state.progress_text_buf, state.progress_fraction);
    progress_bar.draw(p.progress.win, state.progress_fraction, theme, .{
        .text       = pct_text,
        .in_filled  = .{ .fg = .background, .bg = .color_2, .text = .{ .bold = true } },
        .in_partial = .{ .fg = .color_7,    .bg = .color_8, .text = .{ .bold = true } },
        .in_empty   = .{ .fg = .color_7,                    .text = .{ .bold = true } },
    });

    // Gauge fraction tracks the sidebar's selected file.
    const loading_fraction = if (files_items.len > 0)
        @as(f32, @floatFromInt(state.files_list.selected + 1)) /
        @as(f32, @floatFromInt(files_items.len))
    else
        0.0;
    const gauge_text = fmtPct(&state.gauge_text_buf, loading_fraction);
    loading_gauge.draw(p.loading.win, loading_fraction, theme, .{
        .text  = gauge_text,
        .style = .{ .fg = .foreground, .text = .{ .bold = true } },
    });

    progress_sparkline.draw(p.log.win, &state.progress_history, theme);
}

fn drawDashboardTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(dashboard_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.dashboard_focus);

    drawDashboardOverview(state, p.overview.win, theme);
    drawDashboardNetwork(state, p.network.win, theme);
    const rows = formatProcessRows(state);
    state.dashboard_table.draw(p.processes.win, rows, p.processes.focused, theme);
}

fn drawLogTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(log_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.log_focus);

    const inner = p.events.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(p.events.focused)) },
    });
    const log_text = state.log_buf[0..state.log_len];
    state.log_view.drawStyled(inner, log_text, logSpans(state, log_text), theme);

    const log = state.log_buf[0..state.log_len];
    const status = std.fmt.bufPrint(&state.log_status_buf, " {d} lines  ·  {s}  ·  wrap {s}", .{
        std.mem.count(u8, log, "\n"),
        if (state.log_view.follow) "following" else "paused (G to follow)",
        if (state.log_view.wrap) "on" else "off",
    }) catch "";
    zest.Text.draw(p.log_status.win, status, zest.DefaultStyle{ .fg = .color_8 }, theme, .{});
}

/// Colour ranges for the log's fixed-column prefix: the timestamp
/// dimmed so the eye skips it, and each source in its own colour so
/// lines from one source can be followed down the page.
fn logSpans(state: *State, text: []const u8) []const zest.TextView(zest.Color).Span {
    const stamp_len = "[00:00.0]".len;
    const source_len = 9;
    const source_colors = [_]zest.Color{ .color_4, .color_2, .color_3, .color_5, .color_6 };
    var n: usize = 0;
    var start: usize = 0;
    while (start < text.len and n + 2 <= state.log_spans.len) {
        const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
        const line = text[start..end];
        // Lines not in the mock event format are left plain rather
        // than coloured on a guess.
        if (line.len > stamp_len + 1 + source_len and line[0] == '[') {
            const source = std.mem.trimEnd(u8, line[stamp_len + 1 ..][0..source_len], " ");
            var hash: usize = 0;
            for (source) |b| hash +%= b;
            state.log_spans[n] = .{ .start = start, .len = stamp_len, .style = .{ .fg = .color_8 } };
            state.log_spans[n + 1] = .{
                .start = start + stamp_len + 1,
                .len = source.len,
                .style = .{ .fg = source_colors[hash % source_colors.len], .text = .{ .bold = true } },
            };
            n += 2;
        }
        start = end + 1;
    }
    return state.log_spans[0..n];
}

fn drawCampaignTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(campaign_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.campaign_focus);

    const forces = p.forces.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(p.forces.focused)) },
    });
    state.forces.draw(forces.child(.{ .x_off = 1, .width = forces.width -| 1 }), &forces_nodes, p.forces.focused, theme);

    const orders = p.orders.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(p.orders.focused)) },
    });
    drawOrders(state, orders, p.orders.focused, theme);

    const fronts = p.fronts.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(false)) },
    });
    drawFronts(state, fronts, theme);

    const hint = if (p.forces.focused)
        " j/k: move  ·  h/l: close / open  ·  Tab: orders  ·  Ctrl-P: commands"
    else
        " " ++ orders_keys.hints ++ "  ←/→: stance  Enter: use  Tab: forces";
    zest.Text.draw(p.campaign_status.win, hint, zest.DefaultStyle{ .fg = .color_8 }, theme, .{});
}

fn drawOrders(state: *State, win: vaxis.Window, focused: bool, theme: zest.DefaultTheme) void {
    if (win.height < 7) return;
    const active = state.order_control;
    const heading = zest.DefaultStyle{ .fg = .color_8 };
    zest.Text.draw(formRow(win, 0), "Stance", heading, theme, .{});
    state.stance.draw(formRow(win, 1), focused and active == .stance, theme);
    zest.Text.draw(formRow(win, 3), "Weather", heading, theme, .{});
    const field = formRow(win, 4);
    const Field = @TypeOf(state.weather);
    state.weather.draw(field.child(.{ .width = Field.natural_width }), focused and active == .weather, theme);
    state.end_turn_button.draw(formRow(win, 6), "End turn", focused and active == .end_turn, theme);
}

fn drawFronts(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (win.height < 3) return;
    const title = std.fmt.bufPrint(&state.fronts_title_buf, "Standing after turn {d}", .{state.turn}) catch "Standing";
    zest.Text.draw(formRow(win, 0), title, zest.DefaultStyle{ .fg = .color_7, .text = .{ .bold = true } }, theme, .{});

    const Chart = zest.BarChart(zest.Color);
    var bars = Chart.barsOf(Front, state.standing);
    const colours = [_]zest.Color{ .color_4, .color_2, .color_5 };
    for (&bars, 0..) |*bar, i| {
        bar.text = std.fmt.bufPrint(&state.standing_bufs[i], "{d:.1}", .{bar.value}) catch "";
        bar.style = .{ .fg = colours[i % colours.len] };
    }
    const chart: Chart = .{ .max = standing_max, .label_style = .{ .fg = .color_7 }, .text_style = .{ .fg = .color_7 } };
    chart.draw(win.child(.{ .x_off = 1, .y_off = 2, .width = win.width -| 2 }), &bars, theme);
}

/// The weather menu and the end-turn dialog, drawn over everything
/// but the palette and toasts. Each is only ever open on the
/// campaign tab, because both hold every key and click until they
/// close.
fn drawCampaignOverlays(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    state.weather.drawMenu(win, theme);
    if (!state.end_turn_confirm.isOpen()) return;
    const question = std.fmt.bufPrint(&state.question_buf, "End turn {d}?\nStance: {s}  ·  Weather: {s}", .{
        state.turn,
        zest.RadioGroup(zest.Color, Stance).label(state.stance.value),
        zest.Select(zest.Color, Weather).label(state.weather.value),
    }) catch "End the turn?";
    state.end_turn_confirm.draw(win, question, theme);
}

fn drawFormsTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(forms_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.forms_focus);

    const options = p.options.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(p.options.focused)) },
    });
    drawFormOptions(state, options, p.options.focused, theme);

    const notes = p.notes.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(border_styles.pick(p.notes.focused)) },
    });
    state.notes.draw(notes, p.notes.focused, theme);

    const hint = if (p.notes.focused)
        " typing edits the notes  ·  Esc: back to options  ·  Ctrl-S: save"
    else
        " j/k: choose  ·  space: toggle  ·  ←/→: adjust  ·  Tab: notes  ·  Ctrl-P: commands";
    zest.Text.draw(p.forms_status.win, hint, zest.DefaultStyle{ .fg = .color_8 }, theme, .{});
}

/// One inset row of the options pane, so controls do not sit flush
/// against the border.
fn formRow(win: vaxis.Window, y: u16) vaxis.Window {
    return win.child(.{ .x_off = 1, .y_off = y, .width = win.width -| 2, .height = 1 });
}

fn drawFormOptions(state: *State, win: vaxis.Window, focused: bool, theme: zest.DefaultTheme) void {
    if (win.height < 5) return;
    const active = state.form_control;
    state.sound.draw(formRow(win, 0), "Sound effects", focused and active == .sound, theme);
    state.fog.draw(formRow(win, 1), "Fog of war", focused and active == .fog, theme);

    const difficulty = std.fmt.bufPrint(&state.slider_value_bufs[0], "{d} of 5", .{state.difficulty.value}) catch "";
    drawFormSlider(&state.difficulty, formRow(win, 3), "Difficulty", difficulty, focused and active == .difficulty, theme);

    const timer = if (state.turn_timer.value == 0)
        "off"
    else
        std.fmt.bufPrint(&state.slider_value_bufs[1], "{d} s", .{state.turn_timer.value}) catch "";
    drawFormSlider(&state.turn_timer, formRow(win, 4), "Turn timer", timer, focused and active == .turn_timer, theme);
}

/// A slider between a fixed-width label and its readout, so the
/// tracks of stacked sliders line up.
fn drawFormSlider(
    slider: *zest.Slider(zest.Color),
    row: vaxis.Window,
    label: []const u8,
    readout: []const u8,
    focused: bool,
    theme: zest.DefaultTheme,
) void {
    const label_w: u16 = 14;
    const readout_w: u16 = 8;
    if (row.width <= label_w + readout_w) return;
    zest.Text.draw(row.child(.{ .width = label_w }), label, zest.DefaultStyle{ .fg = .color_7 }, theme, .{});
    slider.draw(row.child(.{ .x_off = label_w, .width = row.width - label_w - readout_w }), focused, theme);
    zest.Text.draw(row.child(.{ .x_off = row.width - readout_w + 1 }), readout, zest.DefaultStyle{ .fg = .color_7 }, theme, .{});
}

fn drawDashboardOverview(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (win.height == 0) return;
    const half_w: u16 = win.width / 2;
    if (half_w < 6) return;

    const cpu_label = fmtPctLabel(&state.cpu_label_buf, "CPU", state.cpu_fraction);
    const ram_label = fmtPctLabel(&state.ram_label_buf, "RAM", state.ram_fraction);
    const label_style = zest.DefaultStyle{ .fg = .color_7, .text = .{ .bold = true } };

    const cpu_win = win.child(.{ .width = half_w });
    cpu_gauge.draw(cpu_win, state.cpu_fraction, theme, .{
        .text  = cpu_label,
        .style = label_style,
    });

    const ram_win = win.child(.{ .x_off = half_w, .width = win.width - half_w });
    ram_gauge.draw(ram_win, state.ram_fraction, theme, .{
        .text  = ram_label,
        .style = label_style,
    });
}

fn drawDashboardNetwork(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (win.height == 0 or win.width == 0) return;
    const latest = std.math.clamp(
        state.net_history[state.net_history.len - 1],
        0.0,
        1.0,
    );
    const kbps: u32 = @intFromFloat(latest * net_peak_kbps);
    const label = std.fmt.bufPrint(
        &state.net_label_buf,
        "Network  ·  {d} KB/s",
        .{kbps},
    ) catch "";
    zest.Text.draw(win, label,
        zest.DefaultStyle{ .fg = .color_7, .text = .{ .bold = true } }, theme, .{});
    if (win.height >= 3) {
        const sl_y: u16 = win.height - 1;
        const sl_win = win.child(.{ .y_off = sl_y, .height = 1 });
        net_sparkline.draw(sl_win, &state.net_history, theme);
    }
}

fn update(state: *State, event: zest.Event, alloc: std.mem.Allocator) zest.UpdateResult {
    _ = alloc;
    switch (event) {
        .key_press => |key| {
            // Ctrl-C is the terminal's universal way out, so it is
            // honoured before any popup, menu or dialog can swallow
            // it as one of its own keys.
            if (key.matches('c', .{ .ctrl = true })) return .quit;

            // The palette is modal and opened over everything else,
            // so while it is up it sees every key first.
            switch (state.palette.handleKey(key, &palette_labels)) {
                .ignored => {},
                .handled, .dismissed => return .redraw,
                .chosen => |i| return runPaletteAction(state, palette_entries[i].action),
            }

            // Search popup takes priority when open — it's modal
            // AND routes keys into the TextInput, so no other
            // handler should see them. Esc cancels; Enter jumps
            // the files list and closes; everything else edits
            // the input.
            if (state.search_popup.is_open) {
                if (key.matches(vaxis.Key.escape, .{})) {
                    state.search_popup.close();
                    state.search_input.clear();
                    return .redraw;
                }
                if (key.matches(vaxis.Key.enter, .{})) {
                    const query = state.search_input.value();
                    if (query.len > 0) {
                        // Case-insensitive: users typing "README" expect
                        // to find "readme.md". ASCII-only fold matches
                        // the TextInput widget's own ASCII contract; a
                        // future unicode-aware input widget would need
                        // a proper case-fold instead.
                        for (files_items, 0..) |item, i| {
                            if (asciiIndexOfIgnoreCase(item, query) != null) {
                                state.files_list.selected = i;
                                focusSidebarPane(state, .files);
                                break;
                            }
                        }
                    }
                    state.search_popup.close();
                    state.search_input.clear();
                    return .redraw;
                }
                // Plain q is text here, so Ctrl-Q stands in for it.
                if (key.matches('q', .{ .ctrl = true })) return .quit;
                state.search_input.handleKey(key);
                return .redraw;
            }

            // Help popup gets first refusal on every key. Esc-while-
            // open closes it (handleKey returns true); other keys
            // while open fall through to nothing — the popup is
            // modal, so the tab content shouldn't see them.
            if (state.help_popup.handleKey(key)) return .redraw;
            if (state.help_popup.is_open) {
                // Modal: swallow non-Esc keys.
                if (global_keys.match(key) == .quit) return .quit;
                return .idle;
            }
            // A tab with an editor gets keys ahead of the global
            // shortcuts below, so its text can contain any letter.
            if (tabs[state.tab.active].claim) |claim| {
                if (claim(state, key)) |result| return result;
            }
            if (global_keys.match(key)) |action| switch (action) {
                .switch_tab => {
                    // The tab strip knows which of the keys goes
                    // which way.
                    state.tab.handleKey(key);
                    return .redraw;
                },
                .search => {
                    state.search_popup.open();
                    return .redraw;
                },
                .palette => {
                    state.palette.open();
                    return .redraw;
                },
                .help => {
                    state.help_popup.toggle();
                    return .redraw;
                },
                .quit => return .quit,
            };

            // Per-tab content routing — same dispatch as draw.
            return tabs[state.tab.active].update(state, key);
        },
        .mouse => |mouse| {
            switch (state.palette.handleMouse(mouse, &palette_labels)) {
                .ignored => {},
                // Motion over the palette changes nothing on screen;
                // every other event it takes may have.
                .handled => return if (mouse.type == .motion) .idle else .redraw,
                .dismissed => return .redraw,
                .chosen => |i| return runPaletteAction(state, palette_entries[i].action),
            }
            // The campaign's open menu or dialog is modal for the
            // mouse too, the tab strip included: a tab switch would
            // leave it open where its keys can no longer reach it.
            if (campaignModalOpen(state)) return mouseCampaignTab(state, mouse);
            // Toasts sit on top of everything else, so they get the
            // first look at clicks.
            if (state.toasts.handleMouse(mouse)) return .redraw;
            // Popups are modal for the mouse as for the keyboard: the
            // tab content underneath doesn't react while one is open.
            if (state.search_popup.is_open or state.help_popup.is_open) return .idle;
            if (state.tab.handleMouse(mouse)) return .redraw;
            return tabs[state.tab.active].mouse(state, mouse);
        },
        .winsize, .focus_changed => return .redraw,
        .color_scheme => |cs| {
            state.color_scheme = cs;
            state.files_list.widget_theme = if (cs == .dark) zest.mocha_widget else zest.latte_widget;
            return .redraw;
        },
        .tick => {
            // ~5 ticks/sec at the demo's 100 ms interval. Step is 0.005 so
            // one full bar cycle takes 20 s. Spinner advances once per
            // tick — best-effort cadence, may lurch under load.
            state.progress_fraction = @mod(state.progress_fraction + 0.005, 1.0);
            state.spinner.advance();
            _ = state.toasts.expire(std.Io.Timestamp.now(state.io, .awake));
            state.tick_counter +%= 1;
            if (state.tick_counter % 5 == 0) appendMockLogLine(state);
            // Shift the showcase history buffer left by one and append the
            // latest sample on the right. Demo simplification — see field doc.
            std.mem.copyForwards(
                f32,
                state.progress_history[0 .. state.progress_history.len - 1],
                state.progress_history[1..],
            );
            state.progress_history[state.progress_history.len - 1] = state.progress_fraction;

            // Dashboard mock walks — sine-driven so the gauges always
            // have something to show without depending on real sysinfo.
            const t: f32 = @as(f32, @floatFromInt(state.tick_counter)) * 0.05;
            state.cpu_fraction = 0.5 + 0.4 * @sin(t);
            state.ram_fraction = 0.4 + 0.2 * @sin(t * 0.3);
            std.mem.copyForwards(
                f32,
                state.net_history[0 .. state.net_history.len - 1],
                state.net_history[1..],
            );
            state.net_history[state.net_history.len - 1] = std.math.clamp(
                0.3 + 0.3 * @sin(t * 0.7) + 0.2 * @sin(t * 2.1),
                0.0,
                1.0,
            );
            return .redraw;
        },
        else => return .idle,
    }
}

fn runPaletteAction(state: *State, action: PaletteAction) zest.UpdateResult {
    switch (action) {
        .tab => |i| {
            state.tab.active = i;
            var buf: [32]u8 = undefined;
            toast(state, .info, std.fmt.bufPrint(&buf, "Switched to {s}", .{tabs[i].label}) catch tabs[i].label);
        },
        .toggle_wrap => {
            state.log_view.wrap = !state.log_view.wrap;
            toast(state, .info, if (state.log_view.wrap) "Log wrap on" else "Log wrap off");
        },
        .help => state.help_popup.open(),
        .quit => return .quit,
    }
    return .redraw;
}

/// Keys the forms tab takes before the global shortcuts: everything
/// the notes editor uses while it has focus, and the arrow and h/l
/// keys while a slider is the active control.
fn claimFormsKey(state: *State, key: vaxis.Key) ?zest.UpdateResult {
    if (state.forms_focus.form.is(.notes)) {
        if (key.matches(vaxis.Key.escape, .{})) {
            state.forms_focus.form.set(.options);
            return .redraw;
        }
        if (key.matches('s', .{ .ctrl = true })) {
            var buf: [48]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "Notes saved, {d} bytes", .{state.notes.value().len}) catch "Notes saved";
            toast(state, .success, text);
            return .redraw;
        }
        return if (state.notes.handleKey(key)) .redraw else null;
    }
    const slider = activeFormSlider(state) orelse return null;
    const is_adjust = key.matches(vaxis.Key.left, .{}) or key.matches(vaxis.Key.right, .{}) or
        key.matches('h', .{}) or key.matches('l', .{});
    if (!is_adjust) return null;
    // Claimed even when the value is already at its limit: letting
    // the key through would switch tabs under the user's hand.
    _ = slider.handleKey(key);
    return .redraw;
}

fn activeFormSlider(state: *State) ?*zest.Slider(zest.Color) {
    return switch (state.form_control) {
        .difficulty => &state.difficulty,
        .turn_timer => &state.turn_timer,
        .sound, .fog => null,
    };
}

fn updateFormsTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (!state.forms_focus.form.is(.options)) return .idle;
    const last: usize = @typeInfo(FormControl).@"enum".fields.len - 1;
    const index: usize = @intFromEnum(state.form_control);
    if (key.matches('j', .{}) or key.matches(vaxis.Key.down, .{})) {
        state.form_control = @enumFromInt(@min(index + 1, last));
        return .redraw;
    }
    if (key.matches('k', .{}) or key.matches(vaxis.Key.up, .{})) {
        state.form_control = @enumFromInt(index -| 1);
        return .redraw;
    }
    if (key.matches(vaxis.Key.home, .{}) or key.matches(vaxis.Key.end, .{})) {
        if (activeFormSlider(state)) |slider| _ = slider.handleKey(key);
        return .redraw;
    }
    switch (state.form_control) {
        .sound => if (state.sound.handleKey(key)) announceCheckbox(state, .sound),
        .fog => if (state.fog.handleKey(key)) announceCheckbox(state, .fog),
        .difficulty, .turn_timer => return .idle,
    }
    return .redraw;
}

fn announceCheckbox(state: *State, control: FormControl) void {
    const text = switch (control) {
        .sound => if (state.sound.checked) "Sound on" else "Sound off",
        .fog => if (state.fog.checked) "Fog of war on" else "Fog of war off",
        .difficulty, .turn_timer => return,
    };
    toast(state, .info, text);
}

fn mouseFormsTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    // Sliders go first: one being dragged owns the pointer even
    // after it leaves the track.
    if (state.difficulty.handleMouse(mouse)) return selectFormControl(state, .difficulty);
    if (state.turn_timer.handleMouse(mouse)) return selectFormControl(state, .turn_timer);
    const focused = focusClickedPane(forms_layout, &state.forms_focus, state.content_area, mouse);
    if (state.sound.handleMouse(mouse)) {
        announceCheckbox(state, .sound);
        return selectFormControl(state, .sound);
    }
    if (state.fog.handleMouse(mouse)) {
        announceCheckbox(state, .fog);
        return selectFormControl(state, .fog);
    }
    const edited = state.notes.handleMouse(mouse);
    return if (focused or edited) .redraw else .idle;
}

/// Makes the clicked control the active one, so keys that follow act
/// on what the user just touched.
fn selectFormControl(state: *State, control: FormControl) zest.UpdateResult {
    state.forms_focus.form.set(.options);
    state.form_control = control;
    return .redraw;
}

fn campaignModalOpen(state: *State) bool {
    return state.weather.is_open or state.end_turn_confirm.isOpen();
}

fn claimCampaignKey(state: *State, key: vaxis.Key) ?zest.UpdateResult {
    // An open dialog or menu holds every key until it closes.
    if (state.end_turn_confirm.isOpen()) return confirmResult(state, state.end_turn_confirm.handleKey(key));
    if (state.weather.is_open) return weatherResult(state, state.weather.handleKey(key));
    const sideways = key.matchesAny(&.{ 'h', 'l', vaxis.Key.left, vaxis.Key.right }, .{});
    if (!sideways) return null;
    // Sideways keys open and close branches of the tree and move the
    // stance; letting them through would switch tabs instead.
    if (state.campaign_focus.campaign.is(.forces)) {
        _ = state.forces.handleKey(key, &forces_nodes);
        return .redraw;
    }
    if (state.order_control != .stance) return null;
    if (state.stance.handleKey(key)) announceStance(state);
    return .redraw;
}

fn updateCampaignTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (state.campaign_focus.campaign.is(.forces)) {
        return if (state.forces.handleKey(key, &forces_nodes)) .redraw else .idle;
    }
    if (orders_keys.match(key)) |action| switch (action) {
        .step => {
            const forward = key.matchesAny(&.{ 'j', vaxis.Key.down }, .{});
            const last: usize = @typeInfo(OrderControl).@"enum".fields.len - 1;
            const index: usize = @intFromEnum(state.order_control);
            state.order_control = @enumFromInt(if (forward) @min(index + 1, last) else index -| 1);
            return .redraw;
        },
        .end_turn => {
            state.end_turn_confirm.open();
            return .redraw;
        },
    };
    switch (state.order_control) {
        .stance => return .idle,
        .weather => return weatherResult(state, state.weather.handleKey(key)) orelse .idle,
        .end_turn => {
            if (!state.end_turn_button.handleKey(key)) return .idle;
            state.end_turn_confirm.open();
            return .redraw;
        },
    }
}

fn mouseCampaignTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    if (state.end_turn_confirm.isOpen()) return confirmResult(state, state.end_turn_confirm.handleMouse(mouse));
    if (state.weather.is_open) {
        // Pointer motion over the menu changes nothing on screen.
        if (mouse.type == .motion) return .idle;
        return weatherResult(state, state.weather.handleMouse(mouse)) orelse .idle;
    }
    const focused = focusClickedPane(campaign_layout, &state.campaign_focus, state.content_area, mouse);
    if (state.forces.handleMouse(mouse, &forces_nodes)) return .redraw;
    if (state.stance.handleMouse(mouse)) {
        announceStance(state);
        return selectOrder(state, .stance);
    }
    if (state.weather.handleMouse(mouse) != .ignored) return selectOrder(state, .weather);
    if (state.end_turn_button.handleMouse(mouse)) {
        state.end_turn_confirm.open();
        return selectOrder(state, .end_turn);
    }
    return if (focused) .redraw else .idle;
}

/// Makes the clicked control the active one, so keys that follow act
/// on what the user just touched.
fn selectOrder(state: *State, control: OrderControl) zest.UpdateResult {
    state.campaign_focus.campaign.set(.orders);
    state.order_control = control;
    return .redraw;
}

fn confirmResult(state: *State, outcome: zest.ConfirmOutcome(EndTurn)) zest.UpdateResult {
    switch (outcome) {
        .ignored => return .idle,
        .handled, .dismissed => return .redraw,
        .answered => |answer| switch (answer) {
            .end_turn => resolveTurn(state),
            .keep_planning => {},
        },
    }
    return .redraw;
}

fn weatherResult(state: *State, outcome: zest.SelectOutcome) ?zest.UpdateResult {
    switch (outcome) {
        .ignored => return null,
        .handled => return .redraw,
        .changed => {
            var buf: [40]u8 = undefined;
            const label = zest.Select(zest.Color, Weather).label(state.weather.value);
            toast(state, .info, std.fmt.bufPrint(&buf, "Weather: {s}", .{label}) catch label);
            return .redraw;
        },
    }
}

fn announceStance(state: *State) void {
    var buf: [40]u8 = undefined;
    const label = zest.RadioGroup(zest.Color, Stance).label(state.stance.value);
    toast(state, .info, std.fmt.bufPrint(&buf, "Stance: {s}", .{label}) catch label);
}

/// Moves each front's standing by the stance, damped by the weather,
/// with a per-front swing so the fronts do not move in lockstep.
fn resolveTurn(state: *State) void {
    const push: f32 = switch (state.stance.value) {
        .advance => 1.5,
        .hold => 0.5,
        .withdraw => -1.0,
    };
    const damping: f32 = switch (state.weather.value) {
        .clear => 1.0,
        .rain => 0.7,
        .fog => 0.5,
        .storm => 0.3,
    };
    const turn: f32 = @floatFromInt(state.turn);
    inline for (comptime std.enums.values(Front), 0..) |front, i| {
        const swing = @sin(turn * @as(f32, @floatFromInt(i + 2)));
        const next = state.standing.get(front) + push * damping + swing;
        state.standing.set(front, std.math.clamp(next, 0, standing_max));
    }
    var buf: [40]u8 = undefined;
    toast(state, .success, std.fmt.bufPrint(&buf, "Turn {d} ended", .{state.turn}) catch "Turn ended");
    state.turn +|= 1;
}

fn updateDashboardTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    switch (key.codepoint) {
        'j', 'k', vaxis.Key.down, vaxis.Key.up => {
            state.dashboard_table.handleKey(key, processes.len);
            return .redraw;
        },
        else => return .idle,
    }
}

/// Left presses focus the pane under the pointer. Shared by every
/// tab's mouse handler; returns whether focus moved so the caller
/// can fold it into its redraw decision.
fn focusClickedPane(
    comptime layout: type,
    focus: *zest.Layout.FocusStateType(layout),
    area: zest.HitArea,
    mouse: vaxis.Mouse,
) bool {
    if (mouse.button != .left or mouse.type != .press) return false;
    const pane = zest.Layout.paneAt(layout, area, mouse) orelse return false;
    return zest.Layout.focusStateFocusPane(layout, focus, pane);
}

fn mouseShowcaseTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    const focused = focusClickedPane(showcase_layout, &state.focus, state.content_area, mouse);
    const list_hit = state.files_list.handleMouse(mouse, files_items.len);
    const table_hit = state.showcase_table.handleMouse(mouse, showcase_table_rows.len);
    return if (focused or list_hit or table_hit) .redraw else .idle;
}

fn mouseDashboardTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    const focused = focusClickedPane(dashboard_layout, &state.dashboard_focus, state.content_area, mouse);
    const table_hit = state.dashboard_table.handleMouse(mouse, processes.len);
    return if (focused or table_hit) .redraw else .idle;
}

fn mouseLogTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    const focused = focusClickedPane(log_layout, &state.log_focus, state.content_area, mouse);
    const scrolled = state.log_view.handleMouse(mouse);
    return if (focused or scrolled) .redraw else .idle;
}

fn updateLogTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (key.matches('w', .{})) {
        state.log_view.wrap = !state.log_view.wrap;
        return .redraw;
    }
    // TextView ignores keys it doesn't know, so a redraw for an
    // unrecognised key is wasted but harmless.
    state.log_view.handleKey(key);
    return .redraw;
}

fn updateShowcaseTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (key.matches('w', .{ .ctrl = true })) {
        state.focus.active_domain = if (state.focus.active_domain == .sidebar) .main else .sidebar;
        return .redraw;
    }
    switch (key.codepoint) {
        'j', 'k', vaxis.Key.down, vaxis.Key.up => {
            if (state.focus.active_domain == .sidebar and state.focus.sidebar.is(.files)) {
                state.files_list.handleKey(key, files_items.len);
            } else if (state.focus.active_domain == .main) {
                state.showcase_table.handleKey(key, showcase_table_rows.len);
            }
            return .redraw;
        },
        '0' => {
            state.focus.active_domain = .main;
            state.focus.main.set(.showcase);
        },
        '1'...'4' => |ch| {
            state.focus.active_domain = .sidebar;
            state.focus.sidebar.set(switch (ch) {
                '1' => .files,
                '2' => .branches,
                '3' => .commits,
                '4' => .stash,
                else => unreachable,
            });
        },
        else => return .idle,
    }
    return .redraw;
}

pub fn main(init: std.process.Init) !void {
    var tty_buf: [4096]u8 = undefined;
    var app = try zest.App.init(init.io, init.gpa, init.environ_map, &tty_buf);
    defer app.deinit();

    // NO_COLOR convention (https://no-color.org): if the variable is
    // present and non-empty, the user has asked for colour output to
    // be suppressed. Read once at startup.
    const no_color = if (init.environ_map.get("NO_COLOR")) |v| v.len > 0 else false;

    var state: State = .{
        .focus             = zest.Layout.focusStateInit(showcase_layout),
        .color_scheme      = .dark,
        .files_list        = .{ .widget_theme = zest.mocha_widget },
        .progress_fraction = 0.0,
        .spinner           = .{ .style = .{ .fg = .color_4 } },
        .progress_history  = .{0.0} ** 80,
        .no_color          = no_color,
        .progress_text_buf = undefined,
        .gauge_text_buf    = undefined,
        .showcase_label_bufs = undefined,
        .showcase_table      = blk: {
            var t = mochaTableChrome(&showcase_table_columns);
            t.selected = 1;
            break :blk t;
        },
        .tick_counter      = 0,
        .tab               = .{
            .labels         = &tab_labels,
            .active_style   = .{ .fg = .color_4, .text = .{ .bold = true } },
            .inactive_style = .{ .fg = .color_8 },
        },
        .dashboard_focus   = zest.Layout.focusStateInit(dashboard_layout),
        .dashboard_table    = mochaTableChrome(&process_columns),
        .process_row_buf    = undefined,
        .process_row_slices = undefined,
        .process_rows       = undefined,
        .cpu_fraction      = 0.0,
        .ram_fraction      = 0.0,
        .net_history       = .{0.0} ** 80,
        .cpu_label_buf     = undefined,
        .ram_label_buf     = undefined,
        .net_label_buf     = undefined,
        .help_popup        = .{
            // 60% wide, so the active tab stays visible around the
            // edges. Tall enough for every help row plus the border,
            // title and a padding row above and below, so a new
            // binding grows the popup instead of falling off it.
            .width          = .{ .percent = 60 },
            .height         = .{ .fixed = global_keys.help.len + view_help.len + 5 },
            .title          = " Help ",
            .title_style    = .{ .fg = .background, .bg = .color_4, .text = .{ .bold = true } },
            .border_style   = .{ .fg = .color_4 },
            .body_style     = .{ .bg = .color_0 },
            // No backdrop — the title bar + coloured border + the
            // raised body bg are already enough to make the popup
            // pop without wiping the tab content underneath.
            .backdrop_style = null,
        },
        .search_popup      = .{
            // Compact — the popup holds one input row and a hint,
            // so a fixed 5-row / 50-col box reads cleanly without
            // guessing at percentage sizing. Magenta chrome so
            // it's visually distinct from the blue help popup.
            .width          = .{ .fixed = 50 },
            .height         = .{ .fixed = 5 },
            .title          = " Search ",
            .title_style    = .{ .fg = .background, .bg = .color_5, .text = .{ .bold = true } },
            .border_style   = .{ .fg = .color_5 },
            .body_style     = .{ .bg = .color_0 },
            .backdrop_style = null,
        },
        .search_input      = .{
            .placeholder       = "type to search files...",
            .placeholder_style = .{ .fg = .color_8, .bg = .color_0 },
            .style             = .{ .fg = .color_7, .bg = .color_0 },
        },
        .content_area      = .{},
        .log_focus         = zest.Layout.focusStateInit(log_layout),
        .log_buf           = undefined,
        .log_len           = 0,
        .log_view          = .{ .style = .{ .fg = .color_7 }, .follow = true },
        .log_status_buf    = undefined,
        .log_spans         = undefined,
        .io                = init.io,
        .forms_focus       = zest.Layout.focusStateInit(forms_layout),
        .form_control      = .sound,
        .sound             = form_checkbox_chrome,
        .fog               = form_checkbox_chrome,
        .difficulty        = blk: {
            var sl = form_slider_chrome;
            sl.min = 1;
            sl.max = 5;
            sl.value = 3;
            break :blk sl;
        },
        .turn_timer        = blk: {
            var sl = form_slider_chrome;
            sl.min = 0;
            sl.max = 120;
            sl.step = 15;
            sl.value = 45;
            break :blk sl;
        },
        .slider_value_bufs = undefined,
        .notes             = .{
            .placeholder       = "Battle notes. Esc leaves the editor, Ctrl-S saves.",
            .placeholder_style = .{ .fg = .color_8 },
            .style             = .{ .fg = .color_7 },
        },
        .modal_focus       = zest.FocusStack.init(zest.Focus.init(1)),
        .campaign_focus    = zest.Layout.focusStateInit(campaign_layout),
        .order_control     = .stance,
        .forces            = blk: {
            var tree: zest.Tree(zest.Color, forces_nodes.len) = .{
                .label_style  = .{ .fg = .color_7 },
                .marker_style = .{ .fg = .color_4 },
                .widget_theme = zest.mocha_widget,
            };
            tree.expandAll(&forces_nodes);
            break :blk tree;
        },
        .stance            = .{
            .orientation        = .horizontal,
            .spacing            = 2,
            .mark_style         = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_8 } },
            .label_style        = .{ .fg = .color_7 },
            .chosen_label_style = .{ .fg = .color_4, .text = .{ .bold = true } },
        },
        .weather           = .{
            .field_style     = .{ .focused = .{ .fg = .background, .bg = .color_4 }, .unfocused = .{ .fg = .color_7, .bg = .color_0 } },
            .menu_style      = .{ .fg = .color_7, .bg = .color_0 },
            .highlight_style = .{ .fg = .background, .bg = .color_4 },
            .border_style    = .{ .fg = .color_4 },
        },
        .end_turn_button   = .{
            .style = .{ .focused = .{ .fg = .background, .bg = .color_3, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_3 } },
        },
        .end_turn_confirm  = .{
            .popup = .{
                .title          = " End turn ",
                .title_style    = .{ .fg = .background, .bg = .color_3, .text = .{ .bold = true } },
                .border_style   = .{ .fg = .color_3 },
                .body_style     = .{ .bg = .color_0 },
            },
            .message_style = .{ .fg = .color_7, .bg = .color_0 },
            .button_style  = .{ .focused = .{ .fg = .background, .bg = .color_3 }, .unfocused = .{ .fg = .color_7, .bg = .color_0 } },
        },
        .turn              = 1,
        .standing          = .init(.{ .ford = 4, .hill_fort = 6.5, .supply_road = 3 }),
        .standing_bufs     = undefined,
        .fronts_title_buf  = undefined,
        .question_buf      = undefined,
        .palette           = .{
            .popup = .{
                .width          = .{ .fixed = 40 },
                .height         = .{ .fixed = 12 },
                .title          = " Commands ",
                .title_style    = .{ .fg = .background, .bg = .color_2, .text = .{ .bold = true } },
                .border_style   = .{ .fg = .color_2 },
                .body_style     = .{ .bg = .color_0 },
            },
            .input = .{
                .placeholder       = "type to filter...",
                .placeholder_style = .{ .fg = .color_8, .bg = .color_0 },
                .style             = .{ .fg = .color_7, .bg = .color_0 },
            },
            .list = .{ .widget_theme = zest.mocha_widget },
            .empty_style = .{ .fg = .color_8, .bg = .color_0 },
        },
        .toasts            = .{ .styles = .init(.{
            .info    = .{ .fg = .background, .bg = .color_4 },
            .success = .{ .fg = .background, .bg = .color_2 },
            .warning = .{ .fg = .background, .bg = .color_3 },
            .failure = .{ .fg = .background, .bg = .color_1 },
        }) },
    };
    appendLog(&state, "[00:00.0] zest       demo started; new events arrive every half second");

    try app.run(&state, activeFocus, update, draw, .{
        .tick_interval = .fromMilliseconds(100),
        .mouse         = true,
    });
}
