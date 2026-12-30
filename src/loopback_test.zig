//! A client and a server joined in memory: both eras, messages longer than
//! the streams between them, and a join that runs out of memory.
const std = @import("std");
const aegis = @import("aegis");
const shakedown = @import("shakedown");
const parley = @import("parley.zig");

const testing = std.testing;
const expect = shakedown.expect;
const Io = std.Io;
const Client = parley.Client;
const Loopback = parley.Loopback;

fn echo(_: *parley.Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

fn newServer(io: Io) !parley.Server {
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = null });
    errdefer server.deinit(io);
    try server.addTool(io, .{ .name = "echo" }, echo);
    return server;
}

const client_options: Client.Options = .{ .info = .{ .name = "c", .version = "1" }, .validator = null };

test "a client calls the server beside it, in either era" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    for ([_]Client.Era{ .modern, .session }) |era| {
        var options: Loopback.Options = .{ .client = client_options };
        if (era == .session) options.client.revisions = &.{.@"2025-11-25"};
        const joined = try Loopback.open(testing.allocator, io, &server, options);
        defer joined.close(io);
        try joined.client.connect(io);
        try expect.equal(era, joined.client.era);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        // Far more than either stream holds at once.
        const long: [100_000]u8 = @splat('m');
        const echoed = try joined.client.callTool(io, arena.allocator(), "echo", .{ .text = @as([]const u8, &long) }, .{});
        try testing.expectEqualStrings(&long, echoed.content[0].text.text);
    }
}

test "two joins on one server, each closed without a word sent" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    const one = try Loopback.open(testing.allocator, io, &server, .{ .client = client_options, .buffer = .fromRaw(0) });
    defer one.close(io);
    const other = try Loopback.open(testing.allocator, io, &server, .{ .client = client_options });
    defer other.close(io);
    try one.client.connect(io);
    try testing.expectEqualStrings("s", one.client.server_info.?.name);
}

/// Sleeps until it is canceled, and says when it began and that it was.
const Slow = struct {
    var began: aegis.Signal(void) = .{};
    var stopped: aegis.Signal(void) = .{};

    fn handle(call: *parley.Call) parley.Call.Error!parley.ToolResult {
        aegis.assert.invariant(began.set(call.io, {}), "it is called once a run");
        call.io.sleep(.fromSeconds(24 * 3600), .awake) catch {
            aegis.assert.invariant(stopped.set(call.io, {}), "it is called once a run");
            return error.Canceled;
        };
        return .ofText("woke");
    }
};

fn callSlow(client: *Client, io: Io) Client.CallError!void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try client.callTool(io, arena.allocator(), "slow", .{}, .{});
}

/// Whether the server echoes `letter`, many times over, as it was sent.
fn callEcho(client: *Client, io: Io, letter: u8) Client.CallError!bool {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text: [700]u8 = @splat(letter);
    const echoed = try client.callTool(io, arena.allocator(), "echo", .{ .text = @as([]const u8, &text) }, .{});
    return std.mem.eql(u8, &text, echoed.content[0].text.text);
}

/// Several calls at once over streams that hold less than a message, one of
/// them given up on once the server is at it.
fn callAtOnce(io: Io, era: Client.Era) !void {
    Slow.began = .{};
    Slow.stopped = .{};
    var server = try newServer(io);
    defer server.deinit(io);
    try server.addTool(io, .{ .name = "slow" }, Slow.handle);
    var options: Loopback.Options = .{ .client = client_options, .buffer = .fromRaw(0) };
    if (era == .session) options.client.revisions = &.{.@"2025-11-25"};
    const joined = try Loopback.open(testing.allocator, io, &server, options);
    defer joined.close(io);
    try joined.client.connect(io);
    var slow = try io.concurrent(callSlow, .{ &joined.client, io });
    // Where the test gets that far, its cancel below is the one that counts.
    defer slow.cancel(io) catch {};
    var calls: [4]Io.Future(Client.CallError!bool) = undefined;
    var begun: usize = 0;
    // The test awaits those that matter to it.
    defer for (calls[0..begun]) |*call| {
        _ = call.cancel(io) catch false;
    };
    for (&calls, "abcd") |*call, letter| {
        call.* = try io.concurrent(callEcho, .{ &joined.client, io, letter });
        begun += 1;
    }
    _ = try Slow.began.wait(io);
    try expect.failure(error.Canceled, slow.cancel(io));
    for (&calls) |*call| try testing.expect(try call.await(io));
    // The server was told, and stopped it.
    _ = try Slow.stopped.wait(io);
    try testing.expect(try callEcho(&joined.client, io, 'z'));
}

test "calls at once, in any order of the tasks: each is answered with its own, and one given up stops at the server" {
    for ([_]Client.Era{ .modern, .session }) |era| for (0..32) |seed| {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null, .seed = seed });
        defer sim.deinit();
        errdefer std.debug.print("era {t}, seed {d}\n", .{ era, seed });
        const outcome = sim.run(callAtOnce, .{ sim.io(), era });
        if (outcome == .failed) return outcome.failed;
        try testing.expect(outcome == .finished);
    };
}

test "a join without memory for it leaves nothing behind" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    for (0..2) |index| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        try expect.failure(error.OutOfMemory, Loopback.open(failing.allocator(), io, &server, .{ .client = client_options }));
    }
}
