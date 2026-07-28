//! Cell-painting helpers shared across widgets.
//!
//! vaxis exposes `Window.fill(cell)` for a whole window and
//! `Window.writeCell(x, y, cell)` for a single cell — nothing at
//! the row granularity widgets keep re-implementing when they need
//! to paint a bg-only strip (banded headers, zebra rows,
//! backdrop dims, selected-row highlights). This module carries
//! that missing shape.
//!
//! Kept in `core/` rather than `widgets/` because it's cross-widget
//! infrastructure: `Table`, `Popup`, and any future widget with
//! a horizontal band need it and shouldn't have to import each
//! other to get it.

const std = @import("std");
const vaxis = @import("vaxis");

/// Paint every cell of row `y` in `win` with `style` (a space
/// grapheme carrying the resolved cell style). No-op if `y` is
/// outside the window's height or the window has zero width.
///
/// Callers pre-resolve the `vaxis.Cell.Style` — this helper deals
/// in concrete render styles so it doesn't have to know about
/// `Style(C)` / `Theme(C)` generic parameters.
pub fn fillRow(win: vaxis.Window, y: u16, style: vaxis.Cell.Style) void {
    if (y >= win.height or win.width == 0) return;
    var col: u16 = 0;
    while (col < win.width) : (col += 1) {
        win.writeCell(col, y, .{
            .char  = .{ .grapheme = " ", .width = 1 },
            .style = style,
        });
    }
}

// --- tests -------------------------------------------------------------------

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

test "fillRow: paints spaces with the given style across a row" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 5, 3);
    const style: vaxis.Cell.Style = .{ .fg = .{ .index = 4 }, .bg = .{ .index = 0 } };
    fillRow(win, 1, style);
    // Row 1 painted with the style; rows 0 and 2 untouched.
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 1).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(4, 1).?.char.grapheme);
    try std.testing.expectEqual(@as(vaxis.Color, .{ .index = 4 }), screen.readCell(0, 1).?.style.fg);
    try std.testing.expectEqual(@as(vaxis.Color, .{ .index = 0 }), screen.readCell(2, 1).?.style.bg);
}

test "fillRow: y past window height is a safe no-op" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 4, 2);
    fillRow(win, 99, .{ .bg = .{ .index = 3 } });
    // No panic; nothing to assert beyond "no crash".
    try std.testing.expect(true);
}

test "fillRow: zero-width window is a safe no-op" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 5, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 0, 3);
    fillRow(win, 0, .{});
    try std.testing.expect(true);
}
