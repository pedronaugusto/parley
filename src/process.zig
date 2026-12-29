//! parley.process: an MCP server launched as a child process, a client on
//! its standard streams (conduit).
//!
//! `Child.spawn` starts the program on pipes and a `parley.Client` on them,
//! one message a line; `Child.close` (or `deinit`) ends it as stdio's
//! shutdown says: its input closed, a grace to exit, then asked to stop,
//! then killed, and what it started ended with it. Its standard error is the caller's to choose:
//! this process's own, the null device, a file, or the latest bytes kept
//! for a diagnosis.
const std = @import("std");
const aegis = @import("aegis");
const conduit = @import("conduit");
const parley = @import("parley");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.parley);

/// How a server process ended.
pub const Term = conduit.Term;
/// Whether a server ended as one that did its job does: exited, status 0.
pub const succeeded = conduit.succeeded;
/// The status a server exited with, or `null` if a signal ended it.
pub const exitCode = conduit.exitCode;
/// Whether what the server starts outlives it.
pub const Descendants = conduit.Child.Descendants;

/// Where the server's standard error goes. stdio leaves it to the client:
/// a server may write anything there, logs as a rule.
pub const Stderr = union(enum) {
    /// This process's own: what the server logs is seen where this
    /// program's own is.
    inherit,
    /// The null device.
    ignore,
    /// A file the caller opened and keeps open until `spawn` returns, and closes.
    file: aegis.own.Unowned(Io.File),
    /// Read on a task of the child's own; the latest bytes up to this many
    /// are kept, for `Child.stderrTail` (a server that failed to start says
    /// why there).
    kept: aegis.units.Bytes(u32),
};

/// Which program the server is, how it is run, and how it is ended.
pub const Options = struct {
    /// The program and its arguments; a bare name is looked up in `PATH`.
    argv: []const []const u8,
    /// The server's working directory; `null` is this process's.
    cwd: ?[]const u8 = null,
    /// The server's environment; `null` is this process's. conduit's
    /// `environ.inherit` builds one with variables set or removed.
    environ: ?*const std.process.Environ.Map = null,
    stderr: Stderr = .inherit,
    /// The client on the server's streams.
    client: parley.Client.Options,
    /// How long the server has to exit once its input is closed, and again
    /// once it is asked to stop, before it is killed.
    grace: Io.Duration = .fromSeconds(2),
    /// `.contain`: what the server started ends with it (a server run by a
    /// launcher, `npx` or `uvx`, is the launcher's child).
    descendants: Descendants = .contain,
};

/// A server running as a child process, and the client that talks to it.
pub const Child = struct {
    gpa: Allocator,
    /// The client on the server's streams: `client.connect` first.
    client: parley.Client,
    /// Private: the process, its streams, and the channel over them.
    process: conduit.Child,
    channel: parley.stdio.Channel,
    reader: Io.File.Reader,
    writer: Io.File.Writer,
    read_buffer: [64 * 1024]u8,
    write_buffer: [64 * 1024]u8,
    /// Private: `Options.grace`, clamped: added to a clock it does not overflow.
    grace: Io.Duration,
    descendants: Descendants,
    closed: bool = false,
    /// Private: the server's standard error, when kept.
    kept: ?Kept,

    pub const SpawnError = conduit.Child.SpawnError || Io.ConcurrentError;

    /// Starts the server. The client is not connected: `client.connect`
    /// learns the server's era, and its first request starts the reading of
    /// the server's output.
    pub fn spawn(gpa: Allocator, io: Io, options: Options) SpawnError!*Child {
        const c = try gpa.create(Child);
        errdefer gpa.destroy(c);
        c.process = try conduit.Child.spawn(gpa, io, .{
            .argv = options.argv,
            .cwd = options.cwd,
            .environ = options.environ,
            .descendants = options.descendants,
            .stdio = .{ .streams = .{
                .stdin = .pipe,
                .stdout = .pipe,
                .stderr = switch (options.stderr) {
                    .inherit => .inherit,
                    .ignore => .ignore,
                    .file => |f| .{ .file = f },
                    .kept => .pipe,
                },
            } },
        });
        errdefer {
            // A cancel waits until the child is reaped (it is never left
            // running), and lands at the caller's next cancelation point;
            // the error that ended the spawn is the one returned.
            const protection = io.swapCancelProtection(.blocked);
            defer _ = io.swapCancelProtection(protection);
            // The spawn's own error is the one returned: one ending the
            // child is told here, where nothing else would say it.
            if (c.process.killWait(io, .zero)) |_| {} else |err| log.warn("a server that could not be given its client was not ended: {t}", .{err});
            c.process.deinit(io);
        }
        c.gpa = gpa;
        c.grace = aegis.units.clampSpan(options.grace);
        c.descendants = options.descendants;
        c.closed = false;
        // unreachable: both pipes were asked for, and spawn made them
        c.reader = c.process.stdoutReader(io, &c.read_buffer) orelse unreachable;
        c.writer = c.process.stdinWriter(io, &c.write_buffer) orelse unreachable;
        c.channel = .init(gpa, .fromFile(&c.reader), .fromFile(&c.writer));
        c.client = .init(gpa, c.channel.transport(), options.client);
        errdefer c.client.deinit();
        c.kept = switch (options.stderr) {
            .kept => |limit| try Kept.init(gpa, limit.raw()),
            else => null,
        };
        errdefer if (c.kept) |*k| k.deinit(gpa);
        if (c.kept) |*k| k.task = try io.concurrent(drain, .{ c, io });
        return c;
    }

    pub const CloseError = conduit.Child.KillWaitError;

    /// Ends the server: its input closed (what is sent from now on fails
    /// `Closed`), `grace` for it to exit, then asked to stop and `grace`
    /// again, then killed. A message being written has the first grace to
    /// be read whole; where it is not, its server is asked to stop next, and
    /// its request fails `Closed`. Not a cancelation point: it finishes
    /// within twice the grace, or once more for each of its input and its
    /// kept standard error that something which outlived the server holds.
    /// Once is enough; `deinit` frees the child after.
    pub fn close(c: *Child, io: Io) CloseError!Term {
        aegis.assert.invariant(!c.closed, "!c.closed");
        c.closed = true;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        const grace: Io.Timeout = .{ .duration = .{ .raw = c.grace, .clock = .awake } };
        const deadline = grace.toDeadline(io);
        const read = c.channel.end(io, deadline);
        if (read) c.process.closeStdin(io);
        const exited = if (read) try c.process.waitTimeout(io, deadline) else null;
        const term = exited orelse try c.process.killWait(io, c.grace);
        try c.process.finish(io);
        // The server gone, a message written to it fails. Only one whose
        // pipe something that outlived the server holds does not: `deinit`
        // closes the input then.
        if (!read and c.channel.end(io, grace)) c.process.closeStdin(io);
        // What it started ended with it: its standard error is at its end,
        // and what it wrote last is all kept. Where the system only
        // observes what a process starts (macOS), one may have got away and
        // hold it: the reading then stops after one more grace.
        if (c.kept) |*k| if (c.descendants == .contain) if (k.task) |*task| {
            const ended = if (k.ended.waitTimeout(io, grace)) |_| true else |err| switch (err) {
                error.Timeout => false,
                error.Canceled => aegis.assert.never("a close is not canceled: its cancels are blocked"),
            };
            if (ended) task.await(io) else task.cancel(io);
            k.task = null;
        };
        return term;
    }

    /// Frees the child, ending the server first if `close` did not.
    pub fn deinit(c: *Child, io: Io) void {
        // `close` is the call that reports how the server ended; one nobody
        // closed is told here only where ending it failed.
        if (!c.closed) if (c.close(io)) |_| {} else |err| log.warn("a server freed unclosed was not ended: {t}", .{err});
        // The server has ended: its output is at its end, or the reading is
        // stopped; then nothing borrows the streams the process closes.
        c.channel.deinit(io);
        if (c.kept) |*k| {
            if (k.task) |*task| task.cancel(io);
            k.deinit(c.gpa);
        }
        c.process.deinit(io);
        c.client.deinit();
        c.gpa.destroy(c);
    }

    /// The latest bytes the server wrote to its standard error, up to
    /// `buffer.len`, when `Options.stderr` keeps them; empty otherwise.
    /// After `close`, all it wrote to its end.
    pub fn stderrTail(c: *Child, io: Io, buffer: []u8) []u8 {
        const k = &(c.kept orelse return buffer[0..0]);
        return k.tail(io, buffer);
    }

    /// The server's process id while it runs.
    pub fn processId(c: *const Child) ?conduit.Child.Id {
        return c.process.processId();
    }

    fn drain(c: *Child, io: Io) void {
        const k = &c.kept.?;
        defer aegis.assert.invariant(k.ended.set(io, {}), "the one reading of a standard error ends once");
        // unreachable: `.kept` asked for the pipe
        const file = c.process.stderrFile() orelse unreachable;
        var buffer: [4096]u8 = undefined;
        while (true) {
            const n = file.readStreaming(io, &.{&buffer}) catch |err| switch (err) {
                // The server's stderr ends with the server, or `deinit`
                // stops the reading: what it wrote is kept until then.
                error.EndOfStream, error.Canceled => return,
                else => |e| {
                    log.warn("the server's standard error is read no more: {t}", .{e});
                    return;
                },
            };
            if (n == 0) return;
            k.append(io, buffer[0..n]);
        }
    }
};

/// The latest bytes of a stream, up to a limit: a ring.
pub const Kept = struct {
    ring: aegis.BlockingGuarded(Ring),
    task: ?Io.Future(void) = null,
    /// Set once `task` reads no more.
    ended: aegis.Signal(void) = .{},

    const Ring = struct {
        bytes: []u8,
        /// Bytes ever written; the ring holds the last `bytes.len` of them.
        written: u64 = 0,
    };

    fn init(gpa: Allocator, limit: u32) Allocator.Error!Kept {
        return .{ .ring = .init(.{ .bytes = try gpa.alloc(u8, limit) }) };
    }

    fn deinit(k: *Kept, gpa: Allocator) void {
        gpa.free(k.ring.teardown().bytes);
    }

    fn append(k: *Kept, io: Io, bytes: []const u8) void {
        var held = k.ring.acquireUncancelable(io);
        defer held.deinit(io);
        const r = held.value();
        if (r.bytes.len == 0) return;
        const keep = bytes[bytes.len -| r.bytes.len..];
        r.written += bytes.len - keep.len;
        for (keep) |b| {
            r.bytes[@intCast(r.written % r.bytes.len)] = b;
            r.written += 1;
        }
    }

    fn tail(k: *Kept, io: Io, buffer: []u8) []u8 {
        var held = k.ring.acquireUncancelable(io);
        defer held.deinit(io);
        const r = held.value();
        const kept: usize = @intCast(@min(r.written, r.bytes.len));
        const n = @min(kept, buffer.len);
        for (buffer[0..n], 0..) |*b, i| {
            const at = r.written - n + i;
            b.* = r.bytes[@intCast(at % r.bytes.len)];
        }
        return buffer[0..n];
    }
};
