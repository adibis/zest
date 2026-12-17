//! The Forms tab: checkboxes and sliders for game options above a
//! multi-line notes editor.
//!
//! The options pane keeps its own cursor over its controls, so j/k
//! choose a control and the keys that follow act on it. The editor
//! takes keys ahead of the global shortcuts while it has focus, or
//! typing a letter such as "h" or "q" into it would switch tabs or
//! quit.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const panes = @import("panes.zig");
const State = @import("state.zig").State;
const FormControl = @import("state.zig").FormControl;
const toast = @import("state.zig").toast;

// Shared look for the forms tab's controls: the active control is
// blue and bold, the rest recede to grey, labels stay readable.
const form_checkbox_chrome = zest.Checkbox(zest.Color){
    .box_style   = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_8 } },
    .label_style = .{ .fg = .color_7 },
};
const form_slider_chrome = zest.Slider(zest.Color){
    .filled_style = .{ .fg = .color_4 },
    .empty_style  = .{ .fg = .color_8 },
    .knob_style   = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_7 } },
};

/// The tab's state at startup.
pub const initial_state: State.Forms = .{
    .focus      = zest.Layout.focusStateInit(layout.forms_layout),
    .control    = .sound,
    .sound      = form_checkbox_chrome,
    .fog        = form_checkbox_chrome,
    .difficulty = blk: {
        var sl = form_slider_chrome;
        sl.min = 1;
        sl.max = 5;
        sl.value = 3;
        break :blk sl;
    },
    .turn_timer = blk: {
        var sl = form_slider_chrome;
        sl.min = 0;
        sl.max = 120;
        sl.step = 15;
        sl.value = 45;
        break :blk sl;
    },
    .notes      = .{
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
    drawFormOptions(state, options, p.options.focused, theme);

    const notes = p.notes.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(p.notes.focused)) },
    });
    state.forms.notes.draw(notes, p.notes.focused, theme);

    const hint = if (p.notes.focused)
        " typing edits the notes  ·  Esc: back to options  ·  Ctrl-S: save"
    else
        " j/k: choose  ·  space: toggle  ·  ←/→: adjust  ·  Tab: notes  ·  Ctrl-P: commands";
    zest.Text.draw(p.forms_status.win, hint, zest.DefaultStyle{ .fg = .color_8 }, theme, .{});
}

fn drawFormOptions(state: *State, win: vaxis.Window, focused: bool, theme: zest.DefaultTheme) void {
    if (win.height < 5) return;
    const active = state.forms.control;
    state.forms.sound.draw(panes.formRow(win, 0), "Sound effects", focused and active == .sound, theme);
    state.forms.fog.draw(panes.formRow(win, 1), "Fog of war", focused and active == .fog, theme);

    const difficulty = std.fmt.bufPrint(&state.forms.slider_value_bufs[0], "{d} of 5", .{state.forms.difficulty.value}) catch "";
    drawFormSlider(&state.forms.difficulty, panes.formRow(win, 3), "Difficulty", difficulty, focused and active == .difficulty, theme);

    const timer = if (state.forms.turn_timer.value == 0)
        "off"
    else
        std.fmt.bufPrint(&state.forms.slider_value_bufs[1], "{d} s", .{state.forms.turn_timer.value}) catch "";
    drawFormSlider(&state.forms.turn_timer, panes.formRow(win, 4), "Turn timer", timer, focused and active == .turn_timer, theme);
}

/// A slider between a fixed-width label and its readout, so the
/// tracks of stacked sliders line up.
fn drawFormSlider(
    slider: *zest.Slider(zest.Color),
    row: vaxis.Window,
    label: []const u8,
    readout: []const u8,
    focused: bool,
    theme: zest.DefaultTheme,
) void {
    const label_w: u16 = 14;
    const readout_w: u16 = 8;
    if (row.width <= label_w + readout_w) return;
    zest.Text.draw(row.child(.{ .width = label_w }), label, zest.DefaultStyle{ .fg = .color_7 }, theme, .{});
    slider.draw(row.child(.{ .x_off = label_w, .width = row.width - label_w - readout_w }), focused, theme);
    zest.Text.draw(row.child(.{ .x_off = row.width - readout_w + 1 }), readout, zest.DefaultStyle{ .fg = .color_7 }, theme, .{});
}

/// Keys the forms tab takes before the global shortcuts: everything
/// the notes editor uses while it has focus, and the arrow and h/l
/// keys while a slider is the active control.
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
    const slider = activeFormSlider(state) orelse return null;
    const is_adjust = key.matches(vaxis.Key.left, .{}) or key.matches(vaxis.Key.right, .{}) or
        key.matches('h', .{}) or key.matches('l', .{});
    if (!is_adjust) return null;
    // Claimed even when the value is already at its limit: letting
    // the key through would switch tabs under the user's hand.
    _ = slider.handleKey(key);
    return .redraw;
}

fn activeFormSlider(state: *State) ?*zest.Slider(zest.Color) {
    return switch (state.forms.control) {
        .difficulty => &state.forms.difficulty,
        .turn_timer => &state.forms.turn_timer,
        .sound, .fog => null,
    };
}

pub fn updateFormsTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (!state.forms.focus.form.is(.options)) return .idle;
    const last: usize = @typeInfo(FormControl).@"enum".fields.len - 1;
    const index: usize = @intFromEnum(state.forms.control);
    if (key.matches('j', .{}) or key.matches(vaxis.Key.down, .{})) {
        state.forms.control = @enumFromInt(@min(index + 1, last));
        return .redraw;
    }
    if (key.matches('k', .{}) or key.matches(vaxis.Key.up, .{})) {
        state.forms.control = @enumFromInt(index -| 1);
        return .redraw;
    }
    if (key.matches(vaxis.Key.home, .{}) or key.matches(vaxis.Key.end, .{})) {
        if (activeFormSlider(state)) |slider| _ = slider.handleKey(key);
        return .redraw;
    }
    switch (state.forms.control) {
        .sound => if (state.forms.sound.handleKey(key)) announceCheckbox(state, .sound),
        .fog => if (state.forms.fog.handleKey(key)) announceCheckbox(state, .fog),
        .difficulty, .turn_timer => return .idle,
    }
    return .redraw;
}

fn announceCheckbox(state: *State, control: FormControl) void {
    const text = switch (control) {
        .sound => if (state.forms.sound.checked) "Sound on" else "Sound off",
        .fog => if (state.forms.fog.checked) "Fog of war on" else "Fog of war off",
        .difficulty, .turn_timer => return,
    };
    toast(state, .info, text);
}

pub fn mouseFormsTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    // Sliders go first: one being dragged owns the pointer even
    // after it leaves the track.
    if (state.forms.difficulty.handleMouse(mouse)) return selectFormControl(state, .difficulty);
    if (state.forms.turn_timer.handleMouse(mouse)) return selectFormControl(state, .turn_timer);
    const focused = panes.focusClickedPane(layout.forms_layout, &state.forms.focus, state.content_area, mouse);
    if (state.forms.sound.handleMouse(mouse)) {
        announceCheckbox(state, .sound);
        return selectFormControl(state, .sound);
    }
    if (state.forms.fog.handleMouse(mouse)) {
        announceCheckbox(state, .fog);
        return selectFormControl(state, .fog);
    }
    const edited = state.forms.notes.handleMouse(mouse);
    return if (focused or edited) .redraw else .idle;
}

/// Makes the clicked control the active one, so keys that follow act
/// on what the user just touched.
fn selectFormControl(state: *State, control: FormControl) zest.UpdateResult {
    state.forms.focus.form.set(.options);
    state.forms.control = control;
    return .redraw;
}
