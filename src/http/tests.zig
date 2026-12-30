//! The endpoint over a real loopback connection: uplink's server in front
//! of the core, uplink's client asking.
const std = @import("std");
const shakedown = @import("shakedown");
const parley = @import("parley");
const uplink = @import("uplink");
const http = @import("parley.http");
const Endpoint = http.Endpoint;
const SseEndpoint = http.SseEndpoint;

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const Call = parley.Call;

const meta =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}
;

fn echo(_: *Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

fn counted(call: *Call) Call.Error!parley.ToolResult {
    try call.progress(1, 2, null);
    try call.progress(2, 2, null);
    return .ofText("counted");
}

/// Text larger than uplink's body buffer, to be written as it is made: in
/// lines, so an event stream splits nothing it must not.
const large_line = "line of the large answer\n";
const large_lines = 20_000;

fn large(call: *Call, args: struct { progress: bool }) Call.Error!parley.ToolResult {
    if (args.progress) try call.progress(1, 1, null);
    return .ofText(try repeated(call.arena, large_line, large_lines));
}

fn repeated(arena: std.mem.Allocator, line: []const u8, n: usize) error{OutOfMemory}![]const u8 {
    const text = try arena.alloc(u8, line.len * n);
    for (0..n) |i| @memcpy(text[i * line.len ..][0..line.len], line);
    return text;
}

/// A server and an endpoint in front of it, listening on loopback.
const Harness = struct {
    core: parley.Server,
    endpoint: Endpoint,
    sse: SseEndpoint,
    router: uplink.server.Router,
    http: uplink.Server,
    listener: Io.net.Server,
    serving: Io.Future(uplink.Server.ServeError!void),
    client: uplink.Client,
    port: u16,

    /// How the server is run: the `Io` its connections are served on, and
    /// how often a quiet HTTP+SSE stream is kept open.
    const Serving = struct {
        io: ?Io = null,
        sse_keep_alive: Io.Duration = .fromMilliseconds(100),
    };

    fn start(h: *Harness, io: Io) !void {
        return h.startWith(io, .{});
    }

    fn startWith(h: *Harness, io: Io, serving: Serving) !void {
        h.core = try .init(testing.allocator, io, .{ .info = .{ .name = "http", .version = "0" }, .validator = null });
        try h.core.addTool(io, .{ .name = "echo" }, echo);
        try h.core.addTool(io, .{ .name = "counted" }, counted);
        try h.core.addTool(io, .{ .name = "large" }, large);
        try h.core.addTool(io, .{ .name = "stall" }, Stall.handle);
        h.endpoint = .init(testing.allocator, &h.core, .{ .keep_alive = .fromMilliseconds(100) });
        h.router = .init(testing.allocator);
        try h.router.add("/mcp", h.endpoint.handler());
        h.sse = .init(testing.allocator, &h.core, .{ .keep_alive = serving.sse_keep_alive });
        try h.router.add("/sse", h.sse.handler());
        h.http = .init(testing.allocator, h.router.handler(), .{});
        h.listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
        h.port = h.listener.socket.address.getPort();
        h.serving = try io.concurrent(uplink.Server.serve, .{ &h.http, serving.io orelse io, &h.listener });
        h.client = .init(testing.allocator, .{});
    }

    fn stop(h: *Harness, io: Io) void {
        h.client.deinit(io);
        h.http.shutdown(io);
        // serve ends with the shutdown; its result is not what the test checks
        h.serving.await(io) catch {};
        h.http.deinit(io);
        h.endpoint.deinit();
        h.sse.deinit();
        h.listener.deinit(io);
        h.router.deinit();
        h.core.deinit(io);
    }

    const Answer = struct { status: std.http.Status, content_type: []const u8, body: []const u8 };

    fn post(h: *Harness, io: Io, arena: std.mem.Allocator, body: []const u8, extra: []const uplink.Header) !Answer {
        var url_buffer: [64]u8 = undefined;
        const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
        var fields: std.ArrayList(uplink.Header) = .empty;
        try fields.appendSlice(arena, &.{
            .{ .name = "Content-Type", .value = "application/json" },
            .{ .name = "Accept", .value = "application/json, text/event-stream" },
        });
        try fields.appendSlice(arena, extra);
        var response = try h.client.send(io, .{ .method = .post, .url = url, .headers = fields.items, .body = .{ .bytes = body } });
        defer response.deinit(io);
        const content_type = try arena.dupe(u8, response.headers.get("Content-Type") orelse "");
        return .{ .status = response.status, .content_type = content_type, .body = try response.collect(arena, io, .limited(4 << 20)) };
    }
};

fn standard(method: []const u8, name: ?[]const u8) [3]uplink.Header {
    return .{
        .{ .name = "MCP-Protocol-Version", .value = "2026-07-28" },
        .{ .name = "Mcp-Method", .value = method },
        .{ .name = "Mcp-Name", .value = name orelse "" },
    };
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, haystack, needle) == null) {
        std.debug.print("\n{s}\ndoes not contain\n{s}\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

test "a request answered as JSON; one with progress as an event stream ending with its result" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const listed = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}", standard("tools/list", null)[0..2]);
    try expect.equal(std.http.Status.ok, listed.status);
    try testing.expectEqualStrings("application/json", listed.content_type);
    try expectContains(listed.body, "\"name\":\"echo\"");

    const progress = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"counted\",\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{},\"progressToken\":7}}}", &standard("tools/call", "counted"));
    try testing.expectEqualStrings("text/event-stream", progress.content_type);
    const first = std.mem.find(u8, progress.body, "notifications/progress").?;
    const result = std.mem.find(u8, progress.body, "\"text\":\"counted\"").?;
    try testing.expect(first < result);
}

test "an answer larger than a buffer goes out as it is written: as JSON of its length, and as the last event" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const json = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"large\",\"arguments\":{\"progress\":false}," ++ meta ++ "}}", &standard("tools/call", "large"));
    try expect.equal(std.http.Status.ok, json.status);
    try testing.expectEqualStrings("application/json", json.content_type);
    try testing.expect(std.mem.startsWith(u8, json.body, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{"));
    const text = try std.mem.concat(a, u8, &.{ "\"text\":\"", try repeated(a, "line of the large answer\\n", large_lines), "\"" });
    try expectContains(json.body, text);
    try testing.expect(std.mem.endsWith(u8, json.body, "}}"));

    const events = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"large\",\"arguments\":{\"progress\":true},\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{},\"progressToken\":7}}}", &standard("tools/call", "large"));
    try testing.expectEqualStrings("text/event-stream", events.content_type);
    // The last event is the answer, read back by uplink's own reader.
    var in: Io.Reader = .fixed(events.body);
    var data: [1 << 20]u8 = undefined;
    var reader: uplink.wire.sse.Reader = .init(.causeless(&in), &data);
    var last: ?[]const u8 = null;
    while (try reader.next()) |event| last = try a.dupe(u8, event.data);
    const answer = last.?;
    try testing.expect(std.mem.startsWith(u8, answer, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{"));
    try expectContains(answer, text);
}

/// A dynamic tool that answers whatever it is given.
const Marked = struct {
    handler: parley.registry.ToolHandler = .{ .callFn = call },

    fn call(_: *parley.registry.ToolHandler, _: *Call, _: ?[]const u8) Call.Error!parley.registry.ToolResult {
        return .ofText("served");
    }
};

fn page(arena: std.mem.Allocator, prefix: []const u8, n: usize, mark: []const u8) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll("{\"tools\":[");
    for (0..n) |i| {
        if (i != 0) try w.writeByte(',');
        try w.print("{{\"name\":\"{s}{d}\",\"inputSchema\":{{\"type\":\"object\",\"properties\":{{\"a\":{{\"type\":\"string\"{s}}}}}}}}}", .{ prefix, i, mark });
    }
    try w.writeAll("]}");
    return out.written();
}

test "a client keeps the marks of the last listing alone, of the tools that have any, page by page" {
    const io = testing.io;
    var http_client: uplink.Client = .init(testing.allocator, .{});
    defer http_client.deinit(io);
    var remote: Transport = .init(testing.allocator, &http_client, "http://127.0.0.1:1/mcp", .{});
    defer remote.deinit();
    const limits = parley.wire.limitsFor(parley.wire.default_message);
    const mark = ",\"x-mcp-header\":\"A\"";
    // Each page, whether it is a listing's first, and the tools whose marks are then known.
    const Page = struct { prefix: []const u8, mark: []const u8, fresh: bool, known: usize };
    for ([_]Page{
        .{ .prefix = "a", .mark = mark, .fresh = true, .known = 1000 },
        .{ .prefix = "b", .mark = mark, .fresh = true, .known = 1000 },
        .{ .prefix = "c", .mark = mark, .fresh = false, .known = 2000 },
        // The same page again, its tools without marks now.
        .{ .prefix = "c", .mark = "", .fresh = false, .known = 1000 },
        .{ .prefix = "d", .mark = "", .fresh = true, .known = 0 },
    }) |p| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const result = try page(arena.allocator(), p.prefix, 1000, p.mark);
        const seen = try remote.listed(io, limits, arena.allocator(), result, p.fresh);
        try testing.expectEqualStrings(result, seen);
        var held = remote.marks.acquireUncancelable(io);
        defer held.deinit(io);
        try expect.equal(@as(usize, p.known), @as(usize, held.value().count()));
    }
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // A tool named twice, and an entry that is no tool: it is not in the list the application sees.
    const twice = "{\"name\":\"t\",\"inputSchema\":{\"properties\":{\"a\":{\"type\":\"string\"" ++ mark ++ "}}}}";
    const seen = try remote.listed(io, limits, arena.allocator(), "{\"tools\":[" ++ twice ++ ",7," ++ twice ++ "]}", false);
    try testing.expectEqualStrings("{\"tools\":[" ++ twice ++ "," ++ twice ++ "]}", seen);
    var held = remote.marks.acquireUncancelable(io);
    defer held.deinit(io);
    try testing.expect(held.value().get("t") != null);
}

test "a marked integer's header names the argument's very number, however either is written" {
    const io = testing.io;
    var marked: Marked = .{};
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addDynamicTool(io, .{ .name = "marked", .input_schema = "{\"type\":\"object\",\"properties\":{\"account\":{\"type\":\"integer\",\"x-mcp-header\":\"account\"}}}" }, &marked.handler);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { argument: []const u8, header: []const u8, same: bool };
    for ([_]Case{
        .{ .argument = "42", .header = "42", .same = true },
        .{ .argument = "42", .header = "42.0", .same = true },
        .{ .argument = "4.2e1", .header = "42", .same = true },
        .{ .argument = "4200", .header = "42E+2", .same = true },
        .{ .argument = "0", .header = "-0.0", .same = true },
        .{ .argument = "-7", .header = "-7", .same = true },
        .{ .argument = "-7", .header = "7", .same = false },
        .{ .argument = "42", .header = "420", .same = false },
        .{ .argument = "0", .header = "1", .same = false },
        .{ .argument = "9007199254740993", .header = "9007199254740992", .same = false },
        .{ .argument = "42", .header = "0x2A", .same = false },
        .{ .argument = "42", .header = "4_2", .same = false },
        .{ .argument = "42", .header = "42.", .same = false },
        .{ .argument = "42", .header = "42e", .same = false },
        .{ .argument = "42", .header = "", .same = false },
    }) |case| {
        errdefer std.debug.print("argument {s}, header {s}\n", .{ case.argument, case.header });
        const body = try a.print("{{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{{\"name\":\"marked\",\"arguments\":{{\"account\":{s}}},{s}}}}}", .{ case.argument, meta });
        const fields = standard("tools/call", "marked") ++ [_]uplink.Header{.{ .name = "Mcp-Param-account", .value = case.header }};
        const answer = try h.post(io, a, body, &fields);
        try expect.equal(if (case.same) std.http.Status.ok else std.http.Status.bad_request, answer.status);
        try expectContains(answer.body, if (case.same) "served" else "-32020");
    }
}

test "headers that disagree with the body, or are missing, are -32020 with a 400" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const call = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"x\"}," ++ meta ++ "}}";

    const wrong_name = try h.post(io, a, call, &standard("tools/call", "other"));
    try expect.equal(std.http.Status.bad_request, wrong_name.status);
    try expectContains(wrong_name.body, "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32020");
    const no_version = try h.post(io, a, call, standard("tools/call", "echo")[1..]);
    try expect.equal(std.http.Status.bad_request, no_version.status);
    try expectContains(no_version.body, "-32020");
    const encoded = try h.post(io, a, call, &.{
        .{ .name = "MCP-Protocol-Version", .value = "2026-07-28" },
        .{ .name = "Mcp-Method", .value = "tools/call" },
        .{ .name = "Mcp-Name", .value = "=?base64?ZWNobw==?=" },
    });
    try expect.equal(std.http.Status.ok, encoded.status);
    try expectContains(encoded.body, "\"text\":\"x\"");
}

test "what HTTP refuses: other origins, other methods, notifications taken, unknown methods a 404" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const discover = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{" ++ meta ++ "}}";

    const evil = try h.post(io, a, discover, &.{ standard("server/discover", null)[0], standard("server/discover", null)[1], .{ .name = "Origin", .value = "http://evil.example.com" } });
    try expect.equal(std.http.Status.forbidden, evil.status);
    const local = try h.post(io, a, discover, &.{ standard("server/discover", null)[0], standard("server/discover", null)[1], .{ .name = "Origin", .value = "http://localhost:3000" } });
    try expect.equal(std.http.Status.ok, local.status);
    const note = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}", &.{});
    try expect.equal(std.http.Status.accepted, note.status);
    const unknown = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\",\"params\":{" ++ meta ++ "}}", standard("ping", null)[0..2]);
    try expect.equal(std.http.Status.not_found, unknown.status);
    try expectContains(unknown.body, "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32601");
    const unsupported = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"1900-01-01\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}", &.{
        .{ .name = "MCP-Protocol-Version", .value = "1900-01-01" },
        .{ .name = "Mcp-Method", .value = "tools/list" },
    });
    try expect.equal(std.http.Status.bad_request, unsupported.status);
    try expectContains(unsupported.body, "-32022");
}

fn greet(call: *Call) Call.Error!parley.ToolResult {
    const answer = try call.elicit("name", .{ .form = .{
        .message = "Who are you?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\",\"default\":\"ada\"}}}" },
    } }) orelse return error.InputRequired;
    return .ofText(answer.content.?.bytes);
}

fn acceptEmpty(_: *parley.Client.Handlers, _: Io, _: std.mem.Allocator, _: []const u8) parley.Client.HandlerError!parley.types.ElicitResult {
    return .{ .action = .accept, .content = .{ .bytes = "{}" } };
}

const Transport = http.Transport;

fn clientRound(io: Io, h: *Harness, revisions: []const parley.Revision, expected: parley.Client.Era) !void {
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var remote: Transport = .init(testing.allocator, &h.client, url, .{});
    defer remote.deinit();
    var answers: parley.Client.Handlers = .{ .elicit = acceptEmpty };
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .handlers = &answers,
        .revisions = revisions,
    });
    defer client.deinit();
    defer remote.close(io);
    try client.connect(io);
    try expect.equal(expected, client.era);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try client.list(io, a, "tools/list", null, .{});
    const echoed = try client.callTool(io, a, "echo", .{ .text = "over http" }, .{});
    try testing.expectEqualStrings("over http", echoed.content[0].text.text);
    // The user filled nothing: the form's default is the client's to apply.
    const greeted = try client.callTool(io, a, "greet", .{}, .{});
    try testing.expectEqualStrings("{\"name\":\"ada\"}", greeted.content[0].text.text);
}

test "the client over HTTP: modern, and a session whose input comes as the server's requests on the stream" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addTool(io, .{ .name = "greet" }, greet);
    try clientRound(io, &h, &.{.@"2026-07-28"}, .modern);
    try clientRound(io, &h, &.{.@"2025-11-25"}, .session);
}

test "a client whose session the server ended connects again on the same transport" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var remote: Transport = .init(testing.allocator, &h.client, url, .{});
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2025-11-25"},
    });
    defer client.deinit();
    defer remote.close(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try client.connect(io);
    const first = try a.dupe(u8, remote.session.?);
    var ended = try h.client.send(io, .{ .method = .delete, .url = url, .headers = &.{.{ .name = "Mcp-Session-Id", .value = first }} });
    defer ended.deinit(io);
    try expect.equal(std.http.Status.no_content, ended.status);
    try client.connect(io);
    try testing.expect(!std.mem.eql(u8, first, remote.session.?));
    const echoed = try client.callTool(io, a, "echo", .{ .text = "again" }, .{});
    try testing.expectEqualStrings("again", echoed.content[0].text.text);
}

/// Counts the reports of a call's progress.
const Reports = struct {
    progress: parley.Client.Progress = .{ .reportFn = hear },
    count: u32 = 0,

    fn hear(p: *parley.Client.Progress, _: Io, _: parley.Client.Report) void {
        const r: *Reports = @alignCast(@fieldParentPtr("progress", p));
        r.count += 1;
    }
};

test "a client over HTTP hears a call's progress and a list's changes, in either era" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    for ([_]parley.Revision{ .@"2026-07-28", .@"2025-11-25" }) |revision| {
        var remote: Transport = .init(testing.allocator, &h.client, url, .{});
        defer remote.deinit();
        var client: parley.Client = .init(testing.allocator, remote.transport(), .{
            .info = .{ .name = "c", .version = "1" },
            .validator = null,
            .revisions = &.{revision},
        });
        defer client.deinit();
        defer remote.close(io);
        try client.connect(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var reports: Reports = .{};
        _ = try client.callTool(io, a, "counted", .{}, .{ .progress = &reports.progress });
        try expect.equal(@as(u32, 2), reports.count);

        const changes = try client.subscribe(io, a, .{ .tools_list_changed = true }, .{});
        defer client.unsubscribe(io, changes);
        try h.core.addTool(io, .{ .name = "late" }, counted);
        const within: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };
        try testing.expect((try changes.next(io, a, within)).?.tools);
        try testing.expect(try h.core.removeTool(io, "late", null));
        try testing.expect((try changes.next(io, a, within)).?.tools);
        try testing.expect(changes.end(io) == null);
    }
}

/// A session server whose answer to a call is its script's, in place of
/// parley's own: what the client must take from any server.
const Scripted = struct {
    handler: uplink.server.Handler = .{ .handleFn = handle },
    script: Script,
    /// Whether `notifications/initialized` was taken.
    ready: std.atomic.Value(bool) = .init(false),
    /// The call's id, and how often its stream was reopened.
    called: std.atomic.Value(i64) = .init(0),
    reopened: std.atomic.Value(u32) = .init(0),
    http: uplink.Server,
    listener: Io.net.Server,
    serving: Io.Future(uplink.Server.ServeError!void),
    web: uplink.Client,
    url_buffer: [64]u8,
    remote: Transport,
    client: parley.Client,

    const Script = enum {
        /// The call's stream, and the first that reopens it, close before
        /// the answer; the next is never answered.
        closes_twice,
        /// The call's stream closes before the answer, which the one that
        /// reopens it has: the server asks for three seconds between them.
        answers_later,
        /// The call's answer begins, as events or as JSON, and nothing comes
        /// after its head.
        stalls_in_events,
        stalls_in_json,
        /// The call's stream asks something of the client, whose answer is
        /// read and never taken.
        holds_the_reply,
        /// The call is answered, once the session is ready: its
        /// `notifications/initialized` was taken, which must name the
        /// session's version.
        strict,
        /// No notification is taken.
        deaf,
        /// A notification is read, and never answered.
        mute,
        /// The call's stream has 8 MB of notifications before its answer.
        chatters,
    };

    /// Serves `script`, and a client of 2025-11-25 whose requests take
    /// `timeout` at most.
    fn start(s: *Scripted, io: Io, script: Script, timeout: Io.Duration) !void {
        s.handler = .{ .handleFn = handle };
        s.script = script;
        s.ready = .init(false);
        s.called = .init(0);
        s.reopened = .init(0);
        s.http = .init(testing.allocator, &s.handler, .{});
        s.listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
        s.serving = try io.concurrent(uplink.Server.serve, .{ &s.http, io, &s.listener });
        s.web = .init(testing.allocator, .{});
        const url = try std.mem.print(&s.url_buffer, "http://127.0.0.1:{d}/mcp", .{s.listener.socket.address.getPort()});
        s.remote = .init(testing.allocator, &s.web, url, .{});
        s.client = .init(testing.allocator, s.remote.transport(), .{
            .info = .{ .name = "c", .version = "1" },
            .validator = null,
            .revisions = &.{.@"2025-11-25"},
            .timeout = timeout,
        });
    }

    fn stop(s: *Scripted, io: Io) void {
        s.remote.close(io);
        s.client.deinit();
        s.remote.deinit();
        s.web.deinit(io);
        s.http.shutdown(io);
        // serve ends with the shutdown; its result is not what the test checks
        s.serving.await(io) catch {};
        s.http.deinit(io);
        s.listener.deinit(io);
    }

    /// Connects, and calls a tool.
    fn call(s: *Scripted, io: Io, arena: std.mem.Allocator) !parley.Client.ToolOutcome {
        try s.client.connect(io);
        return s.client.callTool(io, arena, "any", .{}, .{});
    }

    fn handle(h: *uplink.server.Handler, io: Io, request: *uplink.server.Request, response: *uplink.server.Response) anyerror!void {
        const s: *Scripted = @alignCast(@fieldParentPtr("handler", h));
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        if (request.method.eql(.get)) {
            // The session's own stream: there is none.
            if (request.headers.get("Last-Event-ID") == null) {
                response.status = .method_not_allowed;
                return response.end(io);
            }
            return s.reopen(io, request, response, s.reopened.fetchAdd(1, .acq_rel));
        }
        const body = try request.collect(arena, io, .limited(1 << 16));
        const message = try parley.wire.decode(arena, body, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
        if (s.script == .holds_the_reply and message == .result) {
            _ = try request.gone(io, .none);
            return;
        }
        if (s.script == .mute and message == .notification) {
            _ = try request.gone(io, .none);
            return;
        }
        if (message != .request) {
            const version = request.headers.get("MCP-Protocol-Version") orelse "";
            const taken = s.script != .deaf and std.mem.eql(u8, version, "2025-11-25");
            if (taken) s.ready.store(true, .release);
            response.status = if (taken) .accepted else .bad_request;
            return response.end(io);
        }
        const id = message.request.id;
        if (std.mem.eql(u8, message.request.method, "initialize")) {
            try response.header("Content-Type", "application/json");
            try response.header("Mcp-Session-Id", "scripted");
            var out: Io.Writer.Allocating = .init(arena);
            try parley.wire.writeResult(&out.writer, .{ .id = id, .result = "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"serverInfo\":{\"name\":\"s\",\"version\":\"0\"}}" }, .{});
            return response.send(io, out.written());
        }
        s.called.store(id.integer, .release);
        switch (s.script) {
            .closes_twice => return closed(io, response, "id: 1\nretry: 10\ndata:\n\n"),
            .answers_later => return closed(io, response, "id: 1\nretry: 3000\ndata:\n\n"),
            .stalls_in_events, .stalls_in_json => {
                try response.header("Content-Type", if (s.script == .stalls_in_json) "application/json" else "text/event-stream");
                try response.flush(io);
                _ = try request.gone(io, .none);
            },
            .holds_the_reply => return closed(io, response, "data: {\"jsonrpc\":\"2.0\",\"id\":\"asked\",\"method\":\"ping\"}\n\n"),
            .strict, .deaf, .mute => {
                try response.header("Content-Type", "application/json");
                var out: Io.Writer.Allocating = .init(arena);
                if (s.ready.load(.acquire))
                    try parley.wire.writeResult(&out.writer, .{ .id = id, .result = "{\"content\":[]}" }, .{})
                else
                    try parley.wire.writeFailure(&out.writer, .{ .id = id, .code = .invalid_request, .message = "the session is not initialized", .data = null }, .{});
                return response.send(io, out.written());
            },
            .chatters => {
                const sse = uplink.wire.sse;
                const said = try std.mem.concat(arena, u8, &.{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{\"level\":\"info\",\"data\":\"", try repeated(arena, "p", 8 << 10), "\"}}" });
                try response.header("Content-Type", "text/event-stream");
                const w = try response.writer(io);
                for (0..1000) |_| try sse.writeEvent(w, .{ .data = said });
                var out: Io.Writer.Allocating = .init(arena);
                try parley.wire.writeResult(&out.writer, .{ .id = id, .result = "{\"content\":[]}" }, .{});
                try sse.writeEvent(w, .{ .data = out.written() });
                return response.end(io);
            },
        }
    }

    fn reopen(s: *Scripted, io: Io, request: *uplink.server.Request, response: *uplink.server.Response, nth: u32) anyerror!void {
        switch (s.script) {
            .closes_twice => {
                if (nth == 0) return closed(io, response, "id: 2\nretry: 10\ndata:\n\n");
                _ = try request.gone(io, .none);
            },
            .answers_later => {
                var buffer: [256]u8 = undefined;
                return closed(io, response, try std.mem.print(&buffer, "id: 2\ndata: {{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"content\":[]}}}}\n\n", .{s.called.load(.acquire)}));
            },
            .stalls_in_events, .stalls_in_json, .holds_the_reply, .strict, .deaf, .mute, .chatters => return error.TestUnexpectedReopening,
        }
    }

    /// An event stream of `events`, closed after them.
    fn closed(io: Io, response: *uplink.server.Response, events: []const u8) !void {
        try response.header("Content-Type", "text/event-stream");
        return response.send(io, events);
    }
};

test "a call whose reopened stream closes too, and is then never answered, times out" {
    const io = testing.io;
    var s: Scripted = undefined;
    try s.start(io, .closes_twice, .fromSeconds(1));
    defer s.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try expect.failure(error.TimedOut, s.call(io, arena.allocator()));
    try testing.expect(s.reopened.load(.acquire) >= 2);
}

test "a call's arena holds its answer, not the events that came before it" {
    const io = testing.io;
    var s: Scripted = undefined;
    try s.start(io, .chatters, .fromSeconds(30));
    defer s.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try s.call(io, arena.allocator());
    try testing.expect(arena.queryCapacity() < 1 << 20);
}

test "a session's initialized notification names its version, and connect fails where the server does not take it" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var strict: Scripted = undefined;
    try strict.start(io, .strict, .fromSeconds(5));
    defer strict.stop(io);
    _ = try strict.call(io, arena.allocator());
    var deaf: Scripted = undefined;
    try deaf.start(io, .deaf, .fromSeconds(5));
    defer deaf.stop(io);
    try expect.failure(error.Refused, deaf.client.connect(io));
}

test "connect ends within the client's time where the server never answers the initialized notification" {
    const io = testing.io;
    var s: Scripted = undefined;
    try s.start(io, .mute, .fromSeconds(1));
    defer s.stop(io);
    try expect.failure(error.TimedOut, s.client.connect(io));
}

test "a call whose answer stops partway times out, as JSON and as an event stream" {
    const io = testing.io;
    for ([_]Scripted.Script{ .stalls_in_events, .stalls_in_json }) |script| {
        var s: Scripted = undefined;
        try s.start(io, script, .fromMilliseconds(500));
        defer s.stop(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        try expect.failure(error.TimedOut, s.call(io, arena.allocator()));
    }
}

test "a call's time covers the wait a server asks for before its stream is reopened" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    {
        var s: Scripted = undefined;
        try s.start(io, .answers_later, .fromSeconds(1));
        defer s.stop(io);
        try expect.failure(error.TimedOut, s.call(io, arena.allocator()));
        try expect.equal(@as(u32, 0), s.reopened.load(.acquire));
    }
    var s: Scripted = undefined;
    try s.start(io, .answers_later, .fromSeconds(30));
    defer s.stop(io);
    _ = try s.call(io, arena.allocator());
    try expect.equal(@as(u32, 1), s.reopened.load(.acquire));
}

test "a call's time covers the client's answer to what the server asks during it" {
    const io = testing.io;
    var s: Scripted = undefined;
    try s.start(io, .holds_the_reply, .fromSeconds(1));
    defer s.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const asked = Io.Clock.awake.now(io);
    try expect.failure(error.TimedOut, s.call(io, arena.allocator()));
    // The call's own time, and not the connection's without a byte.
    try testing.expect(asked.untilNow(io, .awake).toSeconds() < 20);
}

/// An `Io` with no task to spare.
const Serial = shakedown.Layer(u8, .{
    .concurrent = struct {
        fn concurrent(_: ?*anyopaque, _: usize, _: std.mem.Alignment, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque, *anyopaque) void) Io.ConcurrentError!*Io.AnyFuture {
            return error.ConcurrencyUnavailable;
        }
    }.concurrent,
    .groupConcurrent = struct {
        fn groupConcurrent(_: ?*anyopaque, _: *Io.Group, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
            return error.ConcurrencyUnavailable;
        }
    }.groupConcurrent,
});

test "a session client with no task for the session's stream is refused at connect, where it would miss what the server sends" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var serial: Serial = .init(io, 0);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var remote: Transport = .init(testing.allocator, &h.client, url, .{});
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2025-11-25"},
    });
    defer client.deinit();
    defer remote.close(io);
    try expect.failure(error.ConcurrencyUnavailable, client.connect(serial.io()));
}

test "a request the Io has no task to bound is refused by name before it is sent, never as the connection closed" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var serial: Serial = .init(io, 0);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var remote: Transport = .init(testing.allocator, &h.client, url, .{});
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2025-11-25"},
    });
    defer client.deinit();
    defer remote.close(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var exchange: parley.Client.Exchange = .{
        .id = .{ .integer = 1 },
        .method = "ping",
        .message = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}",
        .revision = .@"2025-11-25",
        .timeout = .fromSeconds(5),
        .client = &client,
    };
    try expect.failure(error.ConcurrencyUnavailable, remote.transport().request(serial.io(), arena.allocator(), &exchange));
}

/// An `Io` whose every group task starts a while after it is asked for, as
/// on a machine busy with other work: the session's GET is late.
const Late = shakedown.Layer(u8, .{
    .groupConcurrent = struct {
        const Delayed = struct {
            base: Io,
            start: *const fn (*const anyopaque) void,
            context: [256]u8 align(16),

            fn run(raw: *const anyopaque) void {
                const d: *const Delayed = @ptrCast(@alignCast(raw));
                d.base.sleep(.fromMilliseconds(300), .awake) catch return;
                d.start(&d.context);
            }
        };
        fn groupConcurrent(userdata: ?*anyopaque, group: *Io.Group, context: []const u8, alignment: std.mem.Alignment, start: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
            const base = Late.of(userdata).base;
            if (context.len > 256 or alignment.toByteUnits() > 16) return base.vtable.groupConcurrent(base.userdata, group, context, alignment, start);
            var d: Delayed = .{ .base = base, .start = start, .context = undefined };
            @memcpy(d.context[0..context.len], context);
            return base.vtable.groupConcurrent(base.userdata, group, std.mem.asBytes(&d), .of(Delayed), Delayed.run);
        }
    }.groupConcurrent,
});

test "connect returns once the session's stream is answered, however late its task starts: what the server sends on it after is not lost" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var late: Late = .init(io, 0);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var remote: Transport = .init(testing.allocator, &h.client, url, .{});
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2025-11-25"},
    });
    defer client.deinit();
    defer remote.close(io);
    try client.connect(late.io());
    // The server holds the session's stream before the client's first
    // request: a server-to-client request a tool call starts goes to it.
    var held = h.endpoint.sessions.acquireUncancelable(io);
    defer held.deinit(io);
    try expect.equal(@as(usize, 1), held.value().items.len);
    try testing.expect(held.value().items[0].streaming.load(.acquire) == .open);
}

test "a session whose initialize goes unanswered is the endpoint's alone, and others open and are found after it" {
    const io = testing.io;
    const fio = try shakedown.FaultIo.init(testing.allocator, io, .{});
    defer fio.deinit();
    var h: Harness = undefined;
    try h.startWith(io, .{ .io = fio.io() });
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The next write, the answer's, is canceled. The client may ask again on
    // another connection: how it fares is not what the test checks.
    try fio.setPlan(&.{.{ .at = .{ .nth = .{ .call = .net_write, .n = 1 } }, .fault = .cancel }});
    _ = openSession(&h, io, a, "2025-11-25") catch "";
    try expect.equal(@as(usize, 1), fio.fired().len);
    const session = try openSession(&h, io, a, "2025-11-25");
    const answer = try h.post(io, a, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}", &.{
        .{ .name = "Mcp-Session-Id", .value = session },
        .{ .name = "MCP-Protocol-Version", .value = "2025-11-25" },
    });
    try expect.equal(std.http.Status.ok, answer.status);
    try expectContains(answer.body, "\"id\":2,\"result\":{}");
}

test "a session's stream ends when the session is deleted" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var opened = try h.client.send(io, .{ .method = .post, .url = url, .headers = &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
    }, .body = .{ .bytes = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}" } });
    const session = try arena.allocator().dupe(u8, opened.headers.get("Mcp-Session-Id") orelse return error.TestNoSession);
    _ = try opened.collect(arena.allocator(), io, .limited(1 << 16));
    opened.deinit(io);
    stream_open.store(false, .release);
    var streaming = try io.concurrent(readStream, .{ &h, io, url, session });
    // reached only when the test failed first; how the reader ends is not what it checks
    defer streaming.cancel(io) catch {};
    try Stall.until(&stream_open);
    var deleted = try h.client.send(io, .{ .method = .delete, .url = url, .headers = &.{
        .{ .name = "Mcp-Session-Id", .value = session },
        .{ .name = "MCP-Protocol-Version", .value = "2025-11-25" },
    } });
    defer deleted.deinit(io);
    try expect.equal(std.http.Status.no_content, deleted.status);
    // The stream ends with the session: its reader returns, the server still up.
    try streaming.await(io);
}

/// The session's GET, its answer's head read. Its reads end within a few
/// seconds, and its connection is not one to keep.
fn getStream(h: *Harness, io: Io, session: []const u8) !uplink.Response {
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    return h.client.send(io, .{ .method = .get, .url = url, .timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } }, .headers = &.{
        .{ .name = "Accept", .value = "text/event-stream" },
        .{ .name = "Connection", .value = "close" },
        .{ .name = "Mcp-Session-Id", .value = session },
        .{ .name = "MCP-Protocol-Version", .value = "2025-11-25" },
    } });
}

test "a session's stream is kept open by comments while it is quiet, and ends when its client leaves, which may open another" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const session = try openSession(&h, io, arena.allocator(), "2025-11-25");
    {
        var stream = try getStream(&h, io, session);
        defer stream.deinit(io);
        try expect.equal(std.http.Status.ok, stream.status);
        // The comment its head goes out with, and those of its quiet.
        try testing.expectEqualStrings(":\n\n:\n\n:\n\n", try stream.reader(io).take(9));
        var second = try getStream(&h, io, session);
        defer second.deinit(io);
        try expect.equal(std.http.Status.conflict, second.status);
    }
    var tries: u32 = 0;
    while (tries < 200) : (tries += 1) {
        var again = try getStream(&h, io, session);
        defer again.deinit(io);
        if (again.status == .ok) {
            // Its own, whole: what changes goes out on it, once it waits.
            try testing.expectEqualStrings(":\n\n:\n\n", try again.reader(io).take(6));
            try h.core.addTool(io, .{ .name = "later" }, echo);
            var data: [1024]u8 = undefined;
            var events: uplink.wire.sse.Reader = .init(again.readEnd(io), &data);
            try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\",\"params\":{}}", (try events.next()).?.data);
            break;
        }
        try expect.equal(std.http.Status.conflict, again.status);
        try io.sleep(.fromMilliseconds(10), .awake);
    } else return error.TestExpectedStream;
}

test "a session ended to make room for another ends its stream too" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    h.endpoint.options.max_sessions = 1;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try openSession(&h, io, a, "2025-11-25");
    var stream = try getStream(&h, io, first);
    defer stream.deinit(io);
    try expect.equal(std.http.Status.ok, stream.status);
    _ = try openSession(&h, io, a, "2025-11-25");
    // Read to its end, within the request's time.
    _ = try stream.collect(a, io, .limited(1 << 16));
}

test "a session a request waits on is not idle: opening others neither ends it nor takes its place first" {
    const io = testing.io;
    const cases = [_]struct { idle: Io.Duration, max: u32 }{
        .{ .idle = .fromMilliseconds(50), .max = 1024 },
        .{ .idle = .fromSeconds(600), .max = 2 },
    };
    for (cases) |case| {
        var h: Harness = undefined;
        try h.start(io);
        defer h.stop(io);
        try h.core.addTool(io, .{ .name = "greet" }, greet);
        h.endpoint.options.session_idle = case.idle;
        h.endpoint.options.max_sessions = case.max;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const session = try openSessionAs(&h, io, a, "2025-03-26", "{\"elicitation\":{}}");
        var url_buffer: [64]u8 = undefined;
        // The call, whose handler waits for the user's answer.
        var calling = try h.client.send(io, .{ .method = .post, .url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port}), .headers = &.{
            .{ .name = "Content-Type", .value = "application/json" },
            .{ .name = "Accept", .value = "application/json, text/event-stream" },
            .{ .name = "Mcp-Session-Id", .value = session },
        }, .body = .{ .bytes = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"greet\"}}" } });
        defer calling.deinit(io);
        const data = try a.alloc(u8, 1 << 16);
        var events: uplink.wire.sse.Reader = .init(calling.readEnd(io), data);
        const asked = try parley.wire.decode(a, (try events.next()).?.data, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
        try testing.expectEqualStrings("elicitation/create", asked.request.method);

        // Two more sessions, the first idle by the time the second opens.
        const idle = try openSession(&h, io, a, "2025-03-26");
        try io.sleep(.fromMilliseconds(100), .awake);
        _ = try openSession(&h, io, a, "2025-03-26");
        const ping = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\"}";
        try expect.equal(std.http.Status.not_found, (try postOn(&h, io, a, idle, ping)).status);

        const answer = try a.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"action\":\"accept\",\"content\":{{\"name\":\"ada\"}}}}}}", .{asked.request.id.integer});
        try expect.equal(std.http.Status.accepted, (try postOn(&h, io, a, session, answer)).status);
        const answered = (try events.next()).?.data;
        try expectContains(answered, "\"id\":2,\"result\"");
        try expectContains(answered, "ada");
        // The end of the call is a use of the session too.
        try expect.equal(std.http.Status.ok, (try postOn(&h, io, a, session, ping)).status);
    }
}

var stream_open: std.atomic.Value(bool) = .init(false);

/// Opens the session's stream and reads it to its end.
fn readStream(h: *Harness, io: Io, url: []const u8, session: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var stream = try h.client.send(io, .{ .method = .get, .url = url, .headers = &.{
        .{ .name = "Accept", .value = "text/event-stream" },
        .{ .name = "Mcp-Session-Id", .value = session },
        .{ .name = "MCP-Protocol-Version", .value = "2025-11-25" },
    } });
    defer stream.deinit(io);
    try expect.equal(std.http.Status.ok, stream.status);
    stream_open.store(true, .release);
    _ = try stream.collect(arena.allocator(), io, .limited(1 << 16));
}

/// A tool that runs until it is stopped, and says how it ended.
const Stall = struct {
    var started: std.atomic.Value(bool) = .init(false);
    var canceled: std.atomic.Value(bool) = .init(false);

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        started.store(true, .release);
        call.io.sleep(.fromSeconds(60), .awake) catch {
            canceled.store(true, .release);
            return error.Canceled;
        };
        return .ofText("woke");
    }

    fn until(flag: *std.atomic.Value(bool)) !void {
        var waited: u32 = 0;
        while (!flag.load(.acquire) and waited < 1000) : (waited += 1) try testing.io.sleep(.fromMilliseconds(10), .awake);
        try testing.expect(flag.load(.acquire));
    }
};

fn postStall(h: *Harness, io: Io) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try h.post(io, arena.allocator(), "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"stall\"," ++ meta ++ "}}", &standard("tools/call", "stall"));
}

test "a client that closes its stream stops the call: the handler is canceled" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    Stall.started.store(false, .release);
    Stall.canceled.store(false, .release);
    var calling = try io.concurrent(postStall, .{ &h, io });
    try Stall.until(&Stall.started);
    // the client gives up; how its own call ends is not what the test checks
    calling.cancel(io) catch {};
    try Stall.until(&Stall.canceled);
}

fn callStall(client: *parley.Client, io: Io) parley.Client.CallError!void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try client.callTool(io, arena.allocator(), "stall", .{}, .{});
}

test "a session's call over HTTP that times out, or is canceled, is stopped at the server" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    for ([_]Io.Duration{ .fromSeconds(1), .fromSeconds(60) }, [_]bool{ false, true }) |timeout, canceled| {
        var remote: Transport = .init(testing.allocator, &h.client, url, .{});
        defer remote.deinit();
        var client: parley.Client = .init(testing.allocator, remote.transport(), .{
            .info = .{ .name = "c", .version = "1" },
            .validator = null,
            .revisions = &.{.@"2025-11-25"},
            .timeout = timeout,
        });
        defer client.deinit();
        defer remote.close(io);
        try client.connect(io);
        Stall.started.store(false, .release);
        Stall.canceled.store(false, .release);
        var calling = try io.concurrent(callStall, .{ &client, io });
        defer if (calling.cancel(io)) |_| {} else |_| {};
        try Stall.until(&Stall.started);
        const ended = if (canceled) calling.cancel(io) else calling.await(io);
        try expect.failure(@as(parley.Client.CallError, if (canceled) error.Canceled else error.TimedOut), ended);
        try Stall.until(&Stall.canceled);
    }
}

/// Admits everyone, until it is shut.
const Shutting = struct {
    access: http.Access = .{ .admitFn = admit },
    shut: std.atomic.Value(bool) = .init(false),

    fn admit(a: *http.Access, _: Io, arena: std.mem.Allocator, _: *const uplink.server.Request) http.Access.Error!http.Admission {
        const s: *const Shutting = @alignCast(@fieldParentPtr("access", a));
        if (s.shut.load(.acquire)) return .{ .refused = .{ .status = .unauthorized, .challenge = "Bearer" } };
        const pass = try arena.create(http.Pass);
        pass.* = .{ .principal = null };
        return .{ .admitted = pass };
    }
};

/// Admits the user whose name is the request's credentials, one at a time,
/// and counts what it admits and what comes without the version.
const OneUser = struct {
    access: http.Access = .{ .admitFn = admit },
    user: std.atomic.Value(User) = .init(.ada),
    admitted: std.atomic.Value(u32) = .init(0),
    unversioned: std.atomic.Value(u32) = .init(0),

    const User = enum(u8) { ada, bob };

    fn admit(a: *http.Access, _: Io, arena: std.mem.Allocator, request: *const uplink.server.Request) http.Access.Error!http.Admission {
        const o: *OneUser = @alignCast(@fieldParentPtr("access", a));
        const version = request.headers.get("MCP-Protocol-Version") orelse "";
        if (!std.mem.eql(u8, version, "2026-07-28")) _ = o.unversioned.fetchAdd(1, .acq_rel);
        const given = request.headers.get("Authorization") orelse "";
        if (!std.mem.eql(u8, given, @tagName(o.user.load(.acquire)))) return .{ .refused = .{ .status = .unauthorized, .challenge = "Bearer" } };
        _ = o.admitted.fetchAdd(1, .acq_rel);
        const pass = try arena.create(http.Pass);
        pass.* = .{ .principal = null };
        return .{ .admitted = pass };
    }
};

/// Signs in as ada, and as bob once ada is refused.
const SignsIn = struct {
    authorizing: Transport.Authorization = .{ .vtable = &.{ .credentials = credentials, .nonce = nonce, .refused = refused } },
    user: std.atomic.Value(OneUser.User) = .init(.ada),

    fn credentials(a: *Transport.Authorization, _: Io, _: std.mem.Allocator, _: []const u8, _: []const u8) Transport.Authorization.Error!?Transport.Authorization.Credentials {
        const s: *SignsIn = @alignCast(@fieldParentPtr("authorizing", a));
        return .{ .authorization = @tagName(s.user.load(.acquire)) };
    }

    fn nonce(_: *Transport.Authorization, _: Io, _: []const u8, _: []const u8) void {}

    fn refused(a: *Transport.Authorization, _: Io, _: ?[]const u8, _: u16, _: []const []const u8) Transport.Authorization.Error!bool {
        const s: *SignsIn = @alignCast(@fieldParentPtr("authorizing", a));
        return s.user.swap(.bob, .acq_rel) == .ada;
    }
};

test "answers kept for one user are let go when another signs in, and every message names its version" {
    const io = testing.io;
    var one: OneUser = .{};
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    h.endpoint.options.access = &one.access;
    h.core.options.cache.tools.ttl = .fromSeconds(60 * 60);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var auth: SignsIn = .{};
    var remote: Transport = .init(testing.allocator, &h.client, url, .{ .authorization = &auth.authorizing });
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2026-07-28"},
        .cache = .{},
    });
    defer client.deinit();
    defer remote.close(io);
    try client.connect(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try client.listTools(io, a, .{});
    const before = one.admitted.load(.acquire);
    _ = try client.listTools(io, a, .{});
    try expect.equal(before, one.admitted.load(.acquire));

    one.user.store(.bob, .release);
    // Taken from bob, whom ada's refusal had sign in.
    try client.notify(io, a, "notifications/com.example/tick", .{});
    try expect.equal(before + 1, one.admitted.load(.acquire));
    _ = try client.listTools(io, a, .{});
    try expect.equal(before + 2, one.admitted.load(.acquire));
    try expect.equal(@as(u32, 0), one.unversioned.load(.acquire));
}

test "a refused request that finds no memory anywhere gives its connection back" {
    const io = testing.io;
    var one: OneUser = .{};
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    h.endpoint.options.access = &one.access;
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var auth: SignsIn = .{};
    var remote: Transport = .init(testing.allocator, &h.client, url, .{ .authorization = &auth.authorizing });
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2026-07-28"},
    });
    defer client.deinit();
    defer remote.close(io);
    try client.connect(io);
    // Refused as ada and answered as bob, each allocation of the call's
    // memory failing in turn.
    one.user.store(.bob, .release);
    var index: usize = 0;
    while (true) : (index += 1) {
        auth.user.store(.ada, .release);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var failing: testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = index });
        const listed = client.list(io, failing.allocator(), "tools/list", null, .{});
        try expect.equal(@as(u32, 0), h.client.stats().in_use);
        if (listed) |_| {} else |_| try testing.expect(failing.has_induced_failure);
        if (!failing.has_induced_failure) break;
    }
}

/// Has no credentials, and gets none: the user it asks to sign in does not
/// answer, and, while it is `held`, nor does asking for what there are.
const Unanswered = struct {
    authorizing: Transport.Authorization = .{ .vtable = &.{ .credentials = credentials, .nonce = nonce, .refused = refused } },
    held: std.atomic.Value(bool) = .init(false),
    waiting: std.atomic.Value(bool) = .init(false),
    /// How often the user was asked.
    asked: std.atomic.Value(u32) = .init(0),

    fn of(a: *Transport.Authorization) *Unanswered {
        return @alignCast(@fieldParentPtr("authorizing", a));
    }

    fn wait(u: *Unanswered, io: Io) error{Canceled}!void {
        u.waiting.store(true, .release);
        return io.sleep(.fromSeconds(60), .awake);
    }

    fn credentials(a: *Transport.Authorization, io: Io, _: std.mem.Allocator, _: []const u8, _: []const u8) Transport.Authorization.Error!?Transport.Authorization.Credentials {
        const u = of(a);
        if (u.held.load(.acquire)) try u.wait(io);
        return null;
    }

    fn nonce(_: *Transport.Authorization, _: Io, _: []const u8, _: []const u8) void {}

    fn refused(a: *Transport.Authorization, io: Io, _: ?[]const u8, _: u16, _: []const []const u8) Transport.Authorization.Error!bool {
        const u = of(a);
        _ = u.asked.fetchAdd(1, .acq_rel);
        try u.wait(io);
        return false;
    }
};

test "a session's call canceled as its user is asked to sign in ends then, and the notice of it asks nobody" {
    const io = testing.io;
    var shutting: Shutting = .{};
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    h.endpoint.options.access = &shutting.access;
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    // The call's own sign-in is waited for, or another's, which has the
    // credentials meanwhile.
    for ([_]bool{ false, true }) |held| {
        shutting.shut.store(false, .release);
        var auth: Unanswered = .{};
        var remote: Transport = .init(testing.allocator, &h.client, url, .{ .authorization = &auth.authorizing });
        defer remote.deinit();
        var client: parley.Client = .init(testing.allocator, remote.transport(), .{
            .info = .{ .name = "c", .version = "1" },
            .validator = null,
            .revisions = &.{.@"2025-11-25"},
        });
        defer client.deinit();
        defer remote.close(io);
        try client.connect(io);
        shutting.shut.store(true, .release);
        auth.held.store(held, .release);
        var calling = try io.concurrent(callStall, .{ &client, io });
        defer if (calling.cancel(io)) |_| {} else |_| {};
        try Stall.until(&auth.waiting);
        const canceled = Io.Clock.awake.now(io);
        try expect.failure(@as(parley.Client.CallError, error.Canceled), calling.cancel(io));
        try testing.expect(canceled.untilNow(io, .awake).toSeconds() < 30);
        try expect.equal(@as(u32, if (held) 0 else 1), auth.asked.load(.acquire));
        // The server took no notice of it, which is said once, until it takes
        // something again.
        try testing.expect(client.hearing.load(.acquire) == .untold);
        auth.held.store(false, .release);
        shutting.shut.store(false, .release);
        try client.ping(io, .{});
        try testing.expect(client.hearing.load(.acquire) == .told);
    }
}

/// A tool whose answer becomes an event stream at once (a log line before
/// its result), then runs until it is stopped.
const StallStreaming = struct {
    var started: std.atomic.Value(bool) = .init(false);

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        call.sink.send(call.io, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{\"level\":\"info\",\"data\":\"waiting\"}}") catch return error.Canceled;
        started.store(true, .release);
        try call.io.sleep(.fromSeconds(60), .awake);
        return .ofText("woke");
    }
};

fn callStallStreaming(client: *parley.Client, io: Io) parley.Client.CallError!void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try client.callTool(io, arena.allocator(), "stall_streaming", .{}, .{});
}

test "a call canceled while its answer's event stream is read comes back Canceled" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addTool(io, .{ .name = "stall_streaming" }, StallStreaming.handle);
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var remote: Transport = .init(testing.allocator, &h.client, url, .{});
    defer remote.deinit();
    var client: parley.Client = .init(testing.allocator, remote.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .revisions = &.{.@"2026-07-28"},
    });
    defer client.deinit();
    defer remote.close(io);
    try client.connect(io);
    StallStreaming.started.store(false, .release);
    var calling = try io.concurrent(callStallStreaming, .{ &client, io });
    try Stall.until(&StallStreaming.started);
    // The log line is on its way: the client reads the stream for the
    // answer when the cancel lands.
    try io.sleep(.fromMilliseconds(200), .awake);
    try expect.failure(error.Canceled, calling.cancel(io));
}

fn cancelServing(serving: *Io.Future(void), io: Io) void {
    serving.cancel(io);
}

test "a request whose connection's task is canceled while its handler runs is not answered, and its connection ends" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    Stall.started.store(false, .release);
    // A connection of the test's own, served on a task the test cancels.
    var listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    const raw = try listener.socket.address.connect(io, .{ .mode = .stream });
    defer raw.close(io);
    const accepted = try listener.accept(io);
    var serving = try io.concurrent(uplink.Server.serveConnection, .{ &h.http, io, accepted });
    const body = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"stall\"," ++ meta ++ "}}";
    var write_buffer: [1024]u8 = undefined;
    var w = raw.writer(io, &write_buffer);
    try w.interface.print("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nAccept: application/json, text/event-stream\r\n" ++
        "MCP-Protocol-Version: 2026-07-28\r\nMcp-Method: tools/call\r\nMcp-Name: stall\r\nContent-Length: {d}\r\n\r\n{s}", .{ body.len, body });
    try w.interface.flush();
    try Stall.until(&Stall.started);
    var canceling = try io.concurrent(cancelServing, .{ &serving, io });
    defer canceling.await(io);
    // What comes back before the connection ends: nothing, where a handler
    // that took the cancel for an answer had its response ended as a 200.
    var read_buffer: [1024]u8 = undefined;
    var r = raw.reader(io, &read_buffer);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var piece: [256]u8 = undefined;
    while (std.mem.find(u8, got.items, "\r\n\r\n") == null) {
        const n = r.interface.readSliceShort(&piece) catch break;
        if (n == 0) break;
        try got.appendSlice(testing.allocator, piece[0..n]);
    }
    // The connection ends either way, so the canceled task returns.
    // a socket the server closed first has nothing left to shut down
    raw.shutdown(io, .both) catch {};
    try testing.expectEqualStrings("", got.items);
}

test "a batch whose request is answered on the connection's task, canceled there, is not answered, and its connection ends" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    Stall.started.store(false, .release);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const session = try openSession(&h, io, arena.allocator(), "2025-03-26");
    // A connection of the test's own, served on a task the test cancels,
    // with no task to spare: the batch's request runs on the connection's.
    var serial: Serial = .init(io, 0);
    var listener = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    const raw = try listener.socket.address.connect(io, .{ .mode = .stream });
    defer raw.close(io);
    const accepted = try listener.accept(io);
    var serving = try io.concurrent(uplink.Server.serveConnection, .{ &h.http, serial.io(), accepted });
    const body = "[{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"stall\"}}]";
    var write_buffer: [1024]u8 = undefined;
    var w = raw.writer(io, &write_buffer);
    try w.interface.print("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nAccept: application/json, text/event-stream\r\n" ++
        "Mcp-Session-Id: {s}\r\nContent-Length: {d}\r\n\r\n{s}", .{ session, body.len, body });
    try w.interface.flush();
    try Stall.until(&Stall.started);
    var canceling = try io.concurrent(cancelServing, .{ &serving, io });
    defer canceling.await(io);
    // What comes back before the connection ends: nothing, where the
    // member's cancel was taken for its outcome and the batch answered 202.
    var read_buffer: [1024]u8 = undefined;
    var r = raw.reader(io, &read_buffer);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var piece: [256]u8 = undefined;
    while (std.mem.find(u8, got.items, "\r\n\r\n") == null) {
        const n = r.interface.readSliceShort(&piece) catch break;
        if (n == 0) break;
        try got.appendSlice(testing.allocator, piece[0..n]);
    }
    // a socket the server closed first has nothing left to shut down
    raw.shutdown(io, .both) catch {};
    try testing.expectEqualStrings("", got.items);
}

/// Opens a session at `version` and returns its id.
fn openSession(h: *Harness, io: Io, arena: std.mem.Allocator, version: []const u8) ![]const u8 {
    return openSessionAs(h, io, arena, version, "{}");
}

/// The same, for a client whose capabilities are `capabilities`.
fn openSessionAs(h: *Harness, io: Io, arena: std.mem.Allocator, version: []const u8, capabilities: []const u8) ![]const u8 {
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    const body = try arena.print("{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{{\"protocolVersion\":\"{s}\",\"capabilities\":{s},\"clientInfo\":{{\"name\":\"t\",\"version\":\"0\"}}}}}}", .{ version, capabilities });
    var opened = try h.client.send(io, .{ .method = .post, .url = url, .headers = &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
    }, .body = .{ .bytes = body } });
    defer opened.deinit(io);
    const session = try arena.dupe(u8, opened.headers.get("Mcp-Session-Id") orelse return error.TestNoSession);
    const answer = try opened.collect(arena, io, .limited(1 << 16));
    try expectContains(answer, try arena.print("\"protocolVersion\":\"{s}\"", .{version}));
    return session;
}

test "a 2025-03-26 session over HTTP takes a batch: one array of answers, 202 for one with no request, initialize refused inside" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const session = try openSession(&h, io, a, "2025-03-26");
    // A 2025-03-26 client sends no MCP-Protocol-Version: the session's is taken.
    const by_session = [_]uplink.Header{.{ .name = "Mcp-Session-Id", .value = session }};
    const notices = try h.post(io, a, "[{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}]", &by_session);
    try expect.equal(std.http.Status.accepted, notices.status);
    const batch = try h.post(io, a,
        \\[{"jsonrpc":"2.0","id":2,"method":"ping"},{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"in a batch"}}},{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}},{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":0}}]
    , &by_session);
    try expect.equal(std.http.Status.ok, batch.status);
    try expectContains(batch.content_type, "application/json");
    try testing.expect(batch.body[0] == '[' and batch.body[batch.body.len - 1] == ']');
    try expectContains(batch.body, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}");
    try expectContains(batch.body, "\"in a batch\"");
    try expectContains(batch.body, "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32600");
    // A request whose answer has progress before it: the batch's answers
    // go out as events.
    const streamed = try h.post(io, a,
        \\[{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"counted","_meta":{"progressToken":"p"}}},{"jsonrpc":"2.0","id":6,"method":"ping"}]
    , &by_session);
    try expectContains(streamed.content_type, "text/event-stream");
    try expectContains(streamed.body, "notifications/progress");
    try expectContains(streamed.body, "\"id\":5,\"result\"");
    try expectContains(streamed.body, "\"id\":6,\"result\":{}");
}

test "a batch over HTTP is refused whole on a 2025-11-25 session and without one" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ping = "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]";
    const alone = try h.post(io, a, ping, &.{});
    try expect.equal(std.http.Status.bad_request, alone.status);
    try expectContains(alone.body, "a batch, where one message was asked for");
    const session = try openSession(&h, io, a, "2025-11-25");
    const later = try h.post(io, a, ping, &.{ .{ .name = "Mcp-Session-Id", .value = session }, .{ .name = "MCP-Protocol-Version", .value = "2025-11-25" } });
    try expect.equal(std.http.Status.bad_request, later.status);
    try expectContains(later.body, "a batch, where one message was asked for");
}

/// A tool that counts how many of its calls run at once.
const Crowd = struct {
    var running: std.atomic.Value(u32) = .init(0);
    var peak: std.atomic.Value(u32) = .init(0);

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        _ = peak.fetchMax(running.fetchAdd(1, .acq_rel) + 1, .acq_rel);
        defer _ = running.fetchSub(1, .acq_rel);
        try call.io.sleep(.fromMilliseconds(5), .awake);
        return .ofText("counted");
    }
};

test "a batch over HTTP is answered whole, no more of its requests at once than the endpoint takes" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addTool(io, .{ .name = "crowd" }, Crowd.handle);
    h.endpoint.options.max_in_flight = 4;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const session = try openSession(&h, io, a, "2025-03-26");
    var batch: std.ArrayList(u8) = .empty;
    for (0..64) |i| {
        try batch.append(a, if (i == 0) '[' else ',');
        try batch.print(a, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{\"name\":\"crowd\"}}}}", .{i});
    }
    try batch.append(a, ']');
    Crowd.peak.store(0, .release);
    const answered = try postOn(&h, io, a, session, batch.items);
    const elements = try parley.wire.decodeBatch(a, answered.body, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
    try expect.equal(@as(usize, 64), elements.len);
    for (elements) |element| try testing.expect(element.read == .message and element.read.message == .result);
    try testing.expect(Crowd.peak.load(.acquire) <= 4);
}

/// An answer of some 26 KB.
fn lengthy(call: *Call) Call.Error!parley.ToolResult {
    return .ofText(try repeated(call.arena, large_line, 1000));
}

test "a batch's answers over HTTP together are no longer than one message, and a batch with no room for its refusals is a 413" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addTool(io, .{ .name = "long" }, lengthy);
    h.core.options.limits.message = .literal("64KiB");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const session = try openSession(&h, io, a, "2025-03-26");
    var batch: std.ArrayList(u8) = .empty;
    for (0..16) |i| {
        try batch.append(a, if (i == 0) '[' else ',');
        try batch.print(a, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{\"name\":\"long\"}}}}", .{i});
    }
    try batch.append(a, ']');
    const answered = try postOn(&h, io, a, session, batch.items);
    try expect.equal(std.http.Status.ok, answered.status);
    try testing.expect(answered.body.len <= 64 << 10);
    const elements = try parley.wire.decodeBatch(a, answered.body, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
    try expect.equal(@as(usize, 16), elements.len);
    var results: usize = 0;
    for (elements) |element| if (element.read.message == .result) {
        results += 1;
    };
    try expect.equal(@as(usize, 2), results);
    try expectContains(answered.body, "the batch's answers are too long together");
    // Elements that are no messages: a refusal each, longer than they are.
    const none = try std.mem.concat(a, u8, &.{ "[1", try repeated(a, ",1", 999), "]" });
    const refused = try postOn(&h, io, a, session, none);
    try expect.equal(std.http.Status.payload_too_large, refused.status);
    try expectContains(refused.body, "the batch asks for more answers than fit in one message");
}

/// Posts `body` on `session`, and says what came back.
fn postOn(h: *Harness, io: Io, arena: std.mem.Allocator, session: []const u8, body: []const u8) !Harness.Answer {
    return h.post(io, arena, body, &.{.{ .name = "Mcp-Session-Id", .value = session }});
}

test "a session's request its client cancels is stopped, alone or in a batch, and nothing answers it" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    // The two POSTs' own memory: an arena is one task's.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var calls: std.heap.ArenaAllocator = .init(testing.allocator);
    defer calls.deinit();
    const session = try openSession(&h, io, arena.allocator(), "2025-03-26");
    const cancel = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":\"nine\"}}";
    const call = "{\"jsonrpc\":\"2.0\",\"id\":\"nine\",\"method\":\"tools/call\",\"params\":{\"name\":\"stall\"}}";
    for ([_][]const u8{ call, "[" ++ call ++ ",{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"ping\"}]" }, [_][]const u8{ cancel, "[" ++ cancel ++ "]" }, 0..) |asked, canceled, i| {
        Stall.started.store(false, .release);
        Stall.canceled.store(false, .release);
        var calling = try io.concurrent(postOn, .{ &h, io, calls.allocator(), session, asked });
        // reached only when the test failed first; how the call ends is not what it checks
        defer if (calling.cancel(io)) |_| {} else |_| {};
        try Stall.until(&Stall.started);
        try expect.equal(std.http.Status.accepted, (try postOn(&h, io, arena.allocator(), session, canceled)).status);
        try Stall.until(&Stall.canceled);
        const answered = try calling.await(io);
        try expect.equal(std.http.Status.ok, answered.status);
        try testing.expect(std.mem.find(u8, answered.body, "nine") == null);
        // The batch's other request is answered.
        try expect.equal(i == 1, std.mem.find(u8, answered.body, "\"id\":10,\"result\"") != null);
    }
    // One naming no request running changes nothing.
    try expect.equal(std.http.Status.accepted, (try postOn(&h, io, arena.allocator(), session, cancel)).status);
}

/// A tool that does nothing but report progress until it is stopped, and one
/// that answers once it was.
const Chatter = struct {
    var left: std.atomic.Value(bool) = .init(false);
    const text: [8 << 10]u8 = @splat('p');

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        defer left.store(true, .release);
        var done: f64 = 0;
        while (true) {
            done += 1;
            try call.progress(done, null, &text);
        }
    }

    fn after(_: *Call) error{TestUnexpectedResult}!parley.ToolResult {
        Stall.until(&left) catch return error.TestUnexpectedResult;
        return .ofText("after");
    }

    fn add(core: *parley.Server, io: Io) !void {
        left.store(false, .release);
        try core.addTool(io, .{ .name = "chatter" }, handle);
        try core.addTool(io, .{ .name = "after" }, after);
    }

    const cancel = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":9}}";
    const calls = [_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"chatter\",\"_meta\":{\"progressToken\":\"p\"}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"after\"}}",
    };
};

test "a request canceled as it writes to a stream it shares leaves the others their answers: a batch over HTTP" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try Chatter.add(&h.core, io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const session = try openSession(&h, io, a, "2025-03-26");
    var url_buffer: [64]u8 = undefined;
    var streamed = try h.client.send(io, .{ .method = .post, .url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port}), .headers = &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
        .{ .name = "Mcp-Session-Id", .value = session },
    }, .body = .{ .bytes = "[" ++ Chatter.calls[0] ++ "," ++ Chatter.calls[1] ++ "]" } });
    defer streamed.deinit(io);
    const data = try a.alloc(u8, 1 << 16);
    var events: uplink.wire.sse.Reader = .init(streamed.readEnd(io), data);
    try expectContains((try events.next()).?.data, "notifications/progress");
    try expect.equal(std.http.Status.accepted, (try postOn(&h, io, a, session, Chatter.cancel)).status);
    const last = while (try events.next()) |event| {
        if (std.mem.find(u8, event.data, "notifications/progress") == null) break event.data;
    } else return error.TestNoAnswer;
    try expectContains(last, "\"id\":10,\"result\"");
    try testing.expect(try events.next() == null);
}

test "a request canceled as it writes to a stream it shares leaves the others their answers: HTTP+SSE" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try Chatter.add(&h.core, io);
    var c: SseClient = undefined;
    try c.open(&h, io);
    defer c.close(io);
    try expect.equal(std.http.Status.accepted, try c.post(io, initialize_2024));
    _ = try c.next();
    for (Chatter.calls) |call| try expect.equal(std.http.Status.accepted, try c.post(io, call));
    try expectContains(try c.next(), "notifications/progress");
    try expect.equal(std.http.Status.accepted, try c.post(io, Chatter.cancel));
    while (true) {
        const event = try c.next();
        if (std.mem.find(u8, event, "notifications/progress") != null) continue;
        try expectContains(event, "\"id\":10,\"result\"");
        break;
    }
}

/// Admits everyone, as the principal their `X-Name` names; or, where a name
/// is required, those that have one.
const ByName = struct {
    access: http.Access = .{ .admitFn = admit },
    required: bool = false,

    fn admit(a: *http.Access, _: Io, arena: std.mem.Allocator, request: *const uplink.server.Request) http.Access.Error!http.Admission {
        const by_name: *const ByName = @alignCast(@fieldParentPtr("access", a));
        const name = request.headers.get("X-Name");
        if (name == null and by_name.required) return .{ .refused = .{ .status = .unauthorized, .challenge = "Bearer" } };
        const pass = try arena.create(http.Pass);
        pass.* = .{ .principal = if (name) |n| try arena.dupe(u8, n) else null };
        return .{ .admitted = pass };
    }
};

fn whoami(call: *Call) Call.Error!parley.ToolResult {
    return .ofText(call.context.principal orelse "nobody");
}

test "a session is its opener's: its handlers see who opened it, and nobody else is answered on it" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addTool(io, .{ .name = "whoami" }, whoami);
    var by_name: ByName = .{};
    h.endpoint.options.access = &by_name.access;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var url_buffer: [64]u8 = undefined;
    const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/mcp", .{h.port});
    var opened = try h.client.send(io, .{ .method = .post, .url = url, .headers = &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Accept", .value = "application/json, text/event-stream" },
        .{ .name = "X-Name", .value = "ada" },
    }, .body = .{ .bytes = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{}}}" } });
    const session = try a.dupe(u8, opened.headers.get("Mcp-Session-Id") orelse return error.TestNoSession);
    _ = try opened.collect(a, io, .limited(1 << 16));
    opened.deinit(io);

    const call = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"whoami\"}}";
    const named: uplink.Header = .{ .name = "Mcp-Session-Id", .value = session };
    const ada: uplink.Header = .{ .name = "X-Name", .value = "ada" };
    const bob: uplink.Header = .{ .name = "X-Name", .value = "bob" };
    for ([_][]const u8{ call, "[" ++ call ++ "]" }) |body| {
        const hers = try h.post(io, a, body, &.{ named, ada });
        try expect.equal(std.http.Status.ok, hers.status);
        try expectContains(hers.body, "\"text\":\"ada\"");
        try expect.equal(std.http.Status.not_found, (try h.post(io, a, body, &.{ named, bob })).status);
        try expect.equal(std.http.Status.not_found, (try h.post(io, a, body, &.{named})).status);
    }
    // Neither his stream nor his end of it: it is still hers after.
    for ([_]uplink.Method{ .get, .delete }) |method| {
        var refused = try h.client.send(io, .{ .method = method, .url = url, .headers = &.{ named, bob, .{ .name = "Accept", .value = "text/event-stream" } } });
        defer refused.deinit(io);
        try expect.equal(std.http.Status.not_found, refused.status);
    }
    try expect.equal(std.http.Status.ok, (try h.post(io, a, call, &.{ named, ada })).status);
}

test "HTTP+SSE: a session is its opener's: its handlers see who opened it, and nobody else's POST is taken" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    try h.core.addTool(io, .{ .name = "whoami" }, whoami);
    var by_name: ByName = .{};
    h.sse.options.access = &by_name.access;
    var c: SseClient = undefined;
    try c.openAs(&h, io, "ada");
    defer c.close(io);
    const call = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"whoami\"}}";
    try expect.equal(std.http.Status.accepted, try c.post(io, initialize_2024));
    _ = try c.next();
    try expect.equal(std.http.Status.accepted, try c.post(io, call));
    try expectContains(try c.next(), "\"text\":\"ada\"");
    c.name = "bob";
    for ([_][]const u8{ call, "[" ++ call ++ "]", "{not json" }) |body| {
        try expect.equal(std.http.Status.not_found, try c.post(io, body));
    }
    // A 2026-07-28 request on the stream is hers too.
    c.name = "ada";
    try expect.equal(std.http.Status.accepted, try c.post(io, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"whoami\"," ++ meta ++ "}}"));
    const modern = try c.next();
    try expectContains(modern, "\"id\":3");
    try expectContains(modern, "\"text\":\"ada\"");
}

test "a malformed body without a token is a 401, on both endpoints" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    h.core.options.limits.message = .literal("1KiB");
    var by_name: ByName = .{ .required = true };
    h.endpoint.options.access = &by_name.access;
    h.sse.options.access = &by_name.access;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ada: uplink.Header = .{ .name = "X-Name", .value = "ada" };
    const long: [2048]u8 = @splat('x');
    // Not JSON, and longer than the server reads: neither is told to one the
    // access does not let in.
    for ([_][]const u8{ "{not json", &long }) |body| {
        try expect.equal(std.http.Status.unauthorized, (try h.post(io, a, body, &.{})).status);
    }
    try expect.equal(std.http.Status.bad_request, (try h.post(io, a, "{not json", &.{ada})).status);
    try expect.equal(std.http.Status.payload_too_large, (try h.post(io, a, &long, &.{ada})).status);

    var c: SseClient = undefined;
    try c.openAs(&h, io, "ada");
    defer c.close(io);
    c.name = null;
    for ([_][]const u8{ "{not json", &long }) |body| {
        try expect.equal(std.http.Status.unauthorized, try c.post(io, body));
    }
    c.name = "ada";
    try expect.equal(std.http.Status.payload_too_large, try c.post(io, &long));
    // Taken, and refused on the stream.
    try expect.equal(std.http.Status.accepted, try c.post(io, "{not json"));
    try expectContains(try c.next(), "\"code\":-32700");
}

/// Admits everyone, and refuses a message that calls a tool: what the access
/// was asked is counted.
const NoCalls = struct {
    access: http.Access = .{ .admitFn = admit },
    admissions: std.atomic.Value(u32) = .init(0),
    asked: std.atomic.Value(u32) = .init(0),

    /// What is kept of a request let in.
    const Kept = struct { owner: *NoCalls, pass: http.Pass };

    fn admit(a: *http.Access, _: Io, arena: std.mem.Allocator, _: *const uplink.server.Request) http.Access.Error!http.Admission {
        const owner: *NoCalls = @alignCast(@fieldParentPtr("access", a));
        _ = owner.admissions.fetchAdd(1, .monotonic);
        const kept = try arena.create(Kept);
        kept.* = .{ .owner = owner, .pass = .{ .needsFn = needs } };
        return .{ .admitted = &kept.pass };
    }

    fn needs(p: *http.Pass, _: std.mem.Allocator, message: ?parley.wire.Message) http.Access.Error!?http.Refusal {
        const kept: *Kept = @alignCast(@fieldParentPtr("pass", p));
        _ = kept.owner.asked.fetchAdd(1, .monotonic);
        const m = message orelse return null;
        if (m != .request or !std.mem.eql(u8, m.request.method, "tools/call")) return null;
        return .{ .status = .forbidden, .challenge = "Bearer error=\"insufficient_scope\"" };
    }
};

test "a batch is let in once, and each of its messages has what it needs or none is answered" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const session = try openSession(&h, io, a, "2025-03-26");
    var no_calls: NoCalls = .{};
    h.endpoint.options.access = &no_calls.access;
    const ping = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}";
    const call = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"x\"}}}";
    // The last is no message, and needs nothing.
    const answered = try postOn(&h, io, a, session, "[" ++ ping ++ "," ++ ping ++ ",{\"id\":4}]");
    try expect.equal(std.http.Status.ok, answered.status);
    try expect.equal(1, no_calls.admissions.load(.monotonic));
    try expect.equal(2, no_calls.asked.load(.monotonic));
    const refused = try postOn(&h, io, a, session, "[" ++ ping ++ "," ++ call ++ "]");
    try expect.equal(std.http.Status.forbidden, refused.status);
    try testing.expectEqualStrings("", refused.body);
    try expect.equal(2, no_calls.admissions.load(.monotonic));
}

/// The status a GET of `path` is answered with, its `Host` and `Origin` as
/// given.
fn statusFor(h: *Harness, io: Io, path: []const u8, host: []const u8, origin: ?[]const u8) !u16 {
    const raw = try h.listener.socket.address.connect(io, .{ .mode = .stream });
    defer raw.close(io);
    var write_buffer: [512]u8 = undefined;
    var w = raw.writer(io, &write_buffer);
    try w.interface.print("GET {s} HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\n", .{ path, host });
    if (origin) |o| try w.interface.print("Origin: {s}\r\n", .{o});
    try w.interface.writeAll("\r\n");
    try w.interface.flush();
    var read_buffer: [1024]u8 = undefined;
    var r = raw.reader(io, &read_buffer);
    const line = try r.interface.takeDelimiterInclusive('\n');
    try testing.expectStringStartsWith(line, "HTTP/1.1 ");
    return std.fmt.parseInt(u16, line["HTTP/1.1 ".len..][0..3], 10);
}

test "each Hosts value against each Host and Origin" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    const names = [_][]const u8{ "mcp.example", "mcp.example:8443" };
    const listed = [_][]const u8{"https://app.example"};
    h.endpoint.options.origins = &listed;
    h.sse.options.origins = &listed;
    const hosts = [_][]const u8{ "127.0.0.1:3000", "localhost", "[::1]:3000", "mcp.example", "MCP.example:8443", "mcp.example:80", "localhost.evil.example" };
    const origins = [_]?[]const u8{ null, "https://app.example", "http://localhost:5173", "http://[::1]", "https://mcp.example", "https://evil.example", "null" };
    // Which of `hosts` each serves, and which of `origins` from one of them.
    const cases = [_]struct { served: http.Hosts, hosts: [hosts.len]bool, origins: [origins.len]bool }{
        .{
            .served = .loopback,
            .hosts = .{ true, true, true, false, false, false, false },
            .origins = .{ true, true, true, true, false, false, false },
        },
        .{
            .served = .{ .named = &names },
            .hosts = .{ false, false, false, true, true, false, false },
            .origins = .{ true, true, false, false, false, false, false },
        },
        .{
            // Naming none serves none.
            .served = .{ .named = &.{} },
            .hosts = @splat(false),
            .origins = .{ true, true, false, false, false, false, false },
        },
        .{
            .served = .{ .loopback_and = &names },
            .hosts = .{ true, true, true, true, true, false, false },
            .origins = .{ true, true, true, true, false, false, false },
        },
        .{
            .served = .any,
            .hosts = @splat(true),
            .origins = .{ true, true, false, false, false, false, false },
        },
    };
    // What each serves where nothing is written.
    try testing.expect(h.endpoint.options.hosts == .loopback and h.sse.options.hosts == .loopback);
    for (cases) |case| {
        h.endpoint.options.hosts = case.served;
        h.sse.options.hosts = case.served;
        for (hosts, case.hosts) |host, host_served| for (origins, case.origins) |origin, origin_served| {
            // A GET that opens no stream: a 405 without a session, a 406
            // without an Accept.
            const served = host_served and origin_served;
            errdefer std.debug.print("{t}: Host {s}, Origin {s}\n", .{ case.served, host, origin orelse "none" });
            try expect.equal(@as(u16, if (served) 405 else 403), try statusFor(&h, io, "/mcp", host, origin));
            try expect.equal(@as(u16, if (served) 406 else 403), try statusFor(&h, io, "/sse", host, origin));
        };
    }
}

/// A 2024-11-05 client's stream on the HTTP+SSE endpoint, and where it
/// POSTs.
const SseClient = struct {
    h: *Harness,
    stream: uplink.Response,
    events: uplink.wire.sse.Reader,
    data: [1 << 16]u8,
    url_buffer: [256]u8,
    url: []const u8,
    /// Who it says it is, in `X-Name`; null: it does not say.
    name: ?[]const u8,

    fn open(c: *SseClient, h: *Harness, io: Io) !void {
        return c.openAs(h, io, "anyone");
    }

    fn openAs(c: *SseClient, h: *Harness, io: Io, name: []const u8) !void {
        c.h = h;
        c.name = name;
        var url_buffer: [64]u8 = undefined;
        const url = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/sse", .{h.port});
        // The stream is left open, never read to an end: its connection is
        // not one to keep.
        c.stream = try h.client.send(io, .{ .method = .get, .url = url, .headers = &.{
            .{ .name = "Accept", .value = "text/event-stream" },
            .{ .name = "Connection", .value = "close" },
            .{ .name = "X-Name", .value = name },
        } });
        errdefer c.stream.deinit(io);
        try expect.equal(std.http.Status.ok, c.stream.status);
        c.events = .init(c.stream.readEnd(io), &c.data);
        const first = (try c.events.next()).?;
        try testing.expectEqualStrings("endpoint", first.type);
        try testing.expect(std.mem.startsWith(u8, first.data, "/sse?sessionId="));
        c.url = try std.mem.print(&c.url_buffer, "http://127.0.0.1:{d}{s}", .{ h.port, first.data });
    }

    fn close(c: *SseClient, io: Io) void {
        c.stream.deinit(io);
    }

    fn post(c: *SseClient, io: Io, body: []const u8) !std.http.Status {
        const fields = [_]uplink.Header{
            .{ .name = "Content-Type", .value = "application/json" },
            .{ .name = "X-Name", .value = c.name orelse "" },
        };
        const sent: []const uplink.Header = if (c.name == null) fields[0..1] else &fields;
        var response = try c.h.client.send(io, .{ .method = .post, .url = c.url, .headers = sent, .body = .{ .bytes = body } });
        defer response.deinit(io);
        return response.status;
    }

    /// The next message event's data.
    fn next(c: *SseClient) ![]const u8 {
        while (try c.events.next()) |event| if (std.mem.eql(u8, event.type, "message")) return event.data;
        return error.EndOfStream;
    }
};

const initialize_2024 =
    \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}
;

test "HTTP+SSE: the stream names where to POST; each POST is taken with 202 and answered on the stream" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var c: SseClient = undefined;
    try c.open(&h, io);
    defer c.close(io);

    try expect.equal(std.http.Status.accepted, try c.post(io, initialize_2024));
    try expectContains(try c.next(), "\"protocolVersion\":\"2024-11-05\"");
    try expect.equal(std.http.Status.accepted, try c.post(io, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"));
    try expect.equal(std.http.Status.accepted, try c.post(io, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"over sse\"}}}"));
    const answer = try c.next();
    try expectContains(answer, "\"id\":2");
    try expectContains(answer, "over sse");

    // A batch, as 2024-11-05 has them: its answers one array, one event.
    try expect.equal(std.http.Status.accepted, try c.post(io, "[{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\"},{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"batched\"}}}]"));
    const array = try c.next();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const elements = try parley.wire.decodeBatch(arena.allocator(), array, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
    try expect.equal(@as(usize, 2), elements.len);
    for (elements) |element| try testing.expect(element.read == .message and element.read.message == .result);
    try expectContains(array, "\"id\":3");
    try expectContains(array, "batched");

    // What does not decode is refused on the stream, as stdio refuses a line.
    try expect.equal(std.http.Status.accepted, try c.post(io, "{not json"));
    try expectContains(try c.next(), "\"code\":-32700");
}

test "HTTP+SSE: a POST naming no session, or one whose stream has ended, is refused" {
    const io = testing.io;
    var h: Harness = undefined;
    try h.start(io);
    defer h.stop(io);
    var url_buffer: [96]u8 = undefined;
    const unknown = try std.mem.print(&url_buffer, "http://127.0.0.1:{d}/sse?sessionId=00", .{h.port});
    var refused = try h.client.send(io, .{ .method = .post, .url = unknown, .headers = &.{.{ .name = "Content-Type", .value = "application/json" }}, .body = .{ .bytes = initialize_2024 } });
    defer refused.deinit(io);
    try expect.equal(std.http.Status.not_found, refused.status);

    var c: SseClient = undefined;
    try c.open(&h, io);
    c.close(io);
    // The server notices the client gone within a keep-alive.
    var tries: u32 = 0;
    while (tries < 100) : (tries += 1) {
        if (try c.post(io, initialize_2024) == .not_found) break;
        try io.sleep(.fromMilliseconds(20), .awake);
    } else return error.TestExpectedNotFound;
}

test "HTTP+SSE: a POST whose answer's write to the stream is canceled returns Canceled, unanswered" {
    const io = testing.io;
    // The server's connections on an `Io` that cancels the write it is
    // told to; the stream is kept open by nothing else meanwhile.
    const fio = try shakedown.FaultIo.init(testing.allocator, io, .{});
    defer fio.deinit();
    var h: Harness = undefined;
    try h.startWith(io, .{ .io = fio.io(), .sse_keep_alive = .fromSeconds(60) });
    defer h.stop(io);
    var c: SseClient = undefined;
    try c.open(&h, io);
    defer c.close(io);
    // The next write: `initialize`'s answer, which is answered on the
    // POST's task, flushed to the stream.
    try fio.setPlan(&.{.{ .at = .{ .nth = .{ .call = .net_write, .n = 1 } }, .fault = .cancel }});
    // Where uplink's cancel was taken for a stream gone, the POST was
    // answered 202 as if its answer went out.
    const answered = c.post(io, initialize_2024) catch null;
    try expect.equal(@as(?std.http.Status, null), answered);
    try expect.equal(@as(usize, 1), fio.fired().len);
}

test "HTTP+SSE: a POST is not told it is accepted once its session's stream is broken, by what refuses it or before it" {
    const io = testing.io;
    const fio = try shakedown.FaultIo.init(testing.allocator, io, .{});
    defer fio.deinit();
    var h: Harness = undefined;
    // Nothing else is written to the stream, whose client stays.
    try h.startWith(io, .{ .io = fio.io(), .sse_keep_alive = .fromSeconds(60) });
    defer h.stop(io);
    var c: SseClient = undefined;
    try c.open(&h, io);
    defer c.close(io);
    try expect.equal(std.http.Status.accepted, try c.post(io, "{not json"));
    try expectContains(try c.next(), "\"code\":-32700");
    // The next write is the refusal's, on the stream.
    try fio.setPlan(&.{.{ .at = .{ .nth = .{ .call = .net_write, .n = 1 } }, .fault = .{ .fail = error.ConnectionResetByPeer } }});
    try expect.equal(std.http.Status.not_found, try c.post(io, "{not json"));
    try expect.equal(@as(usize, 1), fio.fired().len);
    // Nothing of this one is refused, and nobody would hear its answer.
    try expect.equal(std.http.Status.not_found, try c.post(io, initialize_2024));
}

/// Admits everyone to the endpoint, and no one's message.
const NoMessages = struct {
    access: http.Access = .{ .admitFn = admit },

    fn admit(_: *http.Access, _: Io, arena: std.mem.Allocator, _: *const uplink.server.Request) http.Access.Error!http.Admission {
        const pass = try arena.create(http.Pass);
        pass.* = .{ .needsFn = needs };
        return .{ .admitted = pass };
    }

    fn needs(_: *http.Pass, _: std.mem.Allocator, message: ?parley.wire.Message) http.Access.Error!?http.Refusal {
        if (message == null) return null;
        return .{ .status = .forbidden, .challenge = "Bearer error=\"insufficient_scope\"" };
    }
};

test "HTTP+SSE: a message its access refuses is freed, whether or not the refusal reaches its sender" {
    const io = testing.io;
    const fio = try shakedown.FaultIo.init(testing.allocator, io, .{});
    defer fio.deinit();
    var h: Harness = undefined;
    try h.startWith(io, .{ .io = fio.io(), .sse_keep_alive = .fromSeconds(60) });
    defer h.stop(io);
    var none: NoMessages = .{};
    h.sse.options.access = &none.access;
    var c: SseClient = undefined;
    try c.open(&h, io);
    defer c.close(io);
    try expect.equal(std.http.Status.forbidden, try c.post(io, initialize_2024));
    // The next write, the refusal's, is canceled.
    try fio.setPlan(&.{.{ .at = .{ .nth = .{ .call = .net_write, .n = 1 } }, .fault = .cancel }});
    const answered = c.post(io, initialize_2024) catch null;
    try expect.equal(@as(?std.http.Status, null), answered);
    try expect.equal(@as(usize, 1), fio.fired().len);
}

test "plain values travel as they are; others in the sentinel, which reads back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("us-west1", try http.headers.encode(a, "us-west1"));
    // The spec's own examples (2026-07-28 streamable-http, value encoding).
    try std.testing.expectEqualStrings("=?base64?SGVsbG8sIOS4lueVjA==?=", try http.headers.encode(a, "Hello, 世界"));
    try std.testing.expectEqualStrings("=?base64?IHBhZGRlZCA=?=", try http.headers.encode(a, " padded "));
    try std.testing.expectEqualStrings("=?base64?bGluZTEKbGluZTI=?=", try http.headers.encode(a, "line1\nline2"));
    try std.testing.expectEqualStrings("=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?=", try http.headers.encode(a, "=?base64?literal?="));
    for ([_][]const u8{ "us-west1", "Hello, 世界", " padded ", "line1\nline2", "=?base64?literal?=", "" }) |v| {
        try std.testing.expectEqualStrings(v, try http.headers.decode(a, try http.headers.encode(a, v)));
    }
    try expect.failure(error.Invalid, http.headers.decode(a, "=?base64?!!!?="));
    try expect.failure(error.Invalid, http.headers.decode(a, "a\x01b"));
}
