//! The tasks extension in process: a call that runs as a task, polled to
//! its end; input given to a task, all at once or a key at a time; a task
//! cancelled while it runs; failures and tool errors; and what a client
//! that did not declare the extension gets.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const parley = @import("parley.zig");
const subscriptions = @import("subscriptions.zig");
const validation = @import("parley.validation");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Server = parley.Server;
const Call = parley.Call;
const Io = std.Io;

const with_tasks =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{}},"extensions":{"io.modelcontextprotocol/tasks":{}}}}
;
const without_tasks =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{}}}}
;

/// Runs as a task, then waits `seconds` (cancelable) and answers.
fn slow(call: *Call, args: struct { seconds: f64 = 0 }) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    const ns: i96 = @intFromFloat(args.seconds * std.time.ns_per_s); // safe: the tests give small, finite spans
    call.io.sleep(.fromNanoseconds(ns), .awake) catch return error.Canceled;
    return .ofText("slept");
}

/// Runs as a task and asks for a confirmation.
fn confirm(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    const answer = try call.elicit("confirm", .{ .form = .{
        .message = "Delete it?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"confirm\":{\"type\":\"boolean\"}}}" },
    } }) orelse return error.InputRequired;
    return .ofText(try call.arena.print("confirmed {s}", .{answer.content.?.bytes}));
}

/// Runs as a task and keeps state for a next round for ever, asking nothing.
fn restless(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    try call.setState("again");
    return error.InputRequired;
}

test "a task that only ever runs again fails past the rounds allowed, the most there can be among them" {
    const io = testing.io;
    for ([_]u8{ 0, 3, std.math.maxInt(u8) }) |allowed| {
        var s = try newServer(io);
        defer s.deinit(io);
        s.options.limits.quiet_rounds = allowed;
        try s.addTool(io, .{ .name = "restless", .task = .required }, restless);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const id = try field(a, try ask(&s, a, "tools/call", "\"name\":\"restless\",\"arguments\":{}", true), "taskId");
        const ended = try poll(&s, a, id, "failed");
        try testing.expect(std.mem.find(u8, ended, "the handler kept asking for nothing") != null);
    }
}

/// Runs as a task and asks for two values at once.
fn two(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    const form: parley.types.Elicit = .{ .form = .{ .message = "A value", .requested_schema = .{ .bytes = "{\"type\":\"object\"}" } } };
    const a = try call.elicit("a", form);
    const b = try call.elicit("b", form);
    if (a == null or b == null) return error.InputRequired;
    return .ofText("both");
}

/// Asks for a name in the call's own rounds, then runs as a task.
fn nameThenTask(call: *Call) Call.Error!parley.ToolResult {
    const answer = try call.elicit("name", .{ .form = .{ .message = "Name?", .requested_schema = .{ .bytes = "{\"type\":\"object\"}" } } }) orelse return error.InputRequired;
    _ = try call.runAsTask();
    return .ofText(try call.arena.print("hello {s}", .{answer.content.?.bytes}));
}

fn toolError(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    return .failure("the job failed");
}

fn protocolError(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    return error.HandlerFailed;
}

/// Answers a task with text no JSON message can hold.
fn notUtf8(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    return .ofText("caf\xe9");
}

/// Answers a task with more than the server's message limit.
fn tooLong(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    const text = try call.arena.alloc(u8, 8192);
    @memset(text, 'x');
    return .ofText(text);
}

test "a task whose answer cannot be written fails, saying why" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    s.options.limits.message = .literal("4KiB");
    try s.addTool(testing.io, .{ .name = "not_utf8", .task = .optional }, notUtf8);
    try s.addTool(testing.io, .{ .name = "too_long", .task = .optional }, tooLong);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{ .{ "not_utf8", "not UTF-8" }, .{ "too_long", "message limit" } }) |case| {
        const created = try ask(&s, a, "tools/call", try a.print("\"name\":\"{s}\"", .{case[0]}), true);
        const ended = try poll(&s, a, try field(a, created, "taskId"), "failed");
        try testing.expectEqualStrings("failed", try field(a, ended, "status"));
        try testing.expect(std.mem.find(u8, ended, case[1]) != null);
    }
}

fn newServer(io: Io) !Server {
    var s = try Server.init(testing.allocator, io, .{ .info = .{ .name = "tasks", .version = "1" }, .validator = &validation.json_schema, .tasks = .{ .poll_interval = .fromMilliseconds(10) } });
    errdefer s.deinit(io);
    try s.addTool(io, .{ .name = "slow", .task = .optional }, slow);
    try s.addTool(io, .{ .name = "confirm", .task = .required }, confirm);
    try s.addTool(io, .{ .name = "two", .task = .required }, two);
    try s.addTool(io, .{ .name = "name_then_task", .task = .required }, nameThenTask);
    try s.addTool(io, .{ .name = "tool_error", .task = .optional }, toolError);
    try s.addTool(io, .{ .name = "protocol_error", .task = .optional }, protocolError);
    return s;
}

/// The result of `method` with `params` (members, `_meta` added), or the
/// error's code as `error:<code>`.
fn ask(s: *Server, arena: std.mem.Allocator, method: []const u8, params: []const u8, declared: bool) ![]const u8 {
    return askOn(s, testing.io, arena, method, params, declared);
}

/// `ask` on `io`: the Io the request, and any round it starts, runs on.
fn askOn(s: *Server, io: std.Io, arena: std.mem.Allocator, method: []const u8, params: []const u8, declared: bool) ![]const u8 {
    const m = if (declared) with_tasks else without_tasks;
    const sep: []const u8 = if (params.len == 0) "" else ",";
    const message = try arena.print("{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"{s}\",\"params\":{{{s}{s}{s}}}}}", .{ method, params, sep, m });
    const request = (try parley.wire.decode(arena, message, .{ .limits = parley.wire.limitsFor(parley.wire.default_message) })).request;
    const reply = try s.serve(io, arena, request, null, .none);
    return switch (reply) {
        .result => |r| try r.whole(arena),
        .input_required => |ir| try s.inputRequiredJson(arena, ir),
        .failure => |f| try arena.print("error:{d}", .{@backingInt(f.code)}),
    };
}

fn field(arena: std.mem.Allocator, json: []const u8, name: []const u8) ![]const u8 {
    var members: strand.json.Members = undefined;
    members.init(json, .{});
    while (try members.next()) |m| if (m.is(name)) {
        if (m.value[0] == '"') return try strand.json.parseLeaky([]const u8, arena, m.value, .{});
        return m.value;
    };
    return error.NoSuchField;
}

/// Polls the task until its status is `want` or an end.
fn poll(s: *Server, arena: std.mem.Allocator, id: []const u8, want: []const u8) ![]const u8 {
    const params = try arena.print("\"taskId\":\"{s}\"", .{id});
    for (0..500) |_| {
        const got = try ask(s, arena, "tasks/get", params, true);
        const status = try field(arena, got, "status");
        if (std.mem.eql(u8, status, want) or std.mem.eql(u8, status, "completed") or std.mem.eql(u8, status, "failed") or std.mem.eql(u8, status, "cancelled")) return got;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.NeverGotThere;
}

test "a call runs as a task the client polls to its result" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const created = try ask(&s, a, "tools/call", "\"name\":\"slow\",\"arguments\":{\"seconds\":0.05}", true);
    try testing.expectEqualStrings("task", try field(a, created, "resultType"));
    const id = try field(a, created, "taskId");
    try expect.equal(32, id.len);
    _ = try field(a, created, "createdAt");
    try testing.expectEqualStrings("10", try field(a, created, "pollIntervalMs"));
    const done = try poll(&s, a, id, "completed");
    try testing.expectEqualStrings("complete", try field(a, done, "resultType"));
    try testing.expectEqualStrings("completed", try field(a, done, "status"));
    const result = try field(a, done, "result");
    try testing.expect(std.mem.find(u8, result, "\"text\":\"slept\"") != null);
    try testing.expect(std.mem.find(u8, result, "_meta") == null);
}

test "removing a tool a task's round still runs returns once the round has ended" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const created = try ask(&s, a, "tools/call", "\"name\":\"slow\",\"arguments\":{\"seconds\":0.1}", true);
    const id = try field(a, created, "taskId");
    // The round holds the tool: the remove waits for it, and its handler has
    // answered by the time the remove returns.
    try testing.expect(try s.removeTool(testing.io, "slow", null));
    const after = try ask(&s, a, "tasks/get", try a.print("\"taskId\":\"{s}\"", .{id}), true);
    try testing.expectEqualStrings("completed", try field(a, after, "status"));
}

test "a client that did not declare the extension: answered as asked, or -32021" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sync = try ask(&s, a, "tools/call", "\"name\":\"slow\",\"arguments\":{}", false);
    try testing.expectEqualStrings("complete", try field(a, sync, "resultType"));
    try testing.expectEqualStrings("error:-32021", try ask(&s, a, "tools/call", "\"name\":\"confirm\",\"arguments\":{}", false));
    try testing.expectEqualStrings("error:-32021", try ask(&s, a, "tasks/get", "\"taskId\":\"x\"", false));
    try testing.expectEqualStrings("error:-32602", try ask(&s, a, "tasks/get", "\"taskId\":\"nonexistent\"", true));
    try testing.expectEqualStrings("error:-32602", try ask(&s, a, "tasks/cancel", "\"taskId\":\"nonexistent\"", true));
    try testing.expectEqualStrings("error:-32601", try ask(&s, a, "tasks/list", "", true));
    const discovered = try ask(&s, a, "server/discover", "", true);
    try testing.expect(std.mem.find(u8, discovered, "\"extensions\":{\"io.modelcontextprotocol/tasks\":{}}") != null);
}

test "input given to a task: asked, answered, finished" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const id = try field(a, try ask(&s, a, "tools/call", "\"name\":\"confirm\",\"arguments\":{}", true), "taskId");
    const waiting = try poll(&s, a, id, "input_required");
    try testing.expectEqualStrings("input_required", try field(a, waiting, "status"));
    const requests = try field(a, waiting, "inputRequests");
    try testing.expect(std.mem.find(u8, requests, "\"confirm\":{\"method\":\"elicitation/create\"") != null);
    const ack = try ask(&s, a, "tasks/update", try a.print("\"taskId\":\"{s}\",\"inputResponses\":{{\"confirm\":{{\"action\":\"accept\",\"content\":{{\"confirm\":true}}}}}}", .{id}), true);
    try testing.expectEqualStrings("complete", try field(a, ack, "resultType"));
    const done = try poll(&s, a, id, "completed");
    try testing.expect(std.mem.find(u8, try field(a, done, "result"), "confirmed {\\\"confirm\\\":true}") != null);
}

test "two inputs answered one at a time: the task waits for the rest" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const id = try field(a, try ask(&s, a, "tools/call", "\"name\":\"two\",\"arguments\":{}", true), "taskId");
    _ = try poll(&s, a, id, "input_required");
    _ = try ask(&s, a, "tasks/update", try a.print("\"taskId\":\"{s}\",\"inputResponses\":{{\"a\":{{\"action\":\"accept\",\"content\":{{}}}},\"never\":{{}}}}", .{id}), true);
    const still = try ask(&s, a, "tasks/get", try a.print("\"taskId\":\"{s}\"", .{id}), true);
    try testing.expectEqualStrings("input_required", try field(a, still, "status"));
    const requests = try field(a, still, "inputRequests");
    try testing.expect(std.mem.find(u8, requests, "\"a\":") == null);
    try testing.expect(std.mem.find(u8, requests, "\"b\":") != null);
    _ = try ask(&s, a, "tasks/update", try a.print("\"taskId\":\"{s}\",\"inputResponses\":{{\"b\":{{\"action\":\"accept\",\"content\":{{}}}}}}", .{id}), true);
    const done = try poll(&s, a, id, "completed");
    try testing.expectEqualStrings("completed", try field(a, done, "status"));
}

test "a task cancelled while it runs ends cancelled; cancelling an ended one is acknowledged" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const id = try field(a, try ask(&s, a, "tools/call", "\"name\":\"slow\",\"arguments\":{\"seconds\":30}", true), "taskId");
    const params = try a.print("\"taskId\":\"{s}\"", .{id});
    const ack = try ask(&s, a, "tasks/cancel", params, true);
    try testing.expectEqualStrings("complete", try field(a, ack, "resultType"));
    const done = try poll(&s, a, id, "cancelled");
    try testing.expectEqualStrings("cancelled", try field(a, done, "status"));
    try testing.expectEqualStrings("complete", try field(a, try ask(&s, a, "tasks/cancel", params, true), "resultType"));
}

test "a tool's error completes the task; a protocol error fails it" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tool = try poll(&s, a, try field(a, try ask(&s, a, "tools/call", "\"name\":\"tool_error\",\"arguments\":{}", true), "taskId"), "completed");
    try testing.expectEqualStrings("completed", try field(a, tool, "status"));
    try testing.expectEqualStrings("true", try field(a, try field(a, tool, "result"), "isError"));
    const protocol = try poll(&s, a, try field(a, try ask(&s, a, "tools/call", "\"name\":\"protocol_error\",\"arguments\":{}", true), "taskId"), "failed");
    try testing.expectEqualStrings("failed", try field(a, protocol, "status"));
    try testing.expectEqualStrings("-32603", try field(a, try field(a, protocol, "error"), "code"));
    try testing.expect(std.mem.find(u8, protocol, "\"result\"") == null);
}

test "input asked before the task is the call's own round; the task comes after" {
    var s = try newServer(testing.io);
    defer s.deinit(testing.io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try ask(&s, a, "tools/call", "\"name\":\"name_then_task\",\"arguments\":{}", true);
    try testing.expectEqualStrings("input_required", try field(a, first, "resultType"));
    const second = try ask(&s, a, "tools/call", "\"name\":\"name_then_task\",\"arguments\":{},\"inputResponses\":{\"name\":{\"action\":\"accept\",\"content\":{\"n\":\"ada\"}}}", true);
    try testing.expectEqualStrings("task", try field(a, second, "resultType"));
    const done = try poll(&s, a, try field(a, second, "taskId"), "completed");
    try testing.expect(std.mem.find(u8, try field(a, done, "result"), "hello {\\\"n\\\":\\\"ada\\\"}") != null);
}

/// A call that works longer than a task is kept, becomes one, and ends at once.
const Late = struct {
    const ttl: Io.Duration = .fromMilliseconds(10);

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        call.io.sleep(.fromMilliseconds(50), .awake) catch return error.Canceled;
        _ = try call.runAsTask();
        return .ofText("done");
    }

    /// Asks for a task the server does not hold, over and over as the call
    /// becomes one: each lets go of the tasks whose time is up.
    fn sweep(s: *Server, io: Io) void {
        io.sleep(.fromMicroseconds(49_990), .awake) catch return;
        for (0..100) |_| {
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            _ = askOn(s, io, arena.allocator(), "tasks/get", "\"taskId\":\"none\"", true) catch return;
            io.sleep(.fromMicroseconds(1), .awake) catch return;
        }
    }

    fn run(io: Io) !void {
        var s = try Server.init(testing.allocator, io, .{ .info = .{ .name = "tasks", .version = "1" }, .validator = null, .tasks = .{ .ttl = ttl } });
        defer s.deinit(io);
        try s.addTool(io, .{ .name = "late", .task = .required }, handle);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var sweeping = try io.concurrent(sweep, .{ &s, io });
        defer sweeping.cancel(io);
        const created = try askOn(&s, io, a, "tools/call", "\"name\":\"late\",\"arguments\":{}", true);
        try testing.expectEqualStrings("task", try field(a, created, "resultType"));
        const got = try askOn(&s, io, a, "tasks/get", try a.print("\"taskId\":\"{s}\"", .{try field(a, created, "taskId")}), true);
        // One time, and the task is the client's for the whole of its life.
        try testing.expectEqualStrings(try field(a, created, "createdAt"), try field(a, got, "createdAt"));
        // Its time runs out from there.
        try io.sleep(ttl, .awake);
        try testing.expectEqualStrings("error:-32602", try askOn(&s, io, a, "tasks/get", try a.print("\"taskId\":\"{s}\"", .{try field(a, created, "taskId")}), true));
    }
};

test "a task's life starts when its call becomes it, and its call answers with it whatever has come of it" {
    for (0..32) |seed| {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null, .seed = seed });
        defer sim.deinit();
        errdefer std.debug.print("seed {d}\n", .{seed});
        const ended = sim.run(Late.run, .{sim.io()});
        if (ended == .failed) return ended.failed;
        try testing.expect(ended == .finished);
    }
}

test "a tool that may run as a task needs a server that serves tasks" {
    var s = try Server.init(testing.allocator, testing.io, .{ .info = .{ .name = "plain", .version = "1" }, .validator = &validation.json_schema });
    defer s.deinit(testing.io);
    try expect.failure(error.TasksNotServed, s.addTool(testing.io, .{ .name = "slow", .task = .optional }, slow));
}

/// An `Io` whose tasks can be taken away: while its state is 0 there is
/// none to spare.
const Gate = shakedown.Layer(std.atomic.Value(u8), .{
    .concurrent = gateConcurrent,
    .groupConcurrent = gateGroupConcurrent,
});

fn gateConcurrent(userdata: ?*anyopaque, result_len: usize, result_alignment: std.mem.Alignment, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (*const anyopaque, *anyopaque) void) Io.ConcurrentError!*Io.AnyFuture {
    const g = Gate.of(userdata);
    if (g.state.load(.acquire) == 0) return error.ConcurrencyUnavailable;
    return g.base.vtable.concurrent(g.base.userdata, result_len, result_alignment, context, context_alignment, start);
}

fn gateGroupConcurrent(userdata: ?*anyopaque, group: *Io.Group, context: []const u8, context_alignment: std.mem.Alignment, start: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
    const g = Gate.of(userdata);
    if (g.state.load(.acquire) == 0) return error.ConcurrencyUnavailable;
    return g.base.vtable.groupConcurrent(g.base.userdata, group, context, context_alignment, start);
}

/// Runs as a task, asks for a confirmation, then, given it, sleeps until
/// canceled.
const ConfirmThenStall = struct {
    var started: std.atomic.Value(bool) = .init(false);

    fn handle(call: *Call) Call.Error!parley.ToolResult {
        _ = try call.runAsTask();
        _ = try call.elicit("confirm", .{ .form = .{
            .message = "Go on?",
            .requested_schema = .{ .bytes = "{\"type\":\"object\"}" },
        } }) orelse return error.InputRequired;
        started.store(true, .release);
        call.io.sleep(.fromSeconds(60), .awake) catch return error.Canceled;
        return .ofText("woke");
    }
};

fn update(s: *Server, io: std.Io, id: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try askOn(s, io, arena.allocator(), "tasks/update", try arena.allocator().print("\"taskId\":\"{s}\",\"inputResponses\":{{\"confirm\":{{\"action\":\"accept\",\"content\":{{}}}}}}", .{id}), true);
}

test "a round run on tasks/update's own task, canceled there, ends the request Canceled and the task cancelled" {
    var gate: Gate = .init(testing.io, .init(1));
    var s = try Server.init(testing.allocator, gate.io(), .{ .info = .{ .name = "tasks", .version = "1" }, .validator = &validation.json_schema, .tasks = .{ .poll_interval = .fromMilliseconds(10) } });
    defer s.deinit(gate.io());
    try s.addTool(testing.io, .{ .name = "confirm_then_stall", .task = .required }, ConfirmThenStall.handle);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The request, and the rounds it starts, run on the gate's Io.
    const id = try field(a, try askOn(&s, gate.io(), a, "tools/call", "\"name\":\"confirm_then_stall\",\"arguments\":{}", true), "taskId");
    _ = try poll(&s, a, id, "input_required");
    // No task to spare from here: the next round runs on the request that
    // gives the input.
    gate.state.store(0, .release);
    ConfirmThenStall.started.store(false, .release);
    var updating = try testing.io.concurrent(update, .{ &s, gate.io(), id });
    var waited: u32 = 0;
    while (!ConfirmThenStall.started.load(.acquire) and waited < 1000) : (waited += 1) try testing.io.sleep(.fromMilliseconds(10), .awake);
    try testing.expect(ConfirmThenStall.started.load(.acquire));
    // Where the round took the request's cancel for the task's, the
    // request was answered as if the input had been taken.
    try expect.failure(error.Canceled, updating.cancel(testing.io));
    const done = try poll(&s, a, id, "cancelled");
    try testing.expectEqualStrings("cancelled", try field(a, done, "status"));
}

/// `tasks/update` on a server whose allocator gives out `allowed`
/// allocations from there on.
const Starved = struct {
    const settle: Io.Duration = .fromMilliseconds(5);

    fn status(s: *Server, io: Io, a: std.mem.Allocator, id: []const u8) ![]const u8 {
        return field(a, try askOn(s, io, a, "tasks/get", try a.print("\"taskId\":\"{s}\"", .{id}), true), "status");
    }

    fn run(io: Io, allowed: usize, starved: *bool) !void {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var s = try Server.init(failing.allocator(), io, .{ .info = .{ .name = "tasks", .version = "1" }, .validator = null, .tasks = .{} });
        defer s.deinit(io);
        try s.addTool(io, .{ .name = "confirm", .task = .required }, confirm);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const id = try field(a, try askOn(&s, io, a, "tools/call", "\"name\":\"confirm\",\"arguments\":{}", true), "taskId");
        try io.sleep(settle, .awake);
        try testing.expectEqualStrings("input_required", try status(&s, io, a, id));
        var listener: subscriptions.Listener = .{ .lists = .empty };
        defer listener.deinit(testing.allocator);
        try listener.watch(io, testing.allocator, .task, id, 1);
        try s.hub.add(io, failing.allocator(), &listener, 1);
        defer s.hub.remove(io, &listener);

        failing.fail_index = failing.alloc_index + allowed;
        // How the request ends is not what is checked: what the task then says is.
        update(&s, io, id) catch {};
        try io.sleep(settle, .awake);
        failing.fail_index = std.math.maxInt(usize);
        starved.* = failing.has_induced_failure;
        const left = try status(&s, io, a, id);
        if (std.mem.eql(u8, left, "failed")) {
            try testing.expect(starved.*);
            // Who watches it is told twice: that it works again, and that it
            // failed.
            const told = try listener.wait(io, 0, .{ .duration = .{ .raw = settle, .clock = .awake } });
            return expect.equal(@as(?u32, 2), told);
        }
        if (std.mem.eql(u8, left, "input_required")) {
            // Its answers are given again.
            try update(&s, io, id);
            try io.sleep(settle, .awake);
        }
        try testing.expectEqualStrings("completed", try status(&s, io, a, id));
    }
};

test "an update there is no memory to take leaves its task waiting, or ends it and tells who watches it: never working with nothing running it" {
    var allowed: usize = 0;
    var starved = true;
    while (starved) : (allowed += 1) {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null });
        defer sim.deinit();
        errdefer std.debug.print("{d} allocations\n", .{allowed});
        const ended = sim.run(Starved.run, .{ sim.io(), allowed, &starved });
        if (ended == .failed) return ended.failed;
        try testing.expect(ended == .finished);
    }
}
