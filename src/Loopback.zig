//! A client and a server the program holds, joined in memory: for a test of
//! a server, and for a program that is its own server's client.
//!
//! The two are joined by a pair of byte streams with stdio's own ends on
//! them (`stdio.serve`, `stdio.Channel`), so every message is written, read,
//! bounded and canceled as it is between two processes: what a test sees
//! here is what a client over stdio sees.
const Loopback = @This();

const std = @import("std");
const aegis = @import("aegis");
const stdio = @import("stdio.zig");
const Client = @import("Client.zig");
const Server = @import("Server.zig");
const Pipe = @import("Pipe.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.parley);

gpa: Allocator,
/// The client: `client.connect` first.
client: Client,
/// Private: the client's end of the two streams, and the streams.
channel: stdio.Channel,
to_server: Pipe,
to_client: Pipe,
/// Private: what the streams and their ends hold, in one allocation.
storage: []u8,
/// Private: the task serving the server.
serving: Io.Future(void),

pub const Options = struct {
    client: Client.Options,
    /// How the server is served, its requests at once and its session.
    serve: stdio.Options = .{},
    /// What each stream holds unread, and each of its two buffers. A longer
    /// message passes through it in pieces.
    buffer: aegis.units.Bytes(u32) = .literal("16KiB"),
};

pub const OpenError = Allocator.Error || Io.ConcurrentError;

/// The least a stream's buffer is, whatever is asked for: a reader looks for
/// a line's end in it.
const least_buffer = 256;

/// Joins a client of its own to `server`, which outlives it. Several may be
/// open on one server, each a connection of its own.
pub fn open(gpa: Allocator, io: Io, server: *Server, options: Options) OpenError!*Loopback {
    const l = try gpa.create(Loopback);
    errdefer gpa.destroy(l);
    const size: usize = @max(least_buffer, options.buffer.raw());
    const storage = try gpa.alloc(u8, std.math.mul(usize, size, 6) catch return error.OutOfMemory);
    errdefer gpa.free(storage);
    l.gpa = gpa;
    l.storage = storage;
    l.to_server = .init(io, storage[0..size], storage[size..][0..size], storage[2 * size ..][0..size]);
    l.to_client = .init(io, storage[3 * size ..][0..size], storage[4 * size ..][0..size], storage[5 * size ..][0..size]);
    l.channel = .init(gpa, l.to_client.readEnd(), l.to_server.writeEnd());
    l.client = .init(gpa, l.channel.transport(), options.client);
    errdefer l.client.deinit();
    l.serving = try io.concurrent(serve, .{ l, io, server, options.serve });
    return l;
}

fn serve(l: *Loopback, io: Io, server: *Server, options: stdio.Options) void {
    // The client reads the end of the server's output however it stopped.
    defer l.to_client.close();
    stdio.serve(l.gpa, io, server, l.to_server.readEnd(), l.to_client.writeEnd(), options) catch |err| switch (err) {
        // `close` ends the serving, and this task with it.
        error.Canceled => {},
        // The client's requests fail `Closed`, which does not say why.
        error.ReadFailed, error.WriteFailed, error.OutOfMemory, error.ConcurrencyUnavailable => |e| log.warn("the server beside its client stopped: {t}", .{e}),
    };
}

/// Ends the connection and frees it. No request of the client's is under way:
/// what the server still answers is stopped, as when a process's input ends.
pub fn close(l: *Loopback, io: Io) void {
    l.to_server.close();
    l.serving.cancel(io);
    l.channel.deinit(io);
    l.client.deinit();
    l.gpa.free(l.storage);
    l.gpa.destroy(l);
}
