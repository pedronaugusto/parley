//! The session era over stdio: what Codex and Claude Code send (their own
//! captured lines), the methods only those revisions have, and input asked
//! of the client as requests of the server's, answered on stdin.
const std = @import("std");
const strand = @import("strand");
const parley = @import("parley.zig");
const validation = @import("parley.validation");
const stdio = @import("stdio.zig");
const Pipe = @import("Pipe.zig");
const shakedown = @import("shakedown");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Call = parley.Call;

fn echo(_: *Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

fn greet(call: *Call) Call.Error!parley.ToolResult {
    const answer = try call.elicit("name", .{ .form = .{
        .message = "Who are you?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}}}" },
    } }) orelse return error.InputRequired;
    return .ofText(answer.content.?.bytes);
}

/// Answers with the state it kept while its question was put.
fn remembers(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.elicit("go", .{ .form = .{
        .message = "Go on?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\"}" },
    } }) orelse {
        try call.setState("kept");
        return error.InputRequired;
    };
    return .ofText(call.state() orelse "forgotten");
}

fn chatty(call: *Call) Call.Error!parley.ToolResult {
    try call.log(.info, null, "hello");
    try call.log(.debug, null, "too fine");
    return .ofText("done");
}

fn newServer(io: std.Io) !parley.Server {
    var s = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "legacy", .version = "0" }, .validator = &validation.json_schema });
    errdefer s.deinit(io);
    try s.addTool(io, .{ .name = "echo", .description = "Echo text" }, echo);
    try s.addTool(io, .{ .name = "greet" }, greet);
    try s.addTool(io, .{ .name = "chatty" }, chatty);
    return s;
}

fn answerTo(lines: []const u8, id: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, lines, '\n');
    while (it.next()) |line| if (std.mem.find(u8, line, id) != null) return line;
    return null;
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, haystack, needle) == null) {
        std.debug.print("\n{s}\ndoes not contain\n{s}\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

test "Codex 0.160.0's session, as it sent it: initialize 2025-06-18, list, call" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    var in: std.Io.Reader = .fixed(@embedFile("testing/captures/codex-0.160.0.jsonl"));
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const lines = out.written();
    const init = answerTo(lines, "\"id\":0,").?;
    try expectContains(init, "\"protocolVersion\":\"2025-06-18\",\"capabilities\":{");
    try expectContains(init, "\"serverInfo\":{\"name\":\"legacy\",\"version\":\"0\"}");
    try testing.expect(std.mem.find(u8, init, "resultType") == null);
    const listed = answerTo(lines, "\"id\":1,").?;
    try expectContains(listed, "\"tools\":[{\"name\":\"echo\",\"description\":\"Echo text\"");
    try testing.expect(std.mem.find(u8, listed, "ttlMs") == null);
    try expectContains(answerTo(lines, "\"id\":2,").?, "\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]");
}

test "Claude Code 2.1.302's probe is answered modern, and it stays modern" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    // Its second session, against a modern server: the probe, then listen,
    // list and call, each with its `_meta`. Every request is answered.
    const capture = @embedFile("testing/captures/claude-code-2.1.302.jsonl");
    var it = std.mem.splitScalar(u8, capture, '\n');
    var modern: std.ArrayList(u8) = .empty;
    defer modern.deinit(testing.allocator);
    var after_first_probe = false;
    while (it.next()) |line| {
        if (std.mem.find(u8, line, "server-discover-probe-1") != null) {
            if (after_first_probe) try modern.appendSlice(testing.allocator, "");
            after_first_probe = true;
        }
        if (std.mem.find(u8, line, "\"method\":\"initialize\"") != null) break;
        if (line.len != 0) {
            try modern.appendSlice(testing.allocator, line);
            try modern.append(testing.allocator, '\n');
        }
    }
    var in: std.Io.Reader = .fixed(modern.items);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const discovered = answerTo(out.written(), "server-discover-probe-1").?;
    try expectContains(discovered, "\"supportedVersions\":[\"2026-07-28\"");
}

test "the session's own methods: ping, the log level, subscriptions; requests before initialize refused" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"tools/list"}
        \\{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
        \\{"jsonrpc":"2.0","id":3,"method":"ping"}
        \\{"jsonrpc":"2.0","id":4,"method":"logging/setLevel","params":{"level":"info"}}
        \\{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"chatty"}}
        \\{"jsonrpc":"2.0","id":6,"method":"resources/subscribe","params":{"uri":"test://x"}}
        \\{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}}
        \\{"jsonrpc":"2.0","id":8,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const lines = out.written();
    try expectContains(answerTo(lines, "\"id\":1,").?, "-32602");
    try expectContains(answerTo(lines, "\"id\":3,").?, "\"result\":{}");
    try expectContains(answerTo(lines, "\"id\":4,").?, "\"result\":{}");
    try expectContains(lines, "\"method\":\"notifications/message\",\"params\":{\"level\":\"info\",\"data\":\"hello\"}");
    try testing.expect(std.mem.find(u8, lines, "too fine") == null);
    try expectContains(answerTo(lines, "\"id\":6,").?, "\"result\":{}");
    try expectContains(answerTo(lines, "\"id\":7,").?, "-32600");
    try expectContains(answerTo(lines, "\"id\":8,").?, "\"resultType\":\"complete\"");
}

test "a session keeps nothing of an initialize it refuses, however many come" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    var counted: testing.FailingAllocator = .init(testing.allocator, .{});
    var session: parley.compat.Session = .init(counted.allocator(), &server, .{});
    defer session.deinit();
    const padding: [4096]u8 = @splat('x');
    const refused = "{\"protocolVersion\":7,\"capabilities\":{},\"padding\":\"" ++ padding ++ "\"}";
    for (0..64) |_| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const reply = try session.handle(testing.io, arena.allocator(), .{ .id = .{ .integer = 1 }, .method = "initialize", .params = refused }, .none);
        try expect.equal(parley.wire.Code.invalid_params, reply.failure.code);
    }
    try testing.expect(counted.allocated_bytes - counted.freed_bytes < padding.len);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const reply = try session.handle(testing.io, arena.allocator(), .{ .id = .{ .integer = 2 }, .method = "initialize", .params = "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{}}" }, .none);
    try expectContains(reply.result.json, "\"protocolVersion\":\"2025-11-25\"");
}

test "a request the session fails to ask its client for want of memory leaves nothing of it in the session" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    // The client answers nothing: a request that was asked fails at once.
    var session: parley.compat.Session = .init(testing.allocator, &server, .{ .input_timeout = .zero });
    defer session.deinit();
    var opening: std.heap.ArenaAllocator = .init(testing.allocator);
    defer opening.deinit();
    const opened = try session.handle(io, opening.allocator(), .{ .id = .{ .integer = 1 }, .method = "initialize", .params = "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{}}}" }, .none);
    try testing.expect(opened == .result);
    var allowed: usize = 0;
    while (true) : (allowed += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var failing: testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = allowed });
        const handled = session.handle(io, failing.allocator(), .{ .id = .{ .integer = 2 }, .method = "tools/call", .params = "{\"name\":\"greet\"}" }, .none);
        try expect.equal(@as(usize, 0), session.asks.count(io));
        if (failing.has_induced_failure) continue;
        try testing.expectEqualStrings("the client did not give the input the request needs", (try handled).failure.message);
        break;
    }
}

test "2025-03-26 and 2024-11-05 are answered as asked, and a later session's handshake as before" {
    for ([_][]const u8{ "2025-03-26", "2024-11-05", "2025-11-25" }) |version| {
        var server = try newServer(testing.io);
        defer server.deinit(testing.io);
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(testing.allocator);
        try input.print(testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{{\"protocolVersion\":\"{s}\",\"capabilities\":{{}},\"clientInfo\":{{\"name\":\"t\",\"version\":\"1\"}}}}}}\n", .{version});
        try input.appendSlice(testing.allocator, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"hi\"}}}\n");
        var in: std.Io.Reader = .fixed(input.items);
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
        const lines = out.written();
        var want: [64]u8 = undefined;
        try expectContains(answerTo(lines, "\"id\":1,").?, try std.mem.print(&want, "\"protocolVersion\":\"{s}\"", .{version}));
        try expectContains(answerTo(lines, "\"id\":2,").?, "\"text\":\"hi\"");
    }
}

test "a 2025-03-26 session takes a batch: one array of its requests' answers, its notifications taken, initialize refused inside it" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
        \\[{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":2,"method":"ping"},{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"in a batch"}}},{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}},{"jsonrpc":"1.0","id":5,"method":"ping"}]
        \\[{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99}}]
        \\[]
        \\{"jsonrpc":"2.0","id":6,"method":"ping"}
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(testing.allocator);
    var it = std.mem.splitScalar(u8, out.written(), '\n');
    while (it.next()) |line| if (line.len != 0) try lines.append(testing.allocator, line);
    // initialize; the batch's array; the empty batch's refusal; ping, in
    // the order they were answered: the batch's when its last request is.
    // The batch of one notification has no answer.
    try expect.equal(@as(usize, 4), lines.items.len);
    var arrays: usize = 0;
    var batch: []const u8 = "";
    var refusal: []const u8 = "";
    var ping: []const u8 = "";
    for (lines.items) |line| {
        if (line[0] == '[') {
            arrays += 1;
            batch = line;
        } else if (std.mem.find(u8, line, "\"id\":null") != null) refusal = line else if (std.mem.find(u8, line, "\"id\":6,") != null) ping = line;
    }
    try expect.equal(@as(usize, 1), arrays);
    // One array that reads whole, an element for each request and each
    // element refused.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const elements = try parley.wire.decodeBatch(arena.allocator(), batch, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
    try expect.equal(@as(usize, 4), elements.len);
    for (elements) |element| try testing.expect(element.read == .message);
    try expectContains(batch, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}");
    try expectContains(batch, "\"in a batch\"");
    try expectContains(batch, "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32600");
    try expectContains(batch, "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32600");
    try expectContains(refusal, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600");
    try expectContains(ping, "\"id\":6,\"result\":{}");
}

/// An answer of some 25 KB.
fn lengthy(call: *Call) Call.Error!parley.ToolResult {
    const text = try call.arena.alloc(u8, 25_000);
    @memset(text, 'x');
    return .ofText(text);
}

test "a batch's answers together are no longer than one message: what does not fit is refused by its id, and a batch with no room for that whole" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    try server.addTool(testing.io, .{ .name = "long" }, lengthy);
    server.options.limits.message = .literal("64KiB");
    var input: std.Io.Writer.Allocating = .init(testing.allocator);
    defer input.deinit();
    const w = &input.writer;
    try w.writeAll(
        \\{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
        \\
    );
    const calls = 16;
    for (1..calls + 1) |id| try w.print("{c}{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{\"name\":\"long\"}}}}", .{ @as(u8, if (id == 1) '[' else ','), id });
    // Elements that are no messages: a refusal each, longer than they are.
    try w.writeAll("]\n[1");
    for (1..1000) |_| try w.writeAll(",1");
    try w.writeAll("]\n");
    var in: std.Io.Reader = .fixed(input.written());
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var arrays: usize = 0;
    var it = std.mem.splitScalar(u8, out.written(), '\n');
    while (it.next()) |line| if (line.len != 0 and line[0] == '[') {
        arrays += 1;
        try testing.expect(line.len <= 64 << 10);
        var results: usize = 0;
        var answered: std.bit_set.Static(calls + 1) = .empty;
        for (try parley.wire.decodeBatch(arena.allocator(), line, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) })) |element| {
            const id = switch (element.read.message) {
                .result => |r| id: {
                    results += 1;
                    break :id r.id;
                },
                .failure => |f| id: {
                    try testing.expectEqualStrings("the batch's answers are too long together", f.message);
                    break :id f.id.?;
                },
                else => return error.TestUnexpectedResult,
            };
            answered.set(@intCast(id.integer));
        }
        try expect.equal(@as(usize, 2), results);
        try expect.equal(@as(usize, calls), answered.count());
    };
    try expect.equal(@as(usize, 1), arrays);
    try expectContains(out.written(), "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"the batch asks for more answers than fit in one message\"}}");
}

test "a batch is refused whole on a session whose revision removed them, and before a session" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    const input =
        \\[{"jsonrpc":"2.0","id":1,"method":"ping"}]
        \\{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
        \\[{"jsonrpc":"2.0","id":3,"method":"ping"}]
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const lines = out.written();
    try expect.equal(@as(usize, 3), std.mem.count(u8, lines, "\n"));
    try expect.equal(@as(usize, 2), std.mem.count(u8, lines, "a batch, where one message was asked for"));
    try testing.expect(std.mem.find(u8, lines, "\"id\":3,\"result\"") == null);
}

/// An `Io` with no task to spare.
const Serial = shakedown.Layer(u8, .{
    .concurrent = struct {
        fn concurrent(_: ?*anyopaque, _: usize, _: std.mem.Alignment, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque, *anyopaque) void) std.Io.ConcurrentError!*std.Io.AnyFuture {
            return error.ConcurrencyUnavailable;
        }
    }.concurrent,
    .groupConcurrent = struct {
        fn groupConcurrent(_: ?*anyopaque, _: *std.Io.Group, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque) void) std.Io.ConcurrentError!void {
            return error.ConcurrencyUnavailable;
        }
    }.groupConcurrent,
});

test "a session whose list changes have no task to go out on is refused, where its client would never hear of them" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    var serial: Serial = .init(testing.io, 0);
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
        \\{"jsonrpc":"2.0","id":2,"method":"ping"}
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try expect.failure(error.ConcurrencyUnavailable, stdio.serve(testing.allocator, serial.io(), &server, .causeless(&in), .causeless(&out.writer), .{}));
    // The handshake itself was answered, inline: requests need no task.
    try expectContains(answerTo(out.written(), "\"id\":1,").?, "\"protocolVersion\":\"2025-11-25\"");
}

fn serveTask(io: std.Io, server: *parley.Server, in: *Pipe, out: *Pipe) void {
    // the test reads what was written; how the serving ended is not what it checks
    stdio.serve(testing.allocator, io, server, .causeless(&in.reader), .causeless(&out.writer), .{}) catch {};
    out.close();
}

fn readLine(p: *Pipe) ![]const u8 {
    return (try p.reader.takeDelimiter('\n')) orelse error.EndOfStream;
}

test "a server that does no logging sends no log line, and has no level to set" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    server.options.logging = false;
    // A session's call, and a 2026-07-28 one, each asking for every line.
    const session =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}}
        \\{"jsonrpc":"2.0","id":2,"method":"logging/setLevel","params":{"level":"debug"}}
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"chatty"}}
        \\
    ;
    const modern =
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"chatty","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/logLevel":"debug"}}}
        \\
    ;
    for ([_][]const u8{ session, modern }) |input| {
        var in: std.Io.Reader = .fixed(input);
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try stdio.serve(testing.allocator, io, &server, .causeless(&in), .causeless(&out.writer), .{});
        const lines = out.written();
        try expectContains(answerTo(lines, "\"id\":3,").?, "\"text\":\"done\"");
        try testing.expect(std.mem.find(u8, lines, "notifications/message") == null);
        if (answerTo(lines, "\"id\":2,")) |refused| try expectContains(refused, "\"code\":-32601");
    }
}

/// A filter that hides every name that begins with `secret`.
const Hides = struct {
    filter: parley.Server.Filter = .{ .admitFn = admit },

    fn admit(_: *parley.Server.Filter, _: *const parley.Context, _: parley.Server.List, name: []const u8) bool {
        return !std.mem.startsWith(u8, name, "secret");
    }
};

fn completeAny(_: *parley.Server.Completer, _: *Call, _: parley.types.CompleteParams) Call.Error!parley.types.Completion {
    return .{ .values = &.{"found"} };
}

fn readNothing(_: *parley.ReadHandler, _: *Call, _: []const u8) Call.Error!parley.ReadResult {
    return error.NotFound;
}

test "what the filter hides is not watched and completes nothing, over a session" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    var hides: Hides = .{};
    server.options.filter = &hides.filter;
    var completer: parley.Server.Completer = .{ .completeFn = completeAny };
    server.setCompleter(&completer);
    var reader: parley.ReadHandler = .{ .readFn = readNothing };
    // Describes the text of the template after it, which is asked about by its own.
    try server.addTemplate(io, .{ .uri_template = "{+book}/page", .name = "pages" }, &reader);
    try server.addTemplate(io, .{ .uri_template = "secret/{name}/page", .name = "secret pages" }, &reader);
    try server.addTemplate(io, .{ .uri_template = "secret-{id}://plan", .name = "plans" }, &reader);
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}}
        \\{"jsonrpc":"2.0","id":2,"method":"resources/subscribe","params":{"uri":"secret://plan"}}
        \\{"jsonrpc":"2.0","id":3,"method":"resources/subscribe","params":{"uri":"secret-1://plan"}}
        \\{"jsonrpc":"2.0","id":4,"method":"resources/subscribe","params":{"uri":"open://plan"}}
        \\{"jsonrpc":"2.0","id":5,"method":"completion/complete","params":{"ref":{"type":"ref/prompt","name":"secret"},"argument":{"name":"a","value":""}}}
        \\{"jsonrpc":"2.0","id":6,"method":"completion/complete","params":{"ref":{"type":"ref/resource","uri":"secret-{id}://plan"},"argument":{"name":"id","value":""}}}
        \\{"jsonrpc":"2.0","id":7,"method":"completion/complete","params":{"ref":{"type":"ref/prompt","name":"open"},"argument":{"name":"a","value":""}}}
        \\{"jsonrpc":"2.0","id":8,"method":"completion/complete","params":{"ref":{"type":"ref/resource","uri":"secret/{name}/page"},"argument":{"name":"name","value":""}}}
        \\{"jsonrpc":"2.0","id":9,"method":"completion/complete","params":{"ref":{"type":"ref/resource","uri":"{+book}/page"},"argument":{"name":"book","value":""}}}
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const lines = out.written();
    for ([_][2][]const u8{
        .{ "\"id\":2,", "\"code\":-32002" }, .{ "\"id\":3,", "\"code\":-32002" }, .{ "\"id\":4,", "\"result\":{}" },
        .{ "\"id\":5,", "\"code\":-32602" }, .{ "\"id\":6,", "\"code\":-32602" }, .{ "\"id\":7,", "\"found\"" },
        .{ "\"id\":8,", "\"code\":-32602" }, .{ "\"id\":9,", "\"found\"" },
    }) |case| try expectContains(answerTo(lines, case[0]).?, case[1]);
}

/// Asks the user to open two pages.
fn authorize(call: *Call) Call.Error!parley.ToolResult {
    const first = try call.elicit("first", .{ .url = .{ .message = "Sign in", .url = "https://example.com/a" } });
    const second = try call.elicit("second", .{ .url = .{ .message = "Allow it", .url = "https://example.com/b" } });
    if (first == null or second == null) return error.InputRequired;
    return .ofText("signed in");
}

test "a URL the user is asked to open is named by an elicitationId of its own" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "authorize" }, authorize);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{\"url\":{}}}}}\n");
    _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"authorize\"}}\n");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Asked = struct { id: i64, params: struct { mode: []const u8, elicitationId: []const u8, message: []const u8, url: []const u8 } };
    var asked: [2]Asked = undefined;
    for (&asked) |*one| {
        const line = try arena.allocator().dupe(u8, try readLine(&out));
        one.* = try strand.json.parseLeaky(Asked, arena.allocator(), line, .{ .ignore_unknown_fields = true });
        try testing.expectEqualStrings("url", one.params.mode);
        try testing.expect(one.params.elicitationId.len != 0);
    }
    try testing.expectEqualStrings("https://example.com/b", asked[1].params.url);
    try testing.expect(!std.mem.eql(u8, asked[0].params.elicitationId, asked[1].params.elicitationId));
    for (asked) |one| try in.write(try arena.allocator().print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"action\":\"accept\"}}}}\n", .{one.id}));
    try expectContains(try readLine(&out), "\"text\":\"signed in\"");
    in.close();
}

test "an oversized answer to the server's own request is refused under no id, and the request waits on" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    server.options.limits.message = .literal("2KiB");
    try server.addTool(io, .{ .name = "authorize" }, authorize);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{\"url\":{}}}}}\n");
    _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"authorize\"}}\n");
    // The server's requests are 1 and 2, which the client may name its own too.
    for ([_][]const u8{ "\"id\":1,", "\"id\":2," }) |id| try expectContains(try readLine(&out), id);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"action\":\"accept\",\"padding\":\"" ++ @as([3000]u8, @splat('x')) ++ "\"}}\n");
    try testing.expectStringStartsWith(try readLine(&out), "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,");
    for ([_][]const u8{ "1", "2" }) |id| {
        try in.write("{\"jsonrpc\":\"2.0\",\"id\":");
        try in.write(id);
        try in.write(",\"result\":{\"action\":\"accept\"}}\n");
    }
    try expectContains(try readLine(&out), "\"text\":\"signed in\"");
    in.close();
}

test "an answer that is none to the server's own request is a refusal of it" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "authorize" }, authorize);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{\"url\":{}}}}}\n");
    _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"authorize\"}}\n");
    for (0..2) |_| _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"action\":\"accept\"},\"error\":null}\n");
    const answer = try readLine(&out);
    try expectContains(answer, "\"id\":11");
    try expectContains(answer, "did not give the input");
    in.close();
}

test "a request waiting for its client's input is answered at the end of what the client sends" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{}}}}\n");
    _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"greet\"}}\n");
    try expectContains(try readLine(&out), "\"method\":\"elicitation/create\"");
    const asked = std.Io.Clock.awake.now(io);
    in.close();
    try expectContains(try readLine(&out), "\"id\":2,\"error\":{\"code\":-32603");
    // Nothing more: the server is done, long before `input_timeout`.
    try expect.failure(error.EndOfStream, readLine(&out));
    try testing.expect(asked.untilNow(io, .awake).toSeconds() < 60);
}

test "input the handler asks for goes to the client as the server's request, and its answer back to the handler" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{}}}}\n");
    _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n");
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"greet\"}}\n");
    const asked = try readLine(&out);
    try expectContains(asked, "\"method\":\"elicitation/create\",\"params\":{\"message\":\"Who are you?\",\"requestedSchema\":");
    const id_start = std.mem.find(u8, asked, "\"id\":").? + 5;
    const id_end = std.mem.findScalarPos(u8, asked, id_start, ',').?;
    var answer_buffer: [256]u8 = undefined;
    const answer = try std.mem.print(&answer_buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"action\":\"accept\",\"content\":{{\"name\":\"ada\"}}}}}}\n", .{asked[id_start..id_end]});
    try in.write(answer);
    const done = try readLine(&out);
    try expectContains(done, "\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"name\\\":\\\"ada\\\"}\"}]}");
    in.close();
}

test "a session keeps a handler's state for as long as its client takes to answer, and takes none from the client" {
    const io = testing.io;
    // State given to a client is of no use to it from the start.
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "legacy", .version = "0" }, .validator = null, .request_state = .{ .ttl = .zero } });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "remembers" }, remembers);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{}}}}\n");
    _ = try readLine(&out);
    try in.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n");
    // A later revision's members, which mean nothing in a session.
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"remembers\",\"requestState\":\"theirs\",\"inputResponses\":{\"go\":{\"action\":\"accept\",\"content\":{}}}}}\n");
    const asked = try readLine(&out);
    try expectContains(asked, "\"method\":\"elicitation/create\"");
    const id_start = std.mem.find(u8, asked, "\"id\":").? + 5;
    const id_end = std.mem.findScalarPos(u8, asked, id_start, ',').?;
    var answer_buffer: [256]u8 = undefined;
    try in.write(try std.mem.print(&answer_buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"action\":\"accept\",\"content\":{{}}}}}}\n", .{asked[id_start..id_end]}));
    try expectContains(try readLine(&out), "\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"kept\"}]}");
    in.close();
}

/// Keeps state for another round for ever, asking nothing.
fn restless(call: *Call) Call.Error!parley.ToolResult {
    try call.setState("again");
    return error.InputRequired;
}

test "a session's request that only ever runs again fails past the rounds allowed, the most there can be among them" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "restless" }, restless);
    for ([_]u8{ 0, 3, std.math.maxInt(u8) }) |allowed| {
        var session: parley.compat.Session = .init(testing.allocator, &server, .{ .max_rounds = allowed });
        defer session.deinit();
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        _ = try session.handle(io, a, .{ .id = .{ .integer = 1 }, .method = "initialize", .params = "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{}}" }, .none);
        const reply = try session.handle(io, a, .{ .id = .{ .integer = 2 }, .method = "tools/call", .params = "{\"name\":\"restless\"}" }, .none);
        try testing.expectEqualStrings("the handler asked for input more rounds than the server allows", reply.failure.message);
    }
}
