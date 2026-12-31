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
//! Both ends are a `Peer`, with what is MCP's own over it: a server's
//! `Connection`, and a client's `Channel`. A `Connection` serves any
//! transport whose messages come and go in frames of its own: HTTP+SSE
//! (2024-11-05) hands it each POST's body and writes its messages as events
//! (`parley.http.SseEndpoint`).
const std = @import("std");
const aegis = @import("aegis");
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
    /// Once the client is done sending: how long it has to take a message,
    /// twice this at most, before it is taken for gone and what is not
    /// written is dropped. The requests themselves take as long as they do.
    last_writes: Io.Duration = .fromSeconds(30),
};

/// `ReadFailed`, `WriteFailed`: the stream broke. `Canceled`: the task
/// serving it was canceled. `ConcurrencyUnavailable`: a session opened and
/// the `Io` gave no task to send its list changes on, which the client
/// would otherwise never be told of.
pub const ServeError = error{ ReadFailed, WriteFailed, Canceled, OutOfMemory, ConcurrencyUnavailable };

/// Serves `server` over `in` and `out` until `in` ends (the client closed
/// it: the server's cue to exit) or the task is canceled. At its end the
/// requests read are answered, to a client that takes the answers
/// (`Options.last_writes`). Canceled, the requests still
/// running are canceled. A read or write on either end that failed
/// because the task was canceled is `Canceled`, as the end says.
pub fn serve(gpa: Allocator, io: Io, server: *Server, in: ReadEnd, out: WriteEnd, options: Options) ServeError!void {
    var written: Peer.Out.Lines = .{ .end = out };
    var conn: Connection = .init(gpa, server, &written.out, options);
    defer conn.deinit(io);
    conn.peer.run(io, in, &conn.handler) catch |err| switch (err) {
        error.Unframed => aegis.assert.never("a line is framed however it ends"),
        else => |e| return e,
    };
    return conn.finish(io);
}

/// One client's messages, as they come, answered to a `Peer.Out`: what
/// `serve` reads line by line, and what HTTP+SSE takes POST by POST. It must
/// not move once it takes a message.
pub const Connection = struct {
    gpa: Allocator,
    server: *Server,
    /// Private: the conversation.
    peer: Peer,
    /// Private: what hears the client. It takes batches once the session's
    /// revision has them (2025-03-26 and 2024-11-05).
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .answerFn = answered },
    /// Private: `Peer.Out.resumes`.
    resumes: bool,
    options: Options,
    /// Private: the streams in flight, each a `Job` by its `node`.
    streams: aegis.BlockingGuarded(std.DoublyLinkedList) = .init(.{}),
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

    /// What it says to a request it takes no more of.
    const busy = "the server is answering as many requests as it takes at once";

    pub fn init(gpa: Allocator, server: *Server, out: *Peer.Out, options: Options) Connection {
        return .{ .gpa = gpa, .server = server, .resumes = out.resumes, .options = options, .peer = .init(gpa, out, .{
            .message = server.options.limits.message,
            .max_in_flight = options.max_in_flight,
            .last_writes = options.last_writes,
            .cancel = .{ .method = wire.notifications.canceled, .answered = false },
            .says = .{ .busy = busy, .too_long = "the message is longer than the server reads" },
        }) };
    }

    /// Takes no more messages; stops what is still answering, its streams
    /// first, each ended by its own act; and frees the session.
    pub fn deinit(c: *Connection, io: Io) void {
        c.close(io);
        c.group.cancel(io);
        if (c.session) |session| {
            session.deinit();
            c.gpa.destroy(session);
        }
        c.peer.deinit(io);
    }

    /// The client is done sending: the requests taken are answered, and the
    /// streams that would never end are ended. A client that does not take
    /// what is written for it is waited for `Options.last_writes`.
    pub fn finish(c: *Connection, io: Io) ServeError!void {
        c.close(io);
        return c.peer.finish(io, &c.group);
    }

    /// Takes no message more, and ends what would never end: the streams, and
    /// the session's, which returns on its own. The connection's group waits
    /// for each, as for the requests.
    fn close(c: *Connection, io: Io) void {
        c.peer.stopTaking(io);
        {
            var held = c.streams.acquireUncancelable(io);
            defer held.deinit(io);
            var node = held.value().first;
            while (node) |n| : (node = n.next) Job.of(n).stop(io);
        }
        if (c.session) |session| session.end(io);
    }

    pub const TakeError = ServeError || error{
        /// `finish` or `deinit` came first.
        Ended,
    };

    /// One message from the client, as `serve` takes a line: decoded, then
    /// answered on `out` (a request), or taken (a notification, an answer).
    /// `bytes`, on the connection's allocator, is the connection's from
    /// here, whatever is returned. Messages are taken one at a time, in
    /// the order the calls come. Once it returns, what was refused of the
    /// message is written. `WriteFailed`: what `out` writes to broke, by this
    /// message or before it, and nothing is answered there any more.
    pub fn take(c: *Connection, io: Io, bytes: []u8) TakeError!void {
        try c.peer.take(io, bytes, &c.handler);
        c.peer.flush(io) catch |err| return switch (err) {
            error.Canceled => error.Canceled,
            error.Closed => error.WriteFailed,
        };
    }

    /// Keeps a quiet stream open, where `out` has a way to.
    pub fn keepAlive(c: *Connection, io: Io) error{ WriteFailed, Canceled }!void {
        c.peer.keepAlive(io) catch |err| return switch (err) {
            error.Canceled => error.Canceled,
            error.Closed, error.OutOfMemory => error.WriteFailed,
        };
    }

    // What the client says, one message at a time, in the order it came.

    fn from(h: *Peer.Handler) *Connection {
        return @alignCast(@fieldParentPtr("handler", h));
    }

    /// A request, answered on a task of its own.
    fn asked(h: *Peer.Handler, io: Io, q: *Peer.Incoming) Peer.Handler.Error!void {
        const c = Connection.from(h);
        const job = c.jobOf(q) catch |err| {
            q.drop(io);
            return err;
        };
        const opens = std.mem.eql(u8, q.method, "initialize");
        const session = job.session;
        try c.start(io, job);
        // Answered by now, so the session has its revision.
        if (opens) if (session) |s| {
            h.batchFn = if (s.revision(io).batches()) batched else null;
        };
    }

    /// The request `q` as a job, in `q`'s own memory. Which era answers it is
    /// decided here, in reading order.
    fn jobOf(c: *Connection, q: *Peer.Incoming) Allocator.Error!*Job {
        const opens = std.mem.eql(u8, q.method, "initialize");
        const of_session = (opens or c.session != null) and try c.sessionEra(q);
        const job = try q.arena.allocator().create(Job);
        if (of_session and c.session == null) {
            const session = try c.gpa.create(compat.Session);
            session.* = .init(c.gpa, c.server, c.options.session);
            session.principal = c.principal;
            c.session = session;
        }
        job.* = .{ .conn = c, .q = q, .session = if (of_session) c.session else null };
        return job;
    }

    /// Answers `job` on a task of its own.
    fn start(c: *Connection, io: Io, job: *Job) Io.Cancelable!void {
        if (job.streaming()) {
            // Before the next message is read, which may be its cancel.
            var held = c.streams.acquireUncancelable(io);
            defer held.deinit(io);
            held.value().append(&job.node);
        }
        // What sets the session's state (the handshake, the log level,
        // subscriptions) is answered before the next message is read, so the
        // requests after it find it set. Answered on this task, a cancel of
        // it is this task's to return.
        if (job.session != null and setsSession(job.q.method)) return job.run(io);
        // No task to spare: answered here, before the next message is read.
        c.group.concurrent(io, Job.run, .{ job, io }) catch return job.run(io);
    }

    fn told(h: *Peer.Handler, io: Io, arena: Allocator, n: wire.Notification) Peer.Handler.Error!void {
        return Connection.from(h).notice(io, arena, n);
    }

    /// A notification from the client: a request canceled, or the session
    /// begun.
    fn notice(c: *Connection, io: Io, arena: Allocator, n: wire.Notification) (Io.Cancelable || Io.ConcurrentError || Allocator.Error)!void {
        if (std.mem.eql(u8, n.method, wire.notifications.canceled)) {
            const id = try notices.canceled(arena, n.params, c.server.jsonLimits()) orelse return;
            return c.cancel(io, id);
        }
        if (std.mem.eql(u8, n.method, wire.notifications.initialized)) if (c.session) |session| {
            if (session.initialized(io)) {
                // The session's list changes go out on stdout from here.
                try c.group.concurrent(io, streamSession, .{ c, io, session });
            }
        };
    }

    /// `notifications/cancelled`: the request `id`, if still running, is
    /// canceled. One that is not, or is answered already, is passed over
    /// (cancellation §error handling).
    fn cancel(c: *Connection, io: Io, id: wire.Id) void {
        // One that came by itself is marked already, one in a batch is not.
        c.peer.cancel(io, id);
        var held = c.streams.acquireUncancelable(io);
        defer held.deinit(io);
        var node = held.value().first;
        while (node) |n| : (node = n.next) {
            const job = Job.of(n);
            if (job.q.id.eql(id)) job.stop(io);
        }
    }

    /// An answer to a request the session sent (2025-11-25 and before). Of
    /// one too long only the id is known: whether the session waits for it.
    fn answered(h: *Peer.Handler, io: Io, id: wire.Id, answer: Peer.Answer) bool {
        const session = Connection.from(h).session orelse return false;
        return switch (answer) {
            .result, .failure, .malformed => session.asks.settle(io, id, answer),
            .too_long => session.awaits(io, id),
            .out_of_memory, .closed => false,
        };
    }

    /// A batch's elements, each as one message is taken: its requests run as
    /// tasks whose answers go out together, one array on one line, once the
    /// last is answered (none when it held no request, or none was
    /// answered). `initialize` is refused inside one (2025-03-26).
    fn batched(h: *Peer.Handler, io: Io, line: Peer.Line) Peer.Handler.Error!void {
        const c = Connection.from(h);
        const session = c.session orelse aegis.assert.never("batches are taken once a session has them");
        const batch = try Batch.create(c, line);
        var fault: wire.Diagnostics = .{};
        const elements = wire.decodeBatch(batch.arena.allocator(), line.text, .{ .diagnostics = &fault, .limits = c.server.jsonLimits() }) catch |err| {
            defer batch.destroy();
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.Malformed, error.Invalid => c.peer.refuse(io, fault.id, fault.code, fault.reason),
            };
        };
        if (!batch.promise(io, elements)) {
            defer batch.destroy();
            return c.peer.refuse(io, null, .invalid_request, compat.Answers.too_many);
        }
        const taken = c.takeBatch(io, batch, session, elements);
        // The reader's hold: let go whatever came of the elements.
        const released = batch.release(io);
        try taken;
        return released;
    }

    fn takeBatch(c: *Connection, io: Io, batch: *Batch, session: *compat.Session, elements: []const wire.Element) Peer.Handler.Error!void {
        for (elements) |element| switch (element.read) {
            .refused => |f| try batch.addFailure(io, f.id, f.code, f.reason),
            .message => |message| switch (message) {
                .request => |request| try c.takeMember(io, batch, session, request),
                .notification => |n| try c.notice(io, batch.arena.allocator(), n),
                .result, .failure => session.deliver(io, message),
            },
        };
    }

    /// One request of a batch's.
    fn takeMember(c: *Connection, io: Io, batch: *Batch, session: *compat.Session, request: wire.Request) (Io.Cancelable || Allocator.Error)!void {
        if (std.mem.eql(u8, request.method, "initialize"))
            return batch.addFailure(io, request.id, .invalid_request, "initialize is not sent in a batch");
        const q = c.peer.admit(io, request) catch |err| return switch (err) {
            error.Busy => batch.addFailure(io, request.id, .internal_error, busy),
            error.Canceled => error.Canceled,
            error.OutOfMemory => error.OutOfMemory,
        };
        const job = q.arena.allocator().create(Job) catch |err| {
            q.drop(io);
            return err;
        };
        job.* = .{ .conn = c, .q = q, .session = session, .batch = batch };
        batch.hold(io);
        return c.start(io, job);
    }

    fn setsSession(method: []const u8) bool {
        const methods = [_][]const u8{ "initialize", "logging/setLevel", "resources/subscribe", "resources/unsubscribe" };
        for (methods) |m| if (std.mem.eql(u8, method, m)) return true;
        return false;
    }

    /// Whether a request belongs to the session: its handshake, or one
    /// without the version a 2026-07-28 request carries in its `_meta`.
    fn sessionEra(c: *const Connection, q: *Peer.Incoming) Allocator.Error!bool {
        const m = meta.read(q.arena.allocator(), q.params, c.server.jsonLimits()) catch |err| switch (err) {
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
        return c.peer.send(io, message);
    }
};

/// A batch being answered: its answers gathered into one array, written
/// when the last request still running lets go of it.
const Batch = struct {
    conn: *Connection,
    /// The batch's line, which its requests point into, or into the arena.
    line: Peer.Line,
    arena: std.heap.ArenaAllocator,
    held: aegis.BlockingGuarded(Held),

    const Held = struct {
        /// The reader while it reads the batch, and each request.
        holders: u32 = 1,
        answers: compat.Answers,
    };

    /// `line` is the batch's from here, whatever is returned.
    fn create(c: *Connection, line: Peer.Line) Allocator.Error!*Batch {
        errdefer line.free(c.gpa);
        const b = try c.gpa.create(Batch);
        b.* = .{ .conn = c, .line = line, .arena = .init(c.gpa), .held = .init(.{ .answers = .init(c.gpa, c.server) }) };
        return b;
    }

    /// No other task reaches the batch.
    fn destroy(b: *Batch) void {
        const gpa = b.conn.gpa;
        b.held.teardown().answers.deinit();
        b.arena.deinit();
        b.line.free(gpa);
        gpa.destroy(b);
    }

    fn hold(b: *Batch, io: Io) void {
        var held = b.held.acquireUncancelable(io);
        defer held.deinit(io);
        held.value().holders += 1;
    }

    /// Room for an answer to each of `elements`; false: they do not all have
    /// it.
    fn promise(b: *Batch, io: Io, elements: []const wire.Element) bool {
        var held = b.held.acquireUncancelable(io);
        defer held.deinit(io);
        return held.value().answers.take(elements);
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
        const array = blk: {
            var held = b.held.acquireUncancelable(io);
            defer held.deinit(io);
            const a = held.value();
            a.holders -= 1;
            if (a.holders != 0) return;
            break :blk a.answers.array();
        };
        // The last holder.
        defer b.destroy();
        // No answer: nothing is written.
        b.conn.peer.send(io, array orelse return) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // The client is gone, and the reader sees its end.
            error.Closed, error.OutOfMemory => {},
        };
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

/// One request being answered, in the request's own memory: both are freed as
/// it is settled.
const Job = struct {
    conn: *Connection,
    /// The request. Once its `canceled` is set, nothing more is written for
    /// it.
    q: *Peer.Incoming,
    /// How a stream the request opens is ended (`subscriptions/listen`).
    end: subscriptions.End = .{},
    /// Its place among the connection's streams.
    node: std.DoublyLinkedList.Node = .{},
    /// The session that answers the request, or null for the core.
    session: ?*compat.Session = null,
    /// The batch the request came in, whose array its answer joins.
    batch: ?*Batch = null,
    target: Sink.Target = .{ .sendFn = sendFn },

    fn of(node: *std.DoublyLinkedList.Node) *Job {
        return @alignCast(@fieldParentPtr("node", node));
    }

    /// Whether the request is a stream, which ends by its own act.
    fn streaming(job: *const Job) bool {
        return std.mem.eql(u8, job.q.method, "subscriptions/listen");
    }

    /// Ends a stream, by its client's cancel or its input's end: nothing more
    /// is written for it, and it returns on its own.
    fn stop(job: *Job, io: Io) void {
        // One canceled is marked already.
        _ = job.q.canceled.set(io, {});
        job.end.end(io);
    }

    const Outcome = union(enum) {
        done: Server.HandleError!Server.Reply,
        canceled: Io.Cancelable!void,
    };

    /// Answers the request, or stops at its client's cancellation, then
    /// frees it. `Canceled`: the task running it was canceled (on `serve`'s
    /// own task, `serve` returns it); nothing is answered then.
    fn run(job: *Job, io: Io) Io.Cancelable!void {
        const batch = job.batch;
        const replied = job.respond(io);
        if (job.streaming()) {
            var held = job.conn.streams.acquireUncancelable(io);
            defer held.deinit(io);
            held.value().remove(&job.node);
        }
        const ran = job.finish(io, replied);
        if (batch) |b| try b.release(io);
        return ran;
    }

    /// What the handler returns, in the request's memory; `Closed` where its
    /// client canceled it first. Every task started for it has ended.
    fn respond(job: *Job, io: Io) Server.HandleError!Server.Reply {
        var gate: Gate = .{ .to = .{ .target = &job.target, .end = &job.end } };
        // A stream returns on its own once it is ended.
        if (job.streaming()) return job.answer(io, gate.sink());
        var buffer: [2]Outcome = undefined;
        var select: Io.Select(Outcome) = .init(io, &buffer);
        defer select.cancelDiscard();
        select.concurrent(.done, answer, .{ job, io, gate.sink() }) catch {
            // No task to spare for watching: answered here, where a cancel
            // the handler meets is this task's (its client's cancel reaches
            // it only through its sink, as `Closed`).
            return job.answer(io, gate.sink());
        };
        select.concurrent(.canceled, waitCancel, .{ &job.q.canceled, io }) catch {
            const result = try select.await();
            return result.done;
        };
        switch (try select.await()) {
            .done => |result| return result,
            // Canceled by its client: the request's task ends; nothing is
            // answered.
            .canceled => {
                if (!job.conn.resumes) try gate.shut(io);
                return error.Closed;
            },
        }
    }

    fn answer(job: *Job, io: Io, sink: Sink) Server.HandleError!Server.Reply {
        const c = job.conn;
        const request: wire.Request = .{ .id = job.q.id, .method = job.q.method, .params = job.q.params };
        if (job.session) |session| return session.handle(io, job.q.arena.allocator(), request, sink);
        return c.server.serve(io, job.q.arena.allocator(), request, c.principal, sink);
    }

    fn waitCancel(canceled: *const aegis.Signal(void), io: Io) Io.Cancelable!void {
        _ = try canceled.wait(io);
    }

    /// Writes what the handler returned, and frees the request, and this with
    /// it. `Canceled`: the task running it was, in the handler or while the
    /// answer waited to go out.
    fn finish(job: *Job, io: Io, result: Server.HandleError!Server.Reply) Io.Cancelable!void {
        const q = job.q;
        const reply = result catch |err| switch (err) {
            // The task the handler ran on was canceled: nothing is answered,
            // and on `serve`'s own task `serve` returns it.
            error.Canceled => {
                q.drop(io);
                return error.Canceled;
            },
            // Nothing to answer: the stream is gone, or the client canceled
            // the request.
            error.Closed => return q.drop(io),
            error.OutOfMemory => return withoutMemory(q, io),
        };
        const out = job.conn.server.answerOf(q.arena.allocator(), reply) catch return withoutMemory(q, io);
        const batch = job.batch orelse {
            // It goes to the stream as it is written: a result is never
            // copied into a message first.
            return wentOut(q.answerWith(io, out));
        };
        // Canceled by its client: nothing more is written for it.
        if (q.canceled.get() == null) batch.add(io, q.id, out) catch return withoutMemory(q, io);
        return q.drop(io);
    }

    fn withoutMemory(q: *Peer.Incoming, io: Io) Io.Cancelable!void {
        return wentOut(q.refuse(io, .internal_error, "out of memory", null));
    }

    fn sendFn(t: *Sink.Target, io: Io, message: []const u8) Sink.SendError!void {
        const job: *Job = @alignCast(@fieldParentPtr("target", t));
        // Canceled by its client: nothing more is written for it, which is
        // not a cancel of the task sending.
        if (job.q.canceled.get() != null) return error.Closed;
        return job.conn.peer.send(io, message);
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
            /// What came under the request's id is no answer.
            malformed,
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
                .malformed => .malformed,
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
                .closed, .too_long, .malformed, .out_of_memory => {},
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
        return .{ .gpa = gpa, .in = in, .peer = .initStream(gpa, out, .{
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

    /// The server's process has exited, and its output is not at its end:
    /// something it started may hold it. What it wrote is read for `grace`,
    /// and then the channel is over: requests waiting fail `Closed`, and the
    /// client is told, as at the output's end.
    pub fn exited(ch: *Channel, io: Io, grace: Io.Duration) Io.Cancelable!void {
        try io.sleep(aegis.units.clampSpan(grace), .awake);
        {
            var held = try ch.output.acquire(io);
            defer held.deinit(io);
            // No first request starts a reading from here on.
            held.value().* = .over;
        }
        // The reading tells the rest as it ends; one that has is at rest.
        ch.reading.cancel(io);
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
            .malformed => {
                log.warn("the server's answer to {s} is no JSON-RPC answer", .{exchange.method});
                return error.Protocol;
            },
            .out_of_memory => error.OutOfMemory,
        };
    }

    /// Has the server's output read, for the first request; `Closed` where it
    /// ended.
    fn start(ch: *Channel, io: Io, client: *Client) (Io.Cancelable || Io.ConcurrentError || error{Closed})!void {
        // Under the lock, so two first requests start one reader. std's
        // `concurrent` runs it beside the caller or fails, never in the call:
        // where it takes this lock itself it waits for its release here.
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
            error.WriteFailed, error.OutOfMemory, error.ConcurrencyUnavailable, error.Unframed => aegis.assert.never("what hears the server ends no reading but for a cancel"),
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
