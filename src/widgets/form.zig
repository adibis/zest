//! A settings form built from a struct's fields.
//!
//! A settings screen is mostly a list of values the app already keeps
//! as a struct. Building the form from that struct means the two
//! cannot drift apart: adding a field adds its row, a field the form
//! has no control for fails the build, and the value the app reads
//! back is the struct itself, not a set of widgets to copy out of.
//!
//! Each field's type picks its control: a bool gets a checkbox, an
//! enum a row of radio options (or a dropdown, when declared), and an
//! integer a slider. An integer's range cannot come from its type, so
//! the struct declares it in a public form declaration that maps
//! field names to settings, and the same declaration can reword a
//! label. The declaration is checked while compiling: a field name
//! the struct does not have, a setting the field's control does not
//! take, a range the integer cannot hold, or a default outside the
//! range is a build error rather than a surprise on screen.
//!
//! The struct value is the form's state. The controls are refreshed
//! from it before every event and draw, so the app can change a
//! setting directly, say after loading a saved file, without telling
//! the form.
//!
//! One row per field, in declaration order. Up and down (or j and k)
//! move between rows; Tab and Shift-Tab do too, wrapping, when the
//! app lets Tab through. Every other key goes to the focused row's
//! control. An open dropdown is modal: it takes every key and click
//! until it closes, and its menu is drawn by a second call after
//! everything else, as a lone dropdown's is.

const std = @import("std");
const vaxis = @import("vaxis");
const HitArea = @import("../core/hit.zig").HitArea;
const theme_mod = @import("../core/theme.zig");
const Style = theme_mod.Style;
const Theme = theme_mod.Theme;
const ByFocus = theme_mod.ByFocus;
const choice = @import("choice.zig");
const Checkbox = @import("checkbox.zig").Checkbox;
const Slider = @import("slider.zig").Slider;
const RadioGroup = @import("radio_group.zig").RadioGroup;
const Select = @import("select.zig").Select;

/// What an event did to a form.
pub fn Outcome(comptime Field: type) type {
    return union(enum) {
        /// Not for the form; route the event elsewhere.
        ignored,
        /// Taken, and the screen may need repainting, but every value
        /// is the same.
        handled,
        /// The user changed this field's value.
        changed: Field,
    };
}

/// How an enum field is shown.
pub const EnumControl = enum {
    /// Every option on the row at once; best for a few short options.
    radio,
    /// Only the current option until opened; for longer sets.
    select,
};

/// The look of every control in a form. One set of styles for the
/// whole form, so its rows read as one piece whatever their kind.
pub fn FormStyle(comptime C: type) type {
    return struct {
        /// Field names, and the labels beside checkboxes.
        label: Style(C) = .{},
        /// The number printed after each slider.
        readout: Style(C) = .{},
        /// Checkbox boxes, radio marks and slider knobs. Split by
        /// focus so the row being edited is visible at a glance.
        mark: ByFocus(Style(C)) = .{ .focused = .{}, .unfocused = .{} },
        /// The chosen radio option's label.
        chosen_option: Style(C) = .{},
        filled_track: Style(C) = .{},
        empty_track: Style(C) = .{},
        /// A closed dropdown's field.
        dropdown: ByFocus(Style(C)) = .{ .focused = .{}, .unfocused = .{} },
        menu: Style(C) = .{},
        highlight: Style(C) = .{ .text = .{ .reverse = true } },
        menu_border: Style(C) = .{},
        /// Columns between radio options.
        option_spacing: u16 = 2,
    };
}

const Kind = enum { toggle, slider, radio, select };

/// What the form needs to know about one field, worked out once while
/// compiling from the field's type and its entry in the declaration.
const Spec = struct {
    name: [:0]const u8,
    kind: Kind,
    label: []const u8,
    min: i32 = 0,
    max: i32 = 0,
    step: i32 = 1,
    suffix: []const u8 = "",
};

pub fn Form(comptime C: type, comptime T: type) type {
    const specs = comptime fieldSpecs(T);

    return struct {
        value: T,
        focus: Field = @enumFromInt(0),
        style: FormStyle(C) = .{},
        /// First row shown when the window is shorter than the form.
        /// Kept by the draw so the focused row stays in view.
        scroll: usize = 0,
        /// The widgets that edit each field, refreshed from the value
        /// around every event and draw. Kept between them because they
        /// remember where they were drawn and whether a drag is held.
        controls: Controls = .{},
        /// Whole rows painted by the last draw, so a click on a label
        /// can focus its row.
        row_areas: [specs.len]HitArea = @splat(.{}),
        /// Draw-time text for the slider readouts. The screen reads it
        /// after the draw has returned, so it cannot live on the stack.
        readout_bufs: [specs.len][readout_capacity]u8 = undefined,

        const Self = @This();

        /// Names the form's rows, one per field of the struct.
        pub const Field = std.meta.FieldEnum(T);
        /// What an event did to this form.
        pub const Result = Outcome(Field);

        const Controls = blk: {
            var names: [specs.len][]const u8 = undefined;
            var types: [specs.len]type = undefined;
            var attrs: [specs.len]std.builtin.Type.StructField.Attributes = undefined;
            for (specs, 0..) |spec, i| {
                const W = ControlType(C, @FieldType(T, spec.name), spec.kind);
                const default: W = .{};
                names[i] = spec.name;
                types[i] = W;
                attrs[i] = .{ .default_value_ptr = &default };
            }
            break :blk @Struct(.auto, null, &names, &types, &attrs);
        };

        /// Columns the label column takes: the widest label of a row
        /// whose control sits beside its label. Checkbox rows carry
        /// their label after the box and do not count.
        const label_width: u16 = blk: {
            // Measuring text while compiling walks the Unicode tables.
            @setEvalBranchQuota(100_000 * specs.len);
            var widest: usize = 0;
            for (specs) |spec| {
                if (spec.kind != .toggle) widest = @max(widest, vaxis.gwidth.gwidth(spec.label, .unicode));
            }
            break :blk @intCast(widest);
        };

        const readout_capacity = blk: {
            var longest: usize = 0;
            for (specs) |spec| longest = @max(longest, spec.suffix.len);
            // A sign and the digits of any i32 fit in eleven bytes.
            break :blk 11 + longest;
        };

        /// Whether a dropdown's menu is open. While it is, the form
        /// takes every event, so an app should treat it as a modal:
        /// keep Tab from cycling the panes behind it, and draw the
        /// menu over everything else.
        pub fn menuOpen(self: *const Self) bool {
            return self.openMenu() != null;
        }

        /// Moves between rows on up and down, j and k, and Tab and
        /// Shift-Tab, and hands every other key to the focused row.
        pub fn handleKey(self: *Self, key: vaxis.Key) Result {
            if (self.openMenu()) |field| return self.routeKey(field, key);
            const last = specs.len - 1;
            const at: usize = @intFromEnum(self.focus);
            const next: ?usize = if (key.matchesAny(&.{ vaxis.Key.up, 'k' }, .{}))
                at -| 1
            else if (key.matchesAny(&.{ vaxis.Key.down, 'j' }, .{}))
                @min(at + 1, last)
            else if (key.matches(vaxis.Key.tab, .{}))
                (if (at == last) 0 else at + 1)
            else if (key.matches(vaxis.Key.tab, .{ .shift = true }))
                (if (at == 0) last else at - 1)
            else
                null;
            if (next) |row| {
                self.focus = @enumFromInt(row);
                return .handled;
            }
            return self.routeKey(self.focus, key);
        }

        /// Hands the event to the control under it and focuses that
        /// row. A press on a row outside its control, such as on the
        /// label, focuses the row without changing anything.
        pub fn handleMouse(self: *Self, mouse: vaxis.Mouse) Result {
            if (self.openMenu()) |field| return self.routeMouse(field, mouse);
            inline for (specs, 0..) |_, i| {
                const field: Field = @enumFromInt(i);
                const outcome = self.routeMouse(field, mouse);
                if (outcome != .ignored) {
                    self.focus = field;
                    return outcome;
                }
            }
            if (mouse.button == .left and mouse.type == .press) {
                for (self.row_areas, 0..) |area, i| {
                    if (area.hit(mouse) == null) continue;
                    self.focus = @enumFromInt(i);
                    return .handled;
                }
            }
            return .ignored;
        }

        /// Paints one row per field down the window, scrolled so the
        /// focused row is in view. Rows that do not fit are skipped,
        /// and their controls stop taking clicks.
        pub fn draw(self: *Self, win: vaxis.Window, focused: bool, theme: Theme(C)) void {
            self.row_areas = @splat(.{});
            const rows: usize = win.height;
            const at: usize = @intFromEnum(self.focus);
            if (rows > 0) {
                if (at < self.scroll) self.scroll = at;
                if (at >= self.scroll + rows) self.scroll = at + 1 - rows;
            }
            self.scroll = @min(self.scroll, specs.len -| rows);

            const label_style = theme.resolve(self.style.label);
            inline for (specs, 0..) |spec, i| {
                const control = &@field(self.controls, spec.name);
                self.load(spec, control);
                if (win.width == 0 or i < self.scroll or i - self.scroll >= rows) {
                    clearHits(spec.kind, control);
                } else {
                    const row = win.child(.{ .y_off = @intCast(i - self.scroll), .height = 1 });
                    self.row_areas[i] = HitArea.of(row);
                    const is_focused = focused and at == i;
                    if (spec.kind == .toggle) {
                        control.draw(row, spec.label, is_focused, theme);
                    } else {
                        _ = row.print(&.{.{ .text = spec.label, .style = label_style }}, .{ .wrap = .none });
                        const rest = row.child(.{ .x_off = label_width + 2 });
                        self.drawControl(spec, i, control, rest, is_focused, theme);
                    }
                }
            }
        }

        /// Paints an open dropdown's menu. `win` is the area the menu
        /// may cover, normally the whole screen; call this after
        /// everything else so the menu lands on top.
        pub fn drawMenu(self: *Self, win: vaxis.Window, theme: Theme(C)) void {
            inline for (specs) |spec| {
                if (spec.kind == .select) {
                    const control = &@field(self.controls, spec.name);
                    self.load(spec, control);
                    control.drawMenu(win, theme);
                }
            }
        }

        fn drawControl(
            self: *Self,
            comptime spec: Spec,
            comptime i: usize,
            control: anytype,
            win: vaxis.Window,
            focused: bool,
            theme: Theme(C),
        ) void {
            switch (spec.kind) {
                .toggle => unreachable,
                .radio => control.draw(win, focused, theme),
                // As wide as its longest option and no wider, so the
                // field and the menu under it do not stretch across a
                // wide pane.
                .select => {
                    const width = @TypeOf(control.*).natural_width;
                    control.draw(win.child(.{ .width = @min(win.width, width) }), focused, theme);
                },
                .slider => {
                    const text = std.fmt.bufPrint(&self.readout_bufs[i], "{d}{s}", .{
                        control.value, spec.suffix,
                    }) catch unreachable;
                    const text_width: u16 = @intCast(vaxis.gwidth.gwidth(text, .unicode));
                    // The track gives up room for the widest readout,
                    // not the current one, so it does not change
                    // length as the number grows a digit.
                    const reserved = comptime readoutWidth(spec) + 1;
                    const track = win.child(.{ .width = win.width -| reserved });
                    control.draw(track, focused, theme);
                    if (win.width > reserved) {
                        const readout = win.child(.{ .x_off = @intCast(win.width - text_width) });
                        _ = readout.print(&.{.{ .text = text, .style = theme.resolve(self.style.readout) }}, .{ .wrap = .none });
                    }
                },
            }
        }

        fn routeKey(self: *Self, field: Field, key: vaxis.Key) Result {
            switch (field) {
                inline else => |tag| {
                    const spec = specs[@intFromEnum(tag)];
                    const control = &@field(self.controls, spec.name);
                    self.load(spec, control);
                    const changed = switch (spec.kind) {
                        .toggle, .slider, .radio => control.handleKey(key),
                        .select => switch (control.handleKey(key)) {
                            .ignored => return .ignored,
                            .handled => return .handled,
                            .changed => true,
                        },
                    };
                    if (!changed) return .ignored;
                    self.store(spec, control);
                    return .{ .changed = tag };
                },
            }
        }

        fn routeMouse(self: *Self, field: Field, mouse: vaxis.Mouse) Result {
            switch (field) {
                inline else => |tag| {
                    const spec = specs[@intFromEnum(tag)];
                    const control = &@field(self.controls, spec.name);
                    self.load(spec, control);
                    switch (spec.kind) {
                        .toggle => if (!control.handleMouse(mouse)) return .ignored,
                        .slider => {
                            // A slider takes events that leave its
                            // value alone, such as the release that
                            // ends a drag, and the form must not pass
                            // those on either.
                            const before = control.value;
                            if (!control.handleMouse(mouse)) return .ignored;
                            if (control.value == before) return .handled;
                        },
                        .radio => {
                            // A press on the option already chosen
                            // changes nothing but still belongs here.
                            const on_option = for (control.areas) |area| {
                                if (area.hit(mouse) != null) break true;
                            } else false;
                            if (!control.handleMouse(mouse)) {
                                return if (on_option and mouse.button == .left and mouse.type == .press) .handled else .ignored;
                            }
                        },
                        .select => switch (control.handleMouse(mouse)) {
                            .ignored => return .ignored,
                            .handled => return .handled,
                            .changed => {},
                        },
                    }
                    self.store(spec, control);
                    return .{ .changed = tag };
                },
            }
        }

        fn openMenu(self: *const Self) ?Field {
            inline for (specs, 0..) |spec, i| {
                if (spec.kind == .select and @field(self.controls, spec.name).is_open) return @enumFromInt(i);
            }
            return null;
        }

        /// Copies the field's value and the form's styles into its
        /// control, so the control acts on what the app holds now.
        fn load(self: *Self, comptime spec: Spec, control: anytype) void {
            const value = @field(self.value, spec.name);
            const s = self.style;
            switch (spec.kind) {
                .toggle => {
                    control.checked = value;
                    control.box_style = s.mark;
                    control.label_style = s.label;
                },
                .slider => {
                    control.min = spec.min;
                    control.max = spec.max;
                    control.step = spec.step;
                    control.value = @intCast(value);
                    control.filled_style = s.filled_track;
                    control.empty_style = s.empty_track;
                    control.knob_style = s.mark;
                },
                .radio => {
                    control.value = value;
                    control.orientation = .horizontal;
                    control.spacing = s.option_spacing;
                    control.mark_style = s.mark;
                    control.label_style = s.label;
                    control.chosen_label_style = s.chosen_option;
                },
                .select => {
                    control.value = value;
                    control.field_style = s.dropdown;
                    control.menu_style = s.menu;
                    control.highlight_style = s.highlight;
                    control.border_style = s.menu_border;
                },
            }
        }

        fn store(self: *Self, comptime spec: Spec, control: anytype) void {
            const F = @FieldType(T, spec.name);
            @field(self.value, spec.name) = switch (spec.kind) {
                .toggle => control.checked,
                // The slider keeps its value inside the declared
                // range, which was checked to fit the field's type.
                .slider => @as(F, @intCast(control.value)),
                .radio, .select => control.value,
            };
        }
    };
}

fn ControlType(comptime C: type, comptime F: type, comptime kind: Kind) type {
    return switch (kind) {
        .toggle => Checkbox(C),
        .slider => Slider(C),
        .radio => RadioGroup(C, F),
        .select => Select(C, F),
    };
}

/// Stops a control that was not drawn this frame from taking clicks
/// meant for whatever is drawn where it last was.
fn clearHits(comptime kind: Kind, control: anytype) void {
    switch (kind) {
        .toggle, .slider => control.area = .{},
        .radio => control.areas = @splat(.{}),
        .select => control.field_area = .{},
    }
}

/// Columns the widest readout a slider can show takes.
fn readoutWidth(comptime spec: Spec) u16 {
    comptime {
        @setEvalBranchQuota(100_000);
        var buf: [32]u8 = undefined;
        const low = std.fmt.bufPrint(&buf, "{d}", .{spec.min}) catch unreachable;
        const low_len = low.len;
        const high = std.fmt.bufPrint(&buf, "{d}", .{spec.max}) catch unreachable;
        return @intCast(@max(low_len, high.len) + vaxis.gwidth.gwidth(spec.suffix, .unicode));
    }
}

/// Works out every field's control and settings, failing the build on
/// anything the form cannot show or a declaration that does not fit.
fn fieldSpecs(comptime T: type) [@typeInfo(T).@"struct".fields.len]Spec {
    const fields = switch (@typeInfo(T)) {
        .@"struct" => |s| s.fields,
        else => @compileError("a form is built from a struct, not " ++ @typeName(T)),
    };
    if (fields.len == 0) @compileError("a form needs at least one field");
    const Decl = if (@hasDecl(T, "form")) @TypeOf(T.form) else struct {};
    for (@typeInfo(Decl).@"struct".fields) |entry| {
        if (!@hasField(T, entry.name)) @compileError("the form declaration names '" ++
            entry.name ++ "', but " ++ @typeName(T) ++ " has no field by that name");
    }

    var out: [fields.len]Spec = undefined;
    for (fields, 0..) |field, i| {
        const settings = if (@hasField(Decl, field.name)) @field(T.form, field.name) else .{};
        const kind: Kind = switch (@typeInfo(field.type)) {
            .bool => .toggle,
            .int => .slider,
            .@"enum" => blk: {
                choice.check(field.type, "form field");
                const control: EnumControl = if (@hasField(@TypeOf(settings), "control")) settings.control else .radio;
                break :blk switch (control) {
                    .radio => .radio,
                    .select => .select,
                };
            },
            else => @compileError("form field '" ++ field.name ++ "' has type " ++ @typeName(field.type) ++
                ", which no form control edits; use a bool, an enum or an integer"),
        };
        const allowed: []const []const u8 = switch (kind) {
            .toggle => &.{"label"},
            .slider => &.{ "label", "min", "max", "step", "suffix" },
            .radio, .select => &.{ "label", "control" },
        };
        for (@typeInfo(@TypeOf(settings)).@"struct".fields) |setting| {
            for (allowed) |name| {
                if (std.mem.eql(u8, name, setting.name)) break;
            } else @compileError("form field '" ++ field.name ++ "' takes no setting '" ++ setting.name ++ "'");
        }

        var spec: Spec = .{
            .name = field.name,
            .kind = kind,
            .label = if (@hasField(@TypeOf(settings), "label")) settings.label else choice.phrase(field.name),
        };
        if (kind == .slider) {
            if (!@hasField(@TypeOf(settings), "min") or !@hasField(@TypeOf(settings), "max"))
                @compileError("form field '" ++ field.name ++ "' is an integer, so the form declaration must give it a min and a max");
            const min: comptime_int = settings.min;
            const max: comptime_int = settings.max;
            const step: comptime_int = if (@hasField(@TypeOf(settings), "step")) settings.step else 1;
            if (min > max) @compileError("form field '" ++ field.name ++ "' has a min above its max");
            if (step <= 0) @compileError("form field '" ++ field.name ++ "' needs a step above zero");
            if (min < std.math.minInt(field.type) or max > std.math.maxInt(field.type))
                @compileError("form field '" ++ field.name ++ "' cannot hold every value from its min to its max");
            if (min < std.math.minInt(i32) or max > std.math.maxInt(i32))
                @compileError("form field '" ++ field.name ++ "' has a range wider than a slider can step through");
            if (field.defaultValue()) |default| {
                if (default < min or default > max)
                    @compileError("form field '" ++ field.name ++ "' defaults to a value outside its range");
            }
            spec.min = min;
            spec.max = max;
            spec.step = step;
            if (@hasField(@TypeOf(settings), "suffix")) spec.suffix = settings.suffix;
        }
        out[i] = spec;
    }
    return out;
}

// --- tests -------------------------------------------------------------------

const Color = theme_mod.Color;
const catppuccin_mocha = theme_mod.catppuccin_mocha;

const Difficulty = enum { easy, normal, hard };
const Weather = enum { clear, rain, fog, storm };

const Settings = struct {
    sound: bool = true,
    difficulty: Difficulty = .normal,
    weather: Weather = .clear,
    turn_timer: u16 = 45,

    pub const form = .{
        .weather = .{ .control = .select },
        .turn_timer = .{ .min = 0, .max = 120, .step = 15, .suffix = " s", .label = "Timer" },
    };
};

const SettingsForm = Form(Color, Settings);

fn makeWin(screen: *vaxis.Screen, w: u16, h: u16) vaxis.Window {
    return .{
        .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0,
        .width = w, .height = h, .screen = screen,
    };
}

fn typed(codepoint: u21) vaxis.Key {
    return .{ .codepoint = codepoint };
}

fn press(col: i16, row: i16) vaxis.Mouse {
    return .{ .col = col, .row = row, .button = .left, .mods = .{}, .type = .press };
}

fn rowText(screen: *vaxis.Screen, buf: []u8, row: u16) []const u8 {
    var len: usize = 0;
    for (0..screen.width) |col| {
        const g = screen.readCell(@intCast(col), row).?.char.grapheme;
        @memcpy(buf[len..][0..g.len], g);
        len += g.len;
    }
    return std.mem.trimEnd(u8, buf[0..len], " ");
}

test "Form: each field's type picks its control" {
    const controls = @typeInfo(SettingsForm.Controls).@"struct".fields;
    try std.testing.expect(controls[0].type == Checkbox(Color));
    try std.testing.expect(controls[1].type == RadioGroup(Color, Difficulty));
    try std.testing.expect(controls[2].type == Select(Color, Weather));
    try std.testing.expect(controls[3].type == Slider(Color));
}

test "Form.handleKey: j and k move between rows and stop at the ends" {
    var f: SettingsForm = .{ .value = .{} };
    try std.testing.expectEqual(SettingsForm.Field.sound, f.focus);
    _ = f.handleKey(typed('k'));
    try std.testing.expectEqual(SettingsForm.Field.sound, f.focus);
    for (0..5) |_| _ = f.handleKey(typed('j'));
    try std.testing.expectEqual(SettingsForm.Field.turn_timer, f.focus);
}

test "Form.handleKey: Tab wraps past the last row" {
    var f: SettingsForm = .{ .value = .{}, .focus = .turn_timer };
    try std.testing.expectEqual(.handled, std.meta.activeTag(f.handleKey(typed(vaxis.Key.tab))));
    try std.testing.expectEqual(SettingsForm.Field.sound, f.focus);
    _ = f.handleKey(.{ .codepoint = vaxis.Key.tab, .mods = .{ .shift = true } });
    try std.testing.expectEqual(SettingsForm.Field.turn_timer, f.focus);
}

test "Form.handleKey: the focused control edits the struct and reports the field" {
    var f: SettingsForm = .{ .value = .{} };
    try std.testing.expectEqual(SettingsForm.Result{ .changed = .sound }, f.handleKey(typed(' ')));
    try std.testing.expect(!f.value.sound);

    f.focus = .difficulty;
    try std.testing.expectEqual(SettingsForm.Result{ .changed = .difficulty }, f.handleKey(typed('l')));
    try std.testing.expectEqual(Difficulty.hard, f.value.difficulty);

    f.focus = .turn_timer;
    try std.testing.expectEqual(SettingsForm.Result{ .changed = .turn_timer }, f.handleKey(typed('l')));
    try std.testing.expectEqual(@as(u16, 60), f.value.turn_timer);
    _ = f.handleKey(typed(vaxis.Key.end));
    try std.testing.expectEqual(@as(u16, 120), f.value.turn_timer);
}

test "Form.handleKey: a key the control has no use for is ignored" {
    var f: SettingsForm = .{ .value = .{}, .focus = .difficulty };
    try std.testing.expectEqual(.ignored, std.meta.activeTag(f.handleKey(typed('x'))));
    // At the end of the range the slider does not move, so nothing changed.
    f.focus = .turn_timer;
    f.value.turn_timer = 120;
    try std.testing.expectEqual(.ignored, std.meta.activeTag(f.handleKey(typed('l'))));
}

test "Form: an open dropdown takes every key until it closes" {
    var f: SettingsForm = .{ .value = .{}, .focus = .weather };
    _ = f.handleKey(typed(' '));
    try std.testing.expect(f.menuOpen());
    // j moves the menu's highlight, not the form's focus.
    _ = f.handleKey(typed('j'));
    try std.testing.expectEqual(SettingsForm.Field.weather, f.focus);
    try std.testing.expectEqual(SettingsForm.Result{ .changed = .weather }, f.handleKey(typed(vaxis.Key.enter)));
    try std.testing.expectEqual(Weather.rain, f.value.weather);
    try std.testing.expect(!f.menuOpen());
}

test "Form: a value the app sets directly is what the controls act on" {
    var f: SettingsForm = .{ .value = .{}, .focus = .turn_timer };
    f.value.turn_timer = 105;
    _ = f.handleKey(typed('l'));
    try std.testing.expectEqual(@as(u16, 120), f.value.turn_timer);
}

test "Form.draw: one row per field, labels in a column, readout at the end" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 4, .cols = 50, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var f: SettingsForm = .{ .value = .{} };
    f.draw(makeWin(&screen, 50, 4), true, catppuccin_mocha);

    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("[x] Sound", rowText(&screen, &buf, 0));
    try std.testing.expectEqualStrings("Difficulty  ( ) Easy  (*) Normal  ( ) Hard", rowText(&screen, &buf, 1));
    try std.testing.expect(std.mem.startsWith(u8, rowText(&screen, &buf, 2), "Weather      Clear"));
    const timer = rowText(&screen, &buf, 3);
    try std.testing.expect(std.mem.startsWith(u8, timer, "Timer       ━"));
    try std.testing.expect(std.mem.endsWith(u8, timer, " 45 s"));
}

test "Form.draw: a dropdown is as wide as its longest option" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 4, .cols = 60, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var f: SettingsForm = .{ .value = .{} };
    f.draw(makeWin(&screen, 60, 4), true, catppuccin_mocha);
    try std.testing.expectEqual(Select(Color, Weather).natural_width, f.controls.weather.field_area.width);
}

test "Form.draw: a short window scrolls to keep the focused row in view" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 2, .cols = 40, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var f: SettingsForm = .{ .value = .{}, .focus = .turn_timer };
    f.draw(makeWin(&screen, 40, 2), true, catppuccin_mocha);
    try std.testing.expectEqual(@as(usize, 2), f.scroll);
    // The rows scrolled off no longer take clicks.
    try std.testing.expectEqual(@as(u16, 0), f.controls.sound.area.width);
}

test "Form.handleMouse: a click toggles a checkbox and focuses its row" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 4, .cols = 40, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var f: SettingsForm = .{ .value = .{}, .focus = .turn_timer };
    f.draw(makeWin(&screen, 40, 4), true, catppuccin_mocha);
    try std.testing.expectEqual(SettingsForm.Result{ .changed = .sound }, f.handleMouse(press(1, 0)));
    try std.testing.expect(!f.value.sound);
    try std.testing.expectEqual(SettingsForm.Field.sound, f.focus);
}

test "Form.handleMouse: a click on a label focuses the row without a change" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 4, .cols = 40, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var f: SettingsForm = .{ .value = .{} };
    f.draw(makeWin(&screen, 40, 4), true, catppuccin_mocha);
    try std.testing.expectEqual(.handled, std.meta.activeTag(f.handleMouse(press(2, 3))));
    try std.testing.expectEqual(SettingsForm.Field.turn_timer, f.focus);
    try std.testing.expectEqual(@as(u16, 45), f.value.turn_timer);
}

test "Form.handleMouse: a click on the chosen radio option belongs to the form" {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{ .rows = 4, .cols = 40, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(std.testing.allocator);
    var f: SettingsForm = .{ .value = .{} };
    f.draw(makeWin(&screen, 40, 4), true, catppuccin_mocha);
    // "(*) Normal" starts after the label column and "( ) Easy  ".
    try std.testing.expectEqual(.handled, std.meta.activeTag(f.handleMouse(press(23, 1))));
    try std.testing.expectEqual(SettingsForm.Field.difficulty, f.focus);
    try std.testing.expectEqual(SettingsForm.Result{ .changed = .difficulty }, f.handleMouse(press(13, 1)));
    try std.testing.expectEqual(Difficulty.easy, f.value.difficulty);
}
