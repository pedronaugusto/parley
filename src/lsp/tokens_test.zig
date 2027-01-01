//! Tokens written and read back, and the difference of two lists of them.
const std = @import("std");
const shakedown = @import("shakedown");
const text = @import("text.zig");
const tokens = @import("tokens.zig");

const testing = std.testing;
const gen = shakedown.gen;

test "each token is placed from the one before it, one over several lines a line at a time" {
    const gpa = testing.allocator;
    const bytes = "let \u{1f600}x\r\n/* a\n\n b */ y";
    var lines: text.Lines = try .init(gpa, bytes, .utf_16);
    defer lines.deinit(gpa);
    var encoder: tokens.Encoder = .init(&lines);
    defer encoder.deinit(gpa);
    const comment = std.mem.find(u8, bytes, "/*").?;
    try encoder.add(gpa, 0, 3, 1, 0);
    try encoder.add(gpa, 4, 9, 2, 0b101);
    try encoder.add(gpa, 9, 9, 7, 0);
    try encoder.add(gpa, comment, bytes.len - 2, 3, 0);
    try encoder.add(gpa, bytes.len - 1, bytes.len, 2, 0);
    const data = try encoder.finish(gpa);
    defer gpa.free(data);
    try testing.expectEqualSlices(u32, &.{
        0, 0, 3, 1, 0,
        0, 4, 3, 2, 5,
        1, 0, 4, 3, 0,
        2, 0, 5, 3, 0,
        0, 6, 1, 2, 0,
    }, data);
    var decoder: tokens.Decoder = .init(data);
    for ([_][3]u32{ .{ 0, 0, 3 }, .{ 0, 4, 3 }, .{ 1, 0, 4 }, .{ 3, 0, 5 }, .{ 3, 6, 1 } }) |want| {
        const token = (try decoder.next()).?;
        try testing.expectEqual(want, .{ token.start.line, token.start.character, token.length });
    }
    try testing.expect(try decoder.next() == null);
}

test "numbers that are no tokens are refused" {
    for ([_][]const u32{
        &.{ 0, 0, 1, 0 },
        &.{ 1, 0, 1, 0, 0, std.math.maxInt(u32), 0, 1, 0, 0 },
        &.{ 0, 1, 1, 0, 0, 0, std.math.maxInt(u32), 1, 0, 0 },
        &.{ 0, std.math.maxInt(u32), 1, 0, 0 },
    }) |data| {
        var decoder: tokens.Decoder = .init(data);
        const last = while (decoder.next()) |token| {
            if (token == null) break error.Read;
        } else |err| err;
        try testing.expectEqual(error.Malformed, last);
    }
}

fn differing(_: void, case: *shakedown.Case) !void {
    var lists: [2]std.ArrayList(u32) = @splat(.empty);
    for (&lists) |*list| for (0..gen.intRange(case.source, u8, 0, 8)) |_| try list.append(case.gpa, gen.intRange(case.source, u32, 0, 2));
    const before, const after = .{ lists[0].items, lists[1].items };
    const edit = tokens.difference(before, after) orelse return testing.expectEqualSlices(u32, before, after);
    try testing.expect(!std.mem.eql(u32, before, after));
    var made: std.ArrayList(u32) = .empty;
    try made.appendSlice(case.gpa, before);
    try made.replaceRange(case.gpa, edit.start, edit.delete_count, edit.data.?);
    try testing.expectEqualSlices(u32, after, made.items);
}

test "the difference makes the one list of the other" {
    try shakedown.check(testing.allocator, {}, differing, .{ .cases = 2000 });
}
