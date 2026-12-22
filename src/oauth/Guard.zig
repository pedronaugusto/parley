//! A server's side of MCP's authorization: every request to an endpoint
//! held to a bearer token valid for this resource, as `parley.http.Endpoint`'s
//! `access`. The check is clearance's (`oauth.bearer.Verifier`): a JWT
//! access token verified against the authorization server's keys, or a
//! token of any form introspected, its audience this resource, its scopes
//! the ones the request needs. The token is checked once, before the
//! request's body is read; the scopes a message needs beyond the guard's own
//! are held to it once the message is. A request without one is answered 401,
//! with the challenge naming where this resource's metadata is; one whose
//! token lacks a scope, 403 `insufficient_scope` naming those it needs. A
//! request it admits is served for the token's subject (or its client, when
//! it has none).
const Guard = @This();

const std = @import("std");
const uplink = @import("uplink");
const oauth = @import("clearance.oauth");
const parley = @import("parley");
const http = @import("parley.http");

const Io = std.Io;
const Allocator = std.mem.Allocator;

verifier: *const oauth.bearer.Verifier,
/// Where the verifier fetches keys or introspects.
web: *uplink.Client,
/// The scopes every request needs.
scopes: []const []const u8 = &.{},
/// The scopes a request needs beyond those, by what it asks; null: none.
/// Outlives the guard.
needs: ?*Needs = null,
/// Private: the guard as an endpoint's, `access()`.
checking: http.Access = .{ .admitFn = admit },

/// The scopes a request needs by what it asks. Its owner embeds it and
/// recovers itself with `@fieldParentPtr`.
pub const Needs = struct {
    /// The scopes `message` needs beyond the guard's own (a tool that
    /// writes, a method), on `arena`. `message` is null for a GET or a
    /// DELETE.
    scopesFn: *const fn (n: *Needs, arena: Allocator, message: ?parley.wire.Message) Allocator.Error![]const []const u8,

    pub fn scopes(n: *Needs, arena: Allocator, message: ?parley.wire.Message) Allocator.Error![]const []const u8 {
        return n.scopesFn(n, arena, message);
    }
};

/// The guard as an endpoint's `access`. The guard must outlive the endpoint.
pub fn access(g: *Guard) *http.Access {
    return &g.checking;
}

/// Every `DPoP` field the request carries: more than one is the verifier's to
/// refuse (RFC 9449 §4.3).
fn proofsOf(arena: Allocator, request: *const uplink.server.Request) Allocator.Error![]const []const u8 {
    var proofs: std.ArrayList([]const u8) = .empty;
    var it = request.headers.iterator();
    while (it.next()) |f| if (std.ascii.eqlIgnoreCase(f.name, "DPoP")) try proofs.append(arena, f.value);
    return proofs.items;
}

/// A request whose token was checked, on its arena.
const Passed = struct {
    guard: *const Guard,
    principal: oauth.bearer.Principal,
    pass: http.Pass,
};

/// The token, and the scopes every request needs.
fn admit(a: *http.Access, io: Io, arena: Allocator, request: *const uplink.server.Request) http.Access.Error!http.Admission {
    const g: *const Guard = @alignCast(@fieldParentPtr("checking", a));
    const outcome = g.verifier.verify(io, g.web, arena, .{
        .authorization = request.headers.get("Authorization"),
        .dpop = try proofsOf(arena, request),
        .method = request.method.name,
        // What a proof names: the endpoint, as the verifier knows itself.
        .url = g.verifier.resource,
    }) catch |err| return switch (err) {
        error.Unavailable => error.Unavailable,
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
    };
    const principal = switch (outcome) {
        .allowed => |p| p,
        .refused => |r| return .{ .refused = try refusalOf(arena, r) },
    };
    if (try g.verifier.grants(arena, &principal, g.scopes)) |r| return .{ .refused = try refusalOf(arena, r) };
    const passed = try arena.create(Passed);
    passed.* = .{ .guard = g, .principal = principal, .pass = .{
        .principal = principal.subject orelse principal.client_id,
        .needsFn = if (g.needs == null) null else needed,
    } };
    return .{ .admitted = &passed.pass };
}

/// The scopes `message` needs, held to the token the request came with.
fn needed(p: *http.Pass, arena: Allocator, message: ?parley.wire.Message) http.Access.Error!?http.Refusal {
    const passed: *Passed = @alignCast(@fieldParentPtr("pass", p));
    const g = passed.guard;
    const asked = g.needs orelse return null;
    // The guard's own with them: the refusal names all a new token needs.
    const all = try std.mem.concat(arena, []const u8, &.{ g.scopes, try asked.scopes(arena, message) });
    const refused = try g.verifier.grants(arena, &passed.principal, all) orelse return null;
    return try refusalOf(arena, refused);
}

/// The verifier's refusal as an endpoint answers it.
fn refusalOf(arena: Allocator, r: oauth.bearer.Refusal) Allocator.Error!http.Refusal {
    var challenge: Io.Writer.Allocating = .init(arena);
    r.write(&challenge.writer) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        // A value a challenge cannot carry (a scope or a realm with a
        // quote): the scheme alone, which still says what to use.
        error.InvalidValue, error.InvalidError => {
            challenge.clearRetainingCapacity();
            challenge.writer.writeAll("Bearer") catch return error.OutOfMemory;
        },
    };
    // The body says the same as the challenge, for a client that reads JSON
    // (RFC 6750 §3 leaves the body open).
    var body: Io.Writer.Allocating = .init(arena);
    if (r.challenge.@"error") |code| {
        body.writer.print("{{\"error\":\"{t}\"", .{code}) catch return error.OutOfMemory;
        if (r.challenge.error_description) |d| {
            body.writer.writeAll(",\"error_description\":") catch return error.OutOfMemory;
            parley.wire.writeString(&body.writer, d) catch return error.OutOfMemory;
        }
        body.writer.writeByte('}') catch return error.OutOfMemory;
    }
    return .{ .status = r.status, .challenge = challenge.written(), .body = body.written(), .dpop_nonce = r.dpop_nonce };
}
