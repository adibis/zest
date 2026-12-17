//! The demo's mock data and fixed sets.
//!
//! Everything here stands in for what a real app would read from the
//! world: files, processes, log events, an order of battle. Keeping it
//! apart from the layouts and the drawing code means swapping in real
//! sources touches this file and the code that formats it, nothing
//! else. The capacities here size the bounded buffers that let the
//! demo run without allocating; each says what happens when it fills.

const std = @import("std");
const zest = @import("zest");

// The demo's tabs, in the order the tab strip shows them.
pub const Tab = enum { showcase, dashboard, log, forms, campaign };

// Each tab's name on the strip and in the palette. Keyed by tab, so
// a tab added to the enum without a name here fails to compile.
pub const tab_labels = std.EnumArray(Tab, []const u8).init(.{
    .showcase  = "Showcase",
    .dashboard = "Dashboard",
    .log       = "Log",
    .forms     = "Forms",
    .campaign  = "Campaign",
});

// Everything the command palette offers. Labels are what the user
// searches; the action is what the demo does with a pick. The tab
// entries are generated from the tab names so a new tab shows up in
// the palette without a second edit.
pub const PaletteAction = union(enum) { tab: usize, toggle_wrap, help, quit };
pub const PaletteEntry = struct { label: []const u8, action: PaletteAction };
pub const palette_entries = blk: {
    const others = [_]PaletteEntry{
        .{ .label = "Toggle log wrap", .action = .toggle_wrap },
        .{ .label = "Show help",       .action = .help        },
        .{ .label = "Quit",            .action = .quit        },
    };
    const names = tab_labels.values;
    var arr: [names.len + others.len]PaletteEntry = undefined;
    for (names, 0..) |name, i| arr[i] = .{ .label = "Go to " ++ name, .action = .{ .tab = i } };
    for (others, names.len..) |e, i| arr[i] = e;
    break :blk arr;
};
pub const palette_labels = blk: {
    var arr: [palette_entries.len][]const u8 = undefined;
    for (palette_entries, 0..) |e, i| arr[i] = e.label;
    break :blk arr;
};

// Entries for the showcase sidebar's files list.
pub const files_items = [_][]const u8{
    "src/main.zig",
    "src/core/app.zig",
    "src/core/focus.zig",
    "src/core/memory.zig",
    "src/core/theme.zig",
    "src/layout/blueprint.zig",
    "src/layout/rect.zig",
    "src/layout/size.zig",
    "src/layout/solver.zig",
    "src/widgets/box.zig",
    "src/widgets/list.zig",
    "src/widgets/text.zig",
};

// Rows for the showcase gallery's sample table.
pub const showcase_table_rows = [_][]const []const u8{
    &.{ "ProgressBar(C)", "1",  "sub-cell precision"   },
    &.{ "Gauge(C)",       "1",  "horizontal / vertical" },
    &.{ "Spinner(C)",     "8",  "frame sets"           },
};

// Mock peak network throughput in KB/s: the network history holds
// fractions of it, so the readout can show a rate. Adjust when
// swapping in real measurements.
pub const net_peak_kbps: f32 = 200.0;

// Mock process snapshot for the dashboard tab. Typed as a struct
// so each value is readable where it is declared; the dashboard
// formats it into the rows of text the table draws.
//
// Swap for a real process reader when adapting; the formatting step
// then turns real numbers into the same on-screen strings.
pub const Process = struct {
    pid:     u32,
    name:    []const u8,
    cpu_pct: f32,
    mem_pct: f32,
};

pub const processes = [_]Process{
    .{ .pid = 1234, .name = "zest",         .cpu_pct = 18.4, .mem_pct =  1.2 },
    .{ .pid = 5678, .name = "ghostty",      .cpu_pct = 12.1, .mem_pct =  2.4 },
    .{ .pid =   91, .name = "kernel_task",  .cpu_pct =  8.7, .mem_pct =  0.1 },
    .{ .pid = 2901, .name = "WindowServer", .cpu_pct =  6.5, .mem_pct =  3.2 },
    .{ .pid = 4023, .name = "Slack",        .cpu_pct =  3.8, .mem_pct =  4.8 },
    .{ .pid = 7720, .name = "firefox",      .cpu_pct =  2.9, .mem_pct = 12.4 },
    .{ .pid =   88, .name = "launchd",      .cpu_pct =  0.4, .mem_pct =  0.0 },
    .{ .pid =   93, .name = "syslogd",      .cpu_pct =  0.2, .mem_pct =  0.0 },
};

// The game options the Forms tab edits. The form is built from this
// struct: each field's type picks its control, and the declaration
// below gives the sliders their ranges and makes the map size a
// dropdown, since a row of five sizes would crowd the pane.
pub const Speed = enum { slow, normal, fast };
pub const MapSize = enum { tiny, small, medium, large, huge };
pub const GameOptions = struct {
    sound_effects: bool    = false,
    fog_of_war:    bool    = false,
    game_speed:    Speed   = .normal,
    map_size:      MapSize = .medium,
    difficulty:    u8      = 3,
    turn_timer:    u16     = 45,

    pub const form = .{
        .map_size   = .{ .control = .select },
        .difficulty = .{ .min = 1, .max = 5, .suffix = " of 5" },
        .turn_timer = .{ .min = 0, .max = 120, .step = 15, .suffix = " s" },
    };
};

// The campaign's fixed sets. Each is an enum, so the radio group,
// the select, the dialog and the chart all take their options,
// labels and order straight from these declarations.
pub const Front = enum { ford, hill_fort, supply_road };
pub const Stance = enum { advance, hold, withdraw };
pub const Weather = enum { clear, rain, fog, storm };
pub const EndTurn = enum { end_turn, keep_planning };

// The order of battle the campaign tree shows, depth first, each
// node with its depth below the root.
pub const forces_nodes = [_]zest.TreeNode{
    .{ .label = "First army",   .depth = 0 },
    .{ .label = "Vanguard",     .depth = 1 },
    .{ .label = "Scouts",       .depth = 2 },
    .{ .label = "Sappers",      .depth = 2 },
    .{ .label = "Main body",    .depth = 1 },
    .{ .label = "Heavy foot",   .depth = 2 },
    .{ .label = "Archers",      .depth = 2 },
    .{ .label = "Reserve",      .depth = 1 },
    .{ .label = "Allied host",  .depth = 0 },
    .{ .label = "Cavalry",      .depth = 1 },
    .{ .label = "Battle mages", .depth = 1 },
};

// Highest standing a front can reach; the chart's fixed scale, so
// bars keep their meaning from turn to turn.
pub const standing_max: f32 = 10;

// Room for the notes editor. Enough for a few paragraphs; the editor
// refuses input past it rather than allocating.
pub const notes_capacity: usize = 1024;

// Upper bound on styled ranges for one log draw. Two per line covers a
// full log of short lines; past it the remaining lines draw unstyled.
pub const log_span_capacity: usize = 1024;

// Byte capacity of the demo's event log. When an append would
// overflow, the oldest lines are dropped — a bounded log is what a
// long-running app would keep anyway, and it keeps State fixed-size.
pub const log_capacity: usize = 16 * 1024;

// Mock event sources and messages the tick handler cycles through.
// A few messages are deliberately long so toggling wrap (w) has
// something to show on a normal-width terminal.
pub const log_sources = [_][]const u8{ "scheduler", "worker-1", "worker-2", "http", "cache" };
pub const log_messages = [_][]const u8{
    "job queued",
    "batch processed in 23 ms",
    "GET /api/v1/status 200",
    "cache hit ratio 0.93 over the last 1000 lookups",
    "retrying upstream request after a 502 from the origin; backoff is 250 ms and this is attempt 2 of 5",
    "heartbeat ok",
    "compacted 12 segments into 3, reclaiming 41 MiB of disk; next compaction scheduled in 10 minutes",
};
