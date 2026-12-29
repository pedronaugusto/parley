//! Where a page of a list this process serves begins. A cursor names the
//! list's generation and an offset into it: one into a list that changed
//! since is refused, rather than read against the new one.
const std = @import("std");

/// Where a page begins, or why the cursor asked with is refused.
pub const Start = union(enum) { at: usize, refused: []const u8 };

/// Where the page asked for with `cursor` begins (null: the first), in a
/// list whose generation is `generation`.
pub fn start(cursor: ?[]const u8, generation: u32) Start {
    const text = cursor orelse return .{ .at = 0 };
    const foreign: Start = .{ .refused = "the cursor is not one this server made" };
    const dot = std.mem.findScalar(u8, text, '.') orelse return foreign;
    const made = std.fmt.parseInt(u32, text[0..dot], 10) catch return foreign;
    const at = std.fmt.parseInt(usize, text[dot + 1 ..], 10) catch return foreign;
    if (made != generation) return .{ .refused = "the list changed since the cursor was made: list again from the start" };
    return .{ .at = at };
}

/// The cursor of the page that begins at `at`, on `arena`.
pub fn write(arena: std.mem.Allocator, generation: u32, at: usize) std.mem.Allocator.Error![]const u8 {
    return arena.print("{d}.{d}", .{ generation, at });
}

const testing = std.testing;

test "a cursor begins the page it was made for, and no list but its own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const made = try write(arena.allocator(), 7, 40);
    try testing.expectEqual(@as(usize, 40), start(made, 7).at);
    try testing.expectEqual(@as(usize, 0), start(null, 7).at);
    try testing.expect(std.mem.startsWith(u8, start(made, 8).refused, "the list changed"));
    for ([_][]const u8{ "", ".", "7", "7.", ".40", "7.x", "7.-1", "-7.40", "7.40.1", "99999999999.1" }) |text|
        try testing.expectEqualStrings("the cursor is not one this server made", start(text, 7).refused);
}
