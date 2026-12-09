//! Horizontal tab strip for switching between views.
//!
//! Tab(C) renders a row of labels — one per available view —
//! highlighting the active one. The widget carries the active index
//! as state, and `handleKey` advances or retreats it on number keys
//! and arrow keys. Apps drive content selection off
//! `tab.active`: typical use is a switch inside `draw` that fans
//! out to a per-view render function.
//!
//! Visual identity:
//!
//!   ` Tab 0   Tab 1   Tab 2 `
//!     ▔▔▔▔▔▔                   ← underline on row 1 below active
//!
//! Labels are padded with a single space on each side so adjacent
//! tabs read as distinct strips. On a 1-row window only the strip
//! itself renders; with 2+ rows the active tab gets an upper-one-
//! eighth block (`▔`) underline on the row below in the active
//! style, so the strip reads correctly even when the text style
//! difference alone isn't distinctive (NO_COLOR, monochrome
//! terminal).
//!
//! `handleMouse` switches to the tab whose label was clicked. draw
//! records the strip's screen area for it, which is why draw takes
//! `*Self` even though rendering itself reads nothing back.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;

pub fn Tab(comptime C: type) type {
    return struct {
        /// Tab labels rendered left-to-right. Slice memory is
        /// borrowed; the caller keeps it alive for the tab's
        /// lifetime. File-scope const literals are the typical shape.
        labels:         []const []const u8,
        /// Index of the currently active tab. `handleKey` mutates
        /// this; consumers read it to decide which view to render.
        active:         usize = 0,
        /// Style applied to the active tab's cells.
        active_style:   Style(C) = .{},
        /// Style applied to inactive tabs and inter-tab gaps.
        inactive_style: Style(C) = .{},
        /// Screen region of the last draw, for handleMouse. Written
        /// by `draw`; apps don't set it.
        area:           HitArea = .{},

        const Self = @This();

        /// Switch to the tab whose label was left-clicked. A label's
        /// hit span is its padded strip (`" label "`), matching the
        /// cells draw paints in the label's style and the underline
        /// beneath them; presses on the gap between labels, past the
        /// last label, or on the underline row miss. Returns true
        /// when a label was clicked, including the already-active one.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            if (mouse.button != .left or mouse.type != .press) return false;
            const at = self.area.hit(mouse) orelse return false;
            if (at.row != 0) return false;
            // Walk the same geometry draw lays down: one pad column,
            // the label, one pad column, then a one-column gap.
            var x: usize = 0;
            for (self.labels, 0..) |label, i| {
                const end = x + label.len + 2;
                if (at.col >= x and at.col < end) {
                    self.active = i;
                    return true;
                }
                x = end + 1;
            }
            return false;
        }

        /// Move the active tab in response to a keypress. Recognised
        /// keys are number keys `1`-`9` (jump to that tab index),
        /// `l` / right arrow (next, wraps), and `h` / left arrow
        /// (previous, wraps). All other keys are ignored — the
        /// caller routes them elsewhere.
        ///
        /// Calls outside the registered tab range are silently
        /// clamped; `9` on a two-tab strip leaves the selection
        /// alone instead of moving it to an out-of-range index.
        pub fn handleKey(self: *Self, key: vaxis.Key) void {
            if (self.labels.len == 0) return;

            // Number keys 1..9 jump to that index. Use key.matches so
            // Ctrl-1 / Alt-1 don't also fire — bare codepoint
            // comparison ignores modifiers.
            var digit: u21 = '1';
            while (digit <= '9') : (digit += 1) {
                if (key.matches(digit, .{})) {
                    const idx: usize = @intCast(digit - '1');
                    if (idx < self.labels.len) self.active = idx;
                    return;
                }
            }

            const is_next = key.matches('l', .{}) or key.matches(vaxis.Key.right, .{});
            const is_prev = key.matches('h', .{}) or key.matches(vaxis.Key.left, .{});
            if (is_next) {
                self.active = (self.active + 1) % self.labels.len;
            } else if (is_prev) {
                self.active = if (self.active == 0) self.labels.len - 1 else self.active - 1;
            }
        }

        /// Render the tab strip on row 0 of `win`. Labels render one
        /// column per byte (ASCII); debug builds assert each byte is
        /// < 0x80, matching the lifetime/encoding contract the other
        /// label-rendering widgets carry.
        pub fn draw(self: *Self, win: vaxis.Window, theme: Theme(C)) void {
            self.area = HitArea.of(win);
            if (win.width == 0 or win.height == 0) return;
            if (self.labels.len == 0) return;

            const active_resolved = theme.resolve(self.active_style);
            const inactive_resolved = theme.resolve(self.inactive_style);

            // Record the active tab's x-range during the strip pass so
            // the underline pass doesn't have to re-walk the labels.
            var active_x_start: u16 = 0;
            var active_x_end:   u16 = 0;

            var x: u16 = 0;
            for (self.labels, 0..) |label, i| {
                if (std.debug.runtime_safety) {
                    for (label) |b| std.debug.assert(b < 0x80);
                }
                const style = if (i == self.active) active_resolved else inactive_resolved;
                if (i == self.active) active_x_start = x;

                if (x >= win.width) break;
                win.writeCell(x, 0, .{
                    .char  = .{ .grapheme = " ", .width = 1 },
                    .style = style,
                });
                x += 1;

                var li: usize = 0;
                while (li < label.len and x < win.width) : (li += 1) {
                    win.writeCell(x, 0, .{
                        .char  = .{ .grapheme = label[li .. li + 1], .width = 1 },
                        .style = style,
                    });
                    x += 1;
                }

                if (x < win.width) {
                    win.writeCell(x, 0, .{
                        .char  = .{ .grapheme = " ", .width = 1 },
                        .style = style,
                    });
                    x += 1;
                }

                if (i == self.active) active_x_end = x;

                // Inter-tab gap (one space, inactive style) — only
                // between tabs, not after the last one.
                if (i + 1 < self.labels.len and x < win.width) {
                    win.writeCell(x, 0, .{
                        .char  = .{ .grapheme = " ", .width = 1 },
                        .style = inactive_resolved,
                    });
                    x += 1;
                }
            }

            // Active-tab underline on row 1. The `▔` glyph fills the
            // top 1/8 of its cell, so on row 1 it sits visually
            // immediately below the row-0 label and reads as an
            // attached underline.
            if (win.height >= 2 and active_x_end > active_x_start) {
                var col: u16 = active_x_start;
                while (col < active_x_end) : (col += 1) {
                    win.writeCell(col, 1, .{
                        .char  = .{ .grapheme = "▔", .width = 1 },
                        .style = active_resolved,
                    });
                }
            }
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

test "Tab.draw: labels render left-to-right with single-space padding" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 20, 1);
    const labels = [_][]const u8{ "Demo", "Dash" };
    var t: Tab(Color) = .{ .labels = &labels };
    t.draw(win, catppuccin_mocha);
    // " Demo " " Dash " — each label is padded by 1 space, gap of 1
    // between tabs.
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("D", screen.readCell(1, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("e", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("m", screen.readCell(3, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("o", screen.readCell(4, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(5, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(6, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(7, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("D", screen.readCell(8, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("a", screen.readCell(9, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("s", screen.readCell(10, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("h", screen.readCell(11, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(12, 0).?.char.grapheme);
}

test "Tab.draw: active tab uses active_style" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 20, 1);
    const labels = [_][]const u8{ "A", "B" };
    var t: Tab(Color) = .{
        .labels         = &labels,
        .active         = 1,
        .active_style   = .{ .fg = .color_4, .text = .{ .bold = true } },
        .inactive_style = .{ .fg = .color_8 },
    };
    t.draw(win, catppuccin_mocha);
    const active_fg   = catppuccin_mocha.colors.get(.color_4);
    const inactive_fg = catppuccin_mocha.colors.get(.color_8);
    // " A " " B " — A is at cols 0-2, B is at cols 4-6.
    try std.testing.expectEqual(inactive_fg, screen.readCell(0, 0).?.style.fg);
    try std.testing.expectEqual(inactive_fg, screen.readCell(1, 0).?.style.fg);
    try std.testing.expectEqual(active_fg,   screen.readCell(4, 0).?.style.fg);
    try std.testing.expectEqual(active_fg,   screen.readCell(5, 0).?.style.fg);
    try std.testing.expectEqual(active_fg,   screen.readCell(6, 0).?.style.fg);
}

test "Tab.draw: labels exceeding width truncate at the right edge" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 6, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 6, 1);
    const labels = [_][]const u8{ "Long", "Tail" };
    var t: Tab(Color) = .{ .labels = &labels };
    t.draw(win, catppuccin_mocha);
    // " Long " fits in 6 cols; "Tail" doesn't fit at all.
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("L", screen.readCell(1, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("o", screen.readCell(2, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("n", screen.readCell(3, 0).?.char.grapheme);
    try std.testing.expectEqualStrings("g", screen.readCell(4, 0).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(5, 0).?.char.grapheme);
}

test "Tab.draw: zero labels is a safe no-op" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 4, 1);
    var t: Tab(Color) = .{ .labels = &.{} };
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 0).?.char.grapheme);
}

test "Tab.draw: zero-width window does not panic" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 4, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 0, 1);
    const labels = [_][]const u8{"X"};
    var t: Tab(Color) = .{ .labels = &labels };
    t.draw(win, catppuccin_mocha);
    try std.testing.expectEqualStrings(" ", screen.readCell(0, 0).?.char.grapheme);
}

test "Tab.draw: active tab gets a ▔ underline on row 1" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 16, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 16, 2);
    const labels = [_][]const u8{ "Demo", "Dash" };
    var t: Tab(Color) = .{ .labels = &labels, .active = 1 };
    t.draw(win, catppuccin_mocha);
    // "Demo" tab is at cols 0-5 (padding+text+padding), gap at 6,
    // "Dash" tab is at cols 7-12. Active = 1 → underline at 7-12.
    try std.testing.expectEqualStrings(" ", screen.readCell(6, 1).?.char.grapheme);
    try std.testing.expectEqualStrings("▔", screen.readCell(7, 1).?.char.grapheme);
    try std.testing.expectEqualStrings("▔", screen.readCell(8, 1).?.char.grapheme);
    try std.testing.expectEqualStrings("▔", screen.readCell(12, 1).?.char.grapheme);
    try std.testing.expectEqualStrings(" ", screen.readCell(13, 1).?.char.grapheme);
}

test "Tab.draw: 1-row window skips the underline silently" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 8, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 8, 1);
    const labels = [_][]const u8{"X"};
    var t: Tab(Color) = .{ .labels = &labels };
    t.draw(win, catppuccin_mocha);
    // Just the strip on row 0; nothing on row 1 because the window
    // is only 1 row tall.
    try std.testing.expectEqualStrings("X", screen.readCell(1, 0).?.char.grapheme);
}

test "Tab.draw: underline carries active_style fg" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 6, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 6, 2);
    const labels = [_][]const u8{"X"};
    var t: Tab(Color) = .{
        .labels       = &labels,
        .active_style = .{ .fg = .color_4 },
    };
    t.draw(win, catppuccin_mocha);
    const want_fg = catppuccin_mocha.colors.get(.color_4);
    try std.testing.expectEqual(want_fg, screen.readCell(0, 1).?.style.fg);
    try std.testing.expectEqual(want_fg, screen.readCell(2, 1).?.style.fg);
}

test "Tab.handleKey: number key jumps to that tab index" {
    const labels = [_][]const u8{ "A", "B", "C" };
    var t: Tab(Color) = .{ .labels = &labels };
    const k3: vaxis.Key = .{ .codepoint = '3' };
    t.handleKey(k3);
    try std.testing.expectEqual(@as(usize, 2), t.active);
    const k1: vaxis.Key = .{ .codepoint = '1' };
    t.handleKey(k1);
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab.handleKey: number key past the last tab is a no-op" {
    const labels = [_][]const u8{ "A", "B" };
    var t: Tab(Color) = .{ .labels = &labels, .active = 1 };
    const k9: vaxis.Key = .{ .codepoint = '9' };
    t.handleKey(k9);
    try std.testing.expectEqual(@as(usize, 1), t.active);
}

test "Tab.handleKey: l / right arrow advance the active tab" {
    const labels = [_][]const u8{ "A", "B", "C" };
    var t: Tab(Color) = .{ .labels = &labels };
    const l: vaxis.Key = .{ .codepoint = 'l' };
    t.handleKey(l);
    try std.testing.expectEqual(@as(usize, 1), t.active);
    const right: vaxis.Key = .{ .codepoint = vaxis.Key.right };
    t.handleKey(right);
    try std.testing.expectEqual(@as(usize, 2), t.active);
}

test "Tab.handleKey: h / left arrow retreat the active tab" {
    const labels = [_][]const u8{ "A", "B", "C" };
    var t: Tab(Color) = .{ .labels = &labels, .active = 2 };
    const h: vaxis.Key = .{ .codepoint = 'h' };
    t.handleKey(h);
    try std.testing.expectEqual(@as(usize, 1), t.active);
    const left: vaxis.Key = .{ .codepoint = vaxis.Key.left };
    t.handleKey(left);
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab.handleKey: prev / next wrap at the edges" {
    const labels = [_][]const u8{ "A", "B" };
    var t: Tab(Color) = .{ .labels = &labels };
    const h: vaxis.Key = .{ .codepoint = 'h' };
    t.handleKey(h);
    try std.testing.expectEqual(@as(usize, 1), t.active);
    const l: vaxis.Key = .{ .codepoint = 'l' };
    t.handleKey(l);
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab.handleKey: number key with modifier is ignored" {
    const labels = [_][]const u8{ "A", "B", "C" };
    var t: Tab(Color) = .{ .labels = &labels };
    // Ctrl-2 should NOT jump to tab index 1 — number-key branch must
    // check modifiers so terminal shortcuts don't accidentally
    // trigger tab switches.
    const ctrl_2: vaxis.Key = .{ .codepoint = '2', .mods = .{ .ctrl = true } };
    t.handleKey(ctrl_2);
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab.handleKey: unrecognised key is a no-op" {
    const labels = [_][]const u8{ "A", "B" };
    var t: Tab(Color) = .{ .labels = &labels, .active = 0 };
    const j: vaxis.Key = .{ .codepoint = 'j' };
    t.handleKey(j);
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab.handleKey: empty labels are a safe no-op" {
    var t: Tab(Color) = .{ .labels = &.{} };
    const k1: vaxis.Key = .{ .codepoint = '1' };
    t.handleKey(k1);
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab(C): works with a user-defined color enum" {
    const AppColor = enum { accent, dim };
    const app_theme: Theme(AppColor) = .{
        .colors = std.EnumArray(AppColor, vaxis.Color).init(.{
            .accent = .{ .index = 4 },
            .dim    = .{ .index = 8 },
        }),
    };
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 1, .cols = 10, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const win = makeWin(&screen, 10, 1);
    const labels = [_][]const u8{"X"};
    var t: Tab(AppColor) = .{
        .labels       = &labels,
        .active_style = .{ .fg = .accent },
    };
    t.draw(win, app_theme);
    const want_fg: vaxis.Color = .{ .index = 4 };
    try std.testing.expectEqual(want_fg, screen.readCell(0, 0).?.style.fg);
}

fn click(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

test "Tab.handleMouse: clicking a label, padding included, activates it" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 3, .cols = 30, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const labels = [_][]const u8{ "Demo", "Dash", "Log" };
    var t: Tab(Color) = .{ .labels = &labels };
    // Strip drawn on screen row 1, starting at column 2:
    // " Demo " at cols 2-7, gap at 8, " Dash " at 9-14, gap 15, " Log " 16-20.
    t.draw(makeWin(&screen, 30, 3).child(.{ .x_off = 2, .y_off = 1, .height = 2 }), catppuccin_mocha);
    try std.testing.expect(t.handleMouse(click(9, 1)));
    try std.testing.expectEqual(@as(usize, 1), t.active);
    try std.testing.expect(t.handleMouse(click(20, 1)));
    try std.testing.expectEqual(@as(usize, 2), t.active);
    try std.testing.expect(t.handleMouse(click(2, 1)));
    try std.testing.expectEqual(@as(usize, 0), t.active);
    // Clicking the already-active tab still reports a hit.
    try std.testing.expect(t.handleMouse(click(5, 1)));
    try std.testing.expectEqual(@as(usize, 0), t.active);
}

test "Tab.handleMouse: gaps, trailing space, the underline row and other buttons miss" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 2, .cols = 30, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    const labels = [_][]const u8{ "A", "B" };
    var t: Tab(Color) = .{ .labels = &labels, .active = 1 };
    // " A " at 0-2, gap at 3, " B " at 4-6.
    t.draw(makeWin(&screen, 30, 2), catppuccin_mocha);
    try std.testing.expect(!t.handleMouse(click(3, 0)));
    try std.testing.expect(!t.handleMouse(click(7, 0)));
    try std.testing.expect(!t.handleMouse(click(1, 1)));
    var right = click(1, 0);
    right.button = .right;
    try std.testing.expect(!t.handleMouse(right));
    try std.testing.expectEqual(@as(usize, 1), t.active);
}
