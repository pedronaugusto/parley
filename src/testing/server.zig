//! The server `parley.process`'s tests and the benchmarks launch: `echo`,
//! `sleep` (a long call, canceled at once), and with `--tools <n>` that many
//! more tools with large input schemas. Over stdio by default; with
//! `--port <port>` over Streamable HTTP at `http://127.0.0.1:<port>/mcp`
//! instead, and 2024-11-05's HTTP+SSE at `/sse` beside it. It runs on a
//! reactor runtime, an evented `Io`, or with `--io threaded` on
//! std's. It says `ready` on its standard error once it serves; with
//! `--linger` it stays after its input ends, until it is asked to stop; with
//! `--deaf` it reads nothing until then; with `--exit` it ends at once; with
//! `--leave <ms>` it starts a process that holds its standard error so long
//! and does nothing else (`--hold <ms>`); with `--say <text>...`, its last
//! argument, it writes each text there too, over stdio. With `--acp <how>` it
//! is no server but an agent that speaks ACP: `work` answers its one prompt,
//! `die` ends at it with a word on its standard error, `leave` ends at it and
//! leaves a process that holds its output for ten seconds, and `deaf` reads
//! nothing once it has opened a session. With `--abandon` it does as `leave`
//! at its first request, a server that answers nothing.
//!
//! The benchmarks' rivals implement the same arguments and tools, so the one
//! driver measures each the same way.
const std = @import("std");
const parley = @import("parley");
const http = @import("parley.http");
const uplink = @import("uplink");
const reactor = @import("reactor");

const Io = std.Io;

fn echo(_: *parley.Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

fn sleep(call: *parley.Call, args: struct { ms: u32 }) parley.Call.Error![]const u8 {
    call.io.sleep(.fromMilliseconds(args.ms), .awake) catch return error.Canceled;
    return "slept";
}

fn wideCall(_: *parley.ToolHandler, _: *parley.Call, _: ?[]const u8) parley.Call.Error!parley.ToolResult {
    return .ofText("ok");
}

/// An input schema of `fields` string properties, each described, the
/// shape of a large real tool's.
fn wideSchema(gpa: std.mem.Allocator, fields: usize) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\"type\":\"object\",\"properties\":{");
    for (0..fields) |i| {
        if (i != 0) try w.writeByte(',');
        try w.print("\"field_{d}\":{{\"type\":\"string\",\"description\":\"The {d}th setting of the operation, which the server reads as a plain string and checks against its own rules before use.\"}}", .{ i, i });
    }
    try w.writeAll("},\"required\":[\"field_0\"]}");
    return out.toOwnedSlice();
}

/// Starts a process that holds this one's output for ten seconds, and is not
/// waited for.
fn leaveOutput(io: Io, program: []const u8) !void {
    _ = try std.process.spawn(io, .{ .argv = &.{ program, "--hold", "10000" }, .stdin = .ignore, .stdout = .inherit, .stderr = .ignore });
}

fn abandon(io: Io, program: []const u8) !void {
    var buffer: [16 * 1024]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &buffer);
    _ = try stdin.interface.takeDelimiterInclusive('\n');
    return leaveOutput(io, program);
}

/// An agent for one session and one prompt, to a client whose requests are
/// numbered from one.
fn actAgent(io: Io, program: []const u8, how: []const u8) !void {
    var buffer: [16 * 1024]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &buffer);
    const stdout = Io.File.stdout();
    _ = try stdin.interface.takeDelimiterInclusive('\n');
    try stdout.writeStreamingAll(io, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":1,\"agentInfo\":{\"name\":\"parley-fixture\",\"version\":\"1.0.0\"}}}\n");
    _ = try stdin.interface.takeDelimiterInclusive('\n');
    try stdout.writeStreamingAll(io, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"sessionId\":\"s1\"}}\n");
    if (std.mem.eql(u8, how, "deaf")) return io.sleep(.fromSeconds(3600), .awake);
    _ = try stdin.interface.takeDelimiterInclusive('\n');
    if (std.mem.eql(u8, how, "die")) return Io.File.stderr().writeStreamingAll(io, "out of credit\n");
    if (std.mem.eql(u8, how, "leave")) return leaveOutput(io, program);
    try stdout.writeStreamingAll(io,
        \\{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"done"}}}}
        \\{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}
        \\
    );
    _ = try stdin.interface.discardRemaining();
}

const Arguments = struct {
    tools: usize = 0,
    linger: bool = false,
    deaf: bool = false,
    port: ?u16 = null,
    threaded: bool = false,
    say: []const [:0]const u8 = &.{},
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var arguments: Arguments = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--linger")) arguments.linger = true;
        if (std.mem.eql(u8, args[i], "--deaf")) arguments.deaf = true;
        if (std.mem.eql(u8, args[i], "--exit")) return;
        if (std.mem.eql(u8, args[i], "--abandon")) return abandon(init.io, args[0]);
        if (std.mem.eql(u8, args[i], "--say")) {
            arguments.say = args[i + 1 ..];
            break;
        }
        if (i + 1 == args.len) continue;
        if (std.mem.eql(u8, args[i], "--acp")) return actAgent(init.io, args[0], args[i + 1]);
        if (std.mem.eql(u8, args[i], "--hold")) return init.io.sleep(.fromMilliseconds(try std.fmt.parseInt(u32, args[i + 1], 10)), .awake);
        if (std.mem.eql(u8, args[i], "--leave")) {
            i += 1;
            // Not waited for: it ends by itself, after this process.
            _ = try std.process.spawn(init.io, .{ .argv = &.{ args[0], "--hold", args[i] }, .stdin = .ignore, .stdout = .ignore });
        } else if (std.mem.eql(u8, args[i], "--tools")) {
            i += 1;
            arguments.tools = try std.fmt.parseInt(usize, args[i], 10);
        } else if (std.mem.eql(u8, args[i], "--port")) {
            i += 1;
            arguments.port = try std.fmt.parseInt(u16, args[i], 10);
        } else if (std.mem.eql(u8, args[i], "--io")) {
            i += 1;
            arguments.threaded = std.mem.eql(u8, args[i], "threaded");
        }
    }
    if (arguments.threaded) return serve(init.gpa, init.io, arguments);
    // The runtime is large, so it lives on the heap; the server runs on the
    // home thread, as a program's would.
    const runtime = try init.gpa.create(reactor.Runtime);
    defer init.gpa.destroy(runtime);
    try runtime.init(init.gpa, .{ .environ = init.minimal.environ, .report_after = null });
    defer runtime.deinit();
    try serve(init.gpa, runtime.io(), arguments);
}

fn serve(gpa: std.mem.Allocator, io: Io, arguments: Arguments) !void {
    var server = try parley.Server.init(gpa, io, .{ .info = .{ .name = "parley-fixture", .version = "1.0.0" }, .validator = null, .limits = .{ .message = .literal("128MiB") } });
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "echo", .description = "Echoes the text it is given" }, echo);
    try server.addTool(io, .{ .name = "sleep", .description = "Answers after ms milliseconds" }, sleep);
    var wide: parley.ToolHandler = .{ .callFn = wideCall };
    if (arguments.tools != 0) {
        const schema = try wideSchema(gpa, 40);
        defer gpa.free(schema);
        var name_buffer: [32]u8 = undefined;
        for (0..arguments.tools) |t| {
            const name = try std.mem.print(&name_buffer, "tool_{d}", .{t});
            try server.addDynamicTool(io, .{ .name = name, .description = "One of many tools with a large input schema", .input_schema = schema }, &wide);
        }
    }
    var err_buffer: [64]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &err_buffer);
    if (arguments.port) |port| {
        var endpoint: http.Endpoint = .init(gpa, &server, .{});
        defer endpoint.deinit();
        var router: uplink.server.Router = .init(gpa);
        defer router.deinit();
        try router.add("/mcp", endpoint.handler());
        var sse: http.SseEndpoint = .init(gpa, &server, .{});
        defer sse.deinit();
        try router.add("/sse", sse.handler());
        var web: uplink.Server = .init(gpa, router.handler(), .{});
        defer web.deinit(io);
        var listener = try (try Io.net.IpAddress.parse("127.0.0.1", port)).listen(io, .{ .reuse_address = true });
        defer listener.deinit(io);
        try stderr.interface.writeAll("ready\n");
        try stderr.interface.flush();
        return web.serve(io, &listener);
    }
    var in_buffer: [64 * 1024]u8 = undefined;
    var out_buffer: [64 * 1024]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &in_buffer);
    var stdout = Io.File.stdout().writerStreaming(io, &out_buffer);
    try stderr.interface.writeAll("ready\n");
    try stderr.interface.flush();
    for (arguments.say) |text| {
        try stderr.interface.writeAll(text);
        try stderr.interface.flush();
    }
    if (arguments.deaf) return io.sleep(.fromSeconds(3600), .awake);
    // The benchmarks echo a 64 MiB message.
    try parley.stdio.serve(gpa, io, &server, .fromFile(&stdin), .fromFile(&stdout), .{});
    if (arguments.linger) try io.sleep(.fromSeconds(3600), .awake);
}
