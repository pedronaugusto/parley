# parley

parley is the Model Context Protocol (MCP) for Zig: servers and clients. Its
core answers one request with one reply, statelessly, as the 2026-07-28
revision has it; the session revisions before it (2025-11-25 and 2025-06-18,
which Codex and Claude Code speak today, and 2025-03-26 and 2024-11-05 for the
clients that still do) are served above the core, from the same handlers.
Transports: stdio, Streamable HTTP, and 2024-11-05's HTTP+SSE on the server's
side, on [uplink](https://github.com/pedronaugusto/uplink). Beside it are a client
of the Agent Client Protocol (ACP), for a program that runs a coding agent, and
the parts of the Language Server Protocol (LSP), for an editor or a server.

Work in progress toward the public cut: the server, the client, the tasks
extension and authorization are built.

## Install

Requires Zig 0.17.1. Fetch with
`zig fetch --save "git+https://github.com/pedronaugusto/parley#v0.14.0"`, and
take `parley` in your `build.zig`: servers and clients, stdio, on std, strand
(JSON), almanac (a task's times) and aegis (a std-only library of checked
types).

```zig
const parley = b.dependency("parley", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("parley", parley.module("parley"));
```

The modules over it are made when a build asks for them, each by a function of
parley's `build.zig`, and what one needs is fetched on the first ask:

| Module | Made by | For | Fetches |
|---|---|---|---|
| `parley.http` | `http` | Streamable HTTP | [uplink](https://github.com/pedronaugusto/uplink) |
| `parley.process` | `process` | a client launching a server as a child process | [conduit](https://github.com/pedronaugusto/conduit) |
| `parley.oauth` | `oauth` | authorization over HTTP | [clearance](https://github.com/pedronaugusto/clearance) and uplink |
| `parley.validation` | `validation` | JSON Schema validation | [strand_schema](https://github.com/pedronaugusto/strand-schema) |

```zig
const http = @import("parley").http(parley) orelse return;
exe.root_module.addImport("parley.http", http);
```

A function returns null while a package it needs is not fetched yet: return
from `build`, and Zig fetches it and runs the build again. The uplink whose
client, router and server the signatures of `parley.http` and `parley.oauth`
take is `http.uplink`, so a program needs none of its own. What `parley.oauth`
takes of OAuth's own, a token verifier or a store, is `clearance.oauth`'s: a
program that makes one depends on the clearance parley pins. parley has no
build options.

Every client and server states whether it validates against JSON Schema:
`.validator = &validation.json_schema` (with
`const validation = @import("parley.validation");`), or `.validator = null`,
which gives up the checks (a client then hands on a server's structured
content whatever its output schema says; MCP asks a client to check it).

## Usage

<!-- BEGIN GENERATED zig build docs -- quickstart -->
```zig
const std = @import("std");
const parley = @import("parley");
const validation = @import("parley.validation");

fn echo(_: *parley.Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

const Sum = struct { total: i64 };

fn add(call: *parley.Call, args: struct { numbers: []const i64 }) parley.Call.Error!Sum {
    var total: i64 = 0;
    for (args.numbers, 0..) |n, i| {
        total +|= n;
        try call.progress(@floatFromInt(i + 1), @floatFromInt(args.numbers.len), null);
    }
    return .{ .total = total };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var server = try parley.Server.init(init.gpa, io, .{ .info = .{ .name = "parley-example", .version = "0.1.0" }, .validator = &validation.json_schema });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "echo", .description = "Echoes the text it is given" }, echo);
    try server.addTool(io, .{ .name = "add", .description = "Adds whole numbers" }, add);
    var in_buffer: [64 * 1024]u8 = undefined;
    var out_buffer: [64 * 1024]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(io, &in_buffer);
    var stdout = std.Io.File.stdout().writerStreaming(io, &out_buffer);
    try parley.stdio.serve(init.gpa, io, &server, .fromFile(&stdin), .fromFile(&stdout), .{});
}
```
<!-- END GENERATED -->

A server offers tools, resources and prompts. A tool's handler takes its
arguments as a Zig struct and returns a struct, text, or a `ToolResult`; the
input and output JSON Schemas `tools/list` gives are derived from those types
when the program is compiled, and a call's arguments are decoded into them,
a bad one answered as an error the model can correct:

<!-- BEGIN GENERATED zig build docs -- server -->
```zig
const parley = @import("parley");

/// A tool's arguments and result are Zig types: their JSON Schemas, in
/// `tools/list`, are derived from them when the program is compiled.
const Forecast = struct {
    city: []const u8,
    days: u8 = 1,

    pub const strand = .{ .fields = .{
        .city = .{ .description = "The city to forecast" },
        .days = .{ .range = .{ .min = 1, .max = 7 } },
    } };
};

const Weather = struct { city: []const u8, celsius: f64 };

fn forecast(call: *parley.Call, args: Forecast) parley.Call.Error!Weather {
    // Progress and log lines go on the request's own stream, when asked for.
    try call.progress(1, 1, "asked the sky");
    return .{ .city = args.city, .celsius = 21.5 };
}

/// Asks the user through the client, and continues once it is answered.
fn greet(call: *parley.Call) parley.Call.Error!parley.ToolResult {
    const answer = try call.elicit("name", .{ .form = .{
        .message = "What should I call you?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}}}" },
    } }) orelse return error.InputRequired;
    return .ofText(if (answer.action == .accept) "hello" else "hello, stranger");
}

fn newServer(gpa: std.mem.Allocator, io: Io) !parley.Server {
    var server = try parley.Server.init(gpa, io, .{
        .info = .{ .name = "weather", .version = "1.0.0" },
        .validator = &validation.json_schema,
        .cache = .{ .tools = .{ .ttl = .fromSeconds(5 * 60) } },
    });
    errdefer server.deinit(io);
    try server.addTool(io, .{ .name = "forecast", .description = "The weather in a city" }, forecast);
    try server.addTool(io, .{ .name = "greet", .description = "Greets the user by name" }, greet);
    return server;
}
```
<!-- END GENERATED -->

A resource template's read finds what each of its expressions stands for with
`call.variable("city")`.

A handler with state of its own takes it before the call, typed:
`addToolFor(io, .{ .name = "add" }, &counter, Counter.add)`, where
`Counter.add` is `fn (*Counter, *parley.Call, Args) E!Out`. `addPromptFor`,
`addResourceFor` and `addTemplateFor` do the same. `removeTool` and its
siblings, called from outside any call, return once nothing runs the handler,
so the state may be freed then. A tool added with `.listed = false` is called
by its name and is in no list.

A method MCP does not have is added as a tool is, with
`addMethod(io, .{ .name = "com.example/nearest" }, nearest)`, and a client sends
it with `client.request`. `addExtension` declares an extension with its
settings, and `call.notify` sends a notification of the program's own.
`Options.middleware` puts steps around every request, and a client's option of
the same name around every call it makes:

<!-- BEGIN GENERATED zig build docs -- method -->
```zig
const parley = @import("parley");

/// A method of the program's own: its params and its result are Zig types.
fn nearest(_: *parley.Call, params: struct { latitude: f64, longitude: f64 }) error{}!struct { city: []const u8 } {
    return .{ .city = if (params.latitude > 40) "Porto" else "Faro" };
}

/// A step around every request the server answers. It may look at the
/// request, change it, answer without going on, or time what comes back.
const Counted = struct {
    step: parley.Server.Middleware.Step = .{ .stepFn = around },
    requests: std.atomic.Value(u32) = .init(0),

    fn around(step: *parley.Server.Middleware.Step, io: Io, arena: std.mem.Allocator, asked: parley.Server.Asked, next: parley.Server.Middleware.Next) parley.Server.HandleError!parley.Server.Reply {
        const counted: *Counted = @alignCast(@fieldParentPtr("step", step));
        _ = counted.requests.fetchAdd(1, .monotonic);
        return next.run(io, arena, asked);
    }
};
```
<!-- END GENERATED -->

Over stdio, as a client launches a server:

<!-- BEGIN GENERATED zig build docs -- stdio -->
```zig
const parley = @import("parley");

// A server a client launches: one message a line on stdin and stdout,
// both eras, until the client closes stdin. Each end is handed with
// what says why a read or write on it failed: a cancel is `Canceled`.
var in_buffer: [64 * 1024]u8 = undefined;
var out_buffer: [64 * 1024]u8 = undefined;
var stdin = Io.File.stdin().readerStreaming(io, &in_buffer);
var stdout = Io.File.stdout().writerStreaming(io, &out_buffer);
try parley.stdio.serve(gpa, io, server, .fromFile(&stdin), .fromFile(&stdout), .{});
```
<!-- END GENERATED -->

Over Streamable HTTP, mounted on an uplink router:

<!-- BEGIN GENERATED zig build docs -- http -->
```zig
const http = @import("parley.http");

const uplink = http.uplink; // the HTTP library parley is on

// Streamable HTTP: the endpoint is an uplink handler, mounted at a path.
var endpoint: http.Endpoint = .init(gpa, server, .{});
defer endpoint.deinit();
var router: uplink.server.Router = .init(gpa);
defer router.deinit();
try router.add("/mcp", endpoint.handler());
var web: uplink.Server = .init(gpa, router.handler(), .{});
defer web.deinit(io);
var listener = try (try std.Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
defer listener.deinit(io);
var serving = try io.concurrent(uplink.Server.serve, .{ &web, io, &listener });
// Clients reach it at the listener's address until it is shut down;
// `serve` returns then, and its error says why it stopped before.
const asked = askOverHttp(io, gpa, listener.socket.address.getPort());
web.shutdown(io);
try serving.await(io);
```
<!-- END GENERATED -->

An endpoint serves requests that name this machine (`127.0.0.1`, `localhost`,
`[::1]`) as their host, so a web page cannot reach it through a name of its
own. `.hosts` names others: `.{ .named = &.{"mcp.example"} }`,
`.{ .loopback_and = &.{"mcp.example"} }`, or `.any`. `.access` says who may
send a request, asked before its body is read: an `http.Access` of your own, or
an `oauth.Guard`, which takes a token its verifier accepts.

A client, over HTTP here (`stdio.Channel` is the same over any pair of
streams):

<!-- BEGIN GENERATED zig build docs -- client -->
```zig
const parley = @import("parley");
const http = @import("parley.http");

const uplink = http.uplink;

// A client: the transport reaches the server (here over HTTP), and
// `connect` learns which revision it speaks.
var web: uplink.Client = .init(gpa, .{});
defer web.deinit(io);
var remote: http.Transport = .init(gpa, &web, url, .{});
defer remote.deinit();
var client: parley.Client = .init(gpa, remote.transport(), .{ .info = .{ .name = "weather-app", .version = "1.0.0" }, .validator = &validation.json_schema });
defer client.deinit();
defer remote.close(io);
try client.connect(io);

var arena: std.heap.ArenaAllocator = .init(gpa);
defer arena.deinit();
const outcome = try client.callTool(io, arena.allocator(), "forecast", .{ .city = "Lisbon" }, .{});
std.debug.assert(std.mem.find(u8, outcome.structured.?.bytes, "Lisbon") != null);
```
<!-- END GENERATED -->

A server launched as a child process, as Claude Code and Codex launch theirs,
the client on its standard streams; its standard error is this process's, the
null device, a file, or its latest bytes kept for a diagnosis:

<!-- BEGIN GENERATED zig build docs -- process -->
```zig
const process = @import("parley.process");

// A server launched as a child process, the client on its streams.
// `deinit` ends it as stdio's shutdown says: its input closed, then a
// grace to exit before it is asked to stop.
const child = try process.Child.spawn(gpa, io, .{
    .argv = &.{ self, "--serve" },
    .client = .{ .info = .{ .name = "weather-app", .version = "1.0.0" }, .validator = &validation.json_schema },
});
defer child.deinit(io);
try child.client.connect(io);
const outcome = try child.client.callTool(io, arena.allocator(), "forecast", .{ .city = "Porto" }, .{});
```
<!-- END GENERATED -->

A coding agent that speaks the Agent Client Protocol (ACP) is launched the same
way, with a client of its own (`parley.acp`):

<!-- BEGIN GENERATED zig build docs -- acp -->
```zig
const process = @import("parley.process");

// A coding agent launched as a child process, and one turn with it: what it
// says as it says it, and its requests for permission answered.
const agent = try process.Agent.spawn(gpa, io, .{
    .argv = &.{ self, "--agent" },
    .client = .{ .info = .{ .name = "desk", .version = "1.0.0" } },
});
defer agent.deinit(io);
try agent.client.connect(io, .{});
const session = try agent.client.open(io, .{ .cwd = "/" }, .{});
defer session.deinit(io);
var turn = try session.ask(io, "Do the tests pass?");
while (try turn.next(io, arena.allocator())) |event| switch (event.what) {
    .update => |update| switch (update) {
        .chunk => |chunk| if (chunk.from == .agent and chunk.content == .text) try said.appendSlice(arena.allocator(), chunk.content.text.text),
        else => {},
    },
    // A person's to say: here, yes to what is asked, this once.
    .permission => |permission| {
        const option: ?[]const u8 = for (permission.options) |option| {
            if (option.kind == .allow_once) break option.id;
        } else null;
        try session.decide(io, permission.ask, .{ .option = option });
    },
    else => {},
};
// Its end: a reason, a refusal, or that the agent is not there any more.
const end = turn.end orelse return error.SessionClosed;
if (end.what.settled.how != .finished) return error.NotAnswered;
_ = try agent.close(io);
```
<!-- END GENERATED -->

A session is opened again with `client.reopen`, by its id, after either side
was started anew: `next` reads its past, up to `opened`, or `unopened` with why
not, and it takes prompts after that; `cancel` stops a turn, and answers what the agent still asks
for; `Agent.ended` says why one is not there any more, with the last of its
standard error. An agent that wants to be signed in to is
`error.SignInNeeded`: `client.signIn`, or `process.signInCommand` for a
terminal. A program that reads slowly holds the agent back. What an agent
writes is its own word: show it with `parley.acp.show`, and decide by an
option's `kind`, never by a title.

Each call of an MCP client takes `CallOptions`: where a failure's details go, a
timeout of its own, members for the request's `_meta` (a trace context), and
what hears its progress. `listTools`, `listPrompts`, `listResources` and `listTemplates` walk
every page, within the client's limits whatever the server does. A
subscription says when to fetch again:

<!-- BEGIN GENERATED zig build docs -- changes -->
```zig
const parley = @import("parley");

// Every page of a list as one slice, fetched again when the server says
// it changed: the loop ends when the subscription does.
const changes = try client.subscribe(io, arena.allocator(), .{ .tools_list_changed = true }, .{});
defer client.unsubscribe(io, changes);
var tools = try client.listTools(io, arena.allocator(), .{});
while (try changes.next(io, arena.allocator(), .none)) |changed| {
    if (changed.tools) tools = try client.listTools(io, arena.allocator(), .{});
}
```
<!-- END GENERATED -->

`complete` and `ping` are calls too, and `request` sends any other method. A
client keeps no answer unless `Options.cache` gives it room: then what a
2026-07-28 server says is fresh is given again until it is not, or is said to
have changed. `Options.middleware` puts steps of the program's own around every
call. `known` gives what `connect` learned, to be stored, and `connectKnown`
starts from it with nothing sent.

Two extensions of the protocol are here. `parley.skills` is the Skills
extension (`io.modelcontextprotocol/skills`). Its specification is a beta, and
`parley.skills` changes as it does: a version of parley may change these names
where the specification moves, and `skills.revision` says which one it speaks.
On the server:

<!-- BEGIN GENERATED zig build docs -- skills -->
```zig
const parley = @import("parley");

// A skill is a directory of files, each a resource of the server's. The
// shelf writes its entry: the frontmatter, and every file's digest.
const shelf = try parley.skills.Shelf.open(gpa, io, &server, .{ .cache = .{ .ttl = .fromSeconds(5 * 60) } });
defer shelf.deinit();
try shelf.add(io, .{ .uri = "skill://reading-forecasts", .files = &.{
    .{ .path = "SKILL.md", .bytes = "---\nname: reading-forecasts\ndescription: What a forecast's numbers mean\n---\nSee `scale.md`.\n" },
    .{ .path = "scale.md", .bytes = "Celsius, at two metres.\n" },
} });
```
<!-- END GENERATED -->

and on the client:

<!-- BEGIN GENERATED zig build docs -- read-skills -->
```zig
const parley = @import("parley");

// A client lists skills, and reads a file of one against its entry: one
// the entry does not name, or whose bytes are others, is `Unverified`.
const listing = try parley.skills.list(client, io, arena.allocator(), .{});
const skill = &listing.skills[0];
const scale = try parley.skills.readFile(client, io, arena.allocator(), skill, try skill.uriOf(arena.allocator(), "scale.md"), .{});
```
<!-- END GENERATED -->

A digest says that a file is the one the entry means, both from the same
server: whether a skill is to be followed is for the user to say.

`parley.apps` is the Apps extension (`io.modelcontextprotocol/ui`, revision
2026-01-26): views a server gives for a host to show. The server's half:

<!-- BEGIN GENERATED zig build docs -- views -->
```zig
const parley = @import("parley");

// A view is HTML, linked to by the tool whose results it shows. It says
// what it reaches; a host lets it reach nothing else.
try parley.apps.addView(&server, io, .{
    .uri = "ui://weather/forecast",
    .name = "forecast",
    .html = "<!DOCTYPE html><title>Forecast</title>",
    .wants = .{ .origins = .{ .connect = &.{"https://api.example.com"} } },
});
try server.addTool(io, .{
    .name = "show_forecast",
    .description = "The weather in a city, shown",
    .meta = try parley.apps.toolMeta(arena.allocator(), .{ .view = "ui://weather/forecast" }),
}, forecast);
```
<!-- END GENERATED -->

and the host's:

<!-- BEGIN GENERATED zig build docs -- show-views -->
```zig
const parley = @import("parley");

// A host declares that it shows views (`apps.client_extension`, among
// its client's `extensions`), finds one by its tool's link, and shows it
// in a sandboxed frame under the policy written here.
const tools = try client.listTools(io, arena.allocator(), .{});
const link = try parley.apps.linkOf(arena.allocator(), &tools[tools.len - 1], client.jsonLimits());
const page = try parley.apps.read(client, io, arena.allocator(), link.view.?, .{});
var policy: Io.Writer.Allocating = .init(arena.allocator());
try parley.apps.writeContentPolicy(&policy.writer, page.wants.origins);
```
<!-- END GENERATED -->

What the host and the view then say to each other goes over `postMessage` in a
browser, and is not parley's.

A client and a server in one program, joined in memory, every message written
and read as over stdio:

<!-- BEGIN GENERATED zig build docs -- loopback -->
```zig
const parley = @import("parley");

// A client joined to a server the program holds: a test of the server,
// or a program that is its own server's client.
const joined = try parley.Loopback.open(gpa, io, server, .{
    .client = .{ .info = .{ .name = "weather-test", .version = "1.0.0" }, .validator = &validation.json_schema },
});
defer joined.close(io);
try joined.client.connect(io);
const outcome = try joined.client.callTool(io, arena.allocator(), "forecast", .{ .city = "Faro" }, .{});
```
<!-- END GENERATED -->

A protocol of a program's own over JSON-RPC, in which both sides ask, on the
connection MCP's stdio is on:

<!-- BEGIN GENERATED zig build docs -- peer -->
```zig
const parley = @import("parley");

/// One side of a protocol of the program's own over JSON-RPC, in which both
/// sides ask.
const Side = struct {
    handler: parley.Peer.Handler = .{ .requestFn = asked, .notificationFn = told },
    status: parley.Peer.Ask = .{ .answeredFn = answered },
    ready: bool = false,

    /// The other side asks. One that takes long goes to a task, which answers
    /// when it is done.
    fn asked(_: *parley.Peer.Handler, io: Io, request: *parley.Peer.Incoming) parley.Peer.Handler.Error!void {
        if (!std.mem.eql(u8, request.method, "version")) return request.refuse(io, .method_not_found, "no such method", null);
        // It does not wait for a side that is slow to read: this is the task
        // that reads that side, and two that wait for each other wait forever.
        request.answerLater(io, .{ .version = "1.0.0" }) catch |err| switch (err) {
            error.NotJson => {}, // it was refused, as an internal error
            else => |e| return e,
        };
    }

    fn told(_: *parley.Peer.Handler, _: Io, _: std.mem.Allocator, notification: parley.wire.Notification) parley.Peer.Handler.Error!void {
        std.log.info("told of {s}", .{notification.method});
    }

    /// The answer to what this side asked.
    fn answered(ask: *parley.Peer.Ask, _: Io, answer: parley.Peer.Answer) void {
        const side: *Side = @alignCast(@fieldParentPtr("status", ask));
        side.ready = answer == .result;
    }
};

/// Talks over two streams, one message a line, until the other side ends its
/// own. Meanwhile any task may ask and wait: `peer.ask`.
fn talk(io: Io, gpa: std.mem.Allocator, in: *Io.Reader, out: *Io.Writer) !bool {
    var side: Side = .{};
    var peer: parley.Peer = .initStream(gpa, .causeless(out), .{});
    defer peer.deinit(io);
    try peer.begin(io, &side.status, "status", .{ .verbose = false });
    try peer.run(io, .causeless(in), &side.handler);
    return side.ready;
}
```
<!-- END GENERATED -->

A language server, on `parley.lsp`'s parts:

<!-- BEGIN GENERATED zig build docs -- lsp -->
```zig
const parley = @import("parley");

/// A language server that says of a place in a document which of its lines it is.
const LineServer = struct {
    const lsp = parley.lsp;
    /// The longest message, and so the longest params.
    const longest = lsp.peer_options.message;

    handler: parley.Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .strayFn = strayed, .lostFn = lost },
    lifecycle: lsp.Lifecycle = .{},
    documents: lsp.Documents,

    fn asked(h: *parley.Peer.Handler, io: Io, request: *parley.Peer.Incoming) parley.Peer.Handler.Error!void {
        const server: *LineServer = @alignCast(@fieldParentPtr("handler", h));
        const answer = switch (server.lifecycle.request(request.method)) {
            .refused => |why| return request.refuse(io, why.code, why.message, null),
            .initialize => started: {
                server.lifecycle.started();
                break :started request.answerLater(io, lsp.types.InitializeResult{ .capabilities = .{
                    .text_document_sync = .{ .text_document_sync_kind = .incremental },
                    .hover_provider = .{ .boolean = true },
                } });
            },
            .shutdown => request.answerLater(io, {}),
            .other => server.hover(io, request),
        };
        answer catch |err| switch (err) {
            error.NotJson => {}, // it was refused, as an internal error
            else => |e| return e,
        };
    }

    fn hover(server: *LineServer, io: Io, request: *parley.Peer.Incoming) !void {
        const Hover = lsp.types.HoverRequest;
        if (!std.mem.eql(u8, request.method, Hover.method)) return request.refuse(io, .method_not_found, "no such method", null);
        var arena: std.heap.ArenaAllocator = .init(server.documents.gpa);
        defer arena.deinit();
        const params = lsp.read(Hover.Params, arena.allocator(), request.params, longest) catch
            return request.refuse(io, .invalid_params, "these are no params of a hover", null);
        // Null where it is not open, or a change to it was lost.
        const document = server.documents.get(params.text_document.uri);
        const text = (if (document) |it| it.text else null) orelse return request.answerLater(io, @as(Hover.Result, null));
        const said = arena.allocator().print("line {d} of {d}", .{ params.position.line + 1, std.mem.countScalar(u8, text, '\n') + 1 }) catch
            return request.refuse(io, .internal_error, "out of memory", null);
        return request.answerLater(io, lsp.types.Hover{ .contents = .{ .markup_content = .{ .kind = .plaintext, .value = said } } });
    }

    fn told(h: *parley.Peer.Handler, _: Io, arena: std.mem.Allocator, notification: parley.wire.Notification) parley.Peer.Handler.Error!void {
        const server: *LineServer = @alignCast(@fieldParentPtr("handler", h));
        switch (server.lifecycle.notification(notification.method)) {
            .exit => return error.Ended,
            .ignored => return,
            .heard => {},
        }
        server.follow(arena, notification) catch |err| switch (err) {
            // Nobody waits to hear of it, and the next change counts from it.
            error.Malformed, error.TooLarge => return lsp.loseNamed(&server.documents, arena, notification.params, longest),
            error.OutOfMemory => |e| return e,
        };
    }

    fn follow(server: *LineServer, arena: std.mem.Allocator, notification: parley.wire.Notification) lsp.ReadError!void {
        const Open = lsp.types.DidOpenTextDocumentNotification;
        const Change = lsp.types.DidChangeTextDocumentNotification;
        const Close = lsp.types.DidCloseTextDocumentNotification;
        if (std.mem.eql(u8, notification.method, Open.method)) {
            _ = try server.documents.open(try lsp.read(Open.Params, arena, notification.params, longest));
        } else if (std.mem.eql(u8, notification.method, Change.method)) {
            _ = try server.documents.change(try lsp.read(Change.Params, arena, notification.params, longest));
        } else if (std.mem.eql(u8, notification.method, Close.method)) {
            const params = try lsp.read(Close.Params, arena, notification.params, longest);
            _ = server.documents.close(params.text_document.uri);
        }
    }

    /// A message that did not read may have been a change to any document.
    fn strayed(h: *parley.Peer.Handler, _: Io, _: ?[]const u8) parley.Peer.Handler.Error!void {
        const server: *LineServer = @alignCast(@fieldParentPtr("handler", h));
        server.documents.loseAll();
    }

    /// So may one there was no memory for.
    fn lost(h: *parley.Peer.Handler, io: Io) parley.Peer.Handler.Error!void {
        return strayed(h, io, null);
    }
};

/// Serves an editor over two streams until it says to exit; what the process
/// ends with.
fn serveEditor(io: Io, gpa: std.mem.Allocator, in: *Io.Reader, out: *Io.Writer) !u8 {
    var server: LineServer = .{ .documents = .init(gpa, .utf_16) };
    defer server.documents.deinit();
    var peer: parley.Peer = .initStream(gpa, .causeless(out), parley.lsp.peer_options);
    defer peer.deinit(io);
    try peer.run(io, .causeless(in), &server.handler);
    return server.lifecycle.status();
}
```
<!-- END GENERATED -->

## Design

How parley serves each revision, its transports, the client, limits and authorization, and why:
[docs/design.md](docs/design.md).

## Scope

MCP as the specification has it: 2026-07-28, and 2025-11-25, 2025-06-18,
2025-03-26 and 2024-11-05 through a session, with batches where a revision has
them, and 2024-11-05's HTTP+SSE on the server's side. Not built: HTTP+SSE on the
client's side, resumable session streams on the server's (`Last-Event-ID`,
removed in 2026-07-28; the client resumes one a server ends), and dereferencing
a schema's `$ref` over the network. Of the extensions, the tasks, Apps and
Skills: without the bridge between a host and the frame it shows a view in, and
with a shelf of skills whose files are fixed when they are added. No
conformance set covers 2025-03-26 or 2024-11-05: their proof is the handshake
at each revision, batches on each transport, and the TypeScript SDK's
2025-03-26 client (trials) over stdio, Streamable HTTP and HTTP+SSE.

ACP version 1, the client's side, over a process's streams. Not built: version
2, the agent's side, and an agent's use of the program's files, terminals and
forms, none of which it is told it has. Its proof is a scripted agent and the
protocol's own examples and schema.

LSP 3.18 for either side: every type and message, the conversation over a pair
of streams, and what a server keeps of a session and its documents. Not built:
a server that schedules its work, sockets and pipes by name, and notebooks'
documents kept as text ones are. A message that comes is read nested up to 128
deep, and a request or a notification is written no deeper; an answer's result
may nest to 512, as the ranges of a deep program do. Its proof is the protocol's
own model.

No 32-bit targets.

## Built with

- [strand](https://github.com/pedronaugusto/strand): JSON and the JSON
  Schemas of Zig types.
- [strand_schema](https://github.com/pedronaugusto/strand-schema)
  (`parley.validation`): JSON Schema validation, a tool's structured content
  against its output schema on the client; given input schemas and
  elicitation answers on the server.
- [aegis](https://github.com/pedronaugusto/aegis): checked types.
- [almanac](https://github.com/pedronaugusto/almanac): civil time, for a
  task's times.
- [uplink](https://github.com/pedronaugusto/uplink) (`parley.http`): HTTP.
- [clearance](https://github.com/pedronaugusto/clearance) (`parley.oauth`):
  OAuth 2.1 and JOSE.
- [conduit](https://github.com/pedronaugusto/conduit) (`parley.process`):
  child processes.
- [shakedown](https://github.com/pedronaugusto/shakedown) (tests only):
  properties, fuzzing and benchmarks.
- [preflight](https://github.com/pedronaugusto/preflight) (development only):
  the gate.

## Testing

`bay test` runs the modules' suites (authorization end to end against an
authorization server in the test), the example and each benchmark once;
`bay properties` the properties alone (any bytes a client sends over stdio,
every sealed state changed), which the fuzzer runs. The suite reads what
Claude Code 2.1.302 and Codex 0.160.0 send to a stdio server, captured from
both, and answers it.

The official conformance suite
([@modelcontextprotocol/conformance](https://github.com/modelcontextprotocol/conformance)
0.2.0-alpha.12) drives `conformance/server.zig` and runs `conformance/client.zig`
over HTTP, by hand (`bay conformance-server -- --port 3000`, then `npx
@modelcontextprotocol/conformance server --url http://127.0.0.1:3000/mcp
--requirements <revision>`; `bay conformance-client`, then `npx
@modelcontextprotocol/conformance client --command zig-out/bin/conformance-client
--scenario <name>`):

| Revision | Leg | Scenarios required | Passed |
|---|---|---|---|
| 2025-11-25 | server | 30 | 30 |
| 2026-07-28 | server | 37 | 37, and the 10 tasks scenarios (not scored) |
| 2025-11-25 | client | 18 | 18, and the client credentials, enterprise-managed authorization and workload identity scenarios (not scored) |
| 2026-07-28 | client | 32 | 32, and the client credentials, enterprise-managed authorization and workload identity scenarios (not scored) |

## Licence

MIT
