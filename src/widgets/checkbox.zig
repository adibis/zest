//! Labelled on/off checkbox.
//!
//! A checkbox is the smallest form control a settings screen or a
//! game's option dialog needs: one boolean the user flips with the
//! keyboard or a click. The label is passed at draw time rather than
//! stored, so a single instance can follow text that changes per
//! frame (a translated string, a counter) without the app copying it
//! in.
//!
//! The box is painted as bracketed ASCII so it reads identically on
//! every terminal and under NO_COLOR, where the focus colour alone
//! would not tell the user which control is active.
//!
//! Only the painted cells react to the mouse. A row is often wider
//! than its label, and toggling on a click in the empty space to the
//! right surprises users who meant to click elsewhere on the row.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;

pub fn Checkbox(comptime C: type) type {
    return struct {
        checked: bool = false,
        /// Style of the bracketed box. Split by focus so the active
        /// control in a form is visible at a glance.
        box_style: ByFocus(Style(C)) = .{ .focused = .{}, .unfocused = .{} },
        /// Style of the label text, independent of focus so a form's
        /// labels line up visually whichever control is active.
        label_style: Style(C) = .{},
        /// Cells painted by the last draw. Kept because mouse events
        /// arrive without the geometry they need to be tested against.
        area: HitArea = .{},

        const Self = @This();

        const checked_glyph = "[x]";
        const unchecked_glyph = "[ ]";

        /// Flips the box on Space or Enter. Returns whether the value
        /// changed, so the caller can react without comparing before
        /// and after.
        pub fn handleKey(self: *Self, key: vaxis.Key) bool {
            if (key.matches(' ', .{}) or key.matches(vaxis.Key.enter, .{})) {
                self.checked = !self.checked;
                return true;
            }
            return false;
        }

        /// Flips the box on a left press over the box or its label.
        /// Returns whether the value changed.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            if (mouse.button != .left or mouse.type != .press) return false;
            if (self.area.hit(mouse) == null) return false;
            self.checked = !self.checked;
            return true;
        }

        /// Paints the box and label on the window's first row.
        pub fn draw(
            self: *Self,
            win: vaxis.Window,
            label: []const u8,
            focused: bool,
            theme: Theme(C),
        ) void {
            // Reset first: a window too small to paint into must not
            // leave a stale hit region from an earlier, larger frame.
            self.area = .{};
            if (win.width == 0 or win.height == 0) return;

            const glyph = if (self.checked) checked_glyph else unchecked_glyph;
            const box = theme.resolve(self.box_style.pick(focused));
            const text = theme.resolve(self.label_style);
            const segments = [_]vaxis.Segment{
                .{ .text = glyph, .style = box },
                .{ .text = " ", .style = text },
                .{ .text = label, .style = text },
            };
            const end = win.print(&segments, .{ .wrap = .none });

            // A wide glyph at the edge can push the print cursor past
            // the window, so clamp it to get the painted width. An
            // empty label still paints the separating space; the hit
            // region trims it so only visible ink is clickable.
            var painted: u16 = @min(end.col, win.width);
            if (label.len == 0) painted = @min(painted, @as(u16, checked_glyph.len));
            self.area = HitArea.of(win.child(.{ .width = painted, .height = 1 }));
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

fn press(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

fn rowText(screen: *vaxis.Screen, buf: []u8, width: u16) []const u8 {
    for (0..width) |col| {
        buf[col] = screen.readCell(@intCast(col), 0).?.char.grapheme[0];
    }
    return buf[0..width];
}

test "Checkbox: starts unchecked" {
    const c: Checkbox(Color) = .{};
    try std.testing.expect(!c.checked);
}

test "Checkbox.handleKey: space and enter flip the value and report it" {
    var c: Checkbox(Color) = .{};
    try std.testing.expect(c.handleKey(.{ .codepoint = ' ' }));
    try std.testing.expect(c.checked);
    try std.testing.expect(c.handleKey(.{ .codepoint = vaxis.Key.enter }));
    try std.testing.expect(!c.checked);
}

test "Checkbox.handleKey: other keys and modified space are ignored" {
    var c: Checkbox(Color) = .{};
    try std.testing.expect(!c.handleKey(.{ .codepoint = 'x' }));
    try std.testing.expect(!c.handleKey(.{ .codepoint = ' ', .mods = .{ .ctrl = true } }));
    try std.testing.expect(!c.checked);
}

test "Checkbox.draw: paints the box, a gap, then the label" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 12, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{};
    var buf: [12]u8 = undefined;

    c.draw(makeWin(&screen, 12, 1), "sound", false, catppuccin_mocha);
    try std.testing.expectEqualStrings("[ ] sound   ", rowText(&screen, &buf, 12));

    c.checked = true;
    c.draw(makeWin(&screen, 12, 1), "sound", false, catppuccin_mocha);
    try std.testing.expectEqualStrings("[x] sound   ", rowText(&screen, &buf, 12));
}

test "Checkbox.draw: box style follows focus, label style does not" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{
        .box_style = .{ .focused = .{ .fg = .color_4 }, .unfocused = .{ .fg = .color_8 } },
        .label_style = .{ .fg = .color_2 },
    };
    const focused_fg = catppuccin_mocha.colors.get(.color_4);
    const unfocused_fg = catppuccin_mocha.colors.get(.color_8);
    const label_fg = catppuccin_mocha.colors.get(.color_2);

    c.draw(makeWin(&screen, 8, 1), "go", true, catppuccin_mocha);
    try std.testing.expectEqual(focused_fg, screen.readCell(0, 0).?.style.fg);
    try std.testing.expectEqual(label_fg, screen.readCell(4, 0).?.style.fg);

    c.draw(makeWin(&screen, 8, 1), "go", false, catppuccin_mocha);
    try std.testing.expectEqual(unfocused_fg, screen.readCell(0, 0).?.style.fg);
    try std.testing.expectEqual(label_fg, screen.readCell(4, 0).?.style.fg);
}

test "Checkbox.handleMouse: a click on the box or label flips, past the label misses" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 12, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{};
    c.draw(makeWin(&screen, 12, 1), "on", false, catppuccin_mocha);

    try std.testing.expect(c.handleMouse(press(1, 0)));
    try std.testing.expect(c.checked);
    try std.testing.expect(c.handleMouse(press(5, 0)));
    try std.testing.expect(!c.checked);
    // "[ ] on" ends at column 5; column 6 is blank row space.
    try std.testing.expect(!c.handleMouse(press(6, 0)));
    try std.testing.expect(!c.checked);
}

test "Checkbox.handleMouse: release and other buttons are ignored" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{};
    c.draw(makeWin(&screen, 8, 1), "on", false, catppuccin_mocha);

    var release = press(1, 0);
    release.type = .release;
    try std.testing.expect(!c.handleMouse(release));
    var right = press(1, 0);
    right.button = .right;
    try std.testing.expect(!c.handleMouse(right));
    try std.testing.expect(!c.checked);
}

test "Checkbox.handleMouse: an empty label leaves only the box clickable" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{};
    c.draw(makeWin(&screen, 8, 1), "", false, catppuccin_mocha);
    try std.testing.expect(c.handleMouse(press(2, 0)));
    try std.testing.expect(!c.handleMouse(press(3, 0)));
}

test "Checkbox.draw: a clipped label keeps the hit region inside the window" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 6, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{};
    c.draw(makeWin(&screen, 6, 1), "fullscreen", false, catppuccin_mocha);
    try std.testing.expectEqual(@as(u16, 6), c.area.width);
}

test "Checkbox.draw: a zero-size window paints nothing and clears the hit region" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var c: Checkbox(Color) = .{};
    c.draw(makeWin(&screen, 8, 1), "on", false, catppuccin_mocha);
    c.draw(makeWin(&screen, 0, 1), "on", false, catppuccin_mocha);
    try std.testing.expect(!c.handleMouse(press(1, 0)));
}
