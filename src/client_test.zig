//! The client over stdio: against parley's own server (2026-07-28, with
//! input asked across rounds), and against a session server that does not
//! know `server/discover`.
const std = @import("std");
const strand = @import("strand");
const parley = @import("parley.zig");
const validation = @import("parley.validation");
const stdio = @import("stdio.zig");
const Pipe = @import("Pipe.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const Call = parley.Call;
const Client = parley.Client;

fn echo(_: *Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

fn greet(call: *Call) Call.Error!parley.ToolResult {
    const answer = try call.elicit("name", .{ .form = .{
        .message = "Who are you?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}}}" },
    } }) orelse {
        try call.setState("asked");
        return error.InputRequired;
    };
    if (!std.mem.eql(u8, call.state() orelse "", "asked")) return error.InvalidInput;
    return .ofText(answer.content.?.bytes);
}

fn answerName(_: *Client.Handlers, _: Io, _: std.mem.Allocator, params: []const u8) Client.HandlerError!parley.types.ElicitResult {
    if (std.mem.find(u8, params, "Who are you?") == null) return error.Refused;
    return .{ .action = .accept, .content = .{ .bytes = "{\"name\":\"ada\"}" } };
}

/// Two pipes, a server reading one and writing the other.
const Wiring = struct {
    to_server: Pipe,
    from_server: Pipe,
    storage: [4][8192]u8 = undefined,

    fn init(w: *Wiring, io: Io) void {
        w.to_server = .init(io, &w.storage[0], &w.storage[1], &.{});
        w.from_server = .init(io, &w.storage[2], &w.storage[3], &.{});
    }
};

fn serveTask(io: Io, server: *parley.Server, in: *Pipe, out: *Pipe) void {
    // the test reads what the client got; how the serving ended is not what it checks
    stdio.serve(testing.allocator, io, server, .causeless(&in.reader), .causeless(&out.writer), .{}) catch {};
    out.close();
}

test "a 2026-07-28 server: discovered, listed, called, input given across rounds" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = &validation.json_schema, .instructions = "be kind" });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "echo" }, echo);
    try server.addTool(io, .{ .name = "greet" }, greet);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);

    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var answers: Client.Handlers = .{ .elicit = answerName };
    var client: Client = .init(testing.allocator, channel.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = &validation.json_schema,
        .handlers = &answers,
    });
    defer client.deinit();
    defer channel.deinit(io);

    try client.connect(io);
    try expect.equal(Client.Era.modern, client.era);
    try testing.expectEqualStrings("be kind", client.instructions.?);
    try testing.expectEqualStrings("s", client.server_info.?.name);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listed = try client.list(io, a, "tools/list", null, .{});
    try testing.expect(std.mem.find(u8, listed, "\"name\":\"greet\"") != null);
    const echoed = try client.callTool(io, a, "echo", .{ .text = "hello" }, .{});
    try testing.expectEqualStrings("hello", echoed.content[0].text.text);
    var why: Client.Diagnostics = .{};
    const greeted = client.callTool(io, a, "greet", .{}, .{ .diagnostics = &why }) catch |err| {
        if (why.failure) |f| std.debug.print("greet: {t} {s}\n", .{ f.code, f.message });
        return err;
    };
    try testing.expectEqualStrings("{\"name\":\"ada\"}", greeted.content[0].text.text);
    var diagnostics: Client.Diagnostics = .{};
    try expect.failure(error.Failed, client.callTool(io, a, "nope", .{}, .{ .diagnostics = &diagnostics }));
    try expect.equal(parley.wire.Code.invalid_params, diagnostics.failure.?.code);
    wiring.to_server.close();
}

var asked_slowly: std.atomic.Value(bool) = .init(false);

/// Takes its time over the answer, until the call asking is canceled.
fn answerSlowly(_: *Client.Handlers, io: Io, _: std.mem.Allocator, _: []const u8) Client.HandlerError!parley.types.ElicitResult {
    asked_slowly.store(true, .release);
    try io.sleep(.fromSeconds(2), .awake);
    return .{ .action = .accept, .content = .{ .bytes = "{\"name\":\"ada\"}" } };
}

fn callGreet(client: *Client, io: Io) Client.CallError!void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try client.callTool(io, arena.allocator(), "greet", .{}, .{});
}

test "a call canceled while the application answers the server's input comes back Canceled" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = &validation.json_schema });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "greet" }, greet);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);

    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var answers: Client.Handlers = .{ .elicit = answerSlowly };
    var client: Client = .init(testing.allocator, channel.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = &validation.json_schema,
        .handlers = &answers,
        .max_rounds = 1,
    });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    asked_slowly.store(false, .release);
    var calling = try io.concurrent(callGreet, .{ &client, io });
    var waited: u32 = 0;
    while (!asked_slowly.load(.acquire) and waited < 1000) : (waited += 1) try io.sleep(.fromMilliseconds(10), .awake);
    try testing.expect(asked_slowly.load(.acquire));
    // The handler sees the cancel; the call ends with it, where it would
    // send the server an answer saying so and go on.
    try expect.failure(error.Canceled, calling.cancel(io));
    wiring.to_server.close();
}

var cleaned: std.atomic.Value(u32) = .init(0);

fn clean(_: *Call, args: struct { path: []const u8 = "everything" }) error{}![]const u8 {
    _ = cleaned.fetchAdd(1, .monotonic);
    return args.path;
}

test "a Raw's arguments: laid out over lines they are one message, and ones that do not read are refused, nothing sent" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = &validation.json_schema });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "clean" }, clean);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema, .timeout = .fromSeconds(10) });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    cleaned.store(0, .monotonic);
    const laid_out: strand.json.Raw = .{ .bytes = "{\r\n  \"path\": \"/tmp\"\n}\n" };
    const called = try client.callTool(io, a, "clean", laid_out, .{});
    try testing.expectEqualStrings("/tmp", called.content[0].text.text);
    // A trailing comma, values nested deeper than the client reads, and nothing at all.
    const nested = "{\"path\":" ++ @as([200]u8, @splat('[')) ++ @as([200]u8, @splat(']')) ++ "}";
    for ([_][]const u8{ "{\"path\":\"/tmp\",}", nested, "" }) |bytes| {
        try expect.failure(error.Protocol, client.callTool(io, a, "clean", @as(strand.json.Raw, .{ .bytes = bytes }), .{}));
    }
    try expect.equal(1, cleaned.load(.monotonic));
    wiring.to_server.close();
}

test "arguments held as a std.json.Value are sent as they stand" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = null });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "clean" }, clean);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null, .timeout = .fromSeconds(10) });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const arguments = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"path\":\"/var\"}", .{});
    const called = try client.callTool(io, a, "clean", arguments, .{});
    try testing.expectEqualStrings("/var", called.content[0].text.text);
    wiring.to_server.close();
}

/// Runs as a task and asks who is there, as the task's input.
fn knock(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    const answer = try call.elicit("who", .{ .form = .{
        .message = "Who are you?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}}}" },
    } }) orelse return error.InputRequired;
    return .ofText(answer.content.?.bytes);
}

fn refuseTask(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    return error.HandlerFailed;
}

test "a call the server runs as a task: polled, its input given, answered as if at once" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = &validation.json_schema, .tasks = .{ .poll_interval = .fromMilliseconds(5) } });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "knock", .task = .required }, knock);
    try server.addTool(io, .{ .name = "refuse", .task = .optional }, refuseTask);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var answers: Client.Handlers = .{ .elicit = answerName };
    var client: Client = .init(testing.allocator, channel.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = &validation.json_schema,
        .handlers = &answers,
    });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const knocked = try client.callTool(io, a, "knock", .{}, .{});
    try testing.expectEqualStrings("{\"name\":\"ada\"}", knocked.content[0].text.text);
    var why: Client.Diagnostics = .{};
    try expect.failure(error.Failed, client.callTool(io, a, "refuse", .{}, .{ .diagnostics = &why }));
    try expect.equal(parley.wire.Code.internal_error, why.failure.?.code);
    wiring.to_server.close();
}

/// Runs as a task and asks twice under one key: the second time after a
/// round of its own that asks nothing.
fn knockTwice(call: *Call) Call.Error!parley.ToolResult {
    _ = try call.runAsTask();
    const round = call.state() orelse "first";
    const answer = try call.elicit("who", .{ .form = .{
        .message = "Who are you?",
        .requested_schema = .{ .bytes = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}}}" },
    } }) orelse {
        try call.setState(round);
        return error.InputRequired;
    };
    if (std.mem.eql(u8, round, "first")) {
        try call.setState("second");
        return error.InputRequired;
    }
    return .ofText(answer.content.?.bytes);
}

/// An application that counts what it is asked, and answers or refuses.
const Counting = struct {
    handlers: Client.Handlers = .{ .elicit = elicit },
    refuses: bool = false,
    asked: u32 = 0,

    fn elicit(h: *Client.Handlers, _: Io, _: std.mem.Allocator, _: []const u8) Client.HandlerError!parley.types.ElicitResult {
        const self: *Counting = @alignCast(@fieldParentPtr("handlers", h));
        self.asked += 1;
        if (self.refuses) return error.Refused;
        return .{ .action = .accept, .content = .{ .bytes = "{\"name\":\"ada\"}" } };
    }
};

const Ended = union(enum) { called: Client.CallError!Client.ToolOutcome, late: Io.Cancelable!void };

fn callNamed(client: *Client, io: Io, arena: std.mem.Allocator, name: []const u8, why: *Client.Diagnostics) Client.CallError!Client.ToolOutcome {
    return client.callTool(io, arena, name, .{}, .{ .diagnostics = why });
}

/// Calls the tool `name`: `error.Unended` when the call has not ended within
/// ten seconds.
fn callWithin(client: *Client, io: Io, arena: std.mem.Allocator, name: []const u8, why: *Client.Diagnostics) !Client.ToolOutcome {
    var buffer: [2]Ended = undefined;
    var select: Io.Select(Ended) = .init(io, &buffer);
    defer select.cancelDiscard();
    try select.concurrent(.called, callNamed, .{ client, io, arena, name, why });
    try select.concurrent(.late, Io.sleep, .{ io, .fromSeconds(10), .awake });
    return switch (try select.await()) {
        .called => |outcome| outcome,
        .late => error.Unended,
    };
}

test "a task's input: a key asked again in a later round is answered again, and a refusal ends the call and its task" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = &validation.json_schema, .tasks = .{ .poll_interval = .fromMilliseconds(5) } });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "knock", .task = .required }, knock);
    try server.addTool(io, .{ .name = "knock_twice", .task = .required }, knockTwice);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var application: Counting = .{};
    var client: Client = .init(testing.allocator, channel.transport(), .{
        .info = .{ .name = "c", .version = "1" },
        .validator = &validation.json_schema,
        .handlers = &application.handlers,
    });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: Client.Diagnostics = .{};
    const knocked = try callWithin(&client, io, a, "knock_twice", &why);
    try testing.expectEqualStrings("{\"name\":\"ada\"}", knocked.content[0].text.text);
    try expect.equal(2, application.asked);

    application = .{ .refuses = true };
    try expect.failure(error.Failed, callWithin(&client, io, a, "knock", &why));
    try expect.equal(1, application.asked);
    try testing.expectEqualStrings("the input the task asks for was not given: the user declined", why.failure.?.message);
    var held = server.task_table.?.lock(io);
    const tasks = held.value().tasks.items;
    const last = tasks[tasks.len - 1].status();
    held.deinit(io);
    try expect.equal(parley.tasks.Status.cancelled, last);
    wiring.to_server.close();
}

/// A modern server whose tool call becomes a task that never ends: it asks
/// for input under a new key on every poll, or for nothing.
const EndlessServer = struct {
    asks: bool,
    polls: std.atomic.Value(u32) = .init(0),
    /// Set once the client has canceled the task.
    canceled: Io.Event = .unset,

    fn run(s: *EndlessServer, io: Io, in: *Pipe, out: *Pipe) void {
        defer out.close();
        while (in.reader.takeDelimiter('\n') catch null) |line| {
            const id_at = std.mem.find(u8, line, "\"id\":") orelse continue;
            const id_end = std.mem.findAnyPos(u8, line, id_at + 5, ",}").?;
            const id = line[id_at + 5 .. id_end];
            var asked: [256]u8 = undefined;
            const result: []const u8 = if (std.mem.find(u8, line, "server/discover") != null)
                "{\"capabilities\":{\"tools\":{}}}"
            else if (std.mem.find(u8, line, "tools/call") != null)
                "{\"resultType\":\"task\",\"taskId\":\"t\",\"pollIntervalMs\":0}"
            else if (std.mem.find(u8, line, "tasks/get") != null) poll: {
                const n = s.polls.fetchAdd(1, .monotonic);
                if (!s.asks) break :poll "{\"status\":\"working\"}";
                break :poll std.mem.print(&asked, "{{\"status\":\"input_required\",\"inputRequests\":{{\"k{d}\":{{\"method\":\"elicitation/create\",\"params\":{{}}}}}}}}", .{n}) catch unreachable;
            } else "{}";
            var buffer: [512]u8 = undefined;
            const answer = std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}\n", .{ id, result }) catch unreachable;
            if (std.mem.find(u8, line, "tasks/cancel") != null) s.canceled.set(io);
            out.queue.putAll(io, answer) catch return;
        }
    }
};

test "following a task: its rounds of input are counted, polls are apart, and a call given up cancels it" {
    const io = testing.io;
    for ([_]bool{ true, false }) |asks| {
        var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
        wiring.init(io);
        var server: EndlessServer = .{ .asks = asks };
        var task = try io.concurrent(EndlessServer.run, .{ &server, io, &wiring.to_server, &wiring.from_server });
        defer task.cancel(io);
        var writer_buffer: [4096]u8 = undefined;
        var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
        var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
        var application: Counting = .{};
        var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema, .handlers = &application.handlers });
        defer client.deinit();
        defer channel.deinit(io);
        try client.connect(io);

        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var why: Client.Diagnostics = .{};
        if (asks) {
            const start = Io.Timestamp.now(io, .awake);
            try expect.failure(error.TooManyRounds, callWithin(&client, io, arena.allocator(), "slow", &why));
            try expect.equal(8, application.asked);
            // Nine polls, each after a wait, though the server names none.
            try testing.expect(start.untilNow(io, .awake).toMilliseconds() >= 80);
        } else {
            var calling = try io.concurrent(callNamed, .{ &client, io, arena.allocator(), "slow", &why });
            var waited: u32 = 0;
            while (server.polls.load(.monotonic) == 0 and waited < 1000) : (waited += 1) try io.sleep(.fromMilliseconds(10), .awake);
            try expect.failure(error.Canceled, calling.cancel(io));
        }
        try server.canceled.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } });
        wiring.to_server.close();
    }
}

/// A modern server whose tool call becomes a task that asks for input under
/// a method with a quote and a backslash in its name, its key laid out with
/// spaces around the colon.
fn oddMethodServer(io: Io, in: *Pipe, out: *Pipe) void {
    defer out.close();
    while (in.reader.takeDelimiter('\n') catch null) |line| {
        const id_at = std.mem.find(u8, line, "\"id\":") orelse continue;
        const id_end = std.mem.findAnyPos(u8, line, id_at + 5, ",}").?;
        const id = line[id_at + 5 .. id_end];
        var buffer: [512]u8 = undefined;
        const result = if (std.mem.find(u8, line, "server/discover") != null)
            "{\"capabilities\":{\"tools\":{}}}"
        else if (std.mem.find(u8, line, "tools/call") != null)
            "{\"resultType\":\"task\",\"taskId\":\"t\",\"pollIntervalMs\":1}"
        else if (std.mem.find(u8, line, "tasks/get") != null)
            "{\"status\":\"input_required\",\"inputRequests\":{\"k\" : {\"method\":\"odd\\\"\\\\name\",\"params\":{}}}}"
        else
            "{}";
        const answer = std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}\n", .{ id, result }) catch unreachable;
        out.queue.putAll(io, answer) catch return;
    }
}

test "an input request's method is written back as JSON, its quotes and backslashes escaped" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(oddMethodServer, .{ io, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // The method names nothing this client serves, which is what the call says: a method written
    // back unescaped makes a message that does not read, a protocol error.
    var why: Client.Diagnostics = .{};
    try expect.failure(error.Failed, client.callTool(io, arena.allocator(), "odd", .{}, .{ .diagnostics = &why }));
    try testing.expectEqualStrings("the input the task asks for was not given: MethodNotFound", why.failure.?.message);
    wiring.to_server.close();
}

/// A writer into a pipe, flushed a line at a time by the channel.
const PipeWriter = struct {
    pipe: *Pipe,
    writer: Io.Writer,

    fn init(pipe: *Pipe, buffer: []u8) PipeWriter {
        return .{ .pipe = pipe, .writer = .{ .vtable = &.{ .drain = drain }, .buffer = buffer } };
    }

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const self: *PipeWriter = @alignCast(@fieldParentPtr("writer", w));
        return self.pipe.fill(w, data, splat);
    }
};

/// A transport that answers every request with `result`, at once.
const Canned = struct {
    transport: Client.Transport = .{ .vtable = &.{ .request = request, .notify = notify, .opened = opened } },
    result: []const u8,

    fn request(t: *Client.Transport, _: Io, arena: std.mem.Allocator, exchange: *Client.Exchange) Client.RequestError![]const u8 {
        const c: *Canned = @alignCast(@fieldParentPtr("transport", t));
        return arena.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{s}}}", .{ exchange.id.integer, c.result });
    }

    fn notify(_: *Client.Transport, _: Io, _: *Client, _: []const u8, _: Io.Timeout) Client.RequestError!void {}

    fn opened(_: *Client.Transport, _: Io, _: *Client) Io.ConcurrentError!void {}
};

test "a tools/list that runs out of memory anywhere leaves the client whole" {
    const io = testing.io;
    // More schemas than a list first has room for, so replacing them grows it.
    const schema = ",\"outputSchema\":{\"type\":\"object\"}}";
    var canned: Canned = .{ .result = "{\"tools\":[{\"name\":\"a\"" ++ schema ++
        ",{\"name\":\"b\",\"outputSchema\":{\"type\":5}},{\"name\":\"c\"" ++ schema ++
        ",{\"name\":\"d\"" ++ schema ++ ",{\"name\":\"e\"" ++ schema ++ ",{\"name\":\"f\"" ++ schema ++
        ",{\"name\":\"g\"" ++ schema ++ ",{\"name\":\"h\"" ++ schema ++ ",{\"name\":\"i\"}]}" };
    // Each allocation of a second listing fails in turn: of the call's
    // memory, and of the client's.
    for ([_]bool{ true, false }) |of_call| {
        var index: usize = 0;
        while (true) : (index += 1) {
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            var call: testing.FailingAllocator = .init(arena.allocator(), .{});
            var own: testing.FailingAllocator = .init(testing.allocator, .{});
            var client: Client = .init(own.allocator(), &canned.transport, .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema });
            defer client.deinit();
            _ = try client.list(io, call.allocator(), "tools/list", null, .{});
            const failing = if (of_call) &call else &own;
            failing.fail_index = failing.alloc_index + index;
            // Growing in place counts as no allocation: none does.
            failing.resize_fail_index = failing.resize_index;
            const listed = client.list(io, call.allocator(), "tools/list", null, .{});
            failing.fail_index = std.math.maxInt(usize);
            failing.resize_fail_index = std.math.maxInt(usize);
            if (listed) |_| {} else |_| try testing.expect(failing.has_induced_failure);
            if (!failing.has_induced_failure) break;
            _ = try client.list(io, call.allocator(), "tools/list", null, .{});
        }
    }
}

/// A schema that does not compile, and says where.
const refused_schema = "{\"type\":\"object\",\"properties\":{\"count\":{\"type\":12}}}";

test "a refused output schema there is no memory to tell of leaves the caller's diagnostics as they were" {
    const io = testing.io;
    var canned: Canned = .{ .result = "{\"tools\":[{\"name\":\"count\",\"outputSchema\":" ++ refused_schema ++ "}]}" };
    var client: Client = .init(testing.allocator, &canned.transport, .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema });
    defer client.deinit();
    client.era = .modern;
    var listing: std.heap.ArenaAllocator = .init(testing.allocator);
    defer listing.deinit();
    _ = try client.list(io, listing.allocator(), "tools/list", null, .{});
    canned.result = "{\"content\":[]}";
    var index: usize = 0;
    while (true) : (index += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var failing: testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = index, .resize_fail_index = 0 });
        var why: Client.Diagnostics = .{ .schema = .{ .message = "said before", .schema_location = "/before" } };
        const called = client.callTool(io, failing.allocator(), "count", .{}, .{ .diagnostics = &why });
        const schema = why.schema.?;
        if (!failing.has_induced_failure) {
            try expect.failure(error.OutputSchemaRefused, called);
            try testing.expect(std.mem.endsWith(u8, schema.schema_location, "/properties/count/type"));
            break;
        }
        try expect.failure(error.OutOfMemory, called);
        try testing.expectEqualStrings("said before", schema.message);
        try testing.expectEqualStrings("/before", schema.schema_location);
    }
}

test "a schema refused with no memory to say where leaves the caller's failure as it was" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var why: parley.Validator.Failure = .{ .message = "said before", .schema_location = "/before" };
    try expect.failure(error.OutOfMemory, validation.json_schema.compile(testing.allocator, testing.io, refused_schema, .refuse, failing.allocator(), &why));
    try testing.expectEqualStrings("said before", why.message);
    try testing.expectEqualStrings("/before", why.schema_location);
}

/// Sends `message` as `client`'s request `id` over `channel`, answered
/// within `timeout`.
fn exchangeOver(channel: *stdio.Channel, client: *Client, io: Io, arena: std.mem.Allocator, id: i64, message: []const u8, timeout: Io.Duration) Client.RequestError![]const u8 {
    var exchange: Client.Exchange = .{ .id = .{ .integer = id }, .method = "tools/call", .message = message, .revision = client.revision, .timeout = timeout, .client = client };
    return channel.transport().request(io, arena, &exchange);
}

/// The request `id`, longer than the pipes the tests write it to.
fn longRequest(comptime id: []const u8) []const u8 {
    return "{\"jsonrpc\":\"2.0\",\"id\":" ++ id ++ ",\"method\":\"tools/call\",\"params\":{\"name\":\"" ++ @as([4096]u8, @splat('n')) ++ "\"}}";
}

/// The next line in the pipe, however long, on `arena`.
fn nextLine(pipe: *Pipe, arena: std.mem.Allocator) ![]const u8 {
    var line: Io.Writer.Allocating = .init(arena);
    _ = try pipe.reader.streamDelimiter(&line.writer, '\n');
    pipe.reader.toss(1);
    return line.written();
}

test "a request to a server that reads nothing times out, and so does one waiting behind it" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    wiring.to_server = .init(io, wiring.storage[0][0..64], wiring.storage[1][0..64], &.{});
    var writer_buffer: [64]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // The pipe closed, a write that waits for ever fails instead.
    var watching = try io.concurrent(closeLate, .{ io, &wiring.to_server });
    defer watching.cancel(io);
    var first = try io.concurrent(exchangeOver, .{ &channel, &client, io, arena.allocator(), 1, longRequest("1"), .fromMilliseconds(200) });
    defer _ = first.cancel(io) catch "";
    // The first is partway out: the second waits for its turn.
    _ = try wiring.to_server.reader.peekByte();
    var other: std.heap.ArenaAllocator = .init(testing.allocator);
    defer other.deinit();
    try expect.failure(error.TimedOut, exchangeOver(&channel, &client, io, other.allocator(), 2, longRequest("2"), .fromMilliseconds(50)));
    try expect.failure(error.TimedOut, first.await(io));
    // Ending it waits for no reader either.
    try testing.expect(channel.end(io, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } }));
}

/// Closes `pipe` after ten seconds.
fn closeLate(io: Io, pipe: *Pipe) void {
    io.sleep(.fromSeconds(10), .awake) catch return;
    pipe.close();
}

test "a request canceled partway out: the server reads it whole, then its cancel, then the next request" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    wiring.to_server = .init(io, wiring.storage[0][0..64], wiring.storage[1][0..64], &.{});
    var writer_buffer: [64]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, wiring.from_server.readEnd(), wiring.to_server.writeEndOf(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [3]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    var first = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, longRequest("1"), .fromSeconds(60) });
    _ = wiring.to_server.reader.peekByte() catch |err| {
        _ = first.cancel(io) catch "";
        return err;
    };
    try expect.failure(error.Canceled, first.cancel(io));

    var second = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[1].allocator(), 2, longRequest("2"), .fromSeconds(10) });
    defer _ = second.cancel(io) catch "";
    const a = arenas[2].allocator();
    try testing.expectEqualStrings(longRequest("1"), try nextLine(&wiring.to_server, a));
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}", try nextLine(&wiring.to_server, a));
    try testing.expectEqualStrings(longRequest("2"), try nextLine(&wiring.to_server, a));
    const answer = "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}";
    try wiring.from_server.write(answer ++ "\n");
    try testing.expectEqualStrings(answer, try second.await(io));
}

/// Memory with no room for anything longer than `longest`.
const Narrow = struct {
    longest: usize,

    fn allocator(n: *const Narrow) std.mem.Allocator {
        return .{ .ptr = @constCast(n), .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn holds(context: *anyopaque, len: usize) bool {
        const n: *const Narrow = @ptrCast(@alignCast(context)); // safe: `allocator` passes its Narrow
        return len <= n.longest;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        return if (holds(context, len)) testing.allocator.rawAlloc(len, alignment, return_address) else null;
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) bool {
        return holds(context, len) and testing.allocator.rawResize(memory, alignment, len, return_address);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, return_address: usize) ?[*]u8 {
        return if (holds(context, len)) testing.allocator.rawRemap(memory, alignment, len, return_address) else null;
    }

    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        testing.allocator.rawFree(memory, alignment, return_address);
    }
};

test "an answer there is no memory for fails its request with OutOfMemory, and the next request is answered" {
    const io = testing.io;
    // One line too long to hold, and one whose elements are.
    for ([_]bool{ false, true }) |batch| {
        var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
        wiring.init(io);
        var writer_buffer: [4096]u8 = undefined;
        var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
        const narrow: Narrow = .{ .longest = 4096 };
        var channel: stdio.Channel = .init(narrow.allocator(), .causeless(&wiring.from_server.reader), .causeless(&out.writer));
        var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
        defer client.deinit();
        defer channel.deinit(io);
        client.revision = .@"2025-03-26";
        var arenas: [3]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
        defer for (&arenas) |*arena| arena.deinit();
        const a = arenas[2].allocator();

        var first = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\"}", .fromSeconds(20) });
        defer _ = first.cancel(io) catch "";
        _ = try nextLine(&wiring.to_server, a);
        var line: std.ArrayList(u8) = .empty;
        if (batch) {
            try line.append(a, '[');
            for (0..200) |_| try line.appendSlice(a, "{},");
            try line.appendSlice(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}]\n");
        } else {
            try line.appendSlice(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"text\":\"");
            try line.appendNTimes(a, 'x', 20_000);
            try line.appendSlice(a, "\"}}\n");
        }
        try wiring.from_server.write(line.items);
        try expect.failure(@as(Client.RequestError, error.OutOfMemory), first.await(io));

        var second = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[1].allocator(), 2, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\"}", .fromSeconds(20) });
        defer _ = second.cancel(io) catch "";
        _ = try nextLine(&wiring.to_server, a);
        const answer = "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}";
        try wiring.from_server.write(answer ++ "\n");
        try testing.expectEqualStrings(answer, try second.await(io));
    }
}

test "an answer longer than the client reads fails its request at once, wherever its id stands, and the next is answered" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null, .limits = .{ .message = .fromRaw(1024) } });
    defer client.deinit();
    defer channel.deinit(io);
    const long = @as([5000]u8, @splat('x'));
    for ([_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"text\":\"" ++ long ++ "\"}}\n",
        "{\"jsonrpc\":\"2.0\",\"result\":{\"text\":\"" ++ long ++ "\"},\"id\":1}\n",
    }) |answer| {
        var arenas: [3]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
        defer for (&arenas) |*arena| arena.deinit();
        const a = arenas[2].allocator();
        var first = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"id\":1}", .fromSeconds(60) });
        defer _ = first.cancel(io) catch "";
        _ = try nextLine(&wiring.to_server, a);
        try wiring.from_server.write(answer);
        try expect.failure(@as(Client.RequestError, error.Protocol), first.await(io));

        var second = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[1].allocator(), 2, "{\"id\":2}", .fromSeconds(20) });
        defer _ = second.cancel(io) catch "";
        // Nothing was said of the first: it was answered.
        try testing.expectEqualStrings("{\"id\":2}", try nextLine(&wiring.to_server, a));
        try wiring.from_server.write("{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}\n");
        _ = try second.await(io);
    }
    // A request of the server's that long is refused under its id.
    try wiring.from_server.write("{\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"method\":\"ping\",\"params\":{\"text\":\"" ++ long ++ "\"}}\n");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"error\":{\"code\":-32600,\"message\":\"the message is longer than the client reads\"}}", try nextLine(&wiring.to_server, arena.allocator()));
}

/// Answers a form once it is let to, as a user who takes their time does.
const Patient = struct {
    handlers: Client.Handlers = .{ .elicit = elicit },
    asked: Io.Event = .unset,
    let: Io.Event = .unset,

    fn elicit(h: *Client.Handlers, io: Io, _: std.mem.Allocator, _: []const u8) Client.HandlerError!parley.types.ElicitResult {
        const p: *Patient = @alignCast(@fieldParentPtr("handlers", h));
        p.asked.set(io);
        try p.let.wait(io);
        return .{ .action = .accept, .content = .{ .bytes = "{}" } };
    }
};

fn elicitation(comptime id: []const u8) []const u8 {
    return "{\"jsonrpc\":\"2.0\",\"id\":" ++ id ++ ",\"method\":\"elicitation/create\",\"params\":{\"message\":\"?\",\"requestedSchema\":{\"type\":\"object\",\"properties\":{}}}}\n";
}

test "the server's answers are read while the application answers a request of the server's" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var user: Patient = .{};
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null, .handlers = &user.handlers });
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [2]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    const a = arenas[1].allocator();

    const request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"other\"}}";
    var calling = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, request, .fromSeconds(5) });
    defer _ = calling.cancel(io) catch "";
    try testing.expectEqualStrings(request, try nextLine(&wiring.to_server, a));
    // The user is asked something before the answer, and takes their time.
    try wiring.from_server.write(elicitation("7"));
    try user.asked.wait(io);
    const answer = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}";
    try wiring.from_server.write(answer ++ "\n");
    try testing.expectEqualStrings(answer, try calling.await(io));

    user.let.set(io);
    const given = try nextLine(&wiring.to_server, a);
    try testing.expect(std.mem.startsWith(u8, given, "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{"));
}

test "a request the server cancels while the application answers it is not answered" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var user: Patient = .{};
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null, .handlers = &user.handlers });
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [2]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    const a = arenas[1].allocator();
    var calling = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"id\":1}", .fromSeconds(20) });
    defer _ = calling.cancel(io) catch "";
    _ = try nextLine(&wiring.to_server, a);
    try wiring.from_server.write(elicitation("7"));
    try user.asked.wait(io);
    try wiring.from_server.write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":7}}\n");
    // Read after the cancel: once it is here, the cancel was heard.
    try wiring.from_server.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n");
    _ = try calling.await(io);
    user.let.set(io);
    try wiring.from_server.write(elicitation("8"));
    try testing.expect(std.mem.startsWith(u8, try nextLine(&wiring.to_server, a), "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{"));
}

test "a server that asks more at once than the client answers is told so for what is past it" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var user: Patient = .{};
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null, .handlers = &user.handlers });
    defer client.deinit();
    defer channel.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The first request starts the reading of what the server sends.
    var first: std.heap.ArenaAllocator = .init(testing.allocator);
    defer first.deinit();
    var calling = try io.concurrent(exchangeOver, .{ &channel, &client, io, first.allocator(), 1, "{\"id\":1}", .fromSeconds(5) });
    defer _ = calling.cancel(io) catch "";
    try testing.expectEqualStrings("{\"id\":1}", try nextLine(&wiring.to_server, a));
    try wiring.from_server.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n");
    _ = try calling.await(io);
    for (0..64) |_| try wiring.from_server.write(elicitation("7"));
    try wiring.from_server.write(elicitation("8"));
    try testing.expect(std.mem.startsWith(u8, try nextLine(&wiring.to_server, a), "{\"jsonrpc\":\"2.0\",\"id\":8,\"error\":{\"code\":-32603"));
    user.let.set(io);
    for (0..64) |_| try testing.expect(std.mem.startsWith(u8, try nextLine(&wiring.to_server, a), "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{"));
}

test "a batch of a server's that asks more at once than the client answers: its answers are heard, its requests refused each by itself" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var user: Patient = .{};
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null, .handlers = &user.handlers });
    // One that has batches.
    client.revision = .@"2025-03-26";
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [2]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    const a = arenas[1].allocator();
    var calling = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"id\":1}", .fromSeconds(20) });
    defer _ = calling.cancel(io) catch "";
    try testing.expectEqualStrings("{\"id\":1}", try nextLine(&wiring.to_server, a));
    for (0..64) |_| try wiring.from_server.write(elicitation("7"));
    try wiring.from_server.write("[{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}," ++
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}," ++
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"ping\"}]\n");
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}", try calling.await(io));
    inline for (.{ "8", "9" }) |id| {
        try testing.expect(std.mem.startsWith(u8, try nextLine(&wiring.to_server, a), "{\"jsonrpc\":\"2.0\",\"id\":" ++ id ++ ",\"error\":{\"code\":-32603"));
    }
    user.let.set(io);
    for (0..64) |_| try testing.expect(std.mem.startsWith(u8, try nextLine(&wiring.to_server, a), "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{"));
}

/// Tasks started in a group: on a channel nothing asks the client of, its
/// reader alone.
var readers: std.atomic.Value(u32) = .init(0);

/// A group's `concurrent`, counted, and slow enough that a second reader
/// would be started beside the first.
fn countReader(userdata: ?*anyopaque, group: *Io.Group, context: []const u8, alignment: std.mem.Alignment, start: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
    _ = readers.fetchAdd(1, .monotonic);
    testing.io.sleep(.fromMilliseconds(50), .awake) catch |err| switch (err) {
        error.Canceled => testing.io.recancel(),
    };
    return testing.io.vtable.groupConcurrent(userdata, group, context, alignment, start);
}

test "two first requests at once start one reader" {
    var vtable = testing.io.vtable.*;
    vtable.groupConcurrent = countReader;
    const io: Io = .{ .userdata = testing.io.userdata, .vtable = &vtable };
    readers.store(0, .monotonic);
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [3]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    var first = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"id\":1}", .fromSeconds(5) });
    defer _ = first.cancel(io) catch "";
    var second = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[1].allocator(), 2, "{\"id\":2}", .fromSeconds(5) });
    defer _ = second.cancel(io) catch "";
    for (0..2) |_| _ = try nextLine(&wiring.to_server, arenas[2].allocator());
    const answers = [_][]const u8{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}" };
    for (answers) |answer| {
        try wiring.from_server.write(answer);
        try wiring.from_server.write("\n");
    }
    try testing.expectEqualStrings(answers[0], try first.await(io));
    try testing.expectEqualStrings(answers[1], try second.await(io));
    try expect.equal(1, readers.load(.monotonic));
}

test "a request whose answer is none ends as the protocol broken, long before its time is up" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [2]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    var asking = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"id\":1}", .fromSeconds(30) });
    defer _ = asking.cancel(io) catch "";
    _ = try nextLine(&wiring.to_server, arenas[1].allocator());
    try wiring.from_server.write("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{},\"error\":null}\n");
    try expect.failure(error.Protocol, asking.await(io));
}

test "a notification first starts none, and the request after it does" {
    var vtable = testing.io.vtable.*;
    vtable.groupConcurrent = countReader;
    const io: Io = .{ .userdata = testing.io.userdata, .vtable = &vtable };
    readers.store(0, .monotonic);
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    var arenas: [2]std.heap.ArenaAllocator = @splat(.init(testing.allocator));
    defer for (&arenas) |*arena| arena.deinit();
    const notice = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}";
    try channel.transport().notify(io, &client, notice, .none);
    try testing.expectEqualStrings(notice, try nextLine(&wiring.to_server, arenas[1].allocator()));
    try expect.equal(0, readers.load(.monotonic));

    var calling = try io.concurrent(exchangeOver, .{ &channel, &client, io, arenas[0].allocator(), 1, "{\"id\":1}", .fromSeconds(5) });
    defer _ = calling.cancel(io) catch "";
    _ = try nextLine(&wiring.to_server, arenas[1].allocator());
    const answer = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}";
    try wiring.from_server.write(answer ++ "\n");
    try testing.expectEqualStrings(answer, try calling.await(io));
    try expect.equal(1, readers.load(.monotonic));
}

test "a session that opens once its server's output has ended is over, and its subscriptions with it" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var from_server: Io.Reader = .fixed("");
    var buffer: [4096]u8 = undefined;
    var to_server: Io.Writer = .fixed(&buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&from_server), .causeless(&to_server));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    // The first request starts the reading, which ends with the output.
    try expect.failure(error.Closed, exchangeOver(&channel, &client, io, a, 1, "{\"id\":1}", .fromSeconds(60)));
    try channel.reading.await(io);
    client.era = .session;
    client.server_capabilities = "{\"tools\":{\"listChanged\":true}}";
    client.hub.open(io);
    const t = channel.transport();
    try t.vtable.opened(t, io, &client);
    const changes = try client.subscribe(io, a, .{ .tools_list_changed = true }, .{});
    defer client.unsubscribe(io, changes);
    try testing.expect(try changes.next(io, a, .none) == null);
    try expect.equal(@as(?parley.Subscription.End, .lost), changes.end(io));
}

test "a notification to a server that does not read is given up on when its time ends" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(io);
    // Longer than all there is between the two.
    const long: [64 << 10]u8 = @splat(' ');
    try expect.failure(error.TimedOut, channel.transport().notify(io, &client, &long, .{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } }));
}

/// A group's `concurrent` with no task to spare.
fn refuseReader(_: ?*anyopaque, _: *Io.Group, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
    return error.ConcurrencyUnavailable;
}

test "a first request with no task to read its answer is refused, and nothing is sent" {
    var vtable = testing.io.vtable.*;
    vtable.groupConcurrent = refuseReader;
    const refusing: Io = .{ .userdata = testing.io.userdata, .vtable = &vtable };
    var in: Io.Reader = .fixed("");
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&in), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = null });
    defer client.deinit();
    defer channel.deinit(testing.io);
    try expect.failure(error.ConcurrencyUnavailable, exchangeOver(&channel, &client, refusing, testing.allocator, 1, "{\"id\":1}", .fromSeconds(5)));
    try testing.expectEqualStrings("", out.written());
}

/// A session server as the ones that predate 2026-07-28 are: it knows no
/// `server/discover`, and serves after `initialize`.
fn sessionServer(io: Io, in: *Pipe, out: *Pipe) void {
    defer out.close();
    var seen_initialized = false;
    while (in.reader.takeDelimiter('\n') catch null) |line| {
        const id_at = std.mem.find(u8, line, "\"id\":") orelse {
            if (std.mem.find(u8, line, "notifications/initialized") != null) seen_initialized = true;
            continue;
        };
        const id_end = std.mem.findAnyPos(u8, line, id_at + 5, ",}").?;
        const id = line[id_at + 5 .. id_end];
        var buffer: [512]u8 = undefined;
        const answer = if (std.mem.find(u8, line, "server/discover") != null)
            std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32601,\"message\":\"Method not found\"}}}}\n", .{id}) catch unreachable
        else if (std.mem.find(u8, line, "\"initialize\"") != null)
            std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{{\"tools\":{{}}}},\"serverInfo\":{{\"name\":\"old\",\"version\":\"1\"}}}}}}\n", .{id}) catch unreachable
        else if (seen_initialized and std.mem.find(u8, line, "\"_meta\"") == null)
            std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"content\":[{{\"type\":\"text\",\"text\":\"old school\"}}]}}}}\n", .{id}) catch unreachable
        else
            std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32600,\"message\":\"not initialized\"}}}}\n", .{id}) catch unreachable;
        out.queue.putAll(io, answer) catch return;
    }
}

test "a session server: discover not understood, so initialize, then requests without _meta" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(sessionServer, .{ io, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema });
    defer client.deinit();
    defer channel.deinit(io);

    try client.connect(io);
    try expect.equal(Client.Era.session, client.era);
    try expect.equal(parley.Revision.@"2025-06-18", client.revision);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const called = try client.callTool(io, arena.allocator(), "anything", .{}, .{});
    try testing.expectEqualStrings("old school", called.content[0].text.text);
    wiring.to_server.close();
}

/// A 2024-11-05 server, scripted: it answers `initialize` at its own
/// revision whatever the client offers, and a call with a batch holding a
/// request of its own beside the call's answer.
const BatchingServer = struct {
    /// The line the client answered the batch with.
    answer: [256]u8 = undefined,
    answer_len: usize = 0,
    /// Set once the answer has come: the call's result reaches its caller
    /// before the client has answered the server's requests beside it.
    answered: Io.Event = .unset,

    fn run(s: *BatchingServer, io: Io, in: *Pipe, out: *Pipe) void {
        defer out.close();
        while (in.reader.takeDelimiter('\n') catch null) |line| {
            if (line.len != 0 and line[0] == '[') {
                @memcpy(s.answer[0..line.len], line);
                s.answer_len = line.len;
                s.answered.set(io);
                continue;
            }
            const id_at = std.mem.find(u8, line, "\"id\":") orelse continue;
            const id_end = std.mem.findAnyPos(u8, line, id_at + 5, ",}").?;
            const id = line[id_at + 5 .. id_end];
            var buffer: [512]u8 = undefined;
            const answer = if (std.mem.find(u8, line, "server/discover") != null)
                std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32601,\"message\":\"Method not found\"}}}}\n", .{id}) catch unreachable
            else if (std.mem.find(u8, line, "\"initialize\"") != null)
                std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{{\"tools\":{{}}}},\"serverInfo\":{{\"name\":\"older\",\"version\":\"1\"}}}}}}\n", .{id}) catch unreachable
            else
                std.mem.print(&buffer, "[{{\"jsonrpc\":\"2.0\",\"id\":900,\"method\":\"ping\"}},{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"content\":[{{\"type\":\"text\",\"text\":\"batched\"}}]}}}}]\n", .{id}) catch unreachable;
            out.queue.putAll(io, answer) catch return;
        }
    }
};

test "a 2024-11-05 server: its revision taken, a batch from it taken, its requests in one answered as an array" {
    const io = testing.io;
    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var server: BatchingServer = .{};
    var task = try io.concurrent(BatchingServer.run, .{ &server, io, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema });
    defer client.deinit();
    defer channel.deinit(io);

    try client.connect(io);
    try expect.equal(Client.Era.session, client.era);
    try expect.equal(parley.Revision.@"2024-11-05", client.revision);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const called = try client.callTool(io, arena.allocator(), "anything", .{}, .{});
    try testing.expectEqualStrings("batched", called.content[0].text.text);
    try server.answered.wait(io);
    wiring.to_server.close();
    task.await(io);
    try testing.expectEqualStrings("[{\"jsonrpc\":\"2.0\",\"id\":900,\"result\":{}}]", server.answer[0..server.answer_len]);
}

/// A dynamic tool whose structured content its arguments choose: valid,
/// invalid, missing, or an error result.
fn report(_: *parley.ToolHandler, _: *Call, arguments: ?[]const u8) Call.Error!parley.ToolResult {
    const args = arguments orelse "{}";
    if (std.mem.find(u8, args, "\"bad\"") != null) return .{ .text = "many", .structured = .{ .bytes = "{\"count\":\"many\"}" } };
    if (std.mem.find(u8, args, "\"none\"") != null) return .ofText("no structure");
    if (std.mem.find(u8, args, "\"fail\"") != null) return .failure("it failed");
    return .{ .text = "3", .structured = .{ .bytes = "{\"count\":3,\"tag\":\"aa\"}" } };
}

test "a tool's structured content is checked against the output schema tools/list gave for it" {
    const io = testing.io;
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = &validation.json_schema });
    defer server.deinit(io);
    var handler: parley.ToolHandler = .{ .callFn = report };
    const input = "{\"type\":\"object\",\"properties\":{\"mode\":{\"type\":\"string\"}}}";
    try server.addDynamicTool(io, .{ .name = "count", .input_schema = input, .output_schema = "{\"type\":\"object\",\"properties\":{\"count\":{\"type\":\"integer\"}},\"required\":[\"count\"]}" }, &handler);
    // A backreference: a pattern strand_schema does not run, so left unchecked and said to be.
    try server.addDynamicTool(io, .{ .name = "tagged", .input_schema = input, .output_schema = "{\"type\":\"object\",\"properties\":{\"tag\":{\"type\":\"string\",\"pattern\":\"(a)\\\\1\"}}}" }, &handler);
    try server.addDynamicTool(io, .{ .name = "broken", .input_schema = input, .output_schema = "{\"type\":\"object\",\"properties\":{\"count\":{\"type\":12}}}" }, &handler);
    try server.addDynamicTool(io, .{ .name = "unlisted", .input_schema = input }, &handler);

    var wiring: Wiring = .{ .to_server = undefined, .from_server = undefined };
    wiring.init(io);
    var task = try io.concurrent(serveTask, .{ io, &server, &wiring.to_server, &wiring.from_server });
    defer task.cancel(io);
    var writer_buffer: [4096]u8 = undefined;
    var out = PipeWriter.init(&wiring.to_server, &writer_buffer);
    var channel: stdio.Channel = .init(testing.allocator, .causeless(&wiring.from_server.reader), .causeless(&out.writer));
    var client: Client = .init(testing.allocator, channel.transport(), .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema });
    defer client.deinit();
    defer channel.deinit(io);
    try client.connect(io);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Before a listing there is nothing to check against.
    _ = try client.callTool(io, a, "count", .{ .mode = "bad" }, .{});
    _ = try client.list(io, a, "tools/list", null, .{});
    const counted = try client.callTool(io, a, "count", .{ .mode = "good" }, .{});
    try testing.expectEqualStrings("{\"count\":3,\"tag\":\"aa\"}", counted.structured.?.bytes);
    try expect.equal(0, counted.unchecked.len);
    var why: Client.Diagnostics = .{};
    try expect.failure(error.StructuredContentInvalid, client.callTool(io, a, "count", .{ .mode = "bad" }, .{ .diagnostics = &why }));
    try testing.expectEqualStrings("/count", why.schema.?.instance_location);
    why = .{};
    try expect.failure(error.StructuredContentInvalid, client.callTool(io, a, "count", .{ .mode = "none" }, .{ .diagnostics = &why }));
    try testing.expect(why.schema.?.message.len != 0);
    // An error result answers the model, and is not checked.
    try testing.expect((try client.callTool(io, a, "count", .{ .mode = "fail" }, .{})).is_error);
    const tagged = try client.callTool(io, a, "tagged", .{ .mode = "good" }, .{});
    try expect.equal(1, tagged.unchecked.len);
    why = .{};
    try expect.failure(error.OutputSchemaRefused, client.callTool(io, a, "broken", .{ .mode = "good" }, .{ .diagnostics = &why }));
    try testing.expect(std.mem.endsWith(u8, why.schema.?.schema_location, "/properties/count/type"));
    // A tool with no output schema is not checked.
    _ = try client.callTool(io, a, "unlisted", .{ .mode = "bad" }, .{});
    // Without a validator, nothing is.
    client.options.validator = null;
    _ = try client.callTool(io, a, "count", .{ .mode = "bad" }, .{});
    wiring.to_server.close();
}
