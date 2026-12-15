//! Short-lived notices stacked in a corner of the screen.
//!
//! Some feedback matters for a moment and then gets in the way: a
//! saved file, a card played by the other side, a failed action. A
//! toast shows it without taking focus or asking for a key, and goes
//! away on its own so the user never has to dismiss a stream of them.
//!
//! Expiry runs on time the caller supplies rather than on counted
//! ticks. Ticks can be dropped when the app is busy, and a notice
//! tied to them would linger for as long as the app was slow; a
//! timestamp keeps every notice on screen for the time it promised.
//! Taking the time as an argument also keeps the widget free of any
//! clock, so tests can step time exactly.
//!
//! Message text is copied in, so the app can format it into a
//! scratch buffer that is reused straight away. Each notice has a
//! fixed amount of room and longer text is cut short: a notice is
//! read at a glance, and one that does not fit is better shown
//! somewhere the user can scroll.
//!
//! When the stack is full the oldest notice makes way for the new
//! one, since the newest event is the one the user is waiting on.
//! Notices stack upward from the bottom-right corner with the newest
//! at the bottom, nearest where the eye rests after typing. A click
//! on a notice dismisses it early.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByState = theme_mod.ByState;

/// What a notice is about. Each kind gets its own style so a failure
/// stands out from routine confirmations.
pub const Kind = enum { info, success, warning, failure };

/// Bytes of text each notice keeps.
pub const text_capacity = 96;

pub fn Toast(comptime C: type, comptime capacity: usize) type {
    return struct {
        /// How long a notice stays up. Three seconds is long enough
        /// to read a short line without the stack piling up.
        lifetime: std.Io.Duration = .fromSeconds(3),
        styles: ByState(Kind, Style(C)) = .init(.{
            .info = .{},
            .success = .{},
            .warning = .{},
            .failure = .{},
        }),

        /// Oldest first, so the newest is drawn nearest the corner.
        entries: [capacity]Entry = undefined,
        count: usize = 0,

        const Self = @This();

        const Entry = struct {
            kind: Kind,
            text: [text_capacity]u8,
            len: usize,
            deadline: std.Io.Timestamp,
            area: HitArea = .{},
        };

        /// Shows a notice from now until its lifetime runs out.
        pub fn show(self: *Self, kind: Kind, text: []const u8, now: std.Io.Timestamp) void {
            if (capacity == 0) return;
            if (self.count == capacity) self.removeAt(0);
            var entry: Entry = .{
                .kind = kind,
                .text = undefined,
                .len = utf8Prefix(text, text_capacity),
                .deadline = now.addDuration(self.lifetime),
            };
            @memcpy(entry.text[0..entry.len], text[0..entry.len]);
            self.entries[self.count] = entry;
            self.count += 1;
        }

        /// Drops notices whose time is up. Returns whether any went,
        /// so the caller only redraws when the screen changed.
        pub fn expire(self: *Self, now: std.Io.Timestamp) bool {
            const before = self.count;
            var i: usize = 0;
            while (i < self.count) {
                if (self.entries[i].deadline.nanoseconds <= now.nanoseconds) {
                    self.removeAt(i);
                } else {
                    i += 1;
                }
            }
            return self.count != before;
        }

        pub fn clear(self: *Self) void {
            self.count = 0;
        }

        /// Dismisses the notice under a left press. Returns whether
        /// one was hit, so the click does not also reach whatever the
        /// notice was covering.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            if (mouse.button != .left or mouse.type != .press) return false;
            for (self.entries[0..self.count], 0..) |entry, i| {
                if (entry.area.hit(mouse) != null) {
                    self.removeAt(i);
                    return true;
                }
            }
            return false;
        }

        /// Paints the stack over the window's bottom-right corner,
        /// one row per notice, as many as fit.
        pub fn draw(self: *Self, win: vaxis.Window, theme: Theme(C)) void {
            for (self.entries[0..self.count]) |*entry| entry.area = .{};
            // One cell of margin on the right and bottom keeps the
            // stack off the window edge, where it would read as part
            // of the frame.
            if (win.width < 3 or win.height < 2) return;
            const max_width = win.width - 1;
            var row: u16 = win.height - 1;

            var i = self.count;
            while (i > 0 and row > 0) {
                i -= 1;
                row -= 1;
                const entry = &self.entries[i];
                const text = entry.text[0..entry.len];
                // A space each side lets the coloured band read as a
                // box rather than highlighted text.
                const width: u16 = @intCast(@min(@as(usize, win.gwidth(text)) + 2, max_width));
                const cell = win.child(.{
                    .x_off = max_width - width,
                    .y_off = row,
                    .width = width,
                    .height = 1,
                });
                const style = theme.resolve(self.styles.pick(entry.kind));
                cell.fill(.{ .char = .{ .grapheme = " ", .width = 1 }, .style = style });
                _ = cell.print(&.{.{ .text = text, .style = style }}, .{
                    .wrap = .none,
                    .col_offset = 1,
                });
                entry.area = HitArea.of(cell);
            }
        }

        fn removeAt(self: *Self, i: usize) void {
            std.mem.copyForwards(Entry, self.entries[i .. self.count - 1], self.entries[i + 1 .. self.count]);
            self.count -= 1;
        }
    };
}

/// The longest prefix of the text that fits the limit without ending
/// inside a multi-byte character, which would render as garbage.
fn utf8Prefix(text: []const u8, limit: usize) usize {
    if (text.len <= limit) return text.len;
    var end = limit;
    // Continuation bytes have the top two bits set to 10; back up to
    // the lead byte of the character the cut fell in.
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return end;
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;
const Notices = Toast(Color, 3);

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn at(seconds: i64) std.Io.Timestamp {
    return .fromNanoseconds(@as(i96, seconds) * std.time.ns_per_s);
}

fn textOf(t: *const Notices, i: usize) []const u8 {
    return t.entries[i].text[0..t.entries[i].len];
}

fn rowText(screen: *vaxis.Screen, buf: []u8, row: u16, width: u16) []const u8 {
    for (0..width) |col| buf[col] = screen.readCell(@intCast(col), row).?.char.grapheme[0];
    return buf[0..width];
}

test "Toast.expire: notices leave once their lifetime has passed" {
    var t: Notices = .{};
    t.show(.info, "saved", at(0));
    t.show(.info, "loaded", at(2));
    try std.testing.expect(!t.expire(at(2)));
    try std.testing.expectEqual(@as(usize, 2), t.count);
    try std.testing.expect(t.expire(at(3)));
    try std.testing.expectEqual(@as(usize, 1), t.count);
    try std.testing.expectEqualStrings("loaded", textOf(&t, 0));
    try std.testing.expect(t.expire(at(5)));
    try std.testing.expectEqual(@as(usize, 0), t.count);
}

test "Toast.show: a full stack drops its oldest notice" {
    var t: Notices = .{};
    t.show(.info, "a", at(0));
    t.show(.info, "b", at(0));
    t.show(.info, "c", at(0));
    t.show(.failure, "d", at(0));
    try std.testing.expectEqual(@as(usize, 3), t.count);
    try std.testing.expectEqualStrings("b", textOf(&t, 0));
    try std.testing.expectEqualStrings("d", textOf(&t, 2));
    try std.testing.expectEqual(Kind.failure, t.entries[2].kind);
}

test "Toast.show: text is copied, so the caller's buffer can be reused" {
    var t: Notices = .{};
    var buf = "first".*;
    t.show(.info, &buf, at(0));
    @memcpy(&buf, "xxxxx");
    try std.testing.expectEqualStrings("first", textOf(&t, 0));
}

test "utf8Prefix: a cut never lands inside a character" {
    try std.testing.expectEqual(@as(usize, 3), utf8Prefix("abc", 8));
    try std.testing.expectEqual(@as(usize, 2), utf8Prefix("abcd", 2));
    // "aé" is a, then a two-byte character; a two-byte limit would
    // split it, so only the "a" is kept.
    try std.testing.expectEqual(@as(usize, 1), utf8Prefix("a\xc3\xa9", 2));
}

test "Toast.draw: notices stack up from the bottom-right, newest lowest" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 4, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var t: Notices = .{};
    t.show(.info, "old", at(0));
    t.show(.info, "new", at(0));
    t.draw(makeWin(&screen, 10, 4), catppuccin_mocha);
    var buf: [10]u8 = undefined;
    try std.testing.expectEqualStrings("     old  ", rowText(&screen, &buf, 1, 10));
    try std.testing.expectEqualStrings("     new  ", rowText(&screen, &buf, 2, 10));
    try std.testing.expectEqualStrings("          ", rowText(&screen, &buf, 3, 10));
}

test "Toast.draw: each kind uses its own style across the padded band" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var t: Notices = .{ .styles = .init(.{
        .info = .{},
        .success = .{},
        .warning = .{},
        .failure = .{ .bg = .color_1 },
    }) };
    t.show(.failure, "no", at(0));
    t.draw(makeWin(&screen, 10, 3), catppuccin_mocha);
    const red = catppuccin_mocha.colors.get(.color_1);
    try std.testing.expectEqual(red, screen.readCell(5, 1).?.style.bg);
    try std.testing.expectEqual(red, screen.readCell(8, 1).?.style.bg);
    try std.testing.expect(!std.meta.eql(red, screen.readCell(4, 1).?.style.bg));
}

test "Toast.draw: only as many notices as fit are shown, the newest first" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var t: Notices = .{};
    t.show(.info, "a", at(0));
    t.show(.info, "b", at(0));
    t.draw(makeWin(&screen, 8, 2), catppuccin_mocha);
    try std.testing.expectEqualStrings("b", screen.readCell(5, 0).?.char.grapheme);
    try std.testing.expectEqual(@as(u16, 0), t.entries[0].area.width);
}

test "Toast.draw: long text is clipped to the window" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 6, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var t: Notices = .{};
    t.show(.info, "a long notice", at(0));
    t.draw(makeWin(&screen, 6, 2), catppuccin_mocha);
    try std.testing.expectEqual(@as(u16, 5), t.entries[0].area.width);
    try std.testing.expectEqualStrings("a", screen.readCell(1, 0).?.char.grapheme);
}

test "Toast.handleMouse: a click on a notice dismisses just that one" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 4, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var t: Notices = .{};
    t.show(.info, "old", at(0));
    t.show(.info, "new", at(0));
    t.draw(makeWin(&screen, 10, 4), catppuccin_mocha);
    const click: vaxis.Mouse = .{ .col = 6, .row = 1, .button = .left, .mods = .{}, .type = .press };
    try std.testing.expect(t.handleMouse(click));
    try std.testing.expectEqual(@as(usize, 1), t.count);
    try std.testing.expectEqualStrings("new", textOf(&t, 0));
    var miss = click;
    miss.col = 0;
    try std.testing.expect(!t.handleMouse(miss));
}
