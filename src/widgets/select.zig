//! A one-row field that opens a menu to choose a value of an enum.
//!
//! Where a radio group shows every option all the time, a select
//! shows only the current one until asked, which keeps a long option
//! set from taking a row per option in a crowded form. The options
//! and their labels come from the enum the same way the radio
//! group's do, so the two are interchangeable over the same type.
//!
//! The open menu is an overlay: it has to paint over whatever lies
//! below the field, so it is drawn by a second call the app makes
//! after everything else, into a window large enough to hold it.
//! While open the menu is modal, as the command palette is, and takes
//! every key and click until it closes. Escape and a click elsewhere
//! close it without changing the value; the choice changes only on a
//! pick.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;
const choice = @import("choice.zig");

/// What an event did to a select.
pub const Outcome = enum {
    /// Not for the select; route the event elsewhere.
    ignored,
    /// Taken, and the screen may need repainting, but the value is
    /// the same.
    handled,
    /// The user picked a different value.
    changed,
};

pub fn Select(comptime C: type, comptime E: type) type {
    comptime choice.check(E, "select");

    return struct {
        value: E = options[0],
        is_open: bool = false,
        /// Option under the menu's highlight. Meaningful only while
        /// the menu is open; opening resets it to the value.
        highlight: E = options[0],
        field_style: ByFocus(Style(C)) = .{ .focused = .{}, .unfocused = .{} },
        menu_style: Style(C) = .{},
        highlight_style: Style(C) = .{ .text = .{ .reverse = true } },
        border_style: Style(C) = .{},
        /// First option shown when the menu has fewer rows than
        /// options. Kept by the menu's draw so the highlight stays in
        /// view.
        menu_scroll: usize = 0,
        /// Cells the field and the menu's option rows painted in the
        /// last draw, for mouse handling.
        field_area: HitArea = .{},
        menu_area: HitArea = .{},

        const Self = @This();

        pub const options = choice.options(E);

        /// Columns the field needs to show any option in full, with
        /// its padding and the arrow, so a layout can size a fixed
        /// pane to fit without measuring at run time.
        pub const natural_width: u16 = choice.widestLabel(E) + 4;

        const arrow = "▾";

        pub fn label(option: E) []const u8 {
            return choice.label(E, option);
        }

        pub fn open(self: *Self) void {
            self.is_open = true;
            self.highlight = self.value;
        }

        pub fn close(self: *Self) void {
            self.is_open = false;
            self.menu_area = .{};
        }

        /// Closed, Space or Enter opens the menu. Open, the arrows,
        /// vi keys, Home and End move the highlight, Space or Enter
        /// picks it and Escape cancels; every other key is swallowed
        /// so nothing behind the menu reacts while it covers the
        /// screen.
        pub fn handleKey(self: *Self, key: vaxis.Key) Outcome {
            const is_confirm = key.matches(' ', .{}) or key.matches(vaxis.Key.enter, .{});
            if (!self.is_open) {
                if (!is_confirm) return .ignored;
                self.open();
                return .handled;
            }
            if (is_confirm) return self.pick(self.highlight);
            if (key.matches(vaxis.Key.escape, .{})) {
                self.close();
                return .handled;
            }
            const current = choice.indexOf(E, self.highlight);
            const next: usize = if (key.matchesAny(&.{ vaxis.Key.up, 'k' }, .{}))
                current -| 1
            else if (key.matchesAny(&.{ vaxis.Key.down, 'j' }, .{}))
                @min(current + 1, options.len - 1)
            else if (key.matches(vaxis.Key.home, .{}))
                0
            else if (key.matches(vaxis.Key.end, .{}))
                options.len - 1
            else
                current;
            self.highlight = options[next];
            return .handled;
        }

        /// Closed, a left press on the field opens the menu. Open, a
        /// press on an option picks it, the wheel moves the highlight,
        /// and a press anywhere else closes the menu unchanged.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) Outcome {
            const is_press = mouse.type == .press;
            if (!self.is_open) {
                if (!is_press or mouse.button != .left) return .ignored;
                if (self.field_area.hit(mouse) == null) return .ignored;
                self.open();
                return .handled;
            }
            switch (mouse.button) {
                .wheel_up, .wheel_down => {
                    const current = choice.indexOf(E, self.highlight);
                    const next = if (mouse.button == .wheel_up) current -| 1 else @min(current + 1, options.len - 1);
                    self.highlight = options[next];
                    return .handled;
                },
                else => {},
            }
            if (!is_press) return .handled;
            if (self.menu_area.hit(mouse)) |at| {
                const index = self.menu_scroll + at.row;
                if (mouse.button == .left and index < options.len) return self.pick(options[index]);
                return .handled;
            }
            self.close();
            return .handled;
        }

        /// Paints the field on the window's first row: the current
        /// option's label, and an arrow at the right edge marking it
        /// as something that opens.
        pub fn draw(self: *Self, win: vaxis.Window, focused: bool, theme: Theme(C)) void {
            self.field_area = .{};
            if (win.width == 0 or win.height == 0) return;
            const row = win.child(.{ .height = 1 });
            const style = theme.resolve(self.field_style.pick(focused));
            row.fill(.{ .char = .{ .grapheme = " ", .width = 1 }, .style = style });
            _ = row.print(&.{.{ .text = label(self.value), .style = style }}, .{
                .wrap = .none,
                .col_offset = 1,
            });
            if (row.width >= 3) {
                row.writeCell(row.width - 2, 0, .{ .char = .{ .grapheme = arrow, .width = 1 }, .style = style });
            }
            self.field_area = HitArea.of(row);
        }

        /// Paints the open menu under the field, or above it when
        /// there is no room below. `win` is the area the menu may
        /// cover, normally the whole screen; it is drawn after
        /// everything else so it lands on top.
        pub fn drawMenu(self: *Self, win: vaxis.Window, theme: Theme(C)) void {
            self.menu_area = .{};
            if (!self.is_open or self.field_area.width == 0) return;

            // The border takes two rows and two columns.
            const field_x = self.field_area.x - win.x_off;
            const field_y = self.field_area.y - win.y_off;
            const want_rows: i32 = @intCast(@min(options.len, std.math.maxInt(u16) - 2) + 2);
            const below = @as(i32, win.height) - (field_y + 1);
            const above = field_y;
            const height: i32, const top: i32 = if (below >= want_rows or below >= above)
                .{ @min(want_rows, below), field_y + 1 }
            else
                .{ @min(want_rows, above), field_y - @min(want_rows, above) };
            if (height < 3) return;
            const width: i32 = @min(@max(self.field_area.width, natural_width), win.width);
            const left: i32 = std.math.clamp(field_x, 0, @as(i32, win.width) - width);

            const box = win.child(.{
                .x_off = @intCast(left),
                .y_off = @intCast(top),
                .width = @intCast(width),
                .height = @intCast(height),
                .border = .{ .where = .all, .style = theme.resolve(self.border_style) },
            });
            if (box.width == 0 or box.height == 0) return;
            const body = theme.resolve(self.menu_style);
            box.fill(.{ .char = .{ .grapheme = " ", .width = 1 }, .style = body });

            // Scroll just far enough to keep the highlight in view.
            const rows: usize = box.height;
            const at = choice.indexOf(E, self.highlight);
            if (at < self.menu_scroll) self.menu_scroll = at;
            if (at >= self.menu_scroll + rows) self.menu_scroll = at + 1 - rows;
            self.menu_scroll = @min(self.menu_scroll, options.len - @min(rows, options.len));

            const lit = theme.resolve(self.highlight_style);
            const last = @min(options.len, self.menu_scroll + rows);
            for (options[self.menu_scroll..last], 0..) |option, r| {
                const line = box.child(.{ .y_off = @intCast(r), .height = 1 });
                const style = if (option == self.highlight) lit else body;
                if (option == self.highlight) {
                    line.fill(.{ .char = .{ .grapheme = " ", .width = 1 }, .style = style });
                }
                _ = line.print(&.{.{ .text = label(option), .style = style }}, .{
                    .wrap = .none,
                    .col_offset = 1,
                });
            }
            self.menu_area = HitArea.of(box.child(.{ .height = @intCast(last - self.menu_scroll) }));
        }

        fn pick(self: *Self, option: E) Outcome {
            const changed = option != self.value;
            self.value = option;
            self.close();
            return if (changed) .changed else .handled;
        }
    };
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

const Weather = enum { clear, rain, fog, storm, snow };

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn click(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

fn typed(cp: u21) vaxis.Key {
    return .{ .codepoint = cp };
}

fn rowText(screen: *vaxis.Screen, buf: []u8, col: u16, row: u16, width: u16) []const u8 {
    for (0..width) |i| {
        buf[i] = screen.readCell(col + @as(u16, @intCast(i)), row).?.char.grapheme[0];
    }
    return buf[0..width];
}

test "Select: natural width fits the longest label with padding and arrow" {
    try std.testing.expectEqual(@as(u16, 9), Select(Color, Weather).natural_width);
}

test "Select.handleKey: closed it ignores keys except the ones that open it" {
    var s: Select(Color, Weather) = .{};
    try std.testing.expectEqual(Outcome.ignored, s.handleKey(typed('j')));
    try std.testing.expectEqual(Outcome.ignored, s.handleKey(typed(vaxis.Key.down)));
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed(vaxis.Key.enter)));
    try std.testing.expect(s.is_open);
}

test "Select.handleKey: open, the highlight moves and Enter picks it" {
    var s: Select(Color, Weather) = .{ .value = .rain };
    _ = s.handleKey(typed(' '));
    try std.testing.expectEqual(Weather.rain, s.highlight);
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed('j')));
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed(vaxis.Key.end)));
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed(vaxis.Key.down)));
    try std.testing.expectEqual(Weather.snow, s.highlight);
    try std.testing.expectEqual(Weather.rain, s.value);
    try std.testing.expectEqual(Outcome.changed, s.handleKey(typed(vaxis.Key.enter)));
    try std.testing.expectEqual(Weather.snow, s.value);
    try std.testing.expect(!s.is_open);
}

test "Select.handleKey: Escape closes without changing the value, other keys are swallowed" {
    var s: Select(Color, Weather) = .{};
    s.open();
    _ = s.handleKey(typed('j'));
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed('q')));
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed(vaxis.Key.escape)));
    try std.testing.expectEqual(Weather.clear, s.value);
    try std.testing.expect(!s.is_open);
}

test "Select.handleKey: picking the current value closes but reports no change" {
    var s: Select(Color, Weather) = .{ .value = .fog };
    s.open();
    try std.testing.expectEqual(Outcome.handled, s.handleKey(typed(vaxis.Key.enter)));
    try std.testing.expect(!s.is_open);
}

test "Select.draw: the field shows the value and an arrow at the right" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 1, .cols = 10, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var s: Select(Color, Weather) = .{ .value = .storm };
    s.draw(makeWin(&screen, 10, 1), true, catppuccin_mocha);
    var buf: [7]u8 = undefined;
    try std.testing.expectEqualStrings(" Storm ", rowText(&screen, &buf, 0, 0, 7));
    try std.testing.expectEqualStrings("▾", screen.readCell(8, 0).?.char.grapheme);
}

test "Select.drawMenu: opens below the field and a click picks a row" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 10, .cols = 20, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 20, 10);
    var s: Select(Color, Weather) = .{};
    s.draw(win.child(.{ .x_off = 2, .y_off = 1, .width = 12, .height = 1 }), true, catppuccin_mocha);
    try std.testing.expectEqual(Outcome.handled, s.handleMouse(click(5, 1)));
    s.drawMenu(win, catppuccin_mocha);
    // Border on row 2, options from row 3, text one column in.
    var buf: [4]u8 = undefined;
    try std.testing.expectEqualStrings("Rain", rowText(&screen, &buf, 4, 4, 4));
    try std.testing.expectEqual(Outcome.changed, s.handleMouse(click(5, 6)));
    try std.testing.expectEqual(Weather.storm, s.value);
    try std.testing.expect(!s.is_open);
}

test "Select.drawMenu: opens above the field when there is more room there" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 10, .cols = 20, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 20, 10);
    var s: Select(Color, Weather) = .{};
    s.draw(win.child(.{ .y_off = 8, .width = 12, .height = 1 }), true, catppuccin_mocha);
    s.open();
    s.drawMenu(win, catppuccin_mocha);
    // Five options and a border fill rows 1 to 7, ending above the field.
    var buf: [5]u8 = undefined;
    try std.testing.expectEqualStrings("Clear", rowText(&screen, &buf, 2, 2, 5));
    try std.testing.expectEqualStrings("Snow ", rowText(&screen, &buf, 2, 6, 5));
}

test "Select.drawMenu: a short menu scrolls to keep the highlight in view" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 5, .cols = 20, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 20, 5);
    var s: Select(Color, Weather) = .{};
    s.draw(win.child(.{ .width = 12, .height = 1 }), true, catppuccin_mocha);
    s.open();
    _ = s.handleKey(typed(vaxis.Key.end));
    s.drawMenu(win, catppuccin_mocha);
    // Four rows below the field leave two for options.
    try std.testing.expectEqual(@as(usize, 3), s.menu_scroll);
    var buf: [4]u8 = undefined;
    try std.testing.expectEqualStrings("Snow", rowText(&screen, &buf, 2, 3, 4));
    try std.testing.expectEqual(Outcome.changed, s.handleMouse(click(2, 2)));
    try std.testing.expectEqual(Weather.storm, s.value);
}

test "Select.handleMouse: a press outside an open menu closes it unchanged" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 10, .cols = 20, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 20, 10);
    var s: Select(Color, Weather) = .{};
    s.draw(win.child(.{ .width = 12, .height = 1 }), true, catppuccin_mocha);
    s.open();
    s.drawMenu(win, catppuccin_mocha);
    try std.testing.expectEqual(Outcome.handled, s.handleMouse(click(18, 9)));
    try std.testing.expect(!s.is_open);
    try std.testing.expectEqual(Weather.clear, s.value);
    // Closed and pressed somewhere else, the event is not the select's.
    try std.testing.expectEqual(Outcome.ignored, s.handleMouse(click(18, 9)));
}
