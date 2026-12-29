//! The Streamable HTTP transport's client side: each request a POST to the
//! server's MCP endpoint, its answer JSON or an event stream read to the
//! answer, on an uplink client.
//!
//! Every POST carries `MCP-Protocol-Version`, and under 2026-07-28
//! `Mcp-Method`, `Mcp-Name` and the `Mcp-Param-*` headers a tool's
//! `x-mcp-header` marks name, values outside plain ASCII in the Base64
//! sentinel. A session (2025-11-25 and before) is named in `Mcp-Session-Id`
//! once `initialize` gives one; a stream the server closes before its answer
//! is reopened with `Last-Event-ID` after the `retry` it set.
//!
//! With an `Authorization` (`parley.oauth.Authorizer` is one), every request
//! carries its credentials, and one the server refuses with a 401 or 403 is
//! handed to it with the challenge: when it gets better credentials (a sign
//! in, a refresh, a step-up to more scopes), the request is sent again, once;
//! once more where those were kept from an earlier run and are refused too.
const Transport = @This();

const std = @import("std");
const parley = @import("parley");
const uplink = @import("uplink");
const strand = @import("strand");
const aegis = @import("aegis");
const headers = @import("headers.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Client = parley.Client;
const wire = parley.wire;
const log = std.log.scoped(.parley);

gpa: Allocator,
http: *uplink.Client,
url: []const u8,
options: Options,
/// Private: the session's id, once `initialize` gave one.
session: ?[]u8 = null,
/// Private: the task reading the session's GET stream, and the client it
/// answers for.
stream: Io.Group = .init,
client: ?*Client = null,
/// Private: set once the session's GET was answered, or could not be sent;
/// a new one for a new session, which no one waits for yet.
stream_answered: aegis.Signal(void) = .init(),
/// Private: the `x-mcp-header` marks of the tools that have any, by the
/// tool's name, from the last `tools/list`; names and marks on `gpa`.
marks: aegis.BlockingGuarded(Marks) = .init(.empty),
/// Private: the transport the client holds, `transport()`.
transporting: Client.Transport = .{ .vtable = &.{ .request = request, .notify = notify, .opened = opened, .established = established, .listed = listedFn } },

const Marks = std.StringHashMapUnmanaged([]const parley.registry.HeaderParam);

pub const Options = struct {
    /// The requests' credentials, and what answers a server that refuses
    /// them, which outlives the transport; null: requests carry none.
    authorization: ?*Authorization = null,
};

/// Where a request's credentials come from, and what a refusal of them is
/// handed to. Its owner embeds it and recovers itself with
/// `@fieldParentPtr`.
pub const Authorization = struct {
    vtable: *const VTable,

    pub const Error = error{ Canceled, OutOfMemory };

    /// What a request carries, on the arena it was asked for with.
    pub const Credentials = struct {
        /// The `Authorization` value.
        authorization: []const u8,
        /// The `DPoP` value, a proof of this request (RFC 9449 §7), for a
        /// token bound to a key.
        dpop: ?[]const u8 = null,
        /// Kept from an earlier run, and not known to be taken now: a
        /// refusal of them is handed over though the request was sent
        /// again already, once.
        kept: bool = false,
    };

    pub const VTable = struct {
        /// What to send with a request of `method` to `url`, on `arena`;
        /// null when there is nothing yet (the first request goes without,
        /// and its refusal says where to get it).
        credentials: *const fn (a: *Authorization, io: Io, arena: Allocator, method: []const u8, url: []const u8) Error!?Credentials,
        /// The server at `url` gave this `DPoP-Nonce` (RFC 9449 §9), for its
        /// next proof.
        nonce: *const fn (a: *Authorization, io: Io, url: []const u8, value: []const u8) void,
        /// The server answered `status` (401 or 403) with these
        /// `WWW-Authenticate` values to a request sent with `sent`: true
        /// when there are better credentials now, and the request is sent
        /// again; false leaves the refusal as the answer.
        refused: *const fn (a: *Authorization, io: Io, sent: ?[]const u8, status: u16, challenges: []const []const u8) Error!bool,
    };

    pub fn credentials(a: *Authorization, io: Io, arena: Allocator, method: []const u8, url: []const u8) Error!?Credentials {
        return a.vtable.credentials(a, io, arena, method, url);
    }

    pub fn nonce(a: *Authorization, io: Io, url: []const u8, value: []const u8) void {
        a.vtable.nonce(a, io, url, value);
    }

    pub fn refused(a: *Authorization, io: Io, sent: ?[]const u8, status: u16, challenges: []const []const u8) Error!bool {
        return a.vtable.refused(a, io, sent, status, challenges);
    }
};

/// The endpoint at `url`, reached through `http`, which the caller keeps.
/// The timeouts of `http` hold for every read, a quiet stream's too: with an
/// `activity` one shorter than what the server lets pass between two things
/// it sends, a subscription and a session's own stream end when it is over.
pub fn init(gpa: Allocator, http: *uplink.Client, url: []const u8, options: Options) Transport {
    return .{ .gpa = gpa, .http = http, .url = url, .options = options };
}

/// Sends `request` with the credentials there are, and once more with
/// better ones when the server refuses them and the authorization gets
/// some; those may be kept ones the server takes no more, and are then
/// bettered once in their turn. A refusal that asks a DPoP proof to carry a
/// nonce it gives is answered once besides, whichever send it came to (RFC
/// 9449 §9). A refusal that stands is the answer, for the caller to read.
fn send(t: *Transport, io: Io, arena: Allocator, client: *Client, req: uplink.Request) (uplink.Client.SendError || Authorization.Error)!uplink.Response {
    var until: Io.Timeout = undefined;
    return t.sendWithin(io, arena, client, req, .renewed, &until);
}

/// Which credentials a request the server refuses has besides those it was
/// sent with: better ones the authorization gets, or none, where it is not
/// worth a renewal or the user's signing in.
const Renewal = enum { renewed, held };

/// `send`, with better credentials as `renewal` says, and in `until` when
/// the time of the request that was answered is over. Each send has the
/// whole of `req.timeout`: what the user takes to sign in between two is not
/// the server's. Better credentials may be another user's: the answers
/// `client` keeps are the ones the old gave, and are let go.
fn sendWithin(t: *Transport, io: Io, arena: Allocator, client: *Client, req: uplink.Request, renewal: Renewal, until: *Io.Timeout) (uplink.Client.SendError || Authorization.Error)!uplink.Response {
    var asked = req;
    const auth = t.options.authorization orelse {
        until.* = req.timeout.toDeadline(io);
        asked.timeout = until.*;
        return t.http.send(io, asked);
    };
    var tried = false;
    var kept_tried = false;
    var nonce_tried = false;
    while (true) {
        const sent = try auth.credentials(io, arena, req.method.name, req.url);
        if (sent) |carried| {
            const fields = try arena.alloc(std.http.Header, req.headers.len + 2);
            @memcpy(fields[0..req.headers.len], req.headers);
            fields[req.headers.len] = .{ .name = "Authorization", .value = carried.authorization };
            var n = req.headers.len + 1;
            if (carried.dpop) |proof| {
                fields[n] = .{ .name = "DPoP", .value = proof };
                n += 1;
            }
            asked.headers = fields[0..n];
        }
        until.* = req.timeout.toDeadline(io);
        asked.timeout = until.*;
        var response = try t.http.send(io, asked);
        const code = @backingInt(response.status);
        const nonce = response.headers.get("DPoP-Nonce");
        if (nonce) |value| auth.nonce(io, req.url, value);
        if (code != 401 and code != 403) return response;
        const challenges = challengesOf(arena, &response) catch |err| {
            response.deinit(io);
            return err;
        };
        const asks_nonce = for (challenges) |challenge| {
            if (std.mem.find(u8, challenge, "use_dpop_nonce") != null) break true;
        } else false;
        if (asks_nonce and nonce != null and !nonce_tried) {
            nonce_tried = true;
            response.deinit(io);
            continue;
        }
        if (renewal == .held) return response;
        if (tried) {
            const kept = if (sent) |carried| carried.kept else false;
            if (!kept or kept_tried) return response;
            kept_tried = true;
        }
        tried = true;
        const again = auth.refused(io, if (sent) |carried| carried.authorization else null, code, challenges) catch |err| {
            response.deinit(io);
            return err;
        };
        if (!again) return response;
        response.deinit(io);
        client.forget(io);
    }
}

/// The `WWW-Authenticate` values of `response`, copied on `arena`.
fn challengesOf(arena: Allocator, response: *const uplink.Response) Allocator.Error![]const []const u8 {
    var challenges: std.ArrayList([]const u8) = .empty;
    var it = response.headers.iterator();
    while (it.next()) |f| if (std.ascii.eqlIgnoreCase(f.name, "WWW-Authenticate")) try challenges.append(arena, try arena.dupe(u8, f.value));
    return challenges.items;
}

/// Ends the session's stream; `io` is the one the client connected with.
/// Before the client's `deinit`: the stream's task hands it what it reads.
pub fn close(t: *Transport, io: Io) void {
    t.stream.cancel(io);
}

pub fn deinit(t: *Transport) void {
    if (t.session) |s| t.gpa.free(s);
    const marks = t.marks.teardown();
    freeMarks(t.gpa, marks);
}

fn freeMarks(gpa: Allocator, marks: *Marks) void {
    var it = marks.iterator();
    while (it.next()) |e| freeMarked(gpa, e.key_ptr.*, e.value_ptr.*);
    marks.deinit(gpa);
}

fn freeMarked(gpa: Allocator, tool: []const u8, params: []const parley.registry.HeaderParam) void {
    gpa.free(tool);
    parley.registry.freeHeaderParams(gpa, params);
}

/// The transport as a client's. The transport must outlive the client, but
/// for its session's stream (`close`).
pub fn transport(t: *Transport) *Client.Transport {
    return &t.transporting;
}

fn listedFn(ct: *Client.Transport, io: Io, client: *const Client, arena: Allocator, result: []const u8, fresh: bool) Allocator.Error![]const u8 {
    const t: *Transport = @alignCast(@fieldParentPtr("transporting", ct));
    return t.listed(io, client.jsonLimits(), arena, result, fresh);
}

/// Opens the session's GET stream, where a session server sends what
/// belongs to no request; a server that has none answers 405.
fn opened(ct: *Client.Transport, io: Io, client: *Client) Io.ConcurrentError!void {
    const t: *Transport = @alignCast(@fieldParentPtr("transporting", ct));
    t.client = client;
    try t.stream.concurrent(io, sessionStream, .{ t, io });
}

/// Waits until the session's GET is answered, as `connect` returns only then
/// (`Client.Transport.VTable.established`).
fn established(ct: *Client.Transport, io: Io, timeout: Io.Timeout) Io.Cancelable!void {
    const t: *Transport = @alignCast(@fieldParentPtr("transporting", ct));
    if (t.stream_answered.waitTimeout(io, timeout)) |_| {} else |err| switch (err) {
        error.Canceled => return error.Canceled,
        // A server that holds its answer to the GET: requests go on by POST.
        error.Timeout => log.warn("the session's stream was not answered in time; requests go on without it", .{}),
    }
}

/// The session's GET answered, or out of reach: `connect` goes on. Set once,
/// by the answer or else by the task's end.
fn answered(t: *Transport, io: Io) void {
    // The answer and the task's end race to set it, and whichever comes
    // second has nothing to do: connect was told by the first.
    _ = t.stream_answered.set(io, {});
}

fn sessionStream(t: *Transport, io: Io) Io.Cancelable!void {
    // However the task ends, `connect` waits no longer.
    defer t.answered(io);
    var arena_state: std.heap.ArenaAllocator = .init(t.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const client = t.client orelse return;
    // What belongs to no request comes no more, or never did.
    defer client.disconnected(io);
    t.readSession(io, arena, client) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        // Requests still go by POST.
        error.OutOfMemory => log.warn("the session's stream is not read: out of memory", .{}),
    };
}

/// The session's GET stream, read to its end. `OutOfMemory`: there was
/// none for its headers or its buffer.
fn readSession(t: *Transport, io: Io, arena: Allocator, client: *Client) (Io.Cancelable || Allocator.Error)!void {
    var fields: std.ArrayList(std.http.Header) = .empty;
    try fields.appendSlice(arena, &.{
        .{ .name = "Accept", .value = "text/event-stream" },
        .{ .name = headers.protocol_version, .value = client.revision.text() },
    });
    if (t.session) |id| try fields.append(arena, .{ .name = headers.session_id, .value = id });
    const sent = t.send(io, arena, client, .{ .method = .get, .url = t.url, .headers = fields.items });
    // Answered (or refused, or out of reach): what the server sends from
    // here has the stream, or there is none to wait for.
    t.answered(io);
    var response = sent catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.OutOfMemory => return error.OutOfMemory,
        // A server with no stream for the session, or one out of reach:
        // requests still go by POST.
        else => return,
    };
    defer response.deinit(io);
    if (response.status != .ok) return;
    const data = try arena.alloc(u8, client.options.limits.message.raw());
    var reader: uplink.wire.sse.Reader = .init(response.readEnd(io), data);
    while (reader.next() catch |err| switch (err) {
        // A read the task's cancel stopped returns it; any other failure
        // is the stream's end.
        error.Canceled => return error.Canceled,
        error.ReadFailed, error.DataTooLong, error.FieldTooLong => return,
    }) |event| {
        t.sessionEvent(io, client, event.data) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // Its requests go unanswered, and time out at the server; the
            // stream's next event is read.
            error.OutOfMemory => log.warn("an event of the session's stream is passed over: out of memory", .{}),
        };
    }
}

/// One event of the session's stream: its notifications handed to the
/// client, and the server's requests it holds answered together. `OutOfMemory`: the event, or its answers, could not
/// be held.
fn sessionEvent(t: *Transport, io: Io, client: *Client, data: []const u8) (Io.Cancelable || Allocator.Error)!void {
    var turn: std.heap.ArenaAllocator = .init(t.gpa);
    defer turn.deinit();
    const a = turn.allocator();
    const elements = wire.decodeFrame(a, data, client.revision.batches(), .{ .limits = client.jsonLimits() }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // An event that is no message is passed over.
        error.Malformed, error.Invalid => return,
    };
    var replies: parley.Client.Replies = .init(a, data);
    for (elements) |element| switch (element.read) {
        .message => |message| switch (message) {
            .request => |r| try replies.add(try client.serveRequest(io, a, r)),
            .notification => |n| try client.hear(io, a, n),
            // No request of the client's is answered on this stream.
            .result, .failure => {},
        },
        .refused => {},
    };
    const answer = (try replies.message()) orelse return;
    // Within a request's time: the stream's next event is read after it.
    const timeout: Io.Timeout = .{ .duration = .{ .raw = aegis.units.clampSpan(client.options.timeout), .clock = .awake } };
    t.postAnswer(io, a, client, answer, timeout) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |e| return e,
        // an answer the server cannot take leaves its request unanswered, which it times out
        else => {},
    };
}

/// Learns the marks of the tools a `tools/list` answer lists, and leaves
/// out a tool whose marks break the rules (2026-07-28: MUST): the answer
/// as the application sees it. `limits`: the client's (`Client.jsonLimits`).
/// The first page of a listing (`fresh`) forgets every tool before it.
pub fn listed(t: *Transport, io: Io, limits: strand.core.Limits, arena: Allocator, result: []const u8, fresh: bool) Allocator.Error![]const u8 {
    const Listed = struct { tools: []const strand.json.Raw = &.{} };
    const l = strand.json.parseLeaky(Listed, arena, result, parley.types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // An answer that is no list names no tool, and is the caller's to read.
        else => return result,
    };
    var kept: std.ArrayList([]const u8) = .empty;
    var dropped = false;
    // Read before the lock is taken, which a call's headers wait for. What
    // the known marks do not take is freed.
    var learned: Marks = .empty;
    defer freeMarks(t.gpa, &learned);
    var names: std.ArrayList([]const u8) = .empty;
    for (l.tools) |tool| {
        const Tool = struct { name: []const u8, inputSchema: strand.json.Raw = .{ .bytes = "{}" } };
        const parsed = strand.json.parseLeaky(Tool, arena, tool.bytes, parley.types.readOptions(limits)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // A tool entry that does not read is left out of the list, as
            // the list's others are kept.
            else => {
                dropped = true;
                continue;
            },
        };
        const marks = parley.registry.headerParams(t.gpa, parsed.inputSchema.bytes, limits) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSchema => {
                log.warn("tool {s} left out: its x-mcp-header marks break the rules", .{parsed.name});
                dropped = true;
                continue;
            },
        };
        {
            errdefer parley.registry.freeHeaderParams(t.gpa, marks);
            try names.append(arena, parsed.name);
            try kept.append(arena, tool.bytes);
            // Named twice on a page: the last stands.
            if (learned.fetchRemove(parsed.name)) |old| freeMarked(t.gpa, old.key, old.value);
            if (marks.len == 0) continue;
            try learned.ensureUnusedCapacity(t.gpa, 1);
            learned.putAssumeCapacityNoClobber(try t.gpa.dupe(u8, parsed.name), marks);
        }
    }
    try t.learnMarks(io, &learned, names.items, fresh);
    if (!dropped) return result;
    // The answer again, with only the tools kept.
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeByte('{') catch return error.OutOfMemory;
    var members: strand.json.Members = undefined;
    members.init(result, .{ .limits = limits });
    var first = true;
    while (members.next() catch null) |m| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        first = false;
        if (m.is("tools")) {
            w.writeAll("\"tools\":[") catch return error.OutOfMemory;
            for (kept.items, 0..) |bytes, i| {
                if (i != 0) w.writeByte(',') catch return error.OutOfMemory;
                w.writeAll(bytes) catch return error.OutOfMemory;
            }
            w.writeByte(']') catch return error.OutOfMemory;
        } else w.writeAll(result[m.start..m.valueEnd()]) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

/// Takes the marks a page gave: in place of all there were where it is a
/// listing's first, else of those of the tools it names. What is left in
/// `learned` is the caller's to free.
fn learnMarks(t: *Transport, io: Io, learned: *Marks, names: []const []const u8, fresh: bool) Allocator.Error!void {
    var guard = t.marks.acquireUncancelable(io);
    defer guard.deinit(io);
    const known = guard.value();
    if (fresh) {
        std.mem.swap(Marks, known, learned);
        return;
    }
    // Room first: the page is taken whole, or nothing of it is.
    try known.ensureUnusedCapacity(t.gpa, learned.count());
    for (names) |name| if (known.fetchRemove(name)) |old| freeMarked(t.gpa, old.key, old.value);
    var it = learned.iterator();
    while (it.next()) |e| known.putAssumeCapacityNoClobber(e.key_ptr.*, e.value_ptr.*);
    learned.clearRetainingCapacity();
}

/// Leaves the session there is, if any: its stream ends, and its id is sent
/// no more.
fn leaveSession(t: *Transport, io: Io) void {
    // First: its task reads the id, and sets the signal.
    t.stream.cancel(io);
    if (t.session) |id| t.gpa.free(id);
    t.session = null;
    t.stream_answered = .init();
}

/// How long a session's server has to take the notice that a request is
/// given up, before the request ends without it.
const notice_wait = aegis.units.Duration(.second, u32).literal("1s").toIoDuration();

fn request(ct: *Client.Transport, io: Io, arena: Allocator, exchange: *Client.Exchange) Client.RequestError![]const u8 {
    const t: *Transport = @alignCast(@fieldParentPtr("transporting", ct));
    // A new session is asked for in none (2025-11-25, session management).
    const initializes = std.mem.eql(u8, exchange.method, "initialize");
    if (initializes) t.leaveSession(io);
    return t.exchanged(io, arena, exchange, initializes) catch |err| {
        // In a session a response closed cancels nothing: its server is
        // told, and stops. `initialize` is never canceled.
        if ((err == error.Canceled or err == error.TimedOut) and !exchange.revision.stateless() and !initializes) t.giveUp(io, exchange.client, exchange.id);
        return err;
    };
}

const GivenUp = union(enum) {
    told: Client.RequestError!void,
    over: Io.Cancelable!void,
};

/// Tells the server that the request `id` is given up, a cancel waiting
/// until it is done. A server that is not told goes on with a request nobody
/// waits for: the request's own error is what its caller gets.
fn giveUp(t: *Transport, io: Io, client: *Client, id: wire.Id) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    t.tellGivenUp(io, client, id) catch |err| log.warn("the server is not told that a request is given up: {t}", .{err});
}

/// Sends the notice, with a short wait of its own. It goes with the
/// credentials there are: the wait is over for the lock on them too, which
/// another request holds while its user signs in, and no one signs in for a
/// notice. `WriteFailed`: the id is a text too long for it, as none of the
/// client's own is.
fn tellGivenUp(t: *Transport, io: Io, client: *Client, id: wire.Id) (Client.RequestError || Io.Writer.Error)!void {
    var buffer: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&buffer);
    try wire.writeCancelled(&w, id);
    var ends: [2]GivenUp = undefined;
    var select: Io.Select(GivenUp) = .init(io, &ends);
    // Both tasks have ended before the notice's memory goes.
    defer select.cancelDiscard();
    // With no task to spare nothing keeps the wait, and nothing is sent.
    try select.concurrent(.over, Io.sleep, .{ io, notice_wait, .awake });
    try select.concurrent(.told, post, .{ t, io, client, w.buffered(), .none, .held });
    switch (try select.await()) {
        .told => |told| return told,
        .over => |slept| {
            try slept;
            return error.TimedOut;
        },
    }
}

fn exchanged(t: *Transport, io: Io, arena: Allocator, exchange: *Client.Exchange, initializes: bool) Client.RequestError![]const u8 {
    var fields: std.ArrayList(std.http.Header) = .empty;
    try fields.appendSlice(arena, &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
        .{ .name = headers.protocol_version, .value = exchange.revision.text() },
    });
    if (exchange.revision.stateless()) {
        try fields.append(arena, .{ .name = headers.method, .value = exchange.method });
        if (exchange.name) |name| try fields.append(arena, .{ .name = headers.name, .value = try headers.encode(arena, name) });
        if (std.mem.eql(u8, exchange.method, "tools/call")) try t.mirror(io, arena, exchange, &fields);
    } else if (t.session) |id| try fields.append(arena, .{ .name = headers.session_id, .value = id });

    var until: Io.Timeout = undefined;
    var response = t.sendWithin(io, arena, exchange.client, .{
        .method = .post,
        .url = t.url,
        .headers = fields.items,
        .body = .{ .bytes = exchange.message },
        .timeout = .{ .duration = .{ .raw = exchange.timeout, .clock = .awake } },
    }, .renewed, &until) catch |err| return sendError(err);
    defer response.deinit(io);

    if (initializes) if (response.headers.get(headers.session_id)) |id| {
        t.session = try t.gpa.dupe(u8, id);
    };
    const content_type = response.headers.get("Content-Type") orelse "";
    if (std.mem.startsWith(u8, content_type, "text/event-stream")) return t.events(io, arena, exchange, &response, until);
    const body = response.collect(arena, io, .limited(exchange.client.options.limits.message.raw())) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.StreamTooLong => error.Closed,
        else => |read| bodyError(read),
    };
    const code = @backingInt(response.status);
    // The credentials refused, and none better to be had.
    if (t.options.authorization != null and (code == 401 or code == 403)) {
        exchange.status = @intCast(code);
        return error.Unauthorized;
    }
    // An answer at the transport's level that is not JSON-RPC: a session
    // server refusing what it does not know, a proxy.
    if (code >= 400 and (body.len == 0 or body[0] != '{')) {
        exchange.status = @intCast(code);
        return error.Refused;
    }
    if (code == 202) return error.Refused;
    return body;
}

/// std's durations, compared.
const Nanoseconds = aegis.units.Duration(.nanosecond, i96);

/// The answer from an event stream, handing what comes before it to the
/// exchange; a stream closed before it is reopened with `Last-Event-ID`, all
/// of it within the request's time, which ends at `until`. However many
/// events come, one is held at a time, and `arena` holds the answer alone.
fn events(t: *Transport, io: Io, arena: Allocator, exchange: *Client.Exchange, first: *uplink.Response, until: Io.Timeout) Client.RequestError![]const u8 {
    var response = first;
    var reopened: ?uplink.Response = null;
    defer if (reopened) |*r| r.deinit(io);
    var id_buffer: [uplink.wire.sse.max_id]u8 = undefined;
    var last_id: []const u8 = "";
    var retry: ?aegis.units.Duration(.millisecond, u64) = null;
    var attempts: u8 = 0;
    const data = try t.gpa.alloc(u8, exchange.client.options.limits.message.raw());
    defer t.gpa.free(data);
    // What one event is read into.
    var turn: std.heap.ArenaAllocator = .init(t.gpa);
    defer turn.deinit();
    while (true) {
        var reader: uplink.wire.sse.Reader = .init(response.readEnd(io), data);
        while (reader.next() catch |err| return switch (err) {
            // A read the request's cancel stopped returns it; what else
            // stopped one the response says.
            error.Canceled => error.Canceled,
            error.ReadFailed => bodyError(response.failure()),
            error.DataTooLong, error.FieldTooLong => error.Closed,
        }) |event| {
            if (event.id.len != 0) {
                @memcpy(id_buffer[0..event.id.len], event.id);
                last_id = id_buffer[0..event.id.len];
            }
            if (event.retry) |r| retry = r;
            if (event.data.len == 0) continue;
            _ = turn.reset(.{ .retain_with_limit = 64 << 10 });
            const a = turn.allocator();
            const elements = wire.decodeFrame(a, event.data, exchange.revision.batches(), .{ .limits = exchange.client.jsonLimits() }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // An event that is no message is passed over; the stream's
                // next is read.
                error.Malformed, error.Invalid => continue,
            };
            // The event's requests are answered before the answer it may
            // carry is taken: a batch's are answered together.
            var replies: parley.Client.Replies = .init(a, event.data);
            var found: ?[]const u8 = null;
            for (elements) |element| switch (element.read) {
                .message => |message| switch (message) {
                    .result => |r| if (r.id.eql(exchange.id)) {
                        found = element.bytes;
                    },
                    .failure => |f| if (f.id) |id| if (id.eql(exchange.id)) {
                        found = element.bytes;
                    },
                    .request, .notification => try replies.add(try exchange.inbound(io, a, message)),
                },
                .refused => {},
            };
            if (try replies.message()) |answer| try t.postAnswer(io, a, exchange.client, answer, until);
            if (found) |bytes| return arena.dupe(u8, bytes);
        }
        // Closed before the answer: a session's stream is resumed after the
        // wait the server set (2025-11-25); a 2026-07-28 stream is not.
        if (exchange.revision.stateless() or last_id.len == 0 or attempts >= 8) return error.Closed;
        attempts += 1;
        const wait = (retry orelse aegis.units.Duration(.millisecond, u64).fromRaw(1000)).toIoDuration();
        // What the server would answer after the request's time is not
        // waited for.
        if (until.toDurationFromNow(io)) |left| if (Nanoseconds.fromIoDuration(left.raw, .exact).compare(.fromIoDuration(wait, .exact)) != .gt) return error.TimedOut;
        io.sleep(wait, .awake) catch return error.Canceled;
        var fields: std.ArrayList(std.http.Header) = .empty;
        try fields.appendSlice(arena, &.{
            .{ .name = "Accept", .value = "text/event-stream" },
            .{ .name = headers.protocol_version, .value = exchange.revision.text() },
            .{ .name = "Last-Event-ID", .value = last_id },
        });
        if (t.session) |id| try fields.append(arena, .{ .name = headers.session_id, .value = id });
        if (reopened) |*r| r.deinit(io);
        // Freed already, should the next not be answered.
        reopened = null;
        reopened = t.send(io, arena, exchange.client, .{ .method = .get, .url = t.url, .headers = fields.items, .timeout = until }) catch |err| return sendError(err);
        response = &reopened.?;
    }
}

/// Posts an answer to the server's request, on the session, within
/// `timeout`.
fn postAnswer(t: *Transport, io: Io, arena: Allocator, client: *Client, message: []const u8, timeout: Io.Timeout) Client.RequestError!void {
    var fields: std.ArrayList(std.http.Header) = .empty;
    try fields.appendSlice(arena, &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
        .{ .name = headers.protocol_version, .value = client.revision.text() },
    });
    if (t.session) |id| try fields.append(arena, .{ .name = headers.session_id, .value = id });
    var response = t.send(io, arena, client, .{ .method = .post, .url = t.url, .headers = fields.items, .body = .{ .bytes = message }, .timeout = timeout }) catch |err| return sendError(err);
    response.deinit(io);
}

fn notify(ct: *Client.Transport, io: Io, client: *Client, message: []const u8, timeout: Io.Timeout) Client.RequestError!void {
    const t: *Transport = @alignCast(@fieldParentPtr("transporting", ct));
    return t.post(io, client, message, timeout, .renewed);
}

/// Posts a notification of `client`'s, taken within `timeout`.
fn post(t: *Transport, io: Io, client: *Client, message: []const u8, timeout: Io.Timeout, renewal: Renewal) Client.RequestError!void {
    var arena: std.heap.ArenaAllocator = .init(t.gpa);
    defer arena.deinit();
    var fields: std.ArrayList(std.http.Header) = .empty;
    try fields.appendSlice(arena.allocator(), &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
        .{ .name = headers.protocol_version, .value = client.revision.text() },
    });
    if (t.session) |id| try fields.append(arena.allocator(), .{ .name = headers.session_id, .value = id });
    var until: Io.Timeout = undefined;
    var response = t.sendWithin(io, arena.allocator(), client, .{ .method = .post, .url = t.url, .headers = fields.items, .body = .{ .bytes = message }, .timeout = aegis.units.clampTimeout(timeout) }, renewal, &until) catch |err| return sendError(err);
    defer response.deinit(io);
    const code = @backingInt(response.status);
    if (code < 400) return;
    // Not taken: the server goes on as if nothing had been said.
    return if (t.options.authorization != null and (code == 401 or code == 403)) error.Unauthorized else error.Refused;
}

/// The `Mcp-Param-*` headers of a tool call: each marked argument the call
/// gives, as its header carries it.
fn mirror(t: *Transport, io: Io, arena: Allocator, exchange: *const Client.Exchange, fields: *std.ArrayList(std.http.Header)) Allocator.Error!void {
    const tool = exchange.name orelse return;
    const arguments = exchange.arguments orelse return;
    var guard = t.marks.acquireUncancelable(io);
    defer guard.deinit(io);
    const marked = guard.value().get(tool) orelse return;
    const limits = exchange.client.jsonLimits();
    for (marked) |p| {
        var value: []const u8 = arguments;
        for (p.path) |step| value = member(value, step, limits) orelse break else {
            if (std.mem.eql(u8, value, "null")) continue;
            const text = switch (p.kind) {
                .string => strand.json.parseLeaky([]const u8, arena, value, .{ .limits = limits }) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // A marked argument that is no string sends no header;
                    // the call goes without it.
                    else => continue,
                },
                .integer, .boolean => value,
            };
            try fields.append(arena, .{
                .name = try std.mem.concat(arena, u8, &.{ headers.param_prefix, p.name }),
                .value = try headers.encode(arena, text),
            });
        }
    }
}

fn member(object: []const u8, name: []const u8, limits: strand.core.Limits) ?[]const u8 {
    var members: strand.json.Members = undefined;
    members.init(object, .{ .limits = limits });
    while (members.next() catch return null) |m| if (m.is(name)) return m.value;
    return null;
}

/// Why reading an answer's body failed, by what it means to a client: its
/// time was over, the `Io` had no task to bound it, its task was canceled,
/// it had no memory for what came, or the connection is gone.
fn bodyError(err: uplink.Response.ReadError) Client.RequestError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TimedOut => error.TimedOut,
        error.ConcurrencyUnavailable => error.ConcurrencyUnavailable,
        error.Canceled => error.Canceled,
        else => error.Closed,
    };
}

test "an answer's body that finds no memory is OutOfMemory, not a closed connection" {
    const testing = std.testing;
    try testing.expectEqual(error.OutOfMemory, bodyError(error.OutOfMemory));
    try testing.expectEqual(error.Closed, bodyError(error.BodyIncomplete));
}

/// Each of uplink's failures by what it means to a client: none is the
/// connection closed, which a request learns reading the answer.
fn sendError(err: (uplink.Client.SendError || Authorization.Error)) Client.RequestError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        error.TimedOut => error.TimedOut,
        error.ConcurrencyUnavailable => error.ConcurrencyUnavailable,
        error.ConnectionFailed, error.AccessDenied, error.FileNotFound, error.AddressFamilyMismatch, error.ProxyRefused, error.ProxyHostUnreachable, error.ProxyAddressUnsupported => error.Unreachable,
        error.TlsFailed, error.ClientCertificateRejected, error.ClientCertificateSchemeUnsupported, error.CertificateBundleUnreadable => error.HandshakeFailed,
        error.ProxyAuthenticationRequired, error.ProxyAuthMethodUnsupported, error.CredentialsUnavailable => error.Unauthorized,
        error.HttpProtocolError, error.ProxyProtocolError, error.InvalidRedirect, error.TooManyRedirects, error.InsecureRedirect => error.Protocol,
        error.InvalidUrl, error.UnsupportedScheme, error.InvalidHeader, error.InvalidProxy, error.OptionUnsupported, error.NamedPipeUnsupported, error.InvalidBody, error.BodyNotReplayable, error.BodyIncomplete, error.BodyReadFailed, error.ExtendedConnectUnsupported, error.PrepareFailed => error.Misconfigured,
        // What is left is the host name's lookup, which found no address:
        // the set it must fit is uplink's lookup failures, checked here.
        else => |lookup| switch (@as(uplink.net.Resolver.LookupError, lookup)) {
            else => error.Unreachable,
        },
    };
}

test "a session's event is OutOfMemory wherever there is no memory for it, its answer's POST included" {
    const testing = std.testing;
    const io = testing.io;
    var web: uplink.Client = .init(testing.allocator, .{});
    defer web.deinit(io);
    const id: [1024]u8 = @splat('x');
    // Each length has the event ask for its memory at other places: at some, in the POST alone.
    for (1..id.len / 32) |lines| {
        var buffer: [id.len + 64]u8 = undefined;
        const event = try std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":\"{s}\",\"method\":\"ping\"}}", .{id[0 .. lines * 32]});
        var allowed: usize = 0;
        while (true) : (allowed += 1) {
            var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = allowed, .resize_fail_index = 0 });
            // uplink sends nothing to such a URL: the answer is one the server cannot take.
            var t: Transport = .init(failing.allocator(), &web, "gopher://127.0.0.1/mcp", .{});
            defer t.deinit();
            var client: Client = .init(testing.allocator, t.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
            defer client.deinit();
            client.revision = .@"2025-11-25";
            const read = t.sessionEvent(io, &client, event);
            if (!failing.has_induced_failure) {
                try read;
                break;
            }
            try testing.expectError(error.OutOfMemory, read);
        }
    }
}
