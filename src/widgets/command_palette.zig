//! Searchable command list in a modal popup.
//!
//! As an app grows, more of its actions sit behind key bindings
//! nobody remembers. A palette lets the user type a few letters of
//! an action's name and pick it from what matches, so every action
//! stays reachable without a menu tree. It is built from the popup,
//! single-line input and list widgets rather than drawing its own,
//! so it looks and behaves like any other popup the app shows.
//!
//! Commands are labels passed in on every call, not stored, so the
//! set can depend on what is possible right now: a game only offers
//! the moves that are legal this turn. The palette reports a choice
//! as an index into that slice, leaving what the command does to the
//! app.
//!
//! A command matches when the typed letters appear in its label in
//! order, ignoring case, so "sv" finds "Save view". Matches keep the
//! order the app gave them in rather than being ranked, so a command
//! sits in a predictable place the user can learn.
//!
//! While open the palette is modal: it takes every key and every
//! mouse event, so nothing behind it reacts to input aimed at it. A
//! click outside dismisses it, the way clicking away from a menu
//! does.
//!
//! The list of matches is kept in a fixed array sized at compile
//! time, so filtering never allocates; that size bounds how many
//! commands the palette can be given.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const Popup = @import("popup.zig").Popup;
const TextInput = @import("text_input.zig").TextInput;
const List = @import("list.zig").List;

/// What a key or mouse event did, so the caller knows whether to act
/// on a choice, stop routing the event, or pass it on.
pub const Outcome = union(enum) {
    /// The palette was closed and did not look at the event.
    ignored,
    /// The palette took the event; nothing further to do.
    handled,
    /// The user picked the command at this index of the given labels.
    /// The palette has closed itself.
    chosen: usize,
    /// The user backed out. The palette has closed itself.
    dismissed,
};

pub fn CommandPalette(comptime C: type, comptime capacity: usize) type {
    return struct {
        /// Frame, size and title of the palette. Configured by the
        /// app; opening and closing go through the palette so the
        /// query and selection are reset together.
        popup: Popup(C) = .{},
        /// The query line. Its styles and placeholder are the app's
        /// to set. A query only has to tell labels apart, so it never
        /// needs to be longer than a label; a fixed size covers that
        /// without asking every app to choose one.
        input: TextInput(C, 64) = .{},
        /// The match list. Its selection styles are the app's to set.
        list: List(C) = .{},
        /// Shown in place of the list when nothing matches, so an
        /// empty result reads as an answer rather than a fault.
        empty_text: []const u8 = "No matching commands",
        empty_style: Style(C) = .{},

        /// Index into the caller's labels for each current match.
        match_index: [capacity]usize = undefined,
        /// The labels of the current matches, in the form the list
        /// draws from.
        match_label: [capacity][]const u8 = undefined,
        match_count: usize = 0,
        /// Region of the popup body at the last draw. A click outside
        /// it dismisses the palette.
        area: HitArea = .{},

        const Self = @This();

        pub fn isOpen(self: *const Self) bool {
            return self.popup.is_open;
        }

        /// Shows the palette with an empty query and the first
        /// command selected, whatever was typed the last time.
        pub fn open(self: *Self) void {
            self.popup.open();
            self.input.clear();
            self.list.selected = 0;
            self.list.scroll = 0;
        }

        pub fn close(self: *Self) void {
            self.popup.close();
            self.area = .{};
        }

        /// Routes a key while the palette is open. Up and Down move
        /// through the matches, Enter picks one, Escape backs out and
        /// everything else edits the query.
        pub fn handleKey(self: *Self, key: vaxis.Key, commands: []const []const u8) Outcome {
            if (!self.isOpen()) return .ignored;
            // The labels may have changed since the last frame, and
            // the selection has to refer to what is offered now.
            self.refilter(commands);

            if (key.matches(vaxis.Key.escape, .{})) {
                self.close();
                return .dismissed;
            }
            if (key.matches(vaxis.Key.enter, .{})) return self.choose(self.list.selected);
            if (key.matches(vaxis.Key.up, .{})) {
                self.list.moveUp();
            } else if (key.matches(vaxis.Key.down, .{})) {
                self.list.moveDown(self.match_count);
            } else {
                const before = self.input.value().len;
                self.input.handleKey(key);
                // A changed query is a new search, so the selection
                // goes back to the best place to start: the top.
                if (self.input.value().len != before) {
                    self.refilter(commands);
                    self.list.selected = 0;
                    self.list.scroll = 0;
                }
            }
            return .handled;
        }

        /// Routes a mouse event while the palette is open. A click on
        /// a match picks it, the wheel scrolls, and a click outside
        /// the palette backs out.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse, commands: []const []const u8) Outcome {
            if (!self.isOpen()) return .ignored;
            self.refilter(commands);

            if (self.list.area.hit(mouse)) |at| {
                const is_click = mouse.button == .left and mouse.type == .press;
                if (is_click) return self.choose(self.list.scroll + at.row);
                _ = self.list.handleMouse(mouse, self.match_count);
                return .handled;
            }
            const is_press = mouse.type == .press and mouse.button != .wheel_up and
                mouse.button != .wheel_down;
            if (is_press and self.area.hit(mouse) == null) {
                self.close();
                return .dismissed;
            }
            return .handled;
        }

        /// Draws the palette over the window when open: the query on
        /// the first row of the popup body and the matches below it.
        pub fn draw(self: *Self, win: vaxis.Window, commands: []const []const u8, theme: Theme(C)) void {
            if (self.isOpen()) self.refilter(commands);
            const body = self.popup.draw(win, theme) orelse {
                self.area = .{};
                self.list.area = .{};
                return;
            };
            self.area = HitArea.of(body);
            if (body.height == 0) return;

            self.input.draw(body.child(.{ .height = 1 }), theme);
            if (body.height < 2) {
                self.list.area = .{};
                return;
            }
            const rows = body.child(.{ .y_off = 1, .height = body.height - 1 });
            if (self.match_count == 0) {
                self.list.area = .{};
                _ = rows.print(&.{.{
                    .text = self.empty_text,
                    .style = theme.resolve(self.empty_style),
                }}, .{ .wrap = .none });
                return;
            }
            self.list.draw(rows, self.match_label[0..self.match_count], true, theme);
        }

        fn choose(self: *Self, row: usize) Outcome {
            if (row >= self.match_count) return .handled;
            const index = self.match_index[row];
            self.close();
            return .{ .chosen = index };
        }

        fn refilter(self: *Self, commands: []const []const u8) void {
            // Overfilling is a caller bug worth trapping in debug
            // builds; release builds drop the excess rather than
            // writing past the match arrays.
            std.debug.assert(commands.len <= capacity);
            const offered = commands[0..@min(commands.len, capacity)];
            const query = self.input.value();
            self.match_count = 0;
            for (offered, 0..) |label, i| {
                if (!matchesQuery(label, query)) continue;
                self.match_index[self.match_count] = i;
                self.match_label[self.match_count] = label;
                self.match_count += 1;
            }
            self.list.setCount(self.match_count);
        }
    };
}

/// Whether every query letter appears in the label in order, ignoring
/// ASCII case. An empty query matches everything, so an untouched
/// palette lists every command.
fn matchesQuery(label: []const u8, query: []const u8) bool {
    var at: usize = 0;
    for (query) |q| {
        const want = std.ascii.toLower(q);
        while (at < label.len and std.ascii.toLower(label[at]) != want) at += 1;
        if (at == label.len) return false;
        at += 1;
    }
    return true;
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;
const Palette = CommandPalette(Color, 8);

const sample = [_][]const u8{ "Save view", "Load game", "Surrender", "Show map" };

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn press(cp: u21) vaxis.Key {
    return .{ .codepoint = cp };
}

fn typeQuery(p: *Palette, query: []const u8) void {
    for (query) |b| _ = p.handleKey(press(b), &sample);
}

fn click(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

test "matchesQuery: letters in order match regardless of case and gaps" {
    try std.testing.expect(matchesQuery("Save view", "sv"));
    try std.testing.expect(matchesQuery("Save view", "SAVE"));
    try std.testing.expect(matchesQuery("Save view", ""));
    try std.testing.expect(!matchesQuery("Save view", "vs"));
    try std.testing.expect(!matchesQuery("Save view", "saves"));
}

test "CommandPalette: closed, it ignores every event" {
    var p: Palette = .{};
    try std.testing.expectEqual(Outcome.ignored, p.handleKey(press('a'), &sample));
    try std.testing.expectEqual(Outcome.ignored, p.handleMouse(click(0, 0), &sample));
}

test "CommandPalette.handleKey: typing narrows the matches in their original order" {
    var p: Palette = .{};
    p.open();
    typeQuery(&p, "s");
    try std.testing.expectEqual(@as(usize, 3), p.match_count);
    typeQuery(&p, "v");
    try std.testing.expectEqual(@as(usize, 1), p.match_count);
    try std.testing.expectEqualStrings("Save view", p.match_label[0]);
    _ = p.handleKey(press(vaxis.Key.backspace), &sample);
    try std.testing.expectEqualStrings("Save view", p.match_label[0]);
    try std.testing.expectEqualStrings("Surrender", p.match_label[1]);
    try std.testing.expectEqualStrings("Show map", p.match_label[2]);
}

test "CommandPalette.handleKey: Enter picks the selected match by its original index" {
    var p: Palette = .{};
    p.open();
    typeQuery(&p, "s");
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    const outcome = p.handleKey(press(vaxis.Key.enter), &sample);
    try std.testing.expectEqual(Outcome{ .chosen = 3 }, outcome);
    try std.testing.expect(!p.isOpen());
}

test "CommandPalette.handleKey: a new query returns the selection to the top" {
    var p: Palette = .{};
    p.open();
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    try std.testing.expectEqual(@as(usize, 1), p.list.selected);
    typeQuery(&p, "a");
    try std.testing.expectEqual(@as(usize, 0), p.list.selected);
}

test "CommandPalette.handleKey: Enter with no matches stays open, Escape dismisses" {
    var p: Palette = .{};
    p.open();
    typeQuery(&p, "zzz");
    try std.testing.expectEqual(Outcome.handled, p.handleKey(press(vaxis.Key.enter), &sample));
    try std.testing.expect(p.isOpen());
    try std.testing.expectEqual(Outcome.dismissed, p.handleKey(press(vaxis.Key.escape), &sample));
    try std.testing.expect(!p.isOpen());
}

test "CommandPalette.handleKey: letters used for list navigation elsewhere are typed here" {
    var p: Palette = .{};
    p.open();
    typeQuery(&p, "j");
    try std.testing.expectEqualStrings("j", p.input.value());
}

test "CommandPalette.open: a reopened palette starts from an empty query" {
    var p: Palette = .{};
    p.open();
    typeQuery(&p, "map");
    _ = p.handleKey(press(vaxis.Key.escape), &sample);
    p.open();
    try std.testing.expectEqualStrings("", p.input.value());
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    try std.testing.expectEqual(@as(usize, 4), p.match_count);
}

test "CommandPalette.handleKey: labels that shrink between calls keep the selection valid" {
    var p: Palette = .{};
    p.open();
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    _ = p.handleKey(press(vaxis.Key.down), &sample);
    const fewer = sample[0..2];
    try std.testing.expectEqual(Outcome{ .chosen = 1 }, p.handleKey(press(vaxis.Key.enter), fewer));
}

test "CommandPalette.draw: query on the first body row, matches below" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 10, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var p: Palette = .{ .popup = .{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 6 } } };
    p.open();
    typeQuery(&p, "sh");
    p.draw(makeWin(&screen, 20, 10), &sample, catppuccin_mocha);
    // A 16x6 popup centred in 20x10 has its border at (2, 2), so the
    // body starts at (3, 3).
    try std.testing.expectEqualStrings("s", screen.readCell(3, 3).?.char.grapheme);
    try std.testing.expectEqualStrings("h", screen.readCell(4, 3).?.char.grapheme);
    try std.testing.expectEqualStrings("S", screen.readCell(3, 4).?.char.grapheme);
    try std.testing.expectEqualStrings("o", screen.readCell(5, 4).?.char.grapheme);
}

test "CommandPalette.draw: an empty result shows the empty text" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 10, .cols = 30, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var p: Palette = .{
        .popup = .{ .width = .{ .fixed = 26 }, .height = .{ .fixed = 6 } },
        .empty_text = "Nothing",
    };
    p.open();
    typeQuery(&p, "qq");
    p.draw(makeWin(&screen, 30, 10), &sample, catppuccin_mocha);
    try std.testing.expectEqualStrings("N", screen.readCell(3, 4).?.char.grapheme);
    try std.testing.expectEqualStrings("g", screen.readCell(9, 4).?.char.grapheme);
}

test "CommandPalette.handleMouse: clicking a match picks it, clicking outside dismisses" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 10, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var p: Palette = .{ .popup = .{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 6 } } };
    p.open();
    p.draw(makeWin(&screen, 20, 10), &sample, catppuccin_mocha);
    // Body row 1 is the first match, row 2 the second.
    try std.testing.expectEqual(Outcome{ .chosen = 1 }, p.handleMouse(click(5, 5), &sample));

    p.open();
    p.draw(makeWin(&screen, 20, 10), &sample, catppuccin_mocha);
    try std.testing.expectEqual(Outcome.handled, p.handleMouse(click(5, 3), &sample));
    try std.testing.expect(p.isOpen());
    try std.testing.expectEqual(Outcome.dismissed, p.handleMouse(click(0, 0), &sample));
    try std.testing.expect(!p.isOpen());
}

test "CommandPalette.handleMouse: a click below the last match picks nothing" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .rows = 12, .cols = 20, .x_pixel = 0, .y_pixel = 0,
    });
    defer screen.deinit(std.testing.allocator);
    var p: Palette = .{ .popup = .{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 10 } } };
    p.open();
    typeQuery(&p, "map");
    p.draw(makeWin(&screen, 20, 12), &sample, catppuccin_mocha);
    // Border at row 1, query at row 2, the only match at row 3.
    try std.testing.expectEqual(Outcome.handled, p.handleMouse(click(5, 5), &sample));
    try std.testing.expect(p.isOpen());
}
