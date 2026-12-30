//! The client: requests built and answered the way the server speaks.
//!
//! `connect` learns which era the server is in: a 2026-07-28 server answers
//! `server/discover` (or names the versions it speaks), and every request
//! then carries the version, the client's identity and capabilities in its
//! `_meta`; any other answer means a session server, which is opened with
//! `initialize`. A tool call, a prompt or a read that comes back asking for
//! input (2026-07-28) is answered by the application's handlers and retried
//! with the answers and the server's state as they came; a session server
//! asks the same through its own requests, which the transport hands to the
//! same handlers.
//!
//! What a server says unasked comes in one way: a transport hands it to the
//! request it is of (`Exchange.inbound`) or to the client (`Client.hear`),
//! and from there it reaches a call's `Progress`, a `Subscription`, the
//! answers kept (`Options.cache`) and the program's `Notices`.
const Client = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("types.zig");
const wire = @import("wire.zig");
const meta = @import("meta.zig");
const notice = @import("notice.zig");
const around = @import("around.zig");
const subscriptions = @import("subscriptions.zig");
const Cache = @import("Cache.zig");
const Subscription = @import("Subscription.zig");
const Validator = @import("Validator.zig");
const Revision = @import("revision.zig").Revision;

const tasks_extension = "io.modelcontextprotocol/tasks";

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Raw = strand.json.Raw;
const log = std.log.scoped(.parley);

gpa: Allocator,
options: Options,
transport: *Transport,
/// Private: what `connect` learned, kept for the client's life.
arena: std.heap.ArenaAllocator,
era: Era = .unknown,
/// The version requests are in.
revision: Revision = Revision.latest,
/// The server's capabilities, as it gave them.
server_capabilities: ?[]const u8 = null,
server_info: ?types.Implementation = null,
instructions: ?[]const u8 = null,
next_id: aegis.Atomic(Requests) = .init(.fromRaw(1)),
/// Private: whether the server takes what it is sent (`told`, `untold`).
hearing: aegis.Atomic(Hearing) = .init(.told),
/// Private: the output schema of each tool `tools/list` named, compiled
/// (`Options.validator`), by the tool's name.
outputs: aegis.BlockingGuarded(Outputs) = .init(.empty),
/// Private: the server's answer to `server/discover`, for `known`.
discovery: ?[]const u8 = null,
/// Private: a session's subscriptions, which its notifications mark.
hub: subscriptions.Hub = .{},
/// Private: the turn to change what the session's server watches: a
/// resource let go by one subscription is not one another has just asked for.
watching: Io.Semaphore = .{ .permits = 1 },
/// Private: the answers kept, where `Options.cache` asks for it.
cache: ?Cache,

const Outputs = std.StringHashMapUnmanaged(Output);

/// A listed tool's output schema, compiled, or why it did not compile.
const Output = union(enum) {
    compiled: Validator.Compiled,
    refused: Validator.Failure,
};

/// The requests the client has sent, which number the next: one at a time,
/// it never reaches 2^63.
const Requests = aegis.units.Count(enum { requests }, i64);

/// `untold`: the server could not be told something no caller hears of, and
/// has taken nothing since.
const Hearing = enum(u8) { told, untold };

/// Which era the server is in, once `connect` has asked.
pub const Era = enum { unknown, modern, session };

pub const Options = struct {
    info: types.Implementation,
    /// What the client answers when a server asks for input. A capability
    /// is declared only for a handler given. Outlives the client; null:
    /// none.
    handlers: ?*Handlers = null,
    /// What hears the server's log lines and the notifications of its own.
    /// Outlives the client; null: they are passed over.
    notices: ?*Notices = null,
    /// The least of the server's log lines to send: carried by every request
    /// (2026-07-28), or set for the session as it opens, where its server
    /// logs. Null: none is asked for, and a session's server sends as it
    /// likes.
    log_level: ?types.LoggingLevel = null,
    /// What goes around each call the program makes, the first outermost
    /// (`Middleware`). Outlives the client.
    middleware: []const *Middleware.Step = &.{},
    /// Keep the answers a 2026-07-28 server says are fresh for a while, and
    /// give them again until they are not. A call with a `CallOptions.meta`
    /// that is more than a trace context asks the server. Null: every call
    /// does.
    cache: ?Cache.Limits = null,
    /// The extensions the program declares, beside the tasks one (`tasks`).
    /// Outlives the client.
    extensions: []const types.Extension = &.{},
    /// How long a request may take before it is canceled.
    timeout: Io.Duration = .fromSeconds(60),
    /// Rounds of input one request may ask for.
    max_rounds: u8 = 8,
    /// The revisions the client speaks, newest first. Without 2026-07-28
    /// it opens a session at once; without the session revisions it speaks
    /// to 2026-07-28 servers alone. A session server that answers
    /// `initialize` with 2025-03-26 or 2024-11-05 is served at it: a batch
    /// from it is taken, and the client sends none of its own.
    revisions: []const Revision = &.{ .@"2026-07-28", .@"2025-11-25", .@"2025-06-18", .@"2025-03-26", .@"2024-11-05" },
    /// How long `server/discover` waits before the server is taken for a
    /// session server that stays silent before `initialize` (stdio).
    probe_timeout: Io.Duration = .fromSeconds(5),
    /// Declare the tasks extension (2026-07-28): a tool call the server
    /// runs as a task is polled to its end, its input given as it asks,
    /// and answers as if it had been answered at once.
    tasks: bool = true,
    /// What checks a tool call's `structuredContent` against the
    /// `outputSchema` `tools/list` gave for the tool (MCP: a client SHOULD):
    /// `&parley.validation.json_schema`, every `format` asserted; a
    /// `pattern` it cannot run in linear time is left unchecked and named in
    /// the outcome (`ToolOutcome.unchecked`). A tool never listed is not
    /// checked. Outlives the client. No default: every client states its
    /// choice. Null gives up the check MCP asks a client for: a server's
    /// structured content is handed on as it came, whatever its tool's
    /// output schema says.
    validator: ?*const Validator,
    limits: Limits = .{},
};

pub const Limits = struct {
    /// The longest message, either way: what the transport reads of the
    /// server (a longer one is passed over unread), and what every read of
    /// a message and of a value within it allows (`wire.limitsFor`).
    message: aegis.units.Bytes(u32) = wire.default_message,
    /// The pages one walk of a list reads (`listAll`), those of a walk begun
    /// again counted.
    pages: u32 = 1000,
    /// The bytes those pages may come to.
    listing: aegis.units.Bytes(u32) = .literal("64MiB"),
};

/// What hears what a server says that belongs to no call. Each is called on
/// a task that reads the server, which reads nothing more until it returns:
/// it takes what it needs and returns soon, and sends the server no request.
/// Over stdio that is one task. Over HTTP each request's answer is read on
/// the task that makes the request, so several may call at once.
/// What it is given is good until it returns. Their owner
/// embeds them and recovers itself with `@fieldParentPtr`.
pub const Notices = struct {
    /// A line of the server's log (`Options.log_level`).
    log: ?*const fn (n: *Notices, io: Io, line: notice.Log) void = null,
    /// A notification MCP does not name, or one that it names for no part of
    /// parley: its method, and its params as JSON.
    other: ?*const fn (n: *Notices, io: Io, method: []const u8, params: ?[]const u8) void = null,
};

/// What hears how far a call is. It is called on the task that makes the
/// call, while it waits, with the newest there is: reports that come faster
/// than it returns are passed over, and so is one no further than the one
/// before. Its owner embeds it and recovers itself with `@fieldParentPtr`.
pub const Progress = struct {
    reportFn: *const fn (p: *Progress, io: Io, report: notice.Report) void,
};

/// How far a call is: `progress` of `total`, and what the server says of it.
pub const Report = notice.Report;
pub const Log = notice.Log;

/// What one call carries besides its method and params.
pub const CallOptions = struct {
    /// Where the details of a failure go.
    diagnostics: ?*Diagnostics = null,
    /// How long each request of the call may take, in place of
    /// `Options.timeout`.
    timeout: ?Io.Duration = null,
    /// Members for the `_meta` of the call's requests, one JSON object: a
    /// trace context (`traceparent`), an extension's own. A name whose
    /// meaning there is the protocol's is refused, `Protocol`.
    meta: ?Raw = null,
    /// Asks the server how far the call is, and hears it.
    progress: ?*Progress = null,
};

/// A call as the client's middleware sees it: what it is, before the client
/// adds what every request carries.
pub const Asked = struct {
    method: []const u8,
    /// One JSON object, without `_meta`.
    params: []const u8,
    options: CallOptions,
};

/// What goes around a call: every one a program makes passes, once, with the
/// rounds of input and the polls of a task it takes inside, and the answers
/// kept (`Options.cache`) behind it. It gives the result, as JSON on the
/// call's arena. What opens the connection and what holds a subscription
/// pass none.
pub const Middleware = around.Around(Asked, CallError![]const u8);

/// strand's limits for every read and write of a message and of the values
/// within it: those of `options.limits.message`.
pub fn jsonLimits(c: *const Client) strand.core.Limits {
    return wire.limitsFor(c.options.limits.message);
}

/// The application's answers to a server's requests for input. Each takes
/// the request's params as JSON and returns its answer, on a task that holds
/// up none of the client's other requests; a server that asks several things
/// at once calls them at once. Their owner embeds them and recovers itself
/// with `@fieldParentPtr`.
pub const Handlers = struct {
    /// A form to fill in.
    elicit: ?*const fn (h: *Handlers, io: Io, arena: Allocator, params: []const u8) HandlerError!types.ElicitResult = null,
    /// A URL for the user to open: its params have `message` and `url`. The
    /// user is shown the whole URL and asked before it is opened, and the
    /// answer says what they chose, not that they are done there.
    elicit_url: ?*const fn (h: *Handlers, io: Io, arena: Allocator, params: []const u8) HandlerError!types.ElicitResult = null,
    sample: ?*const fn (h: *Handlers, io: Io, arena: Allocator, params: []const u8) HandlerError!types.CreateMessageResult = null,
    roots: ?*const fn (h: *Handlers, io: Io, arena: Allocator) HandlerError!types.ListRootsResult = null,
};

/// `Refused`: the application will not give what was asked.
pub const HandlerError = error{ Refused, Canceled, OutOfMemory };

/// How a request reaches the server and its answer comes back: stdio's
/// lines, Streamable HTTP's posts. A transport hands every message that
/// arrives for a request before its answer (a notification, the server's
/// own request in a session) to `Exchange.inbound`, and a notification that
/// arrives for none to `Client.hear`; it calls `Client.disconnected` when the
/// stream those arrive on ends. A transport embeds one and finds itself from
/// it by `@fieldParentPtr`.
pub const Transport = struct {
    vtable: *const VTable,

    pub const VTable = struct {
        /// Sends `exchange.message` and returns the answer, one JSON-RPC
        /// message, on `arena`.
        request: *const fn (t: *Transport, io: Io, arena: Allocator, exchange: *Exchange) RequestError![]const u8,
        /// Sends a notification of `client`'s, whole within `timeout`: a
        /// server that does not take it by then is `TimedOut`. It is in
        /// `client.revision`, as the client's requests are.
        notify: *const fn (t: *Transport, io: Io, client: *Client, message: []const u8, timeout: Io.Timeout) RequestError!void,
        /// The session was opened (`initialize` answered at
        /// `client.revision`): a transport with a stream of the session's
        /// own (an HTTP GET) opens it, for the server's requests and
        /// notifications that belong to no request. `ConcurrencyUnavailable`
        /// when the `Io` gives no task to read it on: `connect` returns it,
        /// where a session without it would miss what the server sends.
        opened: *const fn (t: *Transport, io: Io, client: *Client) Io.ConcurrentError!void,
        /// Waits, at most `timeout`, until the stream `opened` started is
        /// answered (open, or refused): what the server sends on it once
        /// the client's next request is in then has a stream to go to. A
        /// server keeps nothing it sends before (the SDKs drop it), so a
        /// request whose handler asks the client something would wait for an
        /// answer that never comes. Null: no stream to wait for.
        established: ?*const fn (t: *Transport, io: Io, timeout: Io.Timeout) Io.Cancelable!void = null,
        /// A `tools/list` answer, as the application should see it: a
        /// transport that mirrors arguments into headers learns the tools'
        /// marks, and leaves out a tool whose marks it cannot honour.
        /// `fresh`: the first page of a listing, which stands in place of
        /// all an earlier one said.
        listed: ?*const fn (t: *Transport, io: Io, client: *const Client, arena: Allocator, result: []const u8, fresh: bool) Allocator.Error![]const u8 = null,
    };

    pub fn request(t: *Transport, io: Io, arena: Allocator, exchange: *Exchange) RequestError![]const u8 {
        const answer = try t.vtable.request(t, io, arena, exchange);
        exchange.client.told();
        return answer;
    }

    pub fn notify(t: *Transport, io: Io, client: *Client, message: []const u8, timeout: Io.Timeout) RequestError!void {
        try t.vtable.notify(t, io, client, message, timeout);
        client.told();
    }
};

/// `Refused`: the server answered at the transport's level with an error
/// that is not a JSON-RPC answer (an HTTP status with no message), which
/// `status` names. `Unauthorized`: the server refused the request's
/// credentials, and no better ones could be had (HTTP: a 401 or 403 the
/// transport's authorization could not answer, or a proxy's). `Closed`: the
/// connection is gone. `TimedOut`: no answer within the request's time.
/// `ConcurrencyUnavailable`: the `Io` has no task to keep the request's
/// bounds, and nothing was sent. `Unreachable`: the server was not reached:
/// its name has no address, or every connection to it was refused.
/// `HandshakeFailed`: the secure channel was not set up (HTTP: the TLS
/// handshake, or the client certificate, refused). `Protocol`: the server's
/// answer is not what the protocol, or the transport's policy, takes (HTTP:
/// a response that is not HTTP, a redirect refused). `Misconfigured`: the
/// transport's settings cannot make the request (HTTP: its URL, a header,
/// the proxy or a socket option).
pub const RequestError = error{ Refused, Unauthorized, Closed, TimedOut, ConcurrencyUnavailable, Unreachable, HandshakeFailed, Protocol, Misconfigured, Canceled, OutOfMemory };

/// One request on its way: what is sent, what the transport learned of it.
pub const Exchange = struct {
    id: wire.Id,
    method: []const u8,
    /// The whole message.
    message: []const u8,
    /// `params.name` or `params.uri`, for a transport that mirrors it.
    name: ?[]const u8 = null,
    /// The tool's arguments, for a transport that mirrors marked ones.
    arguments: ?[]const u8 = null,
    revision: Revision,
    /// How long it may take, its sending included. Clamped: added to a
    /// clock it does not overflow.
    timeout: Io.Duration,
    client: *Client,
    /// Set by the transport when `Refused`: the status it got.
    status: u16 = 0,
    /// What hears its progress, whose token is the request's id.
    progress: ?*Progress = null,
    /// The subscription it holds open (`subscriptions/listen`).
    subscription: ?*Subscription = null,
    /// Private: the furthest report given.
    reported: ?f64 = null,

    /// A message that arrived for the request before its answer, on the task
    /// that made the request. `Canceled`: the application's handler was, and
    /// nothing answers it; `OutOfMemory`: its answer could not be written.
    pub fn inbound(x: *Exchange, io: Io, arena: Allocator, message: wire.Message) ServeRequestError!Answer {
        switch (message) {
            .request => |r| return x.client.serveRequest(io, arena, r),
            .notification => |n| {
                const said = try notice.read(arena, n, x.client.jsonLimits()) orelse return .none;
                if (x.owns(said)) switch (said.what) {
                    .progress => |p| x.report(io, p.report),
                    else => if (x.subscription) |s| s.hear(io, said.what),
                };
                x.client.heard(io, n, said);
            },
            .result, .failure => {},
        }
        return .none;
    }

    /// Whether `said` is the request's own: its progress, or what its
    /// subscription's stream carries.
    pub fn owns(x: *const Exchange, said: notice.Notice) bool {
        return switch (said.what) {
            .progress => |p| x.progress != null and p.isOf(x.id),
            .canceled => |id| x.subscription != null and id.eql(x.id),
            else => x.subscription != null and if (said.subscription) |id| id.eql(x.id) else false,
        };
    }

    /// Gives `said` to what hears the request's progress, on the task that
    /// made the request, where it is further than the last.
    pub fn report(x: *Exchange, io: Io, said: notice.Report) void {
        const p = x.progress orelse return;
        if (x.reported) |before| if (said.progress <= before) return;
        x.reported = said.progress;
        p.reportFn(p, io, said);
    }
};

/// What a transport sends back for an inbound message: nothing, or the
/// answer to a server's request.
pub const Answer = union(enum) { none, message: []const u8 };

/// The answers to what one frame from the server asked, as they go back:
/// the one answer as it is, or for a batch one array (JSON-RPC 2.0 §6), the
/// only batch the client sends.
pub const Replies = struct {
    batch: bool,
    out: Writer.Allocating,
    count: u32 = 0,

    /// For the answers to `frame`'s requests.
    pub fn init(arena: Allocator, frame: []const u8) Replies {
        return .{ .batch = wire.isBatch(frame), .out = .init(arena) };
    }

    pub fn add(r: *Replies, answer: Answer) Allocator.Error!void {
        const one = switch (answer) {
            .none => return,
            .message => |m| m,
        };
        const w = &r.out.writer;
        if (r.batch) w.writeByte(if (r.count == 0) '[' else ',') catch return error.OutOfMemory;
        w.writeAll(one) catch return error.OutOfMemory;
        r.count += 1;
    }

    /// What goes back, or null when nothing does.
    pub fn message(r: *Replies) Allocator.Error!?[]const u8 {
        if (r.count == 0) return null;
        if (r.batch) r.out.writer.writeByte(']') catch return error.OutOfMemory;
        return r.out.written();
    }
};

/// `Unsupported`: the server speaks no version this client does.
/// `Protocol`: the server's answer is not what the protocol says.
/// `ConcurrencyUnavailable`: the transport's session stream had no task
/// to run on (`Transport.VTable.opened`).
pub const ConnectError = RequestError || Io.ConcurrentError || error{ Unsupported, Protocol };

pub fn init(gpa: Allocator, transport: *Transport, options: Options) Client {
    return .{
        .gpa = gpa,
        .options = options,
        .transport = transport,
        .arena = .init(gpa),
        .cache = if (options.cache) |limits| .init(gpa, limits) else null,
    };
}

/// Frees what the client holds. Its transport reads nothing more by then:
/// `stdio.Channel.deinit` or `http.Transport.close` is called first. Every
/// subscription is ended before that (`unsubscribe`).
pub fn deinit(c: *Client) void {
    c.hub.deinit(c.gpa);
    if (c.cache) |*cache| cache.deinit();
    const outputs = c.outputs.teardown();
    var it = outputs.iterator();
    while (it.next()) |e| {
        c.gpa.free(e.key_ptr.*);
        freeOutput(c.gpa, e.value_ptr);
    }
    outputs.deinit(c.gpa);
    c.arena.deinit();
}

fn freeOutput(gpa: Allocator, output: *Output) void {
    switch (output.*) {
        .compiled => |*compiled| compiled.release(),
        .refused => |f| {
            gpa.free(f.message);
            gpa.free(f.schema_location);
        },
    }
}

/// Learns the server's era and what it offers: `server/discover`, and when
/// it is not understood, `initialize` (when sessions are allowed).
pub fn connect(c: *Client, io: Io) ConnectError!void {
    var scratch: std.heap.ArenaAllocator = .init(c.gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    c.revision = for (c.options.revisions) |r| {
        if (r.stateless()) break r;
    } else return c.openSession(io, arena);
    var tries: u8 = 0;
    while (tries < 2) : (tries += 1) {
        const answer = c.send(io, arena, .{ .method = "server/discover", .params = "{}", .era = .modern, .timeout = c.options.probe_timeout }) catch |err| switch (err) {
            // No JSON-RPC answer at all: not a modern server.
            error.Refused, error.TimedOut => return c.openSession(io, arena),
            else => |e| return e,
        };
        switch (answer) {
            .result => |r| {
                c.era = .modern;
                return c.keepDiscovery(r.result);
            },
            .failure => |f| {
                // A modern refusal names a modern server.
                if (f.code == wire.header_mismatch or f.code == wire.missing_required_client_capability) return error.Protocol;
                if (f.code != wire.unsupported_protocol_version) return c.openSession(io, arena);
                const chosen = try chooseVersion(arena, c.jsonLimits(), c.options.revisions, f.data) orelse return error.Unsupported;
                if (!chosen.stateless()) return c.openSession(io, arena);
                c.revision = chosen;
            },
            else => return error.Protocol,
        }
    }
    return error.Unsupported;
}

/// The newest version the server names that this client speaks; null where
/// there is none, or what it says does not read.
fn chooseVersion(arena: Allocator, limits: strand.core.Limits, spoken: []const Revision, data: ?[]const u8) Allocator.Error!?Revision {
    const Data = struct { supported: []const []const u8 = &.{} };
    const d = strand.json.parseLeaky(Data, arena, data orelse return null, types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var best: ?Revision = null;
    for (d.supported) |name| if (Revision.named(name)) |r| {
        for (spoken) |ours| if (ours == r) {
            if (best == null or @backingInt(r) < @backingInt(best.?)) best = r;
        };
    };
    return best;
}

fn keepDiscovery(c: *Client, result: []const u8) error{ Protocol, OutOfMemory }!void {
    const Discovery = struct { capabilities: Raw = .null, instructions: ?[]const u8 = null, _meta: ?struct {
        @"io.modelcontextprotocol/serverInfo": ?types.Implementation = null,
    } = null };
    const kept = c.arena.allocator();
    const bytes = try kept.dupe(u8, result);
    const d = try c.readAs(Discovery, kept, bytes);
    c.discovery = bytes;
    c.server_capabilities = d.capabilities.bytes;
    c.instructions = d.instructions;
    if (d._meta) |m| c.server_info = m.@"io.modelcontextprotocol/serverInfo";
}

/// What `connect` learned of a 2026-07-28 server, for `connectKnown`.
pub const Known = struct {
    revision: Revision,
    /// The server's answer to `server/discover`, as JSON.
    discovery: []const u8,
};

/// What there is to keep of this connection, its text the client's own: null
/// before `connect`, and in a session, which is opened anew each time.
pub fn known(c: *const Client) ?Known {
    if (c.era != .modern) return null;
    return .{ .revision = c.revision, .discovery = c.discovery orelse return null };
}

/// `connect` to a server asked before, from what `known` gave then: nothing
/// is sent, and the first call is the first the server hears. The caller
/// judges how old an answer is still good (its `ttlMs`); a server that
/// speaks the revision no more refuses the calls that follow, and `connect`
/// then asks it again. `Unsupported`: the revision is not one this client
/// speaks without a session.
pub fn connectKnown(c: *Client, server: Known) error{ Unsupported, Protocol, OutOfMemory }!void {
    if (!server.revision.stateless()) return error.Unsupported;
    for (c.options.revisions) |spoken| {
        if (spoken == server.revision) break;
    } else return error.Unsupported;
    try c.keepDiscovery(server.discovery);
    c.revision = server.revision;
    c.era = .modern;
}

/// `initialize`, then `notifications/initialized`: a session.
fn openSession(c: *Client, io: Io, arena: Allocator) ConnectError!void {
    c.era = .session;
    c.revision = for (c.options.revisions) |r| {
        if (!r.stateless()) break r;
    } else return error.Unsupported;
    var params: Writer.Allocating = .init(arena);
    const w = &params.writer;
    w.print("{{\"protocolVersion\":\"{s}\",\"capabilities\":", .{c.revision.text()}) catch return error.OutOfMemory;
    try c.writeCapabilities(arena, w);
    w.writeAll(",\"clientInfo\":") catch return error.OutOfMemory;
    strand.json.write(w, c.options.info, types.writeOptions(c.jsonLimits())) catch return error.OutOfMemory;
    w.writeByte('}') catch return error.OutOfMemory;
    const answer = try c.send(io, arena, .{ .method = "initialize", .params = params.written(), .era = .session, .timeout = c.options.timeout });
    const result = switch (answer) {
        .result => |r| r.result,
        .failure => return error.Unsupported,
        else => return error.Protocol,
    };
    const Initialized = struct {
        protocolVersion: []const u8,
        capabilities: Raw = .null,
        serverInfo: ?types.Implementation = null,
        instructions: ?[]const u8 = null,
    };
    const kept = c.arena.allocator();
    const bytes = try kept.dupe(u8, result);
    const r = try c.readAs(Initialized, kept, bytes);
    const revision = Revision.named(r.protocolVersion) orelse return error.Unsupported;
    if (revision.stateless()) return error.Protocol;
    for (c.options.revisions) |spoken| {
        if (spoken == revision) break;
    } else return error.Unsupported;
    c.revision = revision;
    c.server_capabilities = r.capabilities.bytes;
    c.server_info = r.serverInfo;
    c.instructions = r.instructions;
    c.hub.open(io);
    try c.transport.vtable.opened(c.transport, io, c);
    const timeout: Io.Timeout = .{ .duration = .{ .raw = aegis.units.clampSpan(c.options.timeout), .clock = .awake } };
    try c.transport.notify(io, c, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", timeout);
    if (c.transport.vtable.established) |wait| try wait(c.transport, io, timeout);
    const level = c.options.log_level orelse return;
    if ((try c.capabilities(arena)).logging == null) return;
    // A server that refuses the level logs as it did.
    _ = try c.send(io, arena, .{ .method = "logging/setLevel", .params = try arena.print("{{\"level\":\"{t}\"}}", .{level}), .era = .session, .timeout = c.options.timeout });
}

/// The server's capabilities as `connect` learned them, on `arena`; those of
/// a server that gave none, or none that read, are none.
pub fn capabilities(c: *const Client, arena: Allocator) Allocator.Error!types.ServerCapabilities {
    const given = c.server_capabilities orelse return .{};
    return strand.json.parseLeaky(types.ServerCapabilities, arena, given, types.readOptions(c.jsonLimits())) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => .{},
    };
}

/// The settings the server declares for the extension `name`, one JSON
/// object; null where it does not declare it.
pub fn extension(c: *const Client, name: []const u8) ?Raw {
    var members: strand.json.Members = undefined;
    members.init(c.server_capabilities orelse return null, .{ .limits = c.jsonLimits() });
    while (members.next() catch return null) |m| if (m.is("extensions")) {
        const caps: types.ServerCapabilities = .{ .extensions = .{ .bytes = m.value } };
        return caps.extension(name, c.jsonLimits());
    };
    return null;
}

/// The transport's stream for what belongs to no request is over: the
/// session's subscriptions end with it. A transport calls it from the task
/// that read the stream, as the last it does with the client, or from
/// `Transport.VTable.opened` where the stream is over by then.
pub fn disconnected(c: *Client, io: Io) void {
    c.hub.close(io);
}

/// A notification of the server's that belongs to no request. A transport
/// calls it on a task that reads the server; several may at once, until the
/// transport is closed. One whose params are not what the schema says is
/// passed over.
pub fn hear(c: *Client, io: Io, arena: Allocator, n: wire.Notification) Allocator.Error!void {
    c.heard(io, n, try notice.read(arena, n, c.jsonLimits()) orelse return);
}

/// `hear` for one read already, `said`, once the request it is of has heard
/// it, on the same tasks.
pub fn heard(c: *Client, io: Io, n: wire.Notification, said: notice.Notice) void {
    if (c.cache) |*cache| cache.hear(io, said.what);
    switch (said.what) {
        // Only a session's subscriptions are marked here: another's stream
        // is its own request's.
        .list => |kind| if (said.subscription == null) c.hub.listChanged(io, kind),
        .updated => |uri| if (said.subscription == null) c.hub.changed(io, .resource, uri, .above),
        .log => |line| if (c.options.notices) |h| if (h.log) |f| f(h, io, line),
        .other => if (c.options.notices) |h| if (h.other) |f| f(h, io, n.method, n.params),
        .progress, .acknowledged, .task, .canceled => {},
    }
}

/// `Protocol`: an extension's name is not an identifier, or its settings are
/// not JSON within the client's limits.
fn writeCapabilities(c: *const Client, arena: Allocator, w: *Writer) error{ Protocol, OutOfMemory }!void {
    var caps: types.ClientCapabilities = .{};
    if (c.options.handlers) |h| {
        if (h.roots != null) caps.roots = .{ .bytes = "{}" };
        if (h.sample != null) caps.sampling = .{};
        if (h.elicit != null or h.elicit_url != null) caps.elicitation = .{
            .form = if (h.elicit != null) .{ .bytes = "{}" } else null,
            .url = if (h.elicit_url != null) .{ .bytes = "{}" } else null,
        };
    }
    for (c.options.extensions) |e| if (!types.Extension.isIdentifier(e.name)) return error.Protocol;
    const tasks = c.options.tasks and c.revision.stateless();
    if (c.options.extensions.len != 0) {
        const own: []const types.Extension = if (tasks) &.{.{ .name = tasks_extension }} else &.{};
        caps.extensions = try types.extensionsObject(arena, &.{ own, c.options.extensions });
    } else if (tasks) caps.extensions = .{ .bytes = "{\"" ++ tasks_extension ++ "\":{}}" };
    strand.json.write(w, caps, types.valueOptions(arena, c.jsonLimits())) catch |err| return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        else => error.Protocol,
    };
}

/// One request to send.
const Sending = struct {
    method: []const u8,
    /// One JSON object, without `_meta`.
    params: []const u8,
    era: Era,
    timeout: Io.Duration,
    /// The caller's members of its `_meta`.
    meta: ?Raw = null,
    progress: ?*Progress = null,
    subscription: ?*Subscription = null,
};

/// `bytes`, JSON the server wrote, as a `T` on `arena`. `Protocol`: it is
/// none, or is past the client's limits.
fn readAs(c: *const Client, comptime T: type, arena: Allocator, bytes: []const u8) error{ Protocol, OutOfMemory }!T {
    return strand.json.parseLeaky(T, arena, bytes, types.readOptions(c.jsonLimits())) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Protocol,
    };
}

/// The one message `bytes` holds, on `arena`. `Protocol`: it holds none.
fn readMessage(c: *const Client, arena: Allocator, bytes: []const u8) error{ Protocol, OutOfMemory }!wire.Message {
    return wire.decode(arena, bytes, .{ .limits = c.jsonLimits() }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Malformed, error.Invalid => error.Protocol,
    };
}

/// What HTTP carries of a request's params in its headers too.
const Mirrored = struct {
    name: ?[]const u8 = null,
    arguments: ?[]const u8 = null,
};

/// Sends a request and returns the answer. Under 2026-07-28 its params gain
/// the `_meta` every request carries. Params, or a `_meta` of the caller's,
/// that do not read within the client's limits are `Protocol`, and nothing
/// is sent.
fn send(c: *Client, io: Io, arena: Allocator, s: Sending) RequestError!wire.Message {
    const id: wire.Id = .{ .integer = c.next_id.fetchAddWrapping(.fromRaw(1), .monotonic).raw() };
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":") catch return error.OutOfMemory;
    id.write(w) catch return error.OutOfMemory;
    w.writeAll(",\"method\":") catch return error.OutOfMemory;
    wire.writeString(w, s.method) catch return error.OutOfMemory;
    w.writeAll(",\"params\":") catch return error.OutOfMemory;
    const mirrored = c.writeParams(arena, w, &s, id) catch |err| return switch (err) {
        error.WriteFailed, error.OutOfMemory => error.OutOfMemory,
        error.Protocol => error.Protocol,
    };
    w.writeByte('}') catch return error.OutOfMemory;
    var exchange: Exchange = .{
        .id = id,
        .method = s.method,
        .message = out.written(),
        .name = mirrored.name,
        .arguments = mirrored.arguments,
        .revision = c.revision,
        .timeout = aegis.units.clampSpan(s.timeout),
        .client = c,
        .progress = s.progress,
        .subscription = s.subscription,
    };
    const bytes = try c.transport.request(io, arena, &exchange);
    return wire.decode(arena, bytes, .{ .limits = c.jsonLimits() }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Refused,
    };
}

/// The params of the request `id` as they go out, `_meta` first where they
/// have one: the protocol's own members (2026-07-28), the progress token,
/// which is the request's id, and the caller's.
fn writeParams(c: *const Client, arena: Allocator, w: *Writer, s: *const Sending, id: wire.Id) (Writer.Error || error{ Protocol, OutOfMemory })!Mirrored {
    const modern = s.era == .modern;
    var mirrored: Mirrored = .{};
    if (!modern and s.meta == null and s.progress == null) {
        try w.writeAll(s.params);
        return mirrored;
    }
    try w.writeAll("{\"_meta\":{");
    var first = true;
    if (modern) {
        first = false;
        try w.writeAll("\"" ++ meta.protocol_version ++ "\":\"");
        try w.writeAll(c.revision.text());
        try w.writeAll("\",\"" ++ meta.client_info ++ "\":");
        strand.json.write(w, c.options.info, types.writeOptions(c.jsonLimits())) catch return error.WriteFailed;
        try w.writeAll(",\"" ++ meta.client_capabilities ++ "\":");
        try c.writeCapabilities(arena, w);
        if (c.options.log_level) |level| try w.print(",\"" ++ meta.log_level ++ "\":\"{t}\"", .{level});
    }
    if (s.progress != null) {
        if (!first) try w.writeByte(',');
        first = false;
        try w.writeAll("\"" ++ meta.progress_token ++ "\":");
        try id.write(w);
    }
    if (s.meta) |own| {
        // Written anew, on one line.
        const bytes = try argumentsJson(arena, c.jsonLimits(), own);
        var members: strand.json.Members = undefined;
        members.init(bytes, .{ .limits = c.jsonLimits() });
        while (members.next() catch return error.Protocol) |m| {
            if (m.which(&meta.reserved) != null) return error.Protocol;
            if (!first) try w.writeByte(',');
            first = false;
            try w.writeAll(bytes[m.start..m.valueEnd()]);
        }
    }
    try w.writeByte('}');
    const subject = meta.subjectOf(s.method);
    const calls_tool = std.mem.eql(u8, s.method, "tools/call");
    var members: strand.json.Members = undefined;
    members.init(s.params, .{ .limits = c.jsonLimits() });
    while (members.next() catch return error.Protocol) |m| {
        try w.writeByte(',');
        try w.writeAll(s.params[m.start..m.valueEnd()]);
        if (subject) |name| if (m.is(name)) {
            mirrored.name = strand.json.parseLeaky([]const u8, arena, m.value, types.readOptions(c.jsonLimits())) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.Protocol,
            };
        };
        if (calls_tool and m.is("arguments")) mirrored.arguments = m.value;
    }
    try w.writeByte('}');
    return mirrored;
}

/// What `serveRequest` fails with.
pub const ServeRequestError = Io.Cancelable || Allocator.Error;

/// A server's request in a session, answered by the application. A handler
/// canceled is `Canceled`, the caller's to return: nothing answers it. An
/// answer that cannot be written for memory is `OutOfMemory`, never dropped.
pub fn serveRequest(c: *Client, io: Io, arena: Allocator, from: wire.Request) ServeRequestError!Answer {
    const params = from.params orelse "{}";
    var out: Writer.Allocating = .init(arena);
    const result: (HandlerError || error{ MethodNotFound, NotDeclared, WriteFailed })![]const u8 = blk: {
        if (std.mem.eql(u8, from.method, "ping")) break :blk "{}";
        if (std.mem.eql(u8, from.method, "elicitation/create")) {
            const h = c.options.handlers orelse break :blk error.MethodNotFound;
            if (h.elicit == null and h.elicit_url == null) break :blk error.MethodNotFound;
            const by_url = asksForUrl(arena, c.jsonLimits(), params) catch |err| break :blk err;
            const f = (if (by_url) h.elicit_url else h.elicit) orelse break :blk error.NotDeclared;
            var answer = f(h, io, arena, params) catch |err| break :blk err;
            if (answer.action == .accept and !by_url) {
                // Worked out before `content` is assigned: a literal is built
                // in its target, which would read as set already.
                const given = if (answer.content) |content| content.bytes else "{}";
                const filled = withDefaults(arena, c.jsonLimits(), params, given) catch |err| break :blk err;
                answer.content = .{ .bytes = filled };
            }
            break :blk encode(arena, c.jsonLimits(), answer);
        }
        if (std.mem.eql(u8, from.method, "sampling/createMessage")) {
            const h = c.options.handlers orelse break :blk error.MethodNotFound;
            const f = h.sample orelse break :blk error.MethodNotFound;
            break :blk encode(arena, c.jsonLimits(), f(h, io, arena, params) catch |err| break :blk err);
        }
        if (std.mem.eql(u8, from.method, "roots/list")) {
            const h = c.options.handlers orelse break :blk error.MethodNotFound;
            const f = h.roots orelse break :blk error.MethodNotFound;
            break :blk encode(arena, c.jsonLimits(), f(h, io, arena) catch |err| break :blk err);
        }
        break :blk error.MethodNotFound;
    };
    if (result) |bytes| {
        wire.writeResult(&out.writer, .{ .id = from.id, .result = bytes }, .{}) catch return error.OutOfMemory;
    } else |err| {
        if (err == error.Canceled) return error.Canceled;
        const code: wire.Code = switch (err) {
            error.MethodNotFound => .method_not_found,
            error.NotDeclared => .invalid_params,
            else => .internal_error,
        };
        wire.writeFailure(&out.writer, .{
            .id = from.id,
            .code = code,
            .message = switch (err) {
                error.Refused => "the user declined",
                error.NotDeclared => "the client did not declare this mode of elicitation",
                else => @errorName(err),
            },
            .data = null,
        }, .{}) catch return error.OutOfMemory;
    }
    return .{ .message = out.written() };
}

/// Whether an elicitation's params ask for a URL to be opened; a form is
/// what they ask for where they do not say (2025-06-18).
fn asksForUrl(arena: Allocator, limits: strand.core.Limits, params: []const u8) Allocator.Error!bool {
    const Mode = struct { mode: []const u8 = "form" };
    const m = strand.json.parseLeaky(Mode, arena, params, types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    return std.mem.eql(u8, m.mode, "url");
}

/// An accepted form's content, with each field the user left out that the
/// form's schema gives a default for set to that default (2025-11-25,
/// SEP-1034).
fn withDefaults(arena: Allocator, limits: strand.core.Limits, params: []const u8, content: []const u8) error{OutOfMemory}![]const u8 {
    const Form = struct { requestedSchema: struct { properties: ?Raw = null } = .{} };
    const form = strand.json.parseLeaky(Form, arena, params, types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return content,
    };
    const properties = form.requestedSchema.properties orelse return content;
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    const body = std.mem.trim(u8, content, " \t\r\n");
    if (body.len < 2 or body[0] != '{') return content;
    w.writeAll(body[0 .. body.len - 1]) catch return error.OutOfMemory;
    var first = std.mem.trim(u8, body[1 .. body.len - 1], " \t\r\n").len == 0;
    var each: strand.json.Members = undefined;
    each.init(properties.bytes, .{ .limits = limits });
    while (each.next() catch null) |p| {
        // Unescaped, a name is no longer than as written.
        const name = p.nameInto(try arena.alloc(u8, p.name.len)) catch aegis.assert.never("a buffer as long as a name holds it unescaped");
        if (hasMember(content, limits, name)) continue;
        var fields: strand.json.Members = undefined;
        fields.init(p.value, .{ .limits = limits });
        while (fields.next() catch null) |f| if (f.is("default")) {
            if (!first) w.writeByte(',') catch return error.OutOfMemory;
            first = false;
            wire.writeString(w, name) catch return error.OutOfMemory;
            w.writeByte(':') catch return error.OutOfMemory;
            w.writeAll(f.value) catch return error.OutOfMemory;
        };
    }
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

fn hasMember(object: []const u8, limits: strand.core.Limits, name: []const u8) bool {
    var members: strand.json.Members = undefined;
    members.init(object, .{ .limits = limits });
    while (members.next() catch return false) |m| if (m.is(name)) return true;
    return false;
}

fn encode(arena: Allocator, limits: strand.core.Limits, value: anytype) error{WriteFailed}![]const u8 {
    var out: Writer.Allocating = .init(arena);
    strand.json.write(&out.writer, value, types.valueOptions(arena, limits)) catch return error.WriteFailed;
    return out.written();
}

/// `Protocol`: the server's answer is not what the protocol says, or the
/// call's arguments are not JSON within the client's limits, and nothing
/// was sent.
/// `Failed`: the server answered with a JSON-RPC error, or a task's input
/// was not given by the application, which cancels the task; `failure`
/// holds either after the call. `StructuredContentInvalid`: a tool's result is
/// not valid against its output schema, or has no structured content
/// though the tool has one; `OutputSchemaRefused`: the tool's output
/// schema did not compile, so its result cannot be checked. `schema`
/// holds why after either (`Options.validator`).
pub const CallError = RequestError || error{ Protocol, Failed, TooManyRounds, StructuredContentInvalid, OutputSchemaRefused };

/// The error a call's answer carried.
pub const Failure = struct {
    code: wire.Code,
    message: []const u8,
    data: ?[]const u8,
};

pub const Diagnostics = struct {
    failure: ?Failure = null,
    /// Why a tool's structured content was refused, or its output schema.
    schema: ?Validator.Failure = null,
};

/// What the client's middleware goes on to: the call itself.
const Last = struct {
    last: Middleware.Last = .{ .runFn = run },
    client: *Client,

    fn run(last: *Middleware.Last, io: Io, arena: Allocator, asked: Asked) CallError![]const u8 {
        const l: *Last = @alignCast(@fieldParentPtr("last", last));
        return l.client.answerOf(io, arena, asked);
    }
};

/// A result, as JSON, through the client's middleware.
fn call(c: *Client, io: Io, arena: Allocator, asked: Asked) CallError![]const u8 {
    if (c.options.middleware.len == 0) return c.answerOf(io, arena, asked);
    var last: Last = .{ .client = c };
    const next: Middleware.Next = .{ .rest = c.options.middleware, .last = &last.last };
    return next.run(io, arena, asked);
}

/// A result, as JSON: one kept that is fresh, or the server's, kept where
/// its hint says so.
fn answerOf(c: *Client, io: Io, arena: Allocator, asked: Asked) CallError![]const u8 {
    const cache = if (c.cache) |*held| held else return c.exchangeRounds(io, arena, asked, null);
    if (c.era != .modern or !c.answersAlone(asked)) return c.exchangeRounds(io, arena, asked, null);
    var changes: u32 = 0;
    if (try cache.get(io, arena, asked.method, asked.params, &changes)) |kept| return kept;
    var rounds: u16 = 0;
    const result = try c.exchangeRounds(io, arena, asked, &rounds);
    // One that took input answers what was given, not the params alone.
    if (rounds == 0) cache.keep(io, arena, asked.method, asked.params, result, changes, c.jsonLimits());
    return result;
}

/// Whether an answer to `asked` is one to its method and params alone, which
/// it may then be kept by: not where the caller's own `_meta` may change it,
/// nor where it carries input given before.
fn answersAlone(c: *const Client, asked: Asked) bool {
    if (!Cache.takes(asked.method)) return false;
    const limits = c.jsonLimits();
    if (hasMember(asked.params, limits, "inputResponses") or hasMember(asked.params, limits, "requestState")) return false;
    const own = asked.options.meta orelse return true;
    var members: strand.json.Members = undefined;
    members.init(own.bytes, .{ .limits = limits });
    // One that does not read is for the sending to refuse.
    while (members.next() catch return false) |m| if (m.which(&meta.trace) == null) return false;
    return true;
}

/// A result, as JSON, after any rounds of input it took, counted in `taken`.
fn exchangeRounds(c: *Client, io: Io, arena: Allocator, asked: Asked, taken: ?*u16) CallError![]const u8 {
    const options = asked.options;
    var current = asked.params;
    // Wider than the most `max_rounds` allows, so one past it is counted too.
    var rounds: u16 = 0;
    defer if (taken) |t| {
        t.* = rounds;
    };
    while (true) {
        const answer = try c.send(io, arena, .{
            .method = asked.method,
            .params = current,
            .era = c.era,
            .timeout = options.timeout orelse c.options.timeout,
            .meta = options.meta,
            .progress = options.progress,
        });
        switch (answer) {
            .result => |r| {
                const kind = resultType(r.result, c.jsonLimits());
                if (std.mem.eql(u8, kind, "complete")) return r.result;
                if (std.mem.eql(u8, kind, "task") and std.mem.eql(u8, asked.method, "tools/call") and c.options.tasks) return c.followTask(io, arena, r.result, rounds, options);
                if (!std.mem.eql(u8, kind, "input_required")) return error.Protocol;
                rounds += 1;
                if (rounds > c.options.max_rounds) return error.TooManyRounds;
                current = try c.answerInput(io, arena, asked.params, r.result);
            },
            .failure => |f| {
                if (options.diagnostics) |d| d.failure = .{ .code = f.code, .message = f.message, .data = f.data };
                return error.Failed;
            },
            else => return error.Protocol,
        }
    }
}

/// A result's `resultType`, `complete` when it has none (2025-11-25 and
/// before).
fn resultType(result: []const u8, limits: strand.core.Limits) []const u8 {
    var members: strand.json.Members = undefined;
    members.init(result, .{ .limits = limits });
    while (members.next() catch null) |m| if (m.is("resultType")) {
        if (m.value.len >= 2 and m.value[0] == '"') return m.value[1 .. m.value.len - 1];
    };
    return "complete";
}

/// The retry's params: the request's own, with the answers to every input
/// request and the server's state exactly as it came.
fn answerInput(c: *Client, io: Io, arena: Allocator, params: []const u8, result: []const u8) CallError![]const u8 {
    var requests: ?[]const u8 = null;
    var state: ?[]const u8 = null;
    var members: strand.json.Members = undefined;
    members.init(result, .{ .limits = c.jsonLimits() });
    while (members.next() catch return error.Protocol) |m| {
        if (m.is("inputRequests")) requests = m.value;
        if (m.is("requestState")) state = m.value;
    }
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeByte('{') catch return error.OutOfMemory;
    var first = true;
    var own: strand.json.Members = undefined;
    own.init(params, .{ .limits = c.jsonLimits() });
    while (own.next() catch return error.Protocol) |m| {
        if (m.is("inputResponses") or m.is("requestState")) continue;
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        first = false;
        w.writeAll(params[m.start..m.valueEnd()]) catch return error.OutOfMemory;
    }
    if (requests) |object| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        first = false;
        w.writeAll("\"inputResponses\":") catch return error.OutOfMemory;
        w.writeAll(try c.inputResponses(io, arena, object, null)) catch return error.OutOfMemory;
    }
    if (state) |s| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        w.writeAll("\"requestState\":") catch return error.OutOfMemory;
        w.writeAll(s) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

/// The input a task was given: its `inputRequests` are seen on every poll
/// until the server has taken the answers, and each is answered once.
const Given = struct {
    /// The keys and `asked_at`, let go with the round they are of.
    arena: std.heap.ArenaAllocator,
    /// The keys answered in the round the task is in.
    keys: std.ArrayList([]const u8) = .empty,
    /// The task's `lastUpdatedAt` when it asked for them.
    asked_at: ?[]const u8 = null,
    /// Rounds of input the call has taken, the ones before it was a task
    /// among them.
    rounds: u16,
    /// Why the application did not answer a request, once it has not.
    unanswered: ?[]const u8 = null,

    /// Goes on in the round asked for at `at`: another time than the keys
    /// were asked at is another round, where a key asked before may be
    /// asked again.
    fn enter(g: *Given, at: ?[]const u8) Allocator.Error!void {
        const same = if (g.asked_at) |asked| (if (at) |now| std.mem.eql(u8, asked, now) else false) else at == null;
        if (same) return;
        g.leave();
        if (at) |now| g.asked_at = try g.arena.allocator().dupe(u8, now);
    }

    /// The round is over: the task waits for nothing.
    fn leave(g: *Given) void {
        g.keys = .empty;
        g.asked_at = null;
        // whether the memory was kept or given back, none of it is in use
        _ = g.arena.reset(.retain_capacity);
    }

    fn has(g: *const Given, key: []const u8) bool {
        return for (g.keys.items) |k| {
            if (std.mem.eql(u8, k, key)) break true;
        } else false;
    }

    fn add(g: *Given, key: []const u8) Allocator.Error!void {
        const a = g.arena.allocator();
        try g.keys.append(a, try a.dupe(u8, key));
    }
};

/// The answers to an `inputRequests` object, as an `inputResponses` one.
/// With `given` (a task's), the keys answered before are passed over, the
/// ones answered now added to it and counted as one round, and the first
/// request the application does not answer ends it, `given.unanswered`
/// saying why.
fn inputResponses(c: *Client, io: Io, arena: Allocator, object: []const u8, given: ?*Given) CallError![]const u8 {
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeByte('{') catch return error.OutOfMemory;
    var each: strand.json.Members = undefined;
    each.init(object, .{ .limits = c.jsonLimits() });
    var n: usize = 0;
    var counted = false;
    while (each.next() catch return error.Protocol) |m| {
        if (given) |g| {
            // Unescaped, a name is no longer than as written.
            const key = m.nameInto(try arena.alloc(u8, m.name.len)) catch aegis.assert.never("a buffer as long as a name holds it unescaped");
            if (g.has(key)) continue;
            if (!counted) {
                counted = true;
                g.rounds += 1;
                if (g.rounds > c.options.max_rounds) return error.TooManyRounds;
            }
            try g.add(key);
        }
        const Request = struct { method: []const u8, params: Raw = .{ .bytes = "{}" } };
        const r = try c.readAs(Request, arena, m.value);
        // The method as decoded is text, its quotes and backslashes plain: written back as a
        // JSON string, so the message read again is the request the server sent.
        var method_out: Writer.Allocating = .init(arena);
        wire.writeString(&method_out.writer, r.method) catch return error.OutOfMemory;
        const message = try arena.print("{{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":{s},\"params\":{s}}}", .{ method_out.written(), r.params.bytes });
        const asked = try c.readMessage(arena, message);
        const answer = try c.serveRequest(io, arena, asked.request);
        const bytes = switch (answer) {
            .message => |b| b,
            .none => return error.Protocol,
        };
        const reply = try c.readMessage(arena, bytes);
        const value = switch (reply) {
            .result => |x| x.result,
            // The application did not answer. A retry goes on without the
            // answer: the server learns it is missing, and may ask again. A
            // task would wait for it as long as it is held.
            else => {
                const g = given orelse continue;
                g.unanswered = if (reply == .failure) reply.failure.message else "";
                break;
            },
        };
        if (n != 0) w.writeByte(',') catch return error.OutOfMemory;
        n += 1;
        // The key as the server wrote it, then the answer.
        w.writeAll(object[m.start..m.value_start]) catch return error.OutOfMemory;
        w.writeAll(value) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

/// The shortest wait between two polls of a task, whatever interval its
/// server names.
const poll_floor: Span = .literal("10ms");

/// How long a call that gives up on its task waits for the server to be
/// told, at most.
const stop_wait: Span = .literal("2s");

/// std's span, as aegis holds it: the same nanoseconds, signed.
const Span = aegis.units.Duration(.nanosecond, i96);

/// The interval a server names, in milliseconds.
const Interval = aegis.units.Duration(.millisecond, u32);

/// A task a tool call became, as the server's answer names it.
const Followed = struct {
    /// Its id, as JSON.
    quoted: []const u8,
    /// The params that name it alone: `tasks/get`'s, `tasks/cancel`'s.
    params: []const u8,
    interval: Io.Duration,
    /// The server said it is over, or holds it no more.
    ended: bool = false,
};

/// Follows the task a tool call became to its end: the call's result, as
/// JSON on `arena`. A call that ends before its task does, canceled or
/// failed, cancels the task: nobody else has its id. `rounds` of input
/// were taken before.
fn followTask(c: *Client, io: Io, arena: Allocator, created: []const u8, rounds: u16, options: CallOptions) CallError![]const u8 {
    const Created = struct { taskId: []const u8, pollIntervalMs: ?u32 = null };
    const named = try c.readAs(Created, arena, created);
    var id_out: Writer.Allocating = .init(arena);
    wire.writeString(&id_out.writer, named.taskId) catch return error.OutOfMemory;
    var task: Followed = .{
        .quoted = id_out.written(),
        .params = try arena.print("{{\"taskId\":{s}}}", .{id_out.written()}),
        .interval = (if (named.pollIntervalMs) |ms| Interval.fromRaw(ms) else Interval.literal("1s")).toIoDuration(),
    };
    return c.pollTask(io, arena, &task, rounds, options) catch |err| {
        if (!task.ended) _ = c.stopTask(io, &task);
        return err;
    };
}

/// Asks the server to cancel `task`, with a short wait of its own: the
/// call's outcome is known, and a cancel of the call does not stop this.
/// Whether it answered: one that did not lets the task go when its time is
/// up.
fn stopTask(c: *Client, io: Io, task: *const Followed) bool {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    var scratch: std.heap.ArenaAllocator = .init(c.gpa);
    defer scratch.deinit();
    const timeout: Span = .fromIoDuration(c.options.timeout, .exact);
    const wait = if (timeout.compare(stop_wait) == .lt) timeout else stop_wait;
    _ = c.send(io, scratch.allocator(), .{ .method = "tasks/cancel", .params = task.params, .era = c.era, .timeout = wait.toIoDuration() }) catch return false;
    return true;
}

/// Polls `task` until it ends, giving the input it asks for along the way:
/// its result, as JSON on `arena`.
fn pollTask(c: *Client, io: Io, arena: Allocator, task: *Followed, rounds: u16, options: CallOptions) CallError![]const u8 {
    var given: Given = .{ .arena = .init(c.gpa), .rounds = rounds };
    defer given.arena.deinit();
    const timeout = options.timeout orelse c.options.timeout;
    const diagnostics = options.diagnostics;
    while (true) {
        const asked: Span = .fromIoDuration(task.interval, .exact);
        const interval = if (asked.compare(poll_floor) == .gt) asked else poll_floor;
        io.sleep(interval.toIoDuration(), .awake) catch return error.Canceled;
        // Each poll on its own arena: a long task is polled many times.
        var scratch: std.heap.ArenaAllocator = .init(c.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const polled = switch (try c.send(io, a, .{ .method = "tasks/get", .params = task.params, .era = c.era, .timeout = timeout, .meta = options.meta })) {
            .result => |r| r.result,
            .failure => |f| {
                task.ended = true;
                return failed(arena, diagnostics, f.code, f.message, f.data);
            },
            else => return error.Protocol,
        };
        const Polled = struct {
            status: TaskStatus,
            statusMessage: ?[]const u8 = null,
            lastUpdatedAt: ?[]const u8 = null,
            pollIntervalMs: ?u32 = null,
            inputRequests: ?Raw = null,
            result: ?Raw = null,
            @"error": ?Raw = null,
        };
        const p = try c.readAs(Polled, a, polled);
        if (p.pollIntervalMs) |next| task.interval = Interval.fromRaw(next).toIoDuration();
        task.ended = p.status.isFinal();
        switch (p.status) {
            .working => given.leave(),
            .input_required => {
                const requests = p.inputRequests orelse return error.Protocol;
                try given.enter(p.lastUpdatedAt);
                const responses = try c.inputResponses(io, a, requests.bytes, &given);
                if (given.unanswered) |why| {
                    const message = try a.print("the input the task asks for was not given: {s}", .{why});
                    return failed(arena, diagnostics, .internal_error, message, null);
                }
                if (responses.len <= 2) continue;
                var update: Writer.Allocating = .init(a);
                update.writer.print("{{\"taskId\":{s},\"inputResponses\":{s}}}", .{ task.quoted, responses }) catch return error.OutOfMemory;
                switch (try c.send(io, a, .{ .method = "tasks/update", .params = update.written(), .era = c.era, .timeout = timeout, .meta = options.meta })) {
                    .result => {},
                    .failure => |f| return failed(arena, diagnostics, f.code, f.message, f.data),
                    else => return error.Protocol,
                }
            },
            .completed => return try arena.dupe(u8, (p.result orelse return error.Protocol).bytes),
            .failed => {
                const Fault = struct { code: i64, message: []const u8 = "", data: ?Raw = null };
                const f = try c.readAs(Fault, a, (p.@"error" orelse return error.Protocol).bytes);
                const code: wire.Code = @fromBackingInt(@intCast(f.code)); // safe: the codes are open, any integer is one
                return failed(arena, diagnostics, code, f.message, if (f.data) |d| d.bytes else null);
            },
            .cancelled => return failed(arena, diagnostics, .internal_error, p.statusMessage orelse "the task was cancelled", null),
        }
    }
}

const TaskStatus = enum {
    working,
    input_required,
    completed,
    failed,
    cancelled,

    fn isFinal(s: TaskStatus) bool {
        return switch (s) {
            .working, .input_required => false,
            .completed, .failed, .cancelled => true,
        };
    }
};

/// Records a failure (copied onto `arena`) for the caller and fails.
fn failed(arena: Allocator, diagnostics: ?*Diagnostics, code: wire.Code, message: []const u8, data: ?[]const u8) CallError {
    if (diagnostics) |d| {
        // Copied before `d` is written: without memory it stays as it was.
        const said = arena.dupe(u8, message) catch return error.OutOfMemory;
        const held = if (data) |x| arena.dupe(u8, x) catch return error.OutOfMemory else null;
        d.failure = .{ .code = code, .message = said, .data = held };
    }
    return error.Failed;
}

// What applications call.

/// One page of a list, as JSON: `tools/list`, `prompts/list`,
/// `resources/list`, `resources/templates/list` or a paged method of the
/// server's own. `listAll` walks them all.
pub fn list(c: *Client, io: Io, arena: Allocator, method: []const u8, cursor: ?[]const u8, options: CallOptions) CallError![]const u8 {
    return c.onePage(io, arena, method, "{}", cursor, options);
}

/// The page of `method` at `cursor`, `params` (one JSON object, on one line,
/// without a cursor) beside it.
fn onePage(c: *Client, io: Io, arena: Allocator, method: []const u8, params: []const u8, cursor: ?[]const u8, options: CallOptions) CallError![]const u8 {
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeByte('{') catch return error.OutOfMemory;
    var first = true;
    var members: strand.json.Members = undefined;
    members.init(params, .{ .limits = c.jsonLimits() });
    while (members.next() catch return error.Protocol) |m| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        first = false;
        w.writeAll(params[m.start..m.valueEnd()]) catch return error.OutOfMemory;
    }
    if (cursor) |text| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        w.writeAll("\"cursor\":") catch return error.OutOfMemory;
        wire.writeString(w, text) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    const result = try c.call(io, arena, .{ .method = method, .params = out.written(), .options = options });
    if (std.mem.eql(u8, method, "tools/list")) {
        if (c.options.validator) |validator| try c.learnOutputs(io, arena, validator, result, cursor == null);
        if (c.transport.vtable.listed) |f| return f(c.transport, io, c, arena, result, cursor == null);
    }
    return result;
}

/// `EndlessList`: the pages came back to a cursor given before, or are more,
/// or larger, than one walk reads (`Limits.pages`, `Limits.listing`).
pub const ListError = CallError || error{EndlessList};

/// A paged method.
pub const Paged = struct {
    method: []const u8,
    /// The member of each page that holds its items.
    field: []const u8,
    /// What the method takes beside the cursor, one JSON object.
    params: Raw = .{ .bytes = "{}" },
};

/// Every item of a paged method, read as `T`s (a `strand.json.Raw` takes an
/// item as it is written), on `arena`. A cursor the server refuses midway is
/// of a list that changed since: the walk starts again from the first page.
pub fn listAll(c: *Client, io: Io, arena: Allocator, comptime T: type, paged: Paged, options: CallOptions) ListError![]const T {
    const params = try argumentsJson(arena, c.jsonLimits(), paged.params);
    const limits = c.options.limits;
    var found: std.ArrayList(T) = .empty;
    var given: std.StringHashMapUnmanaged(void) = .empty;
    var cursor: ?[]const u8 = null;
    var pages: u32 = 0;
    var size: aegis.units.Bytes(usize) = .fromRaw(0);
    while (pages < limits.pages) {
        pages += 1;
        var why: Diagnostics = .{};
        var asked = options;
        asked.diagnostics = &why;
        const result = c.onePage(io, arena, paged.method, params, cursor, asked) catch |err| {
            const refused = err == error.Failed and cursor != null and if (why.failure) |f| f.code == .invalid_params else false;
            if (!refused) {
                if (options.diagnostics) |d| d.* = why;
                return err;
            }
            if (c.cache) |*cache| cache.drop(io, paged.method);
            found.clearRetainingCapacity();
            given.clearRetainingCapacity();
            cursor = null;
            continue;
        };
        size = size.add(.fromRaw(result.len)) catch return error.EndlessList;
        if (size.compare(limits.listing.convert(usize)) == .gt) return error.EndlessList;
        const page = try readPage(arena, c.jsonLimits(), result, paged.field);
        const items = try c.readAs([]const T, arena, page.items);
        try found.appendSlice(arena, items);
        cursor = page.next orelse return found.items;
        const entry = try given.getOrPut(arena, cursor.?);
        if (entry.found_existing) return error.EndlessList;
    }
    return error.EndlessList;
}

/// A page's items, as JSON, and the cursor of the next; an empty cursor is
/// one, and only an absent one ends the list.
const Page = struct { items: []const u8, next: ?[]const u8 };

fn readPage(arena: Allocator, limits: strand.core.Limits, result: []const u8, field: []const u8) error{ Protocol, OutOfMemory }!Page {
    var items: ?[]const u8 = null;
    var next: ?[]const u8 = null;
    var members: strand.json.Members = undefined;
    members.init(result, .{ .limits = limits });
    while (members.next() catch return error.Protocol) |m| {
        if (m.is(field)) items = m.value;
        if (m.is("nextCursor")) next = strand.json.parseLeaky(?[]const u8, arena, m.value, types.readOptions(limits)) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Protocol,
        };
    }
    return .{ .items = items orelse return error.Protocol, .next = next };
}

/// Every tool the server lists.
pub fn listTools(c: *Client, io: Io, arena: Allocator, options: CallOptions) ListError![]const types.Tool {
    return c.listAll(io, arena, types.Tool, .{ .method = "tools/list", .field = "tools" }, options);
}

/// Every prompt the server lists.
pub fn listPrompts(c: *Client, io: Io, arena: Allocator, options: CallOptions) ListError![]const types.Prompt {
    return c.listAll(io, arena, types.Prompt, .{ .method = "prompts/list", .field = "prompts" }, options);
}

/// Every resource the server lists.
pub fn listResources(c: *Client, io: Io, arena: Allocator, options: CallOptions) ListError![]const types.Resource {
    return c.listAll(io, arena, types.Resource, .{ .method = "resources/list", .field = "resources" }, options);
}

/// Every resource template the server lists.
pub fn listTemplates(c: *Client, io: Io, arena: Allocator, options: CallOptions) ListError![]const types.ResourceTemplate {
    return c.listAll(io, arena, types.ResourceTemplate, .{ .method = "resources/templates/list", .field = "resourceTemplates" }, options);
}

/// Sends `method`, one of an extension's or of the server's own, with
/// `params` (any value strand writes as an object, or a `strand.json.Raw`
/// one, with no `_meta`: that is `options.meta`): its result, as JSON.
pub fn request(c: *Client, io: Io, arena: Allocator, method: []const u8, params: anytype, options: CallOptions) CallError![]const u8 {
    const bytes = try argumentsJson(arena, c.jsonLimits(), params);
    if (hasMember(bytes, c.jsonLimits(), "_meta")) return error.Protocol;
    return c.call(io, arena, .{ .method = method, .params = bytes, .options = options });
}

/// Sends the notification `method`, one of an extension's or of the
/// program's own, with `params` as `request` takes them; whole within
/// `Options.timeout`.
pub fn notify(c: *Client, io: Io, arena: Allocator, method: []const u8, params: anytype) RequestError!void {
    var out: Writer.Allocating = .init(arena);
    const bytes = try argumentsJson(arena, c.jsonLimits(), params);
    wire.writeNotification(&out.writer, .{ .method = method, .params = bytes }, .{}) catch return error.OutOfMemory;
    return c.transport.notify(io, c, out.written(), .{ .duration = .{ .raw = aegis.units.clampSpan(c.options.timeout), .clock = .awake } });
}

/// What the server would complete an argument of a prompt or a resource
/// template with.
pub fn complete(c: *Client, io: Io, arena: Allocator, params: types.CompleteParams, options: CallOptions) CallError!types.Completion {
    const result = try c.request(io, arena, "completion/complete", params, options);
    const Completed = struct { completion: types.Completion };
    const r = try c.readAs(Completed, arena, result);
    return r.completion;
}

/// Asks the server whether it is there: `ping` in a session, and
/// `server/discover` under 2026-07-28, which has no `ping`.
pub fn ping(c: *Client, io: Io, options: CallOptions) CallError!void {
    var scratch: std.heap.ArenaAllocator = .init(c.gpa);
    defer scratch.deinit();
    // The failure's text goes with the scratch memory.
    var asked = options;
    asked.diagnostics = null;
    _ = try c.exchangeRounds(io, scratch.allocator(), .{
        .method = if (c.era == .modern) "server/discover" else "ping",
        .params = "{}",
        .options = asked,
    }, null);
}

/// Forgets every answer kept (`Options.cache`). A program calls it where
/// the server is to take the client for someone else from now on; a
/// transport does when it signs in anew.
pub fn forget(c: *Client, io: Io) void {
    if (c.cache) |*cache| cache.drop(io, null);
}

/// Asks the server to say when what `filter` names changes, and returns once
/// it says what it will (`Subscription.agreed`), which may be less, within
/// the call's timeout. Then `Subscription.next` waits for the changes.
/// `arena` holds a failure's details alone. The subscription is the
/// caller's until `unsubscribe`, which is called before the client's
/// transport is closed.
///
/// Under 2026-07-28 it is a request of its own, held open by a task;
/// several stand beside each other. In a session the server says on the
/// session's own stream what it says to everyone, and a watched resource is
/// asked for by itself: where the server refuses one, the call fails and
/// watches none. A session with no such stream (HTTP without the GET), or
/// whose stream has ended, gives a subscription that is over at once:
/// `connect` opens a new one.
pub fn subscribe(c: *Client, io: Io, arena: Allocator, filter: types.SubscriptionFilter, options: CallOptions) CallError!*Subscription {
    const s = try Subscription.create(c.gpa, io, filter);
    errdefer s.destroy();
    if (c.era != .modern) {
        try c.subscribeInSession(io, arena, s, options);
        return s;
    }
    s.running = try io.concurrent(listen, .{ c, io, s, options.meta });
    errdefer s.running.?.cancel(io);
    const timeout: Io.Timeout = .{ .duration = .{ .raw = aegis.units.clampSpan(options.timeout orelse c.options.timeout), .clock = .awake } };
    const granted = s.granted.waitTimeout(io, timeout) catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.Timeout => error.TimedOut,
    };
    if (granted.*) return s;
    // Its task is over, or ends here: what it found is all written.
    s.running.?.cancel(io);
    const refusal = s.refusal orelse return error.Protocol;
    if (refusal.err != error.Failed) return @errorCast(refusal.err); // safe: `listen` keeps errors of `send`, and Protocol, alone
    return failed(arena, options.diagnostics, refusal.code, refusal.message, refusal.data);
}

/// Ends `s` and frees it. The server is told, and given a short while to
/// take it; whatever it does, the subscription is over when this returns.
pub fn unsubscribe(c: *Client, io: Io, s: *Subscription) void {
    if (s.running) |*running| running.cancel(io) else c.leave(io, s);
    s.destroy();
}

/// The request a subscription is, for as long as it is open.
fn listen(c: *Client, io: Io, s: *Subscription, own: ?Raw) void {
    var scratch: std.heap.ArenaAllocator = .init(c.gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const params = encode(arena, c.jsonLimits(), types.ListenParams{ .notifications = s.asked }) catch return s.fail(io, .{ .err = error.OutOfMemory });
    // It lasts until it is ended, not for a request's time.
    const answer = c.send(io, arena, .{ .method = "subscriptions/listen", .params = params, .era = .modern, .timeout = .max, .meta = own, .subscription = s }) catch |err|
        return s.fail(io, .{ .err = err });
    switch (answer) {
        .result => s.finish(io, .closed),
        .failure => |f| s.fail(io, .{ .err = error.Failed, .code = f.code, .message = f.message, .data = f.data }),
        else => s.fail(io, .{ .err = error.Protocol }),
    }
}

/// `s` as one of the session's: heard from here on, each resource it watches
/// asked for.
fn subscribeInSession(c: *Client, io: Io, arena: Allocator, s: *Subscription, options: CallOptions) CallError!void {
    const caps = try c.capabilities(arena);
    s.grant(io, .{
        .tools_list_changed = if (caps.tools) |t| t.list_changed else null,
        .prompts_list_changed = if (caps.prompts) |p| p.list_changed else null,
        .resources_list_changed = if (caps.resources) |r| r.list_changed else null,
        .resource_subscriptions = if (caps.resources) |r| (if (r.subscribe orelse false) s.asked.resource_subscriptions else null) else null,
    });
    c.hub.add(io, c.gpa, &s.listener, std.math.maxInt(usize)) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        error.TooMany => aegis.assert.never("no more subscriptions than a usize counts"),
    };
    // Those asked for already are let go again.
    errdefer c.leave(io, s);
    const uris = s.agreed.resource_subscriptions orelse return;
    try c.watching.wait(io);
    defer c.watching.post(io);
    for (uris) |uri| _ = try c.exchangeRounds(io, arena, .{ .method = "resources/subscribe", .params = try uriParams(arena, uri), .options = options }, null);
}

/// Takes `s` out of the session's, and tells the server which resources
/// nothing here watches any more. A server that does not answer is told no
/// more of them: what it says of them then is passed over.
fn leave(c: *Client, io: Io, s: *Subscription) void {
    c.hub.remove(io, &s.listener);
    const uris = s.agreed.resource_subscriptions orelse return;
    if (uris.len == 0 or s.listener.closed(io)) return;
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    c.watching.waitUncancelable(io);
    defer c.watching.post(io);
    for (uris) |uri| {
        if (c.hub.watches(io, .resource, uri)) continue;
        c.unwatch(io, uri) catch |err| return c.untold("a resource is watched no more", err);
    }
}

/// Private: a transport's, once the server took what it was sent.
pub fn told(c: *Client) void {
    c.hearing.store(.told, .release);
}

/// Private: a transport's, where the server could not be told `what` and no
/// caller hears of it. One log line says so, and no other until the server
/// takes something again: a server that is gone is one fact, however many
/// calls end on it.
pub fn untold(c: *Client, what: []const u8, err: anyerror) void {
    if (c.hearing.swap(.untold, .acq_rel) == .untold) return;
    log.warn("the server is not told that {s}: {t}", .{ what, err });
}

/// Tells the session's server that nothing here watches `uri` any more.
fn unwatch(c: *Client, io: Io, uri: []const u8) RequestError!void {
    var scratch: std.heap.ArenaAllocator = .init(c.gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    _ = try c.send(io, arena, .{ .method = "resources/unsubscribe", .params = try uriParams(arena, uri), .era = c.era, .timeout = stop_wait.toIoDuration() });
}

fn uriParams(arena: Allocator, uri: []const u8) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    out.writer.writeAll("{\"uri\":") catch return error.OutOfMemory;
    wire.writeString(&out.writer, uri) catch return error.OutOfMemory;
    out.writer.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

/// Compiles the output schema of each tool a `tools/list` page names, in
/// place of what an earlier listing gave for it; the first page of a
/// listing (`fresh`) forgets every tool before it.
fn learnOutputs(c: *Client, io: Io, arena: Allocator, validator: *const Validator, result: []const u8, fresh: bool) CallError!void {
    const Listed = struct { tools: []const struct { name: []const u8, outputSchema: ?Raw = null } = &.{} };
    const page = try c.readAs(Listed, arena, result);
    // Compiled before the lock is taken, and released after it. `key` is on
    // the client's allocator, for the map, where there is an output.
    var learned: std.ArrayList(struct { name: []const u8, key: ?[]const u8 = null, output: ?Output = null }) = .empty;
    defer {
        for (learned.items) |*l| {
            if (l.key) |key| c.gpa.free(key);
            if (l.output) |*o| freeOutput(c.gpa, o);
        }
        learned.deinit(arena);
    }
    for (page.tools) |tool| {
        try learned.append(arena, .{ .name = tool.name });
        const schema = tool.outputSchema orelse continue;
        const l = &learned.items[learned.items.len - 1];
        var failure: Validator.Failure = .{};
        // Whole before the list holds it, which frees what it holds.
        const output: Output = if (validator.compile(c.gpa, io, schema.bytes, .downgrade, arena, &failure)) |compiled|
            .{ .compiled = compiled }
        else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            error.Refused => refused: {
                const message = try c.gpa.dupe(u8, failure.message);
                errdefer c.gpa.free(message);
                break :refused .{ .refused = .{ .message = message, .schema_location = try c.gpa.dupe(u8, failure.schema_location) } };
            },
        };
        l.output = output;
        l.key = try c.gpa.dupe(u8, tool.name);
    }
    var stale: std.ArrayList(Output) = .empty;
    defer {
        for (stale.items) |*o| freeOutput(c.gpa, o);
        stale.deinit(arena);
    }
    var held = c.outputs.acquire(io) catch return error.Canceled;
    defer held.deinit(io);
    const outputs = held.value();
    // Room for all of it first: the map takes the page whole, or stays as
    // it was.
    try stale.ensureTotalCapacity(arena, outputs.count() + learned.items.len);
    try outputs.ensureUnusedCapacity(c.gpa, std.math.cast(u32, learned.items.len) orelse return error.OutOfMemory);
    if (fresh) {
        var it = outputs.iterator();
        while (it.next()) |e| {
            stale.appendAssumeCapacity(e.value_ptr.*);
            c.gpa.free(e.key_ptr.*);
        }
        outputs.clearRetainingCapacity();
    }
    for (learned.items) |*l| {
        if (outputs.fetchRemove(l.name)) |old| {
            c.gpa.free(old.key);
            stale.appendAssumeCapacity(old.value);
        }
        const output = l.output orelse continue;
        outputs.putAssumeCapacityNoClobber(l.key.?, output);
        l.key = null;
        l.output = null;
    }
}

/// The output schema `tools/list` gave for `name`, held for the caller, or
/// null when it gave none; `OutputSchemaRefused` when it did not compile.
fn outputSchema(c: *Client, io: Io, arena: Allocator, name: []const u8, diagnostics: ?*Diagnostics) CallError!?Validator.Compiled {
    var held = c.outputs.acquire(io) catch return error.Canceled;
    defer held.deinit(io);
    const output = held.value().getPtr(name) orelse return null;
    switch (output.*) {
        .compiled => |*compiled| return compiled.retain(),
        .refused => |f| {
            if (diagnostics) |d| {
                // Copied before `d` is written: without memory it stays as it
                // was.
                const message = try arena.dupe(u8, f.message);
                const location = try arena.dupe(u8, f.schema_location);
                d.schema = .{ .message = message, .schema_location = location };
            }
            return error.OutputSchemaRefused;
        },
    }
}

/// Arguments as the object a request carries (`types.writeObject`), on one
/// line: a `Raw` is checked, and its line breaks written as spaces. `Protocol`: they are not JSON
/// within the client's limits.
fn argumentsJson(arena: Allocator, limits: strand.core.Limits, arguments: anytype) error{ OutOfMemory, Protocol }![]const u8 {
    var out: Writer.Allocating = .init(arena);
    types.writeObject(&out.writer, arguments, types.valueOptions(arena, limits)) catch |err| return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        else => error.Protocol,
    };
    return out.written();
}

/// What a tool call returned.
pub const ToolOutcome = struct {
    content: []const types.ContentBlock = &.{},
    structured: ?Raw = null,
    is_error: bool = false,
    /// The output schema's keywords the structured content was not checked
    /// against, by their locations: patterns `strand_schema` cannot run in
    /// linear time (`Options.validator`).
    unchecked: []const []const u8 = &.{},
    /// The result's `_meta`, as the server wrote it.
    meta: ?Raw = null,
};

/// Calls the tool `name` with `arguments` (any value strand writes, or a
/// `strand.json.Raw` object), after as many rounds of input as it asks for.
pub fn callTool(c: *Client, io: Io, arena: Allocator, name: []const u8, arguments: anytype, options: CallOptions) CallError!ToolOutcome {
    const diagnostics = options.diagnostics;
    const args = try argumentsJson(arena, c.jsonLimits(), arguments);
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"name\":") catch return error.OutOfMemory;
    wire.writeString(w, name) catch return error.OutOfMemory;
    w.writeAll(",\"arguments\":") catch return error.OutOfMemory;
    w.writeAll(args) catch return error.OutOfMemory;
    w.writeByte('}') catch return error.OutOfMemory;
    const result = try c.call(io, arena, .{ .method = "tools/call", .params = out.written(), .options = options });
    const Outcome = struct {
        content: []const types.ContentBlock = &.{},
        structuredContent: ?Raw = null,
        isError: bool = false,
        _meta: ?Raw = null,
    };
    const o = try c.readAs(Outcome, arena, result);
    var outcome: ToolOutcome = .{ .content = o.content, .structured = o.structuredContent, .is_error = o.isError, .meta = o._meta };
    // An error result answers the model, not the schema.
    if (c.options.validator == null or o.isError) return outcome;
    var schema = try c.outputSchema(io, arena, name, diagnostics) orelse return outcome;
    defer schema.release();
    const structured = o.structuredContent orelse {
        if (diagnostics) |d| d.schema = .{ .message = "the result has no structuredContent, and the tool has an outputSchema" };
        return error.StructuredContentInvalid;
    };
    switch (try Validator.check(&schema, io, arena, structured.bytes)) {
        .valid => |unchecked| outcome.unchecked = unchecked,
        .invalid => |failure| {
            if (diagnostics) |d| d.schema = failure;
            return error.StructuredContentInvalid;
        },
    }
    return outcome;
}

/// Reads the resource `uri`: its contents.
pub fn readResource(c: *Client, io: Io, arena: Allocator, uri: []const u8, options: CallOptions) CallError![]const types.ResourceContents {
    var out: Writer.Allocating = .init(arena);
    out.writer.writeAll("{\"uri\":") catch return error.OutOfMemory;
    wire.writeString(&out.writer, uri) catch return error.OutOfMemory;
    out.writer.writeByte('}') catch return error.OutOfMemory;
    const result = try c.call(io, arena, .{ .method = "resources/read", .params = out.written(), .options = options });
    const Read = struct { contents: []const types.ResourceContents = &.{} };
    const r = try c.readAs(Read, arena, result);
    return r.contents;
}

/// Gets the prompt `name` with `arguments` (names to strings, as a struct
/// strand writes, or a `Raw` object): its messages.
pub fn getPrompt(c: *Client, io: Io, arena: Allocator, name: []const u8, arguments: anytype, options: CallOptions) CallError![]const types.PromptMessage {
    const args = try argumentsJson(arena, c.jsonLimits(), arguments);
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"name\":") catch return error.OutOfMemory;
    wire.writeString(w, name) catch return error.OutOfMemory;
    w.writeAll(",\"arguments\":") catch return error.OutOfMemory;
    w.writeAll(args) catch return error.OutOfMemory;
    w.writeByte('}') catch return error.OutOfMemory;
    const result = try c.call(io, arena, .{ .method = "prompts/get", .params = out.written(), .options = options });
    const Got = struct { messages: []const types.PromptMessage = &.{} };
    const g = try c.readAs(Got, arena, result);
    return g.messages;
}
