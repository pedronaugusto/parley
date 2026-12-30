//! What a session holds unread, in order and by its bytes.
const std = @import("std");
const Queue = @import("Queue.zig");

const testing = std.testing;

test "a queue gives back what was put in it, in order, and counts its bytes" {
    const gpa = testing.allocator;
    var queue: Queue = .{};
    const items = [_]*Queue.Item{
        try Queue.Item.create(gpa, "s", "{}", .settings),
        try Queue.Item.create(gpa, "s", "{\"a\":1}", .opened),
        try Queue.Item.create(gpa, "s", "", .settings),
    };
    for (items) |item| queue.append(item);
    try testing.expect(queue.size.compare(Queue.plus(items[0].size(), items[1].size())) == .gt);
    queue.remove(items[1]);
    items[1].destroy(gpa);
    try testing.expect(queue.first() == items[0]);
    for ([_]usize{ 0, 2 }) |i| {
        try testing.expect(queue.pop() == items[i]);
        items[i].destroy(gpa);
    }
    try testing.expect(queue.pop() == null);
    try testing.expect(queue.size.compare(.fromRaw(0)) == .eq);
}
