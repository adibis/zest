//! Multi-line text editor.
//!
//! Some input does not fit on one line: a note attached to a move, a
//! message to another player, a short description. This widget edits
//! such text inside a fixed-size buffer on the widget, for the same
//! reason the single-line input does: an editor that never allocates
//! cannot fail mid-keystroke, and the capacity a form allows is a
//! design decision the app should make once, at compile time.
//!
//! Lines are not wrapped. Text that runs past the right edge scrolls
//! the whole view sideways instead, so a line always occupies exactly
//! one screen row and moving the cursor up or down never lands
//! somewhere the user did not expect. Prose that should wrap is
//! better shown in a read-only view once editing is done.
//!
//! Moving up or down remembers the column the movement started from,
//! so passing through a short line does not drag the cursor to the
//! left for the rest of the trip. Every other key forgets it.
//!
//! Enter inserts a line break. Tab and Escape are not editing keys
//! here and are reported as unhandled so the app can use them for
//! focus and dismissal; an app that wants a submit key intercepts it
//! before passing keys on.
//!
//! Text is ASCII only, matching the single-line input. Debug builds
//! check every byte so a stray multi-byte character is caught where
//! it enters rather than as a misaligned cursor later.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;

pub fn TextArea(comptime C: type, comptime max_len: usize) type {
    return struct {
        /// Only the first part, up to the used length, holds text.
        buffer: [max_len]u8 = undefined,
        len: usize = 0,
        /// Byte offset of the insert position. One past the last
        /// byte means the cursor sits at the very end of the text.
        cursor: usize = 0,
        /// The column vertical movement aims for, held across a run
        /// of up and down presses.
        goal_col: ?usize = null,
        /// First line and first column on screen. The draw pass
        /// adjusts both to keep the cursor in view; apps never need
        /// to set them.
        scroll_row: usize = 0,
        scroll_col: usize = 0,

        style: Style(C) = .{},
        /// Ghost text on the first row while the editor is empty, so
        /// the user can see what belongs here.
        placeholder: []const u8 = "",
        placeholder_style: Style(C) = .{},
        /// Lines the wheel moves the cursor per tick.
        wheel_rows: u16 = 3,

        /// Region covered by the last draw. Kept because mouse events
        /// arrive without the geometry they need, and paging needs to
        /// know how many rows a page is.
        area: HitArea = .{},

        const Self = @This();

        pub fn value(self: *const Self) []const u8 {
            return self.buffer[0..self.len];
        }

        /// Empties the editor and returns the view to the top.
        pub fn clear(self: *Self) void {
            self.len = 0;
            self.cursor = 0;
            self.goal_col = null;
            self.scroll_row = 0;
            self.scroll_col = 0;
        }

        /// Replaces the contents, for loading a saved draft. The
        /// cursor goes to the end because that is where someone
        /// resuming a draft keeps typing. Text longer than the buffer
        /// is refused whole rather than truncated, since silently
        /// cutting a user's text is worse than an error the app can
        /// report.
        pub fn setText(self: *Self, text: []const u8) error{TooLong}!void {
            if (text.len > max_len) return error.TooLong;
            if (std.debug.runtime_safety) {
                for (text) |b| std.debug.assert(b < 0x80);
            }
            self.clear();
            @memcpy(self.buffer[0..text.len], text);
            self.len = text.len;
            self.cursor = text.len;
        }

        /// Applies an editing or movement key. Returns whether the
        /// key was one, so the caller can route the rest elsewhere.
        pub fn handleKey(self: *Self, key: vaxis.Key) bool {
            std.debug.assert(self.cursor <= self.len);
            const page: usize = @max(1, self.area.height);

            if (key.matches(vaxis.Key.up, .{})) {
                self.moveVertical(-1);
                return true;
            }
            if (key.matches(vaxis.Key.down, .{})) {
                self.moveVertical(1);
                return true;
            }
            if (key.matches(vaxis.Key.page_up, .{})) {
                self.moveVertical(-@as(isize, @intCast(page)));
                return true;
            }
            if (key.matches(vaxis.Key.page_down, .{})) {
                self.moveVertical(@intCast(page));
                return true;
            }

            // Everything past this point ends a run of vertical moves.
            const handled = self.handleNonVertical(key);
            if (handled) self.goal_col = null;
            return handled;
        }

        fn handleNonVertical(self: *Self, key: vaxis.Key) bool {
            if (key.matches(vaxis.Key.left, .{})) {
                if (self.cursor > 0) self.cursor -= 1;
            } else if (key.matches(vaxis.Key.right, .{})) {
                if (self.cursor < self.len) self.cursor += 1;
            } else if (key.matches(vaxis.Key.home, .{})) {
                self.cursor = self.lineStart(self.cursor);
            } else if (key.matches(vaxis.Key.end, .{})) {
                self.cursor = self.lineEnd(self.cursor);
            } else if (key.matches(vaxis.Key.backspace, .{})) {
                if (self.cursor > 0) {
                    self.cursor -= 1;
                    self.remove(self.cursor);
                }
            } else if (key.matches(vaxis.Key.delete, .{})) {
                if (self.cursor < self.len) self.remove(self.cursor);
            } else if (key.matches(vaxis.Key.enter, .{})) {
                self.insert('\n');
            } else {
                const cp = key.codepoint;
                // Requiring no modifiers keeps control chords from
                // being typed into the text as their base letter.
                if (cp < ' ' or cp > '~' or !key.matches(cp, .{})) return false;
                self.insert(@intCast(cp));
            }
            return true;
        }

        /// Places the cursor where the text was clicked and moves it
        /// by lines on the wheel. Returns whether the event was over
        /// the editor.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            const at = self.area.hit(mouse) orelse return false;
            switch (mouse.button) {
                .wheel_up => self.moveVertical(-@as(isize, self.wheel_rows)),
                .wheel_down => self.moveVertical(self.wheel_rows),
                .left => {
                    if (mouse.type != .press) return false;
                    self.cursor = self.positionAt(self.scroll_row + at.row, self.scroll_col + at.col);
                    self.goal_col = null;
                },
                else => return false,
            }
            return true;
        }

        /// Paints the visible part of the text. The cursor is shown
        /// only while focused, so in a form with several editors the
        /// one taking keys is the one with a cursor.
        pub fn draw(self: *Self, win: vaxis.Window, focused: bool, theme: Theme(C)) void {
            self.area = HitArea.of(win);
            if (win.width == 0 or win.height == 0) return;
            std.debug.assert(self.cursor <= self.len);
            if (std.debug.runtime_safety) {
                for (self.buffer[0..self.len]) |b| std.debug.assert(b < 0x80);
                for (self.placeholder) |b| std.debug.assert(b < 0x80);
            }

            const cursor_row = self.lineIndex(self.cursor);
            const cursor_col = self.cursor - self.lineStart(self.cursor);
            self.scroll_row = scrollToShow(self.scroll_row, cursor_row, win.height);
            self.scroll_col = scrollToShow(self.scroll_col, cursor_col, win.width);

            const text_cell = theme.resolve(self.style);
            const placeholder_cell = theme.resolve(self.placeholder_style);
            // Reverse video reads as a cursor on any terminal and
            // theme without relying on the terminal's own cursor.
            var cursor_style = self.style;
            cursor_style.text.reverse = true;
            const cursor_cell = theme.resolve(cursor_style);

            var line_start = self.positionAt(self.scroll_row, 0);
            var past_end = self.scroll_row > self.lineIndex(self.len);
            for (0..win.height) |r| {
                const row: u16 = @intCast(r);
                const line_end = self.lineEnd(line_start);
                const line = if (past_end) "" else self.buffer[line_start..line_end];
                const ghost = if (self.len == 0 and row == 0) self.placeholder else "";
                const is_cursor_row = focused and !past_end and self.scroll_row + r == cursor_row;

                for (0..win.width) |c| {
                    const col: u16 = @intCast(c);
                    const i = self.scroll_col + c;
                    var glyph: []const u8 = " ";
                    var cell_style = text_cell;
                    if (i < line.len) {
                        glyph = line[i .. i + 1];
                    } else if (i < ghost.len) {
                        glyph = ghost[i .. i + 1];
                        cell_style = placeholder_cell;
                    }
                    if (is_cursor_row and i == cursor_col) cell_style = cursor_cell;
                    win.writeCell(col, row, .{
                        .char = .{ .grapheme = glyph, .width = 1 },
                        .style = cell_style,
                    });
                }

                if (line_end >= self.len) {
                    past_end = true;
                } else {
                    line_start = line_end + 1;
                }
            }
        }

        fn insert(self: *Self, byte: u8) void {
            if (self.len >= max_len) return;
            std.mem.copyBackwards(
                u8,
                self.buffer[self.cursor + 1 .. self.len + 1],
                self.buffer[self.cursor..self.len],
            );
            self.buffer[self.cursor] = byte;
            self.cursor += 1;
            self.len += 1;
        }

        fn remove(self: *Self, at: usize) void {
            std.mem.copyForwards(
                u8,
                self.buffer[at .. self.len - 1],
                self.buffer[at + 1 .. self.len],
            );
            self.len -= 1;
        }

        fn moveVertical(self: *Self, lines: isize) void {
            const row = self.lineIndex(self.cursor);
            const col = self.cursor - self.lineStart(self.cursor);
            const goal = self.goal_col orelse col;
            self.goal_col = goal;
            const target: usize = if (lines < 0)
                row -| @as(usize, @intCast(-lines))
            else
                row +| @as(usize, @intCast(lines));
            self.cursor = self.positionAt(target, goal);
        }

        fn lineStart(self: *const Self, pos: usize) usize {
            const before = self.buffer[0..pos];
            return if (std.mem.lastIndexOfScalar(u8, before, '\n')) |nl| nl + 1 else 0;
        }

        fn lineEnd(self: *const Self, pos: usize) usize {
            const after = self.buffer[pos..self.len];
            return if (std.mem.indexOfScalar(u8, after, '\n')) |nl| pos + nl else self.len;
        }

        fn lineIndex(self: *const Self, pos: usize) usize {
            return std.mem.count(u8, self.buffer[0..pos], "\n");
        }

        /// The byte offset for a line and column, clamped to the text:
        /// a line past the last means the last line, and a column past
        /// the end of its line means the end of that line.
        fn positionAt(self: *const Self, row: usize, col: usize) usize {
            var start: usize = 0;
            var r: usize = 0;
            while (r < row) : (r += 1) {
                const end = self.lineEnd(start);
                if (end >= self.len) break;
                start = end + 1;
            }
            return @min(start + col, self.lineEnd(start));
        }

        /// The smallest change to a scroll offset that brings an index
        /// into a viewport of the given size.
        fn scrollToShow(offset: usize, index: usize, size: u16) usize {
            if (index < offset) return index;
            if (index >= offset + size) return index + 1 - size;
            return offset;
        }
    };
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;
const Area = TextArea(Color, 64);

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn press(cp: u21) vaxis.Key {
    return .{ .codepoint = cp };
}

fn typeText(a: anytype, text: []const u8) void {
    for (text) |b| {
        const cp: u21 = if (b == '\n') vaxis.Key.enter else b;
        _ = a.handleKey(press(cp));
    }
}

fn rowText(screen: *vaxis.Screen, buf: []u8, row: u16, width: u16) []const u8 {
    for (0..width) |col| buf[col] = screen.readCell(@intCast(col), row).?.char.grapheme[0];
    return buf[0..width];
}

test "TextArea: typing with Enter builds multi-line text" {
    var a: Area = .{};
    typeText(&a, "ab\ncd");
    try std.testing.expectEqualStrings("ab\ncd", a.value());
    try std.testing.expectEqual(@as(usize, 5), a.cursor);
}

test "TextArea.handleKey: Tab, Escape and modified letters are left to the caller" {
    var a: Area = .{};
    try std.testing.expect(!a.handleKey(press(vaxis.Key.tab)));
    try std.testing.expect(!a.handleKey(press(vaxis.Key.escape)));
    try std.testing.expect(!a.handleKey(.{ .codepoint = 's', .mods = .{ .ctrl = true } }));
    try std.testing.expectEqualStrings("", a.value());
}

test "TextArea.handleKey: backspace joins lines and delete removes forward" {
    var a: Area = .{};
    typeText(&a, "ab\ncd");
    a.cursor = 3;
    try std.testing.expect(a.handleKey(press(vaxis.Key.backspace)));
    try std.testing.expectEqualStrings("abcd", a.value());
    try std.testing.expectEqual(@as(usize, 2), a.cursor);
    try std.testing.expect(a.handleKey(press(vaxis.Key.delete)));
    try std.testing.expectEqualStrings("abd", a.value());
    a.cursor = a.len;
    try std.testing.expect(a.handleKey(press(vaxis.Key.delete)));
    try std.testing.expectEqualStrings("abd", a.value());
}

test "TextArea.handleKey: a full buffer ignores further input" {
    var a: TextArea(Color, 3) = .{};
    typeText(&a, "abcd\n");
    try std.testing.expectEqualStrings("abc", a.value());
}

test "TextArea.handleKey: Home and End stay on the cursor's line" {
    var a: Area = .{};
    typeText(&a, "one\ntwo\nsix");
    a.cursor = 5;
    _ = a.handleKey(press(vaxis.Key.home));
    try std.testing.expectEqual(@as(usize, 4), a.cursor);
    _ = a.handleKey(press(vaxis.Key.end));
    try std.testing.expectEqual(@as(usize, 7), a.cursor);
}

test "TextArea.handleKey: vertical moves keep the starting column through short lines" {
    var a: Area = .{};
    typeText(&a, "abcdef\nxy\nghijkl");
    a.cursor = 4; // column 4 of the first line
    _ = a.handleKey(press(vaxis.Key.down));
    try std.testing.expectEqual(@as(usize, 9), a.cursor); // end of "xy"
    _ = a.handleKey(press(vaxis.Key.down));
    try std.testing.expectEqual(@as(usize, 14), a.cursor); // column 4 of "ghijkl"
    _ = a.handleKey(press(vaxis.Key.up));
    _ = a.handleKey(press(vaxis.Key.up));
    try std.testing.expectEqual(@as(usize, 4), a.cursor);
}

test "TextArea.handleKey: a horizontal move forgets the remembered column" {
    var a: Area = .{};
    typeText(&a, "abcdef\nxy\nghijkl");
    a.cursor = 4;
    _ = a.handleKey(press(vaxis.Key.down));
    _ = a.handleKey(press(vaxis.Key.left));
    _ = a.handleKey(press(vaxis.Key.down));
    try std.testing.expectEqual(@as(usize, 11), a.cursor); // column 1 of "ghijkl"
}

test "TextArea.handleKey: moving past the first or last line stays on it" {
    var a: Area = .{};
    typeText(&a, "ab\ncd");
    a.cursor = 1;
    _ = a.handleKey(press(vaxis.Key.up));
    try std.testing.expectEqual(@as(usize, 1), a.cursor);
    _ = a.handleKey(press(vaxis.Key.page_down));
    try std.testing.expectEqual(@as(usize, 4), a.cursor);
}

test "TextArea.setText: loads text with the cursor at the end, refuses overlong text" {
    var a: TextArea(Color, 8) = .{ .placeholder = "note" };
    try a.setText("hi\nyo");
    try std.testing.expectEqualStrings("hi\nyo", a.value());
    try std.testing.expectEqual(@as(usize, 5), a.cursor);
    try std.testing.expectError(error.TooLong, a.setText("123456789"));
    try std.testing.expectEqualStrings("hi\nyo", a.value());
    try std.testing.expectEqualStrings("note", a.placeholder);
}

test "TextArea.draw: lines render on their own rows with the cursor reversed" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{};
    try a.setText("ab\ncde");
    a.cursor = 1;
    a.draw(makeWin(&screen, 4, 3), true, catppuccin_mocha);
    var buf: [4]u8 = undefined;
    try std.testing.expectEqualStrings("ab  ", rowText(&screen, &buf, 0, 4));
    try std.testing.expectEqualStrings("cde ", rowText(&screen, &buf, 1, 4));
    try std.testing.expectEqualStrings("    ", rowText(&screen, &buf, 2, 4));
    try std.testing.expect(screen.readCell(1, 0).?.style.reverse);
    try std.testing.expect(!screen.readCell(1, 1).?.style.reverse);
}

test "TextArea.draw: no cursor is shown while unfocused" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{};
    a.draw(makeWin(&screen, 4, 1), false, catppuccin_mocha);
    try std.testing.expect(!screen.readCell(0, 0).?.style.reverse);
}

test "TextArea.draw: the view scrolls down and sideways to follow the cursor" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 3, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{};
    try a.setText("a\nb\nc\nlonger");
    a.draw(makeWin(&screen, 3, 2), true, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 2), a.scroll_row);
    try std.testing.expectEqual(@as(usize, 4), a.scroll_col);
    var buf: [3]u8 = undefined;
    // Line "c" is scrolled out sideways; "longer" shows its tail.
    try std.testing.expectEqualStrings("   ", rowText(&screen, &buf, 0, 3));
    try std.testing.expectEqualStrings("er ", rowText(&screen, &buf, 1, 3));

    _ = a.handleKey(press(vaxis.Key.home));
    _ = a.handleKey(press(vaxis.Key.up));
    _ = a.handleKey(press(vaxis.Key.up));
    _ = a.handleKey(press(vaxis.Key.up));
    a.draw(makeWin(&screen, 3, 2), true, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 0), a.scroll_row);
    try std.testing.expectEqual(@as(usize, 0), a.scroll_col);
    try std.testing.expectEqualStrings("a  ", rowText(&screen, &buf, 0, 3));
}

test "TextArea.draw: the placeholder shows only while empty" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 6, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{ .placeholder = "note", .placeholder_style = .{ .fg = .color_8 } };
    a.draw(makeWin(&screen, 6, 1), false, catppuccin_mocha);
    var buf: [6]u8 = undefined;
    try std.testing.expectEqualStrings("note  ", rowText(&screen, &buf, 0, 6));
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_8), screen.readCell(0, 0).?.style.fg);
    typeText(&a, "x");
    a.draw(makeWin(&screen, 6, 1), false, catppuccin_mocha);
    try std.testing.expectEqualStrings("x     ", rowText(&screen, &buf, 0, 6));
}

test "TextArea.handleMouse: a click places the cursor, clamped to the clicked line" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{};
    try a.setText("abcd\nef");
    a.draw(makeWin(&screen, 8, 3), true, catppuccin_mocha);
    const click: vaxis.Mouse = .{ .col = 6, .row = 1, .button = .left, .mods = .{}, .type = .press };
    try std.testing.expect(a.handleMouse(click));
    try std.testing.expectEqual(@as(usize, 7), a.cursor);
    var below = click;
    below.row = 2;
    below.col = 1;
    try std.testing.expect(a.handleMouse(below));
    try std.testing.expectEqual(@as(usize, 6), a.cursor);
    var outside = click;
    outside.col = 9;
    try std.testing.expect(!a.handleMouse(outside));
}

test "TextArea.handleMouse: the wheel moves the cursor by lines" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{ .wheel_rows = 2 };
    try a.setText("a\nb\nc\nd");
    a.cursor = 0;
    a.draw(makeWin(&screen, 4, 2), true, catppuccin_mocha);
    const wheel: vaxis.Mouse = .{ .col = 0, .row = 0, .button = .wheel_down, .mods = .{}, .type = .press };
    try std.testing.expect(a.handleMouse(wheel));
    try std.testing.expectEqual(@as(usize, 4), a.cursor);
}

test "TextArea.draw: a zero-size window does not panic" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var a: Area = .{};
    a.draw(makeWin(&screen, 0, 0), true, catppuccin_mocha);
}
