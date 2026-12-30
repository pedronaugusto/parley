//! The stdio transport: one JSON-RPC message a line, over a process's
//! standard streams or any other byte stream (a Unix socket, a TCP
//! connection), as the stdio binding has it.
//!
//! The reader decodes each line and starts each request as a task of its
//! own, so a long tool never holds up a cancellation, or another request,
//! behind it. A request is canceled by `notifications/cancelled` naming it:
//! its task sees `error.Canceled` at its next `Io` call, and nothing more is
//! written for it. Messages go out whole, one at a time, each flushed.
//!
//! A `Connection` is that reader's other half, for a transport whose
//! messages come and go in other frames: HTTP+SSE (2024-11-05) hands it each
//! POST's body and writes its messages as events
//! (`parley.http.SseEndpoint`).
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Peer = @import("Peer.zig");
const wire = @import("wire.zig");
const notices = @import("notice.zig");
const Server = @import("Server.zig");
const compat = @import("compat.zig");
const subscriptions = @import("subscriptions.zig");
const Client = @import("Client.zig");
const meta = @import("meta.zig");
const Sink = @import("context.zig").Sink;
const Gate = @import("context.zig").Gate;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const ReadEnd = aegis.io.ReadEnd;
const WriteEnd = aegis.io.WriteEnd;
const log = std.log.scoped(.parley);

pub const Options = struct {
    /// The session an `initialize` opens (2025-11-25 and before).
    session: compat.Options = .{},
    /// Requests answered at once; one past it is refused as busy.
    max_in_flight: u32 = 64,
};

/// `ReadFailed`, `WriteFailed`: the stream broke. `Canceled`: the task
/// serving it was canceled. `ConcurrencyUnavailable`: a session opened and
/// the `Io` gave no task to send its list changes on, which the client
/// would otherwise never be told of.
pub const ServeError = error{ ReadFailed, WriteFailed, Canceled, OutOfMemory, ConcurrencyUnavailable };

/// Serves `server` over `in` and `out` until `in` ends (the client closed
/// it: the server's cue to exit) or the task is canceled. Requests still
/// running then are canceled. A read or write on either end that failed
/// because the task was canceled is `Canceled`, as the end says.
pub fn serve(gpa: Allocator, io: Io, server: *Server, in: ReadEnd, out: WriteEnd, options: Options) ServeError!void {
    var written: Out.Lines = .{ .end = out };
    var conn: Connection = .init(gpa, server, &written.out, options);
    defer conn.deinit(io);
    while (try conn.readLine(io, in)) |job| try conn.dispatch(io, job);
    return conn.finish(io);
}

/// Where a connection's messages go, one whole message at a time: a line
/// each on stdio (`Lines`), an event each on HTTP+SSE. A writer embeds one
/// and finds itself from it by `@fieldParentPtr`.
pub const Out = struct {
    /// Where the next message is written, and why a write there failed.
    beginFn: *const fn (o: *Out) Error!WriteEnd,
    /// The message written to `beginFn`'s end is whole: framed, and
    /// flushed.
    endFn: *const fn (o: *Out) Error!void,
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
};

/// The messages written to an `Out`, one after the other: the next begins
/// only where the last one ends. A write stopped partway, its task canceled,
/// leaves the rest of its message here, and whoever writes next writes that
/// first. One task at a time.
pub const Outgoing = struct {
    /// Where the message stopped partway goes on.
    cut: ?WriteEnd = null,
    /// What is still to be written of it, `sent` bytes of it already.
    rest: std.ArrayList(u8) = .empty,
    sent: usize = 0,
    /// The message to write once it is whole.
    after: std.ArrayList(u8) = .empty,
    /// The rest could not be kept: nothing can be written after it.
    torn: bool = false,

    fn deinit(o: *Outgoing, gpa: Allocator) void {
        o.rest.deinit(gpa);
        o.after.deinit(gpa);
    }

    /// Writes `message`, whole. Where it is stopped partway, `after` is
    /// written once the rest of it is.
    fn send(o: *Outgoing, gpa: Allocator, out: *Out, message: []const u8, after: []const u8) Out.Error!void {
        try o.finish(gpa, out);
        return o.write(gpa, out, message, after);
    }

    /// Writes what is left of a message stopped partway: `out` is between
    /// two messages then.
    fn finish(o: *Outgoing, gpa: Allocator, out: *Out) Out.Error!void {
        if (o.torn) return error.WriteFailed;
        if (o.cut) |end| {
            try put(end, o.rest.items, &o.sent);
            try out.endFn(out);
            o.cut = null;
            o.rest.clearAndFree(gpa);
            o.sent = 0;
        }
        if (o.after.items.len == 0) return;
        var after = o.after;
        defer after.deinit(gpa);
        o.after = .empty;
        return o.write(gpa, out, after.items, "");
    }

    fn write(o: *Outgoing, gpa: Allocator, out: *Out, message: []const u8, after: []const u8) Out.Error!void {
        const end = try out.beginFn(out);
        var sent: usize = 0;
        put(end, message, &sent) catch |err| {
            o.keep(gpa, end, message[sent..], after);
            return err;
        };
        out.endFn(out) catch |err| {
            o.keep(gpa, end, "", after);
            return err;
        };
    }

    /// Writes `bytes` from `sent` on, which counts what `end` has taken,
    /// whatever is returned.
    fn put(end: WriteEnd, bytes: []const u8, sent: *usize) Out.Error!void {
        while (sent.* < bytes.len) sent.* += end.writer().write(bytes[sent.*..]) catch |err| return end.settle(err);
    }

    /// Keeps the rest of the message stopped partway, and what follows it.
    fn keep(o: *Outgoing, gpa: Allocator, end: WriteEnd, rest: []const u8, after: []const u8) void {
        o.rest.appendSlice(gpa, rest) catch {
            o.torn = true;
            return;
        };
        o.cut = end;
        // Kept whole, or not at all: only a cancel notice follows one, and
        // its request ends without it.
        o.after.appendSlice(gpa, after) catch o.after.clearAndFree(gpa);
    }
};

/// One client's messages, as they come, answered to `Out`: what `serve`
/// reads line by line, and what HTTP+SSE takes POST by POST. It must not
/// move once it takes a message.
pub const Connection = struct {
    gpa: Allocator,
    server: *Server,
    /// Private: where messages go, one at a time.
    out: aegis.BlockingGuarded(Writing),
    /// Private: `Out.resumes`.
    resumes: bool,
    options: Options,
    /// Private: one message taken at a time, in the order they come; once
    /// ended, no more are.
    taking: aegis.BlockingGuarded(Taking) = .init(.open),
    /// Private: the requests being answered.
    jobs: aegis.BlockingGuarded(std.ArrayList(*Job)) = .init(.empty),
    /// Private: the requests' tasks, and the one writing the session's
    /// list changes.
    group: Io.Group = .init,
    /// The process's session, once a client opens one with `initialize`.
    session: ?*compat.Session = null,
    /// Who the messages are from, as the transport authenticated them; null
    /// where it did not (stdio). Set before a message is taken, its bytes
    /// kept for the connection's life.
    principal: ?[]const u8 = null,
    /// Private: where lines that belong to no request go.
    target: Sink.Target = .{ .sendFn = sendLine },

    const Taking = enum { open, ended };

    const Writing = struct {
        out: *Out,
        messages: Outgoing = .{},
    };

    pub fn init(gpa: Allocator, server: *Server, out: *Out, options: Options) Connection {
        return .{ .gpa = gpa, .server = server, .out = .init(.{ .out = out }), .resumes = out.resumes, .options = options };
    }

    /// Takes no more messages; stops what is still answering, its streams
    /// first, each ended by its own act; and frees the session.
    pub fn deinit(c: *Connection, io: Io) void {
        c.close(io);
        c.endStreams(io);
        c.endSession(io);
        c.group.cancel(io);
        if (c.session) |session| {
            session.deinit();
            c.gpa.destroy(session);
        }
        c.jobs.teardown().deinit(c.gpa);
        c.out.teardown().messages.deinit(c.gpa);
    }

    /// The client is done sending: the requests taken are answered, and the
    /// streams that would never end are ended.
    pub fn finish(c: *Connection, io: Io) ServeError!void {
        c.close(io);
        c.endStreams(io);
        c.endSession(io);
        return c.group.await(io);
    }

    fn close(c: *Connection, io: Io) void {
        var held = c.taking.acquireUncancelable(io);
        defer held.deinit(io);
        held.value().* = .ended;
    }

    pub const TakeError = ServeError || error{
        /// `finish` or `deinit` came first.
        Ended,
    };

    /// One message from the client, as `serve` takes a line: decoded, then
    /// answered on `out` (a request), or taken (a notification, an answer).
    /// `bytes`, on the connection's allocator, is the connection's from
    /// here, whatever is returned. Messages are taken one at a time, in
    /// the order the calls come.
    pub fn take(c: *Connection, io: Io, bytes: []u8) TakeError!void {
        const job = try Job.create(c, bytes);
        var held = c.taking.acquireUncancelable(io);
        defer held.deinit(io);
        if (held.value().* == .ended) {
            job.destroy();
            return error.Ended;
        }
        return c.dispatch(io, job);
    }

    /// Keeps a quiet stream open, where `out` has a way to.
    pub fn keepAlive(c: *Connection, io: Io) error{ WriteFailed, Canceled }!void {
        var held = try c.out.acquire(io);
        defer held.deinit(io);
        const writing = held.value();
        const keep = writing.out.keepAliveFn orelse return;
        try writing.messages.finish(c.gpa, writing.out);
        try keep(writing.out);
    }

    /// The next line, as the job it is; null at the end of input. A line
    /// longer than the server reads is refused, and the one after it read.
    fn readLine(c: *Connection, io: Io, in: ReadEnd) ServeError!?*Job {
        while (true) {
            // One reader a line: a job keeps the buffer its line was read
            // into, and a long line is held once.
            var lines: strand.jsonl.LineReader = .init(c.gpa, in.reader(), .{
                .max_line_bytes = .fromRaw(c.server.options.limits.message.raw()),
                // Refused where the line is decoded, which says what is
                // wrong with it.
                .reject_control_bytes = false,
                .skip_bom = false,
                .oversized_member = "id",
            });
            var kept = false;
            defer if (!kept) lines.deinit();
            const read = lines.next() catch |err| switch (err) {
                error.LineTooLong => {
                    try c.refuseLong(io, lines.oversizedMember());
                    continue;
                },
                error.ReadFailed => return in.settle(error.ReadFailed),
                error.OutOfMemory => return error.OutOfMemory,
                error.ControlByte, error.MissingSeparator => aegis.assert.never("neither is looked for"),
            };
            const line = (read orelse return null).line;
            // A line whole in the stream's own buffer is a slice of it,
            // which the next line is read over.
            const buffer = in.reader().buffer;
            if (@intFromPtr(line.ptr) -% @intFromPtr(buffer.ptr) < buffer.len) return try Job.create(c, try c.gpa.dupe(u8, line));
            const job = try Job.create(c, "");
            job.lines = lines;
            job.line = line;
            kept = true;
            return job;
        }
    }

    /// Refuses a message longer than the server reads, under the id it has
    /// (`id`, its member's JSON) where that is one a request may have; under
    /// null where it is none, or was not kept, or is that of a request of the
    /// session's own, whose answer the message may be.
    fn refuseLong(c: *Connection, io: Io, id: ?strand.json.Raw) ServeError!void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        var named: ?wire.Id = if (id) |raw| wire.idFrom(arena.allocator(), raw.bytes, c.server.jsonLimits()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => null,
        } else null;
        if (named) |n| if (c.session) |session| if (session.awaits(io, n)) {
            named = null;
        };
        return c.writeFailure(io, named, .invalid_request, "the message is longer than the server reads");
    }

    fn dispatch(c: *Connection, io: Io, job: *Job) ServeError!void {
        // A batch, on a session whose revision has them (2025-03-26 and
        // 2024-11-05); anywhere else the decode refuses it.
        if (wire.isBatch(job.line)) if (c.session) |session| if (session.revision(io).batches()) return c.dispatchBatch(io, job, session);
        var fault: wire.Diagnostics = .{};
        const message = wire.decode(job.arena.allocator(), job.line, .{ .diagnostics = &fault, .limits = c.server.jsonLimits() }) catch |err| {
            // The id the refusal names is the job's.
            defer job.destroy();
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.Malformed, error.Invalid => c.writeFailure(io, fault.id, fault.code, fault.reason),
            };
        };
        switch (message) {
            .request => |request| {
                job.request = request;
                const opens = std.mem.eql(u8, request.method, "initialize");
                // Which era answers it is decided here, in reading order.
                const of_session = (opens or c.session != null) and (sessionEra(job) catch |err| {
                    job.destroy();
                    return err;
                });
                if (opens and c.session == null and of_session) {
                    const session = c.gpa.create(compat.Session) catch |err| {
                        job.destroy();
                        return err;
                    };
                    session.* = .init(c.gpa, c.server, c.options.session);
                    session.principal = c.principal;
                    c.session = session;
                }
                job.session = if (of_session) c.session else null;
                const admitted = c.admit(io, job) catch |err| {
                    job.destroy();
                    return err;
                };
                if (!admitted) {
                    // The id the refusal names is the job's.
                    defer job.destroy();
                    return c.writeFailure(io, request.id, .internal_error, "the server is answering as many requests as it takes at once");
                }
                // What sets the session's state (the handshake, the log
                // level, subscriptions) is answered before the next line is
                // read, so the requests after it find it set. Answered on
                // this task, a cancel of it is this task's to return.
                if (job.session != null and setsSession(request.method)) return Job.run(job, io);
                c.group.concurrent(io, Job.run, .{ job, io }) catch {
                    // No task to spare: answered here, before the next line
                    // is read.
                    return Job.run(job, io);
                };
            },
            .notification => |n| {
                defer job.destroy();
                try c.notice(io, job.arena.allocator(), n);
            },
            // Answers to requests the session sent (2025-11-25 and before).
            .result, .failure => {
                defer job.destroy();
                if (c.session) |session| session.deliver(io, message);
            },
        }
    }

    /// A notification from the client: a request canceled, or the session
    /// begun.
    fn notice(c: *Connection, io: Io, arena: Allocator, n: wire.Notification) ServeError!void {
        if (std.mem.eql(u8, n.method, wire.notifications.canceled)) try c.cancel(io, arena, n.params);
        if (std.mem.eql(u8, n.method, wire.notifications.initialized)) if (c.session) |session| {
            if (session.initialized(io)) {
                // The session's list changes go out on stdout from here.
                try c.group.concurrent(io, streamSession, .{ c, io, session });
            }
        };
    }

    /// A batch's elements, each as `dispatch` takes one message: its
    /// requests run as tasks whose answers go out together, one array on one
    /// line, once the last is answered (none when it held no request, or
    /// none was answered). `initialize` is refused inside one (2025-03-26).
    fn dispatchBatch(c: *Connection, io: Io, job: *Job, session: *compat.Session) ServeError!void {
        var fault: wire.Diagnostics = .{};
        const elements = wire.decodeBatch(job.arena.allocator(), job.line, .{ .diagnostics = &fault, .limits = c.server.jsonLimits() }) catch |err| {
            defer job.destroy();
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.Malformed, error.Invalid => c.writeFailure(io, fault.id, fault.code, fault.reason),
            };
        };
        var answers: compat.Answers = .init(c.gpa, c.server);
        if (!answers.take(elements)) {
            defer job.destroy();
            return c.writeFailure(io, null, .invalid_request, compat.Answers.too_many);
        }
        // The batch holds the line its messages point into until its last
        // answer is written.
        const batch = c.gpa.create(Batch) catch |err| {
            job.destroy();
            return err;
        };
        batch.* = .{ .conn = c, .source = job, .held = .init(.{ .answers = answers }) };
        const taken = c.takeBatch(io, batch, session, elements);
        // The reader's hold: let go whatever came of the elements.
        const released = batch.release(io);
        try taken;
        return released;
    }

    /// The elements of `batch`, each as `dispatch` takes one message.
    fn takeBatch(c: *Connection, io: Io, batch: *Batch, session: *compat.Session, elements: []const wire.Element) ServeError!void {
        const job = batch.source;
        for (elements) |element| {
            const message = switch (element.read) {
                .refused => |f| {
                    try batch.addFailure(io, f.id, f.code, f.reason);
                    continue;
                },
                .message => |m| m,
            };
            switch (message) {
                .request => |request| {
                    if (std.mem.eql(u8, request.method, "initialize")) {
                        try batch.addFailure(io, request.id, .invalid_request, "initialize is not sent in a batch");
                        continue;
                    }
                    const member = try Job.create(c, "");
                    member.request = request;
                    member.session = session;
                    member.batch = batch;
                    const admitted = c.admit(io, member) catch |err| {
                        member.destroy();
                        return err;
                    };
                    if (!admitted) {
                        member.destroy();
                        try batch.addFailure(io, request.id, .internal_error, "the server is answering as many requests as it takes at once");
                        continue;
                    }
                    batch.hold(io);
                    if (setsSession(request.method)) {
                        try Job.run(member, io);
                        continue;
                    }
                    c.group.concurrent(io, Job.run, .{ member, io }) catch try Job.run(member, io);
                },
                .notification => |n| try c.notice(io, job.arena.allocator(), n),
                .result, .failure => session.deliver(io, message),
            }
        }
    }

    /// Ends the session's stream, which returns on its own: the connection's
    /// group waits for it, as for the requests.
    fn endSession(c: *Connection, io: Io) void {
        if (c.session) |session| session.end(io);
    }

    fn setsSession(method: []const u8) bool {
        const methods = [_][]const u8{ "initialize", "logging/setLevel", "resources/subscribe", "resources/unsubscribe" };
        for (methods) |m| if (std.mem.eql(u8, method, m)) return true;
        return false;
    }

    /// Whether a request belongs to the session: its handshake, or one
    /// without the version a 2026-07-28 request carries in its `_meta`.
    fn sessionEra(job: *Job) Allocator.Error!bool {
        const m = meta.read(job.arena.allocator(), job.request.params, job.conn.server.jsonLimits()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => return true,
        };
        return m.version == null;
    }

    fn streamSession(c: *Connection, io: Io, session: *compat.Session) Io.Cancelable!void {
        session.stream(io, c.sink()) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // The stream is gone, or never opened: it ends.
            error.Closed, error.OutOfMemory => {},
        };
    }

    /// Lines that belong to no request.
    fn sink(c: *Connection) Sink {
        return .{ .target = &c.target };
    }

    fn sendLine(t: *Sink.Target, io: Io, message: []const u8) Sink.SendError!void {
        const c: *Connection = @alignCast(@fieldParentPtr("target", t));
        c.send(io, message) catch |err| return switch (err) {
            error.Canceled => error.Canceled,
            error.WriteFailed => error.Closed,
        };
    }

    /// Adds `job` to the requests in flight, unless they are at the bound.
    fn admit(c: *Connection, io: Io, job: *Job) (Io.Cancelable || Allocator.Error)!bool {
        var held = try c.jobs.acquire(io);
        defer held.deinit(io);
        const jobs = held.value();
        if (jobs.items.len >= c.options.max_in_flight) return false;
        try jobs.append(c.gpa, job);
        return true;
    }

    /// Ends every `subscriptions/listen` in flight, unanswered.
    fn endStreams(c: *Connection, io: Io) void {
        var held = c.jobs.acquireUncancelable(io);
        defer held.deinit(io);
        for (held.value().items) |j| if (j.streams()) j.stop(io);
    }

    fn retire(c: *Connection, io: Io, job: *Job) void {
        var held = c.jobs.acquireUncancelable(io);
        defer held.deinit(io);
        const jobs = held.value();
        for (jobs.items, 0..) |j, i| if (j == job) {
            _ = jobs.swapRemove(i);
            return;
        };
    }

    /// `notifications/cancelled`: the request it names, if still running,
    /// is canceled. One it does not name, or one already answered, is
    /// passed over (cancellation §error handling).
    fn cancel(c: *Connection, io: Io, arena: Allocator, params: ?[]const u8) ServeError!void {
        const id = try notices.canceled(arena, params, c.server.jsonLimits()) orelse return;
        var held = try c.jobs.acquire(io);
        defer held.deinit(io);
        for (held.value().items) |j| if (j.request.id.eql(id)) j.stop(io);
    }

    /// Writes `message`, whole: one its task is canceled in is finished by
    /// the next to write.
    fn send(c: *Connection, io: Io, message: []const u8) error{ WriteFailed, Canceled }!void {
        var held = try c.out.acquire(io);
        defer held.deinit(io);
        const writing = held.value();
        return writing.messages.send(c.gpa, writing.out, message, "");
    }

    /// Writes a request's answer, whole. Its request's cancel does not reach
    /// it; the connection's end does, and nothing is written after.
    fn sendAnswer(c: *Connection, io: Io, id: wire.Id, answer: Server.Answer) error{ WriteFailed, Canceled }!void {
        var held = try c.out.acquire(io);
        defer held.deinit(io);
        const writing = held.value();
        try writing.messages.finish(c.gpa, writing.out);
        const end = try writing.out.beginFn(writing.out);
        answer.write(end.writer(), id) catch |err| {
            writing.messages.torn = true;
            return end.settle(err);
        };
        writing.out.endFn(writing.out) catch |err| {
            writing.messages.keep(c.gpa, end, "", "");
            return err;
        };
    }

    fn writeFailure(c: *Connection, io: Io, id: ?wire.Id, code: wire.Code, message: []const u8) error{ WriteFailed, Canceled }!void {
        var buffer: [512]u8 = undefined;
        var w: Io.Writer = .fixed(&buffer);
        wire.writeFailure(&w, .{ .id = id, .code = code, .message = message, .data = null }, .{}) catch {
            // An id too long for the buffer: answered without it.
            w = .fixed(&buffer);
            wire.writeFailure(&w, .{ .id = null, .code = code, .message = message, .data = null }, .{}) catch aegis.assert.never("each of the connection's own failure messages fits the buffer");
        };
        return c.send(io, w.buffered());
    }
};

/// A batch being answered: its answers gathered into one array, written
/// when the last request still running lets go of it.
const Batch = struct {
    conn: *Connection,
    /// The batch's line, which its requests point into.
    source: *Job,
    held: aegis.BlockingGuarded(Held),

    const Held = struct {
        /// The reader while it reads the batch, and each request.
        holders: u32 = 1,
        answers: compat.Answers,
    };

    fn hold(b: *Batch, io: Io) void {
        var held = b.held.acquireUncancelable(io);
        defer held.deinit(io);
        held.value().holders += 1;
    }

    /// The answer to one element, `id` null where a refused one's does not
    /// read.
    fn add(b: *Batch, io: Io, id: ?wire.Id, answer: Server.Answer) Allocator.Error!void {
        var held = b.held.acquireUncancelable(io);
        defer held.deinit(io);
        return held.value().answers.add(id, answer);
    }

    fn addFailure(b: *Batch, io: Io, id: ?wire.Id, code: wire.Code, message: []const u8) Allocator.Error!void {
        return b.add(io, id, .{ .failure = .{ .code = code, .message = message } });
    }

    /// A holder is done: the last writes the array and frees the batch.
    /// `Canceled`: the last holder's task was, while the array waited to go
    /// out.
    fn release(b: *Batch, io: Io) Io.Cancelable!void {
        const c = b.conn;
        {
            var held = b.held.acquireUncancelable(io);
            defer held.deinit(io);
            const a = held.value();
            a.holders -= 1;
            if (a.holders != 0) return;
        }
        // The last holder: no other task reaches the batch.
        const answers = &b.held.teardown().answers;
        defer {
            answers.deinit();
            b.source.destroy();
            c.gpa.destroy(b);
        }
        // No answer: nothing is written.
        return wentOut(c.send(io, answers.array() orelse return));
    }
};

/// What came of a message written where nothing waits for it: a cancel of
/// the writing task is returned; a stream that cannot be written is gone,
/// and the reader sees its end; what there was no memory for was refused for
/// it.
fn wentOut(written: Peer.Incoming.SettleError!void) Io.Cancelable!void {
    written catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.WriteFailed, error.OutOfMemory => {},
    };
}

/// One request: its bytes, its arena, and its cancellation.
const Job = struct {
    conn: *Connection,
    arena: std.heap.ArenaAllocator,
    /// The message, which the request's strings point into; empty for one a
    /// batch's line holds. In the buffer of `lines` where there is one, else
    /// on the connection's allocator.
    line: []const u8,
    lines: ?strand.jsonl.LineReader = null,
    request: wire.Request = undefined,
    /// Set by `notifications/cancelled`; the request's task waits on it.
    cancel: aegis.Signal(void) = .{},
    /// How a stream the request opens is ended (`subscriptions/listen`).
    end: subscriptions.End = .{},
    /// Once set, nothing more is written for the request.
    canceled: aegis.Atomic(Canceled) = .init(.running),
    /// The session that answers the request, or null for the core.
    session: ?*compat.Session = null,
    /// The batch the request came in, whose array its answer joins.
    batch: ?*Batch = null,
    target: Sink.Target = .{ .sendFn = sendFn },

    const Canceled = enum(u8) { running, canceled };

    /// `line`, on the connection's allocator, is the job's from here,
    /// whatever is returned.
    fn create(conn: *Connection, line: []const u8) Allocator.Error!*Job {
        errdefer conn.gpa.free(line);
        const job = try conn.gpa.create(Job);
        job.* = .{ .conn = conn, .arena = .init(conn.gpa), .line = line };
        return job;
    }

    /// Whether the request is a stream, which ends by its own act.
    fn streams(job: *const Job) bool {
        return std.mem.eql(u8, job.request.method, "subscriptions/listen");
    }

    /// The client's cancellation, or its input's end: nothing more is
    /// written for the request. A stream is ended, and returns on its own;
    /// anything else is stopped where it is.
    fn stop(job: *Job, io: Io) void {
        // Stopped already: the request's task sees the first stop.
        if (job.canceled.swap(.canceled, .acq_rel) == .canceled) return;
        if (job.streams()) job.end.end(io) else aegis.assert.invariant(job.cancel.set(io, {}), "a request's cancel is set by its first stop alone");
    }

    fn destroy(job: *Job) void {
        const gpa = job.conn.gpa;
        job.arena.deinit();
        if (job.lines) |*lines| lines.deinit() else gpa.free(job.line);
        gpa.destroy(job);
    }

    const Outcome = union(enum) {
        done: Server.HandleError!Server.Reply,
        canceled: Io.Cancelable!void,
    };

    /// Answers the request, or stops at its client's cancellation, then
    /// frees it. `Canceled`: the task running it was canceled (on `serve`'s
    /// own task, `serve` returns it); nothing is answered then.
    fn run(job: *Job, io: Io) Io.Cancelable!void {
        const c = job.conn;
        const batch = job.batch;
        const ran = job.respond(io);
        c.retire(io, job);
        job.destroy();
        if (batch) |b| try b.release(io);
        return ran;
    }

    fn respond(job: *Job, io: Io) Io.Cancelable!void {
        var gate: Gate = .{ .to = .{ .target = &job.target, .end = &job.end } };
        var buffer: [2]Outcome = undefined;
        var select: Io.Select(Outcome) = .init(io, &buffer);
        // Every task of the select has ended before the job's memory goes:
        // a task still finishing would write into what is freed. What they
        // return lives in the job's arena.
        defer select.cancelDiscard();
        select.concurrent(.done, answer, .{ job, io, gate.sink() }) catch {
            // No task to spare for watching: answered here, where a cancel
            // the handler meets is this task's (its client's cancel reaches
            // it only through its sink, as `Closed`).
            return job.finish(io, job.answer(io, gate.sink()));
        };
        select.concurrent(.canceled, waitCancel, .{ &job.cancel, io }) catch {
            const result = try select.await();
            return job.finish(io, result.done);
        };
        switch (try select.await()) {
            .done => |result| return job.finish(io, result),
            // Canceled by its client: the request's task ends; nothing is
            // answered.
            .canceled => if (!job.conn.resumes) try gate.shut(io),
        }
    }

    fn answer(job: *Job, io: Io, sink: Sink) Server.HandleError!Server.Reply {
        const c = job.conn;
        if (job.session) |session| return session.handle(io, job.arena.allocator(), job.request, sink);
        return c.server.serve(io, job.arena.allocator(), job.request, c.principal, sink);
    }

    fn waitCancel(cancel: *const aegis.Signal(void), io: Io) Io.Cancelable!void {
        _ = try cancel.wait(io);
    }

    /// Writes what the handler returned. `Canceled`: the task running it
    /// was, in the handler or while the answer waited to go out.
    fn finish(job: *Job, io: Io, result: Server.HandleError!Server.Reply) Io.Cancelable!void {
        const c = job.conn;
        const returned: ?Server.Reply = result catch |err| switch (err) {
            // The task the handler ran on was canceled: nothing is answered,
            // and on `serve`'s own task `serve` returns it.
            error.Canceled => return error.Canceled,
            // Nothing to answer: the stream is gone, or the client canceled
            // the request.
            error.Closed => return,
            error.OutOfMemory => null,
        };
        // Canceled by its client: nothing more is written for it.
        if (job.canceled.load(.acquire) == .canceled) return;
        const reply = returned orelse return wentOut(c.writeFailure(io, job.request.id, .internal_error, "out of memory"));
        const out = c.server.answerOf(job.arena.allocator(), reply) catch
            return wentOut(c.writeFailure(io, job.request.id, .internal_error, "out of memory"));
        if (job.batch) |batch| {
            batch.add(io, job.request.id, out) catch
                return wentOut(c.writeFailure(io, job.request.id, .internal_error, "out of memory"));
            return;
        }
        // It goes to the stream as it is written: a result is never copied
        // into a message first.
        return wentOut(c.sendAnswer(io, job.request.id, out));
    }

    fn sendFn(t: *Sink.Target, io: Io, message: []const u8) Sink.SendError!void {
        const job: *Job = @alignCast(@fieldParentPtr("target", t));
        // Canceled by its client: nothing more is written for it, which is
        // not a cancel of the task sending.
        if (job.canceled.load(.acquire) == .canceled) return error.Closed;
        job.conn.send(io, message) catch |err| return switch (err) {
            error.Canceled => error.Canceled,
            error.WriteFailed => error.Closed,
        };
    }
};

/// The client's side of stdio: requests written a line each, answers read
/// by a task of the channel's own and handed to the request that waits for
/// each, the server's own requests (a session's) answered by the client.
///
/// Every request on a channel is one client's. The first starts the reading
/// of the server's output, each message within that client's message limit:
/// the client stays in place from there until the channel's `deinit`. A
/// first request the `Io` has no task to read for is
/// `ConcurrencyUnavailable`, and nothing is sent.
pub const Channel = struct {
    gpa: Allocator,
    in: ReadEnd,
    /// Private: the conversation, whose asks are each a `Waiter`'s.
    peer: Peer,
    /// Private: what hears the server.
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .batchFn = batched, .lostFn = lost, .endedFn = ended },
    /// Private: whose requests the channel's are, set before the server's
    /// output is read.
    client: ?*Client = null,
    /// Private: whether the server's output is being read.
    output: aegis.BlockingGuarded(Output) = .init(.unread),
    /// Private: the task reading the server's output.
    reading: Io.Group = .init,
    /// Private: the tasks answering the server's own requests.
    answering: Io.Group = .init,
    /// Private: the channel as a client's transport (`transport`).
    transporting: Client.Transport = .{ .vtable = &.{ .request = request, .notify = notify, .opened = opened } },

    /// `read` from the first request on, `over` once it ended.
    const Output = enum { unread, read, over };

    /// What it says to a request of the server's it takes no more of.
    const busy = "the client is answering as many requests as it takes at once";

    /// std's durations, compared.
    const Nanoseconds = aegis.units.Duration(.nanosecond, i96);

    /// A request waiting, and what came for it: the reader never runs what
    /// the program hears its progress with.
    const Waiter = struct {
        ask: Peer.Ask,
        gpa: Allocator,
        exchange: *Client.Exchange,
        news: aegis.BlockingGuarded(News) = .init(.{}),
        /// Signaled when there is news.
        came: aegis.Condition = .init(),

        const News = struct {
            /// The answer, once it comes or the channel ends first.
            answer: ?Answered = null,
            /// The newest of its progress not told yet, its message on the
            /// channel's allocator: one the program is too slow for is
            /// replaced.
            report: ?Client.Report = null,
        };

        const Answered = union(enum) {
            /// The whole message, on the channel's allocator.
            bytes: []u8,
            /// The channel ended first.
            closed,
            /// It was longer than the client reads.
            too_long,
            /// It came, or may have, and could not be held for want of
            /// memory.
            out_of_memory,
        };

        fn of(a: *Peer.Ask) *Waiter {
            return @alignCast(@fieldParentPtr("ask", a));
        }

        /// The server's answer, on the task that reads.
        fn answered(a: *Peer.Ask, io: Io, answer: Peer.Answer) void {
            const w = Waiter.of(a);
            w.settle(io, switch (answer) {
                .result => |result| w.whole(.{ .result = .{ .id = w.exchange.id, .result = result } }),
                .failure => |failure| w.whole(.{ .failure = failure }),
                .too_long => .too_long,
                .out_of_memory => .out_of_memory,
                .closed => .closed,
            });
        }

        /// The answer as the message it came in, which the client reads.
        fn whole(w: *Waiter, message: union(enum) { result: wire.Result, failure: wire.Failure }) Answered {
            var out: Io.Writer.Allocating = .init(w.gpa);
            defer out.deinit();
            (switch (message) {
                .result => |result| wire.writeResult(&out.writer, result, .{}),
                .failure => |failure| wire.writeFailure(&out.writer, failure, .{}),
            }) catch return .out_of_memory;
            return .{ .bytes = out.toOwnedSlice() catch return .out_of_memory };
        }

        /// Ends the wait with `how`, unless its answer came first.
        fn settle(w: *Waiter, io: Io, how: Answered) void {
            var held = w.news.acquireUncancelable(io);
            defer held.deinit(io);
            const news = held.value();
            if (news.answer != null) return w.free(how);
            news.answer = how;
            w.came.signal(io);
        }

        fn free(w: *Waiter, how: Answered) void {
            switch (how) {
                .bytes => |bytes| w.gpa.free(bytes),
                .closed, .too_long, .out_of_memory => {},
            }
        }

        /// The newest of the request's progress, in place of one not told
        /// yet.
        fn progressed(w: *Waiter, io: Io, said: Client.Report) Allocator.Error!void {
            var held = w.news.acquireUncancelable(io);
            defer held.deinit(io);
            const news = held.value();
            // No further than the one it would replace: passed over.
            if (news.report) |older| if (said.progress <= older.progress) return;
            var newest = said;
            if (said.message) |message| newest.message = try w.gpa.dupe(u8, message);
            if (news.report) |older| w.freeReport(older);
            news.report = newest;
            w.came.signal(io);
        }

        fn freeReport(w: *Waiter, report: Client.Report) void {
            if (report.message) |message| w.gpa.free(message);
        }

        /// The answer, the request's progress told on this task until it
        /// comes. A server that reports without end holds up neither the
        /// request's time nor its cancel. The answer stays the waiter's.
        fn wait(w: *Waiter, io: Io, deadline: Io.Timeout) (Io.Cancelable || Io.Timeout.Error)!Answered {
            while (true) {
                const report = blk: {
                    var held = try w.news.acquire(io);
                    defer held.deinit(io);
                    const news = held.value();
                    while (true) {
                        if (news.report) |report| {
                            news.report = null;
                            break :blk report;
                        }
                        if (news.answer) |answer| return answer;
                        held.wait(&w.came, io, deadline) catch |err| return switch (err) {
                            error.Canceled => error.Canceled,
                            error.Timeout => error.Timeout,
                            error.WaiterLimit => aegis.assert.never("one task waits for a request's answer, the one that made it"),
                        };
                    }
                };
                defer w.freeReport(report);
                w.exchange.report(io, report);
                try io.checkCancel();
                if (deadline.toDurationFromNow(io)) |left| if (!Nanoseconds.fromIoDuration(left.raw, .exact).isPositive()) return error.Timeout;
            }
        }

        /// Sends the request, on a task of its own: the task that waits for
        /// its answer gives up on a server that does not read it. Whether
        /// the server was sent it whole.
        fn send(w: *Waiter, io: Io, peer: *Peer) bool {
            peer.beginWritten(io, &w.ask, w.exchange.message) catch |err| {
                switch (err) {
                    // Nothing answers what the server cannot read.
                    error.Closed => w.settle(io, .closed),
                    error.OutOfMemory => w.settle(io, .out_of_memory),
                    // Only the task that waits cancels this one.
                    error.Canceled => {},
                }
                return false;
            };
            return true;
        }

        /// Nothing reaches it any more.
        fn deinit(w: *Waiter) void {
            const news = w.news.teardown();
            if (news.answer) |answer| w.free(answer);
            if (news.report) |report| w.freeReport(report);
        }
    };

    pub fn init(gpa: Allocator, in: ReadEnd, out: WriteEnd) Channel {
        return .{ .gpa = gpa, .in = in, .peer = .initLines(gpa, out, .{
            .stray = .passed_over,
            .cancel = .{ .method = wire.notifications.canceled, .answered = false },
            .says = .{ .busy = busy, .too_long = "the message is longer than the client reads" },
        }) };
    }

    /// Stops reading, and answering the server's requests; the requests
    /// still waiting fail.
    pub fn deinit(ch: *Channel, io: Io) void {
        ch.reading.cancel(io);
        ch.answering.cancel(io);
        ch.peer.deinit(io);
    }

    /// Writes nothing more: what is sent from now on fails `Closed`, so the
    /// caller may close what `out` writes to (the server's input, which is
    /// how a stdio server is told to end) while the answers already asked
    /// for are still read. It waits for the message being written, `timeout`
    /// at most. False: it still is, to a server that does not read it, and
    /// what `out` writes to is not the caller's to close yet; no other is
    /// begun. Not a cancelation point.
    pub fn end(ch: *Channel, io: Io, timeout: Io.Timeout) bool {
        return ch.peer.stopSending(io, timeout);
    }

    /// The channel as a client's transport, for as long as the channel
    /// stays where it is.
    pub fn transport(ch: *Channel) *Client.Transport {
        return &ch.transporting;
    }

    fn request(t: *Client.Transport, io: Io, arena: Allocator, exchange: *Client.Exchange) Client.RequestError![]const u8 {
        const ch: *Channel = @alignCast(@fieldParentPtr("transporting", t));
        // The request's time covers its sending, its wait for its turn
        // included.
        const timeout: Io.Timeout = .{ .duration = .{ .raw = exchange.timeout, .clock = .awake } };
        const deadline = timeout.toDeadline(io);
        try ch.start(io, exchange.client);
        var waiter: Waiter = .{ .ask = .{ .id = exchange.id, .answeredFn = Waiter.answered }, .gpa = ch.gpa, .exchange = exchange };
        defer waiter.deinit();
        // Whoever answers holds the asks' lock until it is done with this.
        defer _ = ch.peer.asks.remove(io, &waiter.ask);
        var sending = try io.concurrent(Waiter.send, .{ &waiter, io, &ch.peer });
        // Answered before it was read whole: the rest is written with the
        // next message.
        defer _ = sending.cancel(io);
        const got = waiter.wait(io, deadline) catch |err| {
            // Canceled or out of time: the server is told, and stops. One it
            // has not read whole is stopped partway, and the notice goes
            // after the rest of it.
            if (sending.cancel(io)) try ch.peer.giveUp(io, &waiter.ask);
            return switch (err) {
                error.Canceled => error.Canceled,
                error.Timeout => error.TimedOut,
            };
        };
        return switch (got) {
            .bytes => |bytes| arena.dupe(u8, bytes),
            .closed => error.Closed,
            .too_long => {
                log.warn("the server's answer to {s} is longer than the client reads ({d} bytes)", .{ exchange.method, exchange.client.options.limits.message.raw() });
                return error.Protocol;
            },
            .out_of_memory => error.OutOfMemory,
        };
    }

    /// Has the server's output read, for the first request; `Closed` where it
    /// ended.
    fn start(ch: *Channel, io: Io, client: *Client) (Io.Cancelable || Io.ConcurrentError || error{Closed})!void {
        // Under the lock, so two first requests start one reader.
        var held = try ch.output.acquire(io);
        defer held.deinit(io);
        switch (held.value().*) {
            .unread => {
                try ch.reading.concurrent(io, readLoop, .{ ch, io, client });
                held.value().* = .read;
            },
            .read => {},
            .over => return error.Closed,
        }
    }

    fn notify(t: *Client.Transport, io: Io, _: *Client, message: []const u8, timeout: Io.Timeout) Client.RequestError!void {
        const ch: *Channel = @alignCast(@fieldParentPtr("transporting", t));
        if (timeout == .none) return ch.peer.send(io, message);
        return ch.peer.sendWithin(io, message, aegis.units.clampTimeout(timeout));
    }

    /// The server's output is the session's stream, and the one task that
    /// reads it was started by the first request. Where it has ended since
    /// `initialize` was answered, the session is over as it opens.
    fn opened(t: *Client.Transport, io: Io, client: *Client) Io.ConcurrentError!void {
        const ch: *Channel = @alignCast(@fieldParentPtr("transporting", t));
        const over = blk: {
            var held = ch.output.acquireUncancelable(io);
            defer held.deinit(io);
            break :blk held.value().* == .over;
        };
        // Not over yet: the reader tells the client itself, once it is.
        if (over) client.disconnected(io);
    }

    /// `Canceled`: `deinit` stopped the reading.
    fn readLoop(ch: *Channel, io: Io, client: *Client) Io.Cancelable!void {
        ch.client = client;
        ch.peer.options.message = client.options.limits.message;
        ch.peer.run(io, ch.in, &ch.handler) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // The server's output broke, which is its end.
            error.ReadFailed => {},
            error.WriteFailed, error.OutOfMemory, error.ConcurrencyUnavailable => aegis.assert.never("what hears the server ends no reading but for a cancel"),
        };
    }

    // What the server says, on the task that reads it.

    fn from(h: *Peer.Handler) *Channel {
        return @alignCast(@fieldParentPtr("handler", h));
    }

    fn reader(ch: *const Channel) *Client {
        return ch.client orelse aegis.assert.never("the output is read for a client");
    }

    /// Nothing the server says comes any more.
    fn ended(h: *Peer.Handler, io: Io) void {
        const ch = Channel.from(h);
        {
            var held = ch.output.acquireUncancelable(io);
            defer held.deinit(io);
            held.value().* = .over;
        }
        ch.reader().disconnected(io);
    }

    /// The reading goes on past a line there is no memory for.
    fn lost(_: *Peer.Handler, _: Io) Peer.Handler.Error!void {
        log.warn("a line from the server is passed over: out of memory", .{});
    }

    /// A notification: handed to the request it is of, where one waits, and
    /// to the client.
    fn told(h: *Peer.Handler, io: Io, arena: Allocator, n: wire.Notification) Peer.Handler.Error!void {
        const ch = Channel.from(h);
        return ch.hear(io, arena, n);
    }

    fn hear(ch: *Channel, io: Io, arena: Allocator, n: wire.Notification) Allocator.Error!void {
        const client = ch.reader();
        const said = try notices.read(arena, n, client.jsonLimits()) orelse return;
        var telling: Telling = .{ .io = io, .said = said };
        ch.peer.asks.visit(io, &telling, Telling.tell);
        try telling.told;
        // The server ended it so: no answer follows.
        if (telling.owned and said.what == .canceled) _ = ch.peer.asks.settle(io, said.what.canceled, .closed);
        client.heard(io, n, said);
    }

    /// What the server said, told to the request it is of.
    const Telling = struct {
        io: Io,
        said: notices.Notice,
        owned: bool = false,
        told: Allocator.Error!void = {},

        fn tell(t: *Telling, a: *Peer.Ask) bool {
            const w = Waiter.of(a);
            if (!w.exchange.owns(t.said)) return false;
            t.owned = true;
            switch (t.said.what) {
                .progress => |p| t.told = w.progressed(t.io, p.report),
                else => if (w.exchange.subscription) |s| s.hear(t.io, t.said.what),
            }
            return true;
        }
    };

    /// A request of the server's, answered on a task of its own, as the
    /// application may take its time over it: the next line is read
    /// meanwhile.
    fn asked(h: *Peer.Handler, io: Io, q: *Peer.Incoming) Peer.Handler.Error!void {
        const ch = Channel.from(h);
        ch.answering.concurrent(io, answerOne, .{ ch, io, q }) catch
            // No task to spare: answered here, before the next line is read.
            return ch.answerOne(io, q);
    }

    /// `Canceled`: the task answering was, while the application did or while
    /// the answer was written.
    fn answerOne(ch: *Channel, io: Io, q: *Peer.Incoming) Io.Cancelable!void {
        const answer = ch.replyTo(io, q.arena.allocator(), q) catch |err| switch (err) {
            error.Canceled => {
                q.drop(io);
                return error.Canceled;
            },
            error.OutOfMemory => return wentOut(q.refuse(io, .internal_error, "out of memory", null)),
        };
        return switch (answer) {
            .none => q.drop(io),
            .message => |bytes| wentOut(q.answerWith(io, Written{ .bytes = bytes })),
        };
    }

    fn replyTo(ch: *Channel, io: Io, arena: Allocator, q: *const Peer.Incoming) Client.ServeRequestError!Client.Answer {
        const client = ch.reader();
        var exchange: Client.Exchange = .{ .id = .{ .integer = 0 }, .method = "", .message = "", .revision = client.revision, .timeout = .zero, .client = client };
        return exchange.inbound(io, arena, .{ .request = .{ .id = q.id, .method = q.method, .params = q.params } });
    }

    /// An answer written already.
    const Written = struct {
        bytes: []const u8,

        pub fn write(w: Written, out: *Io.Writer, _: wire.Id) Io.Writer.Error!void {
            return out.writeAll(w.bytes);
        }
    };

    /// A batch, where the session's revision has them: its answers and its
    /// notifications are handed on at once, and its requests answered
    /// together. Elsewhere it is passed over, as a line that is no message.
    fn batched(h: *Peer.Handler, io: Io, line: Peer.Line) Peer.Handler.Error!void {
        const ch = Channel.from(h);
        if (!ch.reader().revision.batches()) return line.free(ch.gpa);
        const batch = AskedTogether.create(ch, line) catch |err| {
            ch.peer.asks.settleAll(io, .out_of_memory);
            return err;
        };
        batch.take(io) catch |err| {
            batch.destroy(io);
            return err;
        };
        if (batch.requests.items.len == 0) return batch.destroy(io);
        ch.answering.concurrent(io, AskedTogether.run, .{ batch, io }) catch
            // As for a single request.
            return batch.run(io);
    }

    /// The requests of one batch of the server's, whose line they point into.
    const AskedTogether = struct {
        ch: *Channel,
        line: Peer.Line,
        arena: std.heap.ArenaAllocator,
        requests: std.ArrayList(*Peer.Incoming) = .empty,

        /// `line` is the batch's from here, whatever is returned.
        fn create(ch: *Channel, line: Peer.Line) Allocator.Error!*AskedTogether {
            errdefer line.free(ch.gpa);
            const batch = try ch.gpa.create(AskedTogether);
            batch.* = .{ .ch = ch, .line = line, .arena = .init(ch.gpa) };
            return batch;
        }

        /// Its requests not answered are answered nothing.
        fn destroy(batch: *AskedTogether, io: Io) void {
            const gpa = batch.ch.gpa;
            for (batch.requests.items) |q| q.drop(io);
            batch.line.free(gpa);
            batch.arena.deinit();
            gpa.destroy(batch);
        }

        fn take(batch: *AskedTogether, io: Io) (Io.Cancelable || Allocator.Error)!void {
            const elements = batch.read() catch |err| {
                // Any request waiting may be one it answered.
                batch.ch.peer.asks.settleAll(io, .out_of_memory);
                return err;
            };
            for (elements) |element| batch.takeOne(io, element) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                error.OutOfMemory => log.warn("a message from the server is passed over: out of memory", .{}),
            };
        }

        /// Its elements, with room for each to be a request; none of what is
        /// no batch.
        fn read(batch: *AskedTogether) Allocator.Error![]const wire.Element {
            const arena = batch.arena.allocator();
            const elements = wire.decodeBatch(arena, batch.line.text, .{ .limits = batch.ch.reader().jsonLimits() }) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.Malformed, error.Invalid => &.{},
            };
            try batch.requests.ensureTotalCapacity(arena, elements.len);
            return elements;
        }

        fn takeOne(batch: *AskedTogether, io: Io, element: wire.Element) (Io.Cancelable || Allocator.Error)!void {
            const ch = batch.ch;
            const message = switch (element.read) {
                // An element the server got wrong is passed over, as a line
                // is.
                .refused => return,
                .message => |message| message,
            };
            // An answer nobody waits for is passed over.
            switch (message) {
                .result => |r| _ = ch.peer.asks.settle(io, r.id, .{ .result = r.result }),
                .failure => |f| if (f.id) |id| {
                    _ = ch.peer.asks.settle(io, id, .{ .failure = f });
                },
                .request => |r| batch.requests.appendAssumeCapacity(ch.peer.admit(io, r) catch |err| return switch (err) {
                    error.Busy => ch.peer.refuse(io, r.id, .internal_error, busy),
                    error.Canceled => error.Canceled,
                    error.OutOfMemory => error.OutOfMemory,
                }),
                .notification => |n| {
                    var arena: std.heap.ArenaAllocator = .init(ch.gpa);
                    defer arena.deinit();
                    try ch.hear(io, arena.allocator(), n);
                },
            }
        }

        /// Answers the requests, together, and frees the batch. `Canceled`:
        /// the task running it was, and nothing is answered.
        fn run(batch: *AskedTogether, io: Io) Io.Cancelable!void {
            defer batch.destroy(io);
            batch.answerAll(io) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                error.OutOfMemory => log.warn("requests of the server's go unanswered: out of memory", .{}),
                // The server's input broke: its output's end is read next.
                error.Closed => {},
            };
        }

        fn answerAll(batch: *AskedTogether, io: Io) Peer.SendError!void {
            const arena = batch.arena.allocator();
            var replies: Client.Replies = .init(arena, batch.line.text);
            for (batch.requests.items) |q| {
                const answer = try batch.ch.replyTo(io, arena, q);
                // Canceled by the server: it is answered nothing.
                if (q.canceled.get() == null) try replies.add(answer);
            }
            return batch.ch.peer.send(io, try replies.message() orelse return);
        }
    };
};

test "a reading of the server's output that is canceled ends canceled, and one that breaks ends" {
    const Broken = struct {
        cause: anyerror,

        fn why(context: *const anyopaque) ?anyerror {
            const broken: *const @This() = @ptrCast(@alignCast(context)); // safe: the end below passes its Broken
            return broken.cause;
        }
    };
    const io = std.testing.io;
    for ([_]anyerror{ error.Canceled, error.ConnectionResetByPeer }) |cause| {
        const broken: Broken = .{ .cause = cause };
        var buffer: [16]u8 = undefined;
        var in: Io.Reader = .{ .vtable = Io.Reader.failing.vtable, .buffer = &buffer, .seek = 0, .end = 0 };
        var out: Io.Writer.Discarding = .init(&.{});
        var channel: Channel = .init(std.testing.allocator, .init(&in, &broken, Broken.why), .causeless(&out.writer));
        var client: Client = .init(std.testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
        defer client.deinit();
        defer channel.deinit(io);
        const ended = channel.readLoop(io, &client);
        if (cause == error.Canceled) try std.testing.expectError(error.Canceled, ended) else try ended;
    }
}
