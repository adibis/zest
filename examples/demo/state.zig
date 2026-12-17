//! The demo's state: one struct holding the frame's widgets, with
//! each tab's own widgets and buffers grouped under the tab's name,
//! and the few helpers more than one tab needs.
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

pub const State = struct {
    /// Source of timestamps for toast expiry.
    io:                std.Io,
    /// True when NO_COLOR is set in the environment at startup. Drives
    /// the draw-time theme selection.
    no_color:          bool,
    color_scheme:      vaxis.Color.Scheme,
    /// The demo's clock, counted in ticks; every tab's mock data steps
    /// from it. The gallery spinners run off it too: driving them from
    /// the footer spinner's frame would tie them to its 10-frame cycle
    /// and rotate the 4-frame sets at 2.5 Hz (uncomfortably fast). A
    /// count divided by 4 gives ~0.6 Hz rotations — comfortable to look
    /// at — while the footer keeps its full ~1 Hz braille smoothness.
    tick_counter:      u32,
    /// Stepped to the next frame on every tick; renders in the footer.
    spinner:           zest.Spinner(zest.Color),
    /// Top-level tab strip switching between the demo's views. It
    /// moves on h/l or ←/→.
    tab:               zest.Tab(zest.Color),
    /// Screen region the active tab's content was last drawn into.
    /// Mouse handlers use it to find the pane under the pointer,
    /// since an update has no window to ask.
    content_area:      zest.HitArea,
    /// Help popup overlaid on top of the active tab when open.
    /// Toggled with `?`; Esc closes. The popup body renders a
    /// cheatsheet of every key the demo responds to.
    help_popup:        zest.Popup(zest.Color),
    /// Search popup for jumping the sidebar files list to a
    /// matching entry. Opened with `/`; Enter jumps to the first
    /// match and closes; Esc closes without changing selection.
    /// Composes Popup + TextInput — the popup body renders the
    /// text input on its top inner row.
    search_popup:      zest.Popup(zest.Color),
    search_input:      zest.TextInput(zest.Color, 64),
    palette:           zest.CommandPalette(zest.Color, data.palette_entries.len),
    toasts:            zest.Toast(zest.Color, 4),
    /// What Tab cycles while a modal is open: a single slot, so the
    /// panes behind the modal keep their focus.
    modal_focus:       zest.FocusStack,

    // Each tab's own state. Its starting values live in the tab's file.
    showcase:          Showcase,
    dashboard:         Dashboard,
    log:               Log,
    forms:             Forms,
    campaign:          Campaign,

    /// The Showcase tab's own state.
    pub const Showcase = struct {
        focus:             layout.ShowcaseFocus,
        files_list:        zest.DefaultList,
        /// Advanced by every tick; wraps at 1.0 — drives the progress widget.
        progress_fraction: f32,
        /// Recent progress samples, drawn by the bottom strip's
        /// sparkline. New samples shift in from the right on every tick.
        /// Shifting the whole array is a demo simplification for clarity;
        /// production code would use a ring buffer with a write index.
        progress_history:  [80]f32,
        /// Draw-time scratch for the bottom strip's progress and gauge
        /// labels and the gallery's bar labels.
        progress_text_buf: [8]u8 = undefined,
        gauge_text_buf:    [8]u8 = undefined,
        label_bufs:        [3][8]u8 = undefined,
        /// Display-only table for the gallery. Carries its own
        /// selection state so the focused-row highlight stays consistent
        /// across frames; the demo doesn't currently route keys to it,
        /// so the selection is a static demonstration.
        table:             zest.Table(zest.Color),
    };

    /// The Dashboard tab's own state.
    pub const Dashboard = struct {
        /// Each tab keeps its own focus, so a tab switch leaves every
        /// tab's selection where it was.
        focus:              layout.DashboardFocus,
        /// The process table, with the same selection and scrolling
        /// as the files list.
        table:              zest.Table(zest.Color),
        /// Per-row cell buffers backing the process table's formatted
        /// numeric fields (PID, CPU%, MEM%). One buffer per row per
        /// numeric column, rewritten on every draw.
        process_row_buf:    [data.processes.len][3][12]u8 = undefined,
        /// Each row's cells as text, pointing into the buffers above;
        /// the table draws from these.
        process_row_slices: [data.processes.len][4][]const u8 = undefined,
        /// The rows themselves, in the shape the table takes.
        process_rows:       [data.processes.len][]const []const u8 = undefined,
        /// Mock CPU and RAM fractions, walked by the tick.
        cpu_fraction:       f32,
        ram_fraction:       f32,
        /// Mock network throughput history (right-edge anchored), shifted
        /// one sample per tick.
        net_history:        [80]f32,
        /// Draw-time scratch for the gauge and sparkline labels.
        cpu_label_buf:      [16]u8 = undefined,
        ram_label_buf:      [16]u8 = undefined,
        net_label_buf:      [32]u8 = undefined,
    };

    /// The Log tab's own state.
    pub const Log = struct {
        focus:      layout.LogFocus,
        /// Event log text, as newline-terminated lines up to the length
        /// below. The tick appends to it; the tab drops the oldest
        /// lines when it fills, so it stays bounded.
        buf:        [data.log_capacity]u8 = undefined,
        len:        usize,
        /// Whether the view scrolls, wraps and follows new lines.
        view:       zest.TextView(zest.Color),
        /// Draw-time scratch for the log status strip. Same lifetime
        /// rules as the other label buffers.
        status_buf: [64]u8 = undefined,
        /// Colour ranges for the log, rebuilt from the text on every
        /// draw. Rebuilding is cheaper to get right than keeping stored
        /// ranges in step with lines dropped from the front of the log.
        spans:      [data.log_span_capacity]zest.TextView(zest.Color).Span = undefined,
    };

    /// The Forms tab's own state.
    pub const Forms = struct {
        /// The options pane's controls, in the order j/k steps through them.
        pub const Control = enum { sound, fog, difficulty, turn_timer };

        focus:             layout.FormsFocus,
        /// Which control in the options pane keys act on.
        control:           Control,
        sound:             zest.Checkbox(zest.Color),
        fog:               zest.Checkbox(zest.Color),
        difficulty:        zest.Slider(zest.Color),
        turn_timer:        zest.Slider(zest.Color),
        /// Draw-time scratch for the two slider readouts.
        slider_value_bufs: [2][16]u8 = undefined,
        notes:             zest.TextArea(zest.Color, data.notes_capacity),
    };

    /// The Campaign tab's own state.
    pub const Campaign = struct {
        /// The orders pane's controls, in the order j/k steps through them.
        pub const Control = enum { stance, weather, end_turn };

        focus:            layout.CampaignFocus,
        /// Which control in the orders pane keys act on.
        control:          Control,
        forces:           zest.Tree(zest.Color, data.forces_nodes.len),
        stance:           zest.RadioGroup(zest.Color, data.Stance),
        weather:          zest.Select(zest.Color, data.Weather),
        end_turn_button:  zest.Button(zest.Color),
        end_turn_confirm: zest.Confirm(zest.Color, data.EndTurn),
        turn:             u16,
        standing:         std.EnumArray(data.Front, f32),
        /// Draw-time scratch for each front's readout.
        standing_bufs:    [@typeInfo(data.Front).@"enum".fields.len][8]u8 = undefined,
        /// Draw-time scratch for the chart's heading and the dialog's
        /// question. Separate because screen cells point into the text
        /// until the frame is rendered, so one buffer cannot serve two
        /// strings in the same frame.
        fronts_title_buf: [48]u8 = undefined,
        question_buf:     [96]u8 = undefined,
    };
};

/// Shows a short notice, stamped now so it expires on time.
pub fn toast(state: *State, kind: zest.ToastKind, text: []const u8) void {
    state.toasts.show(kind, text, std.Io.Timestamp.now(state.io, .awake));
}
