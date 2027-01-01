//! The messages of a stream that says each one's length before it: header
//! lines, `Content-Length` among them, an empty line, and that many bytes. A
//! message longer than may be held goes by unheld, but for what says whose it
//! is.
const Headers = @This();

const std = @import("std");
const aegis = @import("aegis");
const Lines = @import("Lines.zig");
const Long = @import("Long.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The longest header part read, its line breaks counted: the protocols that
/// frame so have two short headers.
const longest_part = 4096;

gpa: Allocator,
in: aegis.io.ReadEnd,
/// The longest message held.
longest: aegis.units.Bytes(u32),
/// What is still to come of a message there was no memory for, and is passed
/// over first.
owed: u64 = 0,

/// `Unframed`: the header part gives no length, or two, or is none; or the
/// stream ended inside a message. Where the next one begins is not known.
pub const Error = error{ ReadFailed, Canceled, OutOfMemory, Unframed };

/// The next message; null where the stream ends between two. After
/// `OutOfMemory` the message there was no memory for is gone, and the next
/// call reads the one after it.
pub fn next(h: *Headers) Error!?Lines.Read {
    const input = h.in.reader();
    if (h.owed != 0) {
        const owed = h.owed;
        h.owed = 0;
        input.discardAll64(owed) catch |err| return h.failed(err);
    }
    const length = try h.readPart() orelse return null;
    if (h.longest.convert(u64).compare(.fromRaw(length)) == .lt) return .{ .too_long = try h.pass(length) };
    const bytes = h.gpa.alloc(u8, @intCast(length)) catch {
        h.owed = length;
        return error.OutOfMemory;
    };
    errdefer h.gpa.free(bytes);
    input.readSliceAll(bytes) catch |err| return h.failed(err);
    return .{ .line = .{ .text = bytes, .memory = .{ .bytes = bytes } } };
}

fn failed(h: *Headers, err: Io.Reader.Error) Error {
    return switch (err) {
        error.EndOfStream => error.Unframed,
        error.ReadFailed => h.in.settle(error.ReadFailed),
    };
}

/// The length the next header part gives; null at the end of the stream.
fn readPart(h: *Headers) Error!?u64 {
    const input = h.in.reader();
    var buffer: [longest_part]u8 = undefined;
    var line: std.ArrayList(u8) = .initBuffer(&buffer);
    var given: ?u64 = null;
    // Taken a byte at a time: the stream's own buffer may be shorter than a
    // line.
    for (0..longest_part) |taken| {
        const byte = input.takeByte() catch |err| {
            if (err == error.EndOfStream and taken == 0) return null;
            return h.failed(err);
        };
        if (byte != '\n') {
            line.appendAssumeCapacity(byte);
            continue;
        }
        const header = std.mem.trimEnd(u8, line.items, "\r");
        if (header.len == 0) return given orelse error.Unframed;
        const name, const value = std.mem.cutScalar(u8, header, ':') orelse return error.Unframed;
        if (std.ascii.eqlIgnoreCase(name, "Content-Length")) {
            const said = count(std.mem.trim(u8, value, " \t")) orelse return error.Unframed;
            if (given) |before| if (before != said) return error.Unframed;
            given = said;
        }
        line.clearRetainingCapacity();
    }
    return error.Unframed;
}

/// Digits alone: a sign or an underscore, which std reads in a number, are in
/// no length.
fn count(value: []const u8) ?u64 {
    for (value) |byte| if (!std.ascii.isDigit(byte)) return null;
    return std.fmt.parseInt(u64, value, 10) catch null;
}

/// Passes over the message of `length` bytes that comes next, for what is kept
/// of it.
fn pass(h: *Headers, length: u64) Error!Long {
    const input = h.in.reader();
    var long: Long = .{};
    // Counted down, and nothing added to it: it may be the most a u64 holds.
    var left = length;
    while (left != 0) {
        const some = input.peekGreedy(1) catch |err| return h.failed(err);
        const n = @min(left, some.len);
        long.feed(some[0..n]);
        input.toss(n);
        left -= n;
    }
    return long;
}

const testing = std.testing;

fn framed(comptime message: []const u8) []const u8 {
    return std.fmt.comptimePrint("Content-Length: {d}\r\n\r\n{s}", .{ message.len, message });
}

/// `next` of a stream that is read `step` bytes at a time.
const Stepped = struct {
    rest: []const u8,
    step: usize,
    interface: Io.Reader,

    fn init(rest: []const u8, step: usize, buffer: []u8) Stepped {
        return .{ .rest = rest, .step = step, .interface = .{ .vtable = &.{ .stream = stream }, .buffer = buffer, .seek = 0, .end = 0 } };
    }

    fn stream(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        const s: *Stepped = @alignCast(@fieldParentPtr("interface", r));
        if (s.rest.len == 0) return error.EndOfStream;
        const n = try w.write(limit.sliceConst(s.rest[0..@min(s.step, s.rest.len)]));
        s.rest = s.rest[n..];
        return n;
    }
};

test "messages read the same however the stream is split, and whatever their headers" {
    const stream = comptime "Content-Length: 7\r\n\r\n{\"a\":1}" ++
        "content-type: application/vscode-jsonrpc; charset=utf-8\r\nCONTENT-LENGTH:  2 \r\n\r\n{}" ++
        "Content-Length: 0\r\n\r\n" ++
        "Content-Length: 5\nContent-Length: 05\n\n[\n1\n]" ++
        // Longer than is read, its id at the end and line breaks in it.
        framed("{\"m\":\"\\n\",\n\"p\":[1,\n2,3,4],\"id\":\"x\"}") ++
        framed("{\"jsonrpc\":   \"2.0\"}") ++
        framed("\n \n \n \n \n \n \n \n \n \n ") ++
        "Content-Length: 4\r\n\r\nlast";
    for (1..stream.len + 1) |step| for ([_]usize{ 1, 3, 64 }) |room| {
        var buffer: [64]u8 = undefined;
        var stepped: Stepped = .init(stream, step, buffer[0..room]);
        var headers: Headers = .{ .gpa = testing.allocator, .in = .causeless(&stepped.interface), .longest = .literal("16B") };
        for ([_]?[]const u8{ "{\"a\":1}", "{}", "", "[\n1\n]", null, null, null, "last" }) |wanted| {
            const read = (try headers.next()).?;
            if (wanted) |text| {
                defer read.line.free(testing.allocator);
                try testing.expectEqualStrings(text, read.line.text);
            } else _ = read.too_long;
        }
        try testing.expect(try headers.next() == null);
    };
}

test "the id of a message longer than is held is kept, wherever it stands" {
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "{\"id\":7,\"method\":\"open\",\"params\":\"0123456789\"}", "7" },
        .{ "{\"method\":\"open\",\n\"params\":{\"id\":1},\n\"id\":\"a b\"\n}", "\"a b\"" },
        .{ "{\"method\":\"open\",\"params\":\"0123456789\"}", null },
        .{ "not JSON at all, and long", null },
    }) |case| {
        var buffer: [256]u8 = undefined;
        const stream = try std.mem.print(&buffer, "Content-Length: {d}\r\n\r\n{s}Content-Length: 1\r\n\r\n7", .{ case[0].len, case[0] });
        var reader: Io.Reader = .fixed(stream);
        var headers: Headers = .{ .gpa = testing.allocator, .in = .causeless(&reader), .longest = .literal("8B") };
        const long = (try headers.next()).?.too_long;
        if (case[1]) |id| try testing.expectEqualStrings(id, long.id().?) else try testing.expect(long.id() == null);
        const after = (try headers.next()).?.line;
        defer after.free(testing.allocator);
        try testing.expectEqualStrings("7", after.text);
    }
}

test "a stream that does not say where a message ends is not read on" {
    for ([_][]const u8{
        "Content-Type: x\r\n\r\n{}",
        "\r\n{}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}\n",
        "Content-Length 2\r\n\r\n{}",
        "Content-Length: \r\n\r\n{}",
        "Content-Length: -2\r\n\r\n{}",
        "Content-Length: +2\r\n\r\n{}",
        "Content-Length: 1_0\r\n\r\n0123456789",
        "Content-Length: 99999999999999999999\r\n\r\n{}",
        // The most a u64 holds.
        "Content-Length: 18446744073709551615\r\n\r\n{",
        "Content-Length: 2\r\nContent-Length: 3\r\n\r\n{} ",
        // The stream ends inside the header part, the message or a long one.
        "Content-Le",
        "Content-Length: 2\r\n",
        "Content-Length: 3\r\n\r\n{}",
        "Content-Length: 900\r\n\r\n{\"id\":1",
        "X: " ++ long_header,
    }) |stream| {
        var reader: Io.Reader = .fixed(stream);
        var headers: Headers = .{ .gpa = testing.allocator, .in = .causeless(&reader), .longest = .literal("16B") };
        try testing.expectError(error.Unframed, headers.next());
    }
}

const long_header: [longest_part]u8 = @splat('a');

test "a message there is no memory for is passed over, and the next one read" {
    const stream = "Content-Length: 7\r\n\r\n{\"a\":1}Content-Length: 2\r\n\r\n{}";
    var reader: Io.Reader = .fixed(stream);
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var headers: Headers = .{ .gpa = failing.allocator(), .in = .causeless(&reader), .longest = .literal("16B") };
    try testing.expectError(error.OutOfMemory, headers.next());
    headers.gpa = testing.allocator;
    const read = (try headers.next()).?.line;
    defer read.free(testing.allocator);
    try testing.expectEqualStrings("{}", read.text);
}
