//! What both server endpoints (`Endpoint`, `SseEndpoint`) hold a request to
//! before they read it, and how they refuse one: a `Host` and an `Origin`
//! they serve (DNS rebinding), and their `Access`.
const std = @import("std");
const parley = @import("parley");
const uplink = @import("uplink");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Request = uplink.server.Request;
const Response = uplink.server.Response;
const wire = parley.wire;

/// The hosts an endpoint serves: what a request's `Host` may be.
pub const Hosts = union(enum) {
    /// This machine's (`localhost`, `127.0.0.1`, `[::1]`, any port): what a
    /// local server asks, so a page that rebinds a name to it cannot reach
    /// it.
    loopback,
    /// These, as a request writes them (`example.com`, `example.com:8443`),
    /// their case aside.
    named: []const []const u8,
    /// This machine's, and these.
    loopback_and: []const []const u8,
    /// Whatever a request names: for a server that something before it holds
    /// to its hosts.
    any,

    fn serves(h: Hosts, host: []const u8) bool {
        return switch (h) {
            .loopback => loopbackHost(host),
            .named => |names| among(names, host),
            .loopback_and => |names| loopbackHost(host) or among(names, host),
            .any => true,
        };
    }

    /// Whether this machine's own pages are served beside the origins listed.
    fn local(h: Hosts) bool {
        return switch (h) {
            .loopback, .loopback_and => true,
            .named, .any => false,
        };
    }
};

/// Who may send a request: asked once, before its body is read. Its owner
/// embeds it and recovers itself with `@fieldParentPtr`.
pub const Access = struct {
    /// Whether `request` is let in, and for whom. What it returns lives in
    /// `arena`, as long as the request.
    admitFn: *const fn (a: *Access, io: Io, arena: Allocator, request: *const Request) Error!Admission,

    /// `Unavailable`: what checks credentials could not answer (an
    /// authorization server down): a 503.
    pub const Error = error{ Unavailable, Canceled, OutOfMemory };

    pub fn admit(a: *Access, io: Io, arena: Allocator, request: *const Request) Error!Admission {
        return a.admitFn(a, io, arena, request);
    }
};

/// Whether a request is let in: the pass it is served under, or the refusal sent.
pub const Admission = union(enum) { admitted: *Pass, refused: Refusal };

/// A request let in. An access whose needs depend on the message embeds it
/// in what it keeps on the request's `arena`, and recovers that with
/// `@fieldParentPtr`.
pub const Pass = struct {
    /// Whom the request is served for (null: nobody told apart).
    principal: ?[]const u8 = null,
    /// What a message needs beyond being let in: a refusal where it is not
    /// there. Asked once for each message, each of a batch; null for a GET
    /// or a DELETE. Null function: nothing more is needed.
    needsFn: ?*const fn (p: *Pass, arena: Allocator, message: ?wire.Message) Access.Error!?Refusal = null,

    pub fn needs(p: *Pass, arena: Allocator, message: ?wire.Message) Access.Error!?Refusal {
        const asked = p.needsFn orelse return null;
        return asked(p, arena, message);
    }
};

/// The answer to a request that is not let in, or lacks what its message needs.
pub const Refusal = struct {
    /// 400, 401 or 403.
    status: std.http.Status,
    /// The `WWW-Authenticate` value: why, and where to get credentials.
    challenge: []const u8,
    /// The body, JSON (an OAuth error object), or empty.
    body: []const u8 = "",
    /// The `DPoP-Nonce` to answer with (RFC 9449 §9).
    dpop_nonce: ?[]const u8 = null,
};

/// Why a request `served` refuses is refused.
pub const not_served = "Origin or Host not served: a page another site serves may not reach this server";

/// Whether `request`'s `Host` is one of `hosts`, and its `Origin`, where it
/// has one, one of `origins` or a page of this machine's where `hosts` are.
pub fn served(hosts: Hosts, origins: []const []const u8, request: *const Request) bool {
    return hosts.serves(request.headers.get("Host") orelse request.host) and originServed(hosts, origins, request.headers.get("Origin"));
}

fn originServed(hosts: Hosts, origins: []const []const u8, origin: ?[]const u8) bool {
    const o = origin orelse return true;
    if (among(origins, o)) return true;
    if (!hosts.local()) return false;
    const scheme_end = std.mem.find(u8, o, "://") orelse return false;
    const scheme = o[0..scheme_end];
    if (!std.mem.eql(u8, scheme, "http") and !std.mem.eql(u8, scheme, "https")) return false;
    return loopbackHost(o[scheme_end + 3 ..]);
}

fn among(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    return false;
}

/// Whether `authority` (`host[:port]`) names this machine.
fn loopbackHost(authority: []const u8) bool {
    const host = if (std.mem.startsWith(u8, authority, "[")) blk: {
        const close = std.mem.findScalar(u8, authority, ']') orelse return false;
        break :blk authority[0 .. close + 1];
    } else if (std.mem.findScalar(u8, authority, ':')) |colon| authority[0..colon] else authority;
    return std.ascii.eqlIgnoreCase(host, "localhost") or std.mem.eql(u8, host, "127.0.0.1") or std.mem.eql(u8, host, "[::1]");
}

/// Whether `a` and `b` are one principal, or nobody told apart either time.
pub fn samePrincipal(a: ?[]const u8, b: ?[]const u8) bool {
    const one = a orelse return b == null;
    return if (b) |other| std.mem.eql(u8, one, other) else false;
}

/// Asks `access` to let `request` in: its pass, or null when it is refused
/// (the refusal written). With no access everyone is let in, and nobody told
/// apart.
pub fn admitted(access: ?*Access, io: Io, arena: Allocator, request: *const Request, response: *Response) anyerror!?*Pass {
    const asked = access orelse {
        const pass = try arena.create(Pass);
        pass.* = .{};
        return pass;
    };
    const admission = asked.admit(io, arena, request) catch |err| switch (err) {
        error.Unavailable => {
            try unavailable(io, response);
            return null;
        },
        error.Canceled, error.OutOfMemory => |x| return x,
    };
    switch (admission) {
        .admitted => |pass| return pass,
        .refused => |r| {
            try challenge(io, response, r);
            return null;
        },
    }
}

/// Whether `pass` has what `message` needs (null for a GET or a DELETE); a
/// refusal is written.
pub fn granted(pass: *Pass, io: Io, arena: Allocator, response: *Response, message: ?wire.Message) anyerror!bool {
    const refusal = pass.needs(arena, message) catch |err| switch (err) {
        error.Unavailable => {
            try unavailable(io, response);
            return false;
        },
        error.Canceled, error.OutOfMemory => |x| return x,
    };
    try challenge(io, response, refusal orelse return true);
    return false;
}

fn unavailable(io: Io, response: *Response) anyerror!void {
    return refuse(io, response, .service_unavailable, null, .internal_error, "The server cannot check credentials now");
}

/// Answers with an access's refusal.
fn challenge(io: Io, response: *Response, r: Refusal) anyerror!void {
    response.status = r.status;
    try response.header("WWW-Authenticate", r.challenge);
    if (r.dpop_nonce) |value| try response.header("DPoP-Nonce", value);
    if (r.body.len != 0) try response.header("Content-Type", "application/json");
    return response.send(io, r.body);
}

/// Answers with `status` and a JSON-RPC error.
pub fn refuse(io: Io, response: *Response, status: std.http.Status, id: ?wire.Id, code: wire.Code, message: []const u8) anyerror!void {
    var buffer: [512]u8 = undefined;
    var w: Io.Writer = .fixed(&buffer);
    wire.writeFailure(&w, .{ .id = id, .code = code, .message = message, .data = null }, .{}) catch {
        w = .fixed(&buffer);
        try wire.writeFailure(&w, .{ .id = null, .code = code, .message = message, .data = null }, .{});
    };
    response.status = status;
    try response.header("Content-Type", "application/json");
    return response.send(io, w.buffered());
}

/// Ends a response that was a stream: a client gone before its end needs
/// no more; a cancel is returned.
pub fn endStream(io: Io, response: *Response) Io.Cancelable!void {
    response.end(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.WriteFailed, error.OutOfMemory, error.InvalidHeader, error.HeadSent, error.HeadTooLarge, error.BodyNotAllowed, error.BodyIncomplete => {},
    };
}

/// Whether `Content-Type` is JSON.
pub fn isJson(content_type: ?[]const u8) bool {
    const value = content_type orelse return false;
    const media = std.mem.trim(u8, value[0 .. std.mem.findScalar(u8, value, ';') orelse value.len], " \t");
    return std.ascii.eqlIgnoreCase(media, "application/json");
}
