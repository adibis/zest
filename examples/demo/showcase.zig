//! The Showcase tab: a git-style sidebar of lists beside a gallery of
//! every visual widget zest ships, with a live strip along the bottom.
//!
//! The gallery draws several instances of each widget in different
//! styles, so it doubles as a visual reference for what the widgets
//! can look like. Most of it is static; the bottom strip moves with
//! the demo's tick and with the sidebar's selection.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const data = @import("data.zig");
const panes = @import("panes.zig");
const State = @import("state.zig").State;

const title_bar = zest.TitleBar(zest.Color){};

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

// Multiple ProgressBar / Gauge / Sparkline instances with distinct styles
// let the gallery demonstrate the visual variety the widgets cover —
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

// Showcase table — three columns demonstrating mixed Size variants and
// per-column alignment. Selection highlight uses the same widget theme
// the sidebar list consumes, so the focused row reads consistently.
const showcase_table_columns = [_]zest.TableColumn(zest.Color){
    .{ .header = "Widget",   .size = .{ .fraction = 2 } },
    .{ .header = "Frames",   .size = .{ .fixed = 8 }, .alignment = .right },
    .{ .header = "Notes",    .size = .{ .fraction = 3 } },
};

/// The tab's state at startup.
pub const initial_state: State.Showcase = .{
    .focus             = zest.Layout.focusStateInit(layout.showcase_layout),
    .files_list        = .{ .widget_theme = zest.mocha_widget },
    .progress_fraction = 0.0,
    .progress_history  = .{0.0} ** 80,
    .table             = blk: {
        var t = panes.mochaTableChrome(&showcase_table_columns);
        t.selected = 1;
        break :blk t;
    },
};

pub fn showcaseActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(layout.showcase_layout, &state.showcase.focus);
}

pub fn drawShowcaseTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(layout.showcase_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.showcase.focus);

    const files_inner = drawSidebarPane(p.files,    "1 files",    theme);
    _ = drawSidebarPane(p.branches, "2 branches", theme);
    _ = drawSidebarPane(p.commits,  "3 commits",  theme);
    _ = drawSidebarPane(p.stash,    "4 stash",    theme);

    const list_win = files_inner.child(.{ .y_off = 1, .height = files_inner.height -| 1 });
    state.showcase.files_list.draw(list_win, &data.files_items, p.files.focused, theme);

    drawShowcase(p.showcase.win, p.showcase.focused,
        data.files_items[state.showcase.files_list.selected], theme, state);

    // Progress bar with a centred percentage label.
    const pct_text = fmtPct(&state.showcase.progress_text_buf, state.showcase.progress_fraction);
    progress_bar.draw(p.progress.win, state.showcase.progress_fraction, theme, .{
        .text       = pct_text,
        .in_filled  = .{ .fg = .background, .bg = .color_2, .text = .{ .bold = true } },
        .in_partial = .{ .fg = .color_7,    .bg = .color_8, .text = .{ .bold = true } },
        .in_empty   = .{ .fg = .color_7,                    .text = .{ .bold = true } },
    });

    // Gauge fraction tracks the sidebar's selected file.
    const loading_fraction = if (data.files_items.len > 0)
        @as(f32, @floatFromInt(state.showcase.files_list.selected + 1)) /
        @as(f32, @floatFromInt(data.files_items.len))
    else
        0.0;
    const gauge_text = fmtPct(&state.showcase.gauge_text_buf, loading_fraction);
    loading_gauge.draw(p.loading.win, loading_fraction, theme, .{
        .text  = gauge_text,
        .style = .{ .fg = .foreground, .text = .{ .bold = true } },
    });

    progress_sparkline.draw(p.log.win, &state.showcase.progress_history, theme);
}

fn drawSidebarPane(panel: zest.Panel, label: []const u8, theme: zest.DefaultTheme) vaxis.Window {
    const inner = panel.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(panel.focused)) },
    });
    if (inner.height > 0) {
        zest.Text.draw(inner, label, panes.label_styles.pick(panel.focused), theme, .{});
    }
    return inner;
}

/// Widget gallery — each library widget rendered in several
/// configurations on the terminal's default background so the
/// colours of the widgets themselves carry the visual. Each section
/// stops when it runs out of rows, so a small terminal degrades
/// gracefully — top sections show, lower ones clip.
fn drawShowcase(
    win: vaxis.Window,
    focused: bool,
    selected_file: []const u8,
    theme: zest.DefaultTheme,
    state: *State,
) void {
    const inner = win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(focused)) },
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
        const label = fmtPct(state.showcase.label_bufs[b.label_buf_idx][0..], b.frac);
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
    // 2x4 grid of all eight built-in frame sets, all stepped from
    // the tick count at a quarter speed, so the short sets turn
    // slowly enough to follow.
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

    // A synthetic sine wave, then the live progress history.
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
        sl.draw(sl_win, &state.showcase.progress_history, theme);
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
        state.showcase.table.draw(tbl_win, &data.showcase_table_rows, focused, theme);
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

pub fn updateShowcaseTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (key.matches('w', .{ .ctrl = true })) {
        state.showcase.focus.active_domain = if (state.showcase.focus.active_domain == .sidebar) .main else .sidebar;
        return .redraw;
    }
    switch (key.codepoint) {
        'j', 'k', vaxis.Key.down, vaxis.Key.up => {
            if (state.showcase.focus.active_domain == .sidebar and state.showcase.focus.sidebar.is(.files)) {
                state.showcase.files_list.handleKey(key, data.files_items.len);
            } else if (state.showcase.focus.active_domain == .main) {
                state.showcase.table.handleKey(key, data.showcase_table_rows.len);
            }
            return .redraw;
        },
        '0' => {
            state.showcase.focus.active_domain = .main;
            state.showcase.focus.main.set(.showcase);
        },
        '1'...'4' => |ch| {
            state.showcase.focus.active_domain = .sidebar;
            state.showcase.focus.sidebar.set(switch (ch) {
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

pub fn mouseShowcaseTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    const focused = panes.focusClickedPane(layout.showcase_layout, &state.showcase.focus, state.content_area, mouse);
    const list_hit = state.showcase.files_list.handleMouse(mouse, data.files_items.len);
    const table_hit = state.showcase.table.handleMouse(mouse, data.showcase_table_rows.len);
    return if (focused or list_hit or table_hit) .redraw else .idle;
}

/// Moves the progress bar on and records it for the sparkline. At the
/// demo's 100 ms tick, a step of 0.005 fills the bar once every 20 s.
pub fn tickShowcaseTab(state: *State) void {
    state.showcase.progress_fraction = @mod(state.showcase.progress_fraction + 0.005, 1.0);
    // Shift the history left by one and append the latest sample on
    // the right. Demo simplification; see the field's doc.
    std.mem.copyForwards(
        f32,
        state.showcase.progress_history[0 .. state.showcase.progress_history.len - 1],
        state.showcase.progress_history[1..],
    );
    state.showcase.progress_history[state.showcase.progress_history.len - 1] = state.showcase.progress_fraction;
}

/// Formats a fraction in [0,1] as a whole percentage. The caller
/// passes a buffer on the state, because the screen reads the text
/// after this returns.
///
/// NaN reads as zero: clamping lets NaN through, and converting NaN
/// to an integer is illegal behaviour (undefined in release-fast
/// builds, a panic in safe ones). The widgets guard the same way.
fn fmtPct(buf: []u8, fraction: f32) []const u8 {
    const safe = if (std.math.isNan(fraction)) 0.0 else fraction;
    const pct: u32 = @intFromFloat(std.math.clamp(safe, 0.0, 1.0) * 100.0);
    return std.fmt.bufPrint(buf, "{d}%", .{pct}) catch "";
}
