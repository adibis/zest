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
//! the window are truncated at the right edge, or, with `wrap` set,
//! broken across as many rows as they need. Wrapping breaks between
//! graphemes, never inside one, and moves a wide character that would
//! straddle the right edge onto the next row whole.
//!
//! Unlike TextInput, TextView is UTF-8 aware: rendering goes through
//! vaxis's grapheme iterator and width tables, so CJK and emoji text
//! occupy their real column widths. Tabs and other control
//! characters are zero-width in vaxis and are not expanded; callers
//! that display tab-indented text expand tabs before passing it in.
//!
//! `scroll` counts rows, not lines: with `wrap` on, one long line
//! scrolls a row at a time like it does in a pager. `draw` clamps it
//! so the last row can never scroll above the bottom of the window —
//! callers may set it freely (including to `std.math.maxInt(usize)`
//! for "jump to end") and the next draw lands it on a valid value.
//! The clamp needs the total row count, so every draw walks the
//! whole text: cost scales with the text, not the window (see the
//! TextView scenarios in `bench/`). Apps showing very large texts
//! pass the window of lines worth showing rather than the whole
//! buffer.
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
//!
//! `follow` gives the `tail -f` behaviour a log pane wants: while it
//! is set, every draw pins the view to the last rows, so text the
//! app appends between frames scrolls into view on its own. Scrolling
//! up with any key releases it, so the user can read back through
//! history without being yanked to the bottom by the next append;
//! G / End re-engages it.
//!
//! `handleMouse` scrolls with the wheel, `wheel_rows` rows per tick,
//! and releases `follow` on wheel-up the same way the keys do.
//!
//! Parts of the text can be styled by passing ranges alongside it,
//! for a log that colours a player's name or a damage figure. The
//! ranges refer to byte positions in the text rather than being
//! interleaved with it, so the text itself stays plain: it can be
//! searched, copied and counted without stripping markup, and the
//! row and wrap rules above apply exactly as they do to unstyled
//! text. A range only changes what it sets; colours it leaves unset
//! come from the view's own style and decorations add to it, so a
//! range that only recolours a word keeps the view's bold. Ranges
//! must be sorted and must not overlap, and should start and end on
//! character boundaries; text outside every range is drawn in the
//! view's own style.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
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
        /// Break lines wider than the window onto following rows
        /// instead of truncating them.
        wrap: bool = false,
        /// Pin the view to the last rows on every draw. Cleared by
        /// any upward scroll key, set again by G / End.
        follow: bool = false,
        /// Rows scrolled per mouse-wheel tick. Three is the common
        /// terminal and editor default: fast enough to cover a long
        /// log, slow enough to keep the reader's place.
        wheel_rows: u16 = 3,
        /// Screen region of the last draw, for handleMouse. Written
        /// by `draw`; apps don't set it.
        area: HitArea = .{},
        /// Window height seen by the last draw. PageUp / PageDown
        /// scroll by this many rows; apps don't set it directly.
        /// Zero until the first draw, in which case paging moves
        /// one row.
        view_height: u16 = 0,

        const Self = @This();

        /// A styled byte range of the text being drawn.
        pub const Span = struct {
            start: usize,
            len: usize,
            style: Style(C),
        };

        /// Pager key routing; see the module comment for the keys.
        pub fn handleKey(self: *Self, key: vaxis.Key) void {
            const page: usize = @max(1, self.view_height);
            if (key.matches('j', .{}) or key.matches(vaxis.Key.down, .{})) {
                self.scroll +|= 1;
            } else if (key.matches('k', .{}) or key.matches(vaxis.Key.up, .{})) {
                self.scroll -|= 1;
                self.follow = false;
            } else if (key.matches(vaxis.Key.page_down, .{})) {
                self.scroll +|= page;
            } else if (key.matches(vaxis.Key.page_up, .{})) {
                self.scroll -|= page;
                self.follow = false;
            } else if (key.matches('g', .{}) or key.matches(vaxis.Key.home, .{})) {
                self.scroll = 0;
                self.follow = false;
            } else if (key.matches('G', .{}) or key.matches(vaxis.Key.end, .{})) {
                // draw clamps this down to the last full window.
                self.scroll = std.math.maxInt(usize);
                self.follow = true;
            }
        }

        /// Scroll on mouse-wheel ticks over the view. Returns true when
        /// the event was a wheel tick inside the view's area; clicks and
        /// motion are left to the caller (typically to focus the pane).
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            _ = self.area.hit(mouse) orelse return false;
            switch (mouse.button) {
                .wheel_down => self.scroll +|= self.wheel_rows,
                .wheel_up => {
                    self.scroll -|= self.wheel_rows;
                    self.follow = false;
                },
                else => return false,
            }
            return true;
        }

        /// Render the rows of `text` starting at `scroll` into `win`.
        /// Clamps `scroll` against the row count and window height
        /// before rendering, so an out-of-range value set by the
        /// caller (or by a key handler that ran without knowing the
        /// row count) is corrected here.
        pub fn draw(self: *Self, win: vaxis.Window, text: []const u8, theme: Theme(C)) void {
            self.drawStyled(win, text, &.{}, theme);
        }

        /// Draws like the plain form, with the given ranges of the
        /// text styled; see the module comment for how ranges combine
        /// with the view's own style.
        pub fn drawStyled(
            self: *Self,
            win: vaxis.Window,
            text: []const u8,
            spans: []const Span,
            theme: Theme(C),
        ) void {
            if (std.debug.runtime_safety) assertSpansOrdered(spans, text.len);
            self.area = HitArea.of(win);
            if (win.width == 0 or win.height == 0) return;
            self.view_height = win.height;
            const rows_init: RowIterator = .{
                .rest       = text,
                .wrap_width = if (self.wrap) win.width else 0,
                .method     = win.screen.width_method,
            };
            const total = rows_init.count();
            const max_scroll = total -| win.height;
            self.scroll = if (self.follow) max_scroll else @min(self.scroll, max_scroll);

            var rows = rows_init;
            var skipped: usize = 0;
            while (skipped < self.scroll) : (skipped += 1) _ = rows.next();

            // Rows come out in text order and ranges are sorted, so
            // the first range that can still matter only ever moves
            // forward; one pass over the ranges serves the whole draw.
            var first_span: usize = 0;
            var row: u16 = 0;
            while (row < win.height) : (row += 1) {
                const line = rows.next() orelse break;
                // Every row is a slice of the text, so its distance
                // from the start of the text is its byte position.
                const line_start = @intFromPtr(line.ptr) - @intFromPtr(text.ptr);
                const line_end = line_start + line.len;
                while (first_span < spans.len and
                    spans[first_span].start + spans[first_span].len <= line_start) first_span += 1;

                var pos = line_start;
                var col: u16 = 0;
                var i = first_span;
                while (pos < line_end) {
                    var piece_end = line_end;
                    var piece_style = self.style;
                    if (i < spans.len and spans[i].start <= pos) {
                        piece_end = @min(line_end, spans[i].start + spans[i].len);
                        piece_style = layer(self.style, spans[i].style);
                    } else if (i < spans.len) {
                        piece_end = @min(line_end, spans[i].start);
                    }
                    const printed = win.print(&.{.{
                        .text = text[pos..piece_end],
                        .style = theme.resolve(piece_style),
                    }}, .{ .wrap = .none, .row_offset = row, .col_offset = col });
                    col = printed.col;
                    pos = piece_end;
                    if (i < spans.len and pos >= spans[i].start + spans[i].len) i += 1;
                }
            }
        }

        fn layer(base: Style(C), over: Style(C)) Style(C) {
            const Bits = @typeInfo(theme_mod.TextStyle).@"struct".backing_integer.?;
            const a: Bits = @bitCast(base.text);
            const b: Bits = @bitCast(over.text);
            return .{
                .fg = over.fg orelse base.fg,
                .bg = over.bg orelse base.bg,
                .text = @bitCast(a | b),
            };
        }

        fn assertSpansOrdered(spans: []const Span, text_len: usize) void {
            var prev_end: usize = 0;
            for (spans) |span| {
                std.debug.assert(span.start >= prev_end);
                prev_end = span.start + span.len;
                std.debug.assert(prev_end <= text_len);
            }
        }
    };
}

/// Yields one slice per rendered row, applying the line-splitting
/// and wrapping rules described on the module comment.
const RowIterator = struct {
    /// Text after the line currently being wrapped; null once the
    /// last line has been taken.
    rest: ?[]const u8,
    /// Unemitted tail of a line that has already produced at least
    /// one wrapped row.
    pending: ?[]const u8 = null,
    /// Row width to wrap at; 0 disables wrapping.
    wrap_width: u16 = 0,
    /// Width table to measure graphemes with. Must match the
    /// screen's so wrapped rows fit exactly where vaxis prints them.
    method: vaxis.gwidth.Method = .unicode,

    /// Number of rows the remaining text renders as. Walks the
    /// whole text, so it costs O(len) — measuring every grapheme
    /// when wrapping.
    fn count(self: RowIterator) usize {
        var it = self;
        var n: usize = 0;
        while (it.next() != null) n += 1;
        return n;
    }

    fn next(self: *RowIterator) ?[]const u8 {
        const line = self.pending orelse (self.nextLine() orelse return null);
        if (self.wrap_width == 0) return line;
        const end = self.fitPrefix(line);
        self.pending = if (end < line.len) line[end..] else null;
        return line[0..end];
    }

    /// Byte length of the longest grapheme-aligned prefix of `line`
    /// that fits in `wrap_width` columns. Always takes at least one
    /// grapheme of a non-empty line, so a character wider than the
    /// row still makes progress (vaxis clips it at the edge).
    fn fitPrefix(self: RowIterator, line: []const u8) usize {
        // Fast path for the common log / source-text case. Printable
        // ASCII is one column per byte, and the boundary between two
        // printable ASCII bytes is always a grapheme break, so a cut
        // there needs no grapheme segmentation or width lookups. The
        // cut is only taken when the byte after it is also in the
        // run: a non-ASCII byte there could be a combining mark that
        // belongs to the grapheme before the cut.
        const run = printableAsciiRun(line);
        if (run == line.len) return @min(line.len, self.wrap_width);
        if (run > self.wrap_width) return self.wrap_width;

        var iter = vaxis.unicode.graphemeIterator(line);
        var col: usize = 0;
        var end: usize = 0;
        while (iter.next()) |g| {
            const w = vaxis.gwidth.gwidth(g.bytes(line), self.method);
            if (end > 0 and col + w > self.wrap_width) break;
            col += w;
            end = g.start + g.len;
        }
        return end;
    }

    /// Length of the leading run of printable ASCII (0x20..0x7e).
    fn printableAsciiRun(line: []const u8) usize {
        for (line, 0..) |b, i| {
            if (b < 0x20 or b > 0x7e) return i;
        }
        return line.len;
    }

    /// Next logical line: split on '\n', drop a trailing '\r', and
    /// treat a final '\n' as a terminator.
    fn nextLine(self: *RowIterator) ?[]const u8 {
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

fn expectWrapped(text: []const u8, width: u16, expected: []const []const u8) !void {
    var rows: RowIterator = .{ .rest = text, .wrap_width = width };
    for (expected) |want| {
        const got = rows.next() orelse return error.TooFewRows;
        try std.testing.expectEqualStrings(want, got);
    }
    try std.testing.expectEqual(@as(?[]const u8, null), rows.next());
}

test "RowIterator: wrap breaks long lines at the width" {
    try expectWrapped("abcdefg\nhi", 3, &.{ "abc", "def", "g", "hi" });
}

test "RowIterator: wrap leaves an exact-width line on one row" {
    try expectWrapped("abc\n", 3, &.{"abc"});
}

test "RowIterator: wrap keeps blank lines" {
    try expectWrapped("ab\n\ncd", 2, &.{ "ab", "", "cd" });
}

test "RowIterator: wrap moves a wide char that would straddle the edge" {
    // "a中" is 3 columns; at width 2 the 2-wide char cannot share row 0.
    try expectWrapped("a中b", 2, &.{ "a", "中", "b" });
}

test "RowIterator: wrap still progresses when one char is wider than the row" {
    try expectWrapped("中中", 1, &.{ "中", "中" });
}

test "RowIterator: wrap never splits a combining mark from its base" {
    // "abe\u{301}" — the accent combines with the 'e' that would
    // otherwise end row 0 exactly at width 3.
    try expectWrapped("abe\u{301}cd", 3, &.{ "abe\u{301}", "cd" });
    // Width 2: the cut falls between 'b' and 'e', both plain ASCII.
    try expectWrapped("abe\u{301}cd", 2, &.{ "ab", "e\u{301}c", "d" });
}

test "RowIterator: wrap of mixed ASCII and wide text past the first row" {
    // The ASCII run is longer than the row, so the first cut is taken
    // on the fast path; the rest goes through grapheme measurement.
    try expectWrapped("abcd中e", 3, &.{ "abc", "d中", "e" });
}

test "RowIterator: count matches the number of wrapped rows" {
    const rows: RowIterator = .{ .rest = "abcdef\ngh", .wrap_width = 4 };
    try std.testing.expectEqual(@as(usize, 3), rows.count());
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

test "TextView.draw: wrap continues a long line on the next row" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .wrap = true };
    v.draw(makeWin(&screen, 4, 3), "abcdef\nxy", catppuccin_mocha);
    try std.testing.expectEqualStrings("a", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("e", screen.readCell(0, 1).?.char.grapheme);
    try std.testing.expectEqualStrings("x", screen.readCell(0, 2).?.char.grapheme);
}

test "TextView.draw: wrap clamps scroll against wrapped rows, not lines" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 2, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    // One line, three rows at width 2: "ab" / "cd" / "e".
    var v: TextView(Color) = .{ .wrap = true, .scroll = std.math.maxInt(usize) };
    v.draw(makeWin(&screen, 2, 2), "abcde", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 1), v.scroll);
    try std.testing.expectEqualStrings("c", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("e", screen.readCell(0, 1).?.char.grapheme);
}

test "TextView.draw: follow pins the view to rows appended since the last draw" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .follow = true };
    v.draw(makeWin(&screen, 5, 2), "a\nb\nc", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 1), v.scroll);
    v.draw(makeWin(&screen, 5, 2), "a\nb\nc\nd\ne", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 3), v.scroll);
    try std.testing.expectEqualStrings("e", screen.readCell(0, 1).?.char.grapheme);
}

test "TextView.draw: without follow, appended rows leave the view in place" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .scroll = 1 };
    v.draw(makeWin(&screen, 5, 2), "a\nb\nc", catppuccin_mocha);
    v.draw(makeWin(&screen, 5, 2), "a\nb\nc\nd\ne", catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 1), v.scroll);
}

test "TextView.handleKey: upward keys release follow, G / End re-engage it" {
    const ups = [_]u21{ 'k', vaxis.Key.up, vaxis.Key.page_up, 'g', vaxis.Key.home };
    for (ups) |cp| {
        var v: TextView(Color) = .{ .follow = true, .scroll = 4 };
        v.handleKey(.{ .codepoint = cp });
        try std.testing.expect(!v.follow);
    }
    var v: TextView(Color) = .{};
    v.handleKey(.{ .codepoint = 'G' });
    try std.testing.expect(v.follow);
    v.follow = false;
    v.handleKey(.{ .codepoint = vaxis.Key.end });
    try std.testing.expect(v.follow);
}

test "TextView.handleKey: downward keys leave follow alone" {
    var v: TextView(Color) = .{ .follow = true };
    v.handleKey(.{ .codepoint = 'j' });
    v.handleKey(.{ .codepoint = vaxis.Key.page_down });
    try std.testing.expect(v.follow);
}

fn wheel(col: i16, row: i16, button: vaxis.Mouse.Button) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = button, .mods = .{}, .type = .press };
}

test "TextView.handleMouse: wheel scrolls by wheel_rows and wheel-up releases follow" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .follow = true };
    v.draw(makeWin(&screen, 5, 3), "", catppuccin_mocha);
    try std.testing.expect(v.handleMouse(wheel(1, 1, .wheel_down)));
    try std.testing.expectEqual(@as(usize, 3), v.scroll);
    try std.testing.expect(v.follow);
    try std.testing.expect(v.handleMouse(wheel(1, 1, .wheel_up)));
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
    try std.testing.expect(!v.follow);
}

test "TextView.handleMouse: ignores clicks and wheel ticks outside the view" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 4, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{};
    v.draw(makeWin(&screen, 5, 4).child(.{ .height = 2 }), "", catppuccin_mocha);
    try std.testing.expect(!v.handleMouse(wheel(0, 3, .wheel_down)));
    try std.testing.expect(!v.handleMouse(wheel(0, 0, .left)));
    try std.testing.expectEqual(@as(usize, 0), v.scroll);
}

test "TextView.drawStyled: ranges colour their bytes, the rest keeps the view's style" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .style = .{ .fg = .color_7 } };
    const spans = [_]TextView(Color).Span{
        .{ .start = 4, .len = 3, .style = .{ .fg = .color_1 } },
    };
    v.drawStyled(makeWin(&screen, 10, 1), "Ann hit 4", &spans, catppuccin_mocha);
    const plain = catppuccin_mocha.colors.get(.color_7);
    const red = catppuccin_mocha.colors.get(.color_1);
    try std.testing.expectEqualStrings("h", screen.readCell(4, 0).?.char.grapheme);
    try std.testing.expectEqual(plain, screen.readCell(3, 0).?.style.fg);
    try std.testing.expectEqual(red, screen.readCell(4, 0).?.style.fg);
    try std.testing.expectEqual(red, screen.readCell(6, 0).?.style.fg);
    try std.testing.expectEqual(plain, screen.readCell(7, 0).?.style.fg);
    try std.testing.expectEqualStrings("4", screen.readCell(8, 0).?.char.grapheme);
}

test "TextView.drawStyled: a range keeps the view's decorations and unset colours" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .style = .{ .bg = .color_0, .text = .{ .bold = true } } };
    const spans = [_]TextView(Color).Span{
        .{ .start = 0, .len = 2, .style = .{ .fg = .color_2, .text = .{ .italic = true } } },
    };
    v.drawStyled(makeWin(&screen, 4, 1), "abcd", &spans, catppuccin_mocha);
    const cell = screen.readCell(0, 0).?.style;
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_2), cell.fg);
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_0), cell.bg);
    try std.testing.expect(cell.bold);
    try std.testing.expect(cell.italic);
    try std.testing.expect(!screen.readCell(2, 0).?.style.italic);
}

test "TextView.drawStyled: a range carries across a line break and a wrap" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 3, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .wrap = true };
    // "ab" / "cdefg" wraps to rows "ab", "cde", "fg"; the range
    // covers "b", the newline, "cdef".
    const spans = [_]TextView(Color).Span{
        .{ .start = 1, .len = 6, .style = .{ .fg = .color_3 } },
    };
    v.drawStyled(makeWin(&screen, 3, 3), "ab\ncdefg", &spans, catppuccin_mocha);
    const yellow = catppuccin_mocha.colors.get(.color_3);
    try std.testing.expect(!std.meta.eql(yellow, screen.readCell(0, 0).?.style.fg));
    try std.testing.expectEqual(yellow, screen.readCell(1, 0).?.style.fg);
    try std.testing.expectEqual(yellow, screen.readCell(0, 1).?.style.fg);
    try std.testing.expectEqual(yellow, screen.readCell(2, 1).?.style.fg);
    try std.testing.expectEqualStrings("f", screen.readCell(0, 2).?.char.grapheme);
    try std.testing.expectEqual(yellow, screen.readCell(0, 2).?.style.fg);
    try std.testing.expect(!std.meta.eql(yellow, screen.readCell(1, 2).?.style.fg));
}

test "TextView.drawStyled: ranges above the scrolled view do not shift later ones" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{ .scroll = 2 };
    const spans = [_]TextView(Color).Span{
        .{ .start = 0, .len = 1, .style = .{ .fg = .color_1 } },
        .{ .start = 2, .len = 0, .style = .{ .fg = .color_1 } },
        .{ .start = 5, .len = 1, .style = .{ .fg = .color_4 } },
    };
    v.drawStyled(makeWin(&screen, 4, 1), "a\nb\ncd", &spans, catppuccin_mocha);
    try std.testing.expectEqualStrings("c", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_4), screen.readCell(1, 0).?.style.fg);
    try std.testing.expect(!std.meta.eql(catppuccin_mocha.colors.get(.color_4), screen.readCell(0, 0).?.style.fg));
}

test "TextView.drawStyled: wide characters advance the column across ranges" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 6, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var v: TextView(Color) = .{};
    const text = "日x";
    const spans = [_]TextView(Color).Span{
        .{ .start = 3, .len = 1, .style = .{ .fg = .color_5 } },
    };
    v.drawStyled(makeWin(&screen, 6, 1), text, &spans, catppuccin_mocha);
    try std.testing.expectEqualStrings("x", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_5), screen.readCell(2, 0).?.style.fg);
}
