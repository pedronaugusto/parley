//! Source layers, lowest first. Every production source has one place.
const gantry = @import("gantry");

pub const layers: []const gantry.rules.Layer = &.{
    .{ .name = "types by their description", .patterns = &.{ "src/places.zig", "src/described.zig" } },
    .{ .name = "a conversation's parts", .patterns = &.{
        "src/peer/Writing.zig",
        "src/peer/Lines.zig",
        "src/peer/Asks.zig",
        "src/peer/Headers.zig",
        "src/peer/Long.zig",
    } },
    .{ .name = "a conversation", .patterns = &.{"src/Peer.zig"} },
    .{ .name = "protocol", .patterns = &.{
        "src/revision.zig",
        "src/wire.zig",
        "src/types.zig",
        "src/template.zig",
        "src/cursor.zig",
        "src/around.zig",
        "src/Pipe.zig",
    } },
    .{ .name = "streams", .patterns = &.{"src/subscriptions.zig"} },
    .{ .name = "a request", .patterns = &.{
        "src/meta.zig",
        "src/context.zig",
        "src/state.zig",
    } },
    .{ .name = "what a server says unasked", .patterns = &.{"src/notice.zig"} },
    .{ .name = "what a client keeps", .patterns = &.{
        "src/Cache.zig",
        "src/Subscription.zig",
    } },
    .{ .name = "validation", .patterns = &.{"src/Validator.zig"} },
    .{ .name = "handlers", .patterns = &.{"src/Call.zig"} },
    .{ .name = "what a server offers", .patterns = &.{"src/registry.zig"} },
    .{ .name = "the tasks held", .patterns = &.{"src/tasks.zig"} },
    .{ .name = "the core and the client", .patterns = &.{
        "src/Server.zig",
        "src/Client.zig",
    } },
    .{ .name = "sessions", .patterns = &.{"src/compat.zig"} },
    .{ .name = "stdio", .patterns = &.{"src/stdio.zig"} },
    .{ .name = "both ends in memory", .patterns = &.{"src/Loopback.zig"} },
    .{ .name = "a skill", .patterns = &.{"src/skills/entry.zig"} },
    .{ .name = "the skills served", .patterns = &.{"src/skills/Shelf.zig"} },
    .{ .name = "extensions", .patterns = &.{
        "src/apps.zig",
        "src/skills.zig",
    } },
    .{ .name = "how ACP's fields read", .patterns = &.{"src/acp/fields.zig"} },
    .{ .name = "ACP's data", .patterns = &.{
        "src/acp/types.zig",
        "src/acp/show.zig",
    } },
    .{ .name = "ACP's versions", .patterns = &.{"src/acp/v1.zig"} },
    .{ .name = "what an agent said", .patterns = &.{"src/acp/Queue.zig"} },
    .{ .name = "a conversation with an agent", .patterns = &.{"src/acp/Link.zig"} },
    .{ .name = "a session with an agent", .patterns = &.{"src/acp/Session.zig"} },
    .{ .name = "ACP's client", .patterns = &.{"src/acp/Client.zig"} },
    .{ .name = "ACP", .patterns = &.{"src/acp.zig"} },
    .{ .name = "how LSP's fields read", .patterns = &.{"src/lsp/fields.zig"} },
    .{ .name = "LSP's types", .patterns = &.{"src/lsp/types.zig"} },
    .{ .name = "LSP's places in a text", .patterns = &.{
        "src/lsp/text.zig",
        "src/lsp/uri.zig",
    } },
    .{ .name = "LSP's parts", .patterns = &.{
        "src/lsp/Lifecycle.zig",
        "src/lsp/Documents.zig",
        "src/lsp/tokens.zig",
    } },
    .{ .name = "LSP", .patterns = &.{"src/lsp.zig"} },
    .{ .name = "public", .patterns = &.{"src/parley.zig"} },
    .{ .name = "HTTP headers", .patterns = &.{"src/http/headers.zig"} },
    .{ .name = "HTTP guard", .patterns = &.{"src/http/guard.zig"} },
    .{ .name = "HTTP ends", .patterns = &.{
        "src/http/Endpoint.zig",
        "src/http/SseEndpoint.zig",
        "src/http/Transport.zig",
    } },
    .{ .name = "HTTP public", .patterns = &.{"src/http.zig"} },
    .{ .name = "a server process", .patterns = &.{"src/process.zig"} },
    .{ .name = "authorization", .patterns = &.{
        "src/oauth/Authorizer.zig",
        "src/oauth/Guard.zig",
        "src/oauth/ResourceMetadata.zig",
    } },
    .{ .name = "authorization public", .patterns = &.{"src/oauth.zig"} },
    .{ .name = "JSON Schema validation", .patterns = &.{"src/validation.zig"} },
};

pub const entries: []const []const u8 = &.{};

pub const modules: []const gantry.NamedModule = &.{
    .{ .name = "parley", .path = "src/parley.zig", .from = "src/http/**" },
    .{ .name = "parley", .path = "src/parley.zig", .from = "src/process*.zig" },
    .{ .name = "parley", .path = "src/parley.zig", .from = "src/oauth/**" },
    .{ .name = "parley.http", .path = "src/http.zig", .from = "src/oauth/**" },
    .{ .name = "parley.http", .path = "src/http.zig", .from = "src/http/tests.zig" },
    .{ .name = "parley.http", .path = "src/http.zig", .from = "src/http/property_test.zig" },
    .{ .name = "parley.oauth", .path = "src/oauth.zig", .from = "src/oauth/tests.zig" },
    .{ .name = "parley.process", .path = "src/process.zig", .from = "src/process_test.zig" },
    .{ .name = "parley", .path = "src/parley.zig", .from = "src/validation.zig" },
    .{ .name = "parley.validation", .path = "src/validation.zig", .from = "src/*_test.zig" },
};

const package_references = [_]gantry.rules.ReferenceRule{
    .{ .name = "named dependencies", .unresolved_only = true, .except_targets = &.{
        "std",
        "builtin",
        "aegis",
        "strand",
        "strand_schema",
        "almanac",
        "uplink",
        "conduit",
        "shakedown",
        "testdata",
        "parley",
        "parley.http",
        "parley.validation",
        "clearance",
        "clearance.oauth",
        "cloak",
        "reactor",
        "preflight_bench_options",
    } },
    .{ .name = "source siblings", .suffix = ".zig", .relative = true, .except_targets = &.{"src/**"} },
};

pub const references: []const gantry.rules.ReferenceRule = &package_references;
pub const owned: []const gantry.rules.TokenRule = &.{};

pub const required = [_][]const u8{
    "src/parley.zig",
    "src/http.zig",
    "src/process.zig",
    "src/oauth.zig",
    "src/validation.zig",
    "src/Peer.zig",
    "src/wire.zig",
    "src/Server.zig",
    "src/tests.zig",
};
