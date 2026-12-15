//! Labelled bars comparing a handful of values.
//!
//! The bars are passed at draw time, as every data-carrying widget in
//! zest takes its data, so the chart holds only how to draw. When the
//! categories are a fixed set the app already names as an enum, the
//! bars can be built from a value per field, with labels and order
//! taken from the enum the way the choice widgets take them; adding a
//! category then adds its bar without touching the chart.
//!
//! Bars run sideways by default, which leaves room for full labels,
//! or stand upright in columns for a histogram look. Either way their
//! ends are drawn to an eighth of a cell, so close values still look
//! different.
//!
//! Values scale against a fixed maximum when one is set, so the bars
//! of successive frames can be compared by eye, or against the largest
//! value otherwise. Negative and NaN values draw as empty bars: the
//! chart has no axis below zero.

const std = @import("std");
const vaxis = @import("vaxis");
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const subcell = @import("subcell.zig");
const choice = @import("choice.zig");
const Orientation = @import("gauge.zig").Orientation;

pub fn BarChart(comptime C: type) type {
    return struct {
        orientation: Orientation = .horizontal,
        /// Value a full-length bar stands for; null scales to the
        /// largest value drawn.
        max: ?f32 = null,
        bar_style: Style(C) = .{},
        label_style: Style(C) = .{},
        text_style: Style(C) = .{},
        /// Columns per bar when the bars stand upright.
        bar_width: u16 = 3,
        /// Cells between neighbouring bars.
        gap: u16 = 1,

        const Self = @This();

        pub const Bar = struct {
            label: []const u8,
            value: f32,
            /// Shown at the bar's end, already formatted, so the app
            /// decides units and precision.
            text: []const u8 = "",
            /// Overrides the chart's bar style for this bar alone.
            style: ?Style(C) = null,
        };

        /// One bar per field of the enum, in declaration order.
        pub fn barsOf(comptime E: type, values: std.EnumArray(E, f32)) [choice.count(E)]Bar {
            comptime choice.check(E, "bar chart");
            var bars: [choice.count(E)]Bar = undefined;
            inline for (comptime choice.options(E), 0..) |option, i| {
                bars[i] = .{ .label = choice.label(E, option), .value = values.get(option) };
            }
            return bars;
        }

        pub fn draw(self: Self, win: vaxis.Window, bars: []const Bar, theme: Theme(C)) void {
            if (win.width == 0 or win.height == 0 or bars.len == 0) return;
            const scale = self.max orelse largest(bars);
            switch (self.orientation) {
                .horizontal => self.drawSideways(win, bars, scale, theme),
                .vertical => self.drawUpright(win, bars, scale, theme),
            }
        }

        fn drawSideways(self: Self, win: vaxis.Window, bars: []const Bar, scale: f32, theme: Theme(C)) void {
            const Fill = subcell.Discretise(.left_fill);
            // Labels get the width of the longest, up to a third of
            // the window so a long label cannot squeeze out the bars.
            var label_cols: u16 = 0;
            var text_cols: u16 = 0;
            for (bars) |bar| {
                label_cols = @max(label_cols, win.gwidth(bar.label));
                text_cols = @max(text_cols, win.gwidth(bar.text));
            }
            label_cols = @min(label_cols, win.width / 3);
            const label_space: u16 = if (label_cols > 0) label_cols + 1 else 0;
            const text_space: u16 = if (text_cols > 0) text_cols + 1 else 0;
            const track = win.width -| label_space -| text_space;

            const label_style = theme.resolve(self.label_style);
            const text_style = theme.resolve(self.text_style);
            const step = 1 + @as(usize, self.gap);
            for (bars, 0..) |bar, i| {
                const row_index = i * step;
                if (row_index >= win.height) break;
                const row: u16 = @intCast(row_index);
                const line = win.child(.{ .y_off = row, .height = 1 });
                _ = line.child(.{ .width = label_cols }).print(&.{.{ .text = bar.label, .style = label_style }}, .{ .wrap = .none });

                const style = theme.resolve(bar.style orelse self.bar_style);
                const m = Fill.measure(track, fraction(bar.value, scale));
                var col: u16 = label_space;
                for (0..m.whole) |_| {
                    line.writeCell(col, 0, .{ .char = .{ .grapheme = Fill.full_glyph, .width = 1 }, .style = style });
                    col += 1;
                }
                if (m.partial_eighths > 0) {
                    line.writeCell(col, 0, .{ .char = .{ .grapheme = Fill.partial_glyphs[m.partial_eighths], .width = 1 }, .style = style });
                    col += 1;
                }
                // Text follows the bar's end rather than sitting in a
                // column of its own, so it reads with the bar it names.
                if (bar.text.len > 0) {
                    _ = line.print(&.{.{ .text = bar.text, .style = text_style }}, .{ .col_offset = col + 1, .wrap = .none });
                }
            }
        }

        fn drawUpright(self: Self, win: vaxis.Window, bars: []const Bar, scale: f32, theme: Theme(C)) void {
            const Fill = subcell.Discretise(.lower_fill);
            // The bottom row names each bar and the top row carries
            // its text when any bar has some.
            var has_text = false;
            for (bars) |bar| has_text = has_text or bar.text.len > 0;
            const text_rows: u16 = if (has_text) 1 else 0;
            if (win.height < 2 + text_rows) return;
            const track = win.height - 1 - text_rows;
            const width = @max(self.bar_width, 1);

            const label_style = theme.resolve(self.label_style);
            const text_style = theme.resolve(self.text_style);
            var x: u16 = 0;
            for (bars) |bar| {
                if (x >= win.width) break;
                const column = win.child(.{ .x_off = x, .width = width });
                const style = theme.resolve(bar.style orelse self.bar_style);
                const m = Fill.measure(track, fraction(bar.value, scale));
                const bottom = track + text_rows - 1;
                for (0..column.width) |c| {
                    const cx: u16 = @intCast(c);
                    for (0..m.whole) |r| {
                        column.writeCell(cx, bottom - @as(u16, @intCast(r)), .{ .char = .{ .grapheme = Fill.full_glyph, .width = 1 }, .style = style });
                    }
                    if (m.partial_eighths > 0) {
                        column.writeCell(cx, bottom - m.whole, .{ .char = .{ .grapheme = Fill.partial_glyphs[m.partial_eighths], .width = 1 }, .style = style });
                    }
                }
                _ = column.print(&.{.{ .text = bar.label, .style = label_style }}, .{ .row_offset = win.height - 1, .wrap = .none });
                if (bar.text.len > 0) {
                    _ = column.print(&.{.{ .text = bar.text, .style = text_style }}, .{ .wrap = .none });
                }
                x +|= width +| self.gap;
            }
        }
    };
}

fn largest(bars: anytype) f32 {
    var most: f32 = 0;
    for (bars) |bar| {
        if (!std.math.isNan(bar.value)) most = @max(most, bar.value);
    }
    return most;
}

fn fraction(value: f32, scale: f32) f32 {
    if (!(scale > 0) or std.math.isNan(value)) return 0;
    return std.math.clamp(value / scale, 0, 1);
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;
const Chart = BarChart(Color);

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn cellText(screen: *vaxis.Screen, col: u16, row: u16) []const u8 {
    return screen.readCell(col, row).?.char.grapheme;
}

const Front = enum { military, political, public_opinion };

test "BarChart.barsOf: one bar per field, labelled and ordered as the enum" {
    var values = std.EnumArray(Front, f32).initFill(0);
    values.set(.political, 3);
    const bars = Chart.barsOf(Front, values);
    try std.testing.expectEqual(@as(usize, 3), bars.len);
    try std.testing.expectEqualStrings("Public opinion", bars[2].label);
    try std.testing.expectEqual(@as(f32, 3), bars[1].value);
}

test "BarChart.draw: sideways bars scale to the largest and carry their text" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 3, .cols = 16, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const chart: Chart = .{};
    chart.draw(makeWin(&screen, 16, 3), &.{
        .{ .label = "ab", .value = 10, .text = "10" },
        .{ .label = "c", .value = 5, .text = "5" },
    }, catppuccin_mocha);
    // Labels take 2 columns and a space, text 2 and a space, leaving
    // a track of 10: the full bar fills it, the half bar fills 5.
    try std.testing.expectEqualStrings("a", cellText(&screen, 0, 0));
    try std.testing.expectEqualStrings("█", cellText(&screen, 3, 0));
    try std.testing.expectEqualStrings("█", cellText(&screen, 12, 0));
    try std.testing.expectEqualStrings("1", cellText(&screen, 14, 0));
    try std.testing.expectEqualStrings("█", cellText(&screen, 7, 2));
    try std.testing.expectEqualStrings(" ", cellText(&screen, 8, 2));
    try std.testing.expectEqualStrings("5", cellText(&screen, 9, 2));
}

test "BarChart.draw: a fixed maximum leaves room, and partial cells use eighths" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 1, .cols = 6, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const chart: Chart = .{ .max = 8 };
    chart.draw(makeWin(&screen, 6, 1), &.{.{ .label = "", .value = 3 }}, catppuccin_mocha);
    // 3 of 8 on a 6-cell track is 2.25 cells: two whole, two eighths.
    try std.testing.expectEqualStrings("█", cellText(&screen, 1, 0));
    try std.testing.expectEqualStrings("▎", cellText(&screen, 2, 0));
    try std.testing.expectEqualStrings(" ", cellText(&screen, 3, 0));
}

test "BarChart.draw: negative, NaN and all-zero values draw empty bars" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 5, .cols = 8, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const chart: Chart = .{};
    chart.draw(makeWin(&screen, 8, 5), &.{
        .{ .label = "a", .value = -4 },
        .{ .label = "b", .value = std.math.nan(f32) },
        .{ .label = "c", .value = 0 },
    }, catppuccin_mocha);
    for (0..5) |row| {
        for (2..8) |col| try std.testing.expectEqualStrings(" ", cellText(&screen, @intCast(col), @intCast(row)));
    }
}

test "BarChart.draw: upright bars rise from above their labels" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 5, .cols = 8, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    const chart: Chart = .{ .orientation = .vertical, .bar_width = 2 };
    chart.draw(makeWin(&screen, 8, 5), &.{
        .{ .label = "A", .value = 4, .text = "4" },
        .{ .label = "B", .value = 2 },
    }, catppuccin_mocha);
    // Five rows: text on top, three of track, labels at the bottom.
    try std.testing.expectEqualStrings("4", cellText(&screen, 0, 0));
    try std.testing.expectEqualStrings("█", cellText(&screen, 1, 1));
    try std.testing.expectEqualStrings("█", cellText(&screen, 0, 3));
    try std.testing.expectEqualStrings("A", cellText(&screen, 0, 4));
    // Half of three rows is a row and a half, the half drawn as four
    // eighths in the second bar's column.
    try std.testing.expectEqualStrings("█", cellText(&screen, 3, 3));
    try std.testing.expectEqualStrings("▄", cellText(&screen, 3, 2));
    try std.testing.expectEqualStrings(" ", cellText(&screen, 3, 1));
    try std.testing.expectEqualStrings("B", cellText(&screen, 3, 4));
}
