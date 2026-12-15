//! A collapsible outline over nodes the app owns.
//!
//! The tree is passed in at draw time as one flat list in depth-first
//! order, each node carrying its depth. A node's children are the
//! nodes after it that sit deeper, up to the next node at its own
//! depth or shallower. A flat list needs no pointers and no
//! allocation, lives happily in a constant, and is what walking most
//! hierarchies produces anyway.
//!
//! Which nodes are expanded is the widget's state, kept in a bit set
//! whose capacity is fixed when the type is made, so the tree never
//! allocates. Nodes are known by position, as the list widget knows
//! its selection: an app that reorders or inserts nodes should reset
//! the tree's state to match.
//!
//! The selection is a position in the full list, not in the rows on
//! screen, so it stays on the same node as branches above it open
//! and close. Collapsing a branch that holds the selection moves the
//! selection up to the branch itself rather than leaving it hidden.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const WidgetTheme = theme_mod.WidgetTheme;

pub const Node = struct {
    label: []const u8,
    depth: u16,
};

pub fn Tree(comptime C: type, comptime capacity: usize) type {
    return struct {
        selected: usize = 0,
        /// Row of the outline shown at the top of the window.
        scroll: usize = 0,
        expanded: std.StaticBitSet(capacity) = .initEmpty(),
        label_style: Style(C) = .{},
        /// Style of the expand and collapse arrows.
        marker_style: Style(C) = .{},
        /// Focus-aware selection highlight, shared with the list and
        /// table so all three agree on what a selected row looks like.
        widget_theme: WidgetTheme(C) = .{},
        /// Columns each level of depth is indented by.
        indent: u16 = 2,
        /// Cells painted by the last draw, for mouse handling.
        area: HitArea = .{},

        const Self = @This();

        const open_marker = "▾";
        const closed_marker = "▸";

        pub fn isExpanded(self: Self, nodes: []const Node, index: usize) bool {
            return index < capacity and hasChildren(nodes, index) and self.expanded.isSet(index);
        }

        pub fn expandAll(self: *Self, nodes: []const Node) void {
            for (0..usable(nodes).len) |i| {
                if (hasChildren(nodes, i)) self.expanded.set(i);
            }
        }

        pub fn collapseAll(self: *Self, nodes: []const Node) void {
            self.expanded = .initEmpty();
            self.selected = rootOf(usable(nodes), self.selected);
        }

        /// j/k and the up and down arrows step through the rows on
        /// screen; Home and End jump to the first and last. l or the
        /// right arrow opens a closed branch, or steps into an open
        /// one; h or the left arrow closes an open branch, or steps
        /// out to the parent. Space and Enter open or close the
        /// selected branch. Returns whether anything changed.
        pub fn handleKey(self: *Self, key: vaxis.Key, nodes: []const Node) bool {
            const list = usable(nodes);
            if (list.len == 0) return false;
            self.selected = @min(self.selected, list.len - 1);
            // The app may have closed a branch around the selection
            // since the last draw; step from where the user can see.
            self.revealSelected(list);
            const before = self.selected;
            const sel = self.selected;

            if (key.matchesAny(&.{ 'j', vaxis.Key.down }, .{})) {
                self.selected = self.nextVisible(list, sel) orelse sel;
            } else if (key.matchesAny(&.{ 'k', vaxis.Key.up }, .{})) {
                self.selected = self.previousVisible(list, sel) orelse sel;
            } else if (key.matches(vaxis.Key.home, .{})) {
                self.selected = 0;
            } else if (key.matches(vaxis.Key.end, .{})) {
                var last = sel;
                while (self.nextVisible(list, last)) |next| last = next;
                self.selected = last;
            } else if (key.matchesAny(&.{ 'l', vaxis.Key.right }, .{})) {
                if (!hasChildren(list, sel)) return false;
                if (!self.expanded.isSet(sel)) {
                    self.expanded.set(sel);
                    return true;
                }
                self.selected = sel + 1;
            } else if (key.matchesAny(&.{ 'h', vaxis.Key.left }, .{})) {
                if (hasChildren(list, sel) and self.expanded.isSet(sel)) {
                    self.expanded.unset(sel);
                    return true;
                }
                self.selected = parentOf(list, sel) orelse sel;
            } else if (key.matchesAny(&.{ ' ', vaxis.Key.enter }, .{})) {
                if (!hasChildren(list, sel)) return false;
                self.expanded.toggle(sel);
                return true;
            } else {
                return false;
            }
            return self.selected != before;
        }

        /// A left press selects the row under it, and on a branch's
        /// arrow also opens or closes it; the wheel steps the
        /// selection. Returns whether the tree took the event.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse, nodes: []const Node) bool {
            const at = self.area.hit(mouse) orelse return false;
            const list = usable(nodes);
            if (list.len == 0) return true;
            self.selected = @min(self.selected, list.len - 1);
            self.revealSelected(list);
            switch (mouse.button) {
                .wheel_up => self.selected = self.previousVisible(list, self.selected) orelse self.selected,
                .wheel_down => self.selected = self.nextVisible(list, self.selected) orelse self.selected,
                .left => {
                    if (mouse.type != .press) return false;
                    const index = self.nodeAtRow(list, self.scroll + at.row) orelse return true;
                    self.selected = index;
                    const marker_col = @as(usize, list[index].depth) * self.indent;
                    if (at.col == marker_col and hasChildren(list, index)) self.expanded.toggle(index);
                },
                else => return false,
            }
            return true;
        }

        pub fn draw(self: *Self, win: vaxis.Window, nodes: []const Node, focused: bool, theme: Theme(C)) void {
            self.area = HitArea.of(win);
            if (win.width == 0 or win.height == 0) return;
            const list = usable(nodes);
            if (list.len == 0) return;
            self.selected = @min(self.selected, list.len - 1);
            self.revealSelected(list);

            // Scroll just far enough to keep the selection in view.
            const sel_row = self.rowOf(list, self.selected);
            const rows: usize = win.height;
            if (sel_row < self.scroll) self.scroll = sel_row;
            if (sel_row >= self.scroll + rows) self.scroll = sel_row + 1 - rows;

            const label = theme.resolve(self.label_style);
            const marker = theme.resolve(self.marker_style);
            const lit = theme.resolve(self.widget_theme.selected.pick(focused));
            var row: usize = 0;
            var i: usize = 0;
            while (i < list.len) : (i = self.skipHidden(list, i)) {
                defer row += 1;
                if (row < self.scroll) continue;
                const y = row - self.scroll;
                if (y >= rows) break;
                const line = win.child(.{ .y_off = @intCast(y), .height = 1 });
                const is_selected = i == self.selected;
                if (is_selected) line.fill(.{ .char = .{ .grapheme = " ", .width = 1 }, .style = lit });
                const glyph: []const u8 = if (!hasChildren(list, i))
                    " "
                else if (self.expanded.isSet(i))
                    open_marker
                else
                    closed_marker;
                const indent: u16 = @intCast(@min(@as(usize, list[i].depth) * self.indent, std.math.maxInt(u16)));
                _ = line.print(&.{
                    .{ .text = glyph, .style = if (is_selected) lit else marker },
                    .{ .text = " ", .style = if (is_selected) lit else label },
                    .{ .text = list[i].label, .style = if (is_selected) lit else label },
                }, .{ .col_offset = indent, .wrap = .none });
            }
        }

        // A list longer than the capacity is cut short rather than
        // read past the bit set; debug builds say so loudly.
        fn usable(nodes: []const Node) []const Node {
            std.debug.assert(nodes.len <= capacity);
            return nodes[0..@min(nodes.len, capacity)];
        }

        fn hasChildren(list: []const Node, i: usize) bool {
            return i + 1 < list.len and list[i + 1].depth > list[i].depth;
        }

        /// The next node after i that is not inside i's subtree.
        fn subtreeEnd(list: []const Node, i: usize) usize {
            var j = i + 1;
            while (j < list.len and list[j].depth > list[i].depth) j += 1;
            return j;
        }

        /// The next node shown after i: its first child when open,
        /// otherwise whatever follows its subtree.
        fn skipHidden(self: Self, list: []const Node, i: usize) usize {
            if (hasChildren(list, i) and self.expanded.isSet(i)) return i + 1;
            return subtreeEnd(list, i);
        }

        fn nextVisible(self: Self, list: []const Node, i: usize) ?usize {
            const next = self.skipHidden(list, i);
            return if (next < list.len) next else null;
        }

        fn previousVisible(self: Self, list: []const Node, i: usize) ?usize {
            var previous: ?usize = null;
            var j: usize = 0;
            while (j < i) : (j = self.skipHidden(list, j)) previous = j;
            return previous;
        }

        fn parentOf(list: []const Node, i: usize) ?usize {
            var j = i;
            while (j > 0) {
                j -= 1;
                if (list[j].depth < list[i].depth) return j;
            }
            return null;
        }

        fn rootOf(list: []const Node, i: usize) usize {
            if (list.len == 0) return 0;
            var j = @min(i, list.len - 1);
            while (parentOf(list, j)) |p| j = p;
            return j;
        }

        /// Moves the selection up to the nearest ancestor that is on
        /// screen, for when a branch above it was closed.
        fn revealSelected(self: *Self, list: []const Node) void {
            var j = self.selected;
            var p = parentOf(list, j);
            while (p) |parent| : (p = parentOf(list, parent)) {
                if (!self.expanded.isSet(parent)) j = parent;
            }
            self.selected = j;
        }

        fn rowOf(self: Self, list: []const Node, index: usize) usize {
            var row: usize = 0;
            var i: usize = 0;
            while (i < list.len and i < index) : (i = self.skipHidden(list, i)) row += 1;
            return row;
        }

        fn nodeAtRow(self: Self, list: []const Node, target: usize) ?usize {
            var row: usize = 0;
            var i: usize = 0;
            while (i < list.len) : (i = self.skipHidden(list, i)) {
                if (row == target) return i;
                row += 1;
            }
            return null;
        }
    };
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

// First army
//   Vanguard
//     Scouts
//     Sappers
//   2nd column
// Rival host
const army = [_]Node{
    .{ .label = "First army", .depth = 0 },
    .{ .label = "Vanguard", .depth = 1 },
    .{ .label = "Scouts", .depth = 2 },
    .{ .label = "Sappers", .depth = 2 },
    .{ .label = "2nd column", .depth = 1 },
    .{ .label = "Rival host", .depth = 0 },
};

const T = Tree(Color, 16);

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn typed(cp: u21) vaxis.Key {
    return .{ .codepoint = cp };
}

fn click(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

fn cellText(screen: *vaxis.Screen, col: u16, row: u16) []const u8 {
    return screen.readCell(col, row).?.char.grapheme;
}

test "Tree: collapsed, j and k step over the roots only" {
    var t: T = .{};
    try std.testing.expect(t.handleKey(typed('j'), &army));
    try std.testing.expectEqual(@as(usize, 5), t.selected);
    try std.testing.expect(!t.handleKey(typed('j'), &army));
    try std.testing.expect(t.handleKey(typed('k'), &army));
    try std.testing.expectEqual(@as(usize, 0), t.selected);
}

test "Tree: l opens a branch, then steps into it; h steps out, then closes" {
    var t: T = .{};
    try std.testing.expect(t.handleKey(typed('l'), &army));
    try std.testing.expect(t.isExpanded(&army, 0));
    try std.testing.expectEqual(@as(usize, 0), t.selected);
    try std.testing.expect(t.handleKey(typed('l'), &army));
    try std.testing.expectEqual(@as(usize, 1), t.selected);
    try std.testing.expect(t.handleKey(typed('h'), &army));
    try std.testing.expectEqual(@as(usize, 0), t.selected);
    try std.testing.expect(t.handleKey(typed('h'), &army));
    try std.testing.expect(!t.isExpanded(&army, 0));
    // A leaf has nothing to open.
    t.selected = 5;
    try std.testing.expect(!t.handleKey(typed('l'), &army));
}

test "Tree: stepping walks open branches in order and skips closed ones" {
    var t: T = .{};
    t.expandAll(&army);
    t.expanded.unset(1);
    // Rows: First army, Vanguard, 2nd column, Rival host.
    _ = t.handleKey(typed('j'), &army);
    _ = t.handleKey(typed('j'), &army);
    try std.testing.expectEqual(@as(usize, 4), t.selected);
    _ = t.handleKey(typed('k'), &army);
    try std.testing.expectEqual(@as(usize, 1), t.selected);
    _ = t.handleKey(typed(vaxis.Key.end), &army);
    try std.testing.expectEqual(@as(usize, 5), t.selected);
}

test "Tree.draw: indents by depth, marks branches, and hides closed subtrees" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 6, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var t: T = .{};
    t.expanded.set(0);
    t.draw(makeWin(&screen, 24, 6), &army, true, catppuccin_mocha);
    try std.testing.expectEqualStrings("▾", cellText(&screen, 0, 0));
    try std.testing.expectEqualStrings("▸", cellText(&screen, 2, 1));
    try std.testing.expectEqualStrings("V", cellText(&screen, 4, 1));
    try std.testing.expectEqualStrings("2", cellText(&screen, 4, 2));
    try std.testing.expectEqualStrings("R", cellText(&screen, 2, 3));
    try std.testing.expectEqualStrings(" ", cellText(&screen, 4, 4));
}

test "Tree.draw: closing a branch above the selection moves it to the branch" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 6, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var t: T = .{};
    t.expandAll(&army);
    t.selected = 3;
    t.expanded.unset(0);
    t.draw(makeWin(&screen, 24, 6), &army, true, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 0), t.selected);
}

test "Tree.draw: scrolls to keep the selection in a short window" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 2, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var t: T = .{};
    t.expandAll(&army);
    t.selected = 4;
    t.draw(makeWin(&screen, 24, 2), &army, true, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 3), t.scroll);
    try std.testing.expectEqualStrings("S", cellText(&screen, 6, 0));
    try std.testing.expectEqualStrings("2", cellText(&screen, 4, 1));
}

test "Tree.handleMouse: a click selects, a click on the arrow also toggles" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 6, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var t: T = .{};
    t.expanded.set(0);
    t.draw(makeWin(&screen, 24, 6), &army, true, catppuccin_mocha);
    try std.testing.expect(t.handleMouse(click(8, 1), &army));
    try std.testing.expectEqual(@as(usize, 1), t.selected);
    try std.testing.expect(!t.isExpanded(&army, 1));
    try std.testing.expect(t.handleMouse(click(2, 1), &army));
    try std.testing.expect(t.isExpanded(&army, 1));
    try std.testing.expect(!t.handleMouse(click(30, 1), &army));
}

test "Tree.handleKey: steps from the visible branch when the selection was hidden" {
    var t: T = .{};
    t.expandAll(&army);
    t.selected = 3;
    t.expanded.unset(0);
    try std.testing.expect(t.handleKey(typed('j'), &army));
    try std.testing.expectEqual(@as(usize, 5), t.selected);
}

test "Tree.handleMouse: the wheel steps from the visible branch when the selection was hidden" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 6, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var t: T = .{};
    t.draw(makeWin(&screen, 24, 6), &army, true, catppuccin_mocha);
    t.expandAll(&army);
    t.selected = 3;
    t.expanded.unset(0);
    var wheel = click(2, 0);
    wheel.button = .wheel_down;
    try std.testing.expect(t.handleMouse(wheel, &army));
    try std.testing.expectEqual(@as(usize, 5), t.selected);
}

test "Tree.handleMouse: a release is not the tree's" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 6, .cols = 24, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var t: T = .{};
    t.draw(makeWin(&screen, 24, 6), &army, true, catppuccin_mocha);
    var release = click(2, 0);
    release.type = .release;
    try std.testing.expect(!t.handleMouse(release, &army));
}

test "Tree.collapseAll: the selection climbs to its root" {
    var t: T = .{};
    t.expandAll(&army);
    t.selected = 3;
    t.collapseAll(&army);
    try std.testing.expectEqual(@as(usize, 0), t.selected);
    try std.testing.expect(!t.isExpanded(&army, 0));
}
