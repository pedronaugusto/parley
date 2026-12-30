//! The messages of a stream that has one a line, each with the memory it was
//! read into, so it is held once by whoever has it. A line longer than a
//! message may be goes by unheld, but for its id.
const Lines = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");

const Allocator = std.mem.Allocator;
const ReadEnd = aegis.io.ReadEnd;
const LineReader = strand.jsonl.LineReader;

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
        /// The buffer of the reader that read it.
        reader: LineReader,
    };

    /// Frees what holds the text, on `gpa`.
    pub fn free(line: Line, gpa: Allocator) void {
        var memory = line.memory;
        switch (memory) {
            .none => {},
            .bytes => |bytes| gpa.free(bytes),
            .reader => |*reader| reader.deinit(),
        }
    }
};

/// What is kept of a line longer than a message may be.
pub const TooLong = struct {
    kept: [LineReader.max_oversized_member_bytes]u8 = undefined,
    len: usize = 0,

    /// The JSON of its `id`; null where it has none, or one too long to keep.
    pub fn id(t: *const TooLong) ?[]const u8 {
        return if (t.len == 0) null else t.kept[0..t.len];
    }
};

/// What `next` read.
pub const Read = union(enum) { line: Line, too_long: TooLong };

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
    // One reader a line: the line keeps the buffer it was read into, and a
    // long one is held once.
    var reader: LineReader = .init(l.gpa, input, .{
        .max_line_bytes = l.longest.convert(usize),
        // Refused where the line is decoded, which says what is wrong with it.
        .reject_control_bytes = false,
        .skip_bom = false,
        .oversized_member = "id",
    });
    var kept = false;
    defer if (!kept) reader.deinit();
    const read = reader.next() catch |err| switch (err) {
        error.LineTooLong => {
            var too_long: TooLong = .{};
            if (reader.oversizedMember()) |id| {
                @memcpy(too_long.kept[0..id.bytes.len], id.bytes);
                too_long.len = id.bytes.len;
            }
            return .{ .too_long = too_long };
        },
        error.ReadFailed => return l.in.settle(error.ReadFailed),
        error.OutOfMemory => {
            l.owed = true;
            return error.OutOfMemory;
        },
        error.ControlByte, error.MissingSeparator => aegis.assert.never("neither is looked for"),
    };
    const text = (read orelse return null).line;
    // A line whole in the stream's own buffer is a slice of it, which the next
    // one is read over.
    if (@intFromPtr(text.ptr) -% @intFromPtr(input.buffer.ptr) < input.buffer.len) {
        const bytes = try l.gpa.dupe(u8, text);
        return .{ .line = .{ .text = bytes, .memory = .{ .bytes = bytes } } };
    }
    kept = true;
    return .{ .line = .{ .text = text, .memory = .{ .reader = reader } } };
}
