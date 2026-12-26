//! The Streamable HTTP transport's server side: an uplink handler for the
//! MCP endpoint, mounted at a path of an uplink router or serving a whole
//! uplink server.
//!
//! Every request is a POST of one JSON-RPC message. Before the core sees a
//! request, the endpoint holds it to what 2026-07-28 asks of HTTP: a `Host`
//! and an `Origin` it serves (DNS rebinding), `MCP-Protocol-Version`,
//! `Mcp-Method` and `Mcp-Name` agreeing with the body (`-32020` otherwise).
//! An answer is JSON, or an event stream once the request has something to
//! say before its result (progress, a log line) and always for
//! `subscriptions/listen`, kept open by a comment every `keep_alive`.
//!
//! With an `Access` (`parley.oauth.Guard` is one: OAuth bearer tokens), every
//! request is let in by it before its body is read: one it refuses is
//! answered with its status and challenge, and one it admits is served for
//! the principal it names, each message once the access has what it needs.
const Endpoint = @This();

const std = @import("std");
const parley = @import("parley");
const uplink = @import("uplink");
const strand = @import("strand");
const aegis = @import("aegis");
const headers = @import("headers.zig");
const guard = @import("guard.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Request = uplink.server.Request;
const Response = uplink.server.Response;
const wire = parley.wire;

gpa: Allocator,
server: *parley.Server,
options: Options,
/// Private: the endpoint as an uplink handler (`handler`), which finds the
/// endpoint by `@fieldParentPtr`.
handling: uplink.server.Handler = .{ .handleFn = handled },
/// Private: the open sessions, each named by its `Mcp-Session-Id`.
sessions: aegis.BlockingGuarded(std.ArrayList(*Entry)) = .init(.empty),

/// A session, and who is using it: one ended while a request is under way
/// is freed when that request is done.
const Entry = struct {
    id: [32]u8,
    session: parley.compat.Session,
    /// Who opened it, on the endpoint's allocator: the session's principal,
    /// and the only one it answers.
    principal: ?[]const u8 = null,
    refs: aegis.Atomic(Holders) = .init(.fromRaw(1)),
    /// Whether its GET stream is open (one at a time).
    streaming: aegis.Atomic(Streaming) = .init(.closed),
    /// When a request on it last came or ended.
    used: aegis.Atomic(Instant),

    /// Whether a request, or its stream, holds it beside the table: asked
    /// under the table's lock, which every hold is taken under.
    fn inUse(entry: *const Entry) bool {
        return entry.refs.load(.acquire).compare(.fromRaw(1)) == .gt;
    }

    /// The end of a request on it: from now it may be idle.
    fn done(entry: *Entry, io: Io, gpa: Allocator) void {
        entry.used.store(now(io), .monotonic);
        entry.release(gpa);
    }

    fn release(entry: *Entry, gpa: Allocator) void {
        if (!entry.refs.fetchSubWrapping(.fromRaw(1), .acq_rel).eql(.fromRaw(1))) return;
        entry.session.deinit();
        if (entry.principal) |p| gpa.free(p);
        gpa.destroy(entry);
    }

    fn belongsTo(entry: *const Entry, principal: ?[]const u8) bool {
        return guard.samePrincipal(entry.principal, principal);
    }
};

/// Who holds an entry: the table, and each request using it.
const Holders = aegis.units.Count(enum { holders }, u32);
const Streaming = enum(u8) { closed, open };
/// A session's last use, on the awake clock: a clock set back or forward
/// ends no session early or late.
const Instant = aegis.units.Instant(.awake, .millisecond, i64);

pub const Options = struct {
    /// The `Host` values served: this machine's alone unless others are
    /// written. A page of this machine's is served, by its `Origin`, where
    /// its hosts are.
    hosts: guard.Hosts = .loopback,
    /// `Origin` values served besides those (`https://app.example`).
    origins: []const []const u8 = &.{},
    /// How often a quiet event stream is kept open with a comment.
    keep_alive: Io.Duration = .fromSeconds(15),
    /// Who may send a request, and who sent it; null: anyone, and nobody
    /// is told apart. Outlives the endpoint.
    access: ?*Access = null,
    /// Sessions (2025-11-25 and before) open at once; the one idle longest
    /// is ended to make room, and where none is idle the one whose last
    /// request came or ended first.
    max_sessions: u32 = 1024,
    /// A session idle this long, with no request being answered and no
    /// stream open, is ended.
    session_idle: Io.Duration = .fromSeconds(10 * 60),
    /// Requests of one batch answered at once (2025-03-26 and 2024-11-05);
    /// the ones past it wait their turn. At least one is.
    max_in_flight: u32 = 64,
    session: parley.compat.Options = .{},
};

/// Who may send a request, and who sent it (`parley.http.Access`).
pub const Access = guard.Access;
pub const Refusal = guard.Refusal;

const refuse = guard.refuse;

pub fn init(gpa: Allocator, server: *parley.Server, options: Options) Endpoint {
    return .{ .gpa = gpa, .server = server, .options = options };
}

/// Ends every session. The server the endpoint is mounted on has stopped.
pub fn deinit(e: *Endpoint) void {
    const sessions = e.sessions.teardown();
    for (sessions.items) |entry| entry.release(e.gpa);
    sessions.deinit(e.gpa);
}

/// The endpoint as an uplink handler, for as long as the endpoint stays where
/// it is.
pub fn handler(e: *Endpoint) *uplink.server.Handler {
    return &e.handling;
}

fn handled(h: *uplink.server.Handler, io: Io, request: *Request, response: *Response) anyerror!void {
    const e: *Endpoint = @alignCast(@fieldParentPtr("handling", h));
    return e.handle(io, request, response);
}

fn handle(e: *Endpoint, io: Io, request: *Request, response: *Response) anyerror!void {
    var arena_state: std.heap.ArenaAllocator = .init(e.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (!guard.served(e.options.hosts, e.options.origins, request))
        return refuse(io, response, .forbidden, null, .invalid_request, guard.not_served);
    // Before the body is read, and whatever the request is.
    const pass = try guard.admitted(e.options.access, io, arena, request, response) orelse return;
    const principal = pass.principal;
    const session_id = request.headers.get(headers.session_id);
    if (std.mem.eql(u8, request.method.name, "GET")) {
        if (!try guard.granted(pass, io, arena, response, null)) return;
        return e.openStream(io, request, response, session_id, principal);
    }
    if (std.mem.eql(u8, request.method.name, "DELETE")) {
        if (!try guard.granted(pass, io, arena, response, null)) return;
        return e.endSession(io, response, session_id, principal);
    }
    if (!std.mem.eql(u8, request.method.name, "POST")) {
        try response.header("Allow", "GET, POST, DELETE");
        return refuse(io, response, .method_not_allowed, null, .invalid_request, "The MCP endpoint takes POST, and GET and DELETE for a session");
    }
    if (!accepts(request.headers.get("Accept")))
        return refuse(io, response, .not_acceptable, null, .invalid_request, "Accept must list application/json and text/event-stream");
    if (!guard.isJson(request.headers.get("Content-Type")))
        return refuse(io, response, .unsupported_media_type, null, .invalid_request, "The body is application/json");
    // The server's message limit bounds the body. It is read onto `gpa`, not
    // the arena: growing it frees what it outgrew, where an arena would keep
    // every size it passed through.
    const body = request.collect(e.gpa, io, .limited(e.server.options.limits.message.raw())) catch |err| switch (err) {
        error.StreamTooLong, error.BodyTooLarge => return refuse(io, response, .payload_too_large, null, .invalid_request, "The message is longer than the server reads"),
        error.OutOfMemory => return err,
        else => return err,
    };
    defer e.gpa.free(body);

    // A batch, on a session whose revision has them (2025-03-26 and
    // 2024-11-05); anywhere else the decode refuses it.
    if (wire.isBatch(body)) if (session_id) |id| if (e.lookup(io, id)) |entry| {
        defer entry.done(io, e.gpa);
        if (entry.session.revision(io).batches()) return e.serveBatch(io, arena, request, response, entry, pass, body);
    };

    var fault: wire.Diagnostics = .{};
    const message = wire.decode(arena, body, .{ .diagnostics = &fault, .limits = e.server.jsonLimits() }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.Malformed, error.Invalid => return refuse(io, response, .bad_request, fault.id, fault.code, fault.reason),
    };
    if (!try guard.granted(pass, io, arena, response, message)) return;

    // The session era: a request naming a session, or one opening it.
    if (session_id) |id| {
        const entry = e.lookupFor(io, id, principal) orelse return refuse(io, response, .not_found, idOf(message), .invalid_request, no_session);
        defer entry.done(io, e.gpa);
        return e.serveSession(io, arena, request, response, entry, message);
    }
    // `initialize` opens a session, unless it carries a 2026-07-28 `_meta`:
    // a modern request is served statelessly, and that revision has no
    // `initialize`.
    if (message == .request and std.mem.eql(u8, message.request.method, "initialize") and !try modern(arena, message.request, e.server.jsonLimits()))
        return e.openSession(io, arena, response, message.request, principal);

    const req = switch (message) {
        .request => |r| r,
        // A notification or an answer: taken.
        .notification, .result, .failure => {
            response.status = .accepted;
            return response.end(io);
        },
    };

    if (try e.mismatch(io, arena, request, req)) |why|
        return refuse(io, response, .bad_request, req.id, wire.header_mismatch, why);

    var stream: Stream = .init(io, response);
    const reply = serveWatched(e, io, arena, request, req, principal, stream.sink(e)) catch |err| switch (err) {
        // The client left, or its stream is gone: nothing to answer.
        error.Left, error.Closed => return,
        // The handler's task was canceled (the server is going away):
        // nothing is answered, and the connection ends.
        error.Canceled, error.OutOfMemory => |x| return x,
    };
    return e.answer(io, arena, response, &stream, req.id, reply);
}

const Watched = union(enum) {
    served: parley.Server.HandleError!parley.Server.Reply,
    left: Request.GoneError!bool,
};

/// Serves `req` on a task of its own beside a wait for the client to
/// leave: a client that closes its stream (the 2026-07-28 revision's
/// cancellation over HTTP) stops the handler, which sees `error.Canceled`,
/// and is `Left`. A stream the request opened (`subscriptions/listen`) is
/// ended instead, and returns on its own.
fn serveWatched(e: *Endpoint, io: Io, arena: Allocator, request: *Request, req: wire.Request, principal: ?[]const u8, given: parley.Sink) (parley.Server.HandleError || error{Left})!parley.Server.Reply {
    var end: parley.Sink.End = .{};
    var sink = given;
    sink.end = &end;
    var buffer: [2]Watched = undefined;
    var select: Io.Select(Watched) = .init(io, &buffer);
    // Both tasks have ended before the request's memory goes.
    defer select.cancelDiscard();
    select.concurrent(.served, parley.Server.serve, .{ e.server, io, arena, req, principal, sink }) catch
        // No task to spare: served here, and never stopped.
        return e.server.serve(io, arena, req, principal, sink);
    select.concurrent(.left, Request.gone, .{ request, io, .none }) catch {
        const outcome = try select.await();
        return outcome.served;
    };
    while (true) switch (try select.await()) {
        .served => |reply| return reply,
        .left => |left| {
            // The wait could not say: the call runs to its end.
            if (!(left catch false)) continue;
            // The client left: a stream is ended, and its answer awaited;
            // any other handler is stopped as the select ends.
            if (!std.mem.eql(u8, req.method, "subscriptions/listen")) return error.Left;
            end.end(io);
        },
    };
}

/// Writes `reply`: as the last event of a stream the request began, or as
/// JSON with the status its refusal goes with. A result goes out as it is
/// written, never copied into the message first.
fn answer(e: *Endpoint, io: Io, arena: Allocator, response: *Response, stream: *Stream, id: wire.Id, reply: parley.Server.Reply) anyerror!void {
    const body: parley.Server.Body = switch (reply) {
        .result => |b| b,
        .input_required => |ir| .{ .json = try e.server.inputRequiredJson(arena, ir) },
        .failure => |f| {
            var out: Io.Writer.Allocating = .init(arena);
            try wire.writeFailure(&out.writer, .{ .id = id, .code = f.code, .message = f.message, .data = f.data }, .{});
            if (stream.events()) return stream.last(out.written());
            response.status = statusOf(f);
            try response.header("Content-Type", "application/json");
            return response.send(io, out.written());
        },
    };
    var head: Io.Writer.Allocating = .init(arena);
    try wire.beginResult(&head.writer, id, .{});
    if (stream.events()) {
        var held = try stream.out.acquire(io);
        defer held.deinit(io);
        var buffer: [256]u8 = undefined;
        var event: uplink.wire.sse.EventWriter = try .begin(try held.value().begin(io), &buffer, .{ .type = "message" });
        try event.interface.writeAll(head.written());
        try body.write(&event.interface);
        try wire.endResult(&event.interface);
        try event.end();
        return response.end(io);
    }
    try response.header("Content-Type", "application/json");
    try response.setLength(head.written().len + body.len() + 1);
    const w = try response.writer(io);
    try w.writeAll(head.written());
    try body.write(w);
    try wire.endResult(w);
    return response.end(io);
}

/// Whether a request carries the version a 2026-07-28 request carries in
/// its `_meta`.
fn modern(arena: Allocator, req: wire.Request, limits: strand.core.Limits) Allocator.Error!bool {
    const m = parley.meta.read(arena, req.params, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return false,
    };
    return m.version != null;
}

fn idOf(message: wire.Message) ?wire.Id {
    return switch (message) {
        .request => |r| r.id,
        else => null,
    };
}

/// `initialize`: a new session of `principal`'s, named in the answer's
/// `Mcp-Session-Id`.
fn openSession(e: *Endpoint, io: Io, arena: Allocator, response: *Response, req: wire.Request, principal: ?[]const u8) anyerror!void {
    const entry = try e.create(io, principal);
    // Held here until it is answered, whether or not the table holds it too.
    defer entry.release(e.gpa);
    var stream: Stream = .init(io, response);
    const reply = try entry.session.handle(io, arena, req, stream.sink(e));
    if (reply == .result) {
        try e.admit(io, entry);
        try response.header(headers.session_id, &entry.id);
    }
    return e.answer(io, arena, response, &stream, req.id, reply);
}

/// A session of `principal`'s, held by the caller until `release`.
fn create(e: *Endpoint, io: Io, principal: ?[]const u8) (Allocator.Error || Io.RandomSecureError)!*Entry {
    var random: [16]u8 = undefined;
    try io.randomSecure(&random);
    const owner = if (principal) |p| try e.gpa.dupe(u8, p) else null;
    errdefer if (owner) |p| e.gpa.free(p);
    const entry = try e.gpa.create(Entry);
    entry.* = .{ .id = std.fmt.bytesToHex(random, .lower), .session = .init(e.gpa, e.server, e.options.session), .principal = owner, .used = .init(now(io)) };
    entry.session.principal = owner;
    return entry;
}

/// Adds `entry`, which the table then holds too, ending sessions idle too
/// long, and one more when there is no room: the one idle longest, or, where
/// each is in use, the one used longest ago.
fn admit(e: *Endpoint, io: Io, entry: *Entry) (Allocator.Error || Io.Cancelable)!void {
    var held = try e.sessions.acquire(io);
    defer held.deinit(io);
    const sessions = held.value();
    const idle = aegis.units.Duration(.millisecond, i64).fromIoDurationClamped(e.options.session_idle, .down);
    const t = now(io);
    var i: usize = 0;
    while (i < sessions.items.len) {
        const old = sessions.items[i];
        if (!old.inUse() and old.used.load(.monotonic).saturatingDurationTo(t).compare(idle) == .gt) {
            _ = sessions.swapRemove(i);
            e.drop(io, old);
        } else i += 1;
    }
    if (sessions.items.len >= e.options.max_sessions) {
        var oldest: usize = 0;
        var idlest: ?usize = null;
        for (sessions.items, 0..) |x, k| {
            const used = x.used.load(.monotonic);
            if (used.compare(sessions.items[oldest].used.load(.monotonic)) == .lt) oldest = k;
            if (x.inUse()) continue;
            if (idlest == null or used.compare(sessions.items[idlest.?].used.load(.monotonic)) == .lt) idlest = k;
        }
        e.drop(io, sessions.swapRemove(idlest orelse oldest));
    }
    try sessions.append(e.gpa, entry);
    _ = entry.refs.fetchAddWrapping(.fromRaw(1), .acq_rel);
}

/// Ends the session of an entry taken out of the table, and lets go of the
/// table's hold: its stream, if one is open, ends with it.
fn drop(e: *Endpoint, io: Io, entry: *Entry) void {
    entry.session.end(io);
    entry.release(e.gpa);
}

/// Why a request on a session is refused where there is none by its name, or
/// it is another principal's, which is not told apart.
const no_session = "Session not found: initialize again";

/// The session named `id`, held until `release`, where `principal` opened it.
fn lookupFor(e: *Endpoint, io: Io, id: []const u8, principal: ?[]const u8) ?*Entry {
    const entry = e.lookup(io, id) orelse return null;
    if (entry.belongsTo(principal)) return entry;
    entry.release(e.gpa);
    return null;
}

/// The session named `id`, whoever opened it, held until `release`.
fn lookup(e: *Endpoint, io: Io, id: []const u8) ?*Entry {
    var held = e.sessions.acquireUncancelable(io);
    defer held.deinit(io);
    for (held.value().items) |entry| if (std.mem.eql(u8, &entry.id, id)) {
        _ = entry.refs.fetchAddWrapping(.fromRaw(1), .acq_rel);
        entry.used.store(now(io), .monotonic);
        return entry;
    };
    return null;
}

fn now(io: Io) Instant {
    return .fromTimestampClamped(Io.Clock.awake.now(io), .down);
}

/// A message on a session: its requests answered as their revision
/// answers them, its notifications and answers to the server taken.
fn serveSession(e: *Endpoint, io: Io, arena: Allocator, request: *Request, response: *Response, entry: *Entry, message: wire.Message) anyerror!void {
    const session = &entry.session;
    switch (message) {
        .request => |req| {
            if (request.headers.get(headers.protocol_version)) |version| {
                if (!std.mem.eql(u8, version, session.revision(io).text()))
                    return refuse(io, response, .bad_request, req.id, .invalid_request, "MCP-Protocol-Version is not the session's version");
            }
            var stream: Stream = .init(io, response);
            const reply = session.serve(io, arena, req, stream.sink(e)) catch |err| switch (err) {
                // Canceled by its client, or the stream is gone: nothing
                // to answer.
                error.Closed => return unanswered(io, response, &stream),
                // Canceled: nothing is answered, and the connection ends.
                error.Canceled, error.OutOfMemory => |x| return x,
            };
            return e.answer(io, arena, response, &stream, req.id, reply);
        },
        .notification => |n| try notice(io, arena, session, n),
        .result, .failure => session.deliver(io, message),
    }
    response.status = .accepted;
    return response.end(io);
}

/// A notification on a session: its handshake done, or a request canceled,
/// which is all that cancels one (a disconnect does not, in its revisions).
fn notice(io: Io, arena: Allocator, session: *parley.compat.Session, n: wire.Notification) Allocator.Error!void {
    if (std.mem.eql(u8, n.method, "notifications/cancelled")) try session.cancel(io, arena, n.params);
    if (std.mem.eql(u8, n.method, "notifications/initialized")) _ = session.initialized(io);
}

/// Ends the response of a request nothing answers: an event stream that
/// closes with no answer on it.
fn unanswered(io: Io, response: *Response, stream: *Stream) Io.Cancelable!void {
    stream.keepAlive(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        // The client is gone: there is nothing to end.
        error.Closed, error.OutOfMemory => return,
    };
    return guard.endStream(io, response);
}

/// A batch on a session: its notifications and answers taken, its requests
/// answered together, as 2025-03-26 has it: 202 when it holds no request,
/// else one JSON array, or one event stream when something went out before
/// the answers. The answers together are no longer than one message.
/// `initialize` is refused inside one. `pass` is asked for what each of its
/// messages needs before any is answered.
fn serveBatch(e: *Endpoint, io: Io, arena: Allocator, request: *Request, response: *Response, entry: *Entry, pass: *guard.Pass, body: []const u8) anyerror!void {
    if (!entry.belongsTo(pass.principal)) return refuse(io, response, .not_found, null, .invalid_request, no_session);
    const session = &entry.session;
    var fault: wire.Diagnostics = .{};
    const elements = wire.decodeBatch(arena, body, .{ .diagnostics = &fault, .limits = e.server.jsonLimits() }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.Malformed, error.Invalid => return refuse(io, response, .bad_request, fault.id, fault.code, fault.reason),
    };
    // One refused by its bytes is no message, and needs nothing.
    for (elements) |element| if (element.read == .message) {
        if (!try guard.granted(pass, io, arena, response, element.read.message)) return;
    };
    if (request.headers.get(headers.protocol_version)) |version| {
        if (!std.mem.eql(u8, version, session.revision(io).text()))
            return refuse(io, response, .bad_request, null, .invalid_request, "MCP-Protocol-Version is not the session's version");
    }
    var stream: Stream = .init(io, response);
    var batch: Batch = .{
        .endpoint = e,
        .session = session,
        .stream = &stream,
        .turns = .{ .permits = @max(1, e.options.max_in_flight) },
        .held = .init(.{ .answers = .init(e.gpa, e.server) }),
    };
    defer batch.held.teardown().answers.deinit();
    {
        var held = batch.held.acquireUncancelable(io);
        defer held.deinit(io);
        if (!held.value().answers.take(elements))
            return refuse(io, response, .payload_too_large, null, .invalid_request, parley.compat.Answers.too_many);
    }
    {
        var group: Io.Group = .init;
        defer group.cancel(io);
        for (elements) |element| switch (element.read) {
            .refused => |f| batch.refused(io, f.id, f.code, f.reason),
            .message => |message| switch (message) {
                .request => |req| {
                    if (std.mem.eql(u8, req.method, "initialize")) {
                        batch.refused(io, req.id, .invalid_request, "initialize is not sent in a batch");
                        continue;
                    }
                    try batch.turns.wait(io);
                    // No task to spare: answered here, where a cancel the
                    // handler meets is this task's: nothing is answered, and
                    // the connection ends.
                    group.concurrent(io, Batch.run, .{ &batch, io, req }) catch try batch.run(io, req);
                },
                .notification => |n| try notice(io, arena, session, n),
                .result, .failure => session.deliver(io, message),
            },
        };
        try group.await(io);
    }
    var held = batch.held.acquireUncancelable(io);
    defer held.deinit(io);
    if (held.value().lost) return error.OutOfMemory;
    const answers = &held.value().answers;
    if (stream.events()) {
        for (0..answers.count()) |i| try stream.event(answers.at(i));
        return response.end(io);
    }
    const array = answers.array() orelse {
        response.status = .accepted;
        return response.end(io);
    };
    try response.header("Content-Type", "application/json");
    return response.send(io, array);
}

/// A batch being answered.
const Batch = struct {
    endpoint: *Endpoint,
    session: *parley.compat.Session,
    stream: *Stream,
    /// One for each request answered at once.
    turns: Io.Semaphore,
    held: aegis.BlockingGuarded(Held),

    const Held = struct {
        answers: parley.compat.Answers,
        /// An answer there was no memory for: the batch goes unanswered.
        lost: bool = false,
    };

    /// Answers one request in its turn, and gives the turn on. Its memory is
    /// its own (requests run at once, and an arena is one task's), and goes
    /// once its answer is among the others.
    fn run(b: *Batch, io: Io, req: wire.Request) Io.Cancelable!void {
        defer b.turns.post(io);
        var arena: std.heap.ArenaAllocator = .init(b.endpoint.gpa);
        defer arena.deinit();
        const answered: ?parley.Server.Answer = b.serve(io, arena.allocator(), req) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // Nothing is answered for it: its client canceled it, or the
            // stream is gone.
            error.Closed => return,
            error.OutOfMemory => null,
        };
        b.add(io, req.id, answered);
    }

    fn serve(b: *Batch, io: Io, arena: Allocator, req: wire.Request) parley.Server.HandleError!parley.Server.Answer {
        const reply = try b.session.serve(io, arena, req, b.stream.sink(b.endpoint));
        return b.endpoint.server.answerOf(arena, reply);
    }

    fn refused(b: *Batch, io: Io, id: ?wire.Id, code: wire.Code, reason: []const u8) void {
        b.add(io, id, .{ .failure = .{ .code = code, .message = reason } });
    }

    /// One answer among the others; null where there was no memory for it.
    fn add(b: *Batch, io: Io, id: ?wire.Id, answered: ?parley.Server.Answer) void {
        var held = b.held.acquireUncancelable(io);
        defer held.deinit(io);
        const h = held.value();
        const one = answered orelse {
            h.lost = true;
            return;
        };
        h.answers.add(id, one) catch {
            h.lost = true;
        };
    }
};

/// GET: the session's own stream, where its list changes and resource
/// updates go; one at a time.
fn openStream(e: *Endpoint, io: Io, request: *Request, response: *Response, session_id: ?[]const u8, principal: ?[]const u8) anyerror!void {
    const id = session_id orelse {
        try response.header("Allow", "POST, DELETE");
        return refuse(io, response, .method_not_allowed, null, .invalid_request, "GET opens a session's stream: there is no stream without a session");
    };
    const accept = request.headers.get("Accept") orelse "";
    if (std.mem.find(u8, accept, "text/event-stream") == null)
        return refuse(io, response, .not_acceptable, null, .invalid_request, "Accept must list text/event-stream");
    const entry = e.lookupFor(io, id, principal) orelse return refuse(io, response, .not_found, null, .invalid_request, no_session);
    defer entry.done(io, e.gpa);
    if (entry.streaming.swap(.open, .acq_rel) == .open) return refuse(io, response, .conflict, null, .invalid_request, "The session's stream is open already");
    defer entry.streaming.store(.closed, .release);
    var stream: Stream = .init(io, response);
    // The head goes now: the client learns the stream is open.
    stream.keepAlive(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        // The client is gone already, or the stream cannot be begun.
        error.Closed, error.OutOfMemory => return,
    };
    // The stream ends when its client leaves or the server closes; a cancel or a lack of memory is the caller's.
    const streamed = streamWatched(io, request, &entry.session, stream.sink(e));
    const ended = guard.endStream(io, response);
    streamed catch |err| switch (err) {
        // The stream is gone, or could not be held: it has ended.
        error.Closed => {},
        error.Canceled, error.OutOfMemory => |x| return x,
    };
    return ended;
}

const Streamed = union(enum) {
    ended: parley.Server.HandleError!void,
    left: Request.GoneError!bool,
};

/// Runs the session's stream on a task of its own beside a wait for its
/// client to leave, which ends the stream and not the session: the client
/// may open another.
fn streamWatched(io: Io, request: *Request, session: *parley.compat.Session, given: parley.Sink) parley.Server.HandleError!void {
    var end: parley.Sink.End = .{};
    var sink = given;
    sink.end = &end;
    var buffer: [2]Streamed = undefined;
    var select: Io.Select(Streamed) = .init(io, &buffer);
    // Both tasks have ended before the request's memory goes.
    defer select.cancelDiscard();
    select.concurrent(.ended, parley.compat.Session.stream, .{ session, io, sink }) catch
        // No task to spare: run here, where a client gone is noticed at the
        // next comment it does not take.
        return session.stream(io, sink);
    select.concurrent(.left, Request.gone, .{ request, io, .none }) catch {
        const outcome = try select.await();
        return outcome.ended;
    };
    while (true) switch (try select.await()) {
        .ended => |outcome| return outcome,
        // Where the wait could not say, the stream runs on.
        .left => |left| if (left catch false) end.end(io),
    };
}

/// DELETE: the session ends, where `principal` opened it.
fn endSession(e: *Endpoint, io: Io, response: *Response, session_id: ?[]const u8, principal: ?[]const u8) anyerror!void {
    const id = session_id orelse return refuse(io, response, .bad_request, null, .invalid_request, "DELETE ends a session: name it in Mcp-Session-Id");
    const gone = found: {
        var held = e.sessions.acquireUncancelable(io);
        defer held.deinit(io);
        const sessions = held.value();
        for (sessions.items, 0..) |entry, i| if (std.mem.eql(u8, &entry.id, id) and entry.belongsTo(principal)) break :found sessions.swapRemove(i);
        break :found null;
    } orelse return refuse(io, response, .not_found, null, .invalid_request, "Session not found");
    e.drop(io, gone);
    response.status = .no_content;
    return response.end(io);
}

/// The HTTP status a refusal goes with: 400 for what the request lacks or
/// gets wrong at the protocol's level, 404 for a method not served.
fn statusOf(f: parley.Server.Failure) std.http.Status {
    if (f.malformed or f.code == wire.header_mismatch or f.code == wire.missing_required_client_capability or f.code == wire.unsupported_protocol_version) return .bad_request;
    return if (f.code == .method_not_found) .not_found else .ok;
}

/// Why the headers disagree with the body, or null when they agree.
fn mismatch(e: *Endpoint, io: Io, arena: Allocator, request: *const Request, req: wire.Request) (Allocator.Error || Io.Cancelable)!?[]const u8 {
    const limits = e.server.jsonLimits();
    const m = parley.meta.read(arena, req.params, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // The core refuses params that are not what the schema says.
        error.Malformed => return null,
    };
    const version = request.headers.get(headers.protocol_version) orelse return "MCP-Protocol-Version is missing";
    if (m.version) |v| if (!std.mem.eql(u8, v, version)) return "MCP-Protocol-Version does not match _meta's protocol version";
    const method = request.headers.get(headers.method) orelse return "Mcp-Method is missing";
    if (!std.mem.eql(u8, method, req.method)) return "Mcp-Method does not match the body's method";
    const subject: ?[]const u8 = if (std.mem.eql(u8, req.method, "tools/call") or std.mem.eql(u8, req.method, "prompts/get"))
        member(arena, req.params, "name", limits)
    else if (std.mem.eql(u8, req.method, "resources/read"))
        member(arena, req.params, "uri", limits)
    else if (taskMethod(req.method))
        // The tasks extension: a task's requests name it, for routing.
        member(arena, req.params, "taskId", limits)
    else
        null;
    if (subject) |expected| {
        const raw = request.headers.get(headers.name) orelse return "Mcp-Name is missing";
        const given = headers.decode(arena, raw) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return "Mcp-Name holds a value no header holds",
        };
        if (!std.mem.eql(u8, given, expected)) return "Mcp-Name does not match the body";
        if (std.mem.eql(u8, req.method, "tools/call")) return e.paramMismatch(io, arena, request, req, expected);
    }
    return null;
}

/// Why the tool's `Mcp-Param-*` headers disagree with its arguments, or
/// null when they agree (2026-07-28 streamable-http, custom headers).
fn paramMismatch(e: *Endpoint, io: Io, arena: Allocator, request: *const Request, req: wire.Request, tool: []const u8) (Allocator.Error || Io.Cancelable)!?[]const u8 {
    // A cancel is returned: the headers were never compared, so the call
    // cannot go on as if they agreed.
    const params = try e.server.toolHeaders(io, arena, tool) orelse return null;
    const limits = e.server.jsonLimits();
    const arguments = rawMember(req.params, "arguments", limits);
    for (params) |p| {
        const header_name = try std.mem.concat(arena, u8, &.{ headers.param_prefix, p.name });
        const header = request.headers.get(header_name);
        const value = if (arguments) |a| at(a, p.path, limits) else null;
        const present = if (value) |v| !std.mem.eql(u8, v, "null") else false;
        if (!present) continue;
        const raw = header orelse return try arena.print("{s} is missing", .{header_name});
        const given = headers.decode(arena, raw) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return try arena.print("{s} holds a value no header holds", .{header_name}),
        };
        const v = value.?;
        const same = switch (p.kind) {
            .string => if (strand.json.parseLeaky([]const u8, arena, v, .{ .limits = limits })) |text| std.mem.eql(u8, text, given) else |_| false,
            .boolean => std.mem.eql(u8, v, given),
            .integer => headers.sameNumber(v, given),
        };
        if (!same) return try arena.print("{s} does not match the argument", .{header_name});
    }
    return null;
}

/// The value at `path` (property names) in the JSON object `object`.
fn at(object: []const u8, path: []const []const u8, limits: strand.core.Limits) ?[]const u8 {
    var current = object;
    for (path) |step| current = rawMember(current, step, limits) orelse return null;
    return current;
}

fn rawMember(object: ?[]const u8, name: []const u8, limits: strand.core.Limits) ?[]const u8 {
    const bytes = object orelse return null;
    var members: strand.json.Members = undefined;
    members.init(bytes, .{ .limits = limits });
    while (members.next() catch return null) |m| if (m.is(name)) return m.value;
    return null;
}

/// `tasks/get`, `tasks/update` and `tasks/cancel`, the methods that name a
/// task (the tasks extension, Streamable HTTP routing headers).
fn taskMethod(method: []const u8) bool {
    for ([_][]const u8{ "tasks/get", "tasks/update", "tasks/cancel" }) |m| if (std.mem.eql(u8, method, m)) return true;
    return false;
}

/// A string member of `params`, or null.
fn member(arena: Allocator, params: ?[]const u8, name: []const u8, limits: strand.core.Limits) ?[]const u8 {
    const bytes = params orelse return null;
    var members: strand.json.Members = undefined;
    members.init(bytes, .{ .limits = limits });
    while (members.next() catch return null) |m| if (m.is(name)) {
        return strand.json.parseLeaky([]const u8, arena, m.value, .{ .limits = limits }) catch null;
    };
    return null;
}

/// Whether `Accept` lists both types an answer may be (or a wildcard that
/// covers them).
fn accepts(accept: ?[]const u8) bool {
    const value = accept orelse return false;
    var json = false;
    var events = false;
    var it = std.mem.tokenizeScalar(u8, value, ',');
    while (it.next()) |part| {
        const media = std.mem.trim(u8, part[0 .. std.mem.findScalar(u8, part, ';') orelse part.len], " \t");
        if (std.mem.eql(u8, media, "*/*")) return true;
        if (std.ascii.eqlIgnoreCase(media, "application/json") or std.ascii.eqlIgnoreCase(media, "application/*")) json = true;
        if (std.ascii.eqlIgnoreCase(media, "text/event-stream") or std.ascii.eqlIgnoreCase(media, "text/*")) events = true;
    }
    return json and events;
}

/// A response that becomes an event stream at the first notification.
const Stream = struct {
    io: Io,
    /// One event at a time: a batch's requests write to one stream.
    out: aegis.BlockingGuarded(Out),
    target: parley.Sink.Target = .{ .sendFn = send, .keepAliveFn = keepAliveFn },

    const Out = struct {
        response: *Response,
        /// Whether the response is an event stream: something went out
        /// before the answer.
        events: bool = false,

        fn begin(o: *Out, io: Io) Response.Error!*Io.Writer {
            if (!o.events) {
                o.events = true;
                try o.response.header("Content-Type", "text/event-stream");
                try o.response.header("Cache-Control", "no-cache");
                try o.response.header("X-Accel-Buffering", "no");
            }
            return o.response.writer(io);
        }
    };

    fn init(io: Io, response: *Response) Stream {
        return .{ .io = io, .out = .init(.{ .response = response }) };
    }

    /// Whether the response became an event stream.
    fn events(s: *Stream) bool {
        var held = s.out.acquireUncancelable(s.io);
        defer held.deinit(s.io);
        return held.value().events;
    }

    fn event(s: *Stream, message: []const u8) Response.Error!void {
        var held = try s.out.acquire(s.io);
        defer held.deinit(s.io);
        const o = held.value();
        // The body writer says `WriteFailed` alone: the response knows why.
        uplink.wire.sse.writeEvent(try o.begin(s.io), .{ .type = "message", .data = message }) catch return o.response.failure();
        try o.response.flush(s.io);
    }

    /// The stream's last event, and its end.
    fn last(s: *Stream, message: []const u8) anyerror!void {
        var held = s.out.acquireUncancelable(s.io);
        defer held.deinit(s.io);
        const o = held.value();
        try uplink.wire.sse.writeEvent(try o.begin(s.io), .{ .type = "message", .data = message });
        return o.response.end(s.io);
    }

    fn sink(s: *Stream, e: *const Endpoint) parley.Sink {
        return .{ .target = &s.target, .keep_alive = e.options.keep_alive };
    }

    fn keepAlive(s: *Stream, io: Io) parley.Sink.SendError!void {
        return keepAliveFn(&s.target, io);
    }

    fn send(t: *parley.Sink.Target, io: Io, message: []const u8) parley.Sink.SendError!void {
        _ = io;
        const s: *Stream = @alignCast(@fieldParentPtr("target", t));
        s.event(message) catch |err| return sendError(err);
    }

    fn keepAliveFn(t: *parley.Sink.Target, io: Io) parley.Sink.SendError!void {
        _ = io;
        const s: *Stream = @alignCast(@fieldParentPtr("target", t));
        var held = s.out.acquire(s.io) catch return error.Canceled;
        defer held.deinit(s.io);
        const o = held.value();
        const w = o.begin(s.io) catch |err| return sendError(err);
        w.writeAll(":\n\n") catch return switch (o.response.failure()) {
            error.Canceled => error.Canceled,
            error.WriteFailed => error.Closed,
        };
        o.response.flush(s.io) catch |err| return sendError(err);
    }

    /// Why a message or a comment did not go out, by what it means to who sent it: anything but
    /// the task's cancel and a lack of memory is the stream's end.
    fn sendError(err: Response.Error) parley.Sink.SendError {
        return switch (err) {
            error.Canceled => error.Canceled,
            error.OutOfMemory => error.OutOfMemory,
            else => error.Closed,
        };
    }
};

test "a quiet stream's comment that finds no memory is OutOfMemory, not the stream's end" {
    const testing = std.testing;
    const io = testing.io;
    const Starved = struct {
        handler: uplink.server.Handler = .{ .handleFn = starve },
        /// The server's memory, refused while the comment is written.
        memory: testing.FailingAllocator = .init(testing.allocator, .{}),
        said: ?parley.Sink.SendError = null,

        fn starve(h: *uplink.server.Handler, task_io: Io, _: *Request, response: *Response) anyerror!void {
            const starved: *@This() = @alignCast(@fieldParentPtr("handler", h));
            var stream: Stream = .init(task_io, response);
            starved.memory.fail_index = starved.memory.alloc_index;
            const written = stream.keepAlive(task_io);
            starved.memory.fail_index = std.math.maxInt(usize);
            written catch |err| {
                starved.said = err;
                return err;
            };
        }
    };
    var starved: Starved = .{};
    var server: uplink.Server = .init(starved.memory.allocator(), &starved.handler, .{});
    defer server.deinit(io);
    var listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    var serving = try io.concurrent(uplink.Server.serve, .{ &server, io, &listener });
    var client: uplink.Client = .init(testing.allocator, .{});
    {
        defer {
            client.deinit(io);
            server.shutdown(io);
            // serve ends with the shutdown; its result is not what the test checks
            serving.await(io) catch {};
        }
        var url_buffer: [64]u8 = undefined;
        const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/", .{listener.socket.address.getPort()});
        var got = try client.send(io, .{ .method = .get, .url = url });
        defer got.deinit(io);
        try testing.expectEqual(std.http.Status.internal_server_error, got.status);
    }
    try testing.expectEqual(@as(?parley.Sink.SendError, error.OutOfMemory), starved.said);
}
