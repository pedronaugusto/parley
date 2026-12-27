//! MCP's authorization end to end over loopback: an authorization server,
//! an MCP server whose endpoint a guard holds to its tokens, and a client
//! that signs in when the server asks, then steps up for a tool that needs
//! more.
const std = @import("std");
const uplink = @import("uplink");
const clearance = @import("clearance");
const oauth = @import("clearance.oauth");
const cloak = @import("cloak");
const parley = @import("parley");
const http = @import("parley.http");
const Authorizer = @import("parley.oauth").Authorizer;
const Guard = @import("parley.oauth").Guard;
const ResourceMetadata = @import("parley.oauth").ResourceMetadata;

const testing = std.testing;
const shakedown = @import("shakedown");
const expect = shakedown.expect;
const Io = std.Io;
const form = uplink.wire.form;

/// RFC 8037 A.1's Ed25519 key, PKCS#8, and its public JWK.
const ed25519_der_prefix = "302e020100300506032b657004220420";
const ed25519_d = "nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A";
const ed25519_x = "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo";

/// Seconds: how much earlier than now a test's token says it was issued, and how far ahead a check of a
/// proof made just before lets it be. The system may set its clock back between the two readings.
const set_back = 5;

/// An authorization server on 127.0.0.1, serving from a task of its own.
/// What it was asked is kept for the tests to check.
const Provider = struct {
    gpa: std.mem.Allocator,
    mutex: Io.Mutex = .init,
    http: uplink.Server,
    listener: Io.net.Server,
    serving: Io.Future(uplink.Server.ServeError!void),
    handling: uplink.server.Handler = .{ .handleFn = handled },
    base_buffer: [64]u8 = undefined,
    base: []const u8 = "",

    // Guarded by `mutex`.
    challenge: [43]u8 = undefined,
    scope_buffer: [128]u8 = undefined,
    scope: []const u8 = "",
    resource_buffer: [128]u8 = undefined,
    resource: []const u8 = "",
    registrations: u32 = 0,
    application_type_named: bool = false,
    sign_ins: u32 = 0,
    refreshes: u32 = 0,
    /// The refresh token last presented.
    refreshed_with_buffer: [32]u8 = undefined,
    refreshed_with: []const u8 = "",
    /// The client that last asked for a refresh, refused or not.
    refreshed_as_buffer: [32]u8 = undefined,
    refreshed_as: []const u8 = "",
    /// A refresh token spent already, refused as `invalid_grant`.
    spent: ?[]const u8 = null,
    /// The secret a client is given when it registers, and authenticates
    /// with from then on; null: clients are public. Set before the first
    /// request.
    secret: ?[]const u8 = null,
    /// When that secret expires, in Unix seconds; 0: never.
    secret_expires_at: i64 = 0,
    /// A client the token endpoint knows no more.
    forgotten: ?[]const u8 = null,
    /// How a client given a secret is registered to authenticate, whatever it
    /// asked for.
    registered_method: []const u8 = "client_secret_post",
    /// JWT-bearer grants given.
    grants: u32 = 0,
    /// How the token endpoint takes DPoP: not at all, with a proof, or with a
    /// proof carrying the nonce it gives.
    dpop: enum { off, proof, nonce } = .off,
    /// Proofs it took, and the nonces it asked for.
    proofs: u32 = 0,
    nonces_asked: u32 = 0,
    exchanges: u32 = 0,

    /// Set when the token endpoint is asked, which answers once `go` is set.
    /// A test that keeps the answers back unsets `go` before the first
    /// request.
    asked: Io.Event = .unset,
    go: Io.Event = .is_set,

    fn start(p: *Provider, io: Io) !void {
        p.* = .{ .gpa = testing.allocator, .http = undefined, .listener = undefined, .serving = undefined };
        p.listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
        p.base = try std.mem.print(&p.base_buffer, "http://127.0.0.1:{d}", .{p.listener.socket.address.getPort()});
        p.http = .init(testing.allocator, &p.handling, .{});
        p.serving = io.concurrent(uplink.Server.serve, .{ &p.http, io, &p.listener }) catch return error.SkipZigTest;
    }

    fn stop(p: *Provider, io: Io) void {
        // However the test ends, no answer is kept back from the server's end.
        p.go.set(io);
        p.http.shutdown(io);
        // serve ends with the shutdown; its result is not what the test checks
        p.serving.await(io) catch {};
        p.http.deinit(io);
        p.listener.deinit(io);
    }

    fn expectRefreshedWith(p: *Provider, io: Io, refresh_token: []const u8) !void {
        p.mutex.lockUncancelable(io);
        defer p.mutex.unlock(io);
        try testing.expectEqualStrings(refresh_token, p.refreshed_with);
    }

    fn handled(h: *uplink.server.Handler, io: Io, request: *uplink.server.Request, response: *uplink.server.Response) anyerror!void {
        const p: *Provider = @alignCast(@fieldParentPtr("handling", h));
        return p.handle(io, request, response);
    }

    fn handle(p: *Provider, io: Io, request: *uplink.server.Request, response: *uplink.server.Response) anyerror!void {
        var arena_state: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const path = request.path;
        try response.header("Content-Type", "application/json");
        if (std.mem.eql(u8, path, "/.well-known/oauth-authorization-server")) {
            return response.send(io, try arena.print(
                \\{{"issuer":"{s}","authorization_endpoint":"{s}/authorize","token_endpoint":"{s}/token","registration_endpoint":"{s}/register",
                \\"jwks_uri":"{s}/jwks","code_challenge_methods_supported":["S256"],"token_endpoint_auth_methods_supported":["{s}"],
                \\"scopes_supported":["mcp:read","mcp:write","offline_access"],"grant_types_supported":["authorization_code","refresh_token"],
                \\"authorization_response_iss_parameter_supported":true}}
            , .{ p.base, p.base, p.base, p.base, p.base, if (p.secret == null) "none" else "client_secret_post" }));
        }
        if (std.mem.eql(u8, path, "/register")) {
            const body = try request.collect(arena, io, .limited(8192));
            p.mutex.lockUncancelable(io);
            p.registrations += 1;
            const count = p.registrations;
            p.application_type_named = std.mem.find(u8, body, "\"application_type\":\"native\"") != null;
            p.mutex.unlock(io);
            response.status = .created;
            if (p.secret) |secret| return response.send(io, try arena.print("{{\"client_id\":\"registered-{d}\",\"client_secret\":\"{s}\",\"client_secret_expires_at\":{d},\"token_endpoint_auth_method\":\"{s}\"}}", .{ count, secret, p.secret_expires_at, p.registered_method }));
            return response.send(io, try arena.print("{{\"client_id\":\"registered-{d}\",\"token_endpoint_auth_method\":\"none\"}}", .{count}));
        }
        if (std.mem.eql(u8, path, "/authorize")) return p.authorize(io, arena, request, response);
        if (std.mem.eql(u8, path, "/token")) return p.token(io, arena, request, response);
        if (std.mem.eql(u8, path, "/idp/token")) return p.identityProvider(io, arena, request, response);
        if (std.mem.eql(u8, path, "/jwks")) {
            return response.send(io, "{\"keys\":[{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"kid\":\"k1\",\"x\":\"" ++ ed25519_x ++ "\"}]}");
        }
        response.status = .not_found;
        return response.send(io, "{}");
    }

    /// What a browser would do: the request read, and the redirect back
    /// with a code, the state and `iss`.
    fn authorize(p: *Provider, io: Io, arena: std.mem.Allocator, request: *uplink.server.Request, response: *uplink.server.Response) !void {
        const query = request.query orelse "";
        const challenge = field(arena, query, "code_challenge") orelse return error.NoChallenge;
        const redirect = field(arena, query, "redirect_uri") orelse return error.NoRedirect;
        const state = field(arena, query, "state") orelse return error.NoState;
        const scope = field(arena, query, "scope") orelse "";
        const resource = field(arena, query, "resource") orelse "";
        p.mutex.lockUncancelable(io);
        p.sign_ins += 1;
        @memcpy(&p.challenge, challenge[0..43]);
        p.scope = p.scope_buffer[0..scope.len];
        @memcpy(p.scope_buffer[0..scope.len], scope);
        p.resource = p.resource_buffer[0..resource.len];
        @memcpy(p.resource_buffer[0..resource.len], resource);
        p.mutex.unlock(io);
        var location: std.Io.Writer.Allocating = .init(arena);
        try location.writer.print("{s}?", .{redirect});
        try form.encode(&location.writer, &.{
            .{ .name = "code", .value = "c0de" },
            .{ .name = "state", .value = state },
            .{ .name = "iss", .value = p.base },
        });
        response.status = .found;
        try response.header("Location", location.written());
        return response.send(io, "");
    }

    /// The enterprise's identity provider (issuer `<base>/idp`): the ID
    /// token `id-token-u1` exchanged for an ID-JAG to the audience asked,
    /// for `ema-client`, the resource and scope asked.
    fn identityProvider(p: *Provider, io: Io, arena: std.mem.Allocator, request: *uplink.server.Request, response: *uplink.server.Response) !void {
        const body = try request.collect(arena, io, .limited(8192));
        p.mutex.lockUncancelable(io);
        p.exchanges += 1;
        p.mutex.unlock(io);
        if (!std.mem.eql(u8, field(arena, body, "subject_token") orelse "", "id-token-u1") or !std.mem.eql(u8, field(arena, body, "client_id") orelse "", "idp-app")) {
            response.status = .bad_request;
            return response.send(io, "{\"error\":\"invalid_grant\"}");
        }
        const now: i64 = @intCast(@divFloor(Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s));
        var jag: std.Io.Writer.Allocating = .init(arena);
        try signTyped(p.gpa, io, &jag.writer, "oauth-id-jag+jwt", .{
            .iss = try std.mem.concat(arena, u8, &.{ p.base, "/idp" }),
            .sub = "u1",
            .aud = field(arena, body, "audience") orelse "",
            .client_id = "ema-client",
            .jti = "jag",
            .iat = now - set_back,
            .exp = now + 300,
            .resource = field(arena, body, "resource") orelse "",
            .scope = field(arena, body, "scope"),
        });
        return response.send(io, try arena.print("{{\"access_token\":\"{s}\",\"issued_token_type\":\"urn:ietf:params:oauth:token-type:id-jag\",\"token_type\":\"N_A\"}}", .{jag.written()}));
    }

    /// A JWT access token for the scope the sign-in asked, its audience the
    /// resource it named, and the refresh token `rt-<n>` after n refreshes.
    fn token(p: *Provider, io: Io, arena: std.mem.Allocator, request: *uplink.server.Request, response: *uplink.server.Response) !void {
        const body = try request.collect(arena, io, .limited(8192));
        p.asked.set(io);
        try p.go.wait(io);
        p.mutex.lockUncancelable(io);
        defer p.mutex.unlock(io);
        var jkt: ?[]const u8 = null;
        if (p.dpop != .off) {
            const nonce: ?[]const u8 = if (p.dpop == .nonce) "as-nonce" else null;
            const proof = request.headers.get("DPoP") orelse "";
            const scratch = try arena.alloc(u8, clearance.jws.scratchLength(proof.len));
            const proved = try arena.create(clearance.dpop.Verified);
            const htu = try arena.print("{s}/token", .{p.base});
            clearance.dpop.verifyProof(io, proof, .{ .algorithms = &.{.eddsa}, .htm = "POST", .htu = htu, .nonce = nonce, .leeway = .fromSeconds(set_back) }, Io.Clock.real.now(io), scratch, proved) catch |err| {
                response.status = .bad_request;
                if (err == error.UseNonce) {
                    p.nonces_asked += 1;
                    try response.header("DPoP-Nonce", nonce.?);
                    return response.send(io, "{\"error\":\"use_dpop_nonce\"}");
                }
                return response.send(io, "{\"error\":\"invalid_dpop_proof\"}");
            };
            p.proofs += 1;
            const encoded = try arena.alloc(u8, std.base64.url_safe_no_pad.Encoder.calcSize(32));
            jkt = std.base64.url_safe_no_pad.Encoder.encode(encoded, &proved.thumbprint);
        }
        const grant = field(arena, body, "grant_type") orelse "";
        if (std.mem.eql(u8, grant, "urn:ietf:params:oauth:grant-type:jwt-bearer")) return jwtBearer(p, io, arena, request, body, response);
        const refreshing = std.mem.eql(u8, grant, "refresh_token");
        if (refreshing) {
            p.refreshed_as = try std.mem.print(&p.refreshed_as_buffer, "{s}", .{field(arena, body, "client_id") orelse ""});
            p.refreshed_with = try std.mem.print(&p.refreshed_with_buffer, "{s}", .{field(arena, body, "refresh_token") orelse ""});
        }
        if (p.secret) |secret| if (!std.mem.eql(u8, field(arena, body, "client_secret") orelse "", secret)) {
            response.status = .unauthorized;
            return response.send(io, "{\"error\":\"invalid_client\"}");
        };
        if (p.forgotten) |id| if (std.mem.eql(u8, field(arena, body, "client_id") orelse "", id)) {
            response.status = .unauthorized;
            return response.send(io, "{\"error\":\"invalid_client\"}");
        };
        if (refreshing) if (p.spent) |spent| if (std.mem.eql(u8, spent, p.refreshed_with)) {
            response.status = .bad_request;
            return response.send(io, "{\"error\":\"invalid_grant\"}");
        };
        if (refreshing) p.refreshes += 1 else {
            const verifier = field(arena, body, "code_verifier") orelse "";
            const expected = oauth.pkce.challengeOf(verifier);
            if (!std.mem.eql(u8, &expected, &p.challenge) or !std.mem.eql(u8, field(arena, body, "resource") orelse "", p.resource)) {
                response.status = .bad_request;
                return response.send(io, "{\"error\":\"invalid_grant\"}");
            }
        }
        const now: i64 = @intCast(@divFloor(Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s));
        var jwt: std.Io.Writer.Allocating = .init(arena);
        if (jkt) |thumbprint| {
            try signClaims(p.gpa, io, &jwt.writer, .{ .iss = p.base, .aud = p.resource, .sub = "user-1", .client_id = "registered-1", .scope = p.scope, .exp = now + 600, .iat = now - set_back, .jti = "j", .cnf = .{ .jkt = thumbprint } });
            return response.send(io, try arena.print("{{\"access_token\":\"{s}\",\"token_type\":\"DPoP\",\"expires_in\":600}}", .{jwt.written()}));
        }
        try signClaims(p.gpa, io, &jwt.writer, .{ .iss = p.base, .aud = p.resource, .sub = "user-1", .client_id = "registered-1", .scope = p.scope, .exp = now + 600, .iat = now - set_back, .jti = "j" });
        return response.send(io, try arena.print("{{\"access_token\":\"{s}\",\"token_type\":\"Bearer\",\"expires_in\":600,\"refresh_token\":\"rt-{d}\",\"scope\":\"{s}\"}}", .{ jwt.written(), p.refreshes, p.scope }));
    }
};

/// A JWT as the grant, verified with the provider's key: an ID-JAG for
/// this server from its identity provider (`/idp`), redeemed by
/// `ema-client`, or a workload's token for this server with no client. Either way a JWT access token for the resource the
/// assertion or the request names, with the scope it carries.
fn jwtBearer(p: *Provider, io: Io, arena: std.mem.Allocator, request: *uplink.server.Request, body: []const u8, response: *uplink.server.Response) !void {
    const assertion = field(arena, body, "assertion") orelse "";
    var keys = try clearance.jwk.KeySet.parse(arena, "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"kid\":\"k1\",\"x\":\"" ++ ed25519_x ++ "\"}", .{});
    defer keys.deinit();
    const scratch = try arena.alloc(u8, clearance.jws.scratchLength(assertion.len));
    const now = Io.Clock.real.now(io);
    const Claims = struct { resource: ?[]const u8 = null, scope: ?[]const u8 = null, client_id: ?[]const u8 = null };
    var resource: []const u8 = field(arena, body, "resource") orelse "";
    var scope: []const u8 = field(arena, body, "scope") orelse "";
    _ = request;
    if (field(arena, body, "client_id")) |client_id| {
        if (!std.mem.eql(u8, client_id, "ema-client")) {
            response.status = .unauthorized;
            return response.send(io, "{\"error\":\"invalid_client\"}");
        }
        const jag = clearance.jwt.verify(Claims, assertion, keys.keys, .{ .algorithms = &.{.eddsa}, .issuer = try std.mem.concat(arena, u8, &.{ p.base, "/idp" }), .audience = p.base, .typ = "oauth-id-jag+jwt" }, now, scratch) catch {
            response.status = .bad_request;
            return response.send(io, "{\"error\":\"invalid_grant\"}");
        };
        if (!std.mem.eql(u8, jag.claims.client_id orelse "", "ema-client")) return response.send(io, "{\"error\":\"invalid_grant\"}");
        resource = jag.claims.resource orelse "";
        scope = jag.claims.scope orelse "";
    } else {
        _ = clearance.jwt.verify(void, assertion, keys.keys, .{ .algorithms = &.{.eddsa}, .audience = p.base }, now, scratch) catch {
            response.status = .bad_request;
            return response.send(io, "{\"error\":\"invalid_grant\"}");
        };
    }
    p.grants += 1;
    const seconds: i64 = @intCast(@divFloor(now.nanoseconds, std.time.ns_per_s));
    var jwt: std.Io.Writer.Allocating = .init(arena);
    try signClaims(p.gpa, io, &jwt.writer, .{ .iss = p.base, .aud = resource, .sub = "user-1", .client_id = "ema-client", .scope = scope, .exp = seconds + 600, .iat = seconds - set_back, .jti = "j" });
    return response.send(io, try arena.print("{{\"access_token\":\"{s}\",\"token_type\":\"Bearer\",\"expires_in\":600}}", .{jwt.written()}));
}

fn field(arena: std.mem.Allocator, query: []const u8, name: []const u8) ?[]const u8 {
    var it: form.Iterator = .init(query);
    while (it.next()) |pair| {
        const n = form.decode(arena.dupe(u8, pair.name) catch return null);
        if (std.mem.eql(u8, n, name)) return form.decode(arena.dupe(u8, pair.value) catch return null);
    }
    return null;
}

fn signClaims(gpa: std.mem.Allocator, io: Io, out: *std.Io.Writer, claims: anytype) !void {
    return signTyped(gpa, io, out, "at+jwt", claims);
}

fn signTyped(gpa: std.mem.Allocator, io: Io, out: *std.Io.Writer, typ: []const u8, claims: anytype) !void {
    var der: [48]u8 = undefined;
    _ = try std.fmt.hexToBytes(der[0..16], ed25519_der_prefix);
    _ = try std.base64.url_safe_no_pad.Decoder.decode(der[16..48], ed25519_d);
    const key = try cloak.PrivateKey.parse(gpa, &der, .{});
    defer key.deinit();
    try clearance.jwt.sign(gpa, io, out, .{ .kid = "k1", .typ = typ }, claims, .{ .private = .{ .alg = .eddsa, .key = key } });
}

fn read(_: *parley.Call) error{}![]const u8 {
    return "read";
}

fn write(_: *parley.Call) error{}![]const u8 {
    return "written";
}

/// `write` needs `mcp:write` beyond what every request needs.
var write_needs: Guard.Needs = .{ .scopesFn = needs };

fn needs(_: *Guard.Needs, _: std.mem.Allocator, message: ?parley.wire.Message) std.mem.Allocator.Error![]const []const u8 {
    const m = message orelse return &.{};
    if (m != .request or !std.mem.eql(u8, m.request.method, "tools/call")) return &.{};
    if (std.mem.find(u8, m.request.params orelse "", "\"name\":\"write\"") == null) return &.{};
    return &.{"mcp:write"};
}

/// Signs in as a browser would, without one: the authorization URL's
/// redirect read, not followed.
const Browser = struct {
    web: *uplink.Client,
    sign_in: Authorizer.SignIn = .{ .openFn = signIn },
};

fn signIn(s: *Authorizer.SignIn, io: Io, arena: std.mem.Allocator, url: []const u8) Authorizer.SignInError![]const u8 {
    const browser: *Browser = @alignCast(@fieldParentPtr("sign_in", s));
    var response = browser.web.send(io, .{ .url = url, .redirects = .none }) catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
        else => error.Declined,
    };
    defer response.deinit(io);
    return arena.dupe(u8, response.headers.get("Location") orelse return error.Declined);
}

/// The user does not sign in: what a program that only refreshes gives.
var declines: Authorizer.SignIn = .{ .openFn = declined };

fn declined(_: *Authorizer.SignIn, _: Io, _: std.mem.Allocator, _: []const u8) Authorizer.SignInError![]const u8 {
    return error.Declined;
}

/// One run of a program: an authorizer of its own, and a client that
/// connects to the MCP server at `url` with it.
fn run(gpa: std.mem.Allocator, io: Io, web: *uplink.Client, url: []const u8, options: Authorizer.Options) !void {
    var authorizer: Authorizer = .init(gpa, web, url, options);
    defer authorizer.deinit();
    var remote: http.Transport = .init(gpa, web, url, .{ .authorization = authorizer.authorization() });
    defer remote.deinit();
    defer remote.close(io);
    var client: parley.Client = .init(gpa, remote.transport(), .{ .info = .{ .name = "parley-test", .version = "0" }, .validator = null });
    defer client.deinit();
    try client.connect(io);
}

/// Keeps the tokens kept for `url` again with an access token the server
/// takes no more.
fn revokeKept(gpa: std.mem.Allocator, io: Io, kept: *oauth.TokenStore, issuer: []const u8, url: []const u8) !void {
    var key_buffer: [160]u8 = undefined;
    const key = try std.mem.print(&key_buffer, "{s} {s}", .{ issuer, url });
    var set = (try kept.load(gpa, io, key)) orelse return error.NothingKept;
    defer set.deinit();
    var values = set.borrow();
    values.access_token = "revoked";
    var revoked = try oauth.TokenSet.init(gpa, values);
    defer revoked.deinit();
    try kept.save(io, key, &revoked);
}

/// An MCP server with the tools `read` and `write`, its endpoint behind a
/// guard holding requests to the provider's tokens (`mcp:read`, and
/// `mcp:write` for `write`), its resource metadata served.
const Guarded = struct {
    core: parley.Server,
    listener: Io.net.Server,
    url_buffer: [64]u8,
    url: []const u8,
    location_buffer: [128]u8,
    location: []const u8,
    metadata: ResourceMetadata,
    jwks_buffer: [96]u8,
    keys: oauth.RemoteKeySet,
    verifier: oauth.bearer.Verifier,
    guard: Guard,
    endpoint: http.Endpoint,
    router: uplink.server.Router,
    server: uplink.Server,
    serving: Io.Future(uplink.Server.ServeError!void),

    fn start(g: *Guarded, gpa: std.mem.Allocator, io: Io, web: *uplink.Client, issuer: []const u8) !void {
        g.core = try .init(gpa, io, .{ .info = .{ .name = "guarded", .version = "0" }, .validator = null });
        errdefer g.core.deinit(io);
        try g.core.addTool(io, .{ .name = "read" }, read);
        try g.core.addTool(io, .{ .name = "write" }, write);
        g.listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
        errdefer g.listener.deinit(io);
        g.url = try std.mem.print(&g.url_buffer, "http://127.0.0.1:{d}/mcp", .{g.listener.socket.address.getPort()});
        var location: Io.Writer = .fixed(&g.location_buffer);
        try ResourceMetadata.location(&location, g.url);
        g.location = location.buffered();
        g.metadata = try .init(gpa, .{ .resource = g.url, .authorization_servers = &.{issuer}, .scopes_supported = &.{"mcp:read"} });
        errdefer g.metadata.deinit(gpa);
        g.keys = try oauth.RemoteKeySet.init(gpa, try std.mem.print(&g.jwks_buffer, "{s}/jwks", .{issuer}), .{});
        errdefer g.keys.deinit();
        g.verifier = .{
            .source = .{ .keys = .{ .set = &g.keys, .algorithms = &.{.eddsa} } },
            .issuer = issuer,
            .resource = g.url,
            .resource_metadata = g.location,
        };
        g.guard = .{ .verifier = &g.verifier, .web = web, .scopes = &.{"mcp:read"}, .needs = &write_needs };
        g.endpoint = .init(gpa, &g.core, .{ .access = g.guard.access() });
        errdefer g.endpoint.deinit();
        g.router = .init(gpa);
        errdefer g.router.deinit();
        try g.router.add("/mcp", g.endpoint.handler());
        try g.router.add(g.location[std.mem.find(u8, g.location, "/.well-known").?..], g.metadata.handler());
        g.server = .init(gpa, g.router.handler(), .{});
        errdefer g.server.deinit(io);
        g.serving = io.concurrent(uplink.Server.serve, .{ &g.server, io, &g.listener }) catch return error.SkipZigTest;
    }

    fn stop(g: *Guarded, io: Io) void {
        g.server.shutdown(io);
        // serve ends with the shutdown; its result is not what the test checks
        g.serving.await(io) catch {};
        g.server.deinit(io);
        g.router.deinit();
        g.endpoint.deinit();
        g.keys.deinit();
        g.metadata.deinit(g.core.gpa);
        g.listener.deinit(io);
        g.core.deinit(io);
    }
};

test "tokens kept from an earlier run that the server takes no more are refreshed for the first request" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    // What the user granted then.
    provider.scope = "mcp:read";
    provider.resource = mcp.url;

    var kept: oauth.store.Memory = .init(gpa);
    defer kept.deinit();
    {
        var key_buffer: [160]u8 = undefined;
        var set = try oauth.TokenSet.init(gpa, .{ .access_token = "revoked", .refresh_token = "rt", .scope = "mcp:read", .client_id = "registered-1" });
        defer set.deinit();
        try kept.store.save(io, try std.mem.print(&key_buffer, "{s} {s}", .{ provider.base, mcp.url }), &set);
    }
    // With no way to sign in: the tokens kept are all there is.
    try run(gpa, io, &web, mcp.url, .{
        .grant = .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
        .registered = &.{.{ .issuer = null, .client_id = "registered-1" }},
        .store = &kept.store,
    });
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try expect.equal(@as(u32, 1), provider.refreshes);
    try expect.equal(@as(u32, 0), provider.sign_ins);
}

test "a second run refreshes as the client of the first" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    var kept: oauth.store.Memory = .init(gpa);
    defer kept.deinit();
    var browser: Browser = .{ .web = &web };
    try run(gpa, io, &web, mcp.url, .{
        .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } },
        .store = &kept.store,
    });
    try revokeKept(gpa, io, &kept.store, provider.base, mcp.url);
    // The second only refreshes: it registers nothing, and no user signs in.
    try run(gpa, io, &web, mcp.url, .{
        .grant = .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
        .store = &kept.store,
    });
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try expect.equal(@as(u32, 1), provider.registrations);
    try expect.equal(@as(u32, 1), provider.sign_ins);
    try expect.equal(@as(u32, 1), provider.refreshes);
    try testing.expectEqualStrings("registered-1", provider.refreshed_as);
}

test "tokens kept by a run that had a DPoP key are passed over by one that has none: the user signs in, once" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    // In date, and past it.
    for ([_]?i64{ null, 1 }, 1..) |expires_at, sign_ins| {
        var kept: oauth.store.Memory = .init(gpa);
        defer kept.deinit();
        {
            var key_buffer: [160]u8 = undefined;
            var set = try oauth.TokenSet.init(gpa, .{ .access_token = "bound", .token_type = .dpop, .refresh_token = "rt", .expires_at = expires_at, .scope = "mcp:read", .client_id = "registered-1" });
            defer set.deinit();
            try kept.store.save(io, try std.mem.print(&key_buffer, "{s} {s}", .{ provider.base, mcp.url }), &set);
        }
        var browser: Browser = .{ .web = &web };
        const options: Authorizer.Options = .{
            .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } },
            .store = &kept.store,
        };
        // The second run has the tokens the first signed in for.
        for (0..2) |_| try run(gpa, io, &web, mcp.url, options);
        provider.mutex.lockUncancelable(io);
        defer provider.mutex.unlock(io);
        try expect.equal(@as(u32, @intCast(sign_ins)), provider.sign_ins); // safe: two at most
        try expect.equal(@as(u32, 0), provider.refreshes);
    }
}

test "a second run whose first was given a secret is refused the refresh, registers and signs in" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    provider.secret = "s3cret";
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    var kept: oauth.store.Memory = .init(gpa);
    defer kept.deinit();
    var browser: Browser = .{ .web = &web };
    const options: Authorizer.Options = .{
        .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } },
        .store = &kept.store,
    };
    try run(gpa, io, &web, mcp.url, options);
    try revokeKept(gpa, io, &kept.store, provider.base, mcp.url);
    try run(gpa, io, &web, mcp.url, options);
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try testing.expectEqualStrings("registered-1", provider.refreshed_as);
    try expect.equal(@as(u32, 0), provider.refreshes);
    try expect.equal(@as(u32, 2), provider.registrations);
    try expect.equal(@as(u32, 2), provider.sign_ins);
}

test "a client the server knows no more, or whose secret has expired, is registered again in the same run" {
    const gpa = testing.allocator;
    const io = testing.io;
    const Case = struct { secret: ?[]const u8, expires_at: i64 = 0, forgotten: ?[]const u8 = null, registrations: u32 };
    for ([_]Case{
        .{ .secret = null, .forgotten = "registered-1", .registrations = 2 },
        .{ .secret = "s3cret", .forgotten = "registered-1", .registrations = 2 },
        .{ .secret = "s3cret", .expires_at = 1, .registrations = 2 },
        .{ .secret = "s3cret", .expires_at = std.math.maxInt(i64), .registrations = 1 },
        .{ .secret = "s3cret", .registrations = 1 },
    }) |case| {
        var provider: Provider = undefined;
        try provider.start(io);
        defer provider.stop(io);
        provider.secret = case.secret;
        provider.secret_expires_at = case.expires_at;
        var web: uplink.Client = .init(gpa, .{});
        defer web.deinit(io);
        var mcp: Guarded = undefined;
        try mcp.start(gpa, io, &web, provider.base);
        defer mcp.stop(io);
        var browser: Browser = .{ .web = &web };
        var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{ .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } } });
        defer authorizer.deinit();
        const auth = authorizer.authorization();
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        try testing.expect(try auth.refused(io, null, 401, &.{"Bearer"}));
        {
            provider.mutex.lockUncancelable(io);
            defer provider.mutex.unlock(io);
            provider.forgotten = case.forgotten;
        }
        // The server takes the tokens no more.
        const sent = (try auth.credentials(io, arena, "POST", mcp.url)).?;
        try testing.expect(try auth.refused(io, sent.authorization, 401, &.{"Bearer"}));
        provider.mutex.lockUncancelable(io);
        defer provider.mutex.unlock(io);
        try expect.equal(case.registrations, provider.registrations);
        // Signed in again only as the new client: the one still known refreshes.
        try expect.equal(case.registrations, provider.sign_ins);
        try expect.equal(@as(u32, if (case.registrations == 1) 1 else 0), provider.refreshes);
    }
}

test "a server that registers the client for a key or a certificate it has none of: the refusal stands, and says so" {
    const gpa = testing.allocator;
    const io = testing.io;
    for ([_][]const u8{ "tls_client_auth", "self_signed_tls_client_auth", "private_key_jwt" }) |method| {
        var provider: Provider = undefined;
        try provider.start(io);
        defer provider.stop(io);
        provider.secret = "s3cret";
        provider.registered_method = method;
        var web: uplink.Client = .init(gpa, .{});
        defer web.deinit(io);
        var mcp: Guarded = undefined;
        try mcp.start(gpa, io, &web, provider.base);
        defer mcp.stop(io);
        var browser: Browser = .{ .web = &web };
        var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{ .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } } });
        defer authorizer.deinit();
        try testing.expect(!try authorizer.authorization().refused(io, null, 401, &.{"Bearer"}));
        try expect.equal(@as(?anyerror, error.NoAuthMethod), authorizer.failure(io));
        provider.mutex.lockUncancelable(io);
        defer provider.mutex.unlock(io);
        try expect.equal(@as(u32, 1), provider.registrations);
        try expect.equal(@as(u32, 0), provider.sign_ins);
    }
}

test "tokens kept for another client than the one registered beforehand are not refreshed" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    var kept: oauth.store.Memory = .init(gpa);
    defer kept.deinit();
    var browser: Browser = .{ .web = &web };
    var options: Authorizer.Options = .{
        .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } },
        .store = &kept.store,
    };
    try run(gpa, io, &web, mcp.url, options);
    try revokeKept(gpa, io, &kept.store, provider.base, mcp.url);
    const beforehand = [_]Authorizer.Credentials{.{ .issuer = provider.base, .client_id = "beforehand" }};
    options.registered = &beforehand;
    try run(gpa, io, &web, mcp.url, options);
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try testing.expectEqualStrings("", provider.refreshed_as);
    try expect.equal(@as(u32, 1), provider.registrations);
    try expect.equal(@as(u32, 2), provider.sign_ins);
}

/// Keeps tokens for `url` in `store` that have expired, with the refresh
/// token `rt`.
fn keepExpired(io: Io, store: *oauth.TokenStore, issuer: []const u8, url: []const u8) !void {
    var key_buffer: [160]u8 = undefined;
    var set = try oauth.TokenSet.init(testing.allocator, .{ .access_token = "expired", .refresh_token = "rt", .expires_at = 1, .scope = "mcp:read", .client_id = "registered-1" });
    defer set.deinit();
    try store.save(io, try std.mem.print(&key_buffer, "{s} {s}", .{ issuer, url }), &set);
}

/// Keeps in `store` what another program that shares it got for the set there:
/// the access token `other`, which expires at `expires_at`, and `rt-other`.
fn keepOther(io: Io, store: *oauth.TokenStore, issuer: []const u8, url: []const u8, expires_at: ?i64) !void {
    var key_buffer: [160]u8 = undefined;
    var set = try oauth.TokenSet.init(testing.allocator, .{ .access_token = "other", .refresh_token = "rt-other", .expires_at = expires_at, .scope = "mcp:read", .client_id = "registered-1" });
    defer set.deinit();
    try store.save(io, try std.mem.print(&key_buffer, "{s} {s}", .{ issuer, url }), &set);
}

/// Keeps tokens for `url` in `store` that do not expire: the access token
/// `live`, and the refresh token `rt`.
fn keepLive(io: Io, store: *oauth.TokenStore, issuer: []const u8, url: []const u8) !void {
    var key_buffer: [160]u8 = undefined;
    var set = try oauth.TokenSet.init(testing.allocator, .{ .access_token = "live", .refresh_token = "rt", .scope = "mcp:read", .client_id = "registered-1" });
    defer set.deinit();
    try store.save(io, try std.mem.print(&key_buffer, "{s} {s}", .{ issuer, url }), &set);
}

/// The refresh token `store` keeps for `url` is `expected`.
fn expectKept(io: Io, store: *oauth.TokenStore, issuer: []const u8, url: []const u8, expected: []const u8) !void {
    var key_buffer: [160]u8 = undefined;
    var set = (try store.load(testing.allocator, io, try std.mem.print(&key_buffer, "{s} {s}", .{ issuer, url }))) orelse return error.NothingKept;
    defer set.deinit();
    try testing.expectEqualStrings(expected, set.refresh_token.?);
}

/// A request's refusal handed to an authorizer, on a task of its own.
const Refusal = struct {
    /// Whether the request is sent again.
    again: http.Transport.Authorization.Error!bool = false,

    fn hand(r: *Refusal, io: Io, auth: *http.Transport.Authorization) void {
        r.again = auth.refused(io, null, 401, &.{"Bearer"});
    }
};

/// Cancels a task from one of its own, which waits as long as the cancel does.
const Cancel = struct {
    over: Io.Event = .unset,

    fn run(c: *Cancel, io: Io, task: *Io.Future(void)) void {
        task.cancel(io);
        c.over.set(io);
    }

    /// Fails if the canceled task has ended: a cancel it met ends it well
    /// within this.
    fn expectWaiting(c: *Cancel, io: Io) !void {
        try expect.failure(error.Timeout, c.over.waitTimeout(io, .{ .duration = .{ .raw = .fromMilliseconds(100), .clock = .awake } }));
    }
};

test "a cancel while the server answers a refresh waits until the new tokens are in use and saved" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    provider.go = .unset;
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    provider.scope = "mcp:read";
    provider.resource = mcp.url;
    var kept: oauth.store.Memory = .init(gpa);
    defer kept.deinit();
    try keepExpired(io, &kept.store, provider.base, mcp.url);
    var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{
        .grant = .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
        .store = &kept.store,
    });
    defer authorizer.deinit();
    const auth = authorizer.authorization();

    var refusal: Refusal = .{};
    var refreshing = io.concurrent(Refusal.hand, .{ &refusal, io, auth }) catch return error.SkipZigTest;
    defer refreshing.cancel(io); // canceled below, unless the test ended before
    var cancel: Cancel = .{};
    var canceling: ?Io.Future(void) = null;
    defer if (canceling) |*task| task.await(io);
    defer provider.go.set(io); // before the waits for both, however the test ends
    try provider.asked.wait(io);
    canceling = io.concurrent(Cancel.run, .{ &cancel, io, &refreshing }) catch return error.SkipZigTest;
    try cancel.expectWaiting(io);
    provider.go.set(io);
    canceling.?.await(io);

    try testing.expect(try refusal.again);
    try expect.equal(@as(?anyerror, null), authorizer.failure(io));
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const sent = (try auth.credentials(io, arena_state.allocator(), "POST", mcp.url)).?;
    try testing.expect(!std.mem.eql(u8, sent.authorization, "Bearer expired"));
    try expectKept(io, &kept.store, provider.base, mcp.url, "rt-1");
}

test "a token endpoint that never answers costs a refresh its exchange, or the shorter fetch timeout, a cancel pending" {
    const gpa = testing.allocator;
    const io = testing.io;
    // In seconds: `Options.exchange`, `Options.fetch`'s timeout, and when
    // the refresh ends.
    const cases = [_]struct { exchange: ?i64, fetch: ?i64, ends: i64 }{
        .{ .exchange = 20, .fetch = null, .ends = 20 },
        .{ .exchange = 20, .fetch = 5, .ends = 5 },
        .{ .exchange = 20, .fetch = 60, .ends = 20 },
        .{ .exchange = null, .fetch = 60, .ends = 60 },
    };
    for (cases) |case| {
        var provider: Provider = undefined;
        try provider.start(io);
        defer provider.stop(io);
        provider.go = .unset;
        // The authorizer's time, which only this test moves.
        var clock: shakedown.Clock = .init(io, .{});
        const timed = clock.io();
        var web: uplink.Client = .init(gpa, .{});
        defer web.deinit(timed);
        var verifying: uplink.Client = .init(gpa, .{});
        defer verifying.deinit(io);
        var mcp: Guarded = undefined;
        try mcp.start(gpa, io, &verifying, provider.base);
        defer mcp.stop(io);
        var kept: oauth.store.Memory = .init(gpa);
        defer kept.deinit();
        try keepExpired(timed, &kept.store, provider.base, mcp.url);
        var options: Authorizer.Options = .{
            .grant = .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
            .store = &kept.store,
            .exchange = if (case.exchange) |seconds| .fromSeconds(seconds) else null,
        };
        if (case.fetch) |seconds| options.fetch.timeout = .{ .duration = .{ .raw = .fromSeconds(seconds), .clock = .awake } };
        var authorizer: Authorizer = .init(gpa, &web, mcp.url, options);
        defer authorizer.deinit();

        var refusal: Refusal = .{};
        var refreshing = io.concurrent(Refusal.hand, .{ &refusal, timed, authorizer.authorization() }) catch return error.SkipZigTest;
        defer refreshing.cancel(io); // canceled below, unless the test ended before
        var cancel: Cancel = .{};
        var canceling: ?Io.Future(void) = null;
        defer if (canceling) |*task| task.await(io);
        defer provider.go.set(io); // before the waits for both, however the test ends
        try provider.asked.wait(io);
        canceling = io.concurrent(Cancel.run, .{ &cancel, io, &refreshing }) catch return error.SkipZigTest;
        try cancel.expectWaiting(io);
        // A second short of its end the refresh still waits, with a timer set.
        clock.advance(.fromSeconds(case.ends - 1));
        try clock.awaitArmed(1, .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } });
        clock.advance(.fromSeconds(1));
        canceling.?.await(io);

        try testing.expect(!try refusal.again);
        try expect.equal(@as(?anyerror, error.TimedOut), authorizer.failure(io));
        try expectKept(timed, &kept.store, provider.base, mcp.url, "rt");
    }
}

/// A store in memory that can be read, and written only while it is not
/// `down`.
const Unwritable = struct {
    store: oauth.TokenStore = .{ .loadFn = load, .saveFn = save, .forgetFn = forget },
    memory: *oauth.store.Memory,
    down: bool = true,
    /// Whether it cannot be read either.
    unreadable: bool = false,
    /// Saves asked of it, failed or not.
    saves: u32 = 0,

    fn load(s: *oauth.TokenStore, gpa: std.mem.Allocator, io: Io, key: []const u8) oauth.store.LoadError!?oauth.TokenSet {
        const u: *Unwritable = @fieldParentPtr("store", s);
        if (u.unreadable) return error.Unavailable;
        return u.memory.store.load(gpa, io, key);
    }

    fn save(s: *oauth.TokenStore, io: Io, key: []const u8, set: *const oauth.TokenSet) oauth.store.SaveError!void {
        const u: *Unwritable = @fieldParentPtr("store", s);
        u.saves += 1;
        if (u.down) return error.Unavailable;
        return u.memory.store.save(io, key, set);
    }

    fn forget(s: *oauth.TokenStore, io: Io, key: []const u8) Io.Cancelable!void {
        const u: *Unwritable = @fieldParentPtr("store", s);
        return u.memory.store.forget(io, key);
    }
};

test "new tokens the store fails to save stay in use, and the authorizer's failure is the store's until some are saved" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    var memory: oauth.store.Memory = .init(gpa);
    defer memory.deinit();
    var kept: Unwritable = .{ .memory = &memory };
    var browser: Browser = .{ .web = &web };
    var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{
        .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } },
        .store = &kept.store,
    });
    defer authorizer.deinit();
    const auth = authorizer.authorization();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A sign-in's tokens, then a refresh's: each is what the next refresh
    // starts from, saved or not.
    try testing.expect(try auth.refused(io, null, 401, &.{"Bearer"}));
    try expect.equal(@as(?anyerror, error.Unavailable), authorizer.failure(io));
    const signed_in = (try auth.credentials(io, arena, "POST", mcp.url)).?;
    try testing.expect(try auth.refused(io, signed_in.authorization, 401, &.{"Bearer"}));
    try provider.expectRefreshedWith(io, "rt-0");
    try expect.equal(@as(?anyerror, error.Unavailable), authorizer.failure(io));
    try expect.failure(error.NothingKept, expectKept(io, &memory.store, provider.base, mcp.url, ""));

    kept.down = false;
    const refreshed = (try auth.credentials(io, arena, "POST", mcp.url)).?;
    try testing.expect(try auth.refused(io, refreshed.authorization, 401, &.{"Bearer"}));
    try provider.expectRefreshedWith(io, "rt-1");
    try expect.equal(@as(?anyerror, null), authorizer.failure(io));
    try expectKept(io, &memory.store, provider.base, mcp.url, "rt-2");
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try expect.equal(@as(u32, 1), provider.sign_ins);
}

/// A client whose kept tokens have expired and are refreshed on a clock only
/// the test moves, with a store that saves nothing until the test says so.
const Unsaved = struct {
    provider: Provider,
    clock: shakedown.Clock,
    web: uplink.Client,
    verifying: uplink.Client,
    mcp: Guarded,
    memory: oauth.store.Memory,
    kept: Unwritable,
    authorizer: Authorizer,
    arena: std.heap.ArenaAllocator,

    /// The authorizer has refreshed the tokens kept, `rt`, and the store has
    /// failed to save the new ones, `rt-1`.
    fn start(u: *Unsaved, io: Io) !void {
        const gpa = testing.allocator;
        try u.provider.start(io);
        errdefer u.provider.stop(io);
        u.clock = .init(io, .{});
        const timed = u.clock.io();
        u.web = .init(gpa, .{});
        errdefer u.web.deinit(timed);
        u.verifying = .init(gpa, .{});
        errdefer u.verifying.deinit(io);
        try u.mcp.start(gpa, io, &u.verifying, u.provider.base);
        errdefer u.mcp.stop(io);
        u.provider.scope = "mcp:read";
        u.provider.resource = u.mcp.url;
        u.memory = .init(gpa);
        errdefer u.memory.deinit();
        try keepExpired(timed, &u.memory.store, u.provider.base, u.mcp.url);
        u.kept = .{ .memory = &u.memory };
        u.authorizer = .init(gpa, &u.web, u.mcp.url, .{
            .grant = .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
            .store = &u.kept.store,
        });
        errdefer u.authorizer.deinit();
        u.arena = .init(gpa);
        errdefer u.arena.deinit();
        try testing.expect(try u.authorizer.authorization().refused(timed, null, 401, &.{"Bearer"}));
        try expect.equal(@as(u32, 1), u.kept.saves);
    }

    fn stop(u: *Unsaved, io: Io) void {
        u.arena.deinit();
        u.authorizer.deinit();
        u.memory.deinit();
        u.mcp.stop(io);
        u.verifying.deinit(io);
        u.web.deinit(u.clock.io());
        u.provider.stop(io);
    }

    /// Begins a request, which carries the tokens in use: the store has been
    /// asked for `saves` in all, and the authorizer's failure is `failure`.
    fn expectRequest(u: *Unsaved, saves: u32, failure: ?anyerror) !void {
        const timed = u.clock.io();
        const sent = (try u.authorizer.authorization().credentials(timed, u.arena.allocator(), "POST", u.mcp.url)).?;
        try testing.expect(!std.mem.eql(u8, sent.authorization, "Bearer expired"));
        try expect.equal(saves, u.kept.saves);
        try expect.equal(failure, u.authorizer.failure(timed));
    }

    fn expectStored(u: *Unsaved, refresh_token: []const u8) !void {
        try expectKept(u.clock.io(), &u.memory.store, u.provider.base, u.mcp.url, refresh_token);
    }
};

test "tokens the store failed to save are saved by the next request, and while that fails by one request in 30 seconds" {
    const io = testing.io;
    var u: Unsaved = undefined;
    try u.start(io);
    defer u.stop(io);
    try u.expectRequest(2, error.Unavailable);
    // However many requests there are, the store is asked no sooner.
    for (0..3) |_| try u.expectRequest(2, error.Unavailable);
    u.clock.advance(.fromSeconds(29));
    try u.expectRequest(2, error.Unavailable);
    u.clock.advance(.fromSeconds(1));
    try u.expectRequest(3, error.Unavailable);
    try u.expectStored("rt");

    u.kept.down = false;
    try u.expectRequest(3, error.Unavailable);
    u.clock.advance(.fromSeconds(30));
    try u.expectRequest(4, null);
    try u.expectStored("rt-1");
    // Saved, they are saved no more.
    u.clock.advance(.fromSeconds(30));
    try u.expectRequest(4, null);
}

test "tokens the store failed to save are not saved over the set another program saved since" {
    const io = testing.io;
    var u: Unsaved = undefined;
    try u.start(io);
    defer u.stop(io);
    try keepOther(u.clock.io(), &u.memory.store, u.provider.base, u.mcp.url, null);
    u.kept.down = false;
    try u.expectRequest(1, null);
    try u.expectStored("rt-other");
}

test "tokens the store failed to save are refused: the older set the store still holds is not taken for another program's" {
    const io = testing.io;
    var u: Unsaved = undefined;
    try u.start(io);
    defer u.stop(io);
    const timed = u.clock.io();
    const auth = u.authorizer.authorization();
    const sent = (try auth.credentials(timed, u.arena.allocator(), "POST", u.mcp.url)).?;
    u.provider.spent = "rt-1";
    try testing.expect(!try auth.refused(timed, sent.authorization, 401, &.{"Bearer"}));
    try expect.equal(@as(?anyerror, error.Declined), u.authorizer.failure(timed));
    try u.provider.expectRefreshedWith(io, "rt-1");
}

test "a refresh token refused because another program renewed it: the set that program saved is used, and a user signs in only without one" {
    const gpa = testing.allocator;
    const io = testing.io;
    const Case = struct {
        /// What the store holds once the server refuses `rt`.
        stored: enum { live, expired, the_refused, none, unreadable },
        /// Whether the request is sent again; if not, the failure.
        failure: ?anyerror,
        /// The refresh token the server saw last.
        refreshed_with: []const u8,
    };
    const cases = [_]Case{
        .{ .stored = .live, .failure = null, .refreshed_with = "rt" },
        .{ .stored = .expired, .failure = null, .refreshed_with = "rt-other" },
        .{ .stored = .the_refused, .failure = error.Declined, .refreshed_with = "rt" },
        .{ .stored = .none, .failure = error.Declined, .refreshed_with = "rt" },
        .{ .stored = .unreadable, .failure = error.Unavailable, .refreshed_with = "rt" },
    };
    for (cases) |case| {
        errdefer std.debug.print("the store: {t}\n", .{case.stored});
        var provider: Provider = undefined;
        try provider.start(io);
        defer provider.stop(io);
        provider.spent = "rt";
        // The authorizer's time, which stands still.
        var clock: shakedown.Clock = .init(io, .{});
        const timed = clock.io();
        var web: uplink.Client = .init(gpa, .{});
        defer web.deinit(timed);
        var verifying: uplink.Client = .init(gpa, .{});
        defer verifying.deinit(io);
        var mcp: Guarded = undefined;
        try mcp.start(gpa, io, &verifying, provider.base);
        defer mcp.stop(io);
        provider.scope = "mcp:read";
        provider.resource = mcp.url;
        var memory: oauth.store.Memory = .init(gpa);
        defer memory.deinit();
        var kept: Unwritable = .{ .memory = &memory, .down = false };
        var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{
            .grant = .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
            .store = &kept.store,
        });
        defer authorizer.deinit();
        const auth = authorizer.authorization();
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        // This program takes the set both start from.
        try keepLive(timed, &memory.store, provider.base, mcp.url);
        try testing.expect(try auth.refused(timed, null, 401, &.{"Bearer"}));
        const first = (try auth.credentials(timed, arena, "POST", mcp.url)).?;
        try testing.expectEqualStrings("Bearer live", first.authorization);
        switch (case.stored) {
            .live => try keepOther(timed, &memory.store, provider.base, mcp.url, null),
            .expired => try keepOther(timed, &memory.store, provider.base, mcp.url, 1),
            .the_refused => {},
            .none => try memory.store.forget(timed, try arena.print("{s} {s}", .{ provider.base, mcp.url })),
            .unreadable => kept.unreadable = true,
        }

        try expect.equal(case.failure == null, try auth.refused(timed, first.authorization, 401, &.{"Bearer"}));
        try expect.equal(case.failure, authorizer.failure(timed));
        try provider.expectRefreshedWith(io, case.refreshed_with);
        const then = (try auth.credentials(timed, arena, "POST", mcp.url)).?;
        switch (case.stored) {
            .live => try testing.expectEqualStrings("Bearer other", then.authorization),
            .expired => try expectKept(timed, &memory.store, provider.base, mcp.url, "rt-1"),
            .the_refused, .none, .unreadable => try testing.expectEqualStrings("Bearer live", then.authorization),
        }
    }
}

test "a client signs in when the server asks, and steps up for a tool that needs more scope" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);

    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    const url = mcp.url;

    // The client: no token at first, a sign-in on the first 401.
    var browser: Browser = .{ .web = &web };
    var authorizer: Authorizer = .init(gpa, &web, url, .{
        .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } },
    });
    defer authorizer.deinit();
    var remote: http.Transport = .init(gpa, &web, url, .{ .authorization = authorizer.authorization() });
    defer remote.deinit();
    defer remote.close(io);
    var client: parley.Client = .init(gpa, remote.transport(), .{ .info = .{ .name = "parley-test", .version = "0" }, .validator = null });
    defer client.deinit();
    try client.connect(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    _ = try client.list(io, arena, "tools/list", null, null);
    _ = try client.callTool(io, arena, "read", .{}, null);
    provider.mutex.lockUncancelable(io);
    try expect.equal(@as(u32, 1), provider.sign_ins);
    try expect.equal(@as(u32, 1), provider.registrations);
    try testing.expect(provider.application_type_named);
    // Everything the resource lists, and a refresh token where the server
    // gives them; the resource named as its metadata names it.
    try testing.expectEqualStrings("mcp:read offline_access", provider.scope);
    try testing.expectEqualStrings(url, provider.resource);
    provider.mutex.unlock(io);

    // A tool that needs a scope the token lacks: a 403, and a step-up that
    // keeps what was granted.
    _ = try client.callTool(io, arena, "write", .{}, null);
    provider.mutex.lockUncancelable(io);
    try expect.equal(@as(u32, 2), provider.sign_ins);
    try expect.equal(@as(u32, 1), provider.registrations);
    try testing.expectEqualStrings("mcp:read offline_access mcp:write", provider.scope);
    provider.mutex.unlock(io);
}

fn idToken(_: *Authorizer.TokenSource, _: Io, _: std.mem.Allocator) Authorizer.SourceError![]const u8 {
    return "id-token-u1";
}

/// A workload's token, as its platform gives it.
const Workload = struct {
    token: []const u8,
    source: Authorizer.TokenSource = .{ .getFn = workloadToken },
};

fn workloadToken(s: *Authorizer.TokenSource, _: Io, _: std.mem.Allocator) Authorizer.SourceError![]const u8 {
    const w: *Workload = @alignCast(@fieldParentPtr("source", s));
    return w.token;
}

/// RFC 8037 A.1's key as a private JWK: the client's DPoP key.
const dpop_jwk = "{\"kty\":\"OKP\",\"crv\":\"Ed25519\",\"d\":\"" ++ ed25519_d ++ "\",\"x\":\"" ++ ed25519_x ++ "\"}";

/// A client with a DPoP key signs in and calls a tool, then steps up for one
/// that needs more scope; the token endpoint and the MCP server take proofs of
/// it, and, with `nonces`, each asks for its own.
fn dpopRound(nonces: bool) !void {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    provider.dpop = if (nonces) .nonce else .proof;
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    // A proof is taken once: a request's is checked once, whatever scopes
    // its message needs.
    var replay: clearance.jwt.MemoryReplay = try .init(gpa, 64);
    defer replay.deinit();
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    // Set before the first request, so the server's tasks see it.
    mcp.verifier.dpop = .{ .algorithms = &.{.eddsa}, .replay = &replay.replay, .nonce = if (nonces) "rs-nonce" else null };
    mcp.verifier.leeway = .fromSeconds(set_back);

    var private = try clearance.jwk.PrivateKey.parse(gpa, dpop_jwk, .{});
    defer private.deinit();
    var session: oauth.dpop.Session = .init(try .fromJwk(&private, .eddsa));
    var browser: Browser = .{ .web = &web };
    var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{ .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } }, .dpop = &session });
    defer authorizer.deinit();
    var remote: http.Transport = .init(gpa, &web, mcp.url, .{ .authorization = authorizer.authorization() });
    defer remote.deinit();
    defer remote.close(io);
    var client: parley.Client = .init(gpa, remote.transport(), .{ .info = .{ .name = "parley-test", .version = "0" }, .validator = null });
    defer client.deinit();
    try client.connect(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    _ = try client.callTool(io, arena_state.allocator(), "read", .{}, null);
    {
        provider.mutex.lockUncancelable(io);
        defer provider.mutex.unlock(io);
        try expect.equal(@as(u32, 1), provider.proofs);
        try expect.equal(@as(u32, if (nonces) 1 else 0), provider.nonces_asked);
    }
    // The MCP server challenges with both schemes, and names the scope in
    // the DPoP one, by which the token came.
    _ = try client.callTool(io, arena_state.allocator(), "write", .{}, null);
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try expect.equal(@as(u32, 2), provider.sign_ins);
    try expect.equal(@as(u32, 2), provider.proofs);
    try testing.expectEqualStrings("mcp:read offline_access mcp:write", provider.scope);
}

test "a DPoP-bound token: a proof at the token endpoint and on every request to the MCP server" {
    try dpopRound(false);
}

test "DPoP nonces: the token endpoint's and the MCP server's each asked for, and each sent back" {
    try dpopRound(true);
}

test "a resource that challenges with DPoP alone (RFC 9449 §7.1) is answered: tokens got, bound to the key" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    provider.dpop = .proof;
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);
    mcp.verifier.dpop = .{ .algorithms = &.{.eddsa}, .replay = null };
    mcp.verifier.leeway = .fromSeconds(set_back);

    var private = try clearance.jwk.PrivateKey.parse(gpa, dpop_jwk, .{});
    defer private.deinit();
    var session: oauth.dpop.Session = .init(try .fromJwk(&private, .eddsa));
    var browser: Browser = .{ .web = &web };
    var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{ .grant = .{ .authorization_code = .{ .sign_in = &browser.sign_in, .client_name = "parley-test" } }, .dpop = &session });
    defer authorizer.deinit();
    const auth = authorizer.authorization();
    // The first request's refusal, as MCP's conformance server writes it: no Bearer challenge.
    try testing.expect(try auth.refused(io, null, 401, &.{"DPoP algs=\"EdDSA\""}));
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const sent = (try auth.credentials(io, arena_state.allocator(), "POST", mcp.url)).?;
    try testing.expect(std.mem.startsWith(u8, sent.authorization, "DPoP "));
    try testing.expect(sent.dpop != null);
}

test "a token or a proof made further ahead of the server's clock than its leeway is refused" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    // The MCP server's time, which only this test moves.
    var clock: shakedown.Clock = .init(io, .{});
    const timed = clock.io();
    const now = Io.Clock.real.now(timed);
    const now_s: i64 = @intCast(@divExact(now.nanoseconds, std.time.ns_per_s));
    var verifying: uplink.Client = .init(gpa, .{});
    defer verifying.deinit(timed);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, timed, &verifying, provider.base);
    defer mcp.stop(timed);
    mcp.verifier.dpop = .{ .algorithms = &.{.eddsa}, .replay = null };
    mcp.verifier.leeway = .fromSeconds(set_back);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var private = try clearance.jwk.PrivateKey.parse(gpa, dpop_jwk, .{});
    defer private.deinit();
    var session: oauth.dpop.Session = .init(try .fromJwk(&private, .eddsa));
    var jkt: [43]u8 = undefined;
    _ = clearance.base64url.encodeInto(&jkt, &session.thumbprint());

    // Seconds each is made ahead of the server's clock.
    const Case = struct { token: i64 = 0, proof: i64 = 0, admitted: bool };
    for ([_]Case{
        .{ .admitted = true },
        .{ .token = set_back, .admitted = true },
        .{ .token = set_back + 1, .admitted = false },
        .{ .proof = set_back, .admitted = true },
        .{ .proof = set_back + 1, .admitted = false },
    }) |case| {
        errdefer std.debug.print("the token {d} s ahead, the proof {d} s\n", .{ case.token, case.proof });
        var token: Io.Writer.Allocating = .init(gpa);
        defer token.deinit();
        try signClaims(gpa, io, &token.writer, .{ .iss = provider.base, .aud = mcp.url, .sub = "user-1", .client_id = "registered-1", .scope = "mcp:read", .exp = now_s + 600, .iat = now_s + case.token, .jti = "j", .cnf = .{ .jkt = @as([]const u8, &jkt) } });
        var set = try oauth.TokenSet.init(gpa, .{ .access_token = token.written(), .token_type = .dpop });
        defer set.deinit();
        clock.stepReal(now.addDuration(.fromSeconds(case.proof)));
        var headers = try session.headers(gpa, timed, "POST", mcp.url, &set);
        defer headers.deinit();
        clock.stepReal(now);
        var response = try web.send(io, .{ .method = .post, .url = mcp.url, .headers = &.{
            .{ .name = "Authorization", .value = headers.authorization.expose() },
            .{ .name = "DPoP", .value = headers.dpop },
        }, .body = .{ .bytes = "{}" } });
        defer response.deinit(io);
        // One admitted goes on to the endpoint, which has its own to say of the body.
        const challenge = response.headers.get("WWW-Authenticate");
        try expect.equal(case.admitted, response.status != .unauthorized);
        try expect.equal(case.admitted, challenge == null);
        if (challenge) |c| try testing.expect(std.mem.find(u8, c, "too_old") != null);
    }
}

test "enterprise-managed authorization: no sign-in; the identity provider's ID-JAG redeemed, again for a step-up" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);

    var issuer_buffer: [96]u8 = undefined;
    const idp = try std.mem.print(&issuer_buffer, "{s}/idp", .{provider.base});
    var endpoint_buffer: [96]u8 = undefined;
    var id_token: Authorizer.TokenSource = .{ .getFn = idToken };
    var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{
        .grant = .{ .enterprise = .{
            .issuer = idp,
            .token_endpoint = try std.mem.print(&endpoint_buffer, "{s}/token", .{idp}),
            .client = .{ .issuer = idp, .client_id = "idp-app" },
            .subject = &id_token,
        } },
        .registered = &.{.{ .issuer = provider.base, .client_id = "ema-client" }},
    });
    defer authorizer.deinit();
    var remote: http.Transport = .init(gpa, &web, mcp.url, .{ .authorization = authorizer.authorization() });
    defer remote.deinit();
    defer remote.close(io);
    var client: parley.Client = .init(gpa, remote.transport(), .{ .info = .{ .name = "parley-test", .version = "0" }, .validator = null });
    defer client.deinit();
    try client.connect(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    _ = try client.callTool(io, arena, "read", .{}, null);
    _ = try client.callTool(io, arena, "write", .{}, null);
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try expect.equal(@as(u32, 0), provider.sign_ins);
    try expect.equal(@as(u32, 0), provider.registrations);
    // One for the first 401, one for the step-up.
    try expect.equal(@as(u32, 2), provider.exchanges);
    try expect.equal(@as(u32, 2), provider.grants);
}

test "a workload's token as the grant: no client, no sign-in" {
    const gpa = testing.allocator;
    const io = testing.io;
    var provider: Provider = undefined;
    try provider.start(io);
    defer provider.stop(io);
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var mcp: Guarded = undefined;
    try mcp.start(gpa, io, &web, provider.base);
    defer mcp.stop(io);

    const now: i64 = @intCast(@divFloor(Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s));
    var workload: std.Io.Writer.Allocating = .init(gpa);
    defer workload.deinit();
    try signTyped(gpa, io, &workload.writer, "JWT", .{ .iss = "https://platform.example", .sub = "agent", .aud = provider.base, .exp = now + 600 });
    var source: Workload = .{ .token = workload.written() };
    var authorizer: Authorizer = .init(gpa, &web, mcp.url, .{
        .grant = .{ .jwt_bearer = &source.source },
    });
    defer authorizer.deinit();
    var remote: http.Transport = .init(gpa, &web, mcp.url, .{ .authorization = authorizer.authorization() });
    defer remote.deinit();
    defer remote.close(io);
    var client: parley.Client = .init(gpa, remote.transport(), .{ .info = .{ .name = "parley-test", .version = "0" }, .validator = null });
    defer client.deinit();
    try client.connect(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    _ = try client.callTool(io, arena_state.allocator(), "read", .{}, null);
    provider.mutex.lockUncancelable(io);
    defer provider.mutex.unlock(io);
    try expect.equal(@as(u32, 0), provider.sign_ins);
    try expect.equal(@as(u32, 1), provider.grants);
}

test "an authorizer is made for each grant, with what each needs" {
    const gpa = testing.allocator;
    const io = testing.io;
    var web: uplink.Client = .init(gpa, .{});
    defer web.deinit(io);
    var workload: Workload = .{ .token = "" };
    const grants = [_]Authorizer.Grant{
        .{ .authorization_code = .{ .sign_in = &declines, .client_name = "parley-test" } },
        .client_credentials,
        .{ .enterprise = .{
            .issuer = "https://idp.example",
            .client = .{ .issuer = null, .client_id = "parley-test", .authentication = .{ .secret = "kept" } },
            .subject = &workload.source,
        } },
        .{ .jwt_bearer = &workload.source },
    };
    var made: std.EnumSet(std.meta.Tag(Authorizer.Grant)) = .empty;
    for (grants) |grant| {
        var authorizer: Authorizer = .init(gpa, &web, "https://mcp.example/mcp", .{ .grant = grant });
        defer authorizer.deinit();
        try testing.expect(authorizer.failure(io) == null);
        made.insert(grant);
    }
    try testing.expect(made.eql(.full));
    // None is made without naming its grant.
    const options = @typeInfo(Authorizer.Options).@"struct";
    const named = std.meta.fieldIndex(Authorizer.Options, "grant").?;
    try testing.expect(comptime (options.field_attrs[named].default_value_ptr == null));
}
