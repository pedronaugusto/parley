//! Methods, extensions and `_meta` of a program's own, and the steps around
//! a server's requests, in both eras.
const std = @import("std");
const strand = @import("strand");
const parley = @import("parley.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const Server = parley.Server;
const Call = parley.Call;
const Raw = strand.json.Raw;

const meta =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{}}}}
;
const info: parley.types.Implementation = .{ .name = "test", .version = "1.0.0" };

fn newServer(gpa: std.mem.Allocator, io: Io) !Server {
    return .init(gpa, io, .{ .info = info, .validator = null, .identify = false });
}

fn ask(s: *Server, io: Io, arena: std.mem.Allocator, method: []const u8, members: []const u8) !Server.Reply {
    const params = try arena.print("{{{s}{s}}}", .{ members, meta });
    return s.serve(io, arena, .{ .id = .{ .integer = 1 }, .method = method, .params = params }, null, .none);
}

fn answered(reply: Server.Reply, arena: std.mem.Allocator) ![]const u8 {
    return switch (reply) {
        .result => |body| try body.whole(arena),
        .failure => |f| f.message,
        .input_required => error.InputRequired,
    };
}

fn sum(_: *Call, args: struct { a: i32, b: i32 }) error{Overflow}!struct { sum: i32 } {
    return .{ .sum = try std.math.add(i32, args.a, args.b) };
}

/// What the methods given a context share.
const Echo = struct {
    says: []const u8,

    fn raw(e: *Echo, _: *Call) error{}!Raw {
        return .{ .bytes = e.says };
    }
};

fn nothing(_: *Call) error{NotFound}!void {}

fn missing(_: *Call) error{NotFound}!void {
    return error.NotFound;
}

/// Gives its params back as they reached it.
const Given = struct {
    handler: parley.MethodHandler = .{ .callFn = call },

    fn call(_: *parley.MethodHandler, c: *Call, params: []const u8) Call.Error!Raw {
        return .{ .bytes = try c.arena.print("{{\"given\":{s}}}", .{params}) };
    }
};

test "a method of the program's own is answered as the protocol's are" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addMethod(io, .{ .name = "com.example/sum", .cache = .{ .ttl = .fromSeconds(60) } }, sum);
    try s.addMethod(io, .{ .name = "com.example/nothing" }, nothing);
    try s.addMethod(io, .{ .name = "com.example/missing" }, missing);
    var given: Given = .{};
    try s.addDynamicMethod(io, .{ .name = "com.example/given" }, &given.handler);
    const cases = [_][3][]const u8{
        .{ "com.example/sum", "\"a\":1,\"b\":2,", "{\"resultType\":\"complete\",\"sum\":3,\"ttlMs\":60000,\"cacheScope\":\"public\"}" },
        .{ "com.example/nothing", "", "{\"resultType\":\"complete\"}" },
        .{ "com.example/missing", "", "not found" },
        // Its own error is not told.
        .{ "com.example/sum", "\"a\":2147483647,\"b\":1,", "the handler failed" },
        .{ "com.example/given", "\"x\": [1],\"inputResponses\":{},", "{\"resultType\":\"complete\",\"given\":{\"x\": [1]}}" },
        .{ "com.example/other", "", "Method not found" },
    };
    for (cases) |case| try testing.expectEqualStrings(case[2], try answered(try ask(&s, io, a, case[0], case[1]), a));
    const refused = try ask(&s, io, a, "com.example/sum", "\"a\":\"one\",\"b\":2,");
    try expect.equal(parley.wire.Code.invalid_params, refused.failure.code);
    try testing.expect(std.mem.startsWith(u8, refused.failure.message, "invalid arguments: "));
    const unknown = try ask(&s, io, a, "com.example/other", "");
    try expect.equal(parley.wire.Code.method_not_found, unknown.failure.code);

    try expect.failure(error.Duplicate, s.addMethod(io, .{ .name = "com.example/sum" }, sum));
    for ([_][]const u8{ "tools/call", "tasks/get", "tasks/result", "initialize", "ping", "resources/subscribe" }) |name|
        try expect.failure(error.Duplicate, s.addMethod(io, .{ .name = name }, sum));
    try testing.expect(try s.removeMethod(io, "com.example/sum", null));
    try testing.expect(!try s.removeMethod(io, "com.example/sum", null));
    try testing.expectEqualStrings("Method not found", try answered(try ask(&s, io, a, "com.example/sum", "\"a\":1,\"b\":2,"), a));
}

test "a method's result is one JSON object, its _meta written with the server's identity" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Server = try .init(testing.allocator, io, .{ .info = info, .validator = null });
    defer s.deinit(io);
    var echo: Echo = .{ .says = "" };
    try s.addMethodFor(io, .{ .name = "echo", .cache = .{ .scope = .private } }, &echo, Echo.raw);
    const identity = "\"io.modelcontextprotocol/serverInfo\":{\"name\":\"test\",\"version\":\"1.0.0\"}";
    const cases = [_][2][]const u8{
        .{ "{\"_meta\":{\"com.example/a\":1,\"io.modelcontextprotocol/serverInfo\":{}},\"n\":1}", "{\"resultType\":\"complete\",\"n\":1,\"ttlMs\":0,\"cacheScope\":\"private\",\"_meta\":{" ++ identity ++ ",\"com.example/a\":1}}" },
        .{ "{\"resultType\":\"task\",\"ttlMs\":9}", "{\"resultType\":\"task\",\"ttlMs\":0,\"cacheScope\":\"private\",\"_meta\":{" ++ identity ++ "}}" },
        .{ "{}", "{\"resultType\":\"complete\",\"ttlMs\":0,\"cacheScope\":\"private\",\"_meta\":{" ++ identity ++ "}}" },
    };
    for (cases) |case| {
        echo.says = case[0];
        try testing.expectEqualStrings(case[1], try answered(try ask(&s, io, a, "echo", ""), a));
    }
    for ([_][]const u8{ "", "[]", "{", "{}{}", "{\"_meta\":3}", "{\"a\":nul}" }) |bytes| {
        echo.says = bytes;
        const reply = try ask(&s, io, a, "echo", "");
        try expect.equal(parley.wire.Code.internal_error, reply.failure.code);
    }
}

/// Asks once for a name, keeping what it was asked for.
fn greet(call: *Call, args: struct { greeting: []const u8 }) Call.Error!struct { text: []const u8 } {
    const answer = try call.elicit("name", .{ .form = .{ .message = "Name?", .requested_schema = .{ .bytes = "{\"type\":\"object\"}" } } }) orelse {
        try call.setState("asked");
        return error.InputRequired;
    };
    const kept = call.state() orelse return error.HandlerFailed;
    return .{ .text = try call.arena.print("{s} {s} {s}", .{ args.greeting, answer.content.?.bytes, kept }) };
}

test "a method of the program's own may ask for input, its state bound to its params" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addMethod(io, .{ .name = "greet" }, greet);
    const first = try ask(&s, io, a, "greet", "\"greeting\":\"hello\",");
    const sealed = first.input_required.state.?;
    const retry = try a.print("\"inputResponses\":{{\"name\":{{\"action\":\"accept\",\"content\":{{\"n\":1}}}}}},\"requestState\":\"{s}\",", .{sealed});
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"text\":\"hello {\\\"n\\\":1} asked\"}", try answered(try ask(&s, io, a, "greet", try std.mem.concat(a, u8, &.{ retry, "\"greeting\":\"hello\"," })), a));
    // Another greeting is another request.
    const other = try ask(&s, io, a, "greet", try std.mem.concat(a, u8, &.{ retry, "\"greeting\":\"bye\"," }));
    try expect.equal(parley.wire.Code.invalid_params, other.failure.code);
}

test "a server declares its extensions in either era, each once" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s: Server = try .init(testing.allocator, io, .{ .info = info, .validator = null, .tasks = .{} });
    defer s.deinit(io);
    try s.addExtension(io, .{ .name = "com.example/search", .settings = .{ .bytes = "{\"depth\":2}" } });
    try expect.failure(error.Duplicate, s.addExtension(io, .{ .name = "com.example/search" }));
    try expect.failure(error.Duplicate, s.addExtension(io, .{ .name = parley.tasks.extension }));
    for ([_][]const u8{ "", "2", "{", "{} x" }) |settings|
        try expect.failure(error.InvalidSchema, s.addExtension(io, .{ .name = "com.example/bad", .settings = .{ .bytes = settings } }));
    for ([_][]const u8{ "", "search", "/search" }) |name|
        try expect.failure(error.InvalidSchema, s.addExtension(io, .{ .name = name }));
    for ([_]parley.Revision{ .@"2026-07-28", .@"2025-11-25" }) |revision| {
        const joined = try parley.Loopback.open(testing.allocator, io, &s, .{ .client = .{
            .info = info,
            .validator = null,
            .revisions = &.{revision},
        } });
        defer joined.close(io);
        try joined.client.connect(io);
        try testing.expectEqualStrings("{\"depth\":2}", joined.client.extension("com.example/search").?.bytes);
        // The tasks extension is the later revision's.
        try expect.equal(revision.stateless(), joined.client.extension(parley.tasks.extension) != null);
        try testing.expect(joined.client.extension("com.example/bad") == null);
    }
}

fn measured(_: *Call) error{}!parley.ToolResult {
    return .{ .text = "done", .meta = .{ .bytes = "{\"com.example/took\":3}" } };
}

fn spoiled(_: *Call) error{}!parley.ToolResult {
    return .{ .text = "done", .meta = .{ .bytes = "[]" } };
}

test "a tool's result carries the _meta its handler gave" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addTool(io, .{ .name = "measured" }, measured);
    try s.addTool(io, .{ .name = "spoiled" }, spoiled);
    try testing.expectEqualStrings(
        "{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"done\"}],\"_meta\":{\"com.example/took\":3}}",
        try answered(try ask(&s, io, a, "tools/call", "\"name\":\"measured\","), a),
    );
    const refused = try ask(&s, io, a, "tools/call", "\"name\":\"spoiled\",");
    try expect.equal(parley.wire.Code.internal_error, refused.failure.code);
}

/// Hides what its request may not see.
const Hidden = struct {
    filter: Server.Filter = .{ .admitFn = admit },

    fn admit(_: *Server.Filter, _: *const parley.Context, which: Server.List, name: []const u8) bool {
        return which != .methods or !std.mem.eql(u8, name, "com.example/hidden");
    }
};

test "a filter hides a method as if it were not there, and an unlisted resource is read by who knows it" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var hidden: Hidden = .{};
    var s: Server = try .init(testing.allocator, io, .{ .info = info, .validator = null, .identify = false, .filter = &hidden.filter });
    defer s.deinit(io);
    try s.addMethod(io, .{ .name = "com.example/hidden" }, nothing);
    try s.addMethod(io, .{ .name = "com.example/seen", .cache = .{} }, nothing);
    try testing.expectEqualStrings("Method not found", try answered(try ask(&s, io, a, "com.example/hidden", ""), a));
    // What a filter shapes is its caller's alone.
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"ttlMs\":0,\"cacheScope\":\"private\"}", try answered(try ask(&s, io, a, "com.example/seen", ""), a));

    var note: parley.ReadHandler = .{ .readFn = readNote };
    try s.addResource(io, .{ .uri = "note://quiet", .name = "quiet", .listed = false }, &note);
    try s.addResource(io, .{ .uri = "note://loud", .name = "loud" }, &note);
    const listed = try answered(try ask(&s, io, a, "resources/list", ""), a);
    try testing.expect(std.mem.find(u8, listed, "note://loud") != null);
    try testing.expect(std.mem.find(u8, listed, "note://quiet") == null);
    const read = try answered(try ask(&s, io, a, "resources/read", "\"uri\":\"note://quiet\","), a);
    try testing.expect(std.mem.find(u8, read, "a note") != null);
}

fn readNote(_: *parley.ReadHandler, call: *Call, uri: []const u8) Call.Error!parley.ReadResult {
    const contents = try call.arena.alloc(parley.types.ResourceContents, 1);
    contents[0] = .{ .uri = uri, .text = "a note" };
    return .{ .contents = contents };
}

/// Counts what passes, refuses one method, and marks the order it is in.
const Watch = struct {
    step: Server.Middleware.Step = .{ .stepFn = around },
    refuses: []const u8 = "",
    order: *std.ArrayList(u8),
    mark: u8,

    fn around(step: *Server.Middleware.Step, io: Io, arena: std.mem.Allocator, asked: Server.Asked, next: Server.Middleware.Next) Server.HandleError!Server.Reply {
        const w: *Watch = @alignCast(@fieldParentPtr("step", step));
        try w.order.append(testing.allocator, w.mark);
        if (std.mem.eql(u8, asked.request.method, w.refuses)) return .{ .failure = .{ .code = .invalid_request, .message = "not today" } };
        const reply = try next.run(io, arena, asked);
        try w.order.append(testing.allocator, w.mark);
        return reply;
    }
};

test "steps surround each request in their order, and may answer it; opening passes none" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var order: std.ArrayList(u8) = .empty;
    defer order.deinit(testing.allocator);
    var outer: Watch = .{ .order = &order, .mark = 'a' };
    var inner: Watch = .{ .order = &order, .mark = 'b', .refuses = "tools/list" };
    var s: Server = try .init(testing.allocator, io, .{ .info = info, .validator = null, .identify = false, .middleware = &.{ &outer.step, &inner.step } });
    defer s.deinit(io);
    try s.addMethod(io, .{ .name = "com.example/nothing" }, nothing);
    _ = try ask(&s, io, a, "server/discover", "");
    try testing.expectEqualStrings("", order.items);
    try testing.expectEqualStrings("{\"resultType\":\"complete\"}", try answered(try ask(&s, io, a, "com.example/nothing", ""), a));
    try testing.expectEqualStrings("abba", order.items);
    order.clearRetainingCapacity();
    try testing.expectEqualStrings("not today", try answered(try ask(&s, io, a, "tools/list", ""), a));
    try testing.expectEqualStrings("aba", order.items);
    order.clearRetainingCapacity();
    // A method nobody serves passes them too: they see what was asked.
    try testing.expectEqualStrings("Method not found", try answered(try ask(&s, io, a, "com.example/other", ""), a));
    try testing.expectEqualStrings("abba", order.items);
}

test "steps surround a session's requests, its handshake left out" {
    const io = testing.io;
    var order: std.ArrayList(u8) = .empty;
    defer order.deinit(testing.allocator);
    var watch: Watch = .{ .order = &order, .mark = 'a' };
    var s: Server = try .init(testing.allocator, io, .{ .info = info, .validator = null, .middleware = &.{&watch.step} });
    defer s.deinit(io);
    try s.addTool(io, .{ .name = "measured" }, measured);
    const joined = try parley.Loopback.open(testing.allocator, io, &s, .{ .client = .{ .info = info, .validator = null, .revisions = &.{.@"2025-11-25"} } });
    defer joined.close(io);
    try joined.client.connect(io);
    try joined.client.ping(io, .{});
    try testing.expectEqualStrings("", order.items);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = try joined.client.callTool(io, arena.allocator(), "measured", .{}, .{});
    try testing.expectEqualStrings("{\"com.example/took\":3}", out.meta.?.bytes);
    try testing.expectEqualStrings("aa", order.items);
}

fn tick(call: *Call) Call.Error!void {
    try call.notify("notifications/com.example/tick", .{ .n = @as(u32, 1) });
}

/// Keeps the last notification the client does not know.
const Ticks = struct {
    notices: parley.Client.Notices = .{ .other = other },
    heard: std.atomic.Value(u32) = .init(0),

    fn other(n: *parley.Client.Notices, _: Io, method: []const u8, params: ?[]const u8) void {
        const t: *Ticks = @alignCast(@fieldParentPtr("notices", n));
        if (!std.mem.eql(u8, method, "notifications/com.example/tick")) return;
        if (std.mem.eql(u8, params orelse "", "{\"n\":1}")) _ = t.heard.fetchAdd(1, .monotonic);
    }
};

test "a handler's own notification reaches the client that knows it" {
    const io = testing.io;
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addMethod(io, .{ .name = "com.example/tick" }, tick);
    var ticks: Ticks = .{};
    const joined = try parley.Loopback.open(testing.allocator, io, &s, .{ .client = .{ .info = info, .validator = null, .notices = &ticks.notices } });
    defer joined.close(io);
    try joined.client.connect(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try joined.client.request(io, arena.allocator(), "com.example/tick", .{}, .{});
    try expect.equal(@as(u32, 1), ticks.heard.load(.monotonic));
}

fn withoutMemory(gpa: std.mem.Allocator) !void {
    const io = testing.io;
    var s = try newServer(gpa, io);
    defer s.deinit(io);
    try s.addMethod(io, .{ .name = "com.example/sum" }, sum);
    var echo: Echo = .{ .says = "{\"n\":1}" };
    try s.addMethodFor(io, .{ .name = "echo" }, &echo, Echo.raw);
    try s.addExtension(io, .{ .name = "com.example/search" });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const reply = try ask(&s, io, arena.allocator(), "com.example/sum", "\"a\":1,\"b\":2,");
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"sum\":3}", try answered(reply, arena.allocator()));
}

fn promptNothing(_: *Call, _: struct {}) error{}!parley.PromptResult {
    return .{ .messages = &.{} };
}

test "a `_meta` that is no object is refused with the entry it is given for" {
    const io = testing.io;
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    var reader: parley.ReadHandler = .{ .readFn = readNote };
    for ([_][]const u8{ "", "[]", "null", "\"a\"", "{} {}", "{\"a\":}" }) |bytes| {
        try expect.failure(error.InvalidSchema, s.addTool(io, .{ .name = "t", .meta = bytes }, measured));
        try expect.failure(error.InvalidSchema, s.addResource(io, .{ .uri = "test://r", .name = "r", .meta = bytes }, &reader));
        try expect.failure(error.InvalidSchema, s.addTemplate(io, .{ .uri_template = "test://{r}", .name = "r", .meta = bytes }, &reader));
        try expect.failure(error.InvalidSchema, s.addPrompt(io, .{ .name = "p", .meta = bytes }, promptNothing));
    }
}

test "a server without memory for a method or an extension fails as that, and leaks none" {
    try testing.checkAllAllocationFailures(testing.allocator, withoutMemory, .{});
}
