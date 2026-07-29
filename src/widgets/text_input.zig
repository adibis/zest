//! Single-line text input.
//!
//! TextInput(comptime C, comptime max_len) renders a single row
//! of editable text with a visible cursor block. The buffer is a
//! comptime-sized `[max_len]u8` on the widget itself — no
//! allocator involvement, and apps that want unbounded input back
//! the widget with an ArrayList and copy in.
//!
//! Rendering conventions: visible slice of the buffer left-aligned
//! on row 0 of the caller's window, cursor block on the current
//! insert position, empty cells beyond the buffer stay at the
//! widget's `style`. When the buffer is empty and `placeholder`
//! is non-empty, the placeholder text is shown in
//! `placeholder_style` — the ghost-text convention every terminal
//! input widget carries so the user knows what's expected. The
//! cursor cell is drawn in reverse-video on top of `style` (not
//! `placeholder_style`) so the cursor stays visually distinct from
//! the ghost text.
//!
//! For that distinction to actually read on every theme, set an
//! explicit `style.bg` — reverse video swaps fg/bg, so when
//! `style.bg` is unset the cursor cell's bg resolves to the
//! terminal default. If the surrounding surface is also terminal
//! default (e.g. the widget sits directly on the terminal
//! background, not on a lifted popup surface), the cursor loses
//! contrast. The demo's search popup sets both `style.bg` and
//! `placeholder_style.bg` to `.color_0` to keep the cursor
//! readable on the popup's raised surface.
//!
//! `handleKey` accepts the small keyboard vocabulary a single-line
//! editor needs:
//!
//!   * printable ASCII (' '..'~') — insert at cursor, cursor
//!     advances by 1. No-op when the buffer is full.
//!   * Backspace — delete the character before the cursor. No-op
//!     when the cursor is at 0.
//!   * Left / Right arrow — move cursor by one. Left stops at 0;
//!     Right stops at `len` (append position).
//!   * Home / End — jump to 0 / `len`.
//!
//! Every other key is ignored so the caller routes it elsewhere
//! (Enter for submit, Esc for dismiss, Tab for focus, etc. — all
//! app-level concerns).
//!
//! When the buffer or cursor exceeds the visible width, `draw`
//! offsets the visible slice horizontally so the cursor stays in
//! view. The offset lives on the widget as `scroll_offset` and is
//! rebased at draw time based on `cursor` and `win.width` — apps
//! never touch it directly, same as Table's `scroll_offset`.
//!
//! ASCII-only. Debug builds assert every buffer byte is < 0x80.
//! Multibyte UTF-8 is explicitly out of scope for v1 — same policy
//! Table, Popup, and TitleBar carry. A future release will grow a
//! `TextInputUnicode(C)` widget when grapheme cursors, IME, and
//! composed characters are worth the design cost.

const std = @import("std");
const vaxis = @import("vaxis");
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;

pub fn TextInput(comptime C: type, comptime max_len: usize) type {
    return struct {
        /// Backing storage. `len` marks the used prefix; bytes past
        /// `len` are unspecified.
        buffer: [max_len]u8 = [_]u8{0} ** max_len,
        /// Number of used bytes in `buffer`.
        len:    usize = 0,
        /// Insert position — where the next character lands.
        /// Always in `[0, len]`. When equal to `len`, the cursor
        /// sits one past the last character (append mode).
        cursor: usize = 0,
        /// Number of leading bytes hidden by horizontal scroll.
        /// Adjusted by `draw` (which knows the window width) to
        /// keep the cursor in view; apps don't set it directly.
        scroll_offset: usize = 0,

        /// Style for the visible text cells (fg + optional bg).
        style: Style(C) = .{},
        /// Optional ghost text shown when `len == 0`. Empty by
        /// default (no placeholder). One column per byte (ASCII).
        placeholder: []const u8 = "",
        /// Style for placeholder ghost cells. Typical recipe is a
        /// dim fg so the placeholder reads as "not real text yet"
        /// against the widget's own `style`.
        placeholder_style: Style(C) = .{},

        const Self = @This();

        /// Return the currently-entered text.
        pub fn value(self: *const Self) []const u8 {
            return self.buffer[0..self.len];
        }

        /// Reset the widget to empty. Cursor + scroll return to 0.
        pub fn clear(self: *Self) void {
            self.len = 0;
            self.cursor = 0;
            self.scroll_offset = 0;
        }

        /// Editing key routing for a single-line input. Recognised
        /// keys are described on the module comment; every other
        /// key is a no-op so the caller routes it elsewhere (Enter
        /// for submit, Esc for dismiss, Tab for focus).
        pub fn handleKey(self: *Self, key: vaxis.Key) void {
            // The cursor-in-range invariant is documented on the
            // `cursor` field; trap misuse at entry rather than
            // silently accepting an inconsistent state that would
            // insert past `len` and leave gap bytes uninitialised.
            std.debug.assert(self.cursor <= self.len);
            if (key.matches(vaxis.Key.backspace, .{})) {
                if (self.cursor == 0) return;
                // Shift bytes at [cursor .. len] down by one to fill
                // the gap left by the deleted char.
                std.mem.copyForwards(
                    u8,
                    self.buffer[self.cursor - 1 .. self.len - 1],
                    self.buffer[self.cursor .. self.len],
                );
                self.cursor -= 1;
                self.len -= 1;
                return;
            }
            if (key.matches(vaxis.Key.left, .{})) {
                if (self.cursor > 0) self.cursor -= 1;
                return;
            }
            if (key.matches(vaxis.Key.right, .{})) {
                if (self.cursor < self.len) self.cursor += 1;
                return;
            }
            if (key.matches(vaxis.Key.home, .{})) {
                self.cursor = 0;
                return;
            }
            if (key.matches(vaxis.Key.end, .{})) {
                self.cursor = self.len;
                return;
            }

            // Printable ASCII insertion. The `key.matches(cp, .{})`
            // form checks modifiers so Ctrl-A / Alt-A don't get
            // inserted as literals.
            const cp = key.codepoint;
            if (cp >= ' ' and cp <= '~' and key.matches(cp, .{})) {
                if (self.len >= max_len) return;
                // Shift bytes at [cursor .. len] up by one to make
                // room for the inserted char at `cursor`.
                if (self.cursor < self.len) {
                    std.mem.copyBackwards(
                        u8,
                        self.buffer[self.cursor + 1 .. self.len + 1],
                        self.buffer[self.cursor .. self.len],
                    );
                }
                self.buffer[self.cursor] = @intCast(cp);
                self.cursor += 1;
                self.len += 1;
                return;
            }
        }

        /// Render the input on row 0 of `win`. Text extends
        /// left-aligned from `scroll_offset`; the cursor sits on
        /// its column in reverse-video so it reads on any terminal
        /// regardless of cursor-visibility settings. `draw` rebases
        /// `scroll_offset` if the cursor has moved out of view, so
        /// long text scrolls horizontally to keep the cursor
        /// on-screen.
        pub fn draw(self: *Self, win: vaxis.Window, theme: Theme(C)) void {
            if (win.width == 0 or win.height == 0) return;
            // Same cursor-in-range invariant handleKey traps. If
            // the caller wrote a cursor past `len`, the scroll
            // rebase below would silently paint garbage from
            // uninitialised buffer cells.
            std.debug.assert(self.cursor <= self.len);
            if (std.debug.runtime_safety) {
                for (self.buffer[0..self.len]) |b| std.debug.assert(b < 0x80);
                for (self.placeholder) |b| std.debug.assert(b < 0x80);
            }

            // Rebase scroll_offset so the cursor stays visible.
            // Left edge case: cursor moved above the offset.
            // Right edge case: cursor moved past offset + width - 1
            // (the -1 keeps the cursor cell itself in view rather
            // than one column past the visible strip).
            const w: usize = win.width;
            if (self.cursor < self.scroll_offset) {
                self.scroll_offset = self.cursor;
            } else if (self.cursor >= self.scroll_offset + w) {
                self.scroll_offset = self.cursor + 1 - w;
            }

            const resolved         = theme.resolve(self.style);
            const placeholder_res  = theme.resolve(self.placeholder_style);
            // Cursor cell uses reverse-video composed on top of the
            // widget's own style. Works on every terminal — no
            // cursor-visibility toggling needed, and the reverse
            // attribute swaps fg/bg using the terminal's own
            // colours so any theme's contrast is preserved.
            var cursor_style = self.style;
            cursor_style.text.reverse = true;
            const cursor_resolved = theme.resolve(cursor_style);

            const show_placeholder = self.len == 0 and self.placeholder.len > 0;
            const offset = self.scroll_offset;

            var col: u16 = 0;
            while (col < win.width) : (col += 1) {
                const i: usize = offset + col;
                const is_cursor = i == self.cursor;

                var glyph: []const u8 = " ";
                var cell_style = resolved;
                if (i < self.len) {
                    glyph = self.buffer[i .. i + 1];
                } else if (show_placeholder and i < self.placeholder.len) {
                    glyph = self.placeholder[i .. i + 1];
                    cell_style = placeholder_res;
                }
                if (is_cursor) cell_style = cursor_resolved;

                win.writeCell(col, 0, .{
                    .char  = .{ .grapheme = glyph, .width = 1 },
                    .style = cell_style,
                });
            }
        }
    };
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

test "TextInput: default state is empty with cursor at 0" {
    var t: TextInput(Color, 32) = .{};
    try std.testing.expectEqual(@as(usize, 0), t.len);
    try std.testing.expectEqual(@as(usize, 0), t.cursor);
    try std.testing.expectEqualStrings("", t.value());
}

test "TextInput.value: returns the used prefix of the buffer" {
    var t: TextInput(Color, 16) = .{};
    @memcpy(t.buffer[0..4], "test");
    t.len = 4;
    try std.testing.expectEqualStrings("test", t.value());
}

test "TextInput.clear: resets length and cursor" {
    var t: TextInput(Color, 16) = .{};
    @memcpy(t.buffer[0..3], "abc");
    t.len = 3;
    t.cursor = 3;
    t.clear();
    try std.testing.expectEqual(@as(usize, 0), t.len);
    try std.testing.expectEqual(@as(usize, 0), t.cursor);
}

test "TextInput.draw: empty input renders blank cells with cursor at 0" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 5, 1);
    var t: TextInput(Color, 16) = .{};
    t.draw(win, catppuccin_mocha);
    var col: u16 = 0;
    while (col < 5) : (col += 1) {
        try std.testing.expectEqualStrings(" ", screen.readCell(col, 0).?.char.grapheme);
    }
}

test "TextInput.draw: buffer text renders one column per byte" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 8, 1);
    var t: TextInput(Color, 16) = .{};
    @memcpy(t.buffer[0..5], "hello");
    t.len = 5;
    t.cursor = 5;
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqualStrings("h", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("e", screen.readCell(1, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("l", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("l", screen.readCell(3, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("o", screen.readCell(4, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(5, 0).?.char.grapheme);
}

test "TextInput.draw: cursor cell is reverse-video" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 8, 1);
    var t: TextInput(Color, 16) = .{};
    @memcpy(t.buffer[0..3], "abc");
    t.len = 3;
    t.cursor = 1;
    t.draw(win, catppuccin_mocha);
    // Cursor sits on 'b' at col 1 — that cell carries reverse.
    try std.testing.expect(screen.readCell(1, 0).?.style.reverse);
    // Cells before and after are not reversed.
    try std.testing.expect(!screen.readCell(0, 0).?.style.reverse);
    try std.testing.expect(!screen.readCell(2, 0).?.style.reverse);
}

test "TextInput.draw: cursor past text (append position) still renders" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 8, 1);
    var t: TextInput(Color, 16) = .{};
    @memcpy(t.buffer[0..2], "hi");
    t.len = 2;
    t.cursor = 2;
    t.draw(win, catppuccin_mocha);
    // Cursor cell (col 2) is a space in reverse.
    try std.testing.expectEqualStrings(" ", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expect(screen.readCell(2, 0).?.style.reverse);
}

test "TextInput.draw: style fg applies to non-cursor cells" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 4, 1);
    var t: TextInput(Color, 16) = .{
        .style = .{ .fg = .color_4 },
    };
    @memcpy(t.buffer[0..2], "ok");
    t.len = 2;
    t.cursor = 2;
    t.draw(win, catppuccin_mocha);
    const want_fg = catppuccin_mocha.colors.get(.color_4);
    try std.testing.expectEqual(want_fg, screen.readCell(0, 0).?.style.fg);
    try std.testing.expectEqual(want_fg, screen.readCell(1, 0).?.style.fg);
}

test "TextInput.draw: zero-width window does not panic" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 0, 1);
    var t: TextInput(Color, 16) = .{};
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 0).?.char.grapheme);
}

test "TextInput.handleKey: printable char inserts at cursor and advances" {
    var t: TextInput(Color, 16) = .{};
    t.handleKey(.{ .codepoint = 'a' });
    t.handleKey(.{ .codepoint = 'b' });
    t.handleKey(.{ .codepoint = 'c' });
    try std.testing.expectEqualStrings("abc", t.value());
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
}

test "TextInput.handleKey: insertion in the middle shifts trailing bytes" {
    var t: TextInput(Color, 16) = .{};
    for ("abcd") |c| t.handleKey(.{ .codepoint = c });
    t.cursor = 2; // between 'b' and 'c'
    t.handleKey(.{ .codepoint = 'X' });
    try std.testing.expectEqualStrings("abXcd", t.value());
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
}

test "TextInput.handleKey: printable ignored when buffer full" {
    var t: TextInput(Color, 3) = .{};
    for ("abc") |c| t.handleKey(.{ .codepoint = c });
    try std.testing.expectEqual(@as(usize, 3), t.len);
    t.handleKey(.{ .codepoint = 'd' });
    try std.testing.expectEqualStrings("abc", t.value());
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
}

test "TextInput.handleKey: printable char with modifier is ignored" {
    var t: TextInput(Color, 16) = .{};
    t.handleKey(.{ .codepoint = 'a', .mods = .{ .ctrl = true } });
    try std.testing.expectEqualStrings("", t.value());
}

test "TextInput.handleKey: backspace deletes before cursor and moves cursor left" {
    var t: TextInput(Color, 16) = .{};
    for ("abcd") |c| t.handleKey(.{ .codepoint = c });
    t.handleKey(.{ .codepoint = vaxis.Key.backspace });
    try std.testing.expectEqualStrings("abc", t.value());
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
}

test "TextInput.handleKey: backspace in the middle shifts trailing bytes" {
    var t: TextInput(Color, 16) = .{};
    for ("abcd") |c| t.handleKey(.{ .codepoint = c });
    t.cursor = 2;
    t.handleKey(.{ .codepoint = vaxis.Key.backspace });
    // Deletes 'b'.
    try std.testing.expectEqualStrings("acd", t.value());
    try std.testing.expectEqual(@as(usize, 1), t.cursor);
}

test "TextInput.handleKey: backspace at cursor 0 is a safe no-op" {
    var t: TextInput(Color, 16) = .{};
    for ("abc") |c| t.handleKey(.{ .codepoint = c });
    t.cursor = 0;
    t.handleKey(.{ .codepoint = vaxis.Key.backspace });
    try std.testing.expectEqualStrings("abc", t.value());
    try std.testing.expectEqual(@as(usize, 0), t.cursor);
}

test "TextInput.handleKey: arrow left and right move cursor within bounds" {
    var t: TextInput(Color, 16) = .{};
    for ("abc") |c| t.handleKey(.{ .codepoint = c });
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
    t.handleKey(.{ .codepoint = vaxis.Key.left });
    try std.testing.expectEqual(@as(usize, 2), t.cursor);
    t.handleKey(.{ .codepoint = vaxis.Key.right });
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
    // Right at the end stays put.
    t.handleKey(.{ .codepoint = vaxis.Key.right });
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
    // Left three times from the end goes to 0 and stays.
    t.handleKey(.{ .codepoint = vaxis.Key.left });
    t.handleKey(.{ .codepoint = vaxis.Key.left });
    t.handleKey(.{ .codepoint = vaxis.Key.left });
    t.handleKey(.{ .codepoint = vaxis.Key.left });
    try std.testing.expectEqual(@as(usize, 0), t.cursor);
}

test "TextInput.handleKey: Home and End jump to bounds" {
    var t: TextInput(Color, 16) = .{};
    for ("hello") |c| t.handleKey(.{ .codepoint = c });
    t.handleKey(.{ .codepoint = vaxis.Key.home });
    try std.testing.expectEqual(@as(usize, 0), t.cursor);
    t.handleKey(.{ .codepoint = vaxis.Key.end });
    try std.testing.expectEqual(@as(usize, 5), t.cursor);
}

test "TextInput.handleKey: unrecognised key is a no-op" {
    var t: TextInput(Color, 16) = .{};
    for ("abc") |c| t.handleKey(.{ .codepoint = c });
    const enter: vaxis.Key = .{ .codepoint = vaxis.Key.enter };
    t.handleKey(enter);
    try std.testing.expectEqualStrings("abc", t.value());
    try std.testing.expectEqual(@as(usize, 3), t.cursor);
}

test "TextInput.draw: placeholder shows when buffer is empty" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 12, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 12, 1);
    var t: TextInput(Color, 16) = .{
        .placeholder       = "search...",
        .placeholder_style = .{ .fg = .color_8 },
    };
    t.draw(win, catppuccin_mocha);
    // "search..." starts at col 0; col 0 is the cursor so it's
    // reversed but the glyph is still 's'. Cols 1..8 carry the
    // rest of the placeholder in placeholder_style.
    try std.testing.expectEqualStrings("s", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("e", screen.readCell(1, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(".", screen.readCell(8, 0).?.char.grapheme);
    const placeholder_fg = catppuccin_mocha.colors.get(.color_8);
    try std.testing.expectEqual(placeholder_fg, screen.readCell(1, 0).?.style.fg);
    try std.testing.expectEqual(placeholder_fg, screen.readCell(8, 0).?.style.fg);
}

test "TextInput.draw: placeholder hidden once buffer is non-empty" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 12, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 12, 1);
    var t: TextInput(Color, 16) = .{
        .placeholder       = "search...",
        .placeholder_style = .{ .fg = .color_8 },
        .style             = .{ .fg = .color_7 },
    };
    @memcpy(t.buffer[0..2], "hi");
    t.len = 2;
    t.cursor = 2;
    t.draw(win, catppuccin_mocha);
    // Buffer 'hi' shows; nothing from the placeholder.
    try std.testing.expectEqualStrings("h", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("i", screen.readCell(1, 0).?.char.grapheme);
    // Col 3 (after the cursor) is a blank in the widget's own style,
    // not from the placeholder.
    try std.testing.expectEqualStrings(" ", screen.readCell(3, 0).?.char.grapheme);
    const widget_fg = catppuccin_mocha.colors.get(.color_7);
    try std.testing.expectEqual(widget_fg, screen.readCell(3, 0).?.style.fg);
}

test "TextInput.draw: cursor over placeholder uses cursor style, not placeholder style" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 8, 1);
    var t: TextInput(Color, 16) = .{
        .placeholder       = "type...",
        .placeholder_style = .{ .fg = .color_8 },
        .style             = .{ .fg = .color_4 },
    };
    t.draw(win, catppuccin_mocha);
    // Col 0 = cursor over placeholder's 't'. Cell is reverse-video
    // on the widget's own style, not on the placeholder's.
    try std.testing.expect(screen.readCell(0, 0).?.style.reverse);
    // Col 1 = placeholder's 'y' — non-cursor, so placeholder style.
    try std.testing.expect(!screen.readCell(1, 0).?.style.reverse);
}

test "TextInput.draw: placeholder longer than window truncates at the right edge" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 4, 1);
    var t: TextInput(Color, 16) = .{ .placeholder = "much too long" };
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqualStrings("m", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("u", screen.readCell(1, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("c", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("h", screen.readCell(3, 0).?.char.grapheme);
}

test "TextInput.draw: cursor past window width scrolls to keep cursor visible" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 5, 1);
    var t: TextInput(Color, 32) = .{};
    for ("abcdefghij") |c| t.handleKey(.{ .codepoint = c });
    // cursor is at 10 (append), buffer len is 10, window width 5.
    // scroll_offset should rebase so the cursor stays visible on
    // the last column: offset = 10 + 1 - 5 = 6, visible = "ghij" + cursor.
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 6), t.scroll_offset);
    try std.testing.expectEqualStrings("g", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("h", screen.readCell(1, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("i", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("j", screen.readCell(3, 0).?.char.grapheme);
    // Col 4 is the cursor cell (a blank in reverse video since we're
    // at the append position past 'j').
    try std.testing.expect(screen.readCell(4, 0).?.style.reverse);
}

test "TextInput.draw: cursor moved back before scroll_offset scrolls left" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 5, 1);
    var t: TextInput(Color, 32) = .{ .scroll_offset = 6 };
    for ("abcdefghij") |c| t.handleKey(.{ .codepoint = c });
    t.cursor = 2; // moved cursor left past the current offset
    t.draw(win, catppuccin_mocha);
    // Rebases to keep cursor visible on the left edge.
    try std.testing.expectEqual(@as(usize, 2), t.scroll_offset);
    // Visible strip starts at 'c' now.
    try std.testing.expectEqualStrings("c", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expect(screen.readCell(0, 0).?.style.reverse); // cursor at c
}

test "TextInput.draw: short buffer leaves scroll_offset at 0" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 10, 1);
    var t: TextInput(Color, 32) = .{};
    for ("hi") |c| t.handleKey(.{ .codepoint = c });
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 0), t.scroll_offset);
    try std.testing.expectEqualStrings("h", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("i", screen.readCell(1, 0).?.char.grapheme);
}

test "TextInput.clear: resets scroll_offset too" {
    var t: TextInput(Color, 32) = .{ .scroll_offset = 4, .cursor = 5, .len = 5 };
    t.clear();
    try std.testing.expectEqual(@as(usize, 0), t.scroll_offset);
}

test "TextInput(C, N): works with a user-defined color enum" {
    const AppColor = enum { ink, paper };
    const app_theme: Theme(AppColor) = .{
        .colors = std.EnumArray(AppColor, vaxis.Color).init(.{
            .ink   = .{ .index = 15 },
            .paper = .{ .index = 0 },
        }),
    };
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 4, 1);
    var t: TextInput(AppColor, 8) = .{
        .style = .{ .fg = .ink, .bg = .paper },
    };
    @memcpy(t.buffer[0..1], "x");
    t.len = 1;
    t.cursor = 1;
    t.draw(win, app_theme);
    const want_fg: vaxis.Color = .{ .index = 15 };
    try std.testing.expectEqual(want_fg, screen.readCell(0, 0).?.style.fg);
}
