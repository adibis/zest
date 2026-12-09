//! Scrollable read-only multi-line text view.
//!
//! TextView(C) renders a caller-owned `[]const u8` as rows of text
//! and keeps a vertical scroll offset on the widget. The text is
//! passed at draw time and never stored or copied — the same
//! data-at-draw-time contract List and Table follow — so a log
//! buffer, a file's contents, or a help page can be shown without
//! the widget owning any memory.
//!
//! Lines are split on '\n'. A trailing '\r' on a line is dropped so
//! CRLF text renders cleanly, and a final '\n' terminates the last
//! line rather than starting an empty one (`"a\nb\n"` is two rows,
//! the convention `wc -l` and every editor share). Lines wider than
//! the window are truncated at the right edge.
//!
//! Unlike TextInput, TextView is UTF-8 aware: rendering goes through
//! vaxis's grapheme iterator and width tables, so CJK and emoji text
//! occupy their real column widths. Tabs and other control
//! characters are zero-width in vaxis and are not expanded; callers
//! that display tab-indented text expand tabs before passing it in.
//!
//! `scroll` is the index of the first visible row. `draw` clamps it
//! so the last row can never scroll above the bottom of the window —
//! callers may set it freely (including to `std.math.maxInt(usize)`
//! for "jump to end") and the next draw lands it on a valid value.
//!
//! `handleKey` covers the pager vocabulary:
//!
//!   * j / Down, k / Up — one row.
//!   * PageDown / PageUp — one window height, as measured by the
//!     last draw.
//!   * g / Home, G / End — first / last row.
//!
//! Because the text only arrives at draw time, handleKey moves
//! `scroll` without knowing the row count and relies on the next
//! draw's clamp; every other key is ignored so the caller can route
//! it elsewhere.

const std = @import("std");
const vaxis = @import("vaxis");
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;

pub fn TextView(comptime C: type) type {
    return struct {
        /// Index of the first visible row. Clamped by `draw` to
        /// `[0, rows - height]` so the view never shows empty space
        /// below the last row while there is content above it.
        scroll: usize = 0,
        /// Style applied to every rendered text cell.
        style: Style(C) = .{},
        /// Window height seen by the last draw. PageUp / PageDown
        /// scroll by this many rows; apps don't set it directly.
        /// Zero until the first draw, in which case paging moves
        /// one row.
        view_height: u16 = 0,

        const Self = @This();

        /// Pager key routing; see the module comment for the keys.
        pub fn handleKey(self: *Self, key: vaxis.Key) void {
            const page: usize = @max(1, self.view_height);
            if (key.matches('j', .{}) or key.matches(vaxis.Key.down, .{})) {
                self.scroll +|= 1;
            } else if (key.matches('k', .{}) or key.matches(vaxis.Key.up, .{})) {
                self.scroll -|= 1;
            } else if (key.matches(vaxis.Key.page_down, .{})) {
                self.scroll +|= page;
            } else if (key.matches(vaxis.Key.page_up, .{})) {
                self.scroll -|= page;
            } else if (key.matches('g', .{}) or key.matches(vaxis.Key.home, .{})) {
                self.scroll = 0;
            } else if (key.matches('G', .{}) or key.matches(vaxis.Key.end, .{})) {
                // draw clamps this down to the last full window.
                self.scroll = std.math.maxInt(usize);
            }
        }

        /// Render the rows of `text` starting at `scroll` into `win`.
        /// Clamps `scroll` against the row count and window height
        /// before rendering, so an out-of-range value set by the
        /// caller (or by a key handler that ran without knowing the
        /// row count) is corrected here.
        pub fn draw(self: *Self, win: vaxis.Window, text: []const u8, theme: Theme(C)) void {
            if (win.width == 0 or win.height == 0) return;
            self.view_height = win.height;
            const total = rowCount(text);
            self.scroll = @min(self.scroll, total -| win.height);

            const cell_style = theme.resolve(self.style);
            var rows: RowIterator = .{ .rest = text };
            var skipped: usize = 0;
            while (skipped < self.scroll) : (skipped += 1) _ = rows.next();

            var row: u16 = 0;
            while (row < win.height) : (row += 1) {
                const line = rows.next() orelse break;
                _ = win.print(&.{.{ .text = line, .style = cell_style }}, .{
                    .wrap = .none, .row_offset = row,
                });
            }
        }
    };
}

/// Number of rows `text` renders as. Walks the whole text; O(len).
fn rowCount(text: []const u8) usize {
    var rows: RowIterator = .{ .rest = text };
    var n: usize = 0;
    while (rows.next() != null) n += 1;
    return n;
}

/// Yields one slice per rendered row, applying the line-splitting
/// rules described on the module comment: split on '\n', drop a
/// trailing '\r', and treat a final '\n' as a terminator.
const RowIterator = struct {
    rest: ?[]const u8,

    fn next(self: *RowIterator) ?[]const u8 {
        const rest = self.rest orelse return null;
        if (rest.len == 0) {
            self.rest = null;
            return null;
        }
        var line: []const u8 = rest;
        if (std.mem.indexOfScalar(u8, rest, '\n')) |nl| {
            line = rest[0..nl];
            // An empty remainder after the newline means the text
            // ended with '\n' — the terminator, not a new line.
            self.rest = rest[nl + 1 ..];
        } else {
            self.rest = null;
        }
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        return line;
    }
};

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn expectRows(text: []const u8, expected: []const []const u8) !void {
    var rows: RowIterator = .{ .rest = text };
    for (expected) |want| {
        const got = rows.next() orelse return error.TooFewRows;
        try std.testing.expectEqualStrings(want, got);
    }
    try std.testing.expectEqual(@as(?[]const u8, null), rows.next());
}

test "RowIterator: splits on newline" {
    try expectRows("a\nbb\nccc", &.{ "a", "bb", "ccc" });
}

test "RowIterator: trailing newline terminates, does not add a row" {
    try expectRows("a\nb\n", &.{ "a", "b" });
}

test "RowIterator: blank lines are kept as empty rows" {
    try expectRows("a\n\nb", &.{ "a", "", "b" });
    try expectRows("\n", &.{""});
}

test "RowIterator: empty text yields no rows" {
    try expectRows("", &.{});
}

test "RowIterator: CRLF line endings drop the carriage return" {
    try expectRows("a\r\nb\r\n", &.{ "a", "b" });
}

test "TextView.draw: renders lines top-down from row 0" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{};
    v.draw(makeWin(&screen, 10, 3), "one\ntwo", catppuccin_mocha);
    try std.testing.expectEqualStrings("o", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("t", screen.readCell(0, 1).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 2).?.char.grapheme);
}

test "TextView.draw: scroll offset hides leading rows" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .scroll = 1 };
    v.draw(makeWin(&screen, 10, 2), "a\nb\nc", catppuccin_mocha);
    try std.testing.expectEqualStrings("b", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("c", screen.readCell(0, 1).?.char.grapheme);
}

test "TextView.draw: clamps scroll so the last row sits on the bottom row" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .scroll = std.math.maxInt(usize) };
    v.draw(makeWin(&screen, 10, 2), "a\nb\nc\nd", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 2), v.scroll);
    try std.testing.expectEqualStrings("c", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("d", screen.readCell(0, 1).?.char.grapheme);
}

test "TextView.draw: text shorter than the window clamps scroll to zero" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 5, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .scroll = 3 };
    v.draw(makeWin(&screen, 10, 5), "a\nb", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
    try std.testing.expectEqualStrings("a", screen.readCell(0, 0).?.char.grapheme);
}

test "TextView.draw: long lines truncate at the right edge" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{};
    v.draw(makeWin(&screen, 3, 1), "abcdef", catppuccin_mocha);
    try std.testing.expectEqualStrings("c", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(3, 0).?.char.grapheme);
}

test "TextView.draw: applies the resolved style to text cells" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .style = .{ .fg = .color_2 } };
    v.draw(makeWin(&screen, 5, 1), "hi", catppuccin_mocha);
    const green = catppuccin_mocha.colors.get(.color_2);
    try std.testing.expectEqual(green, screen.readCell(0, 0).?.style.fg);
}

test "TextView.draw: zero-size window is a safe no-op" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .scroll = 7 };
    v.draw(makeWin(&screen, 0, 2), "a\nb", catppuccin_mocha);
    v.draw(makeWin(&screen, 5, 0), "a\nb", catppuccin_mocha);
    // scroll is left as-is: with no window there is no height to clamp against.
    try std.testing.expectEqual(@as(usize, 7), v.scroll);
}

test "TextView.handleKey: j / k and arrows scroll one row" {
    var v: TextView(Color) = .{ .scroll = 5 };
    v.handleKey(.{ .codepoint = 'j' });
    try std.testing.expectEqual(@as(usize, 6), v.scroll);
    v.handleKey(.{ .codepoint = vaxis.Key.down });
    try std.testing.expectEqual(@as(usize, 7), v.scroll);
    v.handleKey(.{ .codepoint = 'k' });
    v.handleKey(.{ .codepoint = vaxis.Key.up });
    try std.testing.expectEqual(@as(usize, 5), v.scroll);
}

test "TextView.handleKey: up at the top saturates at zero" {
    var v: TextView(Color) = .{};
    v.handleKey(.{ .codepoint = 'k' });
    v.handleKey(.{ .codepoint = vaxis.Key.page_up });
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
}

test "TextView.handleKey: page keys move by the last drawn height" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 4, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{};
    v.draw(makeWin(&screen, 5, 4), "", catppuccin_mocha);
    v.handleKey(.{ .codepoint = vaxis.Key.page_down });
    try std.testing.expectEqual(@as(usize, 4), v.scroll);
    v.handleKey(.{ .codepoint = vaxis.Key.page_up });
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
}

test "TextView.handleKey: page keys before any draw move one row" {
    var v: TextView(Color) = .{};
    v.handleKey(.{ .codepoint = vaxis.Key.page_down });
    try std.testing.expectEqual(@as(usize, 1), v.scroll);
}

test "TextView.handleKey: G jumps to the end and draw lands it on the last page" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{};
    v.handleKey(.{ .codepoint = 'G' });
    v.draw(makeWin(&screen, 5, 2), "a\nb\nc\nd\ne", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 3), v.scroll);
    v.handleKey(.{ .codepoint = 'g' });
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
}

test "TextView.handleKey: Home / End mirror g / G" {
    var v: TextView(Color) = .{ .scroll = 3 };
    v.handleKey(.{ .codepoint = vaxis.Key.end });
    try std.testing.expectEqual(std.math.maxInt(usize), v.scroll);
    v.handleKey(.{ .codepoint = vaxis.Key.home });
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
}

test "TextView.handleKey: modified keys are ignored" {
    var v: TextView(Color) = .{ .scroll = 2 };
    v.handleKey(.{ .codepoint = 'j', .mods = .{ .ctrl = true } });
    v.handleKey(.{ .codepoint = 'x' });
    try std.testing.expectEqual(@as(usize, 2), v.scroll);
}
