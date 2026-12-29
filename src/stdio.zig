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
/// and the reader sees its end.
fn wentOut(written: error{ WriteFailed, Canceled }!void) Io.Cancelable!void {
    written catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.WriteFailed => {},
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
    /// Private: where messages go, a line each.
    lines: Out.Lines,
    /// Private: the turn to write, which `lines` and `messages` belong to:
    /// one message at a time.
    turn: Io.Semaphore = .{ .permits = 1 },
    messages: Outgoing = .{},
    /// Private: set by `end`: no message is begun after.
    ended: aegis.Signal(void) = .{},
    /// Private: the requests waiting for their answers.
    waiting: aegis.BlockingGuarded(Waiting) = .init(.{}),
    /// Private: the task reading the server's output.
    reading: Io.Group = .init,
    /// Private: the tasks answering the server's own requests, and how many
    /// frames of them are being answered.
    answering: Io.Group = .init,
    asked: aegis.Atomic(Frames) = .init(.fromRaw(0)),
    /// Private: the channel as a client's transport (`transport`).
    transporting: Client.Transport = .{ .vtable = &.{ .request = request, .notify = notify, .opened = opened } },

    /// How long a server has to take the notice that a request is given up,
    /// before the request ends without it.
    const notice_wait = aegis.units.Duration(.second, u32).literal("1s").toIoDuration();

    const Frames = aegis.units.Count(enum { frames }, u32);

    /// std's durations, compared.
    const Nanoseconds = aegis.units.Duration(.nanosecond, i96);

    /// Frames of the server's requests answered at once: the requests in
    /// one past it are refused as busy.
    const max_asked = 64;

    const Waiting = struct {
        list: std.ArrayList(*Waiter) = .empty,
        /// Set once the server's output is being read: by the first request.
        reading: bool = false,
        /// Set once the server's output ended: every wait fails at once.
        closed: bool = false,
    };

    /// A request waiting, what came for it under the waiting list's lock:
    /// the reader never runs what the program hears its progress with.
    const Waiter = struct {
        exchange: *Client.Exchange,
        /// The answer, once it comes or the channel ends first; nothing is
        /// taken for the request after it.
        answer: ?Answered = null,
        /// The newest of its progress not told yet, its message on the
        /// channel's allocator: one the program is too slow for is replaced.
        report: ?Client.Report = null,
        /// Signaled by both.
        news: aegis.Condition = .init(),
    };

    const Answered = union(enum) {
        /// On the channel's allocator.
        bytes: []u8,
        /// The channel ended first.
        closed,
        /// The answer came, or may have, and could not be held for want of
        /// memory.
        out_of_memory,
    };

    pub fn init(gpa: Allocator, in: ReadEnd, out: WriteEnd) Channel {
        return .{ .gpa = gpa, .in = in, .lines = .{ .end = out } };
    }

    /// Stops reading, and answering the server's requests; the requests
    /// still waiting fail.
    pub fn deinit(ch: *Channel, io: Io) void {
        ch.reading.cancel(io);
        ch.answering.cancel(io);
        ch.waiting.teardown().list.deinit(ch.gpa);
        ch.messages.deinit(ch.gpa);
    }

    /// Writes nothing more: what is sent from now on fails `Closed`, so the
    /// caller may close what `out` writes to (the server's input, which is
    /// how a stdio server is told to end) while the answers already asked
    /// for are still read. It waits for the message being written, `timeout`
    /// at most. False: it still is, to a server that does not read it, and
    /// what `out` writes to is not the caller's to close yet; no other is
    /// begun. Not a cancelation point.
    pub fn end(ch: *Channel, io: Io, timeout: Io.Timeout) bool {
        _ = ch.ended.set(io, {});
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        ch.turn.waitTimeout(io, aegis.units.clampTimeout(timeout)) catch return false;
        ch.turn.post(io);
        return true;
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
        var waiter: Waiter = .{ .exchange = exchange };
        {
            var held = try ch.waiting.acquire(io);
            defer held.deinit(io);
            const waiting = held.value();
            // Checked where the reader sets it, so no waiter comes after
            // the last are woken.
            if (waiting.closed or ch.ended.get() != null) return error.Closed;
            // Under the lock, so two first requests start one reader.
            if (!waiting.reading) {
                try ch.reading.concurrent(io, readLoop, .{ ch, io, exchange.client });
                waiting.reading = true;
            }
            try waiting.list.append(ch.gpa, &waiter);
        }
        defer {
            ch.retire(io, &waiter);
            if (waiter.answer) |a| switch (a) {
                .bytes => |bytes| ch.gpa.free(bytes),
                .closed, .out_of_memory => {},
            };
            if (waiter.report) |report| ch.freeReport(report);
        }
        var notice_buffer: [256]u8 = undefined;
        const notice = cancelNotice(&notice_buffer, exchange.id);
        var sending = try io.concurrent(sendRequest, .{ ch, io, &waiter, exchange.message, notice });
        // Answered before it was read whole: the rest is written with the
        // next message.
        defer _ = sending.cancel(io);
        const got = ch.awaitAnswer(io, &waiter, deadline) catch |err| {
            // Canceled or out of time: the server is told, and stops. One it
            // has not read whole is stopped partway, and the notice goes
            // after the rest of it.
            if (sending.cancel(io)) _ = try ch.tell(io, notice);
            return switch (err) {
                error.Canceled => error.Canceled,
                error.Timeout => error.TimedOut,
            };
        };
        return switch (got) {
            // Freed with the waiter, as it is retired.
            .bytes => |bytes| arena.dupe(u8, bytes),
            .closed => error.Closed,
            .out_of_memory => error.OutOfMemory,
        };
    }

    /// The answer to `waiter`'s request, its progress told on this task
    /// until it comes. A server that reports without end holds up neither
    /// the request's time nor its cancel.
    fn awaitAnswer(ch: *Channel, io: Io, waiter: *Waiter, deadline: Io.Timeout) (Io.Cancelable || Io.Timeout.Error)!Answered {
        while (true) {
            const report = blk: {
                var held = try ch.waiting.acquire(io);
                defer held.deinit(io);
                while (true) {
                    if (waiter.report) |report| {
                        waiter.report = null;
                        break :blk report;
                    }
                    if (waiter.answer) |answer| return answer;
                    held.wait(&waiter.news, io, deadline) catch |err| return switch (err) {
                        error.Canceled => error.Canceled,
                        error.Timeout => error.Timeout,
                        error.WaiterLimit => aegis.assert.never("one task waits for a request's answer, the one that made it"),
                    };
                }
            };
            defer ch.freeReport(report);
            waiter.exchange.report(io, report);
            try io.checkCancel();
            if (deadline.toDurationFromNow(io)) |left| if (!Nanoseconds.fromIoDuration(left.raw, .exact).isPositive()) return error.Timeout;
        }
    }

    fn freeReport(ch: *Channel, report: Client.Report) void {
        if (report.message) |message| ch.gpa.free(message);
    }

    /// Writes a request, on a task of its own: the task that waits for its
    /// answer gives up on a server that does not read it. Whether the server
    /// was sent it whole.
    fn sendRequest(ch: *Channel, io: Io, waiter: *Waiter, message: []const u8, notice: []const u8) bool {
        ch.write(io, message, notice) catch |err| {
            // Nothing answers what the server cannot read.
            if (err == error.Closed) ch.settle(io, waiter, .closed);
            return false;
        };
        return true;
    }

    /// Sends `notice`, waiting `notice_wait` at most: whether the server was
    /// sent it, and the request ends either way. `Canceled`: the request's
    /// task was, which is the request's end.
    fn tell(ch: *Channel, io: Io, notice: []const u8) Io.Cancelable!bool {
        if (notice.len == 0) return false;
        ch.writeWithin(io, notice, .{ .duration = .{ .raw = notice_wait, .clock = .awake } }) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // The server's input is gone, or it takes too long to read.
            error.Closed, error.TimedOut, error.ConcurrencyUnavailable => return false,
        };
        return true;
    }

    /// `write` of `message` on a task of its own, given up on after
    /// `timeout`: `TimedOut`, and what a server that does not read has not
    /// taken of the message goes before the next one.
    fn writeWithin(ch: *Channel, io: Io, message: []const u8, timeout: Io.Timeout) (Io.ConcurrentError || error{ Closed, Canceled, TimedOut })!void {
        var written: aegis.Signal(bool) = .{};
        var writing = try io.concurrent(writeAndTell, .{ ch, io, message, &written });
        defer writing.cancel(io);
        const whole = written.waitTimeout(io, timeout) catch |err| return switch (err) {
            error.Canceled => error.Canceled,
            error.Timeout => error.TimedOut,
        };
        if (!whole.*) return error.Closed;
    }

    fn writeAndTell(ch: *Channel, io: Io, message: []const u8, written: *aegis.Signal(bool)) void {
        const whole = if (ch.write(io, message, "")) |_| true else |_| false;
        aegis.assert.invariant(written.set(io, whole), "one task writes the message");
    }

    /// `notifications/cancelled` for the request `id`; empty for an id too
    /// long for `buffer`, which the client gives none.
    fn cancelNotice(buffer: []u8, id: wire.Id) []const u8 {
        var w: Io.Writer = .fixed(buffer);
        wire.writeCancelled(&w, id) catch return "";
        return w.buffered();
    }

    /// Writes `message`, a line, whole: one its task is canceled in is
    /// finished by the next to write, and `after` follows it. `Closed`: the
    /// channel was ended, or the server's input broke. `Canceled`: the
    /// writing task was.
    fn write(ch: *Channel, io: Io, message: []const u8, after: []const u8) error{ Closed, Canceled }!void {
        try ch.turn.wait(io);
        defer ch.turn.post(io);
        if (ch.ended.get() != null) return error.Closed;
        ch.messages.send(ch.gpa, &ch.lines.out, message, after) catch |err| return switch (err) {
            error.Canceled => error.Canceled,
            error.WriteFailed => error.Closed,
        };
    }

    fn notify(t: *Client.Transport, io: Io, _: *Client, message: []const u8, timeout: Io.Timeout) Client.RequestError!void {
        const ch: *Channel = @alignCast(@fieldParentPtr("transporting", t));
        if (timeout == .none) return ch.write(io, message, "");
        return ch.writeWithin(io, message, aegis.units.clampTimeout(timeout));
    }

    /// The server's output is the session's stream, and the one task that
    /// reads it was started by the first request. Where it has ended since
    /// `initialize` was answered, the session is over as it opens.
    fn opened(t: *Client.Transport, io: Io, client: *Client) Io.ConcurrentError!void {
        const ch: *Channel = @alignCast(@fieldParentPtr("transporting", t));
        const over = blk: {
            var held = ch.waiting.acquireUncancelable(io);
            defer held.deinit(io);
            break :blk held.value().closed;
        };
        // Not over yet: the reader tells the client itself, once it is.
        if (over) client.disconnected(io);
    }

    /// Ends the wait of `waiter` with `how`, unless its answer came first.
    fn settle(ch: *Channel, io: Io, waiter: *Waiter, how: Answered) void {
        var held = ch.waiting.acquireUncancelable(io);
        defer held.deinit(io);
        give(io, waiter, how);
    }

    /// `waiter`'s answer, unless it has one; the waiting list's lock is held.
    fn give(io: Io, waiter: *Waiter, how: Answered) void {
        if (waiter.answer != null) return;
        waiter.answer = how;
        waiter.news.signal(io);
    }

    /// Something the server said could not be held for want of memory, and
    /// what it was is not known: each request waiting fails for that, as any
    /// may be the one it answered.
    fn unheard(ch: *Channel, io: Io) void {
        var held = ch.waiting.acquireUncancelable(io);
        defer held.deinit(io);
        for (held.value().list.items) |w| give(io, w, .out_of_memory);
    }

    fn retire(ch: *Channel, io: Io, waiter: *Waiter) void {
        var held = ch.waiting.acquireUncancelable(io);
        defer held.deinit(io);
        const list = &held.value().list;
        for (list.items, 0..) |w, i| if (w == waiter) {
            _ = list.swapRemove(i);
            break;
        };
    }

    /// `Canceled`: `deinit` stopped the reading.
    fn readLoop(ch: *Channel, io: Io, client: *Client) Io.Cancelable!void {
        // Nothing the server says comes any more.
        defer client.disconnected(io);
        defer {
            var held = ch.waiting.acquireUncancelable(io);
            defer held.deinit(io);
            const waiting = held.value();
            waiting.closed = true;
            // A waiter answered already keeps its answer.
            for (waiting.list.items) |w| give(io, w, .closed);
        }
        var line_buffer: Io.Writer.Allocating = .init(ch.gpa);
        defer line_buffer.deinit();
        while (true) {
            line_buffer.clearRetainingCapacity();
            _ = ch.in.reader().streamDelimiterLimit(&line_buffer.writer, '\n', .limited(@as(usize, client.options.limits.message.raw()) + 1)) catch |err| switch (err) {
                error.StreamTooLong, error.WriteFailed => {
                    // A line there is no memory for: the reading goes on
                    // past it, as past one longer than a message may be.
                    if (err == error.WriteFailed) {
                        log.warn("a line from the server is passed over: out of memory", .{});
                        ch.unheard(io);
                    }
                    _ = ch.in.reader().discardDelimiterInclusive('\n') catch |discard_err| switch (discard_err) {
                        // The server's output ended within the overlong line,
                        // or broke.
                        error.ReadFailed => |e| return ch.broke(e),
                        error.EndOfStream => return,
                    };
                    continue;
                },
                error.ReadFailed => |e| return ch.broke(e),
            };
            const at_end = if (ch.in.reader().peekByte()) |_| blk: {
                ch.in.reader().toss(1);
                break :blk false;
            } else |err| switch (err) {
                error.EndOfStream => true,
                error.ReadFailed => |e| return ch.broke(e),
            };
            const bytes = std.mem.trimEnd(u8, line_buffer.written(), "\r");
            if (bytes.len != 0) ch.handle(io, client, bytes) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                // The line's requests go unanswered, and time out at the
                // server; the reading goes on.
                error.OutOfMemory => log.warn("a line from the server is passed over: out of memory", .{}),
            };
            if (at_end) return;
        }
    }

    /// What a failed read of the server's output ends the reading with: a
    /// cancel of it, or nothing where the output broke, which is its end.
    fn broke(ch: *const Channel, failed: error{ReadFailed}) Io.Cancelable!void {
        return switch (ch.in.settle(failed)) {
            error.Canceled => error.Canceled,
            error.ReadFailed => {},
        };
    }

    /// One frame from the server: a message, or a batch where the
    /// session's revision has them. Its answers are handed on at once; its
    /// requests, a session server's own, are answered on a task of their
    /// own, as the application may take its time over them, and the next
    /// frame is read meanwhile. `Canceled`: the reading was. `OutOfMemory`:
    /// the frame could not be held, and the requests waiting are told so, or
    /// a notification or a request in it could not.
    fn handle(ch: *Channel, io: Io, client: *Client, bytes: []const u8) (Io.Cancelable || Allocator.Error)!void {
        var arena: std.heap.ArenaAllocator = .init(ch.gpa);
        defer arena.deinit();
        const elements = frame(client, arena.allocator(), bytes) catch |err| {
            ch.unheard(io);
            return err;
        };
        var asks = false;
        for (elements) |element| switch (element.read) {
            // An element the server got wrong is passed over, as a line is.
            .refused => {},
            .message => |message| switch (message) {
                .result => |r| ch.answered(io, element.bytes, r.id),
                .failure => |f| if (f.id) |id| ch.answered(io, element.bytes, id),
                .request => asks = true,
                .notification => |n| try ch.told(io, client, arena.allocator(), n),
            },
        };
        if (!asks) return;
        const asked = try Asked.create(ch, client, bytes);
        if (asked.before >= max_asked) {
            defer asked.destroy();
            return ch.answerAll(io, client, arena.allocator(), bytes, elements, .busy);
        }
        ch.answering.concurrent(io, Asked.run, .{ asked, io }) catch
            // No task to spare: answered here, before the next line is read.
            return asked.run(io);
    }

    /// What `bytes`, one frame, holds; nothing for one that is no message,
    /// which is passed over.
    fn frame(client: *Client, arena: Allocator, bytes: []const u8) Allocator.Error![]const wire.Element {
        return wire.decodeFrame(arena, bytes, client.revision.batches(), .{ .limits = client.jsonLimits() }) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Malformed, error.Invalid => &.{},
        };
    }

    /// A frame of the server's holding requests, being answered: its bytes
    /// are its own, as the next frame is read over the reader's.
    const Asked = struct {
        ch: *Channel,
        client: *Client,
        bytes: []u8,
        /// How many were being answered when it came.
        before: u32,

        fn create(ch: *Channel, client: *Client, bytes: []const u8) Allocator.Error!*Asked {
            const asked = try ch.gpa.create(Asked);
            errdefer ch.gpa.destroy(asked);
            asked.* = .{ .ch = ch, .client = client, .bytes = try ch.gpa.dupe(u8, bytes), .before = undefined };
            asked.before = ch.asked.fetchAddWrapping(.fromRaw(1), .acq_rel).raw();
            return asked;
        }

        fn destroy(asked: *Asked) void {
            const ch = asked.ch;
            ch.gpa.free(asked.bytes);
            ch.gpa.destroy(asked);
            _ = ch.asked.fetchSubWrapping(.fromRaw(1), .acq_rel);
        }

        /// Answers the requests, and frees the frame. `Canceled`: the task
        /// running it was, and nothing is answered.
        fn run(asked: *Asked, io: Io) Io.Cancelable!void {
            defer asked.destroy();
            const ch = asked.ch;
            var arena: std.heap.ArenaAllocator = .init(ch.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            ch.answerFrame(io, asked.client, a, asked.bytes) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                error.OutOfMemory => log.warn("a request of the server's goes unanswered: out of memory", .{}),
            };
        }
    };

    fn answerFrame(ch: *Channel, io: Io, client: *Client, arena: Allocator, bytes: []const u8) (Io.Cancelable || Allocator.Error)!void {
        return ch.answerAll(io, client, arena, bytes, try frame(client, arena, bytes), .client);
    }

    /// Answers the requests of the frame `bytes`, together, as
    /// `Client.Replies` has them: by the client, or as one too busy to.
    /// `Canceled`: the task answering was, while the application did, or
    /// while the answers were written.
    fn answerAll(ch: *Channel, io: Io, client: *Client, arena: Allocator, bytes: []const u8, elements: []const wire.Element, by: enum { client, busy }) (Io.Cancelable || Allocator.Error)!void {
        var replies: Client.Replies = .init(arena, bytes);
        for (elements) |element| if (element.read == .message and element.read.message == .request) switch (by) {
            .client => {
                var exchange: Client.Exchange = .{ .id = .{ .integer = 0 }, .method = "", .message = "", .revision = client.revision, .timeout = .zero, .client = client };
                try replies.add(try exchange.inbound(io, arena, element.read.message));
            },
            .busy => {
                var out: Io.Writer.Allocating = .init(arena);
                wire.writeFailure(&out.writer, .{
                    .id = element.read.message.request.id,
                    .code = .internal_error,
                    .message = "the client is answering as many requests as it takes at once",
                    .data = null,
                }, .{}) catch return error.OutOfMemory;
                try replies.add(.{ .message = out.written() });
            },
        };
        const message = (try replies.message()) orelse return;
        ch.write(io, message, "") catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // The server's input broke: its output's end is read next.
            error.Closed => {},
        };
    }

    /// An answer to a request of the client's: handed to the request that
    /// waits for it, as `bytes`.
    fn answered(ch: *Channel, io: Io, bytes: []const u8, id: wire.Id) void {
        var held = ch.waiting.acquireUncancelable(io);
        defer held.deinit(io);
        for (held.value().list.items) |w| if (w.exchange.id.eql(id) and w.answer == null) {
            // One that cannot be copied fails its request for want of memory.
            return give(io, w, if (ch.gpa.dupe(u8, bytes)) |copy| .{ .bytes = copy } else |_| .out_of_memory);
        };
    }

    /// A notification: handed to the request it is of, where one waits, and
    /// to the client.
    fn told(ch: *Channel, io: Io, client: *Client, arena: Allocator, n: wire.Notification) Allocator.Error!void {
        const said = try notices.read(arena, n, client.jsonLimits()) orelse return;
        try ch.tellWaiter(io, said);
        client.heard(io, n, said);
    }

    fn tellWaiter(ch: *Channel, io: Io, said: notices.Notice) Allocator.Error!void {
        var held = ch.waiting.acquireUncancelable(io);
        defer held.deinit(io);
        const w = for (held.value().list.items) |w| {
            if (w.answer == null and w.exchange.owns(said)) break w;
        } else return;
        switch (said.what) {
            .progress => |p| {
                var newest = p.report;
                if (newest.message) |message| newest.message = try ch.gpa.dupe(u8, message);
                if (w.report) |older| {
                    // No further than the one it would replace: passed over.
                    if (newest.progress <= older.progress) return ch.freeReport(newest);
                    ch.freeReport(older);
                }
                w.report = newest;
                w.news.signal(io);
            },
            else => {
                if (w.exchange.subscription) |s| s.hear(io, said.what);
                // The server ended it so: no answer follows.
                if (said.what == .canceled) give(io, w, .closed);
            },
        }
    }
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
