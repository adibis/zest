//! Application entry point and event loop.
//!
//! App owns the three resources that make a terminal application run:
//! the TTY (raw terminal device), the Vaxis instance (rendering engine),
//! and the FrameArena (per-frame allocator). The user provides an update
//! function; App drives everything else.

const std = @import("std");
const vaxis = @import("vaxis");
const FrameArena = @import("memory.zig").FrameArena;
const Focus      = @import("focus.zig").Focus;
const FocusStack = @import("focus.zig").FocusStack;

pub const Event = union(enum) {
    key_press:    vaxis.Key,
    mouse:        vaxis.Mouse,
    winsize:      vaxis.Winsize,
    focus_in,
    focus_out,
    focus_changed,
    /// Terminal reported its color scheme (dark/light). Fired once at startup
    /// if the terminal supports OSC color scheme queries, and again on change.
    color_scheme: vaxis.Color.Scheme,
    /// Fired periodically when App.run is started with a non-null
    /// `tick_interval` in RunOpts. Apps use this to drive time-based UI
    /// updates — animated progress, blinking cursors, polling external state —
    /// without running their own thread. Cadence is best-effort at the
    /// producer: the event queue is bounded, so ticks can be dropped under
    /// sustained load. Widgets that step state per-tick (Spinner.advance,
    /// animation steps) should treat each tick as "at least this much time
    /// has passed" rather than as exact wall-clock samples.
    tick,
};

pub const UpdateResult = enum { redraw, quit, idle };

pub const RunOpts = struct {
    /// Interval between automatic `.tick` events. `null` (the default)
    /// disables ticks; the event loop only wakes on terminal events. A
    /// non-null value spawns a worker that posts a `.tick` at the given
    /// cadence; the worker is cancelled and joined before App.run returns,
    /// so shutdown latency is bounded by the time it takes std.Io.sleep to
    /// observe cancellation (typically microseconds).
    tick_interval: ?std.Io.Duration = null,
    /// Ask the terminal to report mouse presses, releases, drags,
    /// wheel ticks and plain pointer motion as `.mouse` events. Off
    /// by default because mouse reporting takes over the terminal's
    /// own text selection (most terminals restore it with Shift
    /// held), which apps that don't handle the mouse shouldn't pay
    /// for. Motion arrives on every cell the pointer crosses, so
    /// `update` should return `.idle` for the motion it doesn't use
    /// rather than redrawing on each one. Coordinates arrive
    /// in cells even on terminals that report pixels — vaxis converts
    /// them before the event is posted. Reporting is switched off
    /// again when the App is deinitialised.
    mouse: bool = false,
};

pub const App = struct {
    io: std.Io,
    alloc: std.mem.Allocator,
    tty: vaxis.Tty,
    vx: vaxis.Vaxis,
    frame_arena: FrameArena,

    /// tty_buf is a caller-owned byte slice used as the TTY's write buffer.
    /// It must stay alive for the lifetime of the App. We take it from the
    /// caller (rather than allocating internally) so it can live on the
    /// caller's stack — no heap cost, and the pointer is guaranteed stable.
    pub fn init(
        io: std.Io,
        alloc: std.mem.Allocator,
        env_map: *std.process.Environ.Map,
        tty_buf: []u8,
    ) !App {
        var tty = try vaxis.Tty.init(io, tty_buf);
        // errdefer (not defer) because we only want to clean up tty if the
        // *next* call fails. If init succeeds, ownership transfers to App and
        // App.deinit() is responsible for cleanup instead.
        errdefer tty.deinit();
        const vx = try vaxis.init(io, alloc, env_map, .{});
        return .{
            .io = io,
            .alloc = alloc,
            .tty = tty,
            .vx = vx,
            .frame_arena = .init(alloc),
        };
    }

    pub fn deinit(self: *App) void {
        self.vx.deinit(self.alloc, self.tty.writer());
        self.tty.deinit();
        self.frame_arena.deinit();
    }

    /// Run the event loop. `ctx` is passed to every callback.
    ///
    /// `activeFocus` returns the FocusStack that Tab/Shift-Tab should cycle.
    /// Called on every Tab event, so switching domains in `update` is reflected
    /// immediately on the next Tab press — no stale pointer possible. It may
    /// instead return `?*FocusStack`, and null hands Tab and Shift-Tab to
    /// `update` as ordinary keys: an open dialog whose buttons Tab moves
    /// between needs this, since cycling the panes behind it would be wrong.
    ///
    /// `update` receives the event and a per-frame allocator. It must mutate
    /// state and return `.redraw`, `.idle`, or `.quit`. It must never render —
    /// no vaxis.Window is passed, so rendering from update is impossible.
    ///
    /// `draw` receives the root vaxis.Window and renders the current state.
    /// The loop calls `draw` only when `update` returns `.redraw`.
    ///
    /// Call at most once per process. Internally this installs a SIGWINCH
    /// handler whose context is the address of a stack-local vaxis.Loop, and
    /// vaxis exposes no uninstall API. The address goes stale the moment run()
    /// returns, so a second call would corrupt the next resize callback, and
    /// any work the caller does after run() returns is racing against the same
    /// dangling handler. Today the demo calls run() as the last thing in main,
    /// which is what keeps the window of exposure empty.
    pub fn run(
        self: *App,
        ctx: anytype,
        comptime activeFocus: anytype,
        comptime update: fn (@TypeOf(ctx), Event, std.mem.Allocator) UpdateResult,
        comptime draw: fn (@TypeOf(ctx), vaxis.Window) void,
        opts: RunOpts,
    ) !void {
        // loop is created here, not stored on App, because vaxis.Loop stores
        // *Tty and *Vaxis pointers internally. If loop were a field of App,
        // those pointers would be invalidated whenever App is moved in memory.
        // Keeping loop as a local variable guarantees self.tty and self.vx
        // are already at their final address before loop captures them.
        comptime checkActiveFocus(@TypeOf(ctx), @TypeOf(activeFocus));
        var loop: vaxis.Loop(Event) = .init(self.io, &self.tty, &self.vx);
        try loop.installResizeHandler();
        try loop.start();
        defer loop.stop();

        // Init steps that can fail go first so a failure here exits cleanly
        // via the loop.stop() defer without ever having spawned the tick
        // worker. Spawning the worker only after all `try` calls keeps the
        // error path free of "is there an orphaned future to await" reasoning.
        try self.vx.enterAltScreen(self.tty.writer());
        try self.vx.queryTerminal(self.tty.writer(), .fromSeconds(1));
        // Request the terminal's current color scheme; the response arrives as
        // a color_scheme event. No-op on terminals that don't support it.
        try self.vx.subscribeToColorSchemeUpdates(self.tty.writer());
        // After queryTerminal so vaxis knows whether the terminal
        // supports pixel-precise (SGR-pixels) reporting.
        if (opts.mouse) try self.vx.setMouseMode(self.tty.writer(), true);

        // Tick worker — only spawned when opts.tick_interval is non-null. The
        // deferred cancel signals stop and interrupts the in-flight sleep, so
        // shutdown does not wait for the next tick boundary. The cancel runs
        // before loop.stop() by LIFO defer order, so the worker's *loop pointer
        // stays valid through the cancellation.
        var tick_stop: std.atomic.Value(bool) = .init(false);
        var tick_thread: ?std.Io.Future(void) = null;
        defer if (tick_thread) |*t| {
            tick_stop.store(true, .release);
            t.cancel(self.io);
        };
        if (opts.tick_interval) |interval| {
            tick_thread = try self.io.concurrent(
                tickWorker,
                .{ self.io, &loop, interval, &tick_stop },
            );
        }

        while (true) {
            const event = try loop.nextEvent();
            self.frame_arena.reset();

            if (event == .winsize) {
                try self.vx.resize(self.alloc, self.tty.writer(), event.winsize);
            }

            // Tab and Shift-Tab are consumed by the framework: they advance or
            // retreat focus, then fire focus_changed so update() re-renders with
            // the new focus state without pretending a resize occurred.
            if (tabConsumed(event, activeFocus(ctx))) {
                const result = update(ctx, .focus_changed, self.frame_arena.allocator());
                if (result == .quit) break;
                if (result == .redraw) {
                    draw(ctx, self.vx.window());
                    try self.vx.render(self.tty.writer());
                }
                continue;
            }

            switch (update(ctx, event, self.frame_arena.allocator())) {
                .redraw => {
                    draw(ctx, self.vx.window());
                    try self.vx.render(self.tty.writer());
                },
                .quit => break,
                .idle => {},
            }
        }
    }
};

/// Posts a `.tick` event at `interval` until cancelled. The worker exits on
/// `error.Canceled` from either sleep or tryPostEvent — that's the deferred
/// Future.cancel in App.run signalling shutdown. The stop flag is a safety
/// net for spurious wakeups: a wake that isn't a cancellation still checks
/// the flag before posting.
///
/// A queue-full transient is handled by the bool return of tryPostEvent and
/// is intentionally ignored; the next interval will produce another tick.
/// Persistent post failures (OutOfMemory or any future error variant) break
/// the loop rather than spinning, so a wedged event queue can't pin a CPU.
fn tickWorker(
    io: std.Io,
    loop: *vaxis.Loop(Event),
    interval: std.Io.Duration,
    stop: *std.atomic.Value(bool),
) void {
    while (!stop.load(.acquire)) {
        std.Io.sleep(io, interval, .awake) catch |err| switch (err) {
            error.Canceled => break,
        };
        if (stop.load(.acquire)) break;
        _ = loop.tryPostEvent(.tick) catch |err| switch (err) {
            error.Canceled => break,
        };
    }
}

/// Taking the callback as `anytype` lets apps that never hand Tab over
/// keep returning a plain pointer; this keeps the error for a wrong
/// callback as readable as the fixed signature's was.
fn checkActiveFocus(comptime Ctx: type, comptime F: type) void {
    const info = @typeInfo(F);
    const ok = info == .@"fn" and info.@"fn".params.len == 1 and
        info.@"fn".params[0].type == Ctx and
        (info.@"fn".return_type == *FocusStack or info.@"fn".return_type == ?*FocusStack);
    if (!ok) @compileError("activeFocus must be fn (" ++ @typeName(Ctx) ++
        ") *FocusStack or ?*FocusStack, got " ++ @typeName(F));
}

/// Returns true and advances or retreats focus if event is Tab or Shift-Tab
/// and there is a focus to move. Returns false and leaves focus untouched
/// for all other events, and for Tab when the app has taken it (null focus).
fn tabConsumed(event: Event, maybe_focus: ?*FocusStack) bool {
    const focus = maybe_focus orelse return false;
    if (event != .key_press) return false;
    const key = event.key_press;
    const is_tab       = key.matches(vaxis.Key.tab, .{});
    const is_shift_tab = key.matches(vaxis.Key.tab, .{ .shift = true });
    if (!is_tab and !is_shift_tab) return false;
    if (is_tab) focus.top().next() else focus.top().prev();
    return true;
}

test "App: init and deinit" {
    const io = std.testing.io;
    var env_map = try std.testing.environ.createMap(std.testing.allocator);
    defer env_map.deinit();

    var tty_buf: [64]u8 = undefined;
    var app = try App.init(io, std.testing.allocator, &env_map, &tty_buf);
    defer app.deinit();
}

test "tabConsumed: Tab advances focus and returns true" {
    var fs = FocusStack.init(Focus.init(3));
    const tab_key: Event = .{ .key_press = .{ .codepoint = vaxis.Key.tab } };
    try std.testing.expect(tabConsumed(tab_key, &fs));
    try std.testing.expectEqual(1, fs.top().active());
}

test "tabConsumed: Tab passes through when the app has taken it" {
    const tab_key: Event = .{ .key_press = .{ .codepoint = vaxis.Key.tab } };
    try std.testing.expect(!tabConsumed(tab_key, null));
}

test "tabConsumed: Shift-Tab retreats focus and returns true" {
    var fs = FocusStack.init(Focus.init(3));
    fs.top().set(2);
    const shift_tab: Event = .{ .key_press = .{ .codepoint = vaxis.Key.tab, .mods = .{ .shift = true } } };
    try std.testing.expect(tabConsumed(shift_tab, &fs));
    try std.testing.expectEqual(1, fs.top().active());
}

test "tabConsumed: non-Tab key returns false and leaves focus unchanged" {
    var fs = FocusStack.init(Focus.init(3));
    const j_key: Event = .{ .key_press = .{ .codepoint = 'j' } };
    try std.testing.expect(!tabConsumed(j_key, &fs));
    try std.testing.expectEqual(0, fs.top().active());
}

test "tabConsumed: non-key event returns false and leaves focus unchanged" {
    var fs = FocusStack.init(Focus.init(3));
    try std.testing.expect(!tabConsumed(.focus_in, &fs));
    try std.testing.expectEqual(0, fs.top().active());
}
