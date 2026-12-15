//! Horizontal slider over an integer range.
//!
//! Sliders cover the settings that are a quantity rather than a
//! choice: volume, difficulty, how many units to commit to an
//! attack. The range is integer because every one of those is
//! counted, and a fractional value would only be rounded again by
//! the app before use. Apps that need a fraction scale the integer
//! themselves, which keeps the precision decision with them.
//!
//! The track fills the whole window width, so the resolution a user
//! can reach by mouse grows with the space the layout gives it; the
//! keyboard always reaches every step regardless of width. The value
//! is not printed. Apps format it differently (a percentage, "3 of
//! 7", a unit name), so they draw it beside the track themselves.
//!
//! Filled track, empty track and knob use different glyphs, so the
//! position still reads under NO_COLOR, where colour alone would
//! carry nothing.
//!
//! A drag that starts on the track keeps steering the value after
//! the pointer leaves it. Without that, a fast drag that overshoots
//! the end stops a few steps short of the limit the user was aiming
//! for.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;

pub fn Slider(comptime C: type) type {
    return struct {
        value: i32 = 0,
        min: i32 = 0,
        max: i32 = 100,
        /// Distance one key press or wheel tick moves the value.
        /// Values reached by mouse snap to this grid too, so the
        /// keyboard and the mouse can never disagree about which
        /// values are legal.
        step: i32 = 1,

        /// Style of the track between the minimum and the knob.
        filled_style: Style(C) = .{},
        /// Style of the track between the knob and the maximum.
        empty_style: Style(C) = .{},
        /// Style of the knob. Split by focus so the active control in
        /// a form is visible at a glance.
        knob_style: ByFocus(Style(C)) = .{ .focused = .{}, .unfocused = .{} },

        /// Cells covered by the last draw. Kept because mouse events
        /// arrive without the geometry they need to be tested against.
        area: HitArea = .{},
        /// Set while a press that began on the track is held, so drag
        /// events outside the track still belong to this slider.
        dragging: bool = false,

        const Self = @This();

        const filled_glyph = "━";
        const empty_glyph = "─";
        const knob_glyph = "●";

        /// Moves by one step on Left/Right or h/l and jumps to either
        /// end on Home/End. Returns whether the value changed.
        pub fn handleKey(self: *Self, key: vaxis.Key) bool {
            self.assertValid();
            const before = self.value;
            if (key.matches(vaxis.Key.left, .{}) or key.matches('h', .{})) {
                self.nudge(-1);
            } else if (key.matches(vaxis.Key.right, .{}) or key.matches('l', .{})) {
                self.nudge(1);
            } else if (key.matches(vaxis.Key.home, .{})) {
                self.value = self.min;
            } else if (key.matches(vaxis.Key.end, .{})) {
                self.value = self.max;
            }
            return self.value != before;
        }

        /// Sets the value from a press or drag on the track and steps
        /// it on the wheel. Returns whether the event belonged to the
        /// slider, which is not the same as whether the value changed:
        /// a press on the knob's own cell is still the slider's, and
        /// passing it on would let a widget underneath react too.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            self.assertValid();
            if (mouse.type == .release) {
                const was_dragging = self.dragging;
                self.dragging = false;
                return was_dragging;
            }
            if (mouse.type == .drag and self.dragging) {
                self.value = self.valueAtColumn(self.area.clampColumn(mouse.col));
                return true;
            }
            const at = self.area.hit(mouse) orelse return false;
            switch (mouse.button) {
                .wheel_up, .wheel_right => self.nudge(1),
                .wheel_down, .wheel_left => self.nudge(-1),
                .left => {
                    if (mouse.type != .press) return false;
                    self.dragging = true;
                    self.value = self.valueAtColumn(at.col);
                },
                else => return false,
            }
            return true;
        }

        /// Paints the track across the window's first row.
        pub fn draw(self: *Self, win: vaxis.Window, focused: bool, theme: Theme(C)) void {
            self.assertValid();
            // Reset first: a window too small to paint into must not
            // leave a stale hit region from an earlier, larger frame.
            self.area = .{};
            if (win.width == 0 or win.height == 0) return;
            self.area = HitArea.of(win.child(.{ .height = 1 }));

            const knob = self.knobColumn(win.width);
            const filled = theme.resolve(self.filled_style);
            const empty = theme.resolve(self.empty_style);
            const knob_cell = theme.resolve(self.knob_style.pick(focused));
            for (0..win.width) |i| {
                const col: u16 = @intCast(i);
                const glyph, const style = if (col < knob)
                    .{ filled_glyph, filled }
                else if (col == knob)
                    .{ knob_glyph, knob_cell }
                else
                    .{ empty_glyph, empty };
                win.writeCell(col, 0, .{
                    .char = .{ .grapheme = glyph, .width = 1 },
                    .style = style,
                });
            }
        }

        fn nudge(self: *Self, direction: i32) void {
            // Widened so a step near the edge of the integer range
            // clamps instead of overflowing.
            const moved = @as(i64, self.value) + @as(i64, direction) * self.step;
            self.value = @intCast(std.math.clamp(moved, self.min, self.max));
        }

        /// Spreads the range evenly over the track so both ends are
        /// reachable: the first cell is the minimum and the last the
        /// maximum.
        fn knobColumn(self: Self, width: u16) u16 {
            const span = @as(i64, self.max) - self.min;
            if (span == 0 or width < 2) return 0;
            const offset = std.math.clamp(@as(i64, self.value) - self.min, 0, span);
            return @intCast(@divFloor(offset * (width - 1) + @divFloor(span, 2), span));
        }

        /// The inverse of the knob placement, rounded to the nearest
        /// cell and then to the nearest step, so that clicking the
        /// cell the knob is drawn on leaves the value where it is.
        /// The last cell always means the maximum, even when the
        /// maximum is off the step grid: otherwise a range like 0 to
        /// 100 in steps of 30 could never be filled by mouse.
        fn valueAtColumn(self: Self, col: u16) i32 {
            const span = @as(i64, self.max) - self.min;
            const width = self.area.width;
            // A one-cell track has no positions to choose between, so
            // a click there must not jump the value to an end.
            if (span == 0 or width < 2) return self.value;
            if (col >= width - 1) return self.max;
            const raw = @divFloor(@as(i64, col) * span + @divFloor(width - 1, 2), width - 1);
            const steps = @divFloor(raw + @divFloor(self.step, 2), self.step);
            return @intCast(std.math.clamp(self.min + steps * self.step, self.min, self.max));
        }

        fn assertValid(self: Self) void {
            std.debug.assert(self.min <= self.max);
            std.debug.assert(self.step > 0);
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

fn mouseAt(col: i16, row: i16, button: vaxis.Mouse.Button, kind: vaxis.Mouse.Type) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = button, .mods = .{}, .type = kind };
}

fn drawn(screen: *vaxis.Screen, s: *Slider(Color), width: u16) void {
    s.draw(makeWin(screen, width, 1), false, catppuccin_mocha);
}

fn glyphAt(screen: *vaxis.Screen, col: u16) []const u8 {
    return screen.readCell(col, 0).?.char.grapheme;
}

test "Slider.handleKey: arrows and h/l move one step and report the change" {
    var s: Slider(Color) = .{ .value = 50, .step = 5 };
    try std.testing.expect(s.handleKey(.{ .codepoint = vaxis.Key.right }));
    try std.testing.expectEqual(@as(i32, 55), s.value);
    try std.testing.expect(s.handleKey(.{ .codepoint = 'h' }));
    try std.testing.expect(s.handleKey(.{ .codepoint = 'h' }));
    try std.testing.expectEqual(@as(i32, 45), s.value);
    try std.testing.expect(!s.handleKey(.{ .codepoint = 'x' }));
}

test "Slider.handleKey: stepping stops at the ends and reports no change there" {
    var s: Slider(Color) = .{ .value = 98, .step = 5 };
    try std.testing.expect(s.handleKey(.{ .codepoint = vaxis.Key.right }));
    try std.testing.expectEqual(@as(i32, 100), s.value);
    try std.testing.expect(!s.handleKey(.{ .codepoint = vaxis.Key.right }));
    try std.testing.expect(s.handleKey(.{ .codepoint = vaxis.Key.home }));
    try std.testing.expectEqual(@as(i32, 0), s.value);
    try std.testing.expect(!s.handleKey(.{ .codepoint = vaxis.Key.left }));
    try std.testing.expect(s.handleKey(.{ .codepoint = vaxis.Key.end }));
    try std.testing.expectEqual(@as(i32, 100), s.value);
}

test "Slider.handleKey: a step near the integer limit clamps instead of overflowing" {
    var s: Slider(Color) = .{
        .value = std.math.maxInt(i32) - 1,
        .min = 0,
        .max = std.math.maxInt(i32),
        .step = 10,
    };
    _ = s.handleKey(.{ .codepoint = vaxis.Key.right });
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), s.value);
}

test "Slider.draw: the knob sits at the ends for min and max, between them otherwise" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 11, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);

    var s: Slider(Color) = .{ .value = 0 };
    drawn(&screen, &s, 11);
    try std.testing.expectEqualStrings("●", glyphAt(&screen, 0));
    try std.testing.expectEqualStrings("─", glyphAt(&screen, 1));

    s.value = 100;
    drawn(&screen, &s, 11);
    try std.testing.expectEqualStrings("━", glyphAt(&screen, 9));
    try std.testing.expectEqualStrings("●", glyphAt(&screen, 10));

    s.value = 50;
    drawn(&screen, &s, 11);
    try std.testing.expectEqualStrings("━", glyphAt(&screen, 4));
    try std.testing.expectEqualStrings("●", glyphAt(&screen, 5));
    try std.testing.expectEqualStrings("─", glyphAt(&screen, 6));
}

test "Slider.draw: an empty range paints the knob at the start" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{ .value = 7, .min = 7, .max = 7 };
    drawn(&screen, &s, 4);
    try std.testing.expectEqualStrings("●", glyphAt(&screen, 0));
}

test "Slider.draw: knob style follows focus" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{
        .knob_style = .{ .focused = .{ .fg = .color_4 }, .unfocused = .{ .fg = .color_8 } },
    };
    s.draw(makeWin(&screen, 4, 1), true, catppuccin_mocha);
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_4), screen.readCell(0, 0).?.style.fg);
    s.draw(makeWin(&screen, 4, 1), false, catppuccin_mocha);
    try std.testing.expectEqual(catppuccin_mocha.colors.get(.color_8), screen.readCell(0, 0).?.style.fg);
}

test "Slider.handleMouse: a press sets the value from the column, snapped to the step" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 11, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{ .step = 25 };
    drawn(&screen, &s, 11);
    // Column 3 of 0..10 is 30, which the step of 25 snaps down to 25.
    try std.testing.expect(s.handleMouse(mouseAt(3, 0, .left, .press)));
    try std.testing.expectEqual(@as(i32, 25), s.value);
    try std.testing.expect(s.handleMouse(mouseAt(10, 0, .left, .press)));
    try std.testing.expectEqual(@as(i32, 100), s.value);
}

test "Slider.handleMouse: the last cell reaches a maximum that is off the step grid" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 11, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{ .step = 30 };
    drawn(&screen, &s, 11);
    _ = s.handleMouse(mouseAt(10, 0, .left, .press));
    try std.testing.expectEqual(@as(i32, 100), s.value);
    _ = s.handleMouse(mouseAt(9, 0, .left, .drag));
    try std.testing.expectEqual(@as(i32, 90), s.value);
}

test "Slider.handleMouse: clicking the knob's own cell leaves the value unchanged" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 7, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{ .min = 0, .max = 9 };
    var v: i32 = 0;
    while (v <= 9) : (v += 1) {
        s.value = v;
        drawn(&screen, &s, 7);
        const knob = s.knobColumn(7);
        _ = s.handleMouse(mouseAt(@intCast(knob), 0, .left, .press));
        _ = s.handleMouse(mouseAt(@intCast(knob), 0, .left, .release));
        // The cell the knob was drawn on maps back to a value whose
        // knob lands on that same cell.
        try std.testing.expectEqual(knob, s.knobColumn(7));
    }
}

test "Slider.handleMouse: a drag past the end of the track pins the value to the limit" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{};
    s.draw(makeWin(&screen, 11, 1), false, catppuccin_mocha);
    try std.testing.expect(s.handleMouse(mouseAt(5, 0, .left, .press)));
    try std.testing.expect(s.handleMouse(mouseAt(18, 3, .left, .drag)));
    try std.testing.expectEqual(@as(i32, 100), s.value);
    try std.testing.expect(s.handleMouse(mouseAt(-4, 0, .left, .drag)));
    try std.testing.expectEqual(@as(i32, 0), s.value);
    try std.testing.expect(s.handleMouse(mouseAt(-4, 0, .left, .release)));
    // Once released, drags elsewhere are no longer the slider's.
    try std.testing.expect(!s.handleMouse(mouseAt(18, 0, .left, .drag)));
    try std.testing.expect(!s.handleMouse(mouseAt(18, 0, .left, .release)));
}

test "Slider.handleMouse: the wheel steps the value, misses outside the track are ignored" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 11, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{ .value = 50, .step = 10 };
    s.draw(makeWin(&screen, 11, 2), false, catppuccin_mocha);
    try std.testing.expect(s.handleMouse(mouseAt(2, 0, .wheel_up, .press)));
    try std.testing.expectEqual(@as(i32, 60), s.value);
    try std.testing.expect(s.handleMouse(mouseAt(2, 0, .wheel_down, .press)));
    try std.testing.expectEqual(@as(i32, 50), s.value);
    // Only the painted row is the track, even in a taller window.
    try std.testing.expect(!s.handleMouse(mouseAt(2, 1, .left, .press)));
    try std.testing.expect(!s.handleMouse(mouseAt(11, 0, .left, .press)));
    try std.testing.expectEqual(@as(i32, 50), s.value);
}

test "Slider.handleMouse: a click on a one-cell track keeps the value" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{ .value = 40 };
    drawn(&screen, &s, 1);
    try std.testing.expect(s.handleMouse(mouseAt(0, 0, .left, .press)));
    try std.testing.expectEqual(@as(i32, 40), s.value);
}

test "Slider.draw: a zero-size window clears the hit region" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var s: Slider(Color) = .{};
    drawn(&screen, &s, 8);
    drawn(&screen, &s, 0);
    try std.testing.expect(!s.handleMouse(mouseAt(1, 0, .left, .press)));
}
