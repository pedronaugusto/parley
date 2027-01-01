//! The messages of a stream that has one a line, each with the memory it was
//! read into, so it is held once by whoever has it. A line longer than a
//! message may be goes by unheld, but for what says whose it is.
const Lines = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Long = @import("Long.zig");

const Allocator = std.mem.Allocator;
const ReadEnd = aegis.io.ReadEnd;
const Writer = std.Io.Writer;

/// strand's limits for a message of at most `message` bytes, and for every
/// read or write of a value within it: the message limit is the one a program
/// sets, and no count inside it refuses what its bytes admit. Input, output
/// and strings are the message itself; items and a container's items are
/// as many as its bytes can hold (two bytes each, `1,`); what a decode may
/// allocate and the work it may do grow with it in strand's own
/// proportions (twice and eight times its input); depth and the sizes of
/// keys and numbers stay strand's, as no larger message needs more of them.
pub fn limitsFor(message: aegis.units.Bytes(u32)) strand.core.Limits {
    const bytes = message.convert(usize);
    const m: usize = bytes.raw();
    const base: strand.core.Limits = .{};
    // Two bytes an item (`1,`), and one item even in an empty message.
    const pairs = bytes.divTrunc(2) catch aegis.assert.never("two is not zero");
    const items: usize = if (pairs.eql(.fromRaw(0))) 1 else pairs.raw();
    return .{
        .input_bytes = bytes,
        .output_bytes = bytes,
        .string_bytes = bytes,
        .items = items,
        .container_items = items,
        // strand's default allocation per input byte, scaled to the message; past the range, the most there is.
        .allocation_bytes = if (base.allocation_bytes.ratio(base.input_bytes)) |per| bytes.mul(per) catch .fromRaw(std.math.maxInt(usize)) else |_| .fromRaw(std.math.maxInt(usize)),
        // As above for the work, a count and no size: so many steps per byte of input.
        .work = if (aegis.int.Checked(usize).init(base.work).div(base.input_bytes.raw())) |per| std.math.mul(usize, m, per.raw()) catch std.math.maxInt(usize) else |_| std.math.maxInt(usize),
        .depth = base.depth,
        .key_bytes = base.key_bytes,
        .numeric_bytes = base.numeric_bytes,
    };
}

/// One message as it came, and what holds it.
pub const Line = struct {
    /// The message, valid until `free`.
    text: []const u8,
    memory: Memory = .none,

    /// What a `Line`'s text lies in.
    pub const Memory = union(enum) {
        /// Nothing of the line's own.
        none,
        /// This, on the allocator the line is freed with.
        bytes: []const u8,
    };

    /// Frees what holds the text, on `gpa`.
    pub fn free(line: Line, gpa: Allocator) void {
        switch (line.memory) {
            .none => {},
            .bytes => |bytes| gpa.free(bytes),
        }
    }
};

/// What `next` read.
pub const Read = union(enum) { line: Line, too_long: Long };

gpa: Allocator,
in: ReadEnd,
/// The longest line held.
longest: aegis.units.Bytes(u32),
/// Set where there was no memory for a line: the rest of it is still to come,
/// and is passed over first.
owed: bool = false,

/// The next line that is not blank; null at the end of the stream. After
/// `OutOfMemory` the line there was no memory for is gone, and the next call
/// reads the one after it.
pub fn next(l: *Lines) error{ ReadFailed, Canceled, OutOfMemory }!?Read {
    const input = l.in.reader();
    if (l.owed) {
        _ = input.discardDelimiterInclusive('\n') catch |err| switch (err) {
            error.EndOfStream => return null,
            error.ReadFailed => return l.in.settle(error.ReadFailed),
        };
        l.owed = false;
    }
    while (true) {
        const buffered = input.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => return null,
            error.ReadFailed => return l.in.settle(error.ReadFailed),
        };
        const end = std.mem.findScalar(u8, buffered, '\n') orelse return try l.nextInParts() orelse continue;
        const text = withoutReturn(buffered[0..end]);
        if (!isBlank(text)) {
            if (l.isLong(text)) {
                var long: Long = .{};
                long.feed(text);
                input.toss(end + 1);
                return .{ .too_long = long };
            }
            // A slice of the stream's own buffer, which the next one is read
            // over.
            const bytes = l.gpa.dupe(u8, text) catch {
                l.owed = true;
                return error.OutOfMemory;
            };
            input.toss(end + 1);
            return .{ .line = .{ .text = bytes, .memory = .{ .bytes = bytes } } };
        }
        input.toss(end + 1);
    }
}

/// The next line, which the stream's buffer has not whole; null where it is
/// blank.
fn nextInParts(l: *Lines) error{ ReadFailed, Canceled, OutOfMemory }!?Read {
    const input = l.in.reader();
    var held: Writer.Allocating = .init(l.gpa);
    defer held.deinit();
    // A `\r` is none of the line, and one byte past both says it is longer.
    const most = @as(usize, l.longest.raw()) + 2;
    _ = input.streamDelimiterLimit(&held.writer, '\n', .limited(most)) catch |err| switch (err) {
        error.ReadFailed => return l.in.settle(error.ReadFailed),
        error.WriteFailed => {
            l.owed = true;
            return error.OutOfMemory;
        },
        error.StreamTooLong => {
            var long: Long = .{};
            long.feed(held.written());
            try l.pass(&long);
            return .{ .too_long = long };
        },
    };
    const byte = input.peekByte() catch |err| switch (err) {
        // The last line, which nothing ends.
        error.EndOfStream => null,
        error.ReadFailed => return l.in.settle(error.ReadFailed),
    };
    if (byte == '\n') input.toss(1);
    const text = withoutReturn(held.written());
    if (isBlank(text)) return null;
    if (l.isLong(text)) {
        var long: Long = .{};
        long.feed(text);
        return .{ .too_long = long };
    }
    return .{ .line = .{ .text = text, .memory = .{ .bytes = held.toArrayList().allocatedSlice() } } };
}

/// Passes over the rest of a line, which `long` hears.
fn pass(l: *Lines, long: *Long) error{ ReadFailed, Canceled }!void {
    const input = l.in.reader();
    while (true) {
        const some = input.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => return,
            error.ReadFailed => return l.in.settle(error.ReadFailed),
        };
        const end = std.mem.findScalar(u8, some, '\n');
        long.feed(some[0 .. end orelse some.len]);
        input.toss(if (end) |at| at + 1 else some.len);
        if (end != null) return;
    }
}

fn isLong(l: *const Lines, text: []const u8) bool {
    return l.longest.convert(usize).compare(.fromRaw(text.len)) == .lt;
}

fn withoutReturn(line: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line;
}

fn isBlank(line: []const u8) bool {
    return std.mem.trim(u8, line, " \t\r").len == 0;
}

test "a line reads the same however the stream is cut, and at the longest there is still one" {
    const testing = std.testing;
    const stream = "{\"a\":1}\n\n \r\n12345678\r\n123456789\n{\"method\":\"m\",\"id\":5}\n{\"result\":1,\"id\":6}\r\nlast";
    for ([_]usize{ 1, 2, 5, 16, 128 }) |room| {
        var buffer: [128]u8 = undefined;
        var whole: std.Io.Reader = .fixed(stream);
        var limited = whole.limited(.unlimited, buffer[0..room]);
        var lines: Lines = .{ .gpa = testing.allocator, .in = .causeless(&limited.interface), .longest = .literal("8B") };
        for ([_]?[]const u8{ "{\"a\":1}", "12345678", null, null, null, "last" }, 0..) |wanted, i| {
            const read = (try lines.next()).?;
            if (wanted) |text| {
                defer read.line.free(testing.allocator);
                try testing.expectEqualStrings(text, read.line.text);
                continue;
            }
            const id: ?[]const u8 = switch (i) {
                3 => "5",
                4 => "6",
                else => null,
            };
            if (id) |is| try testing.expectEqualStrings(is, read.too_long.id().?) else try testing.expect(read.too_long.id() == null);
            try testing.expect(read.too_long.has_method == (i == 3));
        }
        try testing.expect(try lines.next() == null);
    }
}
