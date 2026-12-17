//! What the choice widgets share about options taken from an enum.
//!
//! A widget that offers one value of an enum needs the same three
//! things whatever it looks like: confirmation that the enum can
//! serve as a fixed option set, the options in declaration order,
//! and a label for each. Keeping them here makes every such widget
//! word and order its options the same way.

const std = @import("std");
const vaxis = @import("vaxis");

/// Fails the build unless the enum can serve as an option set: one
/// that names every value it can hold and holds at least one.
pub fn check(comptime E: type, comptime widget: []const u8) void {
    const info = switch (@typeInfo(E)) {
        .@"enum" => |e| e,
        else => @compileError("a " ++ widget ++ "'s options must be an enum"),
    };
    if (!info.is_exhaustive) @compileError("a " ++ widget ++
        " needs every option named, so the enum must be exhaustive");
    if (info.fields.len == 0) @compileError("a " ++ widget ++ " needs at least one option");
}

pub fn count(comptime E: type) usize {
    return @typeInfo(E).@"enum".fields.len;
}

/// The options in declaration order, which is the order shown.
pub fn options(comptime E: type) [count(E)]E {
    return comptime blk: {
        var out: [count(E)]E = undefined;
        for (@typeInfo(E).@"enum".fields, 0..) |field, i| out[i] = @field(E, field.name);
        break :blk out;
    };
}

/// Position of an option in the shown order.
pub fn indexOf(comptime E: type, option: E) usize {
    inline for (comptime options(E), 0..) |candidate, i| {
        if (candidate == option) return i;
    }
    unreachable;
}

/// The text shown for an option: the enum's own label function when
/// it declares one, for wording a tag name cannot carry, otherwise
/// the tag name with underscores as spaces and a leading capital.
pub fn label(comptime E: type, option: E) []const u8 {
    if (comptime @hasDecl(E, "label")) return E.label(option);
    return switch (option) {
        inline else => |tag| comptime phrase(@tagName(tag)),
    };
}

/// Columns the widest label needs. Only usable when every label is
/// known while compiling, which derived labels always are.
pub fn widestLabel(comptime E: type) u16 {
    return comptime blk: {
        @setEvalBranchQuota(100_000 * count(E));
        var widest: usize = 0;
        for (options(E)) |option| {
            const text = label(E, option);
            widest = @max(widest, vaxis.gwidth.gwidth(text, .unicode));
        }
        break :blk @intCast(widest);
    };
}

/// A tag or field name as words: underscores become spaces and the
/// first letter a capital.
pub fn phrase(comptime tag: []const u8) []const u8 {
    comptime {
        var out: [tag.len]u8 = undefined;
        for (tag, 0..) |c, i| out[i] = if (c == '_') ' ' else c;
        if (out.len > 0) out[0] = std.ascii.toUpper(out[0]);
        const final = out;
        return &final;
    }
}

test "choice.label: tag names read as phrases" {
    const E = enum { very_hard, x };
    try std.testing.expectEqualStrings("Very hard", label(E, .very_hard));
    try std.testing.expectEqualStrings("X", label(E, .x));
}

test "choice.label: an enum's own label function wins" {
    const E = enum {
        a,
        pub fn label(_: @This()) []const u8 {
            return "Custom";
        }
    };
    try std.testing.expectEqualStrings("Custom", label(E, .a));
}

test "choice.options and indexOf follow declaration order, not values" {
    const E = enum(u8) { last = 9, first = 1 };
    const all = options(E);
    try std.testing.expectEqual(E.last, all[0]);
    try std.testing.expectEqual(@as(usize, 1), indexOf(E, .first));
}

test "choice.widestLabel counts columns of the longest label" {
    const E = enum { a, much_longer };
    try std.testing.expectEqual(@as(u16, 11), widestLabel(E));
}

test "choice.widestLabel: wide characters take two columns" {
    const E = enum {
        a,
        pub fn label(_: @This()) []const u8 {
            return "戦い";
        }
    };
    try std.testing.expectEqual(@as(u16, 4), widestLabel(E));
}
