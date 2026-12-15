//! One choice out of a fixed set, with the set taken from an enum.
//!
//! The options are the enum's fields, so the value the app reads back
//! is already its own type: no index to map, and no way to select an
//! option that does not exist. Adding a field to the enum adds the
//! option everywhere it is shown.
//!
//! Labels come from a label function declared on the enum when there
//! is one, for wording a tag name cannot carry; otherwise the tag name
//! is turned into a phrase at compile time, so a field spelled with
//! underscores reads as words with a leading capital.
//!
//! Moving with the arrow keys changes the choice at once, the way
//! radio buttons behave in most toolkits, so there is no second
//! cursor to keep in step with the value. The marks are plain ASCII
//! for the same reason the checkbox's are: they must read without
//! colour.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;

const Orientation = @import("gauge.zig").Orientation;

pub fn RadioGroup(comptime C: type, comptime E: type) type {
    const info = switch (@typeInfo(E)) {
        .@"enum" => |e| e,
        else => @compileError("a radio group's options must be an enum"),
    };
    if (!info.is_exhaustive) @compileError("a radio group needs every option named, so the enum must be exhaustive");
    if (info.fields.len == 0) @compileError("a radio group needs at least one option");

    return struct {
        value: E = options[0],
        orientation: Orientation = .vertical,
        /// Columns between options when they share a row.
        spacing: u16 = 3,
        /// Style of the marks. Split by focus so the active control
        /// in a form is visible at a glance.
        mark_style: ByFocus(Style(C)) = .{ .focused = .{}, .unfocused = .{} },
        label_style: Style(C) = .{},
        /// Style of the chosen option's label, so the choice reads
        /// even where the marks are small or the colours muted.
        chosen_label_style: Style(C) = .{},
        /// Cells each option painted in the last draw, in option
        /// order. Kept because mouse events arrive without the
        /// geometry they need to be tested against.
        areas: [options.len]HitArea = @splat(.{}),

        const Self = @This();

        pub const options: [info.fields.len]E = std.enums.values(E)[0..info.fields.len].*;

        const chosen_mark = "(*)";
        const open_mark = "( )";

        /// The text shown for an option.
        pub fn label(option: E) []const u8 {
            if (comptime @hasDecl(E, "label")) return E.label(option);
            return switch (option) {
                inline else => |tag| comptime phrase(@tagName(tag)),
            };
        }

        /// Moves the choice with the arrow keys that follow the
        /// layout, or vi keys, and jumps with Home and End. Returns
        /// whether the value changed.
        pub fn handleKey(self: *Self, key: vaxis.Key) bool {
            const back, const forward = switch (self.orientation) {
                .vertical => .{ [_]u21{ vaxis.Key.up, 'k' }, [_]u21{ vaxis.Key.down, 'j' } },
                .horizontal => .{ [_]u21{ vaxis.Key.left, 'h' }, [_]u21{ vaxis.Key.right, 'l' } },
            };
            const current = indexOf(self.value);
            const next: usize = if (key.matchesAny(&back, .{}))
                current -| 1
            else if (key.matchesAny(&forward, .{}))
                @min(current + 1, options.len - 1)
            else if (key.matches(vaxis.Key.home, .{}))
                0
            else if (key.matches(vaxis.Key.end, .{}))
                options.len - 1
            else
                return false;
            return self.choose(next);
        }

        /// Chooses the option under a left press. Returns whether the
        /// value changed.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) bool {
            if (mouse.button != .left or mouse.type != .press) return false;
            for (self.areas, 0..) |area, i| {
                if (area.hit(mouse) != null) return self.choose(i);
            }
            return false;
        }

        /// Paints the options down the window's rows or along its
        /// first row, as far as they fit.
        pub fn draw(self: *Self, win: vaxis.Window, focused: bool, theme: Theme(C)) void {
            // Reset first so options that no longer fit stop taking
            // clicks meant for whatever is drawn there now.
            self.areas = @splat(.{});
            if (win.width == 0 or win.height == 0) return;

            const mark = theme.resolve(self.mark_style.pick(focused));
            const plain = theme.resolve(self.label_style);
            const chosen = theme.resolve(self.chosen_label_style);
            var col: u16 = 0;
            for (options, 0..) |option, i| {
                const row: u16 = switch (self.orientation) {
                    .vertical => @intCast(@min(i, std.math.maxInt(u16))),
                    .horizontal => 0,
                };
                if (row >= win.height or col >= win.width) break;
                const is_chosen = option == self.value;
                const cell = win.child(.{ .x_off = col, .y_off = row, .height = 1 });
                const end = cell.print(&.{
                    .{ .text = if (is_chosen) chosen_mark else open_mark, .style = mark },
                    .{ .text = " ", .style = plain },
                    .{ .text = label(option), .style = if (is_chosen) chosen else plain },
                }, .{ .wrap = .none });
                const painted = @min(end.col, cell.width);
                self.areas[i] = HitArea.of(cell.child(.{ .width = painted, .height = 1 }));
                if (self.orientation == .horizontal) col +|= painted +| self.spacing;
            }
        }

        fn choose(self: *Self, i: usize) bool {
            const changed = options[i] != self.value;
            self.value = options[i];
            return changed;
        }

        fn indexOf(option: E) usize {
            inline for (options, 0..) |candidate, i| {
                if (candidate == option) return i;
            }
            unreachable;
        }
    };
}

/// Turns a tag name into a label: underscores become spaces and the
/// first letter is capitalised.
fn phrase(comptime tag: []const u8) []const u8 {
    comptime {
        var out: [tag.len]u8 = undefined;
        for (tag, 0..) |c, i| out[i] = if (c == '_') ' ' else c;
        if (out.len > 0) out[0] = std.ascii.toUpper(out[0]);
        const final = out;
        return &final;
    }
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

const Difficulty = enum { easy, normal, very_hard };

const Side = enum {
    attackers,
    defenders,
    pub fn label(self: Side) []const u8 {
        return switch (self) {
            .attackers => "Storm the walls",
            .defenders => "Hold the walls",
        };
    }
};

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn press(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

fn rowText(screen: *vaxis.Screen, buf: []u8, row: u16, width: u16) []const u8 {
    for (0..width) |col| {
        buf[col] = screen.readCell(@intCast(col), row).?.char.grapheme[0];
    }
    return buf[0..width];
}

test "RadioGroup: starts on the enum's first option" {
    const r: RadioGroup(Color, Difficulty) = .{};
    try std.testing.expectEqual(Difficulty.easy, r.value);
}

test "RadioGroup.label: tag names read as phrases unless the enum names them" {
    try std.testing.expectEqualStrings("Very hard", RadioGroup(Color, Difficulty).label(.very_hard));
    try std.testing.expectEqualStrings("Hold the walls", RadioGroup(Color, Side).label(.defenders));
}

test "RadioGroup.handleKey: vertical groups move with up/down and j/k and stop at the ends" {
    var r: RadioGroup(Color, Difficulty) = .{};
    try std.testing.expect(!r.handleKey(.{ .codepoint = vaxis.Key.up }));
    try std.testing.expect(r.handleKey(.{ .codepoint = 'j' }));
    try std.testing.expectEqual(Difficulty.normal, r.value);
    try std.testing.expect(r.handleKey(.{ .codepoint = vaxis.Key.down }));
    try std.testing.expect(!r.handleKey(.{ .codepoint = vaxis.Key.down }));
    try std.testing.expectEqual(Difficulty.very_hard, r.value);
    try std.testing.expect(r.handleKey(.{ .codepoint = 'k' }));
    try std.testing.expectEqual(Difficulty.normal, r.value);
    // Sideways keys belong to whatever surrounds a vertical group.
    try std.testing.expect(!r.handleKey(.{ .codepoint = vaxis.Key.right }));
}

test "RadioGroup.handleKey: horizontal groups move with left/right, Home and End jump" {
    var r: RadioGroup(Color, Difficulty) = .{ .orientation = .horizontal };
    try std.testing.expect(r.handleKey(.{ .codepoint = 'l' }));
    try std.testing.expect(r.handleKey(.{ .codepoint = vaxis.Key.end }));
    try std.testing.expectEqual(Difficulty.very_hard, r.value);
    try std.testing.expect(r.handleKey(.{ .codepoint = vaxis.Key.home }));
    try std.testing.expectEqual(Difficulty.easy, r.value);
    try std.testing.expect(!r.handleKey(.{ .codepoint = vaxis.Key.down }));
}

test "RadioGroup.draw: vertical options take a row each with the chosen one marked" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 3, .cols = 14, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var r: RadioGroup(Color, Difficulty) = .{ .value = .normal };
    r.draw(makeWin(&screen, 14, 3), true, catppuccin_mocha);
    var buf: [14]u8 = undefined;
    try std.testing.expectEqualStrings("( ) Easy      ", rowText(&screen, &buf, 0, 14));
    try std.testing.expectEqualStrings("(*) Normal    ", rowText(&screen, &buf, 1, 14));
    try std.testing.expectEqualStrings("( ) Very hard ", rowText(&screen, &buf, 2, 14));
}

test "RadioGroup.draw: horizontal options share a row, spaced apart" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 1, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var r: RadioGroup(Color, Difficulty) = .{ .orientation = .horizontal, .spacing = 1 };
    r.draw(makeWin(&screen, 24, 1), true, catppuccin_mocha);
    var buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings("(*) Easy ( ) Normal ( ) ", rowText(&screen, &buf, 0, 24));
}

test "RadioGroup.handleMouse: a click on an option's text chooses it, a click past it does not" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 3, .cols = 20, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var r: RadioGroup(Color, Difficulty) = .{};
    r.draw(makeWin(&screen, 20, 3), true, catppuccin_mocha);
    try std.testing.expect(!r.handleMouse(press(15, 2)));
    try std.testing.expect(r.handleMouse(press(5, 2)));
    try std.testing.expectEqual(Difficulty.very_hard, r.value);
    try std.testing.expect(!r.handleMouse(press(5, 2)));
}

test "RadioGroup.draw: options that do not fit stop taking clicks" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 3, .cols = 20, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var r: RadioGroup(Color, Difficulty) = .{};
    r.draw(makeWin(&screen, 20, 3), true, catppuccin_mocha);
    r.draw(makeWin(&screen, 20, 1), true, catppuccin_mocha);
    try std.testing.expect(!r.handleMouse(press(5, 2)));
    try std.testing.expectEqual(Difficulty.easy, r.value);
}
