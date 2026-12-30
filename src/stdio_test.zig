//! The stdio transport: a line a message, answers whatever order requests
//! finish in, refusals that name the request they refuse, cancellation, and
//! a long request that holds up nothing behind it.
const std = @import("std");
const shakedown = @import("shakedown");
const aegis = @import("aegis");
const parley = @import("parley.zig");
const validation = @import("parley.validation");
const stdio = @import("stdio.zig");
const Pipe = @import("Pipe.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Call = parley.Call;

const meta =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}
;

fn echo(_: *Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

/// Sleeps until canceled.
fn slow(call: *Call) Call.Error!parley.ToolResult {
    call.io.sleep(.fromSeconds(60), .awake) catch return error.Canceled;
    return .ofText("woke");
}

/// A text larger than the limit the test sets.
const large_text: [8192]u8 = @splat('x');

fn large(_: *Call) error{}![]const u8 {
    return &large_text;
}

fn newServer(io: std.Io) !parley.Server {
    var s = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "stdio", .version = "0" }, .validator = &validation.json_schema });
    errdefer s.deinit(io);
    try s.addTool(io, .{ .name = "echo" }, echo);
    try s.addTool(io, .{ .name = "slow" }, slow);
    try s.addTool(io, .{ .name = "large" }, large);
    return s;
}

/// Runs `body` in the simulation, over as many orders as there are seeds.
fn simulated(comptime body: anytype) !void {
    for (0..32) |seed| {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null, .seed = seed });
        defer sim.deinit();
        errdefer std.debug.print("seed {d}\n", .{seed});
        const outcome = sim.run(body, .{sim.io()});
        if (outcome == .failed) return outcome.failed;
        try testing.expect(outcome == .finished);
    }
}

/// The answer to the request with id `id` among `lines`.
fn answerTo(lines: []const u8, id: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, lines, '\n');
    while (it.next()) |line| {
        if (std.mem.find(u8, line, id) != null) return line;
    }
    return null;
}

test "a line a message: answers, refusals naming their request, blank lines passed over, the end of input the end" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    const input =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"one\"}," ++ meta ++ "}}\r\n" ++
        "\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":\"two\",\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n" ++
        "not json\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"nope\",\"params\":{" ++ meta ++ "}}\n" ++
        "{\"jsonrpc\":\"1.0\",\"id\":4,\"method\":\"tools/list\"}\n" ++
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":99}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}";
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const lines = out.written();
    try expect.equal(@as(usize, 6), std.mem.count(u8, lines, "\n"));
    try testing.expect(std.mem.find(u8, answerTo(lines, "\"id\":1,").?, "\"text\":\"one\"") != null);
    try testing.expect(std.mem.find(u8, answerTo(lines, "\"id\":\"two\"").?, "\"tools\":[") != null);
    try testing.expect(answerTo(lines, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700") != null);
    try testing.expect(std.mem.find(u8, answerTo(lines, "\"id\":3,").?, "-32601") != null);
    try testing.expect(std.mem.find(u8, answerTo(lines, "\"id\":4,").?, "-32600") != null);
    try testing.expect(answerTo(lines, "\"id\":5,") != null);
}

test "a line past the limit is refused and the next one read" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    server.options.limits.message = .literal("1KiB");
    const input = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{\"padding\":\"" ++ @as([1100]u8, @splat('x')) ++ "\"}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n";
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const lines = out.written();
    try testing.expect(std.mem.find(u8, lines, "longer than the server reads") != null);
    try testing.expect(std.mem.find(u8, answerTo(lines, "\"id\":2,").?, "\"tools\":[") != null);
}

test "an oversized request is answered under its id" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    server.options.limits.message = .literal("1KiB");
    const padding = "\"params\":{\"id\":99,\"padding\":\"" ++ @as([1100]u8, @splat('x')) ++ "\"}";
    // Before its params or after them, a number or a string; an id no
    // request has, one longer than is kept, and none at all.
    const cases = [_]struct { sent: []const u8, id: []const u8 }{
        .{ .sent = "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/list\"," ++ padding ++ "}", .id = "7" },
        .{ .sent = "{\"jsonrpc\":\"2.0\",\"method\":\"tools/list\"," ++ padding ++ ",\"id\":\"the \\\"long\\\" one\"}", .id = "\"the \\\"long\\\" one\"" },
        .{ .sent = "{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"tools/list\"," ++ padding ++ "}", .id = "null" },
        .{ .sent = "{\"jsonrpc\":\"2.0\",\"id\":\"" ++ @as([200]u8, @splat('i')) ++ "\",\"method\":\"tools/list\"," ++ padding ++ "}", .id = "null" },
        .{ .sent = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"," ++ padding ++ "}", .id = "null" },
    };
    for (cases) |case| {
        const input = try std.mem.concat(testing.allocator, u8, &.{ case.sent, "\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n" });
        defer testing.allocator.free(input);
        // A stream that holds less than the line, and one that holds it all.
        for ([_]usize{ 64, 4096 }) |held| {
            const buffer = try testing.allocator.alloc(u8, held);
            defer testing.allocator.free(buffer);
            var whole: std.Io.Reader = .fixed(input);
            var in = whole.limited(.unlimited, buffer);
            var out: std.Io.Writer.Allocating = .init(testing.allocator);
            defer out.deinit();
            try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in.interface), .causeless(&out.writer), .{});
            var expected: [256]u8 = undefined;
            const refusal = try std.mem.print(&expected, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32600,", .{case.id});
            var lines = std.mem.splitScalar(u8, out.written(), '\n');
            try testing.expectStringStartsWith(lines.next().?, refusal);
            try testing.expect(answerTo(out.written(), "\"id\":2,") != null);
        }
    }
}

test "a refusal names the request's own id, a string as a number" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    const input =
        \\{"jsonrpc":"1.0","id":"the first request","method":"ping"}
        \\{"jsonrpc":"2.0","id":"the second request","method":"ping"}
        \\
    ;
    var in: std.Io.Reader = .fixed(input);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    // No request is admitted: the second is refused as busy.
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{ .max_in_flight = 0 });
    var lines = std.mem.splitScalar(u8, out.written(), '\n');
    try testing.expectStringStartsWith(lines.next().?, "{\"jsonrpc\":\"2.0\",\"id\":\"the first request\",\"error\":{\"code\":-32600,");
    try testing.expectStringStartsWith(lines.next().?, "{\"jsonrpc\":\"2.0\",\"id\":\"the second request\",\"error\":{\"code\":-32603,");
}

test "an answer past the limit is refused, not written" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    const request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}";
    server.options.limits.message = .fromRaw(request.len);
    var in: std.Io.Reader = .fixed(request ++ "\n");
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const answer = answerTo(out.written(), "\"id\":1,").?;
    try testing.expect(std.mem.find(u8, answer, "-32603") != null);
    try testing.expect(std.mem.find(u8, answer, "message limit") != null);
    try testing.expect(std.mem.find(u8, answer, "\"tools\"") == null);
}

test "a tool's answer past the limit is refused, and nothing of it is written" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    server.options.limits.message = .literal("4KiB");
    const request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"large\"," ++ meta ++ "}}";
    var in: std.Io.Reader = .fixed(request ++ "\n");
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const answer = answerTo(out.written(), "\"id\":1,").?;
    try testing.expect(std.mem.find(u8, answer, "message limit") != null);
    try testing.expect(std.mem.find(u8, out.written(), "xxxx") == null);
}

/// Structured content laid out over lines, as a file or another program
/// gives it.
fn pretty(_: *parley.ToolHandler, _: *Call, _: ?[]const u8) Call.Error!parley.ToolResult {
    return .{ .text = "3", .structured = .{ .bytes = "{\n  \"count\": 3\r\n}" } };
}

test "structured content laid out over lines is one line of the answer" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    var handler: parley.ToolHandler = .{ .callFn = pretty };
    try server.addDynamicTool(io, .{ .name = "pretty", .input_schema = "{\"type\":\"object\"}" }, &handler);
    var in: std.Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"pretty\"," ++ meta ++ "}}\n");
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, io, &server, .causeless(&in), .causeless(&out.writer), .{});
    try expect.equal(@as(usize, 1), std.mem.count(u8, out.written(), "\n"));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const answer = try parley.wire.decode(arena.allocator(), std.mem.trimEnd(u8, out.written(), "\n"), .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
    try testing.expect(std.mem.find(u8, answer.result.result, "\"structuredContent\":{   \"count\": 3  }") != null);
}

fn serveTask(io: std.Io, server: *parley.Server, in: *Pipe, out: *Pipe) void {
    // the test reads what was written; how the serving ended is not what it checks
    stdio.serve(testing.allocator, io, server, .causeless(&in.reader), .causeless(&out.writer), .{}) catch {};
    out.close();
}

fn readLine(p: *Pipe) ![]const u8 {
    return (try p.reader.takeDelimiter('\n')) orelse error.EndOfStream;
}

test "a long request holds up nothing behind it, and is canceled without an answer" {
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

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"slow\"," ++ meta ++ "}}\n");
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"fast\"}," ++ meta ++ "}}\n");
    const fast = try readLine(&out);
    try testing.expect(std.mem.find(u8, fast, "\"id\":2,") != null);
    try in.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1,\"reason\":\"enough\"}}\n");
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n");
    const next = try readLine(&out);
    try testing.expect(std.mem.find(u8, next, "\"id\":3,") != null);
    in.close();
    // The end of input: the server returns, having written nothing for 1.
    if (out.reader.takeDelimiter('\n')) |line| {
        try testing.expect(line == null);
    } else |err| return err;
}

test "a stream ends by its client's cancellation, and by the end of input, unanswered" {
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

    const listen = "\"method\":\"subscriptions/listen\",\"params\":{\"notifications\":{\"toolsListChanged\":true}," ++ meta ++ "}}\n";
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":\"one\"," ++ listen);
    try testing.expect(std.mem.find(u8, try readLine(&out), "subscriptions/acknowledged") != null);
    try in.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":\"one\"}}\n");
    // Input is read in order: once the next request is answered, the
    // cancellation has been read, whichever task the change below runs on.
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n");
    try testing.expect(std.mem.find(u8, try readLine(&out), "\"id\":2,") != null);
    // Ended: a change goes to no stream, and the next answer is the next request's.
    try server.addTool(io, .{ .name = "another" }, echo);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n");
    try testing.expect(std.mem.find(u8, try readLine(&out), "\"id\":3,") != null);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":\"two\"," ++ listen);
    try testing.expect(std.mem.find(u8, try readLine(&out), "subscriptions/acknowledged") != null);
    in.close();
    // The end of input ends the second: the server returns, having answered neither.
    if (out.reader.takeDelimiter('\n')) |line| {
        try testing.expect(line == null);
    } else |err| return err;
}

fn hideSecret(_: *parley.Server.Filter, _: *const parley.Context, _: parley.Server.List, name: []const u8) bool {
    return !std.mem.startsWith(u8, name, "secret:");
}

fn readNothing(_: *parley.ReadHandler, _: *Call, _: []const u8) Call.Error!parley.ReadResult {
    return error.NotFound;
}

test "a stream watches the resources its filter lets it read, and hears of no other" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    var filter: parley.Server.Filter = .{ .admitFn = hideSecret };
    server.options.filter = &filter;
    var reader: parley.ReadHandler = .{ .readFn = readNothing };
    try server.addResource(io, .{ .uri = "secret://plan", .name = "secret" }, &reader);
    try server.addResource(io, .{ .uri = "open://plan", .name = "open" }, &reader);
    var in_storage: [4096]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [4096]u8 = undefined;
    var out_read: [4096]u8 = undefined;
    var out_write: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_read, &out_write);
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);

    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"subscriptions/listen\",\"params\":{\"notifications\":{\"resourceSubscriptions\":[\"secret://plan\",\"open://plan\"]}," ++ meta ++ "}}\n");
    try testing.expect(std.mem.find(u8, try readLine(&out), "\"resourceSubscriptions\":[\"open://plan\"]") != null);
    server.resourceUpdated(io, "secret://plan");
    server.resourceUpdated(io, "open://plan");
    const updated = try readLine(&out);
    try testing.expect(std.mem.find(u8, updated, "notifications/resources/updated") != null);
    try testing.expect(std.mem.find(u8, updated, "open://plan") != null);
    in.close();
}

test "a message past strand's defaults, within the message limit, is read and answered" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    server.options.limits.message = .literal("48MiB");
    const text = try testing.allocator.alloc(u8, 20 << 20);
    defer testing.allocator.free(text);
    @memset(text, 'x');
    var input: std.Io.Writer.Allocating = .init(testing.allocator);
    defer input.deinit();
    try input.writer.print("{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{{\"name\":\"echo\",\"arguments\":{{\"text\":\"{s}\"}},{s}}}}}\n", .{ text, meta });
    var in: std.Io.Reader = .fixed(input.written());
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, testing.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    const answer = answerTo(out.written(), "\"id\":1,").?;
    try testing.expect(std.mem.find(u8, answer, "\"isError\"") == null);
    try testing.expect(std.mem.find(u8, answer, text) != null);
}

/// An `Io` with no task to spare: every request is answered on the task
/// that reads it.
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

/// Says it started, then sleeps until canceled.
const Stall = struct {
    var started: std.atomic.Value(bool) = .init(false);

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        started.store(true, .release);
        call.io.sleep(.fromSeconds(60), .awake) catch return error.Canceled;
        return .ofText("woke");
    }
};

/// Waits (a while at most) until `flag` is set.
fn until(flag: *std.atomic.Value(bool)) !void {
    var waited: u32 = 0;
    while (!flag.load(.acquire) and waited < 1000) : (waited += 1) try testing.io.sleep(.fromMilliseconds(10), .awake);
    try testing.expect(flag.load(.acquire));
}

fn serveOn(io: std.Io, server: *parley.Server, in: *std.Io.Reader, out: *std.Io.Writer) stdio.ServeError!void {
    return stdio.serve(testing.allocator, io, server, .causeless(in), .causeless(out), .{});
}

test "a message there is no memory to take is freed: a request of either era, a session's first and a batch" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    // Every message on this task: what fails is the same each time.
    var serial: Serial = .init(testing.io, 0);
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}
        \\{"jsonrpc":"2.0","id":2,"method":"ping"}
        \\{"jsonrpc":"2.0","id":5,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"a\nb","version":"1"},"io.modelcontextprotocol/clientCapabilities":{}}}}
        \\[{"jsonrpc":"2.0","id":3,"method":"ping"},{"jsonrpc":"1.0","id":4,"method":"ping"}]
        \\
    ;
    var allowed: usize = 0;
    while (true) : (allowed += 1) {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = allowed });
        var in: std.Io.Reader = .fixed(input);
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        stdio.serve(failing.allocator(), serial.io(), &server, .causeless(&in), .causeless(&out.writer), .{}) catch |err| try expect.equal(error.OutOfMemory, err);
        try expect.equal(failing.allocated_bytes, failing.freed_bytes);
        if (!failing.has_induced_failure) break;
    }
}

test "a request answered on serve's own task, canceled there, ends serve Canceled, unanswered" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    try server.addTool(testing.io, .{ .name = "stall" }, Stall.handle);
    Stall.started.store(false, .release);
    var serial: Serial = .init(testing.io, 0);
    var in: std.Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"stall\"," ++ meta ++ "}}\n");
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var serving = try testing.io.concurrent(serveOn, .{ serial.io(), &server, &in, &out.writer });
    try until(&Stall.started);
    // Where the cancel was taken for the request's own and spent there,
    // serve read on to the end of its input and returned as if done.
    try expect.failure(error.Canceled, serving.cancel(testing.io));
    try testing.expectEqualStrings("", out.written());
}

/// Messages a line each into `written`; `keepAliveFn` holds the stream
/// until `let_go`, so another message waits for its turn.
const Holding = struct {
    out: parley.Peer.Out = .{ .beginFn = begin, .endFn = end, .keepAliveFn = hold },
    written: std.Io.Writer.Allocating,
    holding: std.atomic.Value(bool) = .init(false),
    let_go: std.Io.Event = .unset,

    fn begin(o: *parley.Peer.Out) parley.Peer.Out.Error!aegis.io.WriteEnd {
        const h: *Holding = @alignCast(@fieldParentPtr("out", o));
        return .causeless(&h.written.writer);
    }

    fn end(o: *parley.Peer.Out) parley.Peer.Out.Error!void {
        const h: *Holding = @alignCast(@fieldParentPtr("out", o));
        h.written.writer.writeByte('\n') catch return error.WriteFailed;
    }

    fn hold(o: *parley.Peer.Out) parley.Peer.Out.Error!void {
        const h: *Holding = @alignCast(@fieldParentPtr("out", o));
        h.holding.store(true, .release);
        h.let_go.waitUncancelable(testing.io);
        h.holding.store(false, .release);
    }
};

fn keepAlive(conn: *stdio.Connection, io: std.Io) error{ WriteFailed, Canceled }!void {
    return conn.keepAlive(io);
}

fn take(conn: *stdio.Connection, io: std.Io, bytes: []u8) stdio.Connection.TakeError!void {
    return conn.take(io, bytes);
}

/// Takes `message` on a task of its own while another holds the stream,
/// cancels it, and returns what the take returned.
fn takeWhileHeld(conn: *stdio.Connection, io: std.Io, holding: *Holding, message: []const u8) stdio.Connection.TakeError!void {
    holding.let_go.reset();
    var keeping = try testing.io.concurrent(keepAlive, .{ conn, io });
    defer {
        holding.let_go.set(testing.io);
        // the holder only holds; how it ends is not what the test checks
        keeping.await(testing.io) catch {};
    }
    var waited: u32 = 0;
    while (!holding.holding.load(.acquire) and waited < 1000) : (waited += 1) try testing.io.sleep(.fromMilliseconds(1), .awake);
    var taking = try testing.io.concurrent(take, .{ conn, io, try testing.allocator.dupe(u8, message) });
    return taking.cancel(testing.io);
}

test "an answer canceled while it waits for its turn on the stream returns Canceled: a request's, and a batch's" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    var serial: Serial = .init(testing.io, 0);
    var holding: Holding = .{ .written = .init(testing.allocator) };
    defer holding.written.deinit();
    var conn: stdio.Connection = .init(testing.allocator, &server, &holding.out, .{});
    defer conn.deinit(serial.io());
    // A request answered on the task that takes it: its answer waits for
    // the stream, and the cancel lands there. Where it was dropped, the
    // take returned as if answered.
    try expect.failure(error.Canceled, takeWhileHeld(&conn, serial.io(), &holding, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}"));
    // A batch's array, written once its last request is answered.
    try conn.take(serial.io(), try testing.allocator.dupe(u8, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"1\"}}}"));
    try expect.failure(error.Canceled, takeWhileHeld(&conn, serial.io(), &holding, "[{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\"}]"));
    // Neither went out; the handshake's answer did.
    try expect.equal(@as(usize, 1), std.mem.count(u8, holding.written.written(), "\n"));
    try testing.expect(answerTo(holding.written.written(), "\"id\":2,") != null);
}

/// Cancels the first streaming write to a file: what a cancel of the task
/// writing stdout does to its `File.Writer`, which says `WriteFailed` and
/// keeps `Canceled` in its `err`.
const cancel_first_write = [_]shakedown.IoPlan.Entry{
    .{ .at = .{ .nth = .{ .call = .file_write_streaming, .n = 1 } }, .fault = .cancel },
};

test "an answer on serve's own task whose flush is canceled ends serve Canceled" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(testing.io, "out", .{});
    defer file.close(testing.io);
    // No task to spare: the answer is written on serve's task.
    var serial: Serial = .init(testing.io, 0);
    const fio = try shakedown.FaultIo.init(testing.allocator, serial.io(), .{ .plan = &cancel_first_write });
    defer fio.deinit();
    var in: std.Io.Reader = .fixed(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n",
    );
    var buffer: [256]u8 = undefined;
    var out = file.writerStreaming(fio.io(), &buffer);
    // Where the end could not say why the write failed, the stream was
    // taken for broken, the cancel spent, and serve read on to its end.
    try expect.failure(error.Canceled, stdio.serve(testing.allocator, fio.io(), &server, .causeless(&in), .fromFile(&out), .{}));
    try expect.equal(@as(usize, 1), fio.fired().len);
}

test "a channel's write canceled returns Canceled, not Closed" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(testing.io, "in", .{});
    defer file.close(testing.io);
    const fio = try shakedown.FaultIo.init(testing.allocator, testing.io, .{ .plan = &cancel_first_write });
    defer fio.deinit();
    var from_server: std.Io.Reader = .fixed("");
    var buffer: [256]u8 = undefined;
    var to_server = file.writerStreaming(fio.io(), &buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&from_server), .fromFile(&to_server));
    var client: parley.Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(testing.io);
    // Where the end could not say why, a canceled write was the server's
    // input gone.
    try expect.failure(error.Canceled, channel.transport().notify(testing.io, &client, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", .none));
    try expect.equal(@as(usize, 1), fio.fired().len);
}

/// Reports progress before it answers: a stream that cannot take the
/// report is gone, and the handler returns what the report said.
fn reporting(call: *Call) Call.Error!parley.ToolResult {
    try call.progress(1, null, null);
    return .ofText("reported");
}

/// Logs a message longer than the pipe it goes to, and says when it is done.
const Wordy = struct {
    var left: std.atomic.Value(bool) = .init(false);
    const text: [4096]u8 = @splat('w');

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        defer left.store(true, .release);
        try call.log(.info, null, @as([]const u8, &text));
        return .ofText("logged");
    }
};

/// The next line in the pipe, however long, on `arena`.
fn nextLine(pipe: *Pipe, arena: std.mem.Allocator) ![]const u8 {
    var line: std.Io.Writer.Allocating = .init(arena);
    _ = try pipe.reader.streamDelimiter(&line.writer, '\n');
    pipe.reader.toss(1);
    return line.written();
}

fn serveOver(io: std.Io, server: *parley.Server, in: *Pipe, out: *Pipe) stdio.ServeError!void {
    defer out.close();
    return stdio.serve(testing.allocator, io, server, in.readEnd(), out.writeEnd(), .{});
}

test "a request canceled partway through its message: the client reads the message whole, and the next answer after it" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "wordy" }, Wordy.handle);
    Wordy.left.store(false, .release);
    var storage: [2][1024]u8 = undefined;
    var buffers: [3][1024]u8 = undefined;
    var in: Pipe = .init(io, &storage[0], &buffers[0], &.{});
    var out: Pipe = .init(io, storage[1][0..64], buffers[1][0..64], buffers[2][0..64]);
    var serving = try io.concurrent(serveOver, .{ io, &server, &in, &out });
    defer if (serving.cancel(io)) |_| {} else |_| {};
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"wordy\",\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{},\"io.modelcontextprotocol/logLevel\":\"info\"}}}\n");
    // The message is partway out, the pipe full.
    _ = try out.reader.peekByte();
    try in.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}\n");
    try until(&Wordy.left);
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const logged = try nextLine(&out, arena.allocator());
    try testing.expect(std.mem.startsWith(u8, logged, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\""));
    try testing.expect(std.mem.endsWith(u8, logged, "ww\"}}"));
    try testing.expect(std.mem.startsWith(u8, try nextLine(&out, arena.allocator()), "{\"jsonrpc\":\"2.0\",\"id\":2,"));
    in.close();
    try serving.await(io);
}

/// Says it ran.
const Ran = struct {
    var ran: std.atomic.Value(bool) = .init(false);

    fn handle(_: *Call) Call.Error!parley.ToolResult {
        ran.store(true, .release);
        return .ofText("ran");
    }
};

test "a handler with nothing to answer, its stream gone, does not end serve" {
    var server = try newServer(testing.io);
    defer server.deinit(testing.io);
    try server.addTool(testing.io, .{ .name = "reporting" }, reporting);
    try server.addTool(testing.io, .{ .name = "ran" }, Ran.handle);
    Ran.ran.store(false, .release);
    // No task to spare: each request is answered on serve's task.
    var serial: Serial = .init(testing.io, 0);
    const with_token =
        \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"progressToken":1}
    ;
    var in: std.Io.Reader = .fixed(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"reporting\"," ++ with_token ++ "}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"ran\"," ++ meta ++ "}}\n",
    );
    var out: std.Io.Writer = .failing;
    // Where the handler said its stream was gone with `Canceled`, serve
    // took it for its own task's cancel and returned at the first request.
    try stdio.serve(testing.allocator, serial.io(), &server, .causeless(&in), .causeless(&out), .{});
    try testing.expect(Ran.ran.load(.acquire));
}

/// Asks for more than the stream back holds, beside a request that takes a
/// minute, and reads nothing.
fn serveUnread(io: std.Io) !void {
    var server = try newServer(io);
    defer server.deinit(io);
    var in: std.Io.Reader = .fixed(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"large\"," ++ meta ++ "}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"slow\"," ++ meta ++ "}}\n",
    );
    var storage: [64]u8 = undefined;
    var out: Pipe = .init(io, &storage, &.{}, &.{});
    const start = std.Io.Clock.awake.now(io);
    try stdio.serve(testing.allocator, io, &server, .causeless(&in), out.writeEnd(), .{ .last_writes = .fromSeconds(10) });
    const took = @divFloor(std.Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, std.time.ns_per_s);
    try testing.expect(took >= 10 and took <= 20);
}

test "a client that ends its input and reads nothing does not hold serve" {
    try simulated(serveUnread);
}

/// Asks for what takes a minute, ends its input, and reads what comes.
fn serveLast(io: std.Io) !void {
    var server = try newServer(io);
    defer server.deinit(io);
    var in: std.Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"slow\"," ++ meta ++ "}}\n");
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try stdio.serve(testing.allocator, io, &server, .causeless(&in), .causeless(&out.writer), .{ .last_writes = .fromSeconds(1) });
    try testing.expect(std.mem.find(u8, answerTo(out.written(), "\"id\":1,").?, "woke") != null);
}

test "a request still answered when the input ends takes as long as it does" {
    try simulated(serveLast);
}

test "a client that does not read what the server refuses does not hold up its reading" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "ran" }, Ran.handle);
    Ran.ran.store(false, .release);
    var in_storage: [256]u8 = undefined;
    var in_buffer: [4096]u8 = undefined;
    var in: Pipe = .init(io, &in_storage, &in_buffer, &.{});
    var out_storage: [64]u8 = undefined;
    var out_buffer: [4096]u8 = undefined;
    var out: Pipe = .init(io, &out_storage, &out_buffer, &.{});
    var task = try io.concurrent(serveTask, .{ io, &server, &in, &out });
    defer task.cancel(io);
    // Many times what the stream back holds.
    for (0..40) |_| try in.write("not json\n");
    try in.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"ran\"," ++ meta ++ "}}\n");
    try until(&Ran.ran);
    // Each is there once it is read, before the answer written after them.
    for (0..40) |_| try testing.expect(std.mem.find(u8, try readLine(&out), "-32700") != null);
    try testing.expect(std.mem.find(u8, try readLine(&out), "\"id\":1,") != null);
    in.close();
}
