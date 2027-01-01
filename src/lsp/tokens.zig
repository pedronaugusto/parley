//! Semantic tokens: what each stretch of a text is, as the numbers the protocol
//! writes, five a token, each token placed from the one before it.
const std = @import("std");
const aegis = @import("aegis");
const types = @import("types.zig");
const text = @import("text.zig");

const Allocator = std.mem.Allocator;

/// Writes a text's tokens. One over several lines is written a line at a time,
/// which every client reads.
pub const Encoder = struct {
    lines: *const text.Lines,
    data: std.ArrayList(u32) = .empty,
    /// Where the token before began, and its last byte's end.
    last: types.Position = .{ .line = 0, .character = 0 },
    at: usize = 0,

    /// `lines` stays until the last token is added.
    pub fn init(lines: *const text.Lines) Encoder {
        return .{ .lines = lines };
    }

    pub fn deinit(e: *Encoder, gpa: Allocator) void {
        e.data.deinit(gpa);
    }

    /// The token of the bytes from `start` to `end`, not before the end of the
    /// one before. `kind` is its type's place in the server's
    /// `SemanticTokensLegend`, and `modifiers` a bit for each modifier's place.
    /// An empty one is not written.
    pub fn add(e: *Encoder, gpa: Allocator, start: usize, end: usize, kind: u32, modifiers: u32) Allocator.Error!void {
        aegis.assert.invariant(e.at <= start and start <= end and end <= e.lines.text.len, "tokens are added in the text's order");
        e.at = end;
        var from = start;
        while (from < end) {
            const found = text.Break.after(e.lines.text[0..end], from);
            const stop = if (found) |f| f.at else end;
            if (stop > from) try e.piece(gpa, from, stop, kind, modifiers);
            from = (found orelse return).next;
        }
    }

    /// One in a single line.
    fn piece(e: *Encoder, gpa: Allocator, start: usize, end: usize, kind: u32, modifiers: u32) Allocator.Error!void {
        const range = e.lines.range(start, end);
        const down = range.start.line - e.last.line;
        try e.data.appendSlice(gpa, &.{
            down,
            if (down == 0) range.start.character - e.last.character else range.start.character,
            range.end.character - range.start.character,
            kind,
            modifiers,
        });
        e.last = range.start;
    }

    /// The numbers, the caller's to free: `SemanticTokens.data`.
    pub fn finish(e: *Encoder, gpa: Allocator) Allocator.Error![]const u32 {
        return e.data.toOwnedSlice(gpa);
    }
};

/// Reads `SemanticTokens.data`, a token at a time.
pub const Decoder = struct {
    data: []const u32,
    last: types.Position = .{ .line = 0, .character = 0 },

    pub const Token = struct { start: types.Position, length: u32, kind: u32, modifiers: u32 };

    pub fn init(data: []const u32) Decoder {
        return .{ .data = data };
    }

    /// The next token; null at the end. `Malformed`: a part of one is left, or
    /// it is past the last line or character there can be.
    pub fn next(d: *Decoder) error{Malformed}!?Token {
        if (d.data.len == 0) return null;
        if (d.data.len < 5) return error.Malformed;
        const down, const along, const length, const kind, const modifiers = d.data[0..5].*;
        const start: types.Position = .{
            .line = std.math.add(u32, d.last.line, down) catch return error.Malformed,
            .character = if (down == 0) std.math.add(u32, d.last.character, along) catch return error.Malformed else along,
        };
        // Where it ends is a place too.
        _ = std.math.add(u32, start.character, length) catch return error.Malformed;
        d.data = d.data[5..];
        d.last = start;
        return .{ .start = start, .length = length, .kind = kind, .modifiers = modifiers };
    }
};

/// The edit that makes `after` of `before`, for `SemanticTokensDelta.edits`,
/// its numbers a part of `after`; null where they are the same.
pub fn difference(before: []const u32, after: []const u32) ?types.SemanticTokensEdit {
    const shorter = @min(before.len, after.len);
    const head = std.mem.findDiff(u32, before, after) orelse return null;
    var tail: usize = 0;
    while (tail < shorter - head and before[before.len - 1 - tail] == after[after.len - 1 - tail]) tail += 1;
    return .{
        // safe: a message of more numbers than this is longer than any that is sent.
        .start = @intCast(head),
        .delete_count = @intCast(before.len - tail - head),
        .data = after[head .. after.len - tail],
    };
}
