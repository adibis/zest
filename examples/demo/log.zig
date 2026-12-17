//! The Log tab: a growing event log in a scrollable text view that
//! follows new lines until the user scrolls back.
//!
//! The log lives in a fixed buffer on the state and drops its oldest
//! lines when full, as a long-running app's log would. Timestamps and
//! sources are coloured by ranges rebuilt on every draw from the text
//! itself, so dropping lines never leaves stale colours behind.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const data = @import("data.zig");
const panes = @import("panes.zig");
const State = @import("state.zig").State;

/// The tab's state at startup.
pub const initial_state: State.Log = .{
    .focus = zest.Layout.focusStateInit(layout.log_layout),
    .len   = 0,
    .view  = .{ .style = .{ .fg = .color_7 }, .follow = true },
};

pub fn logActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(layout.log_layout, &state.log.focus);
}

pub fn drawLogTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(layout.log_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.log.focus);

    const inner = p.events.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(p.events.focused)) },
    });
    const log_text = state.log.buf[0..state.log.len];
    state.log.view.drawStyled(inner, log_text, logSpans(state, log_text), theme);

    const log = state.log.buf[0..state.log.len];
    const status = std.fmt.bufPrint(&state.log.status_buf, " {d} lines  ·  {s}  ·  wrap {s}", .{
        std.mem.count(u8, log, "\n"),
        if (state.log.view.follow) "following" else "paused (G to follow)",
        if (state.log.view.wrap) "on" else "off",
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
    while (start < text.len and n + 2 <= state.log.spans.len) {
        const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
        const line = text[start..end];
        // Lines not in the mock event format are left plain rather
        // than coloured on a guess.
        if (line.len > stamp_len + 1 + source_len and line[0] == '[') {
            const source = std.mem.trimEnd(u8, line[stamp_len + 1 ..][0..source_len], " ");
            var hash: usize = 0;
            for (source) |b| hash +%= b;
            state.log.spans[n] = .{ .start = start, .len = stamp_len, .style = .{ .fg = .color_8 } };
            state.log.spans[n + 1] = .{
                .start = start + stamp_len + 1,
                .len = source.len,
                .style = .{ .fg = source_colors[hash % source_colors.len], .text = .{ .bold = true } },
            };
            n += 2;
        }
        start = end + 1;
    }
    return state.log.spans[0..n];
}

pub fn updateLogTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (key.matches('w', .{})) {
        state.log.view.wrap = !state.log.view.wrap;
        return .redraw;
    }
    // TextView ignores keys it doesn't know, so a redraw for an
    // unrecognised key is wasted but harmless.
    state.log.view.handleKey(key);
    return .redraw;
}

pub fn mouseLogTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    const focused = panes.focusClickedPane(layout.log_layout, &state.log.focus, state.content_area, mouse);
    const scrolled = state.log.view.handleMouse(mouse);
    return if (focused or scrolled) .redraw else .idle;
}

/// Appends a line to the event log. When the buffer
/// is full, whole lines are dropped from the front until the new
/// line fits, so the log always starts on a line boundary.
///
/// Dropping lines shifts every remaining row up. With wrap off one
/// line is one row, so the view's scroll offset is pulled back by
/// the dropped count and a user reading history keeps their place;
/// with wrap on the row count per line is only known at draw time
/// and the view drifts by however many rows the dropped lines took.
pub fn appendLog(state: *State, line: []const u8) void {
    const needed = line.len + 1;
    if (needed > data.log_capacity) return;
    var dropped: usize = 0;
    while (state.log.len + needed > data.log_capacity) {
        // The buffer only ever holds newline-terminated lines, so a
        // full buffer always has a newline to cut at.
        const nl = std.mem.indexOfScalar(u8, state.log.buf[0..state.log.len], '\n').?;
        const cut = nl + 1;
        std.mem.copyForwards(u8, state.log.buf[0 .. state.log.len - cut], state.log.buf[cut..state.log.len]);
        state.log.len -= cut;
        dropped += 1;
    }
    if (!state.log.view.wrap) state.log.view.scroll -|= dropped;
    @memcpy(state.log.buf[state.log.len..][0..line.len], line);
    state.log.buf[state.log.len + line.len] = '\n';
    state.log.len += needed;
}

/// A new event every fifth tick, so one arrives each half second.
pub fn tickLogTab(state: *State) void {
    if (state.tick_counter % 5 == 0) appendMockLogLine(state);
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
        data.log_sources[n % data.log_sources.len],
        data.log_messages[n % data.log_messages.len],
    }) catch return;
    appendLog(state, line);
}
