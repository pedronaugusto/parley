//! The HTTP+SSE transport of 2024-11-05, server side: deprecated since
//! 2025-03-26, served for the clients that speak only it. Mount it beside
//! `Endpoint`, at a path of its own.
//!
//! A GET opens a session and its event stream, whose first event,
//! `endpoint`, names where the client POSTs (this path, its session named
//! in `?sessionId=`). Each POST carries one message, or a batch, and is
//! answered 202 at once; what answers it goes out on the stream, as does
//! everything else the server sends the session. The session ends with its
//! stream: the client leaving, or the server stopping.
//!
//! A session is stdio's `Connection`, its lines events and the client's
//! lines POSTs: one way of taking a client's messages, whichever transport
//! carries them. It is the session layer's (`parley.compat`), as stdio's
//! is: an `initialize` opens it, at any revision the session layer serves.
const SseEndpoint = @This();

const std = @import("std");
const parley = @import("parley");
const uplink = @import("uplink");
const aegis = @import("aegis");
const guard = @import("guard.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Request = uplink.server.Request;
const Response = uplink.server.Response;
const wire = parley.wire;
const sse = uplink.wire.sse;
const refuse = guard.refuse;

gpa: Allocator,
server: *parley.Server,
options: Options,
/// Private: the endpoint as an uplink handler (`handler`), which finds the
/// endpoint by `@fieldParentPtr`.
handling: uplink.server.Handler = .{ .handleFn = handled },
/// Private: the open sessions; `refs` counts who holds each.
sessions: aegis.BlockingGuarded(std.ArrayList(*Session)) = .init(.empty),

pub const Options = struct {
    /// As `Endpoint.Options.loopback`.
    loopback: bool = true,
    /// As `Endpoint.Options.hosts`.
    hosts: []const []const u8 = &.{},
    /// As `Endpoint.Options.origins`.
    origins: []const []const u8 = &.{},
    /// How often a quiet stream is kept open with a comment, and how soon
    /// a client gone from one is noticed.
    keep_alive: parley.Server.Duration = .literal("15s"),
    /// As `Endpoint.Options.access`: the GET is held to it, and each message
    /// POSTed. Outlives the endpoint.
    access: ?*guard.Access = null,
    /// Sessions open at once: a GET past it is refused (503), as each holds
    /// a stream.
    max_sessions: u32 = 1024,
    /// Each session's in-flight bound, and the session layer's options.
    connection: parley.stdio.Options = .{},
};

/// The query parameter a POST names its session in.
pub const session_parameter = "sessionId";

pub fn init(gpa: Allocator, server: *parley.Server, options: Options) SseEndpoint {
    return .{ .gpa = gpa, .server = server, .options = options };
}

/// The server the endpoint is mounted on has stopped, and with it every
/// stream: no session is left.
pub fn deinit(e: *SseEndpoint) void {
    const sessions = e.sessions.teardown();
    aegis.assert.invariant(sessions.items.len == 0, "sessions.items.len == 0");
    sessions.deinit(e.gpa);
}

/// The endpoint as an uplink handler, for as long as the endpoint stays where
/// it is.
pub fn handler(e: *SseEndpoint) *uplink.server.Handler {
    return &e.handling;
}

fn handled(h: *uplink.server.Handler, io: Io, request: *Request, response: *Response) anyerror!void {
    const e: *SseEndpoint = @alignCast(@fieldParentPtr("handling", h));
    return e.handle(io, request, response);
}

/// One session: its stream's response, the connection that answers it,
/// and who holds it. Freed by the last `release`.
const Holders = aegis.units.Count(enum { holders }, u32);

const Session = struct {
    id: [32]u8,
    io: Io,
    response: *Response,
    connection: parley.stdio.Connection,
    /// Who opened it, on the endpoint's allocator: the connection's
    /// principal, and the only one whose POSTs it takes.
    principal: ?[]const u8 = null,
    /// Private: who holds it: its stream, and each POST finding it.
    refs: aegis.Atomic(Holders) = .init(.fromRaw(1)),
    /// Set once the stream's first event, which names the session, is
    /// written: the response is the GET's alone until then, and a POST
    /// waits for it before anything answers on the stream.
    opened: aegis.Signal(void) = .{},
    /// The event being written, between `begin` and `end`.
    event: sse.EventWriter = undefined,
    buffer: [256]u8 = undefined,
    /// The connection's messages, an event each.
    out: parley.stdio.Out = .{ .beginFn = begin, .endFn = end, .keepAliveFn = keepAlive },

    /// Lets the POSTs waiting through: the endpoint event is written, or
    /// the stream ended first. Its stream's task alone calls it, once.
    fn open(s: *Session, io: Io) void {
        aegis.assert.invariant(s.opened.set(io, {}), "a session is opened once, by its stream");
    }

    fn begin(o: *parley.stdio.Out) parley.stdio.Out.Error!aegis.io.WriteEnd {
        const s: *Session = @alignCast(@fieldParentPtr("out", o));
        const w = s.response.writer(s.io) catch |err| return failed(err);
        s.event = sse.EventWriter.begin(w, &s.buffer, .{ .type = "message" }) catch return s.response.failure();
        return .init(&s.event.interface, s, cause);
    }

    /// Why a write to the event failed: the response's.
    fn cause(context: *const anyopaque) ?anyerror {
        const s: *const Session = @ptrCast(@alignCast(context)); // safe: begin passes its Session
        return s.response.failure();
    }

    fn end(o: *parley.stdio.Out) parley.stdio.Out.Error!void {
        const s: *Session = @alignCast(@fieldParentPtr("out", o));
        s.event.end() catch return s.response.failure();
        s.response.flush(s.io) catch |err| return failed(err);
    }

    fn keepAlive(o: *parley.stdio.Out) parley.stdio.Out.Error!void {
        const s: *Session = @alignCast(@fieldParentPtr("out", o));
        const w = s.response.writer(s.io) catch |err| return failed(err);
        w.writeAll(":\n\n") catch return s.response.failure();
        s.response.flush(s.io) catch |err| return failed(err);
    }

    /// A response's refusal: its cancel, or a stream that cannot be written.
    fn failed(err: Response.Error) parley.stdio.Out.Error {
        return if (err == error.Canceled) error.Canceled else error.WriteFailed;
    }
};

fn served(e: *const SseEndpoint) guard.Served {
    return .{ .loopback = e.options.loopback, .hosts = e.options.hosts, .origins = e.options.origins };
}

fn handle(e: *SseEndpoint, io: Io, request: *Request, response: *Response) anyerror!void {
    var arena_state: std.heap.ArenaAllocator = .init(e.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (!guard.served(e.served(), request))
        return refuse(io, response, .forbidden, null, .invalid_request, guard.not_served);
    if (std.mem.eql(u8, request.method.name, "GET")) {
        const admitted = try guard.checkAccess(e.options.access, io, arena, request, response, null) orelse return;
        const accept = request.headers.get("Accept") orelse "";
        if (std.mem.find(u8, accept, "text/event-stream") == null and std.mem.find(u8, accept, "*/*") == null)
            return refuse(io, response, .not_acceptable, null, .invalid_request, "Accept must list text/event-stream");
        return e.open(io, request, response, admitted.principal);
    }
    if (std.mem.eql(u8, request.method.name, "POST")) return e.post(io, arena, request, response);
    try response.header("Allow", "GET, POST");
    return refuse(io, response, .method_not_allowed, null, .invalid_request, "The HTTP+SSE endpoint takes GET for a session's stream and POST for its messages");
}

/// GET: a session of `principal`'s, whose stream this response is until the
/// client leaves.
fn open(e: *SseEndpoint, io: Io, request: *Request, response: *Response, principal: ?[]const u8) anyerror!void {
    const session = try e.gpa.create(Session);
    var random: [16]u8 = undefined;
    io.randomSecure(&random) catch |err| {
        e.gpa.destroy(session);
        return err;
    };
    session.* = .{ .id = std.fmt.bytesToHex(random, .lower), .io = io, .response = response, .connection = undefined };
    session.connection = .init(e.gpa, e.server, &session.out, e.options.connection);
    if (principal) |p| session.principal = e.gpa.dupe(u8, p) catch |err| {
        e.destroy(session);
        return err;
    };
    session.connection.principal = session.principal;
    const held = e.admit(io, session) catch |err| {
        e.destroy(session);
        return err;
    };
    if (!held) {
        e.destroy(session);
        return refuse(io, response, .service_unavailable, null, .internal_error, "The server holds as many sessions as it takes");
    }
    // Last, the response ends: the connection, which writes to it, has
    // stopped first, and a POST still holding the session finds it ended.
    const streamed = e.serveStream(io, request, response, session);
    const ended = guard.endStream(io, response);
    try streamed;
    return ended;
}

/// The session's stream, until its client leaves or the server stops;
/// then the session is let go.
fn serveStream(e: *SseEndpoint, io: Io, request: *Request, response: *Response, session: *Session) anyerror!void {
    defer e.release(session);
    defer {
        e.forget(io, session);
        session.connection.deinit(io);
    }
    // Opened once the endpoint event is written, or where the stream ends
    // before it: a POST waiting then finds the session ended.
    const announced = announce(io, request, response, session);
    session.open(io);
    if (!try announced) return;
    // The stream is open until the client leaves or the server stops; a
    // quiet one is kept open with a comment.
    const keep_alive = e.options.keep_alive.toIoDuration();
    while (true) {
        const left = request.gone(io, .{ .duration = .{ .raw = keep_alive, .clock = .awake } }) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.BodyUnread => break,
        };
        if (left) break;
        session.connection.keepAlive(io) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.WriteFailed => break,
        };
    }
}

/// The stream's headers and its endpoint event: false where the endpoint
/// was refused instead.
fn announce(io: Io, request: *Request, response: *Response, session: *Session) anyerror!bool {
    try response.header("Content-Type", "text/event-stream");
    try response.header("Cache-Control", "no-cache");
    try response.header("X-Accel-Buffering", "no");
    var endpoint_buffer: [512]u8 = undefined;
    const endpoint = std.mem.print(&endpoint_buffer, "{s}?{s}={s}", .{ request.path, session_parameter, &session.id }) catch {
        try refuse(io, response, .uri_too_long, null, .invalid_request, "The endpoint's path is longer than its stream names");
        return false;
    };
    // Nothing else writes yet: a POST names the session only once the
    // client has this event, which it may have before the flush returns,
    // so a POST waits for `opened`.
    try sse.writeEvent(try response.writer(io), .{ .type = "endpoint", .data = endpoint });
    try response.flush(io);
    return true;
}

/// Why a POST naming no session of its sender's is refused.
const no_session = "Session not found: open a stream again";

/// POST: a message for the session it names, answered on its stream.
fn post(e: *SseEndpoint, io: Io, arena: Allocator, request: *Request, response: *Response) anyerror!void {
    const id = sessionOf(request.query) orelse
        return refuse(io, response, .bad_request, null, .invalid_request, "A POST names its session: the endpoint event's sessionId");
    if (!guard.isJson(request.headers.get("Content-Type")))
        return refuse(io, response, .unsupported_media_type, null, .invalid_request, "The body is application/json");
    const session = e.lookup(io, id) orelse
        return refuse(io, response, .not_found, null, .invalid_request, no_session);
    defer e.release(session);
    // The server's message limit bounds the body, read onto `gpa`: the
    // connection keeps it while it is answered.
    const body = request.collect(e.gpa, io, .limited(e.server.options.limits.message.raw())) catch |err| switch (err) {
        error.StreamTooLong, error.BodyTooLarge => return refuse(io, response, .payload_too_large, null, .invalid_request, "The message is longer than the server reads"),
        else => return err,
    };
    {
        // This request's until the connection takes it, whatever stops it
        // before: a refusal that cannot be written among them.
        errdefer e.gpa.free(body);
        if (e.options.access != null) {
            if (!try e.admitsBody(io, arena, request, response, session, body)) {
                e.gpa.free(body);
                return;
            }
        }
        _ = try session.opened.wait(io);
    }
    session.connection.take(io, body) catch |err| switch (err) {
        error.Ended => return refuse(io, response, .not_found, null, .invalid_request, "Session not found: its stream has ended"),
        // The stream broke: the session ends with its GET.
        error.WriteFailed, error.ReadFailed => return refuse(io, response, .not_found, null, .invalid_request, "Session not found: its stream has ended"),
        error.Canceled, error.OutOfMemory, error.ConcurrencyUnavailable => |x| return x,
    };
    response.status = .accepted;
    return response.end(io);
}

/// Whether each message `body` holds passes the endpoint's access, from the
/// principal who opened `session`; a refusal is written. A body that does
/// not decode is held to the access as a request without a message, and is
/// then the connection's to refuse, on the stream, as any other.
fn admitsBody(e: *SseEndpoint, io: Io, arena: Allocator, request: *const Request, response: *Response, session: *const Session, body: []const u8) anyerror!bool {
    const limits = e.server.jsonLimits();
    if (wire.isBatch(body)) {
        const elements = wire.decodeBatch(arena, body, .{ .limits = limits }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            error.Malformed, error.Invalid => return e.admits(io, arena, request, response, session, null),
        };
        var checked = false;
        for (elements) |element| if (element.read == .message) {
            if (!try e.admits(io, arena, request, response, session, element.read.message)) return false;
            checked = true;
        };
        return checked or try e.admits(io, arena, request, response, session, null);
    }
    const message = wire.decode(arena, body, .{ .limits = limits }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.Malformed, error.Invalid => return e.admits(io, arena, request, response, session, null),
    };
    return e.admits(io, arena, request, response, session, message);
}

/// Whether `request`, holding `message`, passes the endpoint's access, from
/// the principal who opened `session`; a refusal is written.
fn admits(e: *SseEndpoint, io: Io, arena: Allocator, request: *const Request, response: *Response, session: *const Session, message: ?wire.Message) anyerror!bool {
    const sender = try guard.checkAccess(e.options.access, io, arena, request, response, message) orelse return false;
    if (guard.samePrincipal(session.principal, sender.principal)) return true;
    // Another's session is not told apart from none.
    try refuse(io, response, .not_found, null, .invalid_request, no_session);
    return false;
}

/// The session a query names.
fn sessionOf(query: ?[]const u8) ?[]const u8 {
    var pairs: uplink.wire.form.Iterator = .init(query orelse return null);
    while (pairs.next()) |pair| if (std.mem.eql(u8, pair.name, session_parameter)) return pair.value;
    return null;
}

/// Adds `session`, unless the endpoint holds as many as it takes.
fn admit(e: *SseEndpoint, io: Io, session: *Session) (Io.Cancelable || Allocator.Error)!bool {
    var held = try e.sessions.acquire(io);
    defer held.deinit(io);
    const sessions = held.value();
    if (sessions.items.len >= e.options.max_sessions) return false;
    try sessions.append(e.gpa, session);
    return true;
}

/// Takes `session` out of the open ones: no POST finds it again.
fn forget(e: *SseEndpoint, io: Io, session: *Session) void {
    var held = e.sessions.acquireUncancelable(io);
    defer held.deinit(io);
    const sessions = held.value();
    for (sessions.items, 0..) |s, i| if (s == session) {
        _ = sessions.swapRemove(i);
        return;
    };
}

/// The session named `id`, held until `release`.
fn lookup(e: *SseEndpoint, io: Io, id: []const u8) ?*Session {
    var held = e.sessions.acquireUncancelable(io);
    defer held.deinit(io);
    for (held.value().items) |s| if (std.mem.eql(u8, &s.id, id)) {
        _ = s.refs.fetchAddWrapping(.fromRaw(1), .acq_rel);
        return s;
    };
    return null;
}

fn release(e: *SseEndpoint, session: *Session) void {
    if (session.refs.fetchSubWrapping(.fromRaw(1), .acq_rel).eql(.fromRaw(1))) e.destroy(session);
}

/// Frees a session no one holds, its connection stopped or never used.
fn destroy(e: *SseEndpoint, session: *Session) void {
    if (session.principal) |p| e.gpa.free(p);
    e.gpa.destroy(session);
}
