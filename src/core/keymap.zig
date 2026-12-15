//! Key bindings declared once, at compile time.
//!
//! An app names what its keys do as an enum of actions and lists the
//! keys for each in a table. Dispatch, the help listing and footer
//! hints all come from that one table, so the keys a help screen
//! advertises are always the keys that work.
//!
//! The table is checked while compiling. Every action must appear
//! exactly once, so adding an action without deciding on its keys is
//! an error rather than a silent dead command; an action reached
//! only some other way, such as a command palette, says so with an
//! empty key list. One chord bound to two actions is also an error,
//! because whichever came first would win and the other would never
//! fire.
//!
//! Matching uses the terminal library's loose rules, under which a
//! shifted letter can satisfy more than one spelling of the same
//! chord. Where two distinct chords still match one key press, the
//! binding declared first wins.

const std = @import("std");
const vaxis = @import("vaxis");

const Key = vaxis.Key;
const Modifiers = Key.Modifiers;

/// One key with the modifiers that must be held with it.
pub const Chord = struct {
    codepoint: u21,
    mods: Modifiers = .{},
    /// Name shown in help and hints. Only needed for keys that have
    /// no printable form and no built-in name.
    label: ?[]const u8 = null,

    pub fn of(codepoint: u21) Chord {
        return .{ .codepoint = codepoint };
    }

    pub fn ctrl(codepoint: u21) Chord {
        return .{ .codepoint = codepoint, .mods = .{ .ctrl = true } };
    }

    pub fn alt(codepoint: u21) Chord {
        return .{ .codepoint = codepoint, .mods = .{ .alt = true } };
    }
};

/// What the footer shows for a binding.
pub const Hint = struct {
    text: []const u8,
    /// How many of the binding's chords to show, counted from the
    /// first. A footer has room for "h/l" but not for every arrow
    /// key that does the same thing.
    keys: u8 = 1,
};

pub fn Binding(comptime Action: type) type {
    return struct {
        action: Action,
        keys: []const Chord,
        /// Line in the help listing.
        help: []const u8,
        /// Footer entry; bindings without one stay out of the footer.
        hint: ?Hint = null,
    };
}

/// One line of a help listing: the keys, then what they do.
pub const HelpRow = struct {
    keys: []const u8,
    text: []const u8,
};

pub fn Keymap(comptime Action: type, comptime bindings: []const Binding(Action)) type {
    comptime validate(Action, bindings);

    return struct {
        /// The action bound to the key, if any.
        pub fn match(key: Key) ?Action {
            inline for (bindings) |binding| {
                inline for (binding.keys) |chord| {
                    if (key.matches(chord.codepoint, chord.mods)) return binding.action;
                }
            }
            return null;
        }

        /// Help listing in declaration order. Actions with no keys
        /// are left out: there is nothing to press.
        pub const help: []const HelpRow = blk: {
            var rows: []const HelpRow = &.{};
            for (bindings) |binding| {
                if (binding.keys.len == 0) continue;
                rows = rows ++ [_]HelpRow{.{ .keys = joinLabels(binding.keys), .text = binding.help }};
            }
            break :blk rows;
        };

        /// Footer line built from the bindings that carry a hint.
        pub const hints: []const u8 = blk: {
            var line: []const u8 = "";
            for (bindings) |binding| {
                const hint = binding.hint orelse continue;
                if (line.len > 0) line = line ++ "  ";
                line = line ++ joinLabels(binding.keys[0..hint.keys]) ++ ": " ++ hint.text;
            }
            break :blk line;
        };

        /// Every key of one action, as the help listing spells them;
        /// empty for an action with no keys.
        pub fn keysOf(comptime action: Action) []const u8 {
            inline for (bindings) |binding| {
                if (binding.action == action) return comptime joinLabels(binding.keys);
            }
            unreachable;
        }
    };
}

fn validate(comptime Action: type, comptime bindings: []const Binding(Action)) void {
    if (@typeInfo(Action) != .@"enum") @compileError("a keymap's actions must be an enum");
    @setEvalBranchQuota(10_000 + 100 * bindings.len * bindings.len);

    for (@typeInfo(Action).@"enum".fields) |field| {
        var count: usize = 0;
        for (bindings) |binding| {
            if (binding.action == @field(Action, field.name)) count += 1;
        }
        if (count == 0) @compileError("action '" ++ field.name ++
            "' has no binding; list it with no keys if it is reached another way");
        if (count > 1) @compileError("action '" ++ field.name ++ "' is listed more than once");
    }

    for (bindings, 0..) |a, ai| {
        if (a.hint) |hint| {
            if (hint.keys == 0 or hint.keys > a.keys.len) {
                @compileError("hint for '" ++ @tagName(a.action) ++
                    "' shows a number of keys the binding does not have");
            }
        }
        for (a.keys, 0..) |chord, ci| {
            if (chord.mods.caps_lock or chord.mods.num_lock) {
                @compileError("a binding for '" ++ @tagName(a.action) ++
                    "' requires a lock key, which matching ignores");
            }
            _ = label(chord);
            for (bindings[ai..], ai..) |b, bi| {
                const start = if (bi == ai) ci + 1 else 0;
                for (b.keys[start..]) |other| {
                    if (chord.codepoint == other.codepoint and chord.mods.eql(other.mods)) {
                        @compileError("key '" ++ label(chord) ++ "' is bound to both '" ++
                            @tagName(a.action) ++ "' and '" ++ @tagName(b.action) ++ "'");
                    }
                }
            }
        }
    }
}

fn joinLabels(comptime chords: []const Chord) []const u8 {
    comptime {
        var text: []const u8 = "";
        for (chords, 0..) |chord, i| {
            if (i > 0) text = text ++ "/";
            text = text ++ label(chord);
        }
        return text;
    }
}

fn label(comptime chord: Chord) []const u8 {
    comptime {
        if (chord.label) |given| return given;
        var prefix: []const u8 = "";
        if (chord.mods.ctrl) prefix = prefix ++ "Ctrl-";
        if (chord.mods.alt) prefix = prefix ++ "Alt-";
        if (chord.mods.super) prefix = prefix ++ "Super-";
        if (chord.mods.hyper) prefix = prefix ++ "Hyper-";
        if (chord.mods.meta) prefix = prefix ++ "Meta-";
        if (chord.mods.shift) prefix = prefix ++ "Shift-";
        return prefix ++ baseName(chord.codepoint, prefix.len > 0);
    }
}

fn baseName(comptime cp: u21, comptime modified: bool) []const u8 {
    comptime {
        const named = .{
            .{ Key.tab, "Tab" },           .{ Key.enter, "Enter" },
            .{ Key.escape, "Esc" },        .{ Key.space, "Space" },
            .{ Key.backspace, "Bksp" },    .{ Key.insert, "Ins" },
            .{ Key.delete, "Del" },        .{ Key.left, "←" },
            .{ Key.right, "→" },           .{ Key.up, "↑" },
            .{ Key.down, "↓" },            .{ Key.page_up, "PgUp" },
            .{ Key.page_down, "PgDn" },    .{ Key.home, "Home" },
            .{ Key.end, "End" },
        };
        for (named) |entry| {
            if (cp == entry[0]) return entry[1];
        }
        if (cp >= Key.f1 and cp <= Key.f1 + 11) {
            return std.fmt.comptimePrint("F{d}", .{cp - Key.f1 + 1});
        }
        // A held modifier reads as "Ctrl-P" by convention, even
        // though the binding itself is for the unshifted letter.
        if (modified and cp >= 'a' and cp <= 'z') return &[_]u8{@intCast(cp - 'a' + 'A')};
        if (cp > ' ' and cp < 0x7f) return &[_]u8{@intCast(cp)};
        // Beyond ASCII only real characters have a printable form;
        // the terminal library numbers its own keys in the private
        // use range, which has no glyphs to show.
        const private_use = cp >= 0xE000 and cp <= 0xF8FF;
        if (cp >= 0x80 and !private_use) {
            var buf: [4]u8 = undefined;
            if (std.unicode.utf8Encode(cp, &buf)) |len| {
                const out = buf[0..len].*;
                return &out;
            } else |_| {}
        }
        @compileError(std.fmt.comptimePrint(
            "key U+{X:0>4} has no printable name; give its chord a label",
            .{cp},
        ));
    }
}

// --- tests ---

const TestAction = enum { quit, switch_tab, palette, help, scripted };

const test_keys = Keymap(TestAction, &.{
    .{ .action = .switch_tab, .keys = &.{ .of('h'), .of('l'), .of(Key.left), .of(Key.right) },
       .help = "Switch tabs", .hint = .{ .text = "tab", .keys = 2 } },
    .{ .action = .palette, .keys = &.{.ctrl('p')}, .help = "Command palette",
       .hint = .{ .text = "commands" } },
    .{ .action = .help, .keys = &.{.of('?')}, .help = "Toggle help" },
    .{ .action = .scripted, .keys = &.{}, .help = "Reached from the palette only" },
    .{ .action = .quit, .keys = &.{ .of('q'), .ctrl('c') }, .help = "Quit",
       .hint = .{ .text = "quit" } },
});

fn press(cp: u21, mods: Modifiers) Key {
    return .{ .codepoint = cp, .mods = mods };
}

test "Keymap.match returns the action bound to a key" {
    try std.testing.expectEqual(TestAction.switch_tab, test_keys.match(press('l', .{})).?);
    try std.testing.expectEqual(TestAction.switch_tab, test_keys.match(press(Key.left, .{})).?);
    try std.testing.expectEqual(TestAction.palette, test_keys.match(press('p', .{ .ctrl = true })).?);
    try std.testing.expectEqual(TestAction.quit, test_keys.match(press('c', .{ .ctrl = true })).?);
}

test "Keymap.match needs the bound modifiers, no more and no fewer" {
    try std.testing.expectEqual(@as(?TestAction, null), test_keys.match(press('p', .{})));
    try std.testing.expectEqual(@as(?TestAction, null), test_keys.match(press('q', .{ .ctrl = true })));
    try std.testing.expectEqual(@as(?TestAction, null), test_keys.match(press('x', .{})));
}

test "Keymap.help lists keyed actions in order with joined key names" {
    const help = test_keys.help;
    try std.testing.expectEqual(@as(usize, 4), help.len);
    try std.testing.expectEqualStrings("h/l/←/→", help[0].keys);
    try std.testing.expectEqualStrings("Switch tabs", help[0].text);
    try std.testing.expectEqualStrings("Ctrl-P", help[1].keys);
    try std.testing.expectEqualStrings("?", help[2].keys);
    try std.testing.expectEqualStrings("q/Ctrl-C", help[3].keys);
}

test "Keymap.hints shows only hinted bindings and only their leading keys" {
    try std.testing.expectEqualStrings("h/l: tab  Ctrl-P: commands  q: quit", test_keys.hints);
}

test "Keymap.keysOf names one action's keys" {
    try std.testing.expectEqualStrings("Ctrl-P", test_keys.keysOf(.palette));
    try std.testing.expectEqualStrings("", test_keys.keysOf(.scripted));
}

test "Keymap: the first binding wins when loose matching fits two" {
    // A shifted g arrives carrying both the letter and the capital,
    // so it satisfies both spellings below.
    const Act = enum { first, second };
    const keys = Keymap(Act, &.{
        .{ .action = .first, .keys = &.{.of('G')}, .help = "" },
        .{ .action = .second, .keys = &.{.{ .codepoint = 'g', .mods = .{ .shift = true } }}, .help = "" },
    });
    const shifted: Key = .{ .codepoint = 'g', .shifted_codepoint = 'G', .text = "G", .mods = .{ .shift = true } };
    try std.testing.expectEqual(Act.first, keys.match(shifted).?);
}

test "Keymap: names cover special keys, function keys and modifiers" {
    try std.testing.expectEqualStrings("Esc", comptime label(.of(Key.escape)));
    try std.testing.expectEqualStrings("PgDn", comptime label(.of(Key.page_down)));
    try std.testing.expectEqualStrings("F5", comptime label(.of(Key.f5)));
    try std.testing.expectEqualStrings("Alt-Enter", comptime label(.alt(Key.enter)));
    try std.testing.expectEqualStrings("Shift-Tab", comptime label(.{ .codepoint = Key.tab, .mods = .{ .shift = true } }));
    try std.testing.expectEqualStrings("é", comptime label(.of('é')));
    try std.testing.expectEqualStrings("⚔", comptime label(.of('⚔')));
    try std.testing.expectEqualStrings("🛡", comptime label(.of('🛡')));
    try std.testing.expectEqualStrings("Num+", comptime label(.{ .codepoint = Key.kp_add, .label = "Num+" }));
}
