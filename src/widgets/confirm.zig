//! A modal question answered by one of an enum's values.
//!
//! The answers are the enum's fields, so the dialog hands back a value
//! the app can switch on exhaustively; a three-way question is no
//! harder to ask than yes or no, and no answer can be handled by
//! accident as another. Each answer is a button, labelled the way the
//! choice widgets label options.
//!
//! An answer whose first letter no other answer starts with can be
//! given by typing that letter, and the letter is underlined to say
//! so. Answers that share a first letter get no shortcut, because
//! either one taking it would be a guess.
//!
//! The dialog sizes itself to the question, which may span several
//! lines. While open it takes every key and click. Escape dismisses
//! it unanswered; a click outside does not, since a decision should
//! not be lost to a stray click.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;
const Popup = @import("popup.zig").Popup;
const button = @import("button.zig");
const choice = @import("choice.zig");

pub fn Outcome(comptime Answer: type) type {
    return union(enum) {
        /// Not for the dialog: it is closed.
        ignored,
        /// Taken while open; the screen may need repainting.
        handled,
        /// The user answered, which also closed the dialog.
        answered: Answer,
        /// The user closed the dialog without answering.
        dismissed,
    };
}

pub fn Confirm(comptime C: type, comptime Answer: type) type {
    comptime choice.check(Answer, "confirm dialog");

    return struct {
        /// Frame, title and backdrop. Its size is set on every draw to
        /// fit the question, so only its styles and title matter.
        popup: Popup(C) = .{},
        /// Answer whose button has focus. Opening resets it to the
        /// first answer; set it after opening to default elsewhere.
        focus: Answer = answers[0],
        message_style: Style(C) = .{},
        button_style: ByFocus(Style(C)) = .{
            .focused = .{ .text = .{ .reverse = true } },
            .unfocused = .{},
        },
        /// Cells each answer's button painted in the last draw.
        areas: [answers.len]HitArea = @splat(.{}),

        const Self = @This();

        pub const answers = choice.options(Answer);

        /// Each answer's shortcut letter, lower case, or null where
        /// another answer starts with the same letter.
        pub const shortcuts: [answers.len]?u8 = blk: {
            var out: [answers.len]?u8 = undefined;
            for (answers, 0..) |option, i| {
                const mine = initial(choice.label(Answer, option));
                var shared = false;
                for (answers, 0..) |other, j| {
                    if (i != j and mine != null and initial(choice.label(Answer, other)) == mine) shared = true;
                }
                out[i] = if (shared) null else mine;
            }
            break :blk out;
        };

        // Rows besides the question: the border, a blank row above
        // and below the question, and the button row.
        const chrome_rows = 2 + 2 + 1;
        // Columns besides the widest line: the border and a margin.
        const chrome_cols = 2 + 4;
        const button_gap = 2;

        pub fn isOpen(self: Self) bool {
            return self.popup.is_open;
        }

        pub fn open(self: *Self) void {
            self.popup.open();
            self.focus = answers[0];
        }

        pub fn close(self: *Self) void {
            self.popup.close();
            self.areas = @splat(.{});
        }

        /// Arrow keys and Tab move between the buttons, Space or
        /// Enter answers with the focused one, a shortcut letter
        /// answers directly and Escape dismisses. Everything else is
        /// swallowed while the dialog is open.
        ///
        /// The app loop cycles focus on Tab before the app sees the
        /// key, so Tab arrives here only if the app's focus callback
        /// returns null while the dialog is open.
        pub fn handleKey(self: *Self, key: vaxis.Key) Outcome(Answer) {
            if (!self.isOpen()) return .ignored;
            if (key.matches(vaxis.Key.escape, .{})) {
                self.close();
                return .dismissed;
            }
            if (key.matches(' ', .{}) or key.matches(vaxis.Key.enter, .{})) return self.answer(self.focus);
            const at = choice.indexOf(Answer, self.focus);
            const last = answers.len - 1;
            if (key.matches(vaxis.Key.left, .{})) {
                self.focus = answers[at -| 1];
            } else if (key.matches(vaxis.Key.right, .{})) {
                self.focus = answers[@min(at + 1, last)];
            } else if (key.matches(vaxis.Key.tab, .{})) {
                self.focus = answers[if (at == last) 0 else at + 1];
            } else if (key.matches(vaxis.Key.tab, .{ .shift = true })) {
                self.focus = answers[if (at == 0) last else at - 1];
            } else if (key.mods.ctrl or key.mods.alt) {
                return .handled;
            } else {
                for (shortcuts, 0..) |shortcut, i| {
                    const letter = shortcut orelse continue;
                    if (key.matches(letter, .{}) or key.matches(std.ascii.toUpper(letter), .{ .shift = true })) {
                        return self.answer(answers[i]);
                    }
                }
            }
            return .handled;
        }

        /// A left press on a button answers with it. Other events are
        /// swallowed while the dialog is open.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) Outcome(Answer) {
            if (!self.isOpen()) return .ignored;
            if (mouse.button != .left or mouse.type != .press) return .handled;
            for (self.areas, 0..) |area, i| {
                if (area.hit(mouse) != null) return self.answer(answers[i]);
            }
            return .handled;
        }

        /// Paints the dialog centred in the window, the question one
        /// line per newline and the buttons centred beneath it.
        pub fn draw(self: *Self, win: vaxis.Window, question: []const u8, theme: Theme(C)) void {
            self.areas = @splat(.{});
            if (!self.isOpen()) return;

            var lines: usize = 0;
            var widest: usize = buttonsWidth();
            var it = std.mem.splitScalar(u8, question, '\n');
            while (it.next()) |line| {
                lines += 1;
                widest = @max(widest, win.gwidth(line));
            }
            const title_rows: usize = if (self.popup.title.len > 0) 1 else 0;
            self.popup.width = .{ .fixed = @intCast(@min(widest + chrome_cols, std.math.maxInt(u16))) };
            self.popup.height = .{ .fixed = @intCast(@min(lines + chrome_rows + title_rows, std.math.maxInt(u16))) };
            const body = self.popup.draw(win, theme) orelse return;
            if (body.height == 0) return;

            const text_style = theme.resolve(self.message_style);
            it.reset();
            var row: u16 = 1;
            while (it.next()) |line| : (row += 1) {
                if (row + 2 > body.height) break;
                const pad = (body.width -| win.gwidth(line)) / 2;
                _ = body.print(&.{.{ .text = line, .style = text_style }}, .{
                    .row_offset = row,
                    .col_offset = pad,
                    .wrap = .none,
                });
            }

            const button_row = body.height - 1;
            var col: u16 = @intCast((body.width -| buttonsWidth()) / 2);
            for (answers, 0..) |option, i| {
                const text = choice.label(Answer, option);
                const style = theme.resolve(self.button_style.pick(option == self.focus));
                const mark: ?usize = if (shortcuts[i] != null) 0 else null;
                const cell = body.child(.{ .x_off = col, .y_off = button_row, .height = 1 });
                self.areas[i] = button.paint(cell, text, mark, style);
                col +|= @intCast(button.Button(C).widthOf(text) + button_gap);
            }
        }

        fn answer(self: *Self, value: Answer) Outcome(Answer) {
            self.close();
            return .{ .answered = value };
        }

        fn buttonsWidth() usize {
            var total: usize = 0;
            for (answers) |option| total += button.Button(C).widthOf(choice.label(Answer, option));
            return total + button_gap * (answers.len - 1);
        }
    };
}

fn initial(comptime text: []const u8) ?u8 {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return null;
    return std.ascii.toLower(text[0]);
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

const YesNo = enum { yes, no };
const Retreat = enum { fall_back, fight_on, flee };

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn typed(cp: u21) vaxis.Key {
    return .{ .codepoint = cp };
}

fn click(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

test "Confirm: closed, it ignores everything" {
    var c: Confirm(Color, YesNo) = .{};
    try std.testing.expectEqual(Outcome(YesNo).ignored, c.handleKey(typed('y')));
    try std.testing.expectEqual(Outcome(YesNo).ignored, c.handleMouse(click(0, 0)));
}

test "Confirm.shortcuts: unique first letters only" {
    try std.testing.expectEqual(@as(?u8, 'y'), Confirm(Color, YesNo).shortcuts[0]);
    try std.testing.expectEqual(@as(?u8, 'n'), Confirm(Color, YesNo).shortcuts[1]);
    const r = Confirm(Color, Retreat).shortcuts;
    try std.testing.expectEqual(@as(?u8, null), r[0]);
    try std.testing.expectEqual(@as(?u8, null), r[1]);
    try std.testing.expectEqual(@as(?u8, null), r[2]);
}

test "Confirm.handleKey: a shortcut answers and closes" {
    var c: Confirm(Color, YesNo) = .{};
    c.open();
    try std.testing.expectEqual(Outcome(YesNo){ .answered = .no }, c.handleKey(typed('n')));
    try std.testing.expect(!c.isOpen());
}

test "Confirm.handleKey: a shortcut typed as a capital still answers, a held Ctrl does not" {
    var c: Confirm(Color, YesNo) = .{};
    c.open();
    try std.testing.expectEqual(Outcome(YesNo).handled, c.handleKey(.{ .codepoint = 'y', .mods = .{ .ctrl = true } }));
    const capital: vaxis.Key = .{ .codepoint = 'y', .shifted_codepoint = 'Y', .text = "Y", .mods = .{ .shift = true } };
    try std.testing.expectEqual(Outcome(YesNo){ .answered = .yes }, c.handleKey(capital));
}

test "Confirm.handleKey: arrows stop at the ends, Tab wraps, Enter answers the focus" {
    var c: Confirm(Color, Retreat) = .{};
    c.open();
    _ = c.handleKey(typed(vaxis.Key.left));
    try std.testing.expectEqual(Retreat.fall_back, c.focus);
    _ = c.handleKey(typed(vaxis.Key.right));
    _ = c.handleKey(typed(vaxis.Key.right));
    _ = c.handleKey(typed(vaxis.Key.right));
    try std.testing.expectEqual(Retreat.flee, c.focus);
    _ = c.handleKey(typed(vaxis.Key.tab));
    try std.testing.expectEqual(Retreat.fall_back, c.focus);
    try std.testing.expectEqual(Outcome(Retreat){ .answered = .fall_back }, c.handleKey(typed(vaxis.Key.enter)));
}

test "Confirm.handleKey: Escape dismisses and other keys are swallowed" {
    var c: Confirm(Color, YesNo) = .{};
    c.open();
    try std.testing.expectEqual(Outcome(YesNo).handled, c.handleKey(typed('q')));
    try std.testing.expect(c.isOpen());
    try std.testing.expectEqual(Outcome(YesNo).dismissed, c.handleKey(typed(vaxis.Key.escape)));
    try std.testing.expect(!c.isOpen());
}

test "Confirm.draw: fits the question and centres the buttons beneath it" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 12, .cols = 40, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var c: Confirm(Color, YesNo) = .{};
    c.open();
    c.draw(makeWin(&screen, 40, 12), "Abandon the ford?", catppuccin_mocha);
    // 17 columns of question plus 6 makes a 23-wide box, centred
    // from column 8; one line plus 5 makes a 6-tall box from row 3.
    try std.testing.expectEqualStrings("A", screen.readCell(11, 5).?.char.grapheme);
    // Two buttons of 7 and 6 columns with a gap of 2 is 15 wide,
    // centred in the 21-column body starting at column 9.
    try std.testing.expectEqualStrings("[", screen.readCell(12, 7).?.char.grapheme);
    try std.testing.expectEqualStrings("Y", screen.readCell(14, 7).?.char.grapheme);
    try std.testing.expect(screen.readCell(14, 7).?.style.reverse);
    try std.testing.expectEqualStrings("N", screen.readCell(23, 7).?.char.grapheme);
    try std.testing.expectEqual(Outcome(YesNo){ .answered = .no }, c.handleMouse(click(23, 7)));
}

test "Confirm.handleMouse: a click outside the buttons keeps the dialog open" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 12, .cols = 40, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var c: Confirm(Color, YesNo) = .{};
    c.open();
    c.draw(makeWin(&screen, 40, 12), "Abandon the ford?", catppuccin_mocha);
    try std.testing.expectEqual(Outcome(YesNo).handled, c.handleMouse(click(0, 0)));
    try std.testing.expect(c.isOpen());
}
