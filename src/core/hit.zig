//! Mouse hit-testing against where something was last drawn.
//!
//! `update` never receives a window — that's what keeps rendering
//! out of it — so by the time a mouse event reaches a widget's
//! handler, the geometry it was drawn with is gone. Widgets that
//! respond to the mouse keep a `HitArea` field and refresh it from
//! the window at the top of every `draw`; the mouse handler then
//! asks the area whether, and where, the pointer landed.
//!
//! The area stores plain absolute coordinates, not a copy of the
//! `vaxis.Window`, so it carries no pointer into the screen and is
//! safe to keep on long-lived state. A default-initialised area has
//! zero size and never reports a hit, which is the right answer for
//! a widget that hasn't been drawn yet.

const std = @import("std");
const vaxis = @import("vaxis");

pub const HitArea = struct {
    /// Absolute screen column / row of the area's top-left cell.
    /// Signed because vaxis windows may start off-screen.
    x: i17 = 0,
    y: i17 = 0,
    width:  u16 = 0,
    height: u16 = 0,

    /// A mouse position relative to the area's top-left cell.
    pub const Point = struct { col: u16, row: u16 };

    /// The screen region `win` covers.
    pub fn of(win: vaxis.Window) HitArea {
        return .{ .x = win.x_off, .y = win.y_off, .width = win.width, .height = win.height };
    }

    /// The pointer's position inside the area, or null when it
    /// landed outside (or the area is empty).
    pub fn hit(self: HitArea, mouse: vaxis.Mouse) ?Point {
        const col = @as(i32, mouse.col) - self.x;
        const row = @as(i32, mouse.row) - self.y;
        if (col < 0 or row < 0 or col >= self.width or row >= self.height) return null;
        return .{ .col = @intCast(col), .row = @intCast(row) };
    }
};

// --- tests -------------------------------------------------------------------

fn press(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

test "HitArea.hit: translates a point inside the area to local coordinates" {
    const a: HitArea = .{ .x = 10, .y = 4, .width = 5, .height = 3 };
    const p = a.hit(press(12, 6)).?;
    try std.testing.expectEqual(@as(u16, 2), p.col);
    try std.testing.expectEqual(@as(u16, 2), p.row);
}

test "HitArea.hit: the top-left cell is inside, the cell past each edge is not" {
    const a: HitArea = .{ .x = 10, .y = 4, .width = 5, .height = 3 };
    try std.testing.expect(a.hit(press(10, 4)) != null);
    try std.testing.expect(a.hit(press(14, 6)) != null);
    try std.testing.expect(a.hit(press(15, 4)) == null);
    try std.testing.expect(a.hit(press(10, 7)) == null);
    try std.testing.expect(a.hit(press(9, 4)) == null);
    try std.testing.expect(a.hit(press(10, 3)) == null);
}

test "HitArea.hit: default area never hits" {
    const a: HitArea = .{};
    try std.testing.expect(a.hit(press(0, 0)) == null);
}

test "HitArea.hit: area starting off-screen hits only its visible part" {
    const a: HitArea = .{ .x = -3, .y = 0, .width = 5, .height = 1 };
    const p = a.hit(press(0, 0)).?;
    try std.testing.expectEqual(@as(u16, 3), p.col);
    try std.testing.expect(a.hit(press(2, 0)) == null);
}

test "HitArea.of: captures a window's absolute geometry" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 10, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const root: vaxis.Window = .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = 20, .height = 10, .screen = &screen,
    };
    const child = root.child(.{ .x_off = 3, .y_off = 2, .width = 6, .height = 4 });
    const a = HitArea.of(child);
    try std.testing.expectEqual(@as(i17, 3), a.x);
    try std.testing.expectEqual(@as(i17, 2), a.y);
    try std.testing.expectEqual(@as(u16, 6), a.width);
    try std.testing.expectEqual(@as(u16, 4), a.height);
}
