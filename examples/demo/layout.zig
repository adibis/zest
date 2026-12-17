//! The demo's layouts, one per tab, and the focus state each derives.
//!
//! Everything a tab shows is placed by one of these comptime trees, so
//! this file is the place to read how the screen is divided and which
//! panes take focus. It holds geometry only: what is drawn in each
//! pane, and how keys reach it, lives with the tab that owns the pane.
//!
//! The frame around every tab (header, tab strip, footer) is not a
//! layout here. Its rows are fixed and nothing in it takes focus, so
//! the app's draw function cuts it by hand and hands each tab the
//! window that is left.

const zest = @import("zest");

// Showcase tab body — a sidebar of four list panes beside the widget
// gallery. The two sides are separate focus domains, so Tab cycles
// within whichever side is active and Ctrl-W swaps sides; a single
// domain would make Tab walk through all five focusable panes in one
// ring.
pub const showcase_layout = zest.vsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "sidebar",
            .direction = zest.Direction.vertical,
            .size      = .{ .percent = 25 },
            .children  = &.{
                zest.pane(.{ .id = "files",    .size = .{ .fraction = 1 } }),
                zest.pane(.{ .id = "branches", .size = .{ .fraction = 1 } }),
                zest.pane(.{ .id = "commits",  .size = .{ .fraction = 1 } }),
                zest.pane(.{ .id = "stash",    .size = .{ .fraction = 1 } }),
            },
        }),
        zest.domain(.{
            .id        = "main",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "showcase", .size = .{ .fraction = 1 } }),
                // Bottom strip: progress + sparkline stacked on the
                // left, a thin vertical gauge on the right. Total
                // strip is 6 rows tall — progress and log each take
                // 3 rows (one content row plus borders); the gauge
                // takes 6 columns (four inner cols, enough for the
                // "100%" worst-case label).
                zest.vsplit(.{
                    .size     = .{ .fixed = 6 },
                    .children = &.{
                        zest.hsplit(.{
                            .size     = .{ .fraction = 1 },
                            .children = &.{
                                zest.pane(.{ .id = "progress", .size = .{ .fixed = 3 }, .border = true, .focusable = false }),
                                zest.pane(.{ .id = "log",      .size = .{ .fixed = 3 }, .border = true, .focusable = false }),
                            },
                        }),
                        zest.pane(.{ .id = "loading", .size = .{ .fixed = 6 }, .border = true, .focusable = false }),
                    },
                }),
            },
        }),
    },
});

pub const ShowcaseFocus = zest.Layout.FocusStateType(showcase_layout);

// Dashboard tab body — overview / network header strips and a
// process table inside a focus domain so the table picks up
// `focused = true` on its pane when the tab is active.
pub const dashboard_layout = zest.hsplit(.{
    .children = &.{
        zest.pane(.{ .id = "overview", .size = .{ .fixed = 5 }, .border = true, .focusable = false }),
        zest.pane(.{ .id = "network",  .size = .{ .fixed = 6 }, .border = true, .focusable = false }),
        zest.domain(.{
            .id        = "body",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "processes", .size = .{ .fraction = 1 }, .border = true }),
            },
        }),
    },
});

pub const DashboardFocus = zest.Layout.FocusStateType(dashboard_layout);

// Log tab body — the event log fills the tab, with a one-row status
// strip underneath reporting follow / wrap state. The log sits in a
// focus domain for the same reason the process table does: so its
// border picks up the focused style while the tab is active.
pub const log_layout = zest.hsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "body",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "events", .size = .{ .fraction = 1 } }),
            },
        }),
        zest.pane(.{ .id = "log_status", .size = .{ .fixed = 1 }, .focusable = false }),
    },
});

pub const LogFocus = zest.Layout.FocusStateType(log_layout);

// Forms tab body — a block of option controls above a notes editor,
// both in one domain so Tab moves between them, and a hint strip
// underneath. The options pane is fixed-height because its controls
// are; the editor takes whatever room is left.
pub const forms_layout = zest.hsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "form",
            .direction = zest.Direction.vertical,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "options", .size = .{ .fixed = 7 } }),
                zest.pane(.{ .id = "notes",   .size = .{ .fraction = 1 } }),
            },
        }),
        zest.pane(.{ .id = "forms_status", .size = .{ .fixed = 1 }, .focusable = false }),
    },
});

pub const FormsFocus = zest.Layout.FocusStateType(forms_layout);

// Campaign tab body — the order of battle, the orders pane and the
// standing on each front side by side, in one domain so Tab moves
// between the two panes that take keys. The chart only shows state,
// so it never takes focus. The first two panes are fixed so the chart
// gets every column the terminal adds: the tree needs little room
// even at its deepest, and 40 columns hold the three stance choices
// on one row inside the border.
pub const campaign_layout = zest.hsplit(.{
    .children = &.{
        zest.domain(.{
            .id        = "campaign",
            .direction = zest.Direction.horizontal,
            .size      = .{ .fraction = 1 },
            .children  = &.{
                zest.pane(.{ .id = "forces", .size = .{ .fixed = 26 } }),
                zest.pane(.{ .id = "orders", .size = .{ .fixed = 40 } }),
                zest.pane(.{ .id = "fronts", .size = .{ .fraction = 1 }, .focusable = false }),
            },
        }),
        zest.pane(.{ .id = "campaign_status", .size = .{ .fixed = 1 }, .focusable = false }),
    },
});

pub const CampaignFocus = zest.Layout.FocusStateType(campaign_layout);
