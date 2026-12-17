//! The Forms tab: a settings form built from the game options struct,
//! above a multi-line notes editor.
//!
//! The form keeps its own cursor over its rows, so j/k choose a row
//! and the keys that follow act on its control. Both panes take keys
//! ahead of the global shortcuts while they have focus: the editor so
//! that typing a letter such as "h" or "q" does not switch tabs or
//! quit, and the form so that ←/→ and h/l adjust a slider or a choice
//! instead.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const data = @import("data.zig");
const panes = @import("panes.zig");
const State = @import("state.zig").State;
const toast = @import("state.zig").toast;

const OptionsForm = zest.Form(zest.Color, data.GameOptions);

/// The tab's state at startup.
pub const initial_state: State.Forms = .{
    .focus   = zest.Layout.focusStateInit(layout.forms_layout),
    .options = .{
        .value = .{},
        // The row being edited is blue and bold, the rest recede to
        // grey, labels stay readable.
        .style = .{
            .label         = .{ .fg = .color_7 },
            .readout       = .{ .fg = .color_7 },
            .mark          = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_8 } },
            .chosen_option = .{ .fg = .color_4, .text = .{ .bold = true } },
            .filled_track  = .{ .fg = .color_4 },
            .empty_track   = .{ .fg = .color_8 },
            .dropdown      = .{ .focused = .{ .fg = .background, .bg = .color_4 }, .unfocused = .{ .fg = .color_7, .bg = .color_0 } },
            .menu          = .{ .fg = .color_7, .bg = .color_0 },
            .highlight     = .{ .fg = .background, .bg = .color_4 },
            .menu_border   = .{ .fg = .color_4 },
        },
    },
    .notes   = .{
        .placeholder       = "Battle notes. Esc leaves the editor, Ctrl-S saves.",
        .placeholder_style = .{ .fg = .color_8 },
        .style             = .{ .fg = .color_7 },
    },
};

pub fn formsActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(layout.forms_layout, &state.forms.focus);
}

pub fn drawFormsTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(layout.forms_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.forms.focus);

    const options = p.options.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(p.options.focused)) },
    });
    state.forms.options.draw(options.child(.{ .x_off = 1, .width = options.width -| 2 }), p.options.focused, theme);

    const notes = p.notes.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(p.notes.focused)) },
    });
    state.forms.notes.draw(notes, p.notes.focused, theme);

    const hint = if (p.notes.focused)
        " typing edits the notes  ·  Esc: back to options  ·  Ctrl-S: save"
    else
        " j/k: choose  ·  space: toggle / open  ·  ←/→: adjust  ·  Tab: notes  ·  Ctrl-P: commands";
    zest.Text.draw(p.forms_status.win, hint, zest.DefaultStyle{ .fg = .color_8 }, theme, .{});
}

/// The open map-size menu, drawn over everything else.
pub fn drawFormsOverlays(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    state.forms.options.drawMenu(win, theme);
}

pub fn formsModalOpen(state: *State) bool {
    return state.forms.options.menuOpen();
}

/// Keys the forms tab takes before the global shortcuts: everything
/// the notes editor uses while it has focus, and everything the form
/// uses while it has.
pub fn claimFormsKey(state: *State, key: vaxis.Key) ?zest.UpdateResult {
    if (state.forms.focus.form.is(.notes)) {
        if (key.matches(vaxis.Key.escape, .{})) {
            state.forms.focus.form.set(.options);
            return .redraw;
        }
        if (key.matches('s', .{ .ctrl = true })) {
            var buf: [48]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "Notes saved, {d} bytes", .{state.forms.notes.value().len}) catch "Notes saved";
            toast(state, .success, text);
            return .redraw;
        }
        return if (state.forms.notes.handleKey(key)) .redraw else null;
    }
    switch (state.forms.options.handleKey(key)) {
        .changed => |field| {
            announce(state, field);
            return .redraw;
        },
        .handled => return .redraw,
        .ignored => {},
    }
    // A sideways key on a row that moves sideways is claimed even when
    // the value is already at its end: letting it through would switch
    // tabs under the user's hand.
    const sideways = key.matchesAny(&.{ vaxis.Key.left, vaxis.Key.right, 'h', 'l' }, .{});
    const moves_sideways = switch (state.forms.options.focus) {
        .game_speed, .difficulty, .turn_timer => true,
        .sound_effects, .fog_of_war, .map_size => false,
    };
    return if (sideways and moves_sideways) .idle else null;
}

/// Everything the tab handles itself goes through its key claim.
pub fn updateFormsTab(_: *State, _: vaxis.Key) zest.UpdateResult {
    return .idle;
}

pub fn mouseFormsTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    switch (state.forms.options.handleMouse(mouse)) {
        .changed => |field| {
            announce(state, field);
            state.forms.focus.form.set(.options);
            return .redraw;
        },
        .handled => {
            state.forms.focus.form.set(.options);
            return .redraw;
        },
        .ignored => {},
    }
    const focused = panes.focusClickedPane(layout.forms_layout, &state.forms.focus, state.content_area, mouse);
    const edited = state.forms.notes.handleMouse(mouse);
    return if (focused or edited) .redraw else .idle;
}

/// Confirms a change the user cannot see at a glance: a switch or a
/// choice. Sliders show their value beside the track, and a notice
/// on every step of a drag would bury the screen.
fn announce(state: *State, field: OptionsForm.Field) void {
    const value = state.forms.options.value;
    var buf: [48]u8 = undefined;
    const text = switch (field) {
        .sound_effects => if (value.sound_effects) "Sound effects on" else "Sound effects off",
        .fog_of_war => if (value.fog_of_war) "Fog of war on" else "Fog of war off",
        .game_speed => std.fmt.bufPrint(&buf, "Game speed: {s}", .{
            zest.RadioGroup(zest.Color, data.Speed).label(value.game_speed),
        }) catch return,
        .map_size => std.fmt.bufPrint(&buf, "Map size: {s}", .{
            zest.Select(zest.Color, data.MapSize).label(value.map_size),
        }) catch return,
        .difficulty, .turn_timer => return,
    };
    toast(state, .info, text);
}
