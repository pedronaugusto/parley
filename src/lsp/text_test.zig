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

/// Every offset's position, counted a character at a time.
fn counted(a: std.mem.Allocator, bytes: []const u8, encoding: Encoding) ![]const Position {
    const all = try a.alloc(Position, bytes.len + 1);
    var at: Position = .{ .line = 0, .character = 0 };
    var i: usize = 0;
    while (i < bytes.len) {
        const claimed = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
        const length: usize = if (i + claimed <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i..][0..claimed])) claimed else 1;
        for (all[i..][0..length]) |*p| p.* = at;
        const ends_line = bytes[i] == '\n' or (bytes[i] == '\r' and (i + 1 == bytes.len or bytes[i + 1] != '\n'));
        if (ends_line) {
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
        // Back at the byte its character starts at, or the end of its line
        // where it is in the middle of a line's end.
        const back = text.offset(bytes, want, encoding);
        try testing.expect(back <= byte);
        try testing.expectEqual(want, if (back < byte and bytes[byte - 1] == '\r') want else wanted[back]);
    }
    try testing.expectEqual(wanted[bytes.len], text.position(bytes, bytes.len + 7, encoding));
}

test "a position is the count of the characters before it, by a scan and by the table" {
    try shakedown.check(testing.allocator, {}, positions, .{ .cases = 2000 });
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
            const nearest = for (lines.marks, 0..) |_, i| {
                const mark = lines.marks[lines.marks.len - 1 - i];
                if (mark.byte <= byte) break mark.byte;
            } else unreachable;
            try testing.expect(byte - nearest <= 4096 + 4);
        }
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
