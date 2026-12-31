//! Positions in a text as the protocol counts them, a line and a character,
//! and the byte offsets a program holds it by; and a text's edits, applied.
//!
//! A line ends at `\n`, `\r\n` or `\r`. A character is counted in the units the
//! two sides agreed on (`Encoding`).
const std = @import("std");
const aegis = @import("aegis");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Position = types.Position;
const Range = types.Range;

/// The units a position's character counts.
pub const Encoding = enum {
    /// Bytes.
    utf_8,
    /// UTF-16 code units, the protocol's default: two for a character past
    /// U+FFFF.
    utf_16,
    /// Characters.
    utf_32,

    /// What a server takes of a client's offer
    /// (`GeneralClientCapabilities.position_encodings`): UTF-8 where it is
    /// offered, which counts what a program does, and else UTF-16, which every
    /// client has.
    pub fn chosen(offered: ?[]const types.PositionEncodingKind) Encoding {
        for (offered orelse &.{}) |each| if (each == .utf_8) return .utf_8;
        return .utf_16;
    }
    /// What a server says it counts in (`ServerCapabilities.position_encoding`),
    /// as a client reads it: UTF-16 where it says nothing. Null for one nobody
    /// knows.
    pub fn of(said: ?types.PositionEncodingKind) ?Encoding {
        return switch (said orelse return .utf_16) {
            .utf_8 => .utf_8,
            .utf_16 => .utf_16,
            .utf_32 => .utf_32,
            .other => null,
        };
    }
    /// The protocol's word for it.
    pub fn kind(encoding: Encoding) types.PositionEncodingKind {
        return switch (encoding) {
            inline else => |e| @unionInit(types.PositionEncodingKind, @tagName(e), {}),
        };
    }

    fn width(encoding: Encoding, bytes: usize) u32 {
        return switch (encoding) {
            // safe: a character has four bytes at most.
            .utf_8 => @intCast(bytes),
            .utf_16 => if (bytes == 4) 2 else 1,
            .utf_32 => 1,
        };
    }
};

/// The byte offset of `at` in `text`. A line past the last is the text's end; a
/// character past its line's end is that end, as the protocol asks; one in the
/// middle of a character is its start. A byte that is not UTF-8 counts as a
/// character.
pub fn offset(text: []const u8, at: Position, encoding: Encoding) usize {
    var start: usize = 0;
    var line: u32 = 0;
    while (line < at.line) : (line += 1) start = (Break.after(text, start) orelse return text.len).next;
    const end = if (Break.after(text, start)) |found| found.at else text.len;
    var units: u32 = 0;
    var index = start;
    while (index < end) {
        const length = characterLength(text[index..end]);
        const width = encoding.width(length);
        if (width > at.character - units) break;
        units += width;
        index += length;
    }
    return index;
}

/// The bytes of `range` in `text`, from its start to its end: none where it
/// ends before it starts.
pub fn span(text: []const u8, range: Range, encoding: Encoding) struct { start: usize, end: usize } {
    const start = offset(text, range.start, encoding);
    return .{ .start = start, .end = @max(start, offset(text, range.end, encoding)) };
}

/// The position of byte `at` in `text`; past the text it is its end.
pub fn position(text: []const u8, at: usize, encoding: Encoding) Position {
    const end = @min(at, text.len);
    var mark: Lines.Mark = .{ .byte = 0, .at = .{ .line = 0, .character = 0 } };
    while (Break.after(text, mark.byte)) |found| {
        if (found.next > end) break;
        mark = .{ .byte = found.next, .at = .{ .line = mark.at.line + 1, .character = 0 } };
    }
    return walked(text, mark, end, encoding);
}

/// The position of byte `end`, reached from `mark` in the same line.
fn walked(text: []const u8, mark: Lines.Mark, end: usize, encoding: Encoding) Position {
    var units = mark.at.character;
    var index = mark.byte;
    while (index < end) {
        const length = characterLength(text[index..]);
        // One that `end` is in the middle of is not passed.
        if (index + length > end) break;
        units += encoding.width(length);
        index += length;
    }
    return .{ .line = mark.at.line, .character = units };
}

/// How many bytes the character that begins `text`, which holds one, has: one
/// for a byte that begins none.
fn characterLength(text: []const u8) usize {
    if (text[0] < 0x80) return 1;
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return 1;
    if (length > text.len or !std.unicode.utf8ValidateSlice(text[0..length])) return 1;
    return length;
}

/// The end of a line, and where the next begins.
pub const Break = struct {
    at: usize,
    next: usize,

    /// The first in `text` from byte `from` on; null in the last line.
    pub fn after(text: []const u8, from: usize) ?Break {
        const at = std.mem.findAnyPos(u8, text, from, "\r\n") orelse return null;
        const both = text[at] == '\r' and at + 1 < text.len and text[at + 1] == '\n';
        return .{ .at = at, .next = at + 1 + @intFromBool(both) };
    }
};

/// A text's positions by lookup, for an answer that holds many: a position is
/// found by a search and a walk of `stride` bytes at most, wherever in the text
/// it is.
pub const Lines = struct {
    text: []const u8,
    encoding: Encoding,
    /// Where each line starts, and each `stride` bytes of a long one, in order.
    marks: []const Mark,

    const stride = 4096;

    /// Where a character starts, and its position.
    pub const Mark = struct { byte: usize, at: Position };

    /// The table of `text`, which has to stay as long as it is used; its marks
    /// are on `gpa`.
    pub fn init(gpa: Allocator, text: []const u8, encoding: Encoding) Allocator.Error!Lines {
        var marks: std.ArrayList(Mark) = .empty;
        errdefer marks.deinit(gpa);
        var mark: Mark = .{ .byte = 0, .at = .{ .line = 0, .character = 0 } };
        while (true) {
            try marks.append(gpa, mark);
            const found = Break.after(text, mark.byte);
            const end = if (found) |f| f.at else text.len;
            while (end - mark.byte > stride) {
                var next = mark.byte;
                var units = mark.at.character;
                while (next < mark.byte + stride) {
                    const length = characterLength(text[next..end]);
                    units += encoding.width(length);
                    next += length;
                }
                mark = .{ .byte = next, .at = .{ .line = mark.at.line, .character = units } };
                try marks.append(gpa, mark);
            }
            const next = (found orelse break).next;
            mark = .{ .byte = next, .at = .{ .line = mark.at.line + 1, .character = 0 } };
        }
        return .{ .text = text, .encoding = encoding, .marks = try marks.toOwnedSlice(gpa) };
    }

    pub fn deinit(lines: *Lines, gpa: Allocator) void {
        gpa.free(lines.marks);
        lines.* = undefined;
    }

    /// The mark `byte` is reached from: the last at or before it.
    fn before(lines: *const Lines, byte: usize) Mark {
        var low: usize = 0;
        var high = lines.marks.len;
        while (high - low > 1) {
            const middle = low + (high - low) / 2;
            if (lines.marks[middle].byte <= byte) low = middle else high = middle;
        }
        return lines.marks[low];
    }

    /// `position` of `byte`.
    pub fn of(lines: *const Lines, byte: usize) Position {
        const end = @min(byte, lines.text.len);
        return walked(lines.text, lines.before(end), end, lines.encoding);
    }

    /// The range from byte `start` to byte `end`.
    pub fn range(lines: *const Lines, start: usize, end: usize) Range {
        return .{ .start = lines.of(start), .end = lines.of(end) };
    }
};

/// `before` with a client's changes to it (`DidChangeTextDocumentParams`), each
/// counted in what the one before it left; the caller's to free. Null where
/// `before` is, and no change gives the whole text: an edit counted in a text
/// nobody has would land in another place.
pub fn changed(gpa: Allocator, before: ?[]const u8, changes: []const types.TextDocumentContentChangeEvent, encoding: Encoding) Allocator.Error!?[]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(gpa);
    // What stood before the last whole text does not matter.
    var from = changes.len;
    var given = before;
    while (from > 0) : (from -= 1) switch (changes[from - 1]) {
        .text_document_content_change_whole_document => |whole| {
            given = whole.text;
            break;
        },
        .text_document_content_change_partial => {},
    };
    try text.appendSlice(gpa, given orelse return null);
    for (changes[from..]) |change| switch (change) {
        .text_document_content_change_partial => |part| {
            const at = span(text.items, part.range, encoding);
            try text.replaceRange(gpa, at.start, at.end - at.start, part.text);
        },
        .text_document_content_change_whole_document => aegis.assert.never("the last whole text is before these"),
    };
    return try text.toOwnedSlice(gpa);
}

/// `before` with `edits`, an answer's, each counted in `before` itself, in any
/// order; the caller's to free. Those at one place are inserted in the order
/// they are given. `Overlap`: two of them change the same text.
pub fn edited(gpa: Allocator, before: []const u8, edits: []const types.TextEdit, encoding: Encoding) (Allocator.Error || error{Overlap})![]u8 {
    var lines: Offsets = try .init(gpa, before, encoding);
    defer lines.deinit(gpa);
    const Placed = struct {
        start: usize,
        end: usize,
        text: []const u8,

        fn isBefore(_: void, a: @This(), b: @This()) bool {
            return a.start < b.start or (a.start == b.start and a.end < b.end);
        }
    };
    const placed = try gpa.alloc(Placed, edits.len);
    defer gpa.free(placed);
    for (placed, edits) |*p, edit| {
        const start = lines.of(edit.range.start);
        p.* = .{ .start = start, .end = @max(start, lines.of(edit.range.end)), .text = edit.new_text };
    }
    // Stable: those at one place stay in their order.
    std.mem.sort(Placed, placed, {}, Placed.isBefore);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var at: usize = 0;
    for (placed) |p| {
        if (p.start < at) return error.Overlap;
        try out.appendSlice(gpa, before[at..p.start]);
        try out.appendSlice(gpa, p.text);
        at = p.end;
    }
    try out.appendSlice(gpa, before[at..]);
    return try out.toOwnedSlice(gpa);
}

/// `offset` by lookup: where each line starts.
const Offsets = struct {
    text: []const u8,
    encoding: Encoding,
    starts: std.ArrayList(usize),

    fn init(gpa: Allocator, text: []const u8, encoding: Encoding) Allocator.Error!Offsets {
        var starts: std.ArrayList(usize) = .empty;
        errdefer starts.deinit(gpa);
        try starts.append(gpa, 0);
        while (Break.after(text, starts.items[starts.items.len - 1])) |found| try starts.append(gpa, found.next);
        return .{ .text = text, .encoding = encoding, .starts = starts };
    }

    fn deinit(o: *Offsets, gpa: Allocator) void {
        o.starts.deinit(gpa);
    }

    fn of(o: *const Offsets, at: Position) usize {
        if (at.line >= o.starts.items.len) return o.text.len;
        const start = o.starts.items[at.line];
        return start + offset(o.text[start..], .{ .line = 0, .character = at.character }, o.encoding);
    }
};
