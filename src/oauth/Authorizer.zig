//! A client's side of MCP's authorization: the bearer token a request
//! carries, and what a server's refusal of it is answered with, for
//! `parley.http.Transport` (`authorization`).
//!
//! The first request goes without a token. A 401 (or a 403 asking for more
//! scope, `insufficient_scope`) starts the work MCP lays out: the protected
//! resource's metadata, from the challenge's `resource_metadata` or the
//! well-known locations (its `resource` held to the server's URL), then its
//! authorization server's metadata, the client as that server knows it, the
//! scope to ask for, and the tokens: kept ones, a refresh, or a sign-in
//! (the authorization code flow with PKCE, the resource named). The request
//! is then sent again, once.
//!
//! The client, in MCP's order of preference: one registered beforehand with
//! that server (`Options.registered`), a client ID metadata document's URL
//! where the server takes one (`AuthorizationCode.metadata_url`), else one
//! registered now (RFC 7591), as a native or web application. Tokens are
//! refreshed as the client they were given to, and no other: kept ones whose
//! client was registered in an earlier run as that client, public, since its
//! secret is not kept. Where the server refuses that, the client registers
//! and the user signs in.
//!
//! Programs may share a store. Where the server refuses a refresh token, the
//! store is read again: what another program saved there since is used, and
//! refreshed in its turn, before a user is asked to sign in.
//!
//! A refresh token sent is spent, and the server's answer holds the next
//! one, so neither a cancel nor the store loses that answer: a cancel that
//! lands once the token is sent waits until the new tokens are in use and
//! saved (`Options.exchange` bounds the wait for the server), and new tokens
//! the store fails to save stay in use and are saved again by later requests
//! (`Options.store`), with the store's error in `failure` until they are.
//!
//! The grant (`Options.grant`): the user signing in (the authorization code
//! flow), the client on its own behalf (client credentials), MCP's
//! enterprise-managed authorization (the user's token at the enterprise's
//! identity provider exchanged there for an ID-JAG, which the authorization
//! server redeems for an access token: no sign-in), or a workload's identity
//! token as the grant (MCP's workload identity federation). A server that changes
//! (the resource names another) is a new start: nothing the old one issued
//! is sent to it. The scope: what the challenge names, else everything the
//! resource lists, with what was granted before kept (a step-up never drops
//! a scope), and `offline_access` where the server lists it and refresh
//! tokens are wanted.
const Authorizer = @This();

const std = @import("std");
const uplink = @import("uplink");
const oauth = @import("clearance.oauth");
const http = @import("parley.http");
const aegis = @import("aegis");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const TokenSet = oauth.TokenSet;
const Method = oauth.client_auth.Method;

gpa: Allocator,
web: *uplink.Client,
/// The MCP server's URL: the resource the tokens are for.
resource: []const u8,
options: Options,
/// Private: one renewal at a time, and what renewals gave.
held: aegis.BlockingGuarded(Held) = .init(.{}),
/// Private: where tokens are kept when the options name no store.
memory: oauth.store.Memory,
/// Private: the authorizer as a transport's, `authorization()`.
authorizing: http.Transport.Authorization = .{ .vtable = &.{ .credentials = credentials, .nonce = nonce, .refused = refused } },

pub const Options = struct {
    /// How tokens are got, with what that needs.
    grant: Grant,
    /// Clients registered beforehand, each with its authorization server.
    registered: []const Credentials = &.{},
    /// Where tokens are kept between runs, by the server and resource;
    /// null: in this process's memory. Outlives the authorizer.
    ///
    /// Read when the server first refuses a request, and again when it
    /// refuses a refresh token, for the set another program saved since. A
    /// store that cannot be read then leaves the refusal standing, with its
    /// error in `failure`: no one signs in for what it may hold.
    ///
    /// Tokens it fails to save stay in use, and `failure` gives its error
    /// until they are saved: by the next request, before it is sent, or else
    /// by the first one 30 seconds or more after the last such try ended. A
    /// store that keeps failing is so asked by requests at most once in 30
    /// seconds, for one load and one save, beside the save of each renewal.
    /// That request, and those that begin meanwhile, wait for as long as the
    /// store takes; no other does. What another program saved in their place
    /// stays, and ends the tries.
    store: ?*oauth.TokenStore = null,
    fetch: oauth.fetch.Options = .{},
    /// How long a refresh may take from its request to its answer, and so
    /// how long a cancel waits for it, beside the store's own time. A
    /// negative one is zero. `fetch`'s timeout ends a refresh sooner, never
    /// later.
    ///
    /// One ended so is `TimedOut`, and the tokens stay as they were. Nobody
    /// knows then whether the server took the refresh token: the next refusal
    /// sends it again, and a server that did take it may refuse it, which
    /// costs a sign-in.
    ///
    /// Null is no limit of its own: `fetch`'s timeout alone ends a refresh,
    /// and with none there a cancel waits for as long as the server takes.
    /// It is for an `Io` with no task to spare, which cannot keep a timeout
    /// and refuses a refresh that has one with `ConcurrencyUnavailable`.
    ///
    /// A name looked up by a libc that cannot be interrupted
    /// (`std.Io.Threaded` on macOS) is waited for past the limit, with
    /// nothing sent.
    exchange: ?Io.Duration = .fromSeconds(30),
    /// Ask for tokens bound to this key (RFC 9449): every token request and
    /// every request a bound token goes on carries a proof of it, and a nonce
    /// a server asks for is kept and sent. Null: bearer tokens. Tokens kept in
    /// `store` are bound to the key: keep them together. Outlives the
    /// authorizer.
    dpop: ?*oauth.dpop.Session = null,
};

pub const Grant = union(enum) {
    /// A user signs in.
    authorization_code: AuthorizationCode,
    /// The client on its own behalf, with credentials registered
    /// beforehand (`Options.registered`): a machine, no user.
    client_credentials,
    /// MCP's enterprise-managed authorization: the user's token at the
    /// identity provider exchanged for an ID-JAG (RFC 8693), redeemed with
    /// the authorization server (RFC 7523) by a client registered
    /// beforehand with both.
    enterprise: Enterprise,
    /// A JWT as the grant (RFC 7523): a workload's identity token from its
    /// platform. The client is the one registered beforehand with the
    /// server, or none: the token is the credential. The source outlives
    /// the authorizer.
    jwt_bearer: *TokenSource,
};

/// A user's sign-in, for `.authorization_code`, and the client as it
/// registers.
pub const AuthorizationCode = struct {
    /// How the user signs in. A program that only refreshes tokens kept
    /// from before gives one that answers `Declined`. Outlives the
    /// authorizer.
    sign_in: *SignIn,
    /// The client's name, sent when it registers.
    client_name: []const u8,
    /// Exactly as registered: for a native application, a loopback one
    /// (RFC 8252).
    redirect_uri: []const u8 = "http://127.0.0.1/callback",
    application_type: oauth.registration.ApplicationType = .native,
    /// A client ID metadata document's URL: the client's id with a server
    /// that takes them, in place of registering. The document is the
    /// caller's to publish (`oauth.registration.writeDocument`).
    metadata_url: ?[]const u8 = null,
    /// Ask for refresh tokens where the server gives them.
    offline: bool = true,
};

/// An enterprise's identity provider, for `.enterprise`.
pub const Enterprise = struct {
    /// Its issuer identifier.
    issuer: []const u8,
    /// Its token endpoint; discovered from the issuer when null.
    token_endpoint: ?[]const u8 = null,
    /// The client as the identity provider knows it (its `issuer` unused).
    client: Credentials,
    /// The user's token there, asked for at each exchange: the
    /// application signs the user in with the provider and keeps it.
    /// Outlives the authorizer.
    subject: *TokenSource,
    /// Its type: an ID token, a SAML assertion, a refresh token.
    subject_token_type: []const u8 = oauth.exchange.token_type.id_token,
};

/// A token the application holds and keeps current (a user's ID token, a
/// workload's identity token rotated by its platform), asked for when one
/// is needed. Its owner embeds it and recovers itself with
/// `@fieldParentPtr`.
pub const TokenSource = struct {
    /// The token now, on `arena`.
    getFn: *const fn (s: *TokenSource, io: Io, arena: Allocator) SourceError![]const u8,

    pub fn get(s: *TokenSource, io: Io, arena: Allocator) SourceError![]const u8 {
        return s.getFn(s, io, arena);
    }
};

/// `Unavailable`: the application has no token to give.
pub const SourceError = error{ Unavailable, Canceled, OutOfMemory };

/// A client registered beforehand with the authorization server `issuer`.
pub const Credentials = struct {
    /// Null: whichever server the resource names (a client that serves one
    /// resource, configured for it).
    issuer: ?[]const u8,
    client_id: []const u8,
    authentication: Authentication = .none,
};

/// How a client registered beforehand proves itself.
pub const Authentication = union(enum) {
    /// A public client: its id alone.
    none,
    /// The secret, sent as the server's metadata prefers (`Basic`, in the
    /// body, or an assertion signed with it).
    secret: []const u8,
    /// A key the client signs its assertions with.
    private_key_jwt: oauth.client_auth.PrivateKeyJwt,
};

/// How the user signs in. Its owner embeds it and recovers itself with
/// `@fieldParentPtr`.
pub const SignIn = struct {
    /// Opens `url` for the user; returns where the browser was sent back
    /// to, on `arena`.
    openFn: *const fn (s: *SignIn, io: Io, arena: Allocator, url: []const u8) SignInError![]const u8,

    pub fn open(s: *SignIn, io: Io, arena: Allocator, url: []const u8) SignInError![]const u8 {
        return s.openFn(s, io, arena, url);
    }
};

/// `Declined`: the user did not sign in.
pub const SignInError = error{ Declined, Canceled, OutOfMemory };

/// What renewals gave.
const Held = struct {
    /// The tokens requests carry, once there are some.
    active: ?TokenSet = null,
    /// Whether they are the store's, from before or another program's: the
    /// server may take them no more.
    kept: bool = false,
    /// The authorization server they came from, owned.
    issuer: ?[]u8 = null,
    /// The client registered with it now, owned.
    registered: ?Registered = null,
    /// The store failed to save the tokens in use; null where it holds them,
    /// or there are none.
    unsaved: ?Unsaved = null,
    /// Why the last refusal stood; null once a renewal succeeds.
    failure: ?anyerror = null,

    /// The tokens in use are the store's, or no tokens are: nothing is left
    /// to save.
    fn settle(h: *Held) void {
        if (h.unsaved) |*unsaved| if (unsaved.before) |*set| set.deinit();
        h.unsaved = null;
    }
};

/// What is known of a store that failed to save the tokens in use.
const Unsaved = struct {
    /// The store's error, of the last try.
    failure: anyerror,
    /// The set the store held before them; null: none.
    before: ?TokenSet,
    /// When a request tries again; null: the next one does.
    again: ?Io.Clock.Timestamp = null,

    /// From the end of one request's try to the next, as `Options.store`
    /// says.
    const interval: Io.Clock.Duration = .{ .raw = aegis.units.Duration(.second, u32).literal("30s").toIoDuration(), .clock = .awake };
};

/// Unix time in whole seconds, as a registration names it.
const Second = aegis.units.Instant(.real, .second, i64);

/// A client registered with the server now, owned.
const Registered = struct {
    id: []u8,
    /// Erased as it is freed.
    secret: ?aegis.SecretBytes,
    method: Method,
    /// When its secret stops being one, in Unix seconds; null: never.
    secret_expires_at: ?i64,

    /// The client, borrowed.
    fn client(r: *const Registered) oauth.Client {
        return .{ .id = r.id, .credentials = withSecret(r.method, if (r.secret) |*s| s.expose() else "") };
    }

    fn expired(r: *const Registered, io: Io) bool {
        const at: Second = .fromRaw(r.secret_expires_at orelse return false);
        return Second.fromTimestampClamped(Io.Clock.real.now(io), .down).compare(at) != .lt;
    }

    fn deinit(r: *Registered, gpa: Allocator) void {
        gpa.free(r.id);
        if (r.secret) |*s| s.deinit(gpa);
        r.* = undefined;
    }
};

/// An authorizer for the MCP server at `resource`, its exchanges with the
/// authorization server on `web`. It must not move once used.
pub fn init(gpa: Allocator, web: *uplink.Client, resource: []const u8, options: Options) Authorizer {
    return .{ .gpa = gpa, .web = web, .resource = resource, .options = options, .memory = .init(gpa) };
}

pub fn deinit(a: *Authorizer) void {
    const h = a.held.teardown();
    h.settle();
    if (h.active) |*set| set.deinit();
    if (h.issuer) |i| a.gpa.free(i);
    if (h.registered) |*r| r.deinit(a.gpa);
    a.memory.deinit();
    a.* = undefined;
}

/// Why the last refusal stood (a server that cannot be discovered, a
/// sign-in refused), or else why the store did not save the tokens now in
/// use; null once a renewal succeeds and its tokens are saved.
pub fn failure(a: *Authorizer, io: Io) ?anyerror {
    var held = a.held.acquireUncancelable(io);
    defer held.deinit(io);
    const h = held.value();
    if (h.failure) |err| return err;
    return if (h.unsaved) |unsaved| unsaved.failure else null;
}

/// The authorizer as the HTTP transport's `authorization`. The authorizer
/// must outlive the transport.
pub fn authorization(a: *Authorizer) *http.Transport.Authorization {
    return &a.authorizing;
}

fn store(a: *Authorizer) *oauth.TokenStore {
    return a.options.store orelse &a.memory.store;
}

fn credentials(auth: *http.Transport.Authorization, io: Io, arena: Allocator, method: []const u8, url: []const u8) http.Transport.Authorization.Error!?http.Transport.Authorization.Credentials {
    const a: *Authorizer = @alignCast(@fieldParentPtr("authorizing", auth));
    var held = try a.held.acquire(io);
    defer held.deinit(io);
    const h = held.value();
    const set = if (h.active) |*active| active else return null;
    try a.saveAgain(h, io, arena);
    if (set.token_type != .dpop) return .{ .authorization = try std.mem.concat(arena, u8, &.{ "Bearer ", set.access_token }), .kept = h.kept };
    // A bound token goes with its proof or not at all. Without a key to
    // prove, the server's refusal gets another (`refused`).
    const session = a.options.dpop orelse return null;
    const fields = session.headers(arena, io, method, url, set) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            h.failure = err;
            std.log.scoped(.parley_oauth).warn("no DPoP proof for this request: {t}", .{err});
            return null;
        },
    };
    return .{ .authorization = fields.authorization.expose(), .dpop = fields.dpop, .kept = h.kept };
}

fn nonce(auth: *http.Transport.Authorization, io: Io, url: []const u8, value: []const u8) void {
    const a: *Authorizer = @alignCast(@fieldParentPtr("authorizing", auth));
    if (a.options.dpop) |session| session.remember(io, url, value);
}

fn refused(auth: *http.Transport.Authorization, io: Io, sent: ?[]const u8, status: u16, challenges: []const []const u8) http.Transport.Authorization.Error!bool {
    const a: *Authorizer = @alignCast(@fieldParentPtr("authorizing", auth));
    var held = try a.held.acquire(io);
    defer held.deinit(io);
    const h = held.value();
    // Another request renewed the tokens since this one was sent; one sent
    // without those there are, for want of a key to prove, renews them.
    if (h.active) |*set| if (a.presentable(set)) {
        const was = sent orelse return true;
        // After the scheme: `Bearer ` or `DPoP `.
        const scheme_end = std.mem.findScalar(u8, was, ' ') orelse return true;
        if (!std.mem.eql(u8, was[scheme_end + 1 ..], set.access_token)) return true;
    };
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    a.renew(h, io, arena_state.allocator(), status, challenges) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            h.failure = err;
            std.log.scoped(.parley_oauth).warn("the server's refusal stands: {t}", .{err});
            return false;
        },
    };
    h.failure = null;
    return true;
}

const RenewError = oauth.DiscoverError || oauth.RefreshError || oauth.RegisterError || oauth.AuthorizationFlow.BeginError || oauth.AuthorizationFlow.FinishError ||
    oauth.IdJagError || oauth.RedeemError || oauth.challenge.ReadError || oauth.store.LoadError || SignInError || SourceError || error{
    /// No `WWW-Authenticate` challenge is Bearer or DPoP.
    NotBearer,
    /// A 403 that is not for more scope: more credentials would not help.
    Forbidden,
    /// The resource's metadata names no authorization server.
    NoAuthorizationServer,
    /// No way to authenticate that the server takes.
    NoAuthMethod,
    /// The grant needs a client registered beforehand with this server.
    NotRegistered,
    /// The server refused to register the client, or registered it without
    /// the secret its method needs.
    RegistrationRefused,
    /// The token endpoint refused the grant.
    TokenRefused,
    /// The identity provider refused to exchange the user's token.
    ExchangeRefused,
};

/// New tokens, as MCP's authorization asks, for a request refused with
/// `status` and `challenges`. They are in use once this returns, saved or
/// not (`Held.unsaved`).
fn renew(a: *Authorizer, h: *Held, io: Io, arena: Allocator, status: u16, challenges: []const []const u8) RenewError!void {
    // A resource that takes DPoP-bound tokens challenges with `DPoP` (RFC
    // 9449 §7.1), whose parameters are a Bearer challenge's and `algs`. One
    // that takes both writes both, and says why in the one the token came by.
    const challenge = try oauth.challenge.readRefusal(arena, challenges) orelse return error.NotBearer;
    if (status == 403 and challenge.@"error" != .insufficient_scope) return error.Forbidden;
    var prm = try oauth.discoverResource(a.gpa, io, a.web, a.resource, challenge.resource_metadata, .ancestor, .{ .fetch = a.options.fetch });
    defer prm.deinit();
    const servers = prm.value.authorization_servers orelse return error.NoAuthorizationServer;
    if (servers.len == 0) return error.NoAuthorizationServer;
    var server = try oauth.discover(a.gpa, io, a.web, servers[0], .{ .fetch = a.options.fetch });
    defer server.deinit();
    const as = &server.value;
    // Another server: nothing the old one issued goes to it (SEP-2352).
    if (h.issuer) |old| if (!std.mem.eql(u8, old, as.issuer)) try a.forgetServer(h, io, arena);
    if (h.issuer == null) h.issuer = try a.gpa.dupe(u8, as.issuer);
    const key = try a.storeKey(h, arena);
    const resource = prm.value.resource;

    // A first refusal: tokens kept from before (another run) are sent next,
    // unless they lack the scope the challenge asks for or have expired, in
    // which case they are what a refresh starts from, as they are when the
    // server refuses them.
    if (h.active == null) if (try a.store().load(a.gpa, io, key)) |kept| {
        h.active = kept;
        h.kept = true;
        if (a.usable(&kept, io, challenge.scope)) return;
    };
    const registered = try a.registeredWith(as);
    if (h.registered) |*r| if (r.expired(io)) a.forgetClient(h);
    // Refused tokens that can be refreshed, and no more scope asked for:
    // a refresh first, before any client is registered, and a sign-in only
    // if it is refused and the store holds no other program's since.
    while (h.active) |*set| {
        if (set.refresh_token == null or !covers(set.scope, challenge.scope) or !a.presentable(set)) break;
        const client = a.clientOfSet(h, set, registered) orelse break;
        switch (try a.refresh(h, io, key, as, client, set, resource)) {
            .kept => return,
            .refused => {},
        }
        if (!try a.takeOthers(h, io, key)) break;
        if (a.usable(&h.active.?, io, challenge.scope)) return;
    }
    const scope = try a.scopeFor(h, arena, challenge.scope, prm.value.scopes_supported, as);
    const response = switch (a.options.grant) {
        .authorization_code => |*code| try a.signIn(io, arena, as, code, registered orelse try a.clientFor(h, io, as, code), scope, resource),
        .client_credentials => try oauth.clientCredentials(a.gpa, io, a.web, as, registered orelse return error.NotRegistered, scope, .{ .dpop = a.options.dpop, .resources = &.{resource}, .fetch = a.options.fetch }),
        .enterprise => |*enterprise| try a.enterpriseGrant(io, arena, as, enterprise, registered orelse return error.NotRegistered, scope, resource),
        // A workload's token is its own credential: a client only when one
        // was registered beforehand.
        .jwt_bearer => |source| try oauth.jwtBearer(a.gpa, io, a.web, as, registered, try source.get(io, arena), scope, .{ .resources = &.{resource}, .dpop = a.options.dpop, .fetch = a.options.fetch }),
    };
    switch (response) {
        .tokens => |set| return a.keep(h, io, key, set),
        .refused => |e| {
            std.log.scoped(.parley_oauth).warn("the token endpoint refused: {f}", .{e});
            // The next renewal registers anew.
            if (registered == null and e.code == .invalid_client) a.forgetClient(h);
            return error.TokenRefused;
        },
    }
}

const Refreshed = enum {
    /// New tokens are in use.
    kept,
    /// The server refused the refresh token.
    refused,
};

/// Sends the refresh token of `set`, the tokens in use, as `client`, and
/// keeps what the server answers. A refresh token sent is spent, and the
/// answer alone holds the next one: a cancel is met before the token is
/// sent, where it costs nothing, or waits until the answer is kept.
fn refresh(a: *Authorizer, h: *Held, io: Io, key: []const u8, as: *const oauth.metadata.AuthorizationServer, client: oauth.Client, set: *const TokenSet, resource: []const u8) RenewError!Refreshed {
    try io.checkCancel();
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    var bounded = a.options.fetch;
    bounded.timeout = a.deadline(io);
    switch (try oauth.refresh(a.gpa, io, a.web, as, client, set, .{ .resources = &.{resource}, .dpop = a.options.dpop, .fetch = bounded })) {
        .tokens => |renewed| {
            a.keep(h, io, key, renewed);
            return .kept;
        },
        .refused => |e| {
            // The server knows the client no more: signing in as it would
            // be refused too, so one is registered anew for that.
            if (h.registered) |*r| if (e.code == .invalid_client and std.mem.eql(u8, r.id, client.id)) a.forgetClient(h);
            return .refused;
        },
    }
}

/// When a refresh that begins now is given up: `Options.exchange` from now,
/// or where `Options.fetch`'s timeout ends if that is earlier or the only
/// one; never with neither. A moment and not a span, for a request sent
/// again with a DPoP nonce shares it.
fn deadline(a: *const Authorizer, io: Io) Io.Timeout {
    const asked = aegis.units.clampTimeout(a.options.fetch.timeout).toDeadline(io);
    const exchange = a.options.exchange orelse return asked;
    const own: Io.Clock.Timestamp = .fromNow(io, .{ .raw = aegis.units.clampSpan(exchange), .clock = .awake });
    const end = asked.toTimestamp(io) orelse return .{ .deadline = own };
    const sooner = end.toClock(io, .awake);
    return .{ .deadline = if (sooner.compare(.lt, own)) sooner else own };
}

/// The authorization code flow: the user signs in, and the code is spent.
fn signIn(a: *Authorizer, io: Io, arena: Allocator, as: *const oauth.metadata.AuthorizationServer, code: *const AuthorizationCode, client: oauth.Client, scope: ?[]const u8, resource: []const u8) RenewError!oauth.token.Response {
    var url: Io.Writer.Allocating = .init(arena);
    var flow = try oauth.AuthorizationFlow.begin(a.gpa, io, as, client, .{
        .redirect_uri = code.redirect_uri,
        .scope = scope,
        .resources = &.{resource},
        // MCP: a server that does not list S256 is not one to sign in with.
        .require_pkce_listed = true,
        .dpop = a.options.dpop,
    }, &url.writer);
    defer flow.deinit();
    const redirect = try code.sign_in.open(io, arena, url.written());
    return flow.finish(a.gpa, io, a.web, redirect, .{ .fetch = a.options.fetch });
}

/// MCP's enterprise-managed authorization: the user's token at the
/// identity provider exchanged for an ID-JAG naming `as`, the client and the
/// resource, then redeemed with `as`.
fn enterpriseGrant(a: *Authorizer, io: Io, arena: Allocator, as: *const oauth.metadata.AuthorizationServer, e: *const Enterprise, client: oauth.Client, scope: ?[]const u8, resource: []const u8) RenewError!oauth.token.Response {
    var discovered: ?oauth.metadata.Parsed(oauth.metadata.AuthorizationServer) = null;
    defer if (discovered) |*d| d.deinit();
    const idp: oauth.metadata.AuthorizationServer = if (e.token_endpoint) |endpoint| .{ .issuer = e.issuer, .token_endpoint = endpoint } else blk: {
        discovered = try oauth.discover(a.gpa, io, a.web, e.issuer, .{ .fetch = a.options.fetch });
        break :blk discovered.?.value;
    };
    const idp_client = try clientOf(e.client, &idp);
    const subject = try e.subject.get(io, arena);
    var issued = try oauth.requestIdJag(a.gpa, io, a.web, &idp, idp_client, .{
        .idp_issuer = e.issuer,
        .subject_token = subject,
        .subject_token_type = e.subject_token_type,
        .audience = as.issuer,
        .client_id = client.id,
        .resource = resource,
        .scope = scope,
    }, .{ .fetch = a.options.fetch });
    const grant = switch (issued) {
        .refused => |refusal| {
            std.log.scoped(.parley_oauth).warn("the identity provider refused the exchange: {f}", .{refusal});
            return error.ExchangeRefused;
        },
        .granted => |*g| g,
    };
    defer grant.deinit();
    return oauth.redeemIdJag(a.gpa, io, a.web, as, client, grant, resource, .{ .fetch = a.options.fetch, .dpop = a.options.dpop });
}

/// Takes `set`, new from the server, as the tokens in use, then saves it.
/// Where the store fails to, they are in use all the same, and `saveAgain`'s
/// to save. A cancel waits for the store.
fn keep(a: *Authorizer, h: *Held, io: Io, key: []const u8, set: TokenSet) void {
    var old = h.active;
    h.active = set;
    h.kept = false;
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    a.store().save(io, key, &h.active.?) catch |err| {
        std.log.scoped(.parley_oauth).warn("new tokens are in use and not saved: {t}", .{err});
        if (h.unsaved) |*unsaved| {
            // The store holds what it held before `old`, and is asked again
            // no sooner for a set it failed to save since.
            unsaved.failure = err;
            if (old) |*o| o.deinit();
        } else h.unsaved = .{ .failure = err, .before = old };
        return;
    };
    if (old) |*o| o.deinit();
    h.settle();
}

/// Saves the tokens in use where the store failed to and a request may try
/// again. The store's error is kept for `failure`, and the next try waits
/// `Unsaved.interval` from the end of this one, a canceled one too.
fn saveAgain(a: *Authorizer, h: *Held, io: Io, arena: Allocator) (Allocator.Error || Io.Cancelable)!void {
    const unsaved = if (h.unsaved) |*unsaved| unsaved else return;
    if (unsaved.again) |again| if (Io.Clock.Timestamp.now(io, .awake).compare(.lt, again)) return;
    const key = try a.storeKey(h, arena);
    const saved = a.saveInPlaceOf(io, key, &h.active.?, if (unsaved.before) |*before| before else null);
    unsaved.again = .fromNow(io, Unsaved.interval);
    saved catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => {
            std.log.scoped(.parley_oauth).warn("the tokens in use are still not saved: {t}", .{err});
            unsaved.failure = err;
            return;
        },
    };
    h.settle();
}

/// Saves `set` where the store holds `before` or nothing. Another set there
/// is one another program saved since, and stays.
fn saveInPlaceOf(a: *Authorizer, io: Io, key: []const u8, set: *const TokenSet, before: ?*const TokenSet) (oauth.store.LoadError || oauth.store.SaveError)!void {
    if (try a.store().load(a.gpa, io, key)) |found| {
        var stored = found;
        defer stored.deinit();
        if (!sameTokens(&stored, before orelse return)) return;
    }
    try a.store().save(io, key, set);
}

/// Takes the set the store holds in place of the tokens in use, whose refresh
/// token the server refused. False, and nothing taken, where it holds none,
/// or no other than those or the set they came in place of while unsaved.
fn takeOthers(a: *Authorizer, h: *Held, io: Io, key: []const u8) oauth.store.LoadError!bool {
    var found = (try a.store().load(a.gpa, io, key)) orelse return false;
    var known = sameTokens(&found, &h.active.?);
    if (h.unsaved) |*unsaved| if (unsaved.before) |*before| {
        if (sameTokens(&found, before)) known = true;
    };
    if (known) {
        found.deinit();
        return false;
    }
    h.active.?.deinit();
    h.active = found;
    h.kept = true;
    h.settle();
    return true;
}

/// Whether two sets hold one refresh token, or where neither has one, one
/// access token.
fn sameTokens(x: *const TokenSet, y: *const TokenSet) bool {
    if (x.refresh_token) |refresh_token| return std.mem.eql(u8, refresh_token, y.refresh_token orelse return false);
    return y.refresh_token == null and std.mem.eql(u8, x.access_token, y.access_token);
}

/// Forgets the server: its tokens, here and kept, and the client it
/// registered.
fn forgetServer(a: *Authorizer, h: *Held, io: Io, arena: Allocator) (Allocator.Error || Io.Cancelable)!void {
    try a.store().forget(io, try a.storeKey(h, arena));
    h.settle();
    if (h.active) |*set| set.deinit();
    h.active = null;
    h.kept = false;
    a.forgetClient(h);
    if (h.issuer) |i| a.gpa.free(i);
    h.issuer = null;
}

/// Forgets the client registered in this run, if one was: the next sign-in
/// registers another.
fn forgetClient(a: *Authorizer, h: *Held) void {
    if (h.registered) |*r| r.deinit(a.gpa);
    h.registered = null;
}

/// Where tokens are kept: the server and the resource they are for.
fn storeKey(a: *const Authorizer, h: *const Held, arena: Allocator) Allocator.Error![]const u8 {
    return std.mem.concat(arena, u8, &.{ h.issuer orelse "", " ", a.resource });
}

/// The client a user signs in to where none was registered beforehand with
/// `as`: the metadata document's URL where `as` takes one, else one
/// registered now, kept until the server refuses it or its secret expires.
fn clientFor(a: *Authorizer, h: *Held, io: Io, as: *const oauth.metadata.AuthorizationServer, code: *const AuthorizationCode) RenewError!oauth.Client {
    if (code.metadata_url) |url| if (as.client_id_metadata_document_supported) return .{ .id = url };
    if (h.registered == null) h.registered = try a.register(io, as, code);
    return h.registered.?.client();
}

/// The client `set` was given to, which alone refreshes it: `registered`,
/// the one registered beforehand, where there is one; else the one
/// registered in this run, or one of an earlier run, public. Null where the
/// set is another's, or names none.
fn clientOfSet(a: *const Authorizer, h: *const Held, set: *const TokenSet, registered: ?oauth.Client) ?oauth.Client {
    if (registered) |client| return if (set.belongsTo(client.id)) client else null;
    if (h.registered) |*r| if (set.belongsTo(r.id)) return r.client();
    if (a.options.grant != .authorization_code) return null;
    return .{ .id = set.client_id orelse return null };
}

/// The client registered beforehand with `as`, if one was.
fn registeredWith(a: *const Authorizer, as: *const oauth.metadata.AuthorizationServer) RenewError!?oauth.Client {
    for (a.options.registered) |r| if (r.issuer == null or std.mem.eql(u8, r.issuer.?, as.issuer)) return try clientOf(r, as);
    return null;
}

/// `r` as a client of `as`, authenticating as the server's metadata lists:
/// with its key, or its secret as `Basic`, in the body, or signing with it.
fn clientOf(r: Credentials, as: *const oauth.metadata.AuthorizationServer) RenewError!oauth.Client {
    const listed = as.token_endpoint_auth_methods_supported;
    switch (r.authentication) {
        .none => return .{ .id = r.client_id },
        .secret => |secret| {
            const method = oauth.client_auth.choose(listed, &.{ .client_secret_basic, .client_secret_post, .client_secret_jwt }) orelse return error.NoAuthMethod;
            return .{ .id = r.client_id, .credentials = withSecret(method, secret) };
        },
        .private_key_jwt => |key_jwt| {
            if (oauth.client_auth.choose(listed, &.{.private_key_jwt}) == null) return error.NoAuthMethod;
            return .{ .id = r.client_id, .credentials = .{ .private_key_jwt = key_jwt } };
        },
    }
}

fn withSecret(method: Method, secret: []const u8) oauth.client_auth.Credentials {
    return switch (method) {
        .none => .none,
        .client_secret_basic => .{ .client_secret_basic = secret },
        .client_secret_post => .{ .client_secret_post = secret },
        .client_secret_jwt => .{ .client_secret_jwt = secret },
        // unreachable: a secret's methods are the three above, and none
        .private_key_jwt, .tls_client_auth, .self_signed_tls_client_auth => unreachable,
    };
}

/// Registers the client with `as` (RFC 7591): a public client where the
/// server takes one, else one with a secret, as the server's metadata says.
fn register(a: *Authorizer, io: Io, as: *const oauth.metadata.AuthorizationServer, code: *const AuthorizationCode) RenewError!Registered {
    const asked = oauth.client_auth.choose(as.token_endpoint_auth_methods_supported, &.{ .none, .client_secret_basic, .client_secret_post }) orelse return error.NoAuthMethod;
    const grants: []const []const u8 = if (code.offline) &.{ "authorization_code", "refresh_token" } else &.{"authorization_code"};
    var response = try oauth.register(a.gpa, io, a.web, as, .{
        .client_name = code.client_name,
        .redirect_uris = &.{code.redirect_uri},
        .grant_types = grants,
        .response_types = &.{"code"},
        .token_endpoint_auth_method = asked.name(),
        .application_type = code.application_type,
    }, .{ .fetch = a.options.fetch });
    switch (response) {
        .refused => |e| {
            std.log.scoped(.parley_oauth).warn("registration refused: {f}", .{e});
            return error.RegistrationRefused;
        },
        .registered => |*r| {
            defer r.deinit();
            // What the server registered, which may differ from what was
            // asked.
            const method = if (r.token_endpoint_auth_method) |m| Method.parse(m) orelse return error.NoAuthMethod else asked;
            const given: ?[]const u8 = switch (method) {
                .none => null,
                .client_secret_basic, .client_secret_post, .client_secret_jwt => r.client_secret orelse return error.RegistrationRefused,
                // A key or a certificate, which a client registered here has
                // none of.
                .private_key_jwt, .tls_client_auth, .self_signed_tls_client_auth => return error.NoAuthMethod,
            };
            const id = try a.gpa.dupe(u8, r.client_id);
            errdefer a.gpa.free(id);
            const bytes = given orelse return .{ .id = id, .secret = null, .method = method, .secret_expires_at = null };
            var secret: aegis.SecretBytes = try .init(a.gpa, bytes.len);
            errdefer secret.deinit(a.gpa);
            secret.replace(bytes) catch aegis.assert.never("a secret allocated to its length, apart from what it copies, holds it");
            // 0: it does not expire (RFC 7591 §3.2.1).
            const expires_at = r.client_secret_expires_at orelse 0;
            return .{ .id = id, .secret = secret, .method = method, .secret_expires_at = if (expires_at == 0) null else expires_at };
        },
    }
}

/// The scope to ask for: what was granted before, and what the challenge
/// names (else what the resource lists), each once; `offline_access` added
/// where the server lists it and refresh tokens are wanted. Null: none.
fn scopeFor(a: *const Authorizer, h: *const Held, arena: Allocator, challenged: ?[]const u8, listed: ?[]const []const u8, as: *const oauth.metadata.AuthorizationServer) Allocator.Error!?[]const u8 {
    const needed = challenged orelse if (listed) |l| try std.mem.join(arena, " ", l) else "";
    const granted = if (h.active) |set| set.scope else null;
    const offline = switch (a.options.grant) {
        .authorization_code => |code| code.offline,
        .client_credentials, .enterprise, .jwt_bearer => false,
    };
    var out: Io.Writer.Allocating = .init(arena);
    oauth.challenge.writeStepUp(&out.writer, granted, needed) catch return error.OutOfMemory;
    if (offline and as.supportsScope("offline_access") and !oauth.challenge.contains(out.written(), "offline_access")) {
        if (out.written().len != 0) out.writer.writeByte(' ') catch return error.OutOfMemory;
        out.writer.writeAll("offline_access") catch return error.OutOfMemory;
    }
    return if (out.written().len == 0) null else out.written();
}

/// Whether a request can carry `set` as it is: it has every scope of
/// `needed`, has not expired, and can be presented.
fn usable(a: *const Authorizer, set: *const TokenSet, io: Io, needed: ?[]const u8) bool {
    return a.presentable(set) and covers(set.scope, needed) and !set.expiresWithin(Io.Clock.real.now(io), .zero);
}

/// Whether a request can present `set` at all: one bound to a key needs a
/// proof, and so `Options.dpop`. A store may hold one from a run that had it.
fn presentable(a: *const Authorizer, set: *const TokenSet) bool {
    return set.token_type != .dpop or a.options.dpop != null;
}

/// Whether `granted` holds every scope of `needed` (none needed: yes).
fn covers(granted: ?[]const u8, needed: ?[]const u8) bool {
    var it = std.mem.tokenizeScalar(u8, needed orelse return true, ' ');
    while (it.next()) |s| if (!oauth.challenge.contains(granted orelse "", s)) return false;
    return true;
}
