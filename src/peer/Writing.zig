//! The messages one side writes, whole and one at a time: whose turn it is,
//! where they go, and the rest of one whose writer was stopped partway.
//!
//! A task takes the turn (`take`), finishes what the one before left
//! (`finish`), writes its own message, and gives the turn back (`give`).
const Writing = @This();

const std = @import("std");
const aegis = @import("aegis");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const WriteEnd = aegis.io.WriteEnd;

/// Where a conversation's messages go, one whole message at a time: a line
/// each (`Lines`), or whatever frames them (an event each, on HTTP+SSE). A
/// writer embeds one and finds itself from it by `@fieldParentPtr`.
pub const Out = struct {
    /// Where the next message is written, and why a write there failed.
    beginFn: *const fn (o: *Out) Error!WriteEnd,
    /// The message written to `beginFn`'s end is whole: framed, and
    /// flushed.
    endFn: *const fn (o: *Out) Error!void,
    /// Writes into `buffer` what goes before a message of `length` bytes, and
    /// gives it back; null where nothing does. Where there is one, a message
    /// written straight to the stream (`Incoming.answerWith`) is written twice,
    /// the first time to count it.
    headFn: ?*const fn (o: *Out, length: u64, buffer: *[longest_head]u8) []const u8 = null,
    /// Keeps a quiet stream open (a comment, on HTTP+SSE); null where
    /// nothing needs it.
    keepAliveFn: ?*const fn (o: *Out) Error!void = null,
    /// Whether a message whose writing task was canceled partway can be
    /// written on by another. Where it cannot (an HTTP response takes
    /// nothing after such a write), a request its client cancels is stopped
    /// once the message it is writing is whole.
    resumes: bool = true,

    /// `Canceled`: the writing task was. `WriteFailed`: the stream broke.
    pub const Error = error{ WriteFailed, Canceled };

    /// The most bytes there may be before a message.
    pub const longest_head = 64;

    /// Each message a line on `end`, flushed.
    pub const Lines = struct {
        end: WriteEnd,
        out: Out = .{ .beginFn = lineBegin, .endFn = lineEnd },
        /// Private: the message's line break is written, and not flushed:
        /// a `lineEnd` made again only flushes.
        broken: bool = false,

        fn lineBegin(o: *Out) Error!WriteEnd {
            const l: *Lines = @alignCast(@fieldParentPtr("out", o));
            return l.end;
        }

        fn lineEnd(o: *Out) Error!void {
            const l: *Lines = @alignCast(@fieldParentPtr("out", o));
            if (!l.broken) l.end.writer().writeByte('\n') catch |err| return l.end.settle(err);
            l.broken = true;
            l.end.writer().flush() catch |err| return l.end.settle(err);
            l.broken = false;
        }
    };

    /// Each message on `end` after a header that gives its length
    /// (`Content-Length`) and an empty line, flushed.
    pub const Headers = struct {
        end: WriteEnd,
        out: Out = .{ .beginFn = headersBegin, .endFn = headersEnd, .headFn = head },

        fn headersBegin(o: *Out) Error!WriteEnd {
            const h: *Headers = @alignCast(@fieldParentPtr("out", o));
            return h.end;
        }

        fn headersEnd(o: *Out) Error!void {
            const h: *Headers = @alignCast(@fieldParentPtr("out", o));
            h.end.writer().flush() catch |err| return h.end.settle(err);
        }

        fn head(_: *Out, length: u64, buffer: *[longest_head]u8) []const u8 {
            return std.mem.print(buffer, "Content-Length: {d}\r\n\r\n", .{length}) catch aegis.assert.never("the longest length has 20 digits");
        }
    };

    fn headOf(o: *Out, length: u64, buffer: *[longest_head]u8) []const u8 {
        const headFn = o.headFn orelse return "";
        return headFn(o, length, buffer);
    }
};

/// Where the messages go: an `Out` of someone else's, or one of this one's
/// own, which moves with it until the first is written.
pub const To = union(enum) { out: *Out, lines: Out.Lines, headers: Out.Headers };

to: To,
/// The turn to write: one task at a time.
turn: Io.Semaphore = .{ .permits = 1 },
/// How often the turn was taken or given back: odd while a task has it. A
/// message written counts twice, so where it stands still on an odd number the
/// one being written is not taken.
turns: aegis.Atomic(Turns) = .init(.fromRaw(0)),
/// Set by `stop`: no message is begun after.
ended: aegis.Signal(void) = .{},
/// Where the message stopped partway goes on.
cut: ?WriteEnd = null,
/// What is still to be written of it, `sent` bytes of it already.
rest: std.ArrayList(u8) = .empty,
sent: usize = 0,
/// The message to write once it is whole.
after: std.ArrayList(u8) = .empty,
/// The rest could not be kept: nothing can be written after it.
torn: bool = false,

/// It wraps: only whether it moved between two looks is asked.
pub const Turns = aegis.units.Count(enum { turns }, u32);

/// Whether a task had the turn where `turns` was read.
pub fn isHeld(at: Turns) bool {
    const odd = at.rem(2) catch aegis.assert.never("two is not zero");
    return !odd.eql(.fromRaw(0));
}

pub fn deinit(w: *Writing, gpa: Allocator) void {
    w.rest.deinit(gpa);
    w.after.deinit(gpa);
}

/// Waits for the turn to write. `Closed`: `stop` came first.
pub fn take(w: *Writing, io: Io) error{ Closed, Canceled }!void {
    try w.turn.wait(io);
    if (w.ended.get() == null) {
        w.moved(1);
        return;
    }
    w.turn.post(io);
    return error.Closed;
}

pub fn give(w: *Writing, io: Io) void {
    w.moved(1);
    w.turn.post(io);
}

fn moved(w: *Writing, by: u32) void {
    _ = w.turns.fetchAddWrapping(.fromRaw(by), .monotonic);
}

/// Begins no message any more, and waits for the one being written,
/// `timeout` at most. False: it still is. Not a cancelation point.
pub fn stop(w: *Writing, io: Io, timeout: Io.Timeout) bool {
    // Stopped twice, it waits twice.
    _ = w.ended.set(io, {});
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    w.turn.waitTimeout(io, aegis.units.clampTimeout(timeout)) catch return false;
    w.turn.post(io);
    return true;
}

fn out(w: *Writing) *Out {
    return switch (w.to) {
        .out => |o| o,
        inline .lines, .headers => |*own| &own.out,
    };
}

// What follows is for the task that has the turn.

/// Writes what is left of a message stopped partway, and what follows it: the
/// stream is between two messages then.
pub fn finish(w: *Writing, gpa: Allocator) Out.Error!void {
    if (w.torn) return error.WriteFailed;
    if (w.cut) |end| {
        try put(end, w.rest.items, &w.sent);
        const o = w.out();
        try o.endFn(o);
        w.cut = null;
        w.rest.clearAndFree(gpa);
        w.sent = 0;
    }
    if (w.after.items.len == 0) return;
    var after = w.after;
    defer after.deinit(gpa);
    w.after = .empty;
    return w.write(gpa, after.items, "");
}

/// Whether the stream is between two messages: nothing of the one written
/// last is still to be written.
pub fn whole(w: *const Writing) bool {
    return w.cut == null and !w.torn;
}

/// Writes `message`, whole. Where it is stopped partway, its rest is kept for
/// `finish`, and `after` is written once it is out.
pub fn write(w: *Writing, gpa: Allocator, message: []const u8, after: []const u8) Out.Error!void {
    const o = w.out();
    const end = try o.beginFn(o);
    var buffer: [Out.longest_head]u8 = undefined;
    const head = o.headOf(message.len, &buffer);
    var sent: usize = 0;
    put(end, head, &sent) catch |err| {
        w.keep(gpa, end, &.{ head[sent..], message }, after);
        return err;
    };
    sent = 0;
    put(end, message, &sent) catch |err| {
        w.keep(gpa, end, &.{message[sent..]}, after);
        return err;
    };
    o.endFn(o) catch |err| {
        w.keep(gpa, end, &.{}, after);
        return err;
    };
    w.moved(2);
}

/// Writes the message `what.write(w, id)` writes, straight to the stream: no
/// copy of it is made. It is written twice where its length goes before it
/// (`Out.headFn`), the same both times: where the second is of another length,
/// it is a write that failed. What is stopped partway cannot be finished, and
/// nothing is written after it.
pub fn stream(w: *Writing, gpa: Allocator, what: anytype, id: anytype) Out.Error!void {
    const o = w.out();
    var length: u64 = 0;
    if (o.headFn != null) {
        var buffer: [256]u8 = undefined;
        var counting: std.Io.Writer.Discarding = .init(&buffer);
        // It ends as one that fails on the stream.
        what.write(&counting.writer, id) catch {
            w.torn = true;
            return error.WriteFailed;
        };
        length = counting.fullCount();
    }
    const end = try o.beginFn(o);
    var buffer: [Out.longest_head]u8 = undefined;
    var sent: usize = 0;
    put(end, o.headOf(length, &buffer), &sent) catch |err| {
        w.torn = true;
        return err;
    };
    const writing = if (o.headFn == null) what.write(end.writer(), id) else Counted.write(end.writer(), length, what, id);
    writing catch |err| {
        w.torn = true;
        return end.settle(err);
    };
    o.endFn(o) catch |err| {
        w.keep(gpa, end, &.{}, "");
        return err;
    };
}

/// What a message is written to after its length: a byte more than that fails.
const Counted = struct {
    to: *std.Io.Writer,
    left: u64,
    interface: std.Io.Writer,

    /// Writes the message `what.write(w, id)` writes, which is of `length`.
    fn write(to: *std.Io.Writer, length: u64, what: anytype, id: anytype) std.Io.Writer.Error!void {
        var buffer: [256]u8 = undefined;
        var c: Counted = .{ .to = to, .left = length, .interface = .{ .vtable = &.{ .drain = drain }, .buffer = &buffer } };
        try what.write(&c.interface, id);
        try c.interface.flush();
        if (c.left != 0) return error.WriteFailed;
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const c: *Counted = @alignCast(@fieldParentPtr("interface", w));
        try c.pass(w.buffered());
        w.end = 0;
        var taken: usize = 0;
        for (data, 1..) |bytes, nth| for (0..if (nth == data.len) splat else 1) |_| {
            try c.pass(bytes);
            taken += bytes.len;
        };
        return taken;
    }

    fn pass(c: *Counted, bytes: []const u8) std.Io.Writer.Error!void {
        if (bytes.len > c.left) return error.WriteFailed;
        try c.to.writeAll(bytes);
        c.left -= bytes.len;
    }
};

/// Whether `keepAlive` has anything to write.
pub fn keepsAlive(w: *Writing) bool {
    return w.out().keepAliveFn != null;
}

pub fn keepAlive(w: *Writing) Out.Error!void {
    const o = w.out();
    const keepAliveFn = o.keepAliveFn orelse return;
    return keepAliveFn(o);
}

/// Writes `bytes` from `sent` on, which counts what `end` has taken,
/// whatever is returned.
fn put(end: WriteEnd, bytes: []const u8, sent: *usize) Out.Error!void {
    while (sent.* < bytes.len) sent.* += end.writer().write(bytes[sent.*..]) catch |err| return end.settle(err);
}

/// Keeps the rest of the message stopped partway, in its pieces, and what
/// follows it.
fn keep(w: *Writing, gpa: Allocator, end: WriteEnd, rest: []const []const u8, after: []const u8) void {
    for (rest) |piece| w.rest.appendSlice(gpa, piece) catch {
        w.torn = true;
        return;
    };
    w.cut = end;
    // Kept whole, or not at all: only the notice that its request is given up
    // follows one, and the request ends without it.
    w.after.appendSlice(gpa, after) catch w.after.clearAndFree(gpa);
}
