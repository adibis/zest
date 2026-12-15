//! A labelled push button.
//!
//! A button has no value of its own; it reports being pressed and
//! leaves the meaning to the caller. The label is passed at draw time
//! so one instance can follow text that changes from frame to frame.
//! Labels are ASCII, like the other short labels zest paints, so a
//! button's width is known from its byte count before it is drawn.
//!
//! Brackets around the label make it read as a control on any
//! terminal, and the default focused style is reverse video, which
//! is an attribute rather than a colour and so still shows which
//! button is active when colour is off.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;

pub fn Button(comptime C: type) type {
    return struct {
        style: ByFocus(Style(C)) = .{
            .focused = .{ .text = .{ .reverse = true } },
            .unfocused = .{},
        },
        /// Cells painted by the last draw. Kept because mouse events
        /// arrive without the geometry they need to be tested against.
        area: HitArea = .{},

        const Self = @This();

        /// Columns a button with this label takes.
        pub fn widthOf(label: []const u8) usize {
            return label.len + 4;
        }

        /// Reports a press on Space or Enter.
        pub fn handleKey(self: *Self, key: vaxis.Key) bool {
            _ = self;
            return key.matches(' ', .{}) or key.matches(vaxis.Key.enter, .{});
        }

        /// Reports a left press over the button.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            if (mouse.button != .left or mouse.type != .press) return false;
            return self.area.hit(mouse) != null;
        }

        /// Paints the button at the window's top-left cell.
        pub fn draw(self: *Self, win: vaxis.Window, label: []const u8, focused: bool, theme: Theme(C)) void {
            self.area = paint(win, label, null, theme.resolve(self.style.pick(focused)));
        }
    };
}

/// Paints a bracketed label at the window's top-left cell, optionally
/// underlining one byte of the label to show it as a shortcut, and
/// returns the cells it covered. Shared with widgets that lay out
/// several buttons themselves.
pub fn paint(win: vaxis.Window, label: []const u8, underline: ?usize, style: vaxis.Cell.Style) HitArea {
    if (win.width == 0 or win.height == 0) return .{};
    if (std.debug.runtime_safety) {
        for (label) |b| std.debug.assert(b < 0x80);
    }
    var marked = style;
    marked.ul_style = .single;
    const at = underline orelse label.len;
    const split = @min(at, label.len);
    const tail_start = @min(split + 1, label.len);
    const end = win.print(&.{
        .{ .text = "[ ", .style = style },
        .{ .text = label[0..split], .style = style },
        .{ .text = label[split..tail_start], .style = marked },
        .{ .text = label[tail_start..], .style = style },
        .{ .text = " ]", .style = style },
    }, .{ .wrap = .none });
    const painted = @min(end.col, win.width);
    return HitArea.of(win.child(.{ .width = painted, .height = 1 }));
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

fn click(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

test "Button.handleKey: Space and Enter press, other keys do not" {
    var b: Button(Color) = .{};
    try std.testing.expect(b.handleKey(.{ .codepoint = ' ' }));
    try std.testing.expect(b.handleKey(.{ .codepoint = vaxis.Key.enter }));
    try std.testing.expect(!b.handleKey(.{ .codepoint = 'x' }));
}

test "Button.draw: brackets the label and takes clicks only on its cells" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 1, .cols = 12, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var b: Button(Color) = .{};
    b.draw(makeWin(&screen, 12, 1), "End", true, catppuccin_mocha);
    try std.testing.expectEqualStrings("[", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("E", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("]", screen.readCell(6, 0).?.char.grapheme);
    try std.testing.expect(screen.readCell(2, 0).?.style.reverse);
    try std.testing.expectEqual(@as(usize, 7), Button(Color).widthOf("End"));
    try std.testing.expect(b.handleMouse(click(6, 0)));
    try std.testing.expect(!b.handleMouse(click(7, 0)));
}

test "button.paint: underlines only the chosen letter" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 1, .cols = 12, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    _ = paint(makeWin(&screen, 12, 1), "Yes", 0, .{});
    try std.testing.expectEqual(vaxis.Cell.Style.Underline.single, screen.readCell(2, 0).?.style.ul_style);
    try std.testing.expectEqual(vaxis.Cell.Style.Underline.off, screen.readCell(3, 0).?.style.ul_style);
}
