//! Positions counted in each encoding, held to a plain count of the text, and
//! edits applied.
const std = @import("std");
const shakedown = @import("shakedown");
const text = @import("text.zig");
const types = @import("types.zig");

const testing = std.testing;
const gen = shakedown.gen;
const Encoding = text.Encoding;
const Position = types.Position;

/// Every offset's position, counted a character at a time. Between the two
/// bytes of a line's end it is that end.
fn counted(a: std.mem.Allocator, bytes: []const u8, encoding: Encoding) ![]const Position {
    const all = try a.alloc(Position, bytes.len + 1);
    var at: Position = .{ .line = 0, .character = 0 };
    var i: usize = 0;
    while (i < bytes.len) {
        const claimed = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
        const length: usize = if (i + claimed <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i..][0..claimed])) claimed else 1;
        for (all[i..][0..length]) |*p| p.* = at;
        if (bytes[i] == '\r' and i + 1 < bytes.len and bytes[i + 1] == '\n') {
            all[i + 1] = at;
            i += 1;
        }
        if (bytes[i] == '\n' or bytes[i] == '\r') {
            at = .{ .line = at.line + 1, .character = 0 };
        } else at.character += switch (encoding) {
            .utf_8 => @as(u32, @intCast(length)), // safe: four at most
            .utf_16 => if (length == 4) 2 else 1,
            .utf_32 => 1,
        };
        i += length;
    }
    all[bytes.len] = at;
    return all;
}

fn drawText(case: *shakedown.Case) ![]const u8 {
    const pieces = [_][]const u8{ "a", "bc", " ", "\n", "\r", "\r\n", "\u{e9}", "\u{4e2d}", "\u{1f600}", "\xff", "\xf0\x9f", "\xc3" };
    var out: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, u8, 0, 24)) |_| try out.appendSlice(case.gpa, gen.oneOf(case.source, []const u8, &pieces));
    return out.items;
}

fn positions(_: void, case: *shakedown.Case) !void {
    const bytes = try drawText(case);
    const encoding = gen.enumValue(case.source, Encoding);
    const wanted = try counted(case.gpa, bytes, encoding);
    const lines: text.Lines = try .init(case.gpa, bytes, encoding);
    for (wanted, 0..) |want, byte| {
        try testing.expectEqual(want, text.position(bytes, byte, encoding));
        try testing.expectEqual(want, lines.of(byte));
        // Back at the byte its character starts at, or its line's end.
        const back = text.offset(bytes, want, encoding);
        try testing.expect(back <= byte);
        try testing.expectEqual(want, wanted[back]);
        try testing.expectEqual(back, lines.offset(want));
    }
    try testing.expectEqual(wanted[bytes.len], text.position(bytes, bytes.len + 7, encoding));
    const anywhere = drawPosition(case);
    try testing.expectEqual(text.offset(bytes, anywhere, encoding), lines.offset(anywhere));
}

fn drawPosition(case: *shakedown.Case) Position {
    return .{ .line = gen.intRange(case.source, u32, 0, 8), .character = gen.intRange(case.source, u32, 0, 12) };
}

test "a position is the count of the characters before it, by a scan and by the table" {
    try shakedown.check(testing.allocator, {}, positions, .{ .cases = 2000 });
}

fn expectMarksNear(lines: *const text.Lines) !void {
    try testing.expectEqual(@as(usize, 0), lines.marks[0].byte);
    try testing.expectEqual(lines.text.len, lines.marks[lines.marks.len - 1].byte);
    for (lines.marks[0 .. lines.marks.len - 1], lines.marks[1..]) |a, b| try testing.expect(b.byte - a.byte <= text.Lines.longest_walk);
}

test "a long line has a mark near every offset" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var long: std.ArrayList(u8) = .empty;
    for (1..3) |times| {
        try long.appendNTimes(a, 'x', times * 4096 - 2);
        for (0..20) |_| try long.appendSlice(a, "\xf0\x9f\x98\x80\xc3\xa9b");
        try long.appendSlice(a, "\xf0\r\n\n\xff\n");
    }
    for (std.enums.values(Encoding)) |encoding| {
        const lines: text.Lines = try .init(a, long.items, encoding);
        for (try counted(a, long.items, encoding), 0..) |want, byte| {
            try testing.expectEqual(want, lines.of(byte));
            try testing.expectEqual(text.offset(long.items, want, encoding), lines.offset(want));
        }
        try expectMarksNear(&lines);
    }
}

test "UTF-16 counts a character past the basic plane as two units, UTF-8 its bytes, UTF-32 one" {
    const bytes = "x\na\u{1f600}b\n";
    for ([_]struct { Encoding, u32 }{ .{ .utf_16, 3 }, .{ .utf_8, 5 }, .{ .utf_32, 2 } }) |case| {
        const at: Position = .{ .line = 1, .character = case[1] };
        try testing.expectEqual(@as(usize, 7), text.offset(bytes, at, case[0]));
        try testing.expectEqual(at, text.position(bytes, 7, case[0]));
    }
    // In the middle of its pair: its start.
    try testing.expectEqual(@as(usize, 3), text.offset(bytes, .{ .line = 1, .character = 2 }, .utf_16));
}

test "a character past its line ends at the line, a line past the text at its end" {
    const bytes = "ab\r\ncd\re";
    try testing.expectEqual(@as(usize, 2), text.offset(bytes, .{ .line = 0, .character = 9 }, .utf_16));
    try testing.expectEqual(@as(usize, 6), text.offset(bytes, .{ .line = 1, .character = std.math.maxInt(u32) }, .utf_16));
    try testing.expectEqual(@as(usize, 8), text.offset(bytes, .{ .line = 5, .character = 0 }, .utf_16));
    try testing.expectEqual(Position{ .line = 2, .character = 1 }, text.position(bytes, 99, .utf_8));
}

test "a server takes UTF-8 where it is offered, and a client what the server says" {
    try testing.expectEqual(Encoding.utf_8, Encoding.chosen(&.{ .utf_16, .utf_8 }));
    try testing.expectEqual(Encoding.utf_16, Encoding.chosen(&.{ .utf_32, .{ .other = "utf-7" } }));
    try testing.expectEqual(Encoding.utf_16, Encoding.chosen(null));
    try testing.expectEqual(@as(?Encoding, .utf_16), Encoding.of(null));
    try testing.expectEqual(@as(?Encoding, null), Encoding.of(.{ .other = "utf-7" }));
    for (std.enums.values(Encoding)) |encoding| try testing.expectEqual(@as(?Encoding, encoding), Encoding.of(encoding.kind()));
}

/// A text as a client keeps it, in UTF-16 units, its changes made there.
const Client = struct {
    units: std.ArrayList(u16) = .empty,

    fn unitOf(c: *const Client, at: Position) usize {
        var i: usize = 0;
        var line: u32 = 0;
        while (line < at.line and i < c.units.items.len) : (i += 1) {
            const is_end = c.units.items[i] == '\n' or (c.units.items[i] == '\r' and (i + 1 == c.units.items.len or c.units.items[i + 1] != '\n'));
            if (is_end) line += 1;
        }
        for (0..at.character) |_| {
            if (i == c.units.items.len or c.units.items[i] == '\n' or c.units.items[i] == '\r') break;
            i += 1;
        }
        return i;
    }

    fn change(c: *Client, a: std.mem.Allocator, range: types.Range, new: []const u8) !void {
        const one = c.unitOf(range.start);
        const other = c.unitOf(range.end);
        const start = @min(one, other);
        try c.units.replaceRange(a, start, @max(one, other) - start, try std.unicode.utf8ToUtf16LeAlloc(a, new));
        // What UTF-8 cannot say of a pair cut in two; one unit for one.
        for (c.units.items, 0..) |unit, i| {
            const has_high = i > 0 and std.unicode.utf16IsHighSurrogate(c.units.items[i - 1]);
            const has_low = i + 1 < c.units.items.len and std.unicode.utf16IsLowSurrogate(c.units.items[i + 1]);
            if ((std.unicode.utf16IsHighSurrogate(unit) and !has_low) or (std.unicode.utf16IsLowSurrogate(unit) and !has_high)) c.units.items[i] = 0xfffd;
        }
    }
};

fn drawUnicode(case: *shakedown.Case, most: u8) ![]const u8 {
    const pieces = [_][]const u8{ "a", "bc", "\n", "\r", "\r\n", "\u{e9}", "\u{4e2d}", "\u{1f600}", "\u{1f600}\u{10ffff}" };
    var out: std.ArrayList(u8) = .empty;
    for (0..gen.intRange(case.source, u8, 0, most)) |_| {
        const piece = gen.oneOf(case.source, []const u8, &pieces);
        // Now and then enough of it to be in several pieces of a text.
        const times: usize = if (gen.intRange(case.source, u8, 0, 15) == 0) 900 else 1;
        for (0..times) |_| try out.appendSlice(case.gpa, piece);
    }
    return out.items;
}

fn drawRange(case: *shakedown.Case, units: usize) types.Range {
    // Lines are few and some are long: a character anywhere in the text's.
    const most: u32 = @intCast(units + 2); // safe: a drawn text is short
    var ends: [2]Position = undefined;
    for (&ends) |*end| end.* = .{ .line = gen.intRange(case.source, u32, 0, 4), .character = gen.intRange(case.source, u32, 0, if (gen.boolean(case.source)) 6 else most) };
    return .{ .start = ends[0], .end = ends[1] };
}

fn clientsChanges(_: void, case: *shakedown.Case) !void {
    const a = case.gpa;
    const before = try drawUnicode(case, 16);
    var client: Client = .{};
    try client.change(a, within(0, 0, 0), before);
    var lines: text.Lines = try .init(a, before, .utf_16);
    for (0..3) |_| {
        const changes = try a.alloc(types.TextDocumentContentChangeEvent, gen.intRange(case.source, u8, 0, 5));
        for (changes) |*each| {
            const range = drawRange(case, client.units.items.len);
            const new = try drawUnicode(case, 2);
            each.* = .{ .text_document_content_change_partial = .{ .range = range, .text = new } };
            try client.change(a, range, new);
        }
        lines = (try text.changedLines(a, &lines, changes, .utf_16)).?;
        try testing.expectEqualStrings(try std.unicode.utf16LeToUtf8Alloc(a, client.units.items), lines.text);
        try expectMarksNear(&lines);
        // The table is the text's, as if it were made of it anew.
        const end: Position = text.position(lines.text, lines.text.len, .utf_16);
        try testing.expectEqual(end, lines.of(lines.text.len));
        const middle = drawRange(case, client.units.items.len).start;
        try testing.expectEqual(text.offset(lines.text, middle, .utf_16), lines.offset(middle));
    }
}

test "after any changes the text is the client's, unit for unit, and its table is the text's" {
    try shakedown.check(testing.allocator, {}, clientsChanges, .{ .cases = 1000 });
}

test "a surrogate pair cut in two keeps the half outside the edit, as U+FFFD" {
    const gpa = testing.allocator;
    const Case = struct { range: types.Range, new: []const u8, wanted: []const u8 };
    for ([_]Case{
        .{ .range = within(0, 2, 3), .new = "", .wanted = "a\u{fffd}b" },
        .{ .range = within(0, 1, 2), .new = "", .wanted = "a\u{fffd}b" },
        .{ .range = within(0, 2, 4), .new = "x", .wanted = "a\u{fffd}x" },
        .{ .range = within(0, 2, 2), .new = "x", .wanted = "a\u{fffd}x\u{fffd}b" },
        .{ .range = within(0, 2, 2), .new = "", .wanted = "a\u{1f600}b" },
        .{ .range = within(0, 1, 3), .new = "", .wanted = "ab" },
    }) |case| {
        const change: types.TextDocumentContentChangeEvent = .{ .text_document_content_change_partial = .{ .range = case.range, .text = case.new } };
        const after = (try text.changed(gpa, "a\u{1f600}b", &.{change}, .utf_16)).?;
        defer gpa.free(after);
        try testing.expectEqualStrings(case.wanted, after);
        const answered = try text.edited(gpa, "a\u{1f600}b", &.{.{ .range = case.range, .new_text = case.new }}, .utf_16);
        defer gpa.free(answered);
        try testing.expectEqualStrings(case.wanted, answered);
    }
    // Halves of two characters that come to stand together are one.
    for ([_][]const u8{ "", "x" }, [_][]const u8{ "a\u{1f601}b", "a\u{fffd}x\u{fffd}b" }) |new, wanted| {
        const change: types.TextDocumentContentChangeEvent = .{ .text_document_content_change_partial = .{ .range = within(0, 2, 4), .text = new } };
        const after = (try text.changed(gpa, "a\u{1f600}\u{20201}b", &.{change}, .utf_16)).?;
        defer gpa.free(after);
        try testing.expectEqualStrings(wanted, after);
        const answered = try text.edited(gpa, "a\u{1f600}\u{20201}b", &.{.{ .range = within(0, 2, 4), .new_text = new }}, .utf_16);
        defer gpa.free(answered);
        try testing.expectEqualStrings(wanted, answered);
    }
    // Each half taken by an edit of its own: nothing is left of it.
    const both = try text.edited(gpa, "a\u{1f600}b", &.{ .{ .range = within(0, 2, 3), .new_text = "" }, .{ .range = within(0, 1, 2), .new_text = "-" } }, .utf_16);
    defer gpa.free(both);
    try testing.expectEqualStrings("a-b", both);
}

test "a range whose end is before its start is read the other way round" {
    const gpa = testing.allocator;
    const turned: types.Range = .{ .start = .{ .line = 1, .character = 1 }, .end = .{ .line = 0, .character = 1 } };
    const at = text.span("ab\ncd", turned, .utf_16);
    try testing.expectEqual([2]usize{ 1, 4 }, .{ at.start, at.end });
    const after = (try text.changed(gpa, "ab\ncd", &.{.{ .text_document_content_change_partial = .{ .range = turned, .text = "-" } }}, .utf_16)).?;
    defer gpa.free(after);
    try testing.expectEqualStrings("a-d", after);
    const answered = try text.edited(gpa, "ab\ncd", &.{.{ .range = turned, .new_text = "-" }}, .utf_16);
    defer gpa.free(answered);
    try testing.expectEqualStrings("a-d", answered);
}

fn within(line: u32, start: u32, end: u32) types.Range {
    return .{ .start = .{ .line = line, .character = start }, .end = .{ .line = line, .character = end } };
}

test "changes are applied in order, each counted in what the one before it left" {
    const gpa = testing.allocator;
    const after = (try text.changed(gpa, "const a = 1;\nconst b = 2;\n", &.{
        .{ .text_document_content_change_partial = .{ .range = within(0, 6, 7), .text = "\u{1f600}\n" } },
        .{ .text_document_content_change_partial = .{ .range = within(1, 0, 3), .text = "" } },
    }, .utf_16)).?;
    defer gpa.free(after);
    try testing.expectEqualStrings("const \u{1f600}\n1;\nconst b = 2;\n", after);

    // The last whole text alone matters of what came before it.
    const whole = (try text.changed(gpa, null, &.{
        .{ .text_document_content_change_partial = .{ .range = within(7, 0, 1), .text = "lost" } },
        .{ .text_document_content_change_whole_document = .{ .text = "abc" } },
        .{ .text_document_content_change_partial = .{ .range = within(0, 1, 2), .text = "x" } },
    }, .utf_8)).?;
    defer gpa.free(whole);
    try testing.expectEqualStrings("axc", whole);
    // Nobody knows what an edit of it is counted in.
    try testing.expect(try text.changed(gpa, null, &.{.{ .text_document_content_change_partial = .{ .range = within(0, 0, 1), .text = "x" } }}, .utf_8) == null);
}

test "an answer's edits are counted in the text before all of them" {
    const gpa = testing.allocator;
    const after = try text.edited(gpa, "one\ntwo\nthree", &.{
        .{ .range = within(2, 0, 5), .new_text = "3" },
        .{ .range = within(0, 3, 3), .new_text = "," },
        .{ .range = within(0, 0, 1), .new_text = "O" },
        .{ .range = within(0, 3, 3), .new_text = ";" },
        .{ .range = within(9, 0, 0), .new_text = "." },
    }, .utf_16);
    defer gpa.free(after);
    try testing.expectEqualStrings("One,;\ntwo\n3.", after);
    try testing.expectError(error.Overlap, text.edited(gpa, "one", &.{
        .{ .range = within(0, 0, 2), .new_text = "" },
        .{ .range = within(0, 1, 3), .new_text = "" },
    }, .utf_16));
}

fn applyAll(gpa: std.mem.Allocator) !void {
    const lines: text.Lines = try .init(gpa, "a\nb\nc", .utf_16);
    var held = lines;
    defer held.deinit(gpa);
    const after = (try text.changed(gpa, "a\nb", &.{.{ .text_document_content_change_partial = .{ .range = within(1, 0, 0), .text = "long enough to grow" } }}, .utf_16)).?;
    defer gpa.free(after);
    const edits = try text.edited(gpa, "a\nb", &.{.{ .range = within(1, 0, 0), .new_text = "x" }}, .utf_16);
    defer gpa.free(edits);
}

test "with no memory, whichever allocation fails, nothing leaks" {
    try testing.checkAllAllocationFailures(testing.allocator, applyAll, .{});
}
