//! What a client's calls carry and hear: progress, subscriptions, lists of
//! many pages, answers kept, steps around a call, and servers that never
//! end what they began.
const std = @import("std");
const strand = @import("strand");
const aegis = @import("aegis");
const parley = @import("parley.zig");
const stdio = @import("stdio.zig");
const Pipe = @import("Pipe.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const Client = parley.Client;
const Loopback = parley.Loopback;
const Raw = strand.json.Raw;

const soon: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };
const client_info: parley.types.Implementation = .{ .name = "c", .version = "1" };
const eras = [_]Client.Era{ .modern, .session };

fn optionsFor(era: Client.Era) Client.Options {
    return .{
        .info = client_info,
        .validator = null,
        .revisions = if (era == .session) &.{.@"2025-11-25"} else &.{.@"2026-07-28"},
    };
}

fn newServer(io: Io, options: struct { page_size: ?u32 = null, cache: parley.Server.Cache = .{} }) !parley.Server {
    return .init(testing.allocator, io, .{
        .info = .{ .name = "s", .version = "1" },
        .validator = null,
        .page_size = options.page_size,
        .cache = options.cache,
        .offers = .{ .tools = true, .resources = true },
    });
}

fn count(call: *parley.Call, args: struct { to: u32 }) parley.Call.Error!struct { counted: u32 } {
    for (0..args.to) |i| try call.progress(@floatFromInt(i + 1), @floatFromInt(args.to), "counting");
    try call.log(.info, "counter", .{ .counted = args.to });
    return .{ .counted = args.to };
}

/// Keeps what it hears of a call's progress.
const Heard = struct {
    progress: Client.Progress = .{ .reportFn = hear },
    reports: u32 = 0,
    last: f64 = 0,
    ordered: bool = true,
    /// Set at the third report.
    several: aegis.Signal(void) = .{},

    fn hear(p: *Client.Progress, io: Io, report: Client.Report) void {
        const h: *Heard = @alignCast(@fieldParentPtr("progress", p));
        h.reports += 1;
        if (report.progress <= h.last) h.ordered = false;
        h.last = report.progress;
        // Set once, at that one report.
        if (h.reports == 3) _ = h.several.set(io, {});
    }
};

/// Keeps how many log lines it hears.
const Lines = struct {
    notices: Client.Notices = .{ .log = log, .other = other },
    logged: std.atomic.Value(u32) = .init(0),
    others: std.atomic.Value(u32) = .init(0),

    fn log(n: *Client.Notices, _: Io, line: Client.Log) void {
        const l: *Lines = @alignCast(@fieldParentPtr("notices", n));
        if (line.level == .info) _ = l.logged.fetchAdd(1, .monotonic);
    }

    fn other(n: *Client.Notices, _: Io, method: []const u8, _: ?[]const u8) void {
        const l: *Lines = @alignCast(@fieldParentPtr("notices", n));
        if (std.mem.eql(u8, method, "notifications/com.example/tick")) _ = l.others.fetchAdd(1, .monotonic);
    }
};

test "a call hears its progress to the last report, and the client the log lines it asked for" {
    const io = testing.io;
    var server = try newServer(io, .{});
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "count" }, count);
    for (eras) |era| {
        var lines: Lines = .{};
        var options = optionsFor(era);
        options.notices = &lines.notices;
        options.log_level = .info;
        const joined = try Loopback.open(testing.allocator, io, &server, .{ .client = options });
        defer joined.close(io);
        try joined.client.connect(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var heard: Heard = .{};
        _ = try joined.client.callTool(io, arena.allocator(), "count", .{ .to = 50 }, .{ .progress = &heard.progress });
        try testing.expect(heard.reports >= 1 and heard.reports <= 50);
        try testing.expect(heard.ordered);
        try expect.equal(@as(f64, 50), heard.last);
        // Read before the answer is, on the same stream.
        try expect.equal(@as(u32, 1), lines.logged.load(.monotonic));
        _ = try joined.client.callTool(io, arena.allocator(), "count", .{ .to = 1 }, .{});
    }
}

fn noTool(_: *parley.Call) error{}!void {}

fn readNote(_: *parley.ReadHandler, call: *parley.Call, uri: []const u8) parley.Call.Error!parley.ReadResult {
    const contents = try call.arena.alloc(parley.types.ResourceContents, 1);
    contents[0] = .{ .uri = uri, .text = "a note" };
    return .{ .contents = contents };
}

var read_note: parley.ReadHandler = .{ .readFn = readNote };

test "a subscription hears the lists and the resources it asked for, in either era" {
    const io = testing.io;
    var server = try newServer(io, .{});
    defer server.deinit(io);
    try server.addResource(io, .{ .uri = "note://a", .name = "a" }, &read_note);
    for (eras) |era| {
        errdefer std.debug.print("in the era {t}\n", .{era});
        const joined = try Loopback.open(testing.allocator, io, &server, .{ .client = optionsFor(era) });
        defer joined.close(io);
        const client = &joined.client;
        try client.connect(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const s = try client.subscribe(io, a, .{ .tools_list_changed = true, .resource_subscriptions = &.{"note://a"} }, .{});
        defer client.unsubscribe(io, s);
        const other = try client.subscribe(io, a, .{ .resource_subscriptions = &.{"note://a"} }, .{});
        try expect.equal(@as(?bool, true), s.agreed.tools_list_changed);
        try expect.equal(@as(?bool, null), s.agreed.prompts_list_changed);
        try expect.equal(@as(usize, 1), s.agreed.resource_subscriptions.?.len);

        // A session's server tells of changes once its stream is under way:
        // one made before is made again.
        const listed = for (0..200) |_| {
            try server.addTool(io, .{ .name = "new" }, noTool);
            if (s.next(io, a, .{ .duration = .{ .raw = .fromMilliseconds(100), .clock = .awake } })) |changes| break changes.? else |err| if (err != error.TimedOut) return err;
            try testing.expect(try server.removeTool(io, "new", null));
        } else return error.TestNothingHeard;
        try testing.expect(listed.tools);
        try testing.expect(!listed.prompts);
        // One subscription's end is not the other's.
        client.unsubscribe(io, other);
        server.resourceUpdated(io, "note://a");
        const updated = while (true) {
            const changes = (try s.next(io, a, soon)).?;
            if (changes.updated.len != 0) break changes;
        };
        try expect.equal(@as(usize, 1), updated.updated.len);
        try testing.expectEqualStrings("note://a", updated.updated[0]);
        try testing.expect(s.end(io) == null);
        try testing.expect(try server.removeTool(io, "new", null));
        try testing.expect((try s.next(io, a, soon)).?.tools);
    }
}

test "a subscription ends with its server's word, and with its connection" {
    const io = testing.io;
    for (eras) |era| {
        var server = try newServer(io, .{});
        defer server.deinit(io);
        const joined = try Loopback.open(testing.allocator, io, &server, .{ .client = optionsFor(era) });
        defer joined.close(io);
        try joined.client.connect(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const s = try joined.client.subscribe(io, arena.allocator(), .{ .tools_list_changed = true }, .{});
        defer joined.client.unsubscribe(io, s);
        // A 2026-07-28 server says so; a session's ends as its stream does.
        if (era == .modern) server.close(io) else joined.to_server.close();
        try testing.expect(try s.next(io, arena.allocator(), soon) == null);
        try expect.equal(@as(?parley.Subscription.End, if (era == .modern) .closed else .lost), s.end(io));
    }
}

test "every page of a list is one slice" {
    const io = testing.io;
    var server = try newServer(io, .{ .page_size = 2 });
    defer server.deinit(io);
    var names: [7][8]u8 = undefined;
    for (&names, 0..) |*buffer, i| try server.addTool(io, .{ .name = try std.mem.print(buffer, "t{d}", .{i}), .description = "a tool" }, noTool);
    try server.addResource(io, .{ .uri = "note://a", .name = "a" }, &read_note);
    for (eras) |era| {
        const joined = try Loopback.open(testing.allocator, io, &server, .{ .client = optionsFor(era) });
        defer joined.close(io);
        try joined.client.connect(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const tools = try joined.client.listTools(io, arena.allocator(), .{});
        try expect.equal(@as(usize, 7), tools.len);
        try testing.expectEqualStrings("t0", tools[0].name);
        try testing.expectEqualStrings("t6", tools[6].name);
        try testing.expect(std.mem.find(u8, tools[0].input_schema.bytes, "object") != null);
        const resources = try joined.client.listResources(io, arena.allocator(), .{});
        try expect.equal(@as(usize, 1), resources.len);
        try testing.expectEqualStrings("note://a", resources[0].uri);
    }
}

/// A server of the test's own: each request is answered by `answer`, and
/// kept.
const Scripted = struct {
    transport: Client.Transport = .{ .vtable = &.{ .request = request, .notify = notify, .opened = opened } },
    /// The result, or null for `refusal`.
    answer: *const fn (s: *Scripted, arena: std.mem.Allocator, exchange: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8,
    /// The failure, as JSON.
    refusal: []const u8 = "{\"code\":-32602,\"message\":\"Invalid cursor\"}",
    asked: u32 = 0,
    last: [1024]u8 = undefined,
    last_len: usize = 0,

    fn request(t: *Client.Transport, _: Io, arena: std.mem.Allocator, exchange: *Client.Exchange) Client.RequestError![]const u8 {
        const s: *Scripted = @alignCast(@fieldParentPtr("transport", t));
        s.keep(exchange.message);
        const result = try s.answer(s, arena, exchange);
        s.asked += 1;
        const id = exchange.id.integer;
        if (result) |r| return arena.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{s}}}", .{ id, r });
        return arena.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{s}}}", .{ id, s.refusal });
    }

    fn notify(t: *Client.Transport, _: Io, _: *Client, message: []const u8, _: Io.Timeout) Client.RequestError!void {
        const s: *Scripted = @alignCast(@fieldParentPtr("transport", t));
        s.keep(message);
    }

    fn opened(_: *Client.Transport, _: Io, _: *Client) Io.ConcurrentError!void {}

    fn keep(s: *Scripted, message: []const u8) void {
        s.last_len = @min(message.len, s.last.len);
        @memcpy(s.last[0..s.last_len], message[0..s.last_len]);
    }

    fn sent(s: *const Scripted) []const u8 {
        return s.last[0..s.last_len];
    }
};

fn scripted(s: *Scripted, options: Client.Options) Client {
    var client: Client = .init(testing.allocator, &s.transport, options);
    client.era = .modern;
    return client;
}

fn sameCursor(_: *Scripted, _: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return "{\"resultType\":\"complete\",\"prompts\":[{\"name\":\"p\"}],\"nextCursor\":\"\"}";
}

fn everNew(s: *Scripted, arena: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return try arena.print("{{\"prompts\":[{{\"name\":\"p\"}}],\"nextCursor\":\"c{d}\"}}", .{s.asked});
}

/// The second page is refused once, as of a list that changed.
fn changesOnce(s: *Scripted, _: std.mem.Allocator, exchange: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    if (std.mem.find(u8, exchange.message, "cursor") == null) return "{\"prompts\":[{\"name\":\"first\"}],\"nextCursor\":\"2\"}";
    return if (s.asked == 1) null else "{\"prompts\":[{\"name\":\"second\"}]}";
}

fn refusesAll(_: *Scripted, _: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return null;
}

test "a list whose server never ends it is refused, and one that changed is walked again" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var options = optionsFor(.modern);
    options.limits.pages = 20;
    {
        // An empty cursor is a cursor; given twice, the walk goes nowhere.
        var s: Scripted = .{ .answer = sameCursor };
        var client = scripted(&s, options);
        defer client.deinit();
        try expect.failure(error.EndlessList, client.listPrompts(io, a, .{}));
        try expect.equal(@as(u32, 2), s.asked);
    }
    {
        var s: Scripted = .{ .answer = everNew };
        var client = scripted(&s, options);
        defer client.deinit();
        try expect.failure(error.EndlessList, client.listPrompts(io, a, .{}));
        try expect.equal(@as(u32, 20), s.asked);
        client.options.limits.listing = .fromRaw(100);
        s.asked = 0;
        try expect.failure(error.EndlessList, client.listPrompts(io, a, .{}));
        try testing.expect(s.asked <= 3);
    }
    {
        var s: Scripted = .{ .answer = changesOnce };
        var client = scripted(&s, options);
        defer client.deinit();
        const prompts = try client.listPrompts(io, a, .{});
        try expect.equal(@as(usize, 2), prompts.len);
        try testing.expectEqualStrings("first", prompts[0].name);
        try expect.equal(@as(u32, 4), s.asked);
    }
    {
        var s: Scripted = .{ .answer = refusesAll };
        var client = scripted(&s, options);
        defer client.deinit();
        var why: Client.Diagnostics = .{};
        try expect.failure(error.Failed, client.listPrompts(io, a, .{ .diagnostics = &why }));
        try testing.expectEqualStrings("Invalid cursor", why.failure.?.message);
        try expect.equal(@as(u32, 1), s.asked);
    }
}

fn freshTools(s: *Scripted, arena: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return try arena.print("{{\"resultType\":\"complete\",\"ttlMs\":60000,\"cacheScope\":\"private\",\"tools\":[{{\"name\":\"t{d}\",\"inputSchema\":{{}}}}],\"contents\":[]}}", .{s.asked});
}

test "an answer is kept only where the client was given room for it, until it is said to change" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Scripted = .{ .answer = freshTools };
    {
        var client = scripted(&s, optionsFor(.modern));
        defer client.deinit();
        _ = try client.listTools(io, a, .{});
        _ = try client.listTools(io, a, .{});
        try expect.equal(@as(u32, 2), s.asked);
    }
    s.asked = 0;
    var options = optionsFor(.modern);
    options.cache = .{};
    var client = scripted(&s, options);
    defer client.deinit();
    _ = try client.listTools(io, a, .{});
    try testing.expectEqualStrings("t0", (try client.listTools(io, a, .{}))[0].name);
    try expect.equal(@as(u32, 1), s.asked);
    try client.hear(io, a, .{ .method = "notifications/tools/list_changed", .params = null });
    try testing.expectEqualStrings("t1", (try client.listTools(io, a, .{}))[0].name);
    _ = try client.readResource(io, a, "note://a", .{});
    _ = try client.readResource(io, a, "note://a", .{});
    try expect.equal(@as(u32, 3), s.asked);
    client.forget(io);
    _ = try client.readResource(io, a, "note://a", .{});
    try expect.equal(@as(u32, 4), s.asked);
    // Who asks changes no answer; what an extension carries may.
    const trace: strand.json.Raw = .{ .bytes = "{\"traceparent\":\"00-1-2-01\",\"baggage\":\"a=b\"}" };
    _ = try client.readResource(io, a, "note://a", .{ .meta = trace });
    try expect.equal(@as(u32, 4), s.asked);
    const tenant: strand.json.Raw = .{ .bytes = "{\"traceparent\":\"00-1-2-01\",\"com.example/tenant\":\"b\"}" };
    _ = try client.readResource(io, a, "note://a", .{ .meta = tenant });
    _ = try client.readResource(io, a, "note://a", .{ .meta = tenant });
    try expect.equal(@as(u32, 6), s.asked);
    // An answer to input given before is of that input too.
    _ = try client.request(io, a, "resources/read", .{ .uri = "note://a", .requestState = "s" }, .{});
    _ = try client.request(io, a, "resources/read", .{ .uri = "note://a", .requestState = "s" }, .{});
    try expect.equal(@as(u32, 8), s.asked);
    // A tool's call is never an answer kept.
    _ = try client.callTool(io, a, "t", .{}, .{});
    _ = try client.callTool(io, a, "t", .{}, .{});
    try expect.equal(@as(u32, 10), s.asked);
}

fn empty(_: *Scripted, _: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return "{}";
}

fn expectSent(s: *const Scripted, needle: []const u8) !void {
    if (std.mem.find(u8, s.sent(), needle) != null) return;
    std.debug.print("\n{s}\ndoes not contain\n{s}\n", .{ s.sent(), needle });
    return error.TestExpectedContains;
}

test "a call carries the caller's _meta, and none of the protocol's own names in it" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Scripted = .{ .answer = empty };
    var options = optionsFor(.modern);
    options.extensions = &.{.{ .name = "com.example/search", .settings = .{ .bytes = "{\"depth\":2}" } }};
    options.log_level = .warning;
    var client = scripted(&s, options);
    defer client.deinit();
    const trace: Raw = .{ .bytes = "{\"traceparent\":\"00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01\"}" };
    var heard: Heard = .{};
    _ = try client.request(io, a, "com.example/find", .{ .text = "a" }, .{ .meta = trace, .progress = &heard.progress });
    try expectSent(&s, "\"io.modelcontextprotocol/tasks\":{},\"com.example/search\":{\"depth\":2}");
    try expectSent(&s, "\"io.modelcontextprotocol/logLevel\":\"warning\",\"progressToken\":1,\"traceparent\":\"00-");
    try expectSent(&s, "},\"text\":\"a\"}");
    client.era = .session;
    client.revision = .@"2025-11-25";
    _ = try client.request(io, a, "com.example/find", .{ .text = "a" }, .{ .meta = trace });
    try expectSent(&s, "\"params\":{\"_meta\":{\"traceparent\":\"00-");
    _ = try client.request(io, a, "com.example/find", .{ .text = "a" }, .{});
    try expectSent(&s, "\"params\":{\"text\":\"a\"}");
    const before = s.asked;
    for ([_][]const u8{ "{\"progressToken\":1}", "{\"io.modelcontextprotocol/protocolVersion\":\"1\"}", "[]", "{" }) |bytes| {
        try expect.failure(error.Protocol, client.request(io, a, "com.example/find", .{}, .{ .meta = .{ .bytes = bytes } }));
    }
    try expect.failure(error.Protocol, client.request(io, a, "com.example/find", @as(Raw, .{ .bytes = "{\"_meta\":{}}" }), .{}));
    try expect.equal(before, s.asked);
    try client.notify(io, a, "notifications/com.example/tick", .{ .n = 1 });
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/com.example/tick\",\"params\":{\"n\":1}}", s.sent());
}

fn completion(_: *Scripted, _: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return "{\"resultType\":\"complete\",\"completion\":{\"values\":[\"lisbon\",\"lima\"],\"total\":2,\"hasMore\":false}}";
}

test "an argument is completed, and a ping is the era's own" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s: Scripted = .{ .answer = completion };
    var client = scripted(&s, optionsFor(.modern));
    defer client.deinit();
    const values = try client.complete(io, arena.allocator(), .{
        .ref = .{ .resource = .{ .uri = "sky://{city}" } },
        .argument = .{ .name = "city", .value = "li" },
        .context = .{ .arguments = .{ .bytes = "{\"country\":\"pt\"}" } },
    }, .{});
    try expect.equal(@as(usize, 2), values.values.len);
    try testing.expectEqualStrings("lima", values.values[1]);
    try expectSent(&s, "\"ref\":{\"type\":\"ref/resource\",\"uri\":\"sky://{city}\"},\"argument\":{\"name\":\"city\",\"value\":\"li\"},\"context\":{\"arguments\":{\"country\":\"pt\"}}");
    try client.ping(io, .{});
    try expectSent(&s, "\"method\":\"server/discover\"");
    client.era = .session;
    try client.ping(io, .{});
    try expectSent(&s, "\"method\":\"ping\",\"params\":{}");
}

test "a client goes on from what it kept of a server, and sends nothing for it" {
    const io = testing.io;
    var server = try newServer(io, .{});
    defer server.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kept: Client.Known = kept: {
        const joined = try Loopback.open(testing.allocator, io, &server, .{ .client = optionsFor(.modern) });
        defer joined.close(io);
        try testing.expect(joined.client.known() == null);
        try joined.client.connect(io);
        const known = joined.client.known().?;
        break :kept .{ .revision = known.revision, .discovery = try a.dupe(u8, known.discovery) };
    };
    var s: Scripted = .{ .answer = empty };
    var client: Client = .init(testing.allocator, &s.transport, optionsFor(.modern));
    defer client.deinit();
    try client.connectKnown(kept);
    try expect.equal(Client.Era.modern, client.era);
    try testing.expectEqualStrings("s", client.server_info.?.name);
    try testing.expect((try client.capabilities(a)).tools != null);
    try testing.expect(client.extension("com.example/none") == null);
    try expect.equal(@as(u32, 0), s.asked);
    try expect.failure(error.Unsupported, client.connectKnown(.{ .revision = .@"2025-11-25", .discovery = "{}" }));
    try expect.failure(error.Protocol, client.connectKnown(.{ .revision = .@"2026-07-28", .discovery = "[" }));
}

const Asked = struct {
    handlers: Client.Handlers = .{ .elicit_url = open },
    opened: u32 = 0,

    fn open(h: *Client.Handlers, _: Io, _: std.mem.Allocator, params: []const u8) Client.HandlerError!parley.types.ElicitResult {
        const o: *Asked = @alignCast(@fieldParentPtr("handlers", h));
        if (std.mem.find(u8, params, "https://sign.example/in") == null) return error.Refused;
        o.opened += 1;
        return .{ .action = .accept };
    }
};

test "a client that opens URLs says so, answers them, and refuses the forms it did not declare" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var asked: Asked = .{};
    var s: Scripted = .{ .answer = empty };
    var options = optionsFor(.modern);
    options.handlers = &asked.handlers;
    var client = scripted(&s, options);
    defer client.deinit();
    _ = try client.request(io, a, "x", .{}, .{});
    try expectSent(&s, "\"elicitation\":{\"url\":{}}");
    const url = try client.serveRequest(io, a, .{ .id = .{ .integer = 5 }, .method = "elicitation/create", .params = "{\"mode\":\"url\",\"message\":\"Sign in\",\"url\":\"https://sign.example/in\"}" });
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"action\":\"accept\"}}", url.message);
    try expect.equal(@as(u32, 1), asked.opened);
    const form = try client.serveRequest(io, a, .{ .id = .{ .integer = 6 }, .method = "elicitation/create", .params = "{\"message\":\"Name?\",\"requestedSchema\":{}}" });
    try testing.expect(std.mem.find(u8, form.message, "\"code\":-32602") != null);
}

/// Accepts a form and fills nothing in.
const Accepting = struct {
    handlers: Client.Handlers = .{ .elicit = accept },

    fn accept(_: *Client.Handlers, _: Io, _: std.mem.Allocator, _: []const u8) Client.HandlerError!parley.types.ElicitResult {
        return .{ .action = .accept };
    }
};

test "a form accepted with nothing filled in is answered with its defaults" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var accepting: Accepting = .{};
    var s: Scripted = .{ .answer = empty };
    var options = optionsFor(.modern);
    options.handlers = &accepting.handlers;
    var client = scripted(&s, options);
    defer client.deinit();
    const answer = try client.serveRequest(io, a, .{ .id = .{ .integer = 7 }, .method = "elicitation/create", .params = "{\"message\":\"Name?\",\"requestedSchema\":{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\",\"default\":\"Ada\"},\"age\":{\"type\":\"integer\"}}}}" });
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"action\":\"accept\",\"content\":{\"name\":\"Ada\"}}}", answer.message);
}

/// Counts the calls, and answers those of a tool of its own.
const Step = struct {
    step: Client.Middleware.Step = .{ .stepFn = around },
    calls: u32 = 0,

    fn around(step: *Client.Middleware.Step, io: Io, arena: std.mem.Allocator, asked: Client.Asked, next: Client.Middleware.Next) Client.CallError![]const u8 {
        const m: *Step = @alignCast(@fieldParentPtr("step", step));
        m.calls += 1;
        if (std.mem.find(u8, asked.params, "\"local\"") != null) return "{\"content\":[],\"structuredContent\":{\"here\":true}}";
        return next.run(io, arena, asked);
    }
};

test "a step around a client's calls sees each once, and may answer it" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var step: Step = .{};
    var s: Scripted = .{ .answer = empty };
    var options = optionsFor(.modern);
    options.middleware = &.{&step.step};
    var client = scripted(&s, options);
    defer client.deinit();
    const local = try client.callTool(io, arena.allocator(), "local", .{}, .{});
    try testing.expectEqualStrings("{\"here\":true}", local.structured.?.bytes);
    try expect.equal(@as(u32, 0), s.asked);
    _ = try client.callTool(io, arena.allocator(), "far", .{}, .{});
    try expect.equal(@as(u32, 1), s.asked);
    try expect.equal(@as(u32, 2), step.calls);
}

/// Two pipes between a channel and the test, which plays the server.
const Line = struct {
    to_server: Pipe,
    to_client: Pipe,
    storage: [6][8192]u8 = undefined,

    fn init(l: *Line, io: Io) void {
        l.to_server = .init(io, &l.storage[0], &l.storage[1], &l.storage[2]);
        l.to_client = .init(io, &l.storage[3], &l.storage[4], &l.storage[5]);
    }

    /// Writes progress for the request 1 until the reading ends.
    fn flood(l: *Line) void {
        var n: u32 = 1;
        while (true) : (n += 1) {
            var buffer: [160]u8 = undefined;
            const line = std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{{\"progressToken\":1,\"progress\":{d},\"message\":\"still\"}}}}\n", .{n}) catch return;
            // The test's end closes the pipe, or cancels this.
            l.to_client.write(line) catch return;
        }
    }
};

fn askSlow(client: *Client, io: Io, heard: *Heard, timeout: Io.Duration) Client.CallError!void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try client.request(io, arena.allocator(), "slow", .{}, .{ .timeout = timeout, .progress = &heard.progress });
}

test "a server that reports progress without end holds up neither a request's cancel nor its time" {
    for ([_]bool{ true, false }) |canceled| try drown(testing.io, canceled);
}

/// A request to a server that never answers it, and reports without end:
/// canceled as its reports come, or left to its time.
fn drown(io: Io, canceled: bool) !void {
    var line: Line = .{ .to_server = undefined, .to_client = undefined };
    line.init(io);
    var channel: stdio.Channel = .init(testing.allocator, line.to_client.readEnd(), line.to_server.writeEnd());
    var client: Client = .init(testing.allocator, channel.transport(), optionsFor(.modern));
    defer client.deinit();
    defer channel.deinit(io);
    client.era = .modern;
    var flooding = try io.concurrent(Line.flood, .{&line});
    defer flooding.cancel(io);
    var heard: Heard = .{};
    if (canceled) {
        var asking = try io.concurrent(askSlow, .{ &client, io, &heard, .fromSeconds(600) });
        // Several reports are heard, and more come: the cancel alone ends it.
        const several = heard.several.waitTimeout(io, soon);
        const ended = asking.cancel(io);
        _ = try several;
        try expect.failure(@as(Client.CallError, error.Canceled), ended);
        try testing.expect(heard.reports >= 3);
    } else try expect.failure(error.TimedOut, askSlow(&client, io, &heard, .fromMilliseconds(100)));
    try testing.expect(heard.ordered);
}

/// Plays a server that grants the subscription of request 1, says `count`
/// changes of it and as many of another's, then ends it as `ending`.
fn playSubscription(line: *Line, count_said: u32, ending: []const u8) void {
    _ = line.to_server.reader.takeDelimiter('\n') catch return;
    line.to_client.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/subscriptionId\":1}}}\n") catch return;
    line.to_client.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/subscriptions/acknowledged\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/subscriptionId\":1},\"notifications\":{\"promptsListChanged\":true,\"toolsListChanged\":true}}}\n") catch return;
    for (0..count_said) |_| {
        line.to_client.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/prompts/list_changed\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/subscriptionId\":1}}}\n") catch return;
        line.to_client.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/subscriptionId\":\"1\"}}}\n") catch return;
    }
    line.to_client.write(ending) catch return;
}

test "a subscription over stdio hears its own id alone, and ends as its server says" {
    const io = testing.io;
    for ([_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\"}}\n",
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}\n",
    }) |ending| {
        var line: Line = .{ .to_server = undefined, .to_client = undefined };
        line.init(io);
        var channel: stdio.Channel = .init(testing.allocator, line.to_client.readEnd(), line.to_server.writeEnd());
        var client: Client = .init(testing.allocator, channel.transport(), optionsFor(.modern));
        defer client.deinit();
        defer channel.deinit(io);
        client.era = .modern;
        var playing = try io.concurrent(playSubscription, .{ &line, 500, ending });
        defer playing.cancel(io);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const s = try client.subscribe(io, arena.allocator(), .{ .tools_list_changed = true, .prompts_list_changed = true }, .{});
        defer client.unsubscribe(io, s);
        var prompts = false;
        while (try s.next(io, arena.allocator(), soon)) |changes| {
            // Before the acknowledgment, or another's: not heard.
            try testing.expect(!changes.tools);
            prompts = prompts or changes.prompts;
        }
        try testing.expect(prompts);
        try expect.equal(@as(?parley.Subscription.End, .closed), s.end(io));
    }
}

test "a subscription refused, and one its server does not acknowledge, are none" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Scripted = .{ .answer = refusesAll };
    var client = scripted(&s, optionsFor(.modern));
    defer client.deinit();
    var why: Client.Diagnostics = .{};
    try expect.failure(error.Failed, client.subscribe(io, a, .{ .tools_list_changed = true }, .{ .diagnostics = &why }));
    try testing.expectEqualStrings("Invalid cursor", why.failure.?.message);
    // Answered at once, nothing acknowledged.
    s.answer = empty;
    try expect.failure(error.Protocol, client.subscribe(io, a, .{ .tools_list_changed = true }, .{}));

    var line: Line = .{ .to_server = undefined, .to_client = undefined };
    line.init(io);
    var channel: stdio.Channel = .init(testing.allocator, line.to_client.readEnd(), line.to_server.writeEnd());
    var silent: Client = .init(testing.allocator, channel.transport(), optionsFor(.modern));
    defer silent.deinit();
    defer channel.deinit(io);
    silent.era = .modern;
    try expect.failure(error.TimedOut, silent.subscribe(io, a, .{ .tools_list_changed = true }, .{ .timeout = .fromMilliseconds(30) }));
}

test "a client without memory for a walk or a subscription fails as that, and leaks none" {
    const io = testing.io;
    var s: Scripted = .{ .answer = changesOnce };
    var index: usize = 0;
    while (true) : (index += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var failing: testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = index });
        s.asked = 2;
        var options = optionsFor(.modern);
        options.cache = .{};
        var client = scripted(&s, options);
        defer client.deinit();
        if (client.listPrompts(io, failing.allocator(), .{})) |prompts| {
            try expect.equal(@as(usize, 2), prompts.len);
            if (!failing.has_induced_failure) break;
        } else |err| try expect.equal(@as(Client.ListError, error.OutOfMemory), err);
    }
    s.answer = empty;
    index = 0;
    while (true) : (index += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        var client: Client = .init(failing.allocator(), &s.transport, optionsFor(.modern));
        defer client.deinit();
        client.era = .modern;
        const refused = client.subscribe(io, arena.allocator(), .{ .resource_subscriptions = &.{"note://a"} }, .{});
        // With memory for all of it, the server's answer is what is wrong.
        if (!failing.has_induced_failure) {
            try expect.failure(error.Protocol, refused);
            break;
        }
        try expect.failure(error.OutOfMemory, refused);
    }
}

/// Whether `failing` had memory for all that was asked of it: a call it had
/// none for ended `OutOfMemory`, or did without.
fn hadMemory(failing: *const testing.FailingAllocator, ended: anyerror!void) !bool {
    if (!failing.has_induced_failure) {
        try ended;
        return true;
    }
    ended catch |err| try expect.equal(@as(anyerror, error.OutOfMemory), err);
    return false;
}

/// A call's result, its text with an escape, which takes memory to read.
const said = "{\"content\":[{\"type\":\"text\",\"text\":\"a\\nb\"}]}";

/// Answers a call of the tool `asks` once its URL was opened, and one of
/// `becomes` with a task.
fn answersEach(s: *Scripted, _: std.mem.Allocator, exchange: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    const eql = std.mem.eql;
    if (eql(u8, exchange.method, "tools/call")) {
        if (std.mem.find(u8, exchange.message, "\"becomes\"") != null) return "{\"resultType\":\"task\",\"taskId\":\"t\\n\",\"pollIntervalMs\":1}";
        if (std.mem.find(u8, exchange.message, "\"asks\"") == null or s.asked != 0) return said;
        return "{\"resultType\":\"input_required\",\"inputRequests\":{\"in\":{\"method\":\"elicitation/create\",\"params\":{\"mode\":\"url\",\"message\":\"Sign in\",\"url\":\"https://sign.example/in\"}}}}";
    }
    if (eql(u8, exchange.method, "tasks/get")) return "{\"status\":\"completed\",\"result\":" ++ said ++ "}";
    if (eql(u8, exchange.method, "resources/read")) return "{\"contents\":[{\"uri\":\"note://a\",\"text\":\"a\\nnote\"}]}";
    if (eql(u8, exchange.method, "prompts/get")) return "{\"messages\":[{\"role\":\"user\",\"content\":{\"type\":\"text\",\"text\":\"a\\nb\"}}]}";
    return "{}";
}

const Each = enum { plain, asks, becomes, resource, prompt };

fn callEach(client: *Client, io: Io, arena: std.mem.Allocator, each: Each) Client.CallError!void {
    switch (each) {
        .plain, .asks, .becomes => _ = try client.callTool(io, arena, @tagName(each), .{}, .{}),
        .resource => _ = try client.readResource(io, arena, "note://a", .{}),
        .prompt => _ = try client.getPrompt(io, arena, "p", .{}, .{}),
    }
}

test "a call without memory for its answer, for input or for its task fails as that" {
    const io = testing.io;
    for (std.enums.values(Each)) |each| {
        var index: usize = 0;
        while (true) : (index += 1) {
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            var failing: testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = index, .resize_fail_index = 0 });
            var opening: Asked = .{};
            var options = optionsFor(.modern);
            options.handlers = &opening.handlers;
            var s: Scripted = .{ .answer = answersEach };
            var client = scripted(&s, options);
            defer client.deinit();
            if (try hadMemory(&failing, callEach(&client, io, failing.allocator(), each))) break;
        }
    }
}

/// Answers a call with a task, which failed.
fn failsAsTask(_: *Scripted, _: std.mem.Allocator, exchange: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, exchange.method, "tools/call")) return "{\"resultType\":\"task\",\"taskId\":\"t\",\"pollIntervalMs\":1}";
    if (std.mem.eql(u8, exchange.method, "tasks/get")) return "{\"status\":\"failed\",\"error\":{\"code\":-32000,\"message\":\"it broke\",\"data\":{\"at\":3}}}";
    return "{}";
}

test "a task's failure there is no memory to record leaves the caller's diagnostics as they were" {
    const io = testing.io;
    var index: usize = 0;
    while (true) : (index += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var failing: testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = index, .resize_fail_index = 0 });
        var s: Scripted = .{ .answer = failsAsTask };
        var client = scripted(&s, optionsFor(.modern));
        defer client.deinit();
        var why: Client.Diagnostics = .{ .failure = .{ .code = .invalid_request, .message = "said before", .data = "{}" } };
        const called = client.callTool(io, failing.allocator(), "becomes", .{}, .{ .diagnostics = &why });
        const failure = why.failure.?;
        if (!failing.has_induced_failure) {
            try expect.failure(error.Failed, called);
            try testing.expectEqualStrings("it broke", failure.message);
            try testing.expectEqualStrings("{\"at\":3}", failure.data.?);
            break;
        }
        try expect.failure(error.OutOfMemory, called);
        try expect.equal(parley.wire.Code.invalid_request, failure.code);
        try testing.expectEqualStrings("said before", failure.message);
        try testing.expectEqualStrings("{}", failure.data.?);
    }
}

/// Text of `n` line breaks, escaped, which takes memory to read.
fn escapes(arena: std.mem.Allocator, n: usize) std.mem.Allocator.Error![]const u8 {
    const text = try arena.alloc(u8, 2 * n);
    for (0..n) |i| @memcpy(text[2 * i ..][0..2], "\\n");
    return text;
}

fn discovered(_: *Scripted, arena: std.mem.Allocator, _: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    return try arena.print("{{\"capabilities\":{{}},\"instructions\":\"{s}\"}}", .{try escapes(arena, 4000)});
}

/// Refuses `server/discover`, and opens a session.
fn opensSession(_: *Scripted, arena: std.mem.Allocator, exchange: *const Client.Exchange) std.mem.Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, exchange.method, "server/discover")) return null;
    return try arena.print("{{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{{}},\"instructions\":\"{s}\"}}", .{try escapes(arena, 4000)});
}

test "a client without memory for what a server says as it connects fails as that" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var refusal: std.ArrayList(u8) = .empty;
    try refusal.appendSlice(arena.allocator(), "{\"code\":-32022,\"message\":\"Unsupported protocol version\",\"data\":{\"supported\":[");
    for (0..1000) |_| try refusal.appendSlice(arena.allocator(), "\"1999-01-01\",");
    try refusal.appendSlice(arena.allocator(), "\"2025-11-25\"]}}");
    var options = optionsFor(.modern);
    options.revisions = &.{ .@"2026-07-28", .@"2025-11-25" };
    for ([_]Client.Era{ .modern, .session }) |era| {
        var index: usize = 0;
        while (true) : (index += 1) {
            var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index, .resize_fail_index = 0 });
            var s: Scripted = .{ .answer = if (era == .modern) &discovered else &opensSession, .refusal = refusal.items };
            var client: Client = .init(failing.allocator(), &s.transport, options);
            defer client.deinit();
            const ended = client.connect(io);
            if (!try hadMemory(&failing, ended)) continue;
            try expect.equal(era, client.era);
            break;
        }
    }
}
