//! How the demo's panes look and take clicks, shared by every tab.
//!
//! Each tab frames its panes the same way and focuses the pane under
//! a click the same way. Declaring that once keeps the tabs looking
//! like one app, and keeps a change of style to one edit.

const vaxis = @import("vaxis");
const zest = @import("zest");

// Shared focus-aware style pairs. Each focusable bordered pane uses the
// same border and label styling, declared once.
pub const border_styles = zest.ByFocus(zest.DefaultStyle){
    .focused   = .{ .fg = .color_4 },
    .unfocused = .{ .fg = .color_8 },
};
pub const label_styles = zest.ByFocus(zest.DefaultStyle){
    .focused   = .{ .fg = .color_4, .text = .{ .bold = true } },
    .unfocused = .{},
};

/// The look both of the demo's tables share: a banded header, plain
/// rows on the terminal's own background, and a faint stripe on
/// every other row. The selection highlight is the one the sidebar
/// list uses, so a focused row looks the same in any widget. Only
/// the columns, and each table's own selection, differ.
pub fn mochaTableChrome(columns: []const zest.TableColumn(zest.Color)) zest.Table(zest.Color) {
    return .{
        .columns        = columns,
        .header_style   = .{ .fg = .color_3, .bg = .color_8, .text = .{ .bold = true } },
        .cell_style     = .{ .fg = .color_7 },
        .alt_cell_style = .{ .fg = .color_7, .bg = .color_0 },
        .widget_theme   = zest.mocha_widget,
    };
}

/// One inset row inside a bordered pane, so controls and text do not
/// sit flush against the border.
pub fn formRow(win: vaxis.Window, y: u16) vaxis.Window {
    return win.child(.{ .x_off = 1, .y_off = y, .width = win.width -| 2, .height = 1 });
}

/// Left presses focus the pane under the pointer. Shared by every
/// tab's mouse handler; returns whether focus moved so the caller
/// can fold it into its redraw decision.
pub fn focusClickedPane(
    comptime tab_layout: type,
    focus: *zest.Layout.FocusStateType(tab_layout),
    area: zest.HitArea,
    mouse: vaxis.Mouse,
) bool {
    if (mouse.button != .left or mouse.type != .press) return false;
    const pane = zest.Layout.paneAt(tab_layout, area, mouse) orelse return false;
    return zest.Layout.focusStateFocusPane(tab_layout, focus, pane);
}
