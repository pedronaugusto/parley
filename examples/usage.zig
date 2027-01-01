//! README.md's Usage blocks, built and run by the tests.
const std = @import("std");
const parley = @import("parley");
const validation = @import("parley.validation");
const http = @import("parley.http");
const process = @import("parley.process");

const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var server = try newServer(gpa, io);
    defer server.deinit(io);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and std.mem.eql(u8, args[1], "--serve")) return serveStdio(io, gpa, &server);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--agent")) return actAgent(io);
    try overStdio(io, gpa, &server);
    try inMemory(io, gpa, &server);
    try overHttp(io, gpa, &server);
    try overChanges(io, gpa);
    try ownMethod(io, gpa);
    try withSkills(io, gpa);
    try withViews(io, gpa);
    try ownProtocol(io, gpa);
    try withEditor(io, gpa);
    const self = try std.process.executablePathAlloc(io, init.arena.allocator());
    try overProcess(io, gpa, self);
    try withAgent(io, gpa, self);
}

/// This program as a stdio server, which `overProcess` launches.
fn serveStdio(io: Io, gpa: std.mem.Allocator, server: *parley.Server) !void {
    // --- README:stdio ---
    // A server a client launches: one message a line on stdin and stdout,
    // both eras, until the client closes stdin. Each end is handed with
    // what says why a read or write on it failed: a cancel is `Canceled`.
    var in_buffer: [64 * 1024]u8 = undefined;
    var out_buffer: [64 * 1024]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &in_buffer);
    var stdout = Io.File.stdout().writerStreaming(io, &out_buffer);
    try parley.stdio.serve(gpa, io, server, .fromFile(&stdin), .fromFile(&stdout), .{});
    // --- README:stdio ---
}

fn overProcess(io: Io, gpa: std.mem.Allocator, self: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    // --- README:process ---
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
    // --- README:process ---
    std.debug.assert(std.mem.find(u8, outcome.structured.?.bytes, "Porto") != null);
}

/// This program as a coding agent, which `withAgent` launches: it asks for
/// leave to run one command, and says how that went. Its client's requests are
/// numbered from one.
fn actAgent(io: Io) !void {
    var buffer: [16 * 1024]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &buffer);
    const answers = [_][]const u8{
        \\{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}
        \\
        ,
        \\{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s1"}}
        \\
        ,
        \\{"jsonrpc":"2.0","id":"a","method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"t1","title":"Run the tests"},"options":[{"optionId":"yes","name":"Run them","kind":"allow_once"},{"optionId":"no","name":"Leave it","kind":"reject_once"}]}}
        \\
        ,
        \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"They pass."}}}}
        \\{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}
        \\
        ,
    };
    for (answers) |answer| {
        _ = try stdin.interface.takeDelimiterInclusive('\n');
        try Io.File.stdout().writeStreamingAll(io, answer);
    }
    _ = try stdin.interface.discardRemaining();
}

fn withAgent(io: Io, gpa: std.mem.Allocator, self: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var said: std.ArrayList(u8) = .empty;
    // --- README:acp ---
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
    // --- README:acp ---
    std.debug.assert(std.mem.eql(u8, said.items, "They pass."));
}

// --- README:server ---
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
// --- README:server ---

fn overStdio(io: Io, gpa: std.mem.Allocator, server: *parley.Server) !void {
    var in: Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{}}}\n");
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    // Ends that record no cause: every failure is the stream broken.
    try parley.stdio.serve(gpa, io, server, .causeless(&in), .causeless(&out.writer), .{});
    std.debug.assert(std.mem.find(u8, out.written(), "\"protocolVersion\":\"2025-06-18\"") != null);
}

fn inMemory(io: Io, gpa: std.mem.Allocator, server: *parley.Server) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    // --- README:loopback ---
    // A client joined to a server the program holds: a test of the server,
    // or a program that is its own server's client.
    const joined = try parley.Loopback.open(gpa, io, server, .{
        .client = .{ .info = .{ .name = "weather-test", .version = "1.0.0" }, .validator = &validation.json_schema },
    });
    defer joined.close(io);
    try joined.client.connect(io);
    const outcome = try joined.client.callTool(io, arena.allocator(), "forecast", .{ .city = "Faro" }, .{});
    // --- README:loopback ---
    std.debug.assert(std.mem.find(u8, outcome.structured.?.bytes, "Faro") != null);
}

fn overChanges(io: Io, gpa: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var server = try newServer(gpa, io);
    defer server.deinit(io);
    const joined = try parley.Loopback.open(gpa, io, &server, .{
        .client = .{ .info = .{ .name = "weather-app", .version = "1.0.0" }, .validator = null },
    });
    defer joined.close(io);
    const client = &joined.client;
    try client.connect(io);
    // The server ends its streams, so the example's loop ends.
    server.close(io);
    // --- README:changes ---
    // Every page of a list as one slice, fetched again when the server says
    // it changed: the loop ends when the subscription does.
    const changes = try client.subscribe(io, arena.allocator(), .{ .tools_list_changed = true }, .{});
    defer client.unsubscribe(io, changes);
    var tools = try client.listTools(io, arena.allocator(), .{});
    while (try changes.next(io, arena.allocator(), .none)) |changed| {
        if (changed.tools) tools = try client.listTools(io, arena.allocator(), .{});
    }
    // --- README:changes ---
    std.debug.assert(tools.len == 2);
}

// --- README:method ---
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
// --- README:method ---

fn ownMethod(io: Io, gpa: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var counted: Counted = .{};
    var server = try parley.Server.init(gpa, io, .{
        .info = .{ .name = "weather", .version = "1.0.0" },
        .validator = null,
        .middleware = &.{&counted.step},
    });
    defer server.deinit(io);
    try server.addMethod(io, .{ .name = "com.example/nearest" }, nearest);
    const joined = try parley.Loopback.open(gpa, io, &server, .{
        .client = .{ .info = .{ .name = "weather-app", .version = "1.0.0" }, .validator = null },
    });
    defer joined.close(io);
    try joined.client.connect(io);
    const found = try joined.client.request(io, arena.allocator(), "com.example/nearest", .{ .latitude = 41.1, .longitude = -8.6 }, .{});
    std.debug.assert(std.mem.find(u8, found, "Porto") != null);
    std.debug.assert(counted.requests.load(.monotonic) == 1);
}

// --- README:peer ---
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
// --- README:peer ---

fn ownProtocol(io: Io, gpa: std.mem.Allocator) !void {
    var in: Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"version\"}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n");
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    std.debug.assert(try talk(io, gpa, &in, &out.writer));
    std.debug.assert(std.mem.find(u8, out.written(), "{\"version\":\"1.0.0\"}") != null);
}

// --- README:lsp ---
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
// --- README:lsp ---

fn withEditor(io: Io, gpa: std.mem.Allocator) !void {
    const messages = [_][]const u8{
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}
        ,
        \\{"jsonrpc":"2.0","method":"initialized","params":{}}
        ,
        \\{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///a","languageId":"c","version":1,"text":"one\n"}}}
        ,
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///a","version":2},"contentChanges":[{"range":{"start":{"line":1,"character":0},"end":{"line":1,"character":0}},"text":"two\n"}]}}
        ,
        \\{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///a"},"position":{"line":1,"character":0}}}
        ,
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///a","version":3},"contentChanges":[{"range":{},"text":"two\n"}]}}
        ,
        \\{"jsonrpc":"2.0","id":4,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///a"},"position":{"line":1,"character":0}}}
        ,
        \\{"jsonrpc":"2.0","id":3,"method":"shutdown"}
        ,
        \\{"jsonrpc":"2.0","method":"exit"}
        ,
    };
    var sent: Io.Writer.Allocating = .init(gpa);
    defer sent.deinit();
    for (messages) |message| try sent.writer.print("Content-Length: {d}\r\n\r\n{s}", .{ message.len, message });
    var in: Io.Reader = .fixed(sent.written());
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    std.debug.assert(try serveEditor(io, gpa, &in, &out.writer) == 0);
    std.debug.assert(std.mem.find(u8, out.written(), "line 2 of 3") != null);
    std.debug.assert(std.mem.find(u8, out.written(), "\"id\":4,\"result\":null") != null);
}

fn withSkills(io: Io, gpa: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var server = try newServer(gpa, io);
    defer server.deinit(io);
    // --- README:skills ---
    // A skill is a directory of files, each a resource of the server's. The
    // shelf writes its entry: the frontmatter, and every file's digest.
    const shelf = try parley.skills.Shelf.open(gpa, io, &server, .{ .cache = .{ .ttl = .fromSeconds(5 * 60) } });
    defer shelf.deinit();
    try shelf.add(io, .{ .uri = "skill://reading-forecasts", .files = &.{
        .{ .path = "SKILL.md", .bytes = "---\nname: reading-forecasts\ndescription: What a forecast's numbers mean\n---\nSee `scale.md`.\n" },
        .{ .path = "scale.md", .bytes = "Celsius, at two metres.\n" },
    } });
    // --- README:skills ---
    const joined = try parley.Loopback.open(gpa, io, &server, .{
        .client = .{ .info = .{ .name = "weather-app", .version = "1.0.0" }, .validator = null },
    });
    defer joined.close(io);
    const client = &joined.client;
    try client.connect(io);
    // --- README:read-skills ---
    // A client lists skills, and reads a file of one against its entry: one
    // the entry does not name, or whose bytes are others, is `Unverified`.
    const listing = try parley.skills.list(client, io, arena.allocator(), .{});
    const skill = &listing.skills[0];
    const scale = try parley.skills.readFile(client, io, arena.allocator(), skill, try skill.uriOf(arena.allocator(), "scale.md"), .{});
    // --- README:read-skills ---
    std.debug.assert(std.mem.eql(u8, scale, "Celsius, at two metres.\n"));
}

fn withViews(io: Io, gpa: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var server = try newServer(gpa, io);
    defer server.deinit(io);
    // --- README:views ---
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
    // --- README:views ---
    const joined = try parley.Loopback.open(gpa, io, &server, .{ .client = .{
        .info = .{ .name = "weather-app", .version = "1.0.0" },
        .validator = null,
        .extensions = &.{parley.apps.client_extension},
    } });
    defer joined.close(io);
    const client = &joined.client;
    try client.connect(io);
    // --- README:show-views ---
    // A host declares that it shows views (`apps.client_extension`, among
    // its client's `extensions`), finds one by its tool's link, and shows it
    // in a sandboxed frame under the policy written here.
    const tools = try client.listTools(io, arena.allocator(), .{});
    const link = try parley.apps.linkOf(arena.allocator(), &tools[tools.len - 1], client.jsonLimits());
    const page = try parley.apps.read(client, io, arena.allocator(), link.view.?, .{});
    var policy: Io.Writer.Allocating = .init(arena.allocator());
    try parley.apps.writeContentPolicy(&policy.writer, page.wants.origins);
    // --- README:show-views ---
    std.debug.assert(std.mem.find(u8, policy.written(), "connect-src 'self' https://api.example.com;") != null);
}

fn overHttp(io: Io, gpa: std.mem.Allocator, server: *parley.Server) !void {
    // --- README:http ---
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
    // --- README:http ---
    try asked;
}

fn askOverHttp(io: Io, gpa: std.mem.Allocator, port: u16) !void {
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{port});
    // --- README:client ---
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
    // --- README:client ---
}
