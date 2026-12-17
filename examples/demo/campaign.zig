//! The Campaign tab: an order of battle, the orders for the turn, and
//! a chart of the standing on each front.
//!
//! Every choice here is an enum from the data file, so the radio
//! group, the dropdown, the end-turn dialog and the chart all take
//! their options and labels from one declaration. The dropdown's menu
//! and the dialog are modal: while either is open it takes every key
//! and click, which is why the app asks this tab whether one is open
//! before routing anything else.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const data = @import("data.zig");
const panes = @import("panes.zig");
const State = @import("state.zig").State;
const OrderControl = @import("state.zig").OrderControl;
const toast = @import("state.zig").toast;

// Keys of the orders pane. A keymap of its own, so its footer hint
// comes from the same table as its dispatch, as the global one does.
const OrdersAction = enum { step, end_turn };
const orders_keys = zest.Keymap(OrdersAction, &.{
    .{ .action = .step, .help = "Choose an order",
       .keys = &.{ .of('j'), .of('k'), .of(vaxis.Key.down), .of(vaxis.Key.up) },
       .hint = .{ .text = "choose", .keys = 2 } },
    .{ .action = .end_turn, .keys = &.{.of('e')}, .help = "End the turn",
       .hint = .{ .text = "end turn" } },
});

/// The tab's state at startup.
pub const initial_state: State.Campaign = .{
    .focus            = zest.Layout.focusStateInit(layout.campaign_layout),
    .control          = .stance,
    .forces           = blk: {
        var tree: zest.Tree(zest.Color, data.forces_nodes.len) = .{
            .label_style  = .{ .fg = .color_7 },
            .marker_style = .{ .fg = .color_4 },
            .widget_theme = zest.mocha_widget,
        };
        tree.expandAll(&data.forces_nodes);
        break :blk tree;
    },
    .stance           = .{
        .orientation        = .horizontal,
        .spacing            = 2,
        .mark_style         = .{ .focused = .{ .fg = .color_4, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_8 } },
        .label_style        = .{ .fg = .color_7 },
        .chosen_label_style = .{ .fg = .color_4, .text = .{ .bold = true } },
    },
    .weather          = .{
        .field_style     = .{ .focused = .{ .fg = .background, .bg = .color_4 }, .unfocused = .{ .fg = .color_7, .bg = .color_0 } },
        .menu_style      = .{ .fg = .color_7, .bg = .color_0 },
        .highlight_style = .{ .fg = .background, .bg = .color_4 },
        .border_style    = .{ .fg = .color_4 },
    },
    .end_turn_button  = .{
        .style = .{ .focused = .{ .fg = .background, .bg = .color_3, .text = .{ .bold = true } }, .unfocused = .{ .fg = .color_3 } },
    },
    .end_turn_confirm = .{
        .popup = .{
            .title          = " End turn ",
            .title_style    = .{ .fg = .background, .bg = .color_3, .text = .{ .bold = true } },
            .border_style   = .{ .fg = .color_3 },
            .body_style     = .{ .bg = .color_0 },
        },
        .message_style = .{ .fg = .color_7, .bg = .color_0 },
        .button_style  = .{ .focused = .{ .fg = .background, .bg = .color_3 }, .unfocused = .{ .fg = .color_7, .bg = .color_0 } },
    },
    .turn             = 1,
    .standing         = .init(.{ .ford = 4, .hill_fort = 6.5, .supply_road = 3 }),
};

pub fn campaignActiveFocus(state: *State) *zest.FocusStack {
    return zest.Layout.focusStateActiveFocus(layout.campaign_layout, &state.campaign.focus);
}

pub fn drawCampaignTab(state: *State, content_win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (content_win.width == 0 or content_win.height == 0) return;

    const p = zest.Layout.panelsFromState(layout.campaign_layout, content_win,
        .{ .x = 0, .y = 0, .width = content_win.width, .height = content_win.height },
        &state.campaign.focus);

    const forces = p.forces.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(p.forces.focused)) },
    });
    state.campaign.forces.draw(forces.child(.{ .x_off = 1, .width = forces.width -| 1 }), &data.forces_nodes, p.forces.focused, theme);

    const orders = p.orders.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(p.orders.focused)) },
    });
    drawOrders(state, orders, p.orders.focused, theme);

    const fronts = p.fronts.win.child(.{
        .border = .{ .where = .all, .style = theme.resolve(panes.border_styles.pick(false)) },
    });
    drawFronts(state, fronts, theme);

    const hint = if (p.forces.focused)
        " j/k: move  ·  h/l: close / open  ·  Tab: orders  ·  Ctrl-P: commands"
    else
        " " ++ orders_keys.hints ++ "  ←/→: stance  Enter: use  Tab: forces";
    zest.Text.draw(p.campaign_status.win, hint, zest.DefaultStyle{ .fg = .color_8 }, theme, .{});
}

fn drawOrders(state: *State, win: vaxis.Window, focused: bool, theme: zest.DefaultTheme) void {
    if (win.height < 7) return;
    const active = state.campaign.control;
    const heading = zest.DefaultStyle{ .fg = .color_8 };
    zest.Text.draw(panes.formRow(win, 0), "Stance", heading, theme, .{});
    state.campaign.stance.draw(panes.formRow(win, 1), focused and active == .stance, theme);
    zest.Text.draw(panes.formRow(win, 3), "Weather", heading, theme, .{});
    const field = panes.formRow(win, 4);
    const Field = @TypeOf(state.campaign.weather);
    state.campaign.weather.draw(field.child(.{ .width = Field.natural_width }), focused and active == .weather, theme);
    state.campaign.end_turn_button.draw(panes.formRow(win, 6), "End turn", focused and active == .end_turn, theme);
}

fn drawFronts(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    if (win.height < 3) return;
    const title = std.fmt.bufPrint(&state.campaign.fronts_title_buf, "Standing after turn {d}", .{state.campaign.turn}) catch "Standing";
    zest.Text.draw(panes.formRow(win, 0), title, zest.DefaultStyle{ .fg = .color_7, .text = .{ .bold = true } }, theme, .{});

    const Chart = zest.BarChart(zest.Color);
    var bars = Chart.barsOf(data.Front, state.campaign.standing);
    const colours = [_]zest.Color{ .color_4, .color_2, .color_5 };
    for (&bars, 0..) |*bar, i| {
        bar.text = std.fmt.bufPrint(&state.campaign.standing_bufs[i], "{d:.1}", .{bar.value}) catch "";
        bar.style = .{ .fg = colours[i % colours.len] };
    }
    const chart: Chart = .{ .max = data.standing_max, .label_style = .{ .fg = .color_7 }, .text_style = .{ .fg = .color_7 } };
    chart.draw(win.child(.{ .x_off = 1, .y_off = 2, .width = win.width -| 2 }), &bars, theme);
}

/// The weather menu and the end-turn dialog, drawn over everything
/// but the palette and toasts. Each is only ever open on the
/// campaign tab, because both hold every key and click until they
/// close.
pub fn drawCampaignOverlays(state: *State, win: vaxis.Window, theme: zest.DefaultTheme) void {
    state.campaign.weather.drawMenu(win, theme);
    if (!state.campaign.end_turn_confirm.isOpen()) return;
    const question = std.fmt.bufPrint(&state.campaign.question_buf, "End turn {d}?\nStance: {s}  ·  Weather: {s}", .{
        state.campaign.turn,
        zest.RadioGroup(zest.Color, data.Stance).label(state.campaign.stance.value),
        zest.Select(zest.Color, data.Weather).label(state.campaign.weather.value),
    }) catch "End the turn?";
    state.campaign.end_turn_confirm.draw(win, question, theme);
}

pub fn campaignModalOpen(state: *State) bool {
    return state.campaign.weather.is_open or state.campaign.end_turn_confirm.isOpen();
}

pub fn claimCampaignKey(state: *State, key: vaxis.Key) ?zest.UpdateResult {
    // An open dialog or menu holds every key until it closes.
    if (state.campaign.end_turn_confirm.isOpen()) return confirmResult(state, state.campaign.end_turn_confirm.handleKey(key));
    if (state.campaign.weather.is_open) return weatherResult(state, state.campaign.weather.handleKey(key));
    const sideways = key.matchesAny(&.{ 'h', 'l', vaxis.Key.left, vaxis.Key.right }, .{});
    if (!sideways) return null;
    // Sideways keys open and close branches of the tree and move the
    // stance; letting them through would switch tabs instead.
    if (state.campaign.focus.campaign.is(.forces)) {
        _ = state.campaign.forces.handleKey(key, &data.forces_nodes);
        return .redraw;
    }
    if (state.campaign.control != .stance) return null;
    if (state.campaign.stance.handleKey(key)) announceStance(state);
    return .redraw;
}

pub fn updateCampaignTab(state: *State, key: vaxis.Key) zest.UpdateResult {
    if (state.campaign.focus.campaign.is(.forces)) {
        return if (state.campaign.forces.handleKey(key, &data.forces_nodes)) .redraw else .idle;
    }
    if (orders_keys.match(key)) |action| switch (action) {
        .step => {
            const forward = key.matchesAny(&.{ 'j', vaxis.Key.down }, .{});
            const last: usize = @typeInfo(OrderControl).@"enum".fields.len - 1;
            const index: usize = @intFromEnum(state.campaign.control);
            state.campaign.control = @enumFromInt(if (forward) @min(index + 1, last) else index -| 1);
            return .redraw;
        },
        .end_turn => {
            state.campaign.end_turn_confirm.open();
            return .redraw;
        },
    };
    switch (state.campaign.control) {
        .stance => return .idle,
        .weather => return weatherResult(state, state.campaign.weather.handleKey(key)) orelse .idle,
        .end_turn => {
            if (!state.campaign.end_turn_button.handleKey(key)) return .idle;
            state.campaign.end_turn_confirm.open();
            return .redraw;
        },
    }
}

pub fn mouseCampaignTab(state: *State, mouse: vaxis.Mouse) zest.UpdateResult {
    if (state.campaign.end_turn_confirm.isOpen()) return confirmResult(state, state.campaign.end_turn_confirm.handleMouse(mouse));
    if (state.campaign.weather.is_open) {
        // Pointer motion over the menu changes nothing on screen.
        if (mouse.type == .motion) return .idle;
        return weatherResult(state, state.campaign.weather.handleMouse(mouse)) orelse .idle;
    }
    const focused = panes.focusClickedPane(layout.campaign_layout, &state.campaign.focus, state.content_area, mouse);
    if (state.campaign.forces.handleMouse(mouse, &data.forces_nodes)) return .redraw;
    if (state.campaign.stance.handleMouse(mouse)) {
        announceStance(state);
        return selectOrder(state, .stance);
    }
    if (state.campaign.weather.handleMouse(mouse) != .ignored) return selectOrder(state, .weather);
    if (state.campaign.end_turn_button.handleMouse(mouse)) {
        state.campaign.end_turn_confirm.open();
        return selectOrder(state, .end_turn);
    }
    return if (focused) .redraw else .idle;
}

/// Makes the clicked control the active one, so keys that follow act
/// on what the user just touched.
fn selectOrder(state: *State, control: OrderControl) zest.UpdateResult {
    state.campaign.focus.campaign.set(.orders);
    state.campaign.control = control;
    return .redraw;
}

fn confirmResult(state: *State, outcome: zest.ConfirmOutcome(data.EndTurn)) zest.UpdateResult {
    switch (outcome) {
        .ignored => return .idle,
        .handled, .dismissed => return .redraw,
        .answered => |answer| switch (answer) {
            .end_turn => resolveTurn(state),
            .keep_planning => {},
        },
    }
    return .redraw;
}

fn weatherResult(state: *State, outcome: zest.SelectOutcome) ?zest.UpdateResult {
    switch (outcome) {
        .ignored => return null,
        .handled => return .redraw,
        .changed => {
            var buf: [40]u8 = undefined;
            const label = zest.Select(zest.Color, data.Weather).label(state.campaign.weather.value);
            toast(state, .info, std.fmt.bufPrint(&buf, "Weather: {s}", .{label}) catch label);
            return .redraw;
        },
    }
}

fn announceStance(state: *State) void {
    var buf: [40]u8 = undefined;
    const label = zest.RadioGroup(zest.Color, data.Stance).label(state.campaign.stance.value);
    toast(state, .info, std.fmt.bufPrint(&buf, "Stance: {s}", .{label}) catch label);
}

/// Moves each front's standing by the stance, damped by the weather,
/// with a per-front swing so the fronts do not move in lockstep.
fn resolveTurn(state: *State) void {
    const push: f32 = switch (state.campaign.stance.value) {
        .advance => 1.5,
        .hold => 0.5,
        .withdraw => -1.0,
    };
    const damping: f32 = switch (state.campaign.weather.value) {
        .clear => 1.0,
        .rain => 0.7,
        .fog => 0.5,
        .storm => 0.3,
    };
    const turn: f32 = @floatFromInt(state.campaign.turn);
    inline for (comptime std.enums.values(data.Front), 0..) |front, i| {
        const swing = @sin(turn * @as(f32, @floatFromInt(i + 2)));
        const next = state.campaign.standing.get(front) + push * damping + swing;
        state.campaign.standing.set(front, std.math.clamp(next, 0, data.standing_max));
    }
    var buf: [40]u8 = undefined;
    toast(state, .success, std.fmt.bufPrint(&buf, "Turn {d} ended", .{state.campaign.turn}) catch "Turn ended");
    state.campaign.turn +|= 1;
}
