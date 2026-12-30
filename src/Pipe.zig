//! A byte stream between two tasks, in memory: one writes into it, the other
//! reads through an `Io.Reader` that waits for bytes, as from a process's
//! output. It holds as much as its storage; a writer past that waits. It must
//! not move once either end is used.
const Pipe = @This();

const std = @import("std");
const aegis = @import("aegis");

const Io = std.Io;

io: Io,
queue: Io.Queue(u8),
reader: Io.Reader,
/// What is written here goes into the pipe when flushed.
writer: Io.Writer,
/// Private: why the last read, and the last write, failed.
read_error: ?anyerror = null,
write_error: ?anyerror = null,

/// Over `storage`, which holds what is written and not yet read; the buffers
/// are the reader's and the writer's own.
pub fn init(io: Io, storage: []u8, read_buffer: []u8, write_buffer: []u8) Pipe {
    return .{
        .io = io,
        .queue = .init(storage),
        .reader = .{ .vtable = &.{ .stream = stream }, .buffer = read_buffer, .seek = 0, .end = 0 },
        .writer = .{ .vtable = &.{ .drain = drain }, .buffer = write_buffer },
    };
}

/// Writes `bytes`, waiting for room.
pub fn write(p: *Pipe, bytes: []const u8) !void {
    try p.queue.putAll(p.io, bytes);
}

/// The reader sees the end of the stream once what was written is read.
pub fn close(p: *Pipe) void {
    p.queue.close(p.io);
}

/// The end to read from, which says a cancel as one.
pub fn readEnd(p: *Pipe) aegis.io.ReadEnd {
    return .init(&p.reader, p, readCause);
}

/// The end to write to, which says a cancel as one.
pub fn writeEnd(p: *Pipe) aegis.io.WriteEnd {
    return p.writeEndOf(&p.writer);
}

/// The same of a writer of someone else's that drains here by `fill`.
pub fn writeEndOf(p: *Pipe, w: *Io.Writer) aegis.io.WriteEnd {
    return .init(w, p, writeCause);
}

fn readCause(context: *const anyopaque) ?anyerror {
    const p: *const Pipe = @ptrCast(@alignCast(context)); // safe: readEnd passes its Pipe
    return p.read_error;
}

fn writeCause(context: *const anyopaque) ?anyerror {
    const p: *const Pipe = @ptrCast(@alignCast(context)); // safe: writeEnd passes its Pipe
    return p.write_error;
}

fn stream(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
    const p: *Pipe = @alignCast(@fieldParentPtr("reader", r));
    const dest = limit.slice(try w.writableSliceGreedy(1));
    const n = p.queue.get(p.io, dest, 1) catch |err| switch (err) {
        error.Closed => return error.EndOfStream,
        error.Canceled => {
            p.read_error = error.Canceled;
            return error.ReadFailed;
        },
    };
    w.advance(n);
    return n;
}

fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
    const p: *Pipe = @alignCast(@fieldParentPtr("writer", w));
    return p.fill(w, data, splat);
}

/// A writer's drain into the pipe: as much as there is room for of the first
/// bytes `w` has to write, waiting for room for one. As a file's, it counts
/// what it took, so a write stopped by a cancel can go on.
pub fn fill(p: *Pipe, w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
    const next: []const u8 = if (w.end != 0) w.buffered() else for (data[0 .. data.len - 1]) |d| {
        if (d.len != 0) break d;
    } else if (splat != 0) data[data.len - 1] else "";
    if (next.len == 0) return 0;
    const n = p.queue.put(p.io, next, 1) catch |err| {
        p.write_error = err;
        return error.WriteFailed;
    };
    return w.consume(n);
}
