//! The request headers 2026-07-28 Streamable HTTP mirrors from the body
//! (`Mcp-Method`, `Mcp-Name`, `Mcp-Param-{name}`), and the Base64 sentinel
//! a value that is not plain ASCII travels in: `=?base64?{value}?=`.
const std = @import("std");

const base64 = std.base64.standard;
const Allocator = std.mem.Allocator;

pub const protocol_version = "MCP-Protocol-Version";
pub const method = "Mcp-Method";
pub const name = "Mcp-Name";
pub const param_prefix = "Mcp-Param-";
pub const session_id = "Mcp-Session-Id";

const prefix = "=?base64?";
const suffix = "?=";

/// Whether `value` may travel as a header value as it is: visible ASCII,
/// space and tab, no space or tab at either end, and not spelling the
/// sentinel itself.
pub fn plain(value: []const u8) bool {
    if (value.len != 0 and (isSpace(value[0]) or isSpace(value[value.len - 1]))) return false;
    for (value) |c| if (!(c == '\t' or (c >= 0x20 and c <= 0x7e))) return false;
    return !sentinel(value);
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn sentinel(value: []const u8) bool {
    return value.len >= prefix.len + suffix.len and std.mem.startsWith(u8, value, prefix) and std.mem.endsWith(u8, value, suffix);
}

/// `value` as a header carries it: as it is when plain, else in the
/// sentinel, on `arena`.
pub fn encode(arena: Allocator, value: []const u8) Allocator.Error![]const u8 {
    if (plain(value)) return value;
    const out = try arena.alloc(u8, prefix.len + base64.Encoder.calcSize(value.len) + suffix.len);
    @memcpy(out[0..prefix.len], prefix);
    _ = base64.Encoder.encode(out[prefix.len .. out.len - suffix.len], value);
    @memcpy(out[out.len - suffix.len ..], suffix);
    return out;
}

/// `Invalid`: a value with a byte no header value holds, or a sentinel
/// whose content is not Base64.
pub const DecodeError = error{ Invalid, OutOfMemory };

/// What a header's value stands for: the value itself, or what its
/// sentinel holds, on `arena`.
pub fn decode(arena: Allocator, value: []const u8) DecodeError![]const u8 {
    for (value) |c| if (!(c == '\t' or (c >= 0x20 and c <= 0x7e))) return error.Invalid;
    if (!sentinel(value)) return value;
    const body = value[prefix.len .. value.len - suffix.len];
    const len = base64.Decoder.calcSizeForSlice(body) catch return error.Invalid;
    const out = try arena.alloc(u8, len);
    base64.Decoder.decode(out, body) catch return error.Invalid;
    return out;
}

/// Whether `a` and `b`, as JSON writes numbers, are one number: `42` and
/// `42.0` are, `9007199254740992` and `9007199254740993` are not. What
/// JSON does not write (`0x2a`, `4_2`, `+42`) is no number.
pub fn sameNumber(a: []const u8, b: []const u8) bool {
    const x = Number.parse(a) orelse return false;
    const y = Number.parse(b) orelse return false;
    if (x.len == 0 or y.len == 0) return x.len == y.len;
    if (x.negative != y.negative or x.lead != y.lead or x.len != y.len) return false;
    for (0..x.len) |i| if (x.digit(i) != y.digit(i)) return false;
    return true;
}

/// A number by its significant digits and where the first of them stands,
/// so that each value has one form however long it is.
const Number = struct {
    negative: bool,
    /// The digits before the point, then those after it.
    whole: []const u8,
    fraction: []const u8,
    /// The first significant digit, and how many there are from it to the
    /// last; none for zero.
    first: usize,
    len: usize,
    /// The power of ten the first significant digit counts.
    lead: i64,

    fn parse(text: []const u8) ?Number {
        const negative = std.mem.startsWith(u8, text, "-");
        const unsigned = text[@intFromBool(negative)..];
        const mark = std.mem.findAny(u8, unsigned, "eE") orelse unsigned.len;
        const mantissa = unsigned[0..mark];
        const point = std.mem.findScalar(u8, mantissa, '.') orelse mantissa.len;
        var n: Number = .{ .negative = negative, .whole = mantissa[0..point], .fraction = "", .first = 0, .len = 0, .lead = 0 };
        if (!digits(n.whole) or (n.whole.len > 1 and n.whole[0] == '0')) return null;
        if (point < mantissa.len) {
            n.fraction = mantissa[point + 1 ..];
            if (!digits(n.fraction)) return null;
        }
        var exponent: i32 = 0;
        if (mark < unsigned.len) {
            const written = unsigned[mark + 1 ..];
            const signed = written.len != 0 and (written[0] == '-' or written[0] == '+');
            if (!digits(written[@intFromBool(signed)..])) return null;
            exponent = std.fmt.parseInt(i32, written, 10) catch return null;
        }
        const total = n.whole.len + n.fraction.len;
        while (n.first < total and n.digit(0) == '0') n.first += 1;
        if (n.first == total) return n;
        n.len = total - n.first;
        while (n.digit(n.len - 1) == '0') n.len -= 1;
        const before: i64 = @intCast(n.whole.len); // safe: a slice's length is far below i64's
        const skipped: i64 = @intCast(n.first); // safe: at most a slice's length
        n.lead = before - 1 - skipped + exponent;
        return n;
    }

    /// The significant digit `i`.
    fn digit(n: Number, i: usize) u8 {
        const at = n.first + i;
        return if (at < n.whole.len) n.whole[at] else n.fraction[at - n.whole.len];
    }

    fn digits(text: []const u8) bool {
        for (text) |c| if (!std.ascii.isDigit(c)) return false;
        return text.len != 0;
    }
};
