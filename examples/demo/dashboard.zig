//! The Dashboard tab: a system-monitor view with CPU and RAM gauges,
//! a network sparkline and a process table.
//!
//! The figures are mock walks driven by the demo's tick. A real
//! monitor would replace the data file's process snapshot and the
//! tick's walks with reads from the system; the drawing here would
//! not change.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const data = @import("data.zig");
const panes = @import("panes.zig");
const State = @import("state.zig").State;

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

const process_columns = [_]zest.TableColumn(zest.Color){
    .{ .header = "  PID", .size = .{ .fixed = 7 },    .alignment = .right },
    .{ .header = "NAME",  .size = .{ .fraction = 1 } },
    .{ .header = "CPU",   .size = .{ .fixed = 8 },    .alignment = .right },
    .{ .header = "MEM",   .size = .{ .fixed = 8 },    .alignment = .right },
};

/// The tab's state at startup.
pub const initial_state: State.Dashboard = .{
    .focus        = zest.Layout.focusStateInit(layout.dashboard_layout),
    .table        = panes.mochaTableChrome(&process_columns),
    .cpu_fraction = 0.0,
    .ram_fraction = 0.0,
    .net_history  = .{0.0} ** 80,
};

pub fn dashboardActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(layout.dashboard_layout, &state.dashboard.focus);
}

pub fn drawDashboardTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(layout.dashboard_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.dashboard.focus);

    drawDashboardOverview(state, p.overview.win, theme);
    drawDashboardNetwork(state, p.network.win, theme);
    const rows = formatProcessRows(state);
    state.dashboard.table.draw(p.processes.win, rows, p.processes.focused, theme);
}

fn drawDashboardOverview(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (win.height == 0) return;
    const half_w: u16 = win.width / 2;
    if (half_w < 6) return;

    const cpu_label = fmtPctLabel(&state.dashboard.cpu_label_buf, "CPU", state.dashboard.cpu_fraction);
    const ram_label = fmtPctLabel(&state.dashboard.ram_label_buf, "RAM", state.dashboard.ram_fraction);
    const label_style = zest.DefaultStyle{ .fg = .color_7, .text = .{ .bold = true } };

    const cpu_win = win.child(.{ .width = half_w });
    cpu_gauge.draw(cpu_win, state.dashboard.cpu_fraction, theme, .{
        .text  = cpu_label,
        .style = label_style,
    });

    const ram_win = win.child(.{ .x_off = half_w, .width = win.width - half_w });
    ram_gauge.draw(ram_win, state.dashboard.ram_fraction, theme, .{
        .text  = ram_label,
        .style = label_style,
    });
}

fn drawDashboardNetwork(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (win.height == 0 or win.width == 0) return;
    const latest = std.math.clamp(
        state.dashboard.net_history[state.dashboard.net_history.len - 1],
        0.0,
        1.0,
    );
    const kbps: u32 = @intFromFloat(latest * data.net_peak_kbps);
    const label = std.fmt.bufPrint(
        &state.dashboard.net_label_buf,
        "Network  ·  {d} KB/s",
        .{kbps},
    ) catch "";
    zest.Text.draw(win, label,
        zest.DefaultStyle{ .fg = .color_7, .text = .{ .bold = true } }, theme, .{});
    if (win.height >= 3) {
        const sl_y: u16 = win.height - 1;
        const sl_win = win.child(.{ .y_off = sl_y, .height = 1 });
        net_sparkline.draw(sl_win, &state.dashboard.net_history, theme);
    }
}

/// Turns the typed process snapshot into rows of text cells for the
/// table. The numbers are formatted into buffers on the state, not
/// the stack, because the screen keeps pointing at the text until the
/// frame is rendered, after this returns.
///
/// Rewritten on every draw. That is safe because drawing happens on
/// the one thread, between events, so nothing else writes the
/// buffers while the screen reads them.
fn formatProcessRows(state: *State) []const []const []const u8 {
    for (data.processes, 0..) |proc, i| {
        const buf = &state.dashboard.process_row_buf[i];
        state.dashboard.process_row_slices[i] = .{
            std.fmt.bufPrint(&buf[0], "{d}",  .{proc.pid})     catch "",
            proc.name,
            std.fmt.bufPrint(&buf[1], "{d:.1}%", .{proc.cpu_pct}) catch "",
            std.fmt.bufPrint(&buf[2], "{d:.1}%", .{proc.mem_pct}) catch "",
        };
        state.dashboard.process_rows[i] = &state.dashboard.process_row_slices[i];
    }
    return state.dashboard.process_rows[0..data.processes.len];
}

pub fn updateDashboardTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    switch (key.codepoint) {
        'j', 'k', vaxis.Key.down, vaxis.Key.up => {
            state.dashboard.table.handleKey(key, data.processes.len);
            return .redraw;
        },
        else => return .idle,
    }
}

pub fn mouseDashboardTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    const focused = panes.focusClickedPane(layout.dashboard_layout, &state.dashboard.focus, state.content_area, mouse);
    const table_hit = state.dashboard.table.handleMouse(mouse, data.processes.len);
    return if (focused or table_hit) .redraw else .idle;
}

/// Sine walks rather than real system figures, so the gauges always
/// have something to show on any machine.
pub fn tickDashboardTab(state: *State) void {
    const t: f32 = @as(f32, @floatFromInt(state.tick_counter)) * 0.05;
    state.dashboard.cpu_fraction = 0.5 + 0.4 * @sin(t);
    state.dashboard.ram_fraction = 0.4 + 0.2 * @sin(t * 0.3);
    std.mem.copyForwards(
        f32,
        state.dashboard.net_history[0 .. state.dashboard.net_history.len - 1],
        state.dashboard.net_history[1..],
    );
    state.dashboard.net_history[state.dashboard.net_history.len - 1] = std.math.clamp(
        0.3 + 0.3 * @sin(t * 0.7) + 0.2 * @sin(t * 2.1),
        0.0,
        1.0,
    );
}

/// Format a "{prefix}  {N}%" label for the dashboard's gauge headings.
/// NaN reads as zero, because converting NaN to an integer is
/// illegal and a gauge fed a bad sample should not crash the demo.
fn fmtPctLabel(buf: []u8, prefix: []const u8, fraction: f32) []const u8 {
    const safe = if (std.math.isNan(fraction)) 0.0 else fraction;
    const pct: u32 = @intFromFloat(std.math.clamp(safe, 0.0, 1.0) * 100.0);
    return std.fmt.bufPrint(buf, "{s}  {d}%", .{ prefix, pct }) catch "";
}
