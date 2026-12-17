//! The demo's state: one struct holding every widget and buffer the
//! tabs use, and the few helpers more than one tab needs.
//!
//! The whole state is a single value the app owns for its lifetime,
//! sized at compile time. Text the screen shows is formatted into
//! buffers kept here rather than allocated, because the screen holds
//! on to the text until the frame is rendered, after the code that
//! formatted it has returned.

const std = @import("std");
const vaxis = @import("vaxis");
const zest = @import("zest");
const layout = @import("layout.zig");
const data = @import("data.zig");

// The options pane's controls, in the order j/k steps through them.
pub const FormControl = enum { sound, fog, difficulty, turn_timer };

// The orders pane's controls, in the order j/k steps through them.
pub const OrderControl = enum { stance, weather, end_turn };

pub const State = struct {
    focus:             layout.ShowcaseFocus,
    files_list:        zest.DefaultList,
    color_scheme:      vaxis.Color.Scheme,
    /// Advanced by .tick events; wraps at 1.0 — drives the progress widget.
    progress_fraction: f32,
    /// Stepped to the next frame on every .tick; renders in the footer.
    spinner:           zest.Spinner(zest.Color),
    /// Ring of recent progress_fraction samples — drives the log-pane
    /// sparkline. New samples shift in from the right on every .tick. The
    /// O(N) shift is a demo simplification for clarity; production code
    /// should use a ring buffer with a write index.
    progress_history:  [80]f32,
    /// True when NO_COLOR is set in the environment at startup. Drives
    /// the draw-time theme selection.
    no_color:          bool,
    /// Per-frame buffer backing the progress bar's overlaid label. Lives
    /// on State because the formatted slice has to outlive the frame
    /// (vaxis reads graphemes at render time). Written from draw() each
    /// frame; safe because App.run calls draw synchronously between
    /// events and no second writer exists in the demo's threading model.
    progress_text_buf: [8]u8,
    /// Same constraints as progress_text_buf — overwritten every frame.
    gauge_text_buf:    [8]u8,
    /// Backing buffers for the showcase gallery's per-bar labels.
    /// Same lifetime rules as the other text buffers.
    showcase_label_bufs: [3][8]u8,
    /// Display-only Table for the showcase gallery. Carries its own
    /// selection state so the focused-row highlight stays consistent
    /// across frames; the demo doesn't currently route keys to it,
    /// so the selection is a static demonstration.
    showcase_table:      zest.Table(zest.Color),
    /// Free-running tick count used for showcase spinners. Driving them
    /// off `spinner.frame_index` would tie them to the footer braille
    /// spinner's 10-frame modulo and rotate the 4-frame sets at 2.5 Hz
    /// (uncomfortably fast). A separate u32 counter divided by 4 gives
    /// ~0.6 Hz rotations — comfortable to look at — while the footer
    /// keeps its full ~1 Hz braille smoothness.
    tick_counter:      u32,
    /// Top-level tab strip switching between the showcase and the
    /// dashboard views. `handleKey` advances on h/l or ←/→.
    tab:               zest.Tab(zest.Color),
    /// Focus state for the dashboard tab — separate from the
    /// showcase tab's focus so each tab keeps its own selection /
    /// active-domain across switches.
    dashboard_focus:   layout.DashboardFocus,
    /// Process table for the dashboard tab. Same selection +
    /// scroll model as the sidebar list; j/k routes here when the
    /// dashboard tab is active.
    dashboard_table:   zest.Table(zest.Color),
    /// Per-row cell buffers backing the process table's formatted
    /// numeric fields (PID, CPU%, MEM%). One buffer per row per
    /// numeric column; `formatProcessRows` writes into these each
    /// frame from `draw()`.
    process_row_buf:    [data.processes.len][3][12]u8,
    /// Slice-of-slices staging area — `formatProcessRows` fills
    /// this with per-cell string slices pointing into
    /// `process_row_buf`, then hands the outer slice to Table.draw.
    process_row_slices: [data.processes.len][4][]const u8,
    /// Outer row-pointer slice consumed by Table. Populated by
    /// `formatProcessRows`.
    process_rows:       [data.processes.len][]const []const u8,
    /// Mock CPU and RAM fractions, walked by .tick.
    cpu_fraction:      f32,
    ram_fraction:      f32,
    /// Mock network throughput history (right-edge anchored), shifted
    /// one sample per tick.
    net_history:       [80]f32,
    /// Per-frame scratch buffers for the dashboard's gauge / sparkline
    /// labels. Same draw-time-write lifetime as the showcase buffers.
    cpu_label_buf:     [16]u8,
    ram_label_buf:     [16]u8,
    net_label_buf:     [32]u8,
    /// Help popup overlaid on top of the active tab when open.
    /// Toggled with `?`; Esc closes. The popup body renders a
    /// keybinding cheatsheet inside `drawHelpPopup`.
    help_popup:        zest.Popup(zest.Color),
    /// Search popup for jumping the sidebar files list to a
    /// matching entry. Opened with `/`; Enter jumps to the first
    /// match and closes; Esc closes without changing selection.
    /// Composes Popup + TextInput — the popup body renders the
    /// text input on its top inner row.
    search_popup:      zest.Popup(zest.Color),
    search_input:      zest.TextInput(zest.Color, 64),
    /// Screen region the active tab's content was last drawn into.
    /// Mouse handlers pass it to `Layout.paneAt` to find the pane
    /// under the pointer, since update has no window to ask.
    content_area:      zest.HitArea,
    /// Focus state for the log tab.
    log_focus:         layout.LogFocus,
    /// Event log text, newline-terminated lines in
    /// `log_buf[0..log_len]`. Appended to by `.tick`; see
    /// `appendLog` for how it stays bounded.
    log_buf:           [data.log_capacity]u8,
    log_len:           usize,
    /// Scroll / wrap / follow state for the log tab's TextView.
    log_view:          zest.TextView(zest.Color),
    /// Draw-time scratch for the log status strip. Same lifetime
    /// rules as the other label buffers.
    log_status_buf:    [64]u8,
    /// Colour ranges for the log, rebuilt from the text on every
    /// draw. Rebuilding is cheaper to get right than keeping stored
    /// ranges in step with lines dropped from the front of the log.
    log_spans:         [data.log_span_capacity]zest.TextView(zest.Color).Span,
    /// Source of timestamps for toast expiry.
    io:                std.Io,
    /// Focus state for the forms tab.
    forms_focus:       layout.FormsFocus,
    /// Which control in the options pane keys act on.
    form_control:      FormControl,
    sound:             zest.Checkbox(zest.Color),
    fog:               zest.Checkbox(zest.Color),
    difficulty:        zest.Slider(zest.Color),
    turn_timer:        zest.Slider(zest.Color),
    /// Draw-time scratch for the two slider readouts.
    slider_value_bufs: [2][16]u8,
    notes:             zest.TextArea(zest.Color, data.notes_capacity),
    /// Focus state for the campaign tab.
    campaign_focus:    layout.CampaignFocus,
    /// Which control in the orders pane keys act on.
    order_control:     OrderControl,
    forces:            zest.Tree(zest.Color, data.forces_nodes.len),
    stance:            zest.RadioGroup(zest.Color, data.Stance),
    weather:           zest.Select(zest.Color, data.Weather),
    end_turn_button:   zest.Button(zest.Color),
    end_turn_confirm:  zest.Confirm(zest.Color, data.EndTurn),
    turn:              u16,
    standing:          std.EnumArray(data.Front, f32),
    /// Draw-time scratch for each front's readout.
    standing_bufs:     [@typeInfo(data.Front).@"enum".fields.len][8]u8,
    /// Draw-time scratch for the chart's heading and the dialog's
    /// question. Separate because screen cells point into the text
    /// until the frame is rendered, so one buffer cannot serve two
    /// strings in the same frame.
    fronts_title_buf:  [48]u8,
    question_buf:      [96]u8,
    palette:           zest.CommandPalette(zest.Color, data.palette_entries.len),
    toasts:            zest.Toast(zest.Color, 4),
    /// What Tab cycles while a modal is open: a single slot, so the
    /// panes behind the modal keep their focus.
    modal_focus:       zest.FocusStack,
};

/// Shows a short notice, stamped now so it expires on time.
pub fn toast(state: *State, kind: zest.ToastKind, text: []const u8) void {
    state.toasts.show(kind, text, std.Io.Timestamp.now(state.io, .awake));
}
