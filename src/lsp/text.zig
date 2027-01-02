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
    return placeFrom(text, .{}, at, encoding).byte;
}

/// The bytes of `range` in `text`, from its start to its end. One whose end is
/// before its start is read the other way round, as editors do.
pub fn span(text: []const u8, range: Range, encoding: Encoding) struct { start: usize, end: usize } {
    const a = offset(text, range.start, encoding);
    const b = offset(text, range.end, encoding);
    return .{ .start = @min(a, b), .end = @max(a, b) };
}

/// The position of byte `at` in `text`; past the text it is its end, and
/// between the `\r` and the `\n` that end a line, the line's. A count past what
/// a position can say stays at the most it can.
pub fn position(text: []const u8, at: usize, encoding: Encoding) Position {
    return markFrom(text, .{}, at, encoding).at;
}

/// What a walk over a text passes at once: a character, or a line's end.
const Step = struct {
    bytes: usize,
    ends_line: bool,

    /// The one `text`, which is not empty, begins with.
    fn of(text: []const u8) Step {
        return switch (text[0]) {
            '\n' => .{ .bytes = 1, .ends_line = true },
            '\r' => .{ .bytes = if (text.len > 1 and text[1] == '\n') 2 else 1, .ends_line = true },
            else => .{ .bytes = characterLength(text), .ends_line = false },
        };
    }

    fn after(step: Step, at: Position, encoding: Encoding) Position {
        if (step.ends_line) return .{ .line = at.line +| 1, .character = 0 };
        return .{ .line = at.line, .character = at.character +| encoding.width(step.bytes) };
    }
};

/// How many bytes the character that begins `text`, which holds one, has: one
/// for a byte that begins none.
fn characterLength(text: []const u8) usize {
    if (text[0] < 0x80) return 1;
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return 1;
    if (length > text.len or !std.unicode.utf8ValidateSlice(text[0..length])) return 1;
    return length;
}

/// The last place at or before byte `to` that a walk from `from` comes to.
fn markFrom(text: []const u8, from: Lines.Mark, to: usize, encoding: Encoding) Lines.Mark {
    var mark = from;
    const end = @min(to, text.len);
    while (mark.byte < end) {
        const step: Step = .of(text[mark.byte..]);
        // One that `to` is in the middle of is not passed.
        if (step.bytes > end - mark.byte) break;
        mark = .{ .byte = mark.byte + step.bytes, .at = step.after(mark.at, encoding) };
    }
    return mark;
}

/// Where a position is in a text.
const Place = struct {
    byte: usize,
    /// Whether it is between the two halves of the surrogate pair that begins
    /// at `byte`.
    in_pair: bool = false,

    fn isBefore(a: Place, b: Place) bool {
        return a.byte < b.byte or (a.byte == b.byte and !a.in_pair and b.in_pair);
    }

    fn eql(a: Place, b: Place) bool {
        return a.byte == b.byte and a.in_pair == b.in_pair;
    }
};

/// The place of `at`, which is not before `from`.
fn placeFrom(text: []const u8, from: Lines.Mark, at: Position, encoding: Encoding) Place {
    var mark = from;
    while (mark.byte < text.len) {
        const step: Step = .of(text[mark.byte..]);
        if (mark.at.line == at.line) {
            if (step.ends_line) break;
            const left = at.character - mark.at.character;
            if (encoding.width(step.bytes) > left) return .{ .byte = mark.byte, .in_pair = encoding == .utf_16 and left != 0 };
        }
        mark = .{ .byte = mark.byte + step.bytes, .at = step.after(mark.at, encoding) };
    }
    return .{ .byte = mark.byte };
}

fn isBefore(a: Position, b: Position) bool {
    return a.line < b.line or (a.line == b.line and a.character < b.character);
}

/// The end of a line, and where the next begins.
pub const Break = struct {
    at: usize,
    next: usize,

    /// The first in `text` from byte `from` on; null in the last line.
    pub fn after(text: []const u8, from: usize) ?Break {
        const at = std.mem.findAnyPos(u8, text, from, "\r\n") orelse return null;
        return .{ .at = at, .next = at + Step.of(text[at..]).bytes };
    }
};

/// How many bytes of a text lie between two of its marks, and in one piece of a
/// text being changed, about: fewer make a change cheaper, and a search longer.
const stride = 1024;

/// A text's positions by lookup, for what asks for many: either way, a place is
/// found by a search and a short walk, wherever in the text it is.
pub const Lines = struct {
    text: []const u8,
    encoding: Encoding,
    /// The text's start and its end, and places between them no further apart
    /// than `longest_walk`, in order.
    marks: []const Mark,
    /// Whether the client's text may have other characters here than this one
    /// has: one of the two had half of a surrogate pair, which UTF-8 has no
    /// bytes for and U+FFFD stands for, and two halves that came apart are one
    /// character to the client. It is as many UTF-16 units all the same, so
    /// what comes after it is where the client has it. Set where the text that
    /// was given holds U+FFFD, which may be the client's own, or a change left
    /// a half; no later change takes it back, and a whole text without U+FFFD
    /// does.
    may_differ: bool = false,

    /// The most bytes from one mark to the next.
    pub const longest_walk = 3 * stride;

    /// Where a character starts, or a line's end, and its position.
    pub const Mark = struct { byte: usize = 0, at: Position = .{ .line = 0, .character = 0 } };

    /// The table of `text`, which has to stay as long as it is used; its marks
    /// are on `gpa`.
    pub fn init(gpa: Allocator, text: []const u8, encoding: Encoding) Allocator.Error!Lines {
        var marks: std.ArrayList(Mark) = .empty;
        errdefer marks.deinit(gpa);
        var mark: Mark = .{};
        try marks.append(gpa, mark);
        while (mark.byte < text.len) {
            mark = pieceFrom(text, mark, encoding);
            try marks.append(gpa, mark);
        }
        return .{ .text = text, .encoding = encoding, .marks = try marks.toOwnedSlice(gpa), .may_differ = holdsHalf(text) };
    }

    pub fn deinit(lines: *Lines, gpa: Allocator) void {
        gpa.free(lines.marks);
        lines.* = undefined;
    }

    /// The last mark at or before `byte`.
    fn beforeByte(lines: *const Lines, byte: usize) Mark {
        return lines.marks[std.sort.partitionPoint(Mark, lines.marks, byte, startsByByte) - 1];
    }

    fn startsByByte(byte: usize, mark: Mark) bool {
        return mark.byte <= byte;
    }

    /// The last mark at or before `at`.
    fn beforePosition(lines: *const Lines, at: Position) Mark {
        return lines.marks[std.sort.partitionPoint(Mark, lines.marks, at, startsByPosition) - 1];
    }

    fn startsByPosition(at: Position, mark: Mark) bool {
        return !isBefore(at, mark.at);
    }

    /// `position` of `byte`.
    pub fn of(lines: *const Lines, byte: usize) Position {
        return markFrom(lines.text, lines.beforeByte(byte), byte, lines.encoding).at;
    }

    /// The range from byte `start` to byte `end`.
    pub fn range(lines: *const Lines, start: usize, end: usize) Range {
        return .{ .start = lines.of(start), .end = lines.of(end) };
    }

    fn place(lines: *const Lines, at: Position) Place {
        return placeFrom(lines.text, lines.beforePosition(at), at, lines.encoding);
    }

    /// `offset` of `at`.
    pub fn offset(lines: *const Lines, at: Position) usize {
        return lines.place(at).byte;
    }
};

/// The end of the piece of `text` that begins at `from`: `stride` bytes on, or
/// where the character or line's end that is there ends, or the text.
fn pieceFrom(text: []const u8, from: Lines.Mark, encoding: Encoding) Lines.Mark {
    var mark = from;
    while (mark.byte < text.len and mark.byte - from.byte < stride) {
        const step: Step = .of(text[mark.byte..]);
        mark = .{ .byte = mark.byte + step.bytes, .at = step.after(mark.at, encoding) };
    }
    return mark;
}

/// What stands for half of a surrogate pair, which UTF-8 has no bytes for: one
/// UTF-16 unit, as the half is.
const half = "\u{fffd}";

/// Whether `text` has what may stand for one.
fn holdsHalf(text: []const u8) bool {
    return std.mem.find(u8, text, half) != null;
}

/// A text put together of parts, an edge of which may be in the middle of a
/// surrogate pair: a first half and a second that come to stand together are
/// the character they are, and one alone is `half`.
const Joined = struct {
    bytes: std.ArrayList(u8) = .empty,
    /// The character whose first half is the last that was put in.
    first: ?u21 = null,
    /// Whether one stands alone in it.
    has_half: bool = false,

    fn append(j: *Joined, gpa: Allocator, part: []const u8) Allocator.Error!void {
        if (part.len == 0) return;
        try j.end(gpa);
        try j.bytes.appendSlice(gpa, part);
    }

    /// The first half of the character that begins `text`.
    fn appendFirst(j: *Joined, gpa: Allocator, text: []const u8) Allocator.Error!void {
        try j.end(gpa);
        j.first = pairOf(text);
    }

    /// The second half of the character that begins `text`.
    fn appendSecond(j: *Joined, gpa: Allocator, text: []const u8) Allocator.Error!void {
        const first = j.first orelse return j.appendHalf(gpa);
        // A half is ten bits: the upper ones of a character, and the lower.
        const character = (first & ~@as(u21, 0x3ff)) | (pairOf(text) & 0x3ff);
        var bytes: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(character, &bytes) catch aegis.assert.never("two halves of a pair are a character");
        try j.bytes.appendSlice(gpa, bytes[0..length]);
        j.first = null;
    }

    /// What was put in last is the end, or has no second half after it.
    fn end(j: *Joined, gpa: Allocator) Allocator.Error!void {
        if (j.first == null) return;
        try j.appendHalf(gpa);
        j.first = null;
    }

    fn appendHalf(j: *Joined, gpa: Allocator) Allocator.Error!void {
        j.has_half = true;
        try j.bytes.appendSlice(gpa, half);
    }

    fn clear(j: *Joined) void {
        j.bytes.clearRetainingCapacity();
        j.first = null;
        j.has_half = false;
    }

    /// The character that begins `text`, which a place is in the middle of: one
    /// of two units has four bytes.
    fn pairOf(text: []const u8) u21 {
        return std.unicode.utf8Decode4(text[0..4].*) catch aegis.assert.never("a place is in the middle of a character alone");
    }
};

/// A text being changed, in pieces, and the pieces in blocks: what a change
/// costs is its own length, a look at each block, one at each piece of those it
/// is in, and a walk in the pieces it is in, however long the text and its
/// lines are. No piece ends within a character or a line's end. After an error
/// there is `deinit` alone.
const Pieces = struct {
    gpa: Allocator,
    encoding: Encoding,
    /// `Lines.may_differ` of the text as it is now.
    may_differ: bool,
    blocks: std.ArrayList(Block) = .empty,
    /// What the pieces a change is in become.
    joined: Joined = .{},
    fresh: std.ArrayList(Piece) = .empty,
    /// The pieces of the blocks a change is in, as it leaves them.
    row: std.ArrayList(Piece) = .empty,
    /// The blocks and pieces looked at and moved, and the bytes walked and
    /// copied, for the tests.
    work: u64 = 0,

    const Piece = struct {
        bytes: []const u8,
        /// Whether the bytes are on `gpa`, and not the text's that was given.
        is_owned: bool,
        /// Its end, counted from its start.
        end: Position,
    };

    const Block = struct {
        /// One at least.
        pieces: []const Piece,
        /// The end of the last, counted from the start of the first.
        end: Position,
    };

    /// The most pieces in a block: about as many as there are blocks, for a
    /// text of 16 MiB, so neither is long to look through.
    const most_in_block = 128;

    /// Which piece.
    const At = struct {
        block: usize,
        piece: usize,

        fn eql(a: At, b: At) bool {
            return a.block == b.block and a.piece == b.piece;
        }
    };

    /// The pieces of `lines.text`, which has to stay until `deinit`.
    fn init(gpa: Allocator, lines: *const Lines) Allocator.Error!Pieces {
        var p: Pieces = .{ .gpa = gpa, .encoding = lines.encoding, .may_differ = lines.may_differ };
        errdefer p.deinit();
        try p.fresh.ensureTotalCapacityPrecise(gpa, lines.marks.len - 1);
        for (lines.marks[0 .. lines.marks.len - 1], lines.marks[1..]) |from, to| p.fresh.appendAssumeCapacity(.{
            .bytes = lines.text[from.byte..to.byte],
            .is_owned = false,
            .end = .{
                .line = to.at.line - from.at.line,
                .character = if (to.at.line == from.at.line) to.at.character - from.at.character else to.at.character,
            },
        });
        try p.put(null);
        return p;
    }

    fn deinit(p: *Pieces) void {
        for (p.blocks.items) |block| {
            p.free(block.pieces);
            p.gpa.free(block.pieces);
        }
        p.free(p.fresh.items);
        p.blocks.deinit(p.gpa);
        p.fresh.deinit(p.gpa);
        p.row.deinit(p.gpa);
        p.joined.bytes.deinit(p.gpa);
    }

    fn free(p: *const Pieces, pieces: []const Piece) void {
        for (pieces) |piece| if (piece.is_owned) p.gpa.free(piece.bytes);
    }

    fn sum(at: Position, end: Position) Position {
        return .{ .line = at.line +| end.line, .character = if (end.line == 0) at.character +| end.character else end.character };
    }

    fn bytesAt(p: *const Pieces, at: At) []const u8 {
        return p.blocks.items[at.block].pieces[at.piece].bytes;
    }

    fn pieceBefore(p: *const Pieces, at: At) ?At {
        if (at.piece > 0) return .{ .block = at.block, .piece = at.piece - 1 };
        if (at.block == 0) return null;
        return .{ .block = at.block - 1, .piece = p.blocks.items[at.block - 1].pieces.len - 1 };
    }

    fn pieceAfter(p: *const Pieces, at: At) ?At {
        if (at.piece + 1 < p.blocks.items[at.block].pieces.len) return .{ .block = at.block, .piece = at.piece + 1 };
        return if (at.block + 1 < p.blocks.items.len) .{ .block = at.block + 1, .piece = 0 } else null;
    }

    /// Which piece, and where in it.
    const Found = struct { at: At, place: Place };

    /// Where `wanted` is. There is a block.
    fn find(p: *Pieces, wanted: Position) Found {
        var start: Position = .{ .line = 0, .character = 0 };
        for (p.blocks.items, 0..) |block, b| {
            p.work += 1;
            const past = sum(start, block.end);
            if (!isBefore(wanted, past)) {
                start = past;
                continue;
            }
            for (block.pieces, 0..) |piece, i| {
                p.work += 1;
                const end = sum(start, piece.end);
                if (isBefore(wanted, end)) {
                    const place = placeFrom(piece.bytes, .{ .at = start }, wanted, p.encoding);
                    p.work += place.byte;
                    return .{ .at = .{ .block = b, .piece = i }, .place = place };
                }
                start = end;
            }
            aegis.assert.never("a block ends where its last piece does");
        }
        const last = p.blocks.items.len - 1;
        const at: At = .{ .block = last, .piece = p.blocks.items[last].pieces.len - 1 };
        return .{ .at = at, .place = .{ .byte = p.bytesAt(at).len } };
    }

    /// Puts `text` in the place of `range`. Of a surrogate pair that an edge of
    /// it is in the middle of, the half outside stays.
    fn change(p: *Pieces, range: Range, text: []const u8) Allocator.Error!void {
        p.joined.clear();
        p.may_differ = p.may_differ or holdsHalf(text);
        if (p.blocks.items.len == 0) {
            try p.joined.append(p.gpa, text);
            return p.replace(null);
        }
        const is_reversed = isBefore(range.end, range.start);
        const start = p.find(if (is_reversed) range.end else range.start);
        const end = p.find(if (is_reversed) range.start else range.end);
        // Nothing goes and nothing comes: a pair it is in the middle of is whole.
        if (text.len == 0 and start.at.eql(end.at) and start.place.eql(end.place)) return;
        const first = p.bytesAt(start.at);
        try p.joined.append(p.gpa, first[0..start.place.byte]);
        if (start.place.in_pair) try p.joined.appendFirst(p.gpa, first[start.place.byte..]);
        try p.joined.append(p.gpa, text);
        const left = p.bytesAt(end.at)[end.place.byte..];
        if (end.place.in_pair) try p.joined.appendSecond(p.gpa, left);
        try p.joined.append(p.gpa, if (end.place.in_pair) left[characterLength(left)..] else left);
        try p.joined.end(p.gpa);
        p.may_differ = p.may_differ or p.joined.has_half;
        return p.replace(.{ .first = start.at, .last = end.at });
    }

    /// Pieces that are changed; null where the text is empty.
    const Changed = struct { first: At, last: At };

    /// Puts what is joined in the place of `those`, and with it what it makes
    /// one character or one line's end with.
    fn replace(p: *Pieces, those: ?Changed) Allocator.Error!void {
        var wider = those;
        if (wider) |*w| {
            const bytes = &p.joined.bytes;
            while (p.pieceBefore(w.first)) |at| : (w.first = at) {
                const next = if (bytes.items.len != 0) bytes.items else p.bytesAt(p.pieceAfter(w.last) orelse break);
                if (!mayJoin(p.bytesAt(at), next)) break;
                p.work += bytes.items.len;
                try bytes.insertSlice(p.gpa, 0, p.bytesAt(at));
            }
            while (p.pieceAfter(w.last)) |at| : (w.last = at) {
                if (bytes.items.len == 0 or !mayJoin(bytes.items, p.bytesAt(at))) break;
                try bytes.appendSlice(p.gpa, p.bytesAt(at));
            }
        }
        var rest: []const u8 = p.joined.bytes.items;
        while (rest.len != 0) {
            // The last is longer than the others, and never a short one.
            const end = if (rest.len > 2 * stride) pieceFrom(rest, .{}, p.encoding) else markFrom(rest, .{}, rest.len, p.encoding);
            try p.fresh.ensureUnusedCapacity(p.gpa, 1);
            p.fresh.appendAssumeCapacity(.{ .bytes = try p.gpa.dupe(u8, rest[0..end.byte]), .is_owned = true, .end = end.at });
            rest = rest[end.byte..];
            p.work += 2 * end.byte;
        }
        return p.put(wider);
    }

    /// Puts the fresh pieces in the place of `those`, and cuts the blocks they
    /// are in anew.
    fn put(p: *Pieces, those: ?Changed) Allocator.Error!void {
        const head: []const Piece = if (those) |t| p.blocks.items[t.first.block].pieces[0..t.first.piece] else &.{};
        const tail: []const Piece = if (those) |t| p.blocks.items[t.last.block].pieces[t.last.piece + 1 ..] else &.{};
        p.row.clearRetainingCapacity();
        for ([_][]const Piece{ head, p.fresh.items, tail }) |some| try p.row.appendSlice(p.gpa, some);
        var cut: std.ArrayList(Block) = try .initCapacity(p.gpa, p.row.items.len / (most_in_block / 2) + 1);
        defer cut.deinit(p.gpa);
        errdefer for (cut.items) |block| p.gpa.free(block.pieces);
        var rest: []const Piece = p.row.items;
        while (rest.len != 0) {
            // Half full, so the next changes there do not cut it again.
            const n = if (rest.len > most_in_block) most_in_block / 2 else rest.len;
            var end: Position = .{ .line = 0, .character = 0 };
            for (rest[0..n]) |piece| end = sum(end, piece.end);
            cut.appendAssumeCapacity(.{ .pieces = try p.gpa.dupe(Piece, rest[0..n]), .end = end });
            rest = rest[n..];
        }
        try p.blocks.ensureUnusedCapacity(p.gpa, cut.items.len);
        // Nothing fails from here on, and the blocks stay where they are now.
        // Of the old ones, what is in neither end is gone.
        const old: []const Block = if (those) |t| p.blocks.items[t.first.block .. t.last.block + 1] else &.{};
        for (old, 0..) |block, i| {
            const from = if (i == 0) head.len else 0;
            const past = block.pieces.len - if (i == old.len - 1) tail.len else 0;
            p.free(block.pieces[from..past]);
            p.gpa.free(block.pieces);
            p.work += block.pieces.len;
        }
        const first = if (those) |t| t.first.block else 0;
        p.work += p.row.items.len + cut.items.len;
        if (cut.items.len != old.len) p.work += p.blocks.items.len - first;
        p.blocks.replaceRangeAssumeCapacity(first, old.len, cut.items);
        p.fresh.clearRetainingCapacity();
    }

    /// Whether the end of `before` and the start of `after`, neither empty, are
    /// one character or one line's end, or would be with what comes after it.
    fn mayJoin(before: []const u8, after: []const u8) bool {
        if (before[before.len - 1] == '\r') return after[0] == '\n';
        if (!isContinuation(after[0])) return false;
        // The byte that begins the character, if there is one: three more at
        // most come after it.
        const kept = for (1..@min(before.len, 3) + 1) |back| {
            if (!isContinuation(before[before.len - back])) break back;
        } else return false;
        const length = std.unicode.utf8ByteSequenceLength(before[before.len - kept]) catch return false;
        if (length <= kept) return false;
        if (length - kept > after.len) return true;
        var character: [4]u8 = undefined;
        @memcpy(character[0..kept], before[before.len - kept ..]);
        @memcpy(character[kept..length], after[0 .. length - kept]);
        return std.unicode.utf8ValidateSlice(character[0..length]);
    }

    fn isContinuation(byte: u8) bool {
        return byte & 0xc0 == 0x80;
    }

    /// The text as it is now, and its table, both on `gpa`.
    fn finish(p: *const Pieces) Allocator.Error!Lines {
        var length: usize = 0;
        var count: usize = 0;
        for (p.blocks.items) |block| {
            count += block.pieces.len;
            for (block.pieces) |piece| length += piece.bytes.len;
        }
        const text = try p.gpa.alloc(u8, length);
        errdefer p.gpa.free(text);
        var marks: std.ArrayList(Lines.Mark) = try .initCapacity(p.gpa, count + 1);
        errdefer marks.deinit(p.gpa);
        var mark: Lines.Mark = .{};
        marks.appendAssumeCapacity(mark);
        for (p.blocks.items) |block| for (block.pieces) |piece| {
            @memcpy(text[mark.byte..][0..piece.bytes.len], piece.bytes);
            mark = .{ .byte = mark.byte + piece.bytes.len, .at = sum(mark.at, piece.end) };
            // What a deletion left of a piece is looked up with the next.
            const is_last = mark.byte == length;
            if (is_last or mark.byte - marks.items[marks.items.len - 1].byte >= stride / 2) marks.appendAssumeCapacity(mark);
        };
        return .{ .text = text, .encoding = p.encoding, .marks = try marks.toOwnedSlice(p.gpa), .may_differ = p.may_differ };
    }
};

/// `before` with a client's changes to it (`DidChangeTextDocumentParams`), each
/// counted in what the one before it left; the caller's to free. Null where
/// `before` is, and no change gives the whole text: an edit counted in a text
/// nobody has would land in another place.
///
/// The text has as many UTF-16 units as the client's, and its characters but
/// for halves of a surrogate pair. An edit that cuts a pair in two leaves a
/// U+FFFD where the half is that stays, or the character that the halves at its
/// two edges come to be. Halves that come together otherwise, by another edit
/// or out of a change's own text, which JSON has as U+FFFD once it is read, are
/// a character to the client and stay two U+FFFD here: until the text comes
/// whole, which `changedLines` says by `Lines.may_differ`.
pub fn changed(gpa: Allocator, before: ?[]const u8, changes: []const types.TextDocumentContentChangeEvent, encoding: Encoding) Allocator.Error!?[]const u8 {
    var lines: ?Lines = null;
    defer if (lines) |*held| held.deinit(gpa);
    if (before) |text| if (LastWhole.of(changes).text == null) {
        lines = try .init(gpa, text, encoding);
    };
    var after = try changedLines(gpa, if (lines) |*held| held else null, changes, encoding) orelse return null;
    defer after.deinit(gpa);
    return after.text;
}

/// `changed`, for what keeps a text from one message to the next with its
/// table: nothing is counted anew but what changes. Both the `text` and the
/// `marks` of what comes back are on `gpa`.
pub fn changedLines(gpa: Allocator, before: ?*const Lines, changes: []const types.TextDocumentContentChangeEvent, encoding: Encoding) Allocator.Error!?Lines {
    const whole: LastWhole = .of(changes);
    var given: ?Lines = if (whole.text) |text| try .init(gpa, text, encoding) else null;
    defer if (given) |*held| held.deinit(gpa);
    var pieces: Pieces = try .init(gpa, if (given) |*held| held else before orelse return null);
    defer pieces.deinit();
    for (whole.rest) |change| switch (change) {
        .text_document_content_change_partial => |part| try pieces.change(part.range, part.text),
        .text_document_content_change_whole_document => aegis.assert.never("the last whole text is before these"),
    };
    return try pieces.finish();
}

/// The last whole text among changes, and those after it: what stood before
/// does not matter.
const LastWhole = struct {
    text: ?[]const u8,
    rest: []const types.TextDocumentContentChangeEvent,

    fn of(changes: []const types.TextDocumentContentChangeEvent) LastWhole {
        var from = changes.len;
        while (from > 0) : (from -= 1) switch (changes[from - 1]) {
            .text_document_content_change_whole_document => |whole| return .{ .text = whole.text, .rest = changes[from..] },
            .text_document_content_change_partial => {},
        };
        return .{ .text = null, .rest = changes };
    }
};

/// `before` with `edits`, an answer's, each counted in `before` itself, in any
/// order; the caller's to free. Those at one place are inserted in the order
/// they are given, and one that cuts a surrogate pair in two is as in
/// `changed`. `Overlap`: two of them change the same text.
pub fn edited(gpa: Allocator, before: []const u8, edits: []const types.TextEdit, encoding: Encoding) (Allocator.Error || error{Overlap})![]u8 {
    var lines: Lines = try .init(gpa, before, encoding);
    defer lines.deinit(gpa);
    const Placed = struct {
        start: Place,
        end: Place,
        text: []const u8,

        fn isBefore(_: void, a: @This(), b: @This()) bool {
            return a.start.isBefore(b.start) or (a.start.eql(b.start) and a.end.isBefore(b.end));
        }
    };
    const placed = try gpa.alloc(Placed, edits.len);
    defer gpa.free(placed);
    for (placed, edits) |*p, edit| {
        const a = lines.place(edit.range.start);
        const b = lines.place(edit.range.end);
        p.* = if (b.isBefore(a)) .{ .start = b, .end = a, .text = edit.new_text } else .{ .start = a, .end = b, .text = edit.new_text };
    }
    // Stable: those at one place stay in their order.
    std.mem.sort(Placed, placed, {}, Placed.isBefore);
    var out: Joined = .{};
    errdefer out.bytes.deinit(gpa);
    var at: Place = .{ .byte = 0 };
    for (placed) |p| {
        if (p.start.isBefore(at)) return error.Overlap;
        // Nothing goes and nothing comes: a pair it is in the middle of is whole.
        if (p.text.len == 0 and p.start.eql(p.end)) continue;
        try appendBetween(gpa, &out, before, at, p.start);
        try out.append(gpa, p.text);
        at = p.end;
    }
    try appendBetween(gpa, &out, before, at, .{ .byte = before.len });
    try out.end(gpa);
    return try out.bytes.toOwnedSlice(gpa);
}

/// Puts in `out` what is in `text` from `start` to `end`.
fn appendBetween(gpa: Allocator, out: *Joined, text: []const u8, start: Place, end: Place) Allocator.Error!void {
    if (start.eql(end)) return;
    var from = start.byte;
    if (start.in_pair) {
        try out.appendSecond(gpa, text[from..]);
        from += characterLength(text[from..]);
    }
    try out.append(gpa, text[from..end.byte]);
    if (end.in_pair) try out.appendFirst(gpa, text[end.byte..]);
}

test "what a change costs does not grow with the text before it, nor with the changes before it" {
    const gpa = std.testing.allocator;
    const length = 1 << 20;
    const line = try gpa.alloc(u8, length);
    defer gpa.free(line);
    @memset(line, 'x');
    var lines: Lines = try .init(gpa, line, .utf_16);
    defer lines.deinit(gpa);
    var pieces: Pieces = try .init(gpa, &lines);
    defer pieces.deinit();
    const count = 2000;
    for (0..count) |i| {
        // By turns at the start, in the middle and at the end of the one line.
        const character: u32 = @intCast((i % 3) * (length / 2)); // safe: no more than the length
        try pieces.change(.{ .start = .{ .line = 0, .character = character }, .end = .{ .line = 0, .character = character + 1 } }, "yz");
    }
    // Each walks and copies in the pieces it is in alone.
    try std.testing.expect(pieces.work <= count * 12 * stride);
    var after = try pieces.finish();
    defer after.deinit(gpa);
    defer gpa.free(after.text);
    try std.testing.expectEqual(length + count, after.text.len);
}

test "a change does not look at each piece of the text, wherever it is" {
    const gpa = std.testing.allocator;
    // As many pieces as 16 MiB has, each a sixteenth as long.
    const length = 1 << 20;
    const apart = stride / 16;
    const line = try gpa.alloc(u8, length);
    defer gpa.free(line);
    @memset(line, 'x');
    var marks: [length / apart + 1]Lines.Mark = undefined;
    for (&marks, 0..) |*mark, i| mark.* = .{ .byte = i * apart, .at = .{ .line = 0, .character = @intCast(i * apart) } }; // safe: no more than the length
    const lines: Lines = .{ .text = line, .encoding = .utf_16, .marks = &marks };
    var pieces: Pieces = try .init(gpa, &lines);
    defer pieces.deinit();
    const begun = pieces.blocks.items.len;
    pieces.work = 0;
    const count = 2000;
    for (0..count) |i| {
        const character: u32 = @intCast((i % 3) * (length / 2)); // safe: no more than the length
        try pieces.change(.{ .start = .{ .line = 0, .character = character }, .end = .{ .line = 0, .character = character } }, &@as([apart]u8, @splat('y')));
        // Past the text's end, and nothing of it.
        const nowhere: Position = .{ .line = 9, .character = 0 };
        try pieces.change(.{ .start = nowhere, .end = nowhere }, "");
    }
    try std.testing.expect(pieces.work <= count * 12 * stride);
    // A block more for so many pieces more, and not one for each change.
    try std.testing.expect(pieces.blocks.items.len <= begun + count * apart / stride);
    var after = try pieces.finish();
    defer after.deinit(gpa);
    defer gpa.free(after.text);
    try std.testing.expectEqual(length + count * apart, after.text.len);
}
